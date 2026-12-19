//! Download port: reconciles core `download_task` rows against the download module.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Value};

use crate::db::SharedConn;
use crate::download::legacy::MappedTask;
use crate::download::resync::{self, ResyncReport};
use crate::download::{DownloadTaskRow, NEEDS_RESTART};

/// Transport used to invoke the download module without linking its cdylib.
pub trait ModuleBridge: Send + Sync {
    fn call(&self, method: &str, payload: &[u8]) -> Result<Vec<u8>, String>;
}

/// Fully-resolved download request accepted by [`DownloadPort::start`].
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct DownloadRequest {
    pub app_id: String,
    pub app_name: String,
    pub version: String,
    pub file_name: String,
    pub url: String,
    pub dest_path: String,
    pub kind: String,
    pub resource_id: String,
    pub resource_version: String,
    pub dedup_key: String,
    pub expected_sha256: Option<String>,
    pub install_after_download: bool,
    /// Extra request headers forwarded verbatim to the download module.
    #[serde(default)]
    pub headers: std::collections::HashMap<String, String>,
    /// Scheduler priority forwarded to the download module (higher runs first).
    #[serde(default)]
    pub priority: i32,
    /// Optional per-task connection override (1..=16); `None` uses global config.
    #[serde(default)]
    pub connections: Option<u32>,
    /// Dedup conflict policy: `keep` / `replace` / `append`.
    #[serde(default)]
    pub conflict: String,
    /// Reject duplicate active dedup keys instead of reusing the existing task.
    #[serde(default)]
    pub strict_dedup: bool,
}

/// Typed failures of the download port.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PortError {
    Module(String),
    Db(String),
    UnknownTask(String),
    NeedsRestart(String),
    /// Three-way resync found an identity disagreement; nothing was written.
    ResyncConflict(String),
}

impl std::fmt::Display for PortError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Module(msg) => write!(f, "module: {msg}"),
            Self::Db(msg) => write!(f, "db: {msg}"),
            Self::UnknownTask(id) => write!(f, "unknown task: {id}"),
            Self::NeedsRestart(id) => write!(f, "needs restart: {id}"),
            Self::ResyncConflict(msg) => write!(f, "resync conflict: {msg}"),
        }
    }
}

impl std::error::Error for PortError {}

/// Result of a reconciliation sweep over locally persisted module task ids.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ReconcileReport {
    pub checked: usize,
    pub needs_restart: Vec<String>,
}

/// Stable core-side facade over the download module's task API.
pub trait DownloadPort {
    fn db_path(&self) -> &Path;
    fn start(&self, req: &DownloadRequest) -> Result<i64, PortError>;
    fn list(&self) -> Result<Vec<DownloadTaskRow>, PortError>;
    fn get(&self, module_task_id: &str) -> Result<DownloadTaskRow, PortError>;
    fn pause(&self, id: &str) -> Result<(), PortError>;
    fn resume(&self, id: &str) -> Result<(), PortError>;
    fn cancel(&self, id: &str) -> Result<(), PortError>;
    fn retry(&self, id: &str) -> Result<(), PortError>;
    fn restart(&self, id: &str) -> Result<(), PortError>;
    fn remove(&self, id: &str) -> Result<(), PortError>;
    /// Spike implementation delegates to [`DownloadPort::snapshot`]; live module event
    /// streaming is scheduled for the main migration plan.
    fn watch_all(&self) -> Result<Vec<DownloadTaskRow>, PortError>;
    fn snapshot(&self) -> Result<Vec<DownloadTaskRow>, PortError>;
    fn reconcile(&self) -> Result<ReconcileReport, PortError>;
}

/// [`DownloadPort`] backed by a [`ModuleBridge`] plus the core SQLite database.
pub struct ModuleDownloadPort<B: ModuleBridge> {
    bridge: B,
    conn: SharedConn,
    db_path: PathBuf,
    module_db_path: Option<PathBuf>,
}

impl<B: ModuleBridge> ModuleDownloadPort<B> {
    pub fn new(bridge: B, conn: SharedConn, db_path: PathBuf) -> Self {
        Self {
            bridge,
            conn,
            db_path,
            module_db_path: None,
        }
    }

    /// Records where the download module keeps its own database.
    ///
    /// When the path is set and the file is missing, reconciliation treats every
    /// non-terminal row as `needs_restart` instead of asking a module that has
    /// provably lost its state.
    pub fn with_module_db_path(mut self, path: PathBuf) -> Self {
        self.module_db_path = Some(path);
        self
    }

    fn lock(&self) -> Result<std::sync::MutexGuard<'_, Connection>, PortError> {
        self.conn
            .lock()
            .map_err(|_| PortError::Db("connection mutex poisoned".to_string()))
    }

    fn module_id(id: &str) -> Result<u64, PortError> {
        id.trim()
            .parse::<u64>()
            .map_err(|_| PortError::Module(format!("invalid module task id: {id}")))
    }

    fn module_call(&self, method: &str, payload: Value) -> Result<Value, PortError> {
        let bytes = serde_json::to_vec(&payload)
            .map_err(|e| PortError::Module(format!("serialize {method}: {e}")))?;
        let out = self.bridge.call(method, &bytes).map_err(PortError::Module)?;
        serde_json::from_slice(&out)
            .map_err(|e| PortError::Module(format!("parse {method} response: {e}")))
    }

    fn module_get(&self, id: &str) -> Result<Option<Value>, PortError> {
        let numeric = Self::module_id(id)?;
        let value = self.module_call("download.get", json!({ "id": numeric }))?;
        Ok((!value.is_null()).then_some(value))
    }

    /// Best-effort batch fetch through `download.list`.
    ///
    /// Returns `Ok(Some(map))` when the bridge supports the batch method and
    /// produced a task array; `Ok(None)` means "unsupported/unrecognized", so
    /// the caller falls back to per-row `download.get` for older test doubles
    /// and bridges.
    fn module_list(&self) -> Result<Option<HashMap<String, Value>>, PortError> {
        let payload = serde_json::to_vec(&json!({ "statuses": [] }))
            .map_err(|e| PortError::Module(format!("serialize download.list: {e}")))?;
        let output = match self.bridge.call("download.list", &payload) {
            Ok(output) => output,
            Err(_) => return Ok(None),
        };
        let Ok(value) = serde_json::from_slice::<Value>(&output) else {
            return Ok(None);
        };
        let Some(items) = value.as_array() else {
            return Ok(None);
        };
        let mut by_id = HashMap::with_capacity(items.len());
        for item in items {
            if let Some(id) = field_i64(item, &["id"]) {
                by_id.insert(id.to_string(), item.clone());
            }
        }
        Ok(Some(by_id))
    }

    fn fetch_module_value(
        &self,
        id: &str,
        batch: Option<&HashMap<String, Value>>,
    ) -> Result<Option<Value>, PortError> {
        if let Some(batch) = batch {
            return Ok(batch.get(id).cloned());
        }
        match self.module_get(id) {
            Ok(value) => Ok(value),
            Err(PortError::NeedsRestart(_)) => Ok(None),
            Err(error) => Err(error),
        }
    }

    fn module_mutate(&self, method: &str, id: &str, status: &str) -> Result<(), PortError> {
        let numeric = Self::module_id(id)?;
        self.module_call(method, json!({ "id": numeric }))?;
        let conn = self.lock()?;
        conn.execute(
            "UPDATE download_task SET status = ?1, updated_at = ?2 WHERE module_task_id = ?3",
            rusqlite::params![status, now_secs(), id],
        )
        .map_err(|e| PortError::Db(format!("mark task {id} {status}: {e}")))?;
        Ok(())
    }

    fn upsert(&self, record: &TaskRecord) -> Result<(), PortError> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(|e| PortError::Db(format!("begin download upsert: {e}")))?;
        upsert_record(&tx, record, now_secs())?;
        crate::migration::mark_core_write_if_flipped(&tx, "download", None)
            .map_err(|e| PortError::Db(e.0))?;
        tx.commit()
            .map_err(|e| PortError::Db(format!("commit download upsert: {e}")))
    }

    /// Three-way resync between the Floor database, the download module's
    /// database, and the core mirror.
    ///
    /// Dry-run (`apply == false`) is strictly read-only: the module database is
    /// opened `SQLITE_OPEN_READ_ONLY` and no core row, marker, or flag changes.
    /// Apply takes a `VACUUM INTO` snapshot under `<files_dir>/migration/backups`
    /// before a single transaction mirrors the module rows and, when the module
    /// database is gone, marks non-terminal core rows `needs_restart`.
    ///
    /// A resync is maintenance, not a domain mutation: it never writes a
    /// `core_writes` marker, so `suppress_core_write_markers` is unnecessary.
    pub fn resync(
        &self,
        apply: bool,
        floor_db_path: Option<&Path>,
        files_dir: &Path,
    ) -> Result<ResyncReport, PortError> {
        let backups = crate::migration::migration_dir(files_dir).join("backups");
        let mut conn = self.lock()?;
        resync::run(
            &mut conn,
            self.module_db_path.as_deref(),
            floor_db_path,
            apply,
            &backups,
        )
    }

    fn reconcile_without_module_db(&self) -> Result<ReconcileReport, PortError> {
        let rows = self.list()?;
        let mut report = ReconcileReport {
            checked: rows.len(),
            needs_restart: Vec::new(),
        };
        let mut to_mark = Vec::new();
        for row in rows {
            if is_terminal_status(&row.status) {
                continue;
            }
            report
                .needs_restart
                .push(row.module_task_id.unwrap_or_else(|| row.id.to_string()));
            to_mark.push(row.id);
        }
        if to_mark.is_empty() {
            return Ok(report);
        }
        let mut conn = self.lock()?;
        let tx = conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(|e| PortError::Db(format!("begin needs_restart transaction: {e}")))?;
        let now = now_secs();
        for id in to_mark {
            tx.execute(
                "UPDATE download_task SET status = ?1, updated_at = ?2 WHERE id = ?3",
                rusqlite::params![NEEDS_RESTART, now, id],
            )
            .map_err(|e| PortError::Db(format!("mark row {id} needs_restart: {e}")))?;
        }
        tx.commit()
            .map_err(|e| PortError::Db(format!("commit needs_restart transaction: {e}")))?;
        Ok(report)
    }

    fn apply_reconcile_changes(
        &self,
        updates: &[TaskRecord],
        restart_ids: &[String],
        now: i64,
    ) -> Result<(), PortError> {
        if updates.is_empty() && restart_ids.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(|e| PortError::Db(format!("begin download reconcile: {e}")))?;
        for record in updates {
            upsert_record(&tx, record, now)?;
        }
        if !updates.is_empty() {
            crate::migration::mark_core_write_if_flipped(&tx, "download", None)
                .map_err(|e| PortError::Db(e.0))?;
        }
        for id in restart_ids {
            tx.execute(
                "UPDATE download_task SET status = ?1, updated_at = ?2 \
                 WHERE module_task_id = ?3 AND status != ?1",
                rusqlite::params![NEEDS_RESTART, now, id],
            )
            .map_err(|e| PortError::Db(format!("mark task {id} needs_restart: {e}")))?;
        }
        tx.commit()
            .map_err(|e| PortError::Db(format!("commit download reconcile: {e}")))
    }
}

impl<B: ModuleBridge> DownloadPort for ModuleDownloadPort<B> {
    fn db_path(&self) -> &Path {
        &self.db_path
    }

    fn start(&self, req: &DownloadRequest) -> Result<i64, PortError> {
        let payload = start_payload(req);
        let value = self.module_call("download.start", payload)?;
        let id = field_i64(&value, &["id"])
            .ok_or_else(|| PortError::Module("download.start response missing id".to_string()))?;
        let status = field_i64(&value, &["status"])
            .map_or_else(|| "running".to_string(), |s| status_label(s).to_string());
        self.upsert(&TaskRecord::from_request(req, id.to_string(), &status))?;
        Ok(id)
    }

    fn list(&self) -> Result<Vec<DownloadTaskRow>, PortError> {
        let conn = self.lock()?;
        query_rows(&conn)
    }

    fn get(&self, module_task_id: &str) -> Result<DownloadTaskRow, PortError> {
        {
            let conn = self.lock()?;
            if let Some(row) = crate::download::load_task(&conn, module_task_id)
                .map_err(|e| PortError::Db(e.to_string()))?
            {
                return Ok(row);
            }
        }
        let Some(value) = self.module_get(module_task_id)? else {
            return Err(PortError::NeedsRestart(module_task_id.to_string()));
        };
        let record = TaskRecord::from_module_value(&value)
            .ok_or_else(|| PortError::Module("download.get returned a task without id".to_string()))?;
        self.upsert(&record)?;
        let conn = self.lock()?;
        crate::download::load_task(&conn, module_task_id)
            .map_err(|e| PortError::Db(e.to_string()))?
            .ok_or_else(|| PortError::UnknownTask(module_task_id.to_string()))
    }

    fn pause(&self, id: &str) -> Result<(), PortError> {
        self.module_mutate("download.pause", id, "paused")
    }

    fn resume(&self, id: &str) -> Result<(), PortError> {
        self.module_mutate("download.resume", id, "running")
    }

    fn cancel(&self, id: &str) -> Result<(), PortError> {
        self.module_mutate("download.cancel", id, "cancelled")
    }

    fn retry(&self, id: &str) -> Result<(), PortError> {
        self.module_mutate("download.retry", id, "running")
    }

    fn restart(&self, id: &str) -> Result<(), PortError> {
        self.module_mutate("download.restart", id, "running")
    }

    /// Permanently removes a task: the module drops its own row, then the core
    /// row is deleted outright.
    ///
    /// A user-initiated delete is a one-way door, so it must not leave a
    /// tombstone. The module deletes its row on `download.remove`, so a
    /// `removed` tombstone would be a core row the module no longer owns, and
    /// the very next [`DownloadPort::reconcile`] would flip it to
    /// [`NEEDS_RESTART`] — resurrecting a deleted record as a paused task.
    /// `needs_restart` is reserved for module-DB loss, never for user deletion.
    fn remove(&self, id: &str) -> Result<(), PortError> {
        let numeric = Self::module_id(id)?;
        self.module_call("download.remove", json!({ "id": numeric }))?;
        let conn = self.lock()?;
        conn.execute(
            "DELETE FROM download_task WHERE module_task_id = ?1",
            rusqlite::params![id],
        )
        .map_err(|e| PortError::Db(format!("delete task {id}: {e}")))?;
        Ok(())
    }

    fn watch_all(&self) -> Result<Vec<DownloadTaskRow>, PortError> {
        self.snapshot()
    }

    fn snapshot(&self) -> Result<Vec<DownloadTaskRow>, PortError> {
        self.list()
    }

    fn reconcile(&self) -> Result<ReconcileReport, PortError> {
        if let Some(path) = &self.module_db_path {
            if !path.exists() {
                return self.reconcile_without_module_db();
            }
        }
        let rows = self.list()?;
        let mut report = ReconcileReport::default();
        // `checked` keeps its historical meaning: every core row that carries a
        // module id. Terminal rows are counted but never rewritten or queried.
        let active: Vec<&DownloadTaskRow> = rows
            .iter()
            .filter(|row| row.module_task_id.is_some())
            .inspect(|_| report.checked += 1)
            .filter(|row| !is_terminal_status(&row.status))
            .collect();
        if active.is_empty() {
            return Ok(report);
        }

        // Prefer one batch call; fall back to per-row gets for bridge doubles
        // that do not implement `download.list`.
        let batch = self.module_list()?;
        let mut updates = Vec::new();
        let mut restart_ids = Vec::new();
        for row in active {
            let id = row
                .module_task_id
                .as_deref()
                .expect("filtered to rows with module ids");
            match self.fetch_module_value(id, batch.as_ref())? {
                Some(value) => {
                    if let Some(record) = TaskRecord::from_module_value(&value) {
                        if record_differs(row, &record) {
                            updates.push(record);
                        }
                    }
                }
                None => {
                    restart_ids.push(id.to_string());
                }
            }
        }
        self.apply_reconcile_changes(&updates, &restart_ids, now_secs())?;
        report.needs_restart.extend(restart_ids);
        Ok(report)
    }
}

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64)
}

fn empty_to_none(value: &str) -> Option<String> {
    (!value.is_empty()).then(|| value.to_string())
}

fn field<'a>(value: &'a Value, names: &[&str]) -> Option<&'a Value> {
    names
        .iter()
        .find_map(|name| value.get(*name).filter(|v| !v.is_null()))
}

fn field_str(value: &Value, names: &[&str]) -> Option<String> {
    field(value, names).and_then(|v| v.as_str().map(ToString::to_string))
}

fn field_i64(value: &Value, names: &[&str]) -> Option<i64> {
    field(value, names).and_then(|v| {
        v.as_i64()
            .or_else(|| v.as_str().and_then(|s| s.parse().ok()))
    })
}

/// Maps a download module status code to the core task status label.
///
/// Public so harnesses (for example the LocalDb parity bin) can assert the
/// exact rule without duplicating it.
pub fn status_label(code: i64) -> &'static str {
    match code {
        0..=2 => "running",
        3 => "paused",
        4 => "completed",
        5 => "failed",
        6 => "cancelled",
        _ => "unknown",
    }
}

/// Terminal core statuses that never need a live projection refresh.
///
/// `needs_restart` is itself a terminal marker derived from module-DB loss, so
/// reconciling it again would only resurrect stale bookkeeping.
fn is_terminal_status(status: &str) -> bool {
    matches!(
        status,
        "completed" | "failed" | "cancelled" | "removed" | NEEDS_RESTART
    )
}

fn json_present_text(value: &Value, names: &[&str]) -> Option<Option<String>> {
    let raw = names.iter().find_map(|name| value.get(*name))?;
    if raw.is_null() {
        return Some(None);
    }
    match raw {
        Value::String(text) => Some(empty_to_none(text)),
        other => Some(serde_json::to_string(other).ok().and_then(|s| empty_to_none(&s))),
    }
}

fn module_headers_json(value: &Value) -> Option<Option<String>> {
    if value.get("headers_json").is_some() || value.get("headersJson").is_some() {
        return json_present_text(value, &["headers_json", "headersJson"]);
    }
    let raw = value.get("headers")?;
    if raw.is_null() {
        return Some(None);
    }
    let items = raw.as_array()?;
    if items.is_empty() {
        return Some(None);
    }
    Some(serde_json::to_string(items).ok().and_then(|s| empty_to_none(&s)))
}

#[derive(Debug)]
pub(crate) struct TaskRecord {
    pub(crate) module_task_id: String,
    pub(crate) dedup_key: Option<String>,
    pub(crate) app_id: String,
    pub(crate) app_name: String,
    pub(crate) version: String,
    pub(crate) file_name: String,
    pub(crate) kind: String,
    pub(crate) resource_id: String,
    pub(crate) resource_version: String,
    pub(crate) url: String,
    pub(crate) dest_path: String,
    pub(crate) status: String,
    pub(crate) bytes_done: i64,
    pub(crate) total: i64,
    pub(crate) speed_bps: i64,
    pub(crate) eta_sec: Option<i64>,
    pub(crate) last_started_at: Option<i64>,
    pub(crate) last_started_at_provided: bool,
    pub(crate) expected_sha256: Option<String>,
    pub(crate) expected_sha256_provided: bool,
    pub(crate) install_after_download: bool,
    pub(crate) segments_json: Option<String>,
    /// The module explicitly reported "no segments" (e.g. `[]`), so the core
    /// column must be cleared on update rather than preserved via COALESCE.
    pub(crate) segments_explicit_empty: bool,
    /// Outer `None` = field absent ("do not touch"); `Some(None)` = clear.
    pub(crate) error: Option<Option<String>>,
    pub(crate) retries: Option<i64>,
    pub(crate) priority: Option<i64>,
    pub(crate) server_meta: Option<Option<String>>,
    pub(crate) headers_json: Option<Option<String>>,
}

impl TaskRecord {
    /// Builds the upsert projection of a mapped legacy/module row.
    ///
    /// Rows without a module id are not upsertable; callers must skip them.
    pub(crate) fn from_mapped(task: &MappedTask) -> Option<Self> {
        Some(Self {
            module_task_id: task.module_task_id.clone()?,
            dedup_key: task
                .dedup_key
                .clone()
                .filter(|key| !key.trim().is_empty()),
            app_id: task.app_id.clone().unwrap_or_default(),
            app_name: task.app_name.clone().unwrap_or_default(),
            version: task.version.clone().unwrap_or_default(),
            file_name: task.file_name.clone().unwrap_or_default(),
            kind: task.kind.clone().unwrap_or_default(),
            resource_id: task.resource_id.clone().unwrap_or_default(),
            resource_version: task.resource_version.clone().unwrap_or_default(),
            url: task.url.clone().unwrap_or_default(),
            dest_path: task.dest_path.clone().unwrap_or_default(),
            status: task.status.clone(),
            bytes_done: task.bytes_done,
            total: task.total,
            speed_bps: task.speed_bps,
            eta_sec: task.eta_sec,
            last_started_at: task.last_started_at,
            last_started_at_provided: true,
            expected_sha256: task.expected_sha256.clone(),
            expected_sha256_provided: true,
            install_after_download: task.install_after_download,
            segments_json: task.segments_json.clone(),
            // A mapped module DB row with no segment rows means "explicitly no
            // segments": a later upsert should clear stale core segments.
            segments_explicit_empty: task.segments_json.is_none(),
            error: Some(task.error.clone()),
            retries: Some(task.retries),
            priority: Some(task.priority),
            server_meta: Some(task.server_meta.clone()),
            headers_json: Some(task.headers_json.clone()),
        })
    }

    fn from_request(req: &DownloadRequest, module_task_id: String, status: &str) -> Self {
        let headers_json = if req.headers.is_empty() {
            None
        } else {
            let mut pairs: Vec<(&String, &String)> = req.headers.iter().collect();
            pairs.sort_by(|a, b| a.0.cmp(b.0));
            serde_json::to_string(&pairs).ok()
        };
        Self {
            module_task_id,
            dedup_key: empty_to_none(&req.dedup_key),
            app_id: req.app_id.clone(),
            app_name: req.app_name.clone(),
            version: req.version.clone(),
            file_name: req.file_name.clone(),
            kind: req.kind.clone(),
            resource_id: req.resource_id.clone(),
            resource_version: req.resource_version.clone(),
            url: req.url.clone(),
            dest_path: req.dest_path.clone(),
            status: status.to_string(),
            bytes_done: 0,
            total: 0,
            speed_bps: 0,
            eta_sec: None,
            last_started_at: None,
            last_started_at_provided: false,
            expected_sha256: req.expected_sha256.clone(),
            expected_sha256_provided: true,
            install_after_download: req.install_after_download,
            segments_json: None,
            segments_explicit_empty: false,
            error: Some(None),
            retries: Some(0),
            priority: Some(i64::from(req.priority)),
            server_meta: Some(None),
            headers_json: Some(headers_json),
        }
    }

    fn from_module_value(value: &Value) -> Option<Self> {
        let module_task_id = field_i64(value, &["id"])?.to_string();
        let received = field_i64(value, &["received"]).unwrap_or(0);
        let total = field_i64(value, &["total"]).unwrap_or(0);
        // The module's `download.get` DTO already carries `segments` in the
        // camelCase shape the Dart consumer parses, so the live reconcile can
        // reuse it verbatim. Distinguish:
        // - key absent/null: field not provided -> preserve existing column;
        // - `[]`: explicit empty list -> clear old `segments_json` (write NULL);
        // - non-empty array: replace the snapshot.
        let (segments_json, segments_explicit_empty) = match value.get("segments") {
            Some(Value::Array(items)) if items.is_empty() => (None, true),
            Some(Value::Array(items)) => (serde_json::to_string(items).ok(), false),
            _ => (None, false),
        };
        let expected_sha256_provided = value.get("expected_sha256").is_some()
            || value.get("expectedSha256").is_some();
        let last_started_at_provided = value.get("last_started_at").is_some()
            || value.get("lastStartedAt").is_some();
        Some(Self {
            module_task_id,
            dedup_key: field_str(value, &["dedup_key", "dedupKey"]).and_then(|s| empty_to_none(&s)),
            app_id: field_str(value, &["app_id", "appId"]).unwrap_or_default(),
            app_name: field_str(value, &["app_name", "appName"]).unwrap_or_default(),
            version: field_str(value, &["version"]).unwrap_or_default(),
            file_name: field_str(value, &["file_name", "fileName"]).unwrap_or_default(),
            kind: field_str(value, &["kind"]).unwrap_or_default(),
            resource_id: field_str(value, &["resource_id", "resourceId"]).unwrap_or_default(),
            resource_version: field_str(value, &["resource_version", "resourceVersion"])
                .unwrap_or_default(),
            url: field_str(value, &["url"]).unwrap_or_default(),
            dest_path: field_str(value, &["file_path", "filePath"]).unwrap_or_default(),
            status: field_i64(value, &["status"])
                .map_or_else(|| "running".to_string(), |s| status_label(s).to_string()),
            bytes_done: received,
            total,
            speed_bps: field_i64(value, &["speed_bps", "speedBps"]).unwrap_or(0),
            eta_sec: field_i64(value, &["eta_sec", "etaSec"]),
            last_started_at: field_i64(value, &["last_started_at", "lastStartedAt"]),
            last_started_at_provided,
            expected_sha256: field_str(value, &["expected_sha256", "expectedSha256"]),
            expected_sha256_provided,
            install_after_download: field(value, &["install_after_download", "installAfterDownload"])
                .and_then(Value::as_bool)
                .unwrap_or(false),
            segments_json,
            segments_explicit_empty,
            error: value
                .get("error")
                .map(|_| field_str(value, &["error"]).and_then(|s| empty_to_none(&s))),
            retries: value
                .get("retries")
                .map(|_| field_i64(value, &["retries"]).unwrap_or(0)),
            priority: value
                .get("priority")
                .map(|_| field_i64(value, &["priority"]).unwrap_or(0)),
            server_meta: json_present_text(value, &["server_meta", "serverMeta"]),
            headers_json: module_headers_json(value),
        })
    }
}

/// Compares a module projection against the existing core row so an unchanged
/// row never opens a transaction or bumps `updated_at`.
fn record_differs(core: &DownloadTaskRow, record: &TaskRecord) -> bool {
    let text = |current: Option<&str>, next: &str| current.unwrap_or("") != next;
    text(core.module_task_id.as_deref(), &record.module_task_id)
        || core.dedup_key != record.dedup_key
        || text(core.app_id.as_deref(), &record.app_id)
        || text(core.app_name.as_deref(), &record.app_name)
        || text(core.version.as_deref(), &record.version)
        || text(core.file_name.as_deref(), &record.file_name)
        || text(core.kind.as_deref(), &record.kind)
        || text(core.resource_id.as_deref(), &record.resource_id)
        || text(core.resource_version.as_deref(), &record.resource_version)
        || text(core.url.as_deref(), &record.url)
        || text(core.dest_path.as_deref(), &record.dest_path)
        || core.status != record.status
        || core.bytes_done != record.bytes_done
        || core.total != record.total
        || core.speed_bps != record.speed_bps
        || core.eta_sec != record.eta_sec
        || (record.last_started_at_provided && core.last_started_at != record.last_started_at)
        || (record.expected_sha256_provided
            && core.expected_sha256 != record.expected_sha256)
        || core.install_after_download != record.install_after_download
        || if record.segments_explicit_empty {
            core.segments_json.is_some()
        } else {
            record
                .segments_json
                .as_ref()
                .is_some_and(|next| core.segments_json.as_deref() != Some(next.as_str()))
        }
        || record
            .error
            .as_ref()
            .is_some_and(|next| &core.error != next)
        || record
            .retries
            .is_some_and(|next| core.retries != next)
        || record
            .priority
            .is_some_and(|next| core.priority != next)
        || record
            .server_meta
            .as_ref()
            .is_some_and(|next| &core.server_meta != next)
        || record
            .headers_json
            .as_ref()
            .is_some_and(|next| &core.headers_json != next)
}

fn start_payload(req: &DownloadRequest) -> Value {
    // gstore_mod_download deserializes with camelCase; the core contract also
    // names snake_case keys, so emit both spellings for compatibility.
    let conflict = match req.conflict.trim() {
        "" => "keep",
        other => other,
    };
    json!({
        "app_id": req.app_id,
        "appId": req.app_id,
        "app_name": req.app_name,
        "appName": req.app_name,
        "version": req.version,
        "file_name": req.file_name,
        "fileName": req.file_name,
        "url": req.url,
        "file_path": req.dest_path,
        "filePath": req.dest_path,
        "kind": req.kind,
        "resource_id": req.resource_id,
        "resourceId": req.resource_id,
        "resource_version": req.resource_version,
        "resourceVersion": req.resource_version,
        "dedup_key": req.dedup_key,
        "dedupKey": req.dedup_key,
        "headers": req.headers,
        "expected_sha256": req.expected_sha256,
        "expectedSha256": req.expected_sha256,
        "install_after_download": req.install_after_download,
        "installAfterDownload": req.install_after_download,
        "priority": req.priority,
        "connections": req.connections,
        "conflict": conflict,
        "strict_dedup": req.strict_dedup,
        "strictDedup": req.strict_dedup,
    })
}

fn upsert_record(conn: &Connection, record: &TaskRecord, now: i64) -> Result<(), PortError> {
    upsert_record_targeting(conn, record, now, None)
}

/// Upserts `record`, optionally forcing the core row to update.
///
/// `target` lets the resync bind a module row to the core row it matched by
/// logical key even when the ids or dedup keys cannot do it, so a mirror update
/// can never insert a duplicate logical task.
pub(crate) fn upsert_record_targeting(
    conn: &Connection,
    record: &TaskRecord,
    now: i64,
    target: Option<i64>,
) -> Result<(), PortError> {
    let existing = match target {
        Some(id) => Some(id),
        None => existing_row_id(conn, "module_task_id", &record.module_task_id)?,
    };
    let existing = match existing {
        Some(id) => Some(id),
        None => match &record.dedup_key {
            Some(key) => existing_row_id(conn, "dedup_key", key)?,
            None => None,
        },
    };
    match existing {
        Some(row_id) => conn.execute(
            "UPDATE download_task SET
                module_task_id = ?1, dedup_key = ?2, app_id = ?3, app_name = ?4, version = ?5,
                file_name = ?6, kind = ?7, resource_id = ?8, resource_version = ?9, url = ?10,
                dest_path = ?11, status = ?12, bytes_done = ?13, total = ?14, speed_bps = ?15,
                eta_sec = ?16,
                last_started_at = CASE WHEN ?17 != 0 THEN ?18 ELSE last_started_at END,
                expected_sha256 = CASE WHEN ?19 != 0 THEN ?20 ELSE expected_sha256 END,
                install_after_download = ?21,
                segments_json = CASE WHEN ?22 != 0 THEN NULL ELSE COALESCE(?23, segments_json) END,
                error = CASE WHEN ?24 != 0 THEN ?25 ELSE error END,
                retries = CASE WHEN ?26 != 0 THEN ?27 ELSE retries END,
                priority = CASE WHEN ?28 != 0 THEN ?29 ELSE priority END,
                server_meta = CASE WHEN ?30 != 0 THEN ?31 ELSE server_meta END,
                headers_json = CASE WHEN ?32 != 0 THEN ?33 ELSE headers_json END,
                updated_at = ?34
             WHERE id = ?35",
            rusqlite::params![
                record.module_task_id,
                record.dedup_key,
                record.app_id,
                record.app_name,
                record.version,
                record.file_name,
                record.kind,
                record.resource_id,
                record.resource_version,
                record.url,
                record.dest_path,
                record.status,
                record.bytes_done,
                record.total,
                record.speed_bps,
                record.eta_sec,
                i64::from(record.last_started_at_provided),
                record.last_started_at,
                i64::from(record.expected_sha256_provided),
                record.expected_sha256,
                i64::from(record.install_after_download),
                i64::from(record.segments_explicit_empty),
                record.segments_json,
                i64::from(record.error.is_some()),
                record.error.clone().unwrap_or(None),
                i64::from(record.retries.is_some()),
                record.retries.unwrap_or(0),
                i64::from(record.priority.is_some()),
                record.priority.unwrap_or(0),
                i64::from(record.server_meta.is_some()),
                record.server_meta.clone().unwrap_or(None),
                i64::from(record.headers_json.is_some()),
                record.headers_json.clone().unwrap_or(None),
                now,
                row_id,
            ],
        ),
        None => conn.execute(
            "INSERT INTO download_task (
                module_task_id, dedup_key, app_id, app_name, version, file_name, kind,
                resource_id, resource_version, url, dest_path, status, bytes_done, total,
                speed_bps, eta_sec, last_started_at, expected_sha256, install_after_download,
                segments_json, error, retries, priority, server_meta, headers_json,
                created_at, updated_at
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15,
                       ?16, ?17, ?18, ?19, ?20, ?21, ?22, ?23, ?24, ?25, ?26, ?26)",
            rusqlite::params![
                record.module_task_id,
                record.dedup_key,
                record.app_id,
                record.app_name,
                record.version,
                record.file_name,
                record.kind,
                record.resource_id,
                record.resource_version,
                record.url,
                record.dest_path,
                record.status,
                record.bytes_done,
                record.total,
                record.speed_bps,
                record.eta_sec,
                record.last_started_at,
                record.expected_sha256,
                i64::from(record.install_after_download),
                record.segments_json,
                record.error.clone().unwrap_or(None),
                record.retries.unwrap_or(0),
                record.priority.unwrap_or(0),
                record.server_meta.clone().unwrap_or(None),
                record.headers_json.clone().unwrap_or(None),
                now,
            ],
        ),
    }
    .map(|_| ())
    .map_err(|e| PortError::Db(format!("upsert task {}: {e}", record.module_task_id)))
}

fn existing_row_id(conn: &Connection, column: &str, value: &str) -> Result<Option<i64>, PortError> {
    let sql = format!("SELECT id FROM download_task WHERE {column} = ?1");
    conn.query_row(&sql, [value], |row| row.get(0))
        .optional()
        .map_err(|e| PortError::Db(format!("lookup {column}={value}: {e}")))
}

fn query_rows(conn: &Connection) -> Result<Vec<DownloadTaskRow>, PortError> {
    crate::download::list_tasks(conn).map_err(|e| PortError::Db(e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::{HashMap, HashSet};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};

    #[derive(Clone, Default)]
    struct FakeBridge {
        present: Arc<Mutex<HashSet<u64>>>,
    }

    impl FakeBridge {
        fn seeded() -> Self {
            Self::default().with_task(42)
        }

        fn with_task(self, id: u64) -> Self {
            self.present.lock().unwrap().insert(id);
            self
        }

        fn drop_task(&self, id: u64) {
            self.present.lock().unwrap().remove(&id);
        }
    }

    fn task_json(id: u64) -> Value {
        json!({
            "id": id,
            "appId": "com.example.app",
            "appName": "Example",
            "version": "1.2.3",
            "fileName": "example.apk",
            "url": "https://example.test/example.apk",
            "filePath": "/tmp/example.apk",
            "status": 2,
            "received": 10,
            "total": 100,
            "speedBps": 5,
            "etaSec": 18,
            "dedupKey": "dedup:example",
            "kind": "app",
            "resourceId": "com.example.app",
            "resourceVersion": "1.2.3",
            "installAfterDownload": true
        })
    }

    impl ModuleBridge for FakeBridge {
        fn call(&self, method: &str, payload: &[u8]) -> Result<Vec<u8>, String> {
            let body: Value =
                serde_json::from_slice(payload).map_err(|e| format!("bad payload: {e}"))?;
            match method {
                "download.start" => {
                    assert_eq!(body["dedup_key"], "dedup:example");
                    assert_eq!(body["file_path"], "/tmp/example.apk");
                    assert_eq!(body["priority"], 0);
                    assert_eq!(body["conflict"], "keep");
                    assert_eq!(body["strict_dedup"], false);
                    assert_eq!(body["strictDedup"], false);
                    assert!(body["connections"].is_null());
                    self.present.lock().unwrap().insert(42);
                    serde_json::to_vec(&task_json(42)).map_err(|e| e.to_string())
                }
                "download.get" => {
                    let id = body["id"].as_u64().ok_or("missing id")?;
                    if self.present.lock().unwrap().contains(&id) {
                        serde_json::to_vec(&task_json(id)).map_err(|e| e.to_string())
                    } else {
                        Ok(b"null".to_vec())
                    }
                }
                "download.remove" => {
                    let id = body["id"].as_u64().ok_or("missing id")?;
                    self.present.lock().unwrap().remove(&id);
                    Ok(br#"{"ok":true}"#.to_vec())
                }
                "download.pause"
                | "download.resume"
                | "download.cancel"
                | "download.retry"
                | "download.restart" => Ok(br#"{"ok":true}"#.to_vec()),
                other => Err(format!("unexpected method {other}")),
            }
        }
    }

    fn port(bridge: FakeBridge) -> (ModuleDownloadPort<FakeBridge>, SharedConn) {
        port_with(bridge)
    }

    fn port_with<B: ModuleBridge>(bridge: B) -> (ModuleDownloadPort<B>, SharedConn) {
        let conn = Arc::new(Mutex::new(Connection::open_in_memory().unwrap()));
        crate::migration::apply_core_schema(&mut conn.lock().unwrap()).unwrap();
        let port = ModuleDownloadPort::new(bridge, conn.clone(), PathBuf::from("/tmp/core.db"));
        (port, conn)
    }

    fn request() -> DownloadRequest {
        DownloadRequest {
            app_id: "com.example.app".to_string(),
            app_name: "Example".to_string(),
            version: "1.2.3".to_string(),
            file_name: "example.apk".to_string(),
            url: "https://example.test/example.apk".to_string(),
            dest_path: "/tmp/example.apk".to_string(),
            kind: "app".to_string(),
            resource_id: "com.example.app".to_string(),
            resource_version: "1.2.3".to_string(),
            dedup_key: "dedup:example".to_string(),
            expected_sha256: Some("abc123".to_string()),
            install_after_download: true,
            headers: std::collections::HashMap::new(),
            priority: 0,
            connections: None,
            conflict: "keep".to_string(),
            strict_dedup: false,
        }
    }

    #[test]
    fn download_port_contract() {
        let bridge = FakeBridge::seeded();
        let (port, conn) = port(bridge.clone());

        let id = port.start(&request()).unwrap();
        assert_eq!(id, 42);

        {
            let guard = conn.lock().unwrap();
            let row = crate::download::load_task(&guard, "42").unwrap().unwrap();
            assert_eq!(row.module_task_id.as_deref(), Some("42"));
            assert_eq!(row.dedup_key.as_deref(), Some("dedup:example"));
            assert_eq!(row.status, "running");
            assert_eq!(row.app_id.as_deref(), Some("com.example.app"));
            let stored: (String, i64, Option<String>) = guard
                .query_row(
                    "SELECT dest_path, install_after_download, expected_sha256
                     FROM download_task WHERE module_task_id = '42'",
                    [],
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
                )
                .unwrap();
            assert_eq!(stored.0, "/tmp/example.apk");
            assert_eq!(stored.1, 1);
            assert_eq!(stored.2.as_deref(), Some("abc123"));
        }

        port.cancel("42").unwrap();
        {
            let guard = conn.lock().unwrap();
            let row = crate::download::load_task(&guard, "42").unwrap().unwrap();
            assert_eq!(row.status, "cancelled");
        }

        // Terminal rows are counted as checked but never rewritten by a live
        // reconcile (even when the module still reports older state).
        let terminal_report = port.reconcile().unwrap();
        assert_eq!(terminal_report.checked, 1);
        assert!(terminal_report.needs_restart.is_empty());
        assert_eq!(port.get("42").unwrap().status, "cancelled");

        let unknown = port.get("999").unwrap_err();
        println!("unknown module task id 999 -> {unknown:?}");
        assert_eq!(unknown, PortError::NeedsRestart("999".to_string()));

        let bad_id = port.cancel("not-a-number").unwrap_err();
        assert!(
            matches!(bad_id, PortError::Module(ref msg) if msg.contains("invalid module task id")),
            "unexpected error: {bad_id:?}"
        );

        // Simulate an active task whose module row disappeared.
        {
            let guard = conn.lock().unwrap();
            guard
                .execute(
                    "UPDATE download_task SET status = 'running' WHERE module_task_id = '42'",
                    [],
                )
                .unwrap();
        }
        bridge.drop_task(42);
        let report = port.reconcile().unwrap();
        println!("reconcile after module task loss -> {report:?}");
        println!("row status -> {}", port.get("42").unwrap().status);
        assert_eq!(report.checked, 1);
        assert_eq!(report.needs_restart, vec!["42".to_string()]);
        let rows = port.snapshot().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].module_task_id.as_deref(), Some("42"));
        assert_eq!(rows[0].status, NEEDS_RESTART);
        assert_eq!(port.watch_all().unwrap(), rows);
        assert_eq!(port.db_path(), Path::new("/tmp/core.db"));
    }

    #[test]
    fn download_start_payload_forwards_extended_options_and_persists_priority() {
        let mut req = request();
        req.priority = 7;
        req.connections = Some(4);
        req.conflict = "replace".to_string();
        req.strict_dedup = true;

        let payload = start_payload(&req);
        assert_eq!(payload["priority"], 7);
        assert_eq!(payload["connections"], 4);
        assert_eq!(payload["conflict"], "replace");
        assert_eq!(payload["strict_dedup"], true);
        assert_eq!(payload["strictDedup"], true);
        assert_eq!(payload["install_after_download"], true);
        assert_eq!(payload["installAfterDownload"], true);

        // An empty conflict falls back to the module's default `keep`.
        let mut defaulted = req.clone();
        defaulted.conflict = String::new();
        assert_eq!(start_payload(&defaulted)["conflict"], "keep");

        let record = TaskRecord::from_request(&req, "42".to_string(), "running");
        assert_eq!(record.priority, Some(7));

        let (port, conn) = port_with(ReconcileBridge::default());
        assert_eq!(port.start(&req).unwrap(), 42);
        let guard = conn.lock().unwrap();
        let row = crate::download::load_task(&guard, "42").unwrap().unwrap();
        assert_eq!(row.priority, 7);
    }

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(tag: &str) -> Self {
            static COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            let n = COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            let dir = std::env::temp_dir().join(format!(
                "gstore_core_port_{}_{}_{}",
                std::process::id(),
                tag,
                n
            ));
            std::fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[derive(Clone, Default)]
    struct CountingBridge {
        calls: Arc<std::sync::atomic::AtomicUsize>,
    }

    impl ModuleBridge for CountingBridge {
        fn call(&self, method: &str, _payload: &[u8]) -> Result<Vec<u8>, String> {
            self.calls
                .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Err(format!("bridge must not be called for {method}"))
        }
    }

    #[test]
    fn download_legacy_and_reconcile_missing_module_db() {
        let dir = TempDir::new("missing_module");
        let bridge = CountingBridge::default();
        let calls = bridge.calls.clone();
        let (port, conn) = port_with(bridge);
        {
            let guard = conn.lock().unwrap();
            guard
                .execute(
                    "INSERT INTO download_task
                     (module_task_id, dedup_key, app_id, version, file_name, status, created_at, updated_at)
                     VALUES ('7', 'dedup:7', 'com.example.app', '1.0.0', 'app.apk', 'running', 1, 1)",
                    [],
                )
                .unwrap();
        }

        let missing = dir.path().join("module-db-does-not-exist.db");
        let port = port.with_module_db_path(missing);
        let report = port.reconcile().unwrap();
        println!("missing module db reconcile -> {report:?}");
        println!("bridge calls -> {}", calls.load(std::sync::atomic::Ordering::SeqCst));
        assert_eq!(report.needs_restart, vec!["7".to_string()]);
        assert_eq!(
            calls.load(std::sync::atomic::Ordering::SeqCst),
            0,
            "a missing module db must be handled without the bridge"
        );
        let rows = port.snapshot().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].status, NEEDS_RESTART);
        assert!(
            rows.iter().all(|row| row.status != "running"),
            "no stale running row may survive a lost module db"
        );
    }

    #[derive(Clone, Default)]
    struct ReconcileBridge {
        tasks: Arc<Mutex<HashMap<u64, Value>>>,
        calls: Arc<AtomicUsize>,
    }

    fn task_value(id: u64, status: i64, received: i64, dedup: &str) -> Value {
        json!({
            "id": id,
            "appId": "com.example.app",
            "appName": "Example",
            "version": "1.2.3",
            "fileName": "example.apk",
            "url": "https://example.test/example.apk",
            "filePath": "/tmp/example.apk",
            "status": status,
            "received": received,
            "total": 100,
            "speedBps": 5,
            "etaSec": 18,
            "dedupKey": dedup,
            "kind": "app",
            "resourceId": "com.example.app",
            "resourceVersion": "1.2.3",
            "installAfterDownload": false
        })
    }

    impl ReconcileBridge {
        fn with_task(id: u64, status: i64, received: i64, dedup: &str) -> Self {
            let bridge = Self::default();
            bridge
                .tasks
                .lock()
                .unwrap()
                .insert(id, task_value(id, status, received, dedup));
            bridge
        }

        fn calls(&self) -> usize {
            self.calls.load(Ordering::SeqCst)
        }
    }

    impl ModuleBridge for ReconcileBridge {
        fn call(&self, method: &str, payload: &[u8]) -> Result<Vec<u8>, String> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let body: Value =
                serde_json::from_slice(payload).map_err(|e| format!("bad payload: {e}"))?;
            match method {
                "download.start" => {
                    let value = task_value(42, 2, 10, "dedup:example");
                    self.tasks.lock().unwrap().insert(42, value.clone());
                    serde_json::to_vec(&value).map_err(|e| e.to_string())
                }
                "download.get" => {
                    let id = body["id"].as_u64().ok_or("missing id")?;
                    match self.tasks.lock().unwrap().get(&id).cloned() {
                        Some(value) => serde_json::to_vec(&value).map_err(|e| e.to_string()),
                        None => Ok(b"null".to_vec()),
                    }
                }
                "download.remove" => {
                    let id = body["id"].as_u64().ok_or("missing id")?;
                    self.tasks.lock().unwrap().remove(&id);
                    Ok(br#"{"ok":true}"#.to_vec())
                }
                "download.pause"
                | "download.resume"
                | "download.cancel"
                | "download.retry"
                | "download.restart" => Ok(br#"{"ok":true}"#.to_vec()),
                other => Err(format!("unexpected method {other}")),
            }
        }
    }

    fn insert_completed_core_row(conn: &SharedConn, module_id: &str) {
        conn.lock()
            .unwrap()
            .execute(
                "INSERT INTO download_task
                 (module_task_id, dedup_key, app_id, version, file_name, status, created_at, updated_at)
                 VALUES (?1, ?2, 'com.example.app', '1.2.3', 'example.apk', 'completed', 1, 1)",
                rusqlite::params![module_id, format!("dedup:{module_id}")],
            )
            .unwrap();
    }

    #[test]
    fn download_remove_is_permanent_across_reconcile() {
        let bridge = ReconcileBridge::default();
        bridge.tasks.lock().unwrap().insert(
            1,
            task_value(1, 4, 100, "app:com.example.app:1.2.3:example.apk"),
        );
        let (port, conn) = port_with(bridge.clone());
        insert_completed_core_row(&conn, "1");

        port.remove("1").unwrap();
        println!("rows after remove -> {}", port.snapshot().unwrap().len());
        assert_eq!(
            port.snapshot().unwrap().len(),
            0,
            "remove must delete the core row, not tombstone it"
        );

        let report = port.reconcile().unwrap();
        println!("reconcile after remove -> {report:?}");
        assert_eq!(report.checked, 0);
        assert!(report.needs_restart.is_empty());
        assert_eq!(
            port.snapshot().unwrap().len(),
            0,
            "a deleted record must never be resurrected by reconcile"
        );
    }

    #[test]
    fn download_bulk_remove_is_permanent_across_reconcile() {
        let bridge = ReconcileBridge::default();
        {
            let mut tasks = bridge.tasks.lock().unwrap();
            tasks.insert(1, task_value(1, 4, 100, "app:com.example.app:1.2.3:example.apk"));
            tasks.insert(2, task_value(2, 4, 100, "app:com.example.app:1.2.3:example.apk"));
        }
        let (port, conn) = port_with(bridge.clone());
        insert_completed_core_row(&conn, "1");
        insert_completed_core_row(&conn, "2");

        // clearCompleted / clearAll issue one `service.remove` per task.
        for id in ["1", "2"] {
            port.remove(id).unwrap();
        }
        assert_eq!(port.snapshot().unwrap().len(), 0);

        let report = port.reconcile().unwrap();
        println!("reconcile after bulk remove -> {report:?}");
        assert_eq!(report.checked, 0);
        assert!(report.needs_restart.is_empty());
        assert_eq!(port.snapshot().unwrap().len(), 0);
    }

    #[test]
    fn download_port_schema_reconcile() {
        let dir = TempDir::new("schema_reconcile");
        let conn = Arc::new(Mutex::new(Connection::open_in_memory().unwrap()));
        crate::migration::apply_core_schema(&mut conn.lock().unwrap()).unwrap();

        // 1. The fresh schema exposes every column the port writes.
        {
            let guard = conn.lock().unwrap();
            let mut stmt = guard.prepare("PRAGMA table_info(download_task)").unwrap();
            let columns: Vec<String> = stmt
                .query_map([], |row| row.get(1))
                .unwrap()
                .map(Result::unwrap)
                .collect();
            for name in [
                "module_task_id",
                "dedup_key",
                "app_id",
                "app_name",
                "version",
                "file_name",
                "kind",
                "resource_id",
                "resource_version",
                "url",
                "dest_path",
                "status",
                "bytes_done",
                "total",
                "speed_bps",
                "eta_sec",
                "expected_sha256",
                "install_after_download",
                "last_started_at",
            ] {
                assert!(columns.iter().any(|column| column == name), "missing {name}");
            }
        }

        let bridge = ReconcileBridge::with_task(43, 2, 33, "dedup:mirrored");
        let port =
            ModuleDownloadPort::new(bridge.clone(), conn.clone(), PathBuf::from("/tmp/core.db"));

        // 2. `start` populates the authoritative core row.
        let id = port.start(&request()).unwrap();
        assert_eq!(id, 42);
        {
            let guard = conn.lock().unwrap();
            let row = crate::download::load_task(&guard, "42").unwrap().unwrap();
            assert_eq!(row.module_task_id.as_deref(), Some("42"));
            assert_eq!(row.dedup_key.as_deref(), Some("dedup:example"));
            assert_eq!(row.app_id.as_deref(), Some("com.example.app"));
            assert_eq!(row.dest_path.as_deref(), Some("/tmp/example.apk"));
            assert_eq!(row.status, "running");
        }

        // Starting the same dedup request again must not duplicate the row.
        assert_eq!(port.start(&request()).unwrap(), 42);
        assert_eq!(
            conn.lock()
                .unwrap()
                .query_row("SELECT COUNT(*) FROM download_task", [], |row| row.get::<_, i64>(0))
                .unwrap(),
            1
        );

        // 3. `get` mirrors a module-only row into the core table.
        let mirrored = port.get("43").unwrap();
        println!("get mirrored module row: {mirrored:?}");
        assert_eq!(mirrored.module_task_id.as_deref(), Some("43"));
        assert_eq!(mirrored.status, "running");
        assert_eq!(mirrored.bytes_done, 33);
        assert_eq!(mirrored.app_name.as_deref(), Some("Example"));

        // 4. Reconcile is idempotent: stable `checked`, no duplicate rows, and
        // the schema's active-dedup uniqueness still holds.
        let first = port.reconcile().unwrap();
        let second = port.reconcile().unwrap();
        println!("reconcile first={first:?} second={second:?}");
        assert_eq!(first.checked, 2);
        assert_eq!(second.checked, first.checked);
        assert!(first.needs_restart.is_empty());
        assert!(second.needs_restart.is_empty());
        assert_eq!(
            conn.lock()
                .unwrap()
                .query_row("SELECT COUNT(*) FROM download_task", [], |row| row.get::<_, i64>(0))
                .unwrap(),
            2,
            "reconcile must not duplicate rows"
        );
        let duplicate_dedup_keys: i64 = conn
            .lock()
            .unwrap()
            .query_row(
                "SELECT COUNT(*) FROM (
                     SELECT dedup_key FROM download_task
                     WHERE dedup_key IS NOT NULL
                     GROUP BY dedup_key HAVING COUNT(*) > 1
                 )",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(duplicate_dedup_keys, 0, "dedup_key must stay unique");

        // 5. A missing module DB downgrades non-terminal rows to `needs_restart`
        // without ever calling the bridge.
        let calls_before = bridge.calls();
        let missing = dir.path().join("module-db-does-not-exist.db");
        let port = port.with_module_db_path(missing);
        let report = port.reconcile().unwrap();
        println!("missing module db reconcile -> {report:?}");
        let mut restart_ids = report.needs_restart.clone();
        restart_ids.sort();
        assert_eq!(report.checked, 2);
        assert_eq!(restart_ids, vec!["42".to_string(), "43".to_string()]);
        assert_eq!(bridge.calls(), calls_before, "bridge must not be called");
        let rows = port.snapshot().unwrap();
        assert_eq!(rows.len(), 2);
        assert!(rows.iter().all(|row| row.status == NEEDS_RESTART));
    }

    /// This test double performs the real HTTP GET only to prove the port
    /// completes a local transfer end-to-end. Production byte transfer stays in
    /// `gstore_mod_download`; the bridge here is a test fixture, not a port
    /// responsibility.
    #[test]
    fn download_legacy_and_reconcile_local_http_completes() {
        use std::io::{Read, Write};
        use std::net::{TcpListener, TcpStream};
        use std::time::Duration;

        let dir = TempDir::new("local_http");
        let dest = dir.path().join("payload.bin");

        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            stream.set_write_timeout(Some(Duration::from_secs(5))).unwrap();
            let mut request = Vec::new();
            let mut buffer = [0u8; 1024];
            loop {
                let read = stream.read(&mut buffer).unwrap();
                if read == 0 {
                    break;
                }
                request.extend_from_slice(&buffer[..read]);
                if request.windows(4).any(|window| window == b"\r\n\r\n") {
                    break;
                }
            }
            stream
                .write_all(
                    b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello",
                )
                .unwrap();
            stream.flush().unwrap();
        });

        struct HttpBridge {
            dest: PathBuf,
        }

        impl ModuleBridge for HttpBridge {
            fn call(&self, method: &str, payload: &[u8]) -> Result<Vec<u8>, String> {
                if method != "download.start" {
                    return Err(format!("unexpected method {method}"));
                }
                let body: Value =
                    serde_json::from_slice(payload).map_err(|e| format!("bad payload: {e}"))?;
                let url = body["url"].as_str().ok_or("missing url")?;
                let (host_port, path) = split_http_url(url)?;

                let mut stream = TcpStream::connect(&host_port).map_err(|e| e.to_string())?;
                stream
                    .set_read_timeout(Some(Duration::from_secs(5)))
                    .map_err(|e| e.to_string())?;
                stream
                    .set_write_timeout(Some(Duration::from_secs(5)))
                    .map_err(|e| e.to_string())?;
                write!(
                    stream,
                    "GET {path} HTTP/1.1\r\nHost: {host_port}\r\nConnection: close\r\n\r\n"
                )
                .map_err(|e| e.to_string())?;
                stream.flush().map_err(|e| e.to_string())?;

                let mut response = Vec::new();
                stream
                    .read_to_end(&mut response)
                    .map_err(|e| e.to_string())?;
                let split = response
                    .windows(4)
                    .position(|window| window == b"\r\n\r\n")
                    .ok_or("response has no header terminator")?
                    + 4;
                std::fs::write(&self.dest, &response[split..]).map_err(|e| e.to_string())?;

                Ok(serde_json::json!({
                    "id": 7,
                    "status": 4,
                    "received": 5,
                    "total": 5,
                    "filePath": self.dest.to_string_lossy(),
                })
                .to_string()
                .into_bytes())
            }
        }

        fn split_http_url(url: &str) -> Result<(String, String), String> {
            let rest = url
                .strip_prefix("http://")
                .ok_or_else(|| format!("only http:// fixtures are supported: {url}"))?;
            Ok(match rest.split_once('/') {
                Some((host, path)) => (host.to_string(), format!("/{path}")),
                None => (rest.to_string(), "/".to_string()),
            })
        }

        let url = format!("http://{addr}/payload.bin");
        let dest_text = dest.to_string_lossy().to_string();
        let (port, _conn) = port_with(HttpBridge {
            dest: dest.clone(),
        });
        let mut request = request();
        request.url = url;
        request.dest_path = dest_text;
        request.dedup_key = "http:local".to_string();

        let id = port.start(&request).unwrap();
        server.join().unwrap();

        assert_eq!(id, 7);
        let rows = port.snapshot().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].status, "completed");
        assert_eq!(rows[0].dest_path.as_deref(), Some(request.dest_path.as_str()));
        assert_eq!(std::fs::read(&dest).unwrap(), b"hello");
    }

    #[derive(Clone)]
    struct ListBridge {
        tasks: Arc<Mutex<HashMap<u64, Value>>>,
        list_calls: Arc<AtomicUsize>,
        get_calls: Arc<AtomicUsize>,
        list_enabled: bool,
    }

    impl ListBridge {
        fn new(list_enabled: bool) -> Self {
            Self {
                tasks: Arc::new(Mutex::new(HashMap::new())),
                list_calls: Arc::new(AtomicUsize::new(0)),
                get_calls: Arc::new(AtomicUsize::new(0)),
                list_enabled,
            }
        }

        fn put(&self, value: Value) {
            let id = value["id"].as_u64().expect("task id");
            self.tasks.lock().unwrap().insert(id, value);
        }
    }

    impl ModuleBridge for ListBridge {
        fn call(&self, method: &str, payload: &[u8]) -> Result<Vec<u8>, String> {
            let body: Value =
                serde_json::from_slice(payload).map_err(|e| format!("bad payload: {e}"))?;
            match method {
                "download.list" => {
                    self.list_calls.fetch_add(1, Ordering::SeqCst);
                    if !self.list_enabled {
                        return Err("unexpected method download.list".to_string());
                    }
                    let items: Vec<Value> =
                        self.tasks.lock().unwrap().values().cloned().collect();
                    serde_json::to_vec(&items).map_err(|e| e.to_string())
                }
                "download.get" => {
                    self.get_calls.fetch_add(1, Ordering::SeqCst);
                    let id = body["id"].as_u64().ok_or("missing id")?;
                    match self.tasks.lock().unwrap().get(&id).cloned() {
                        Some(value) => serde_json::to_vec(&value).map_err(|e| e.to_string()),
                        None => Ok(b"null".to_vec()),
                    }
                }
                other => Err(format!("unexpected method {other}")),
            }
        }
    }

    #[test]
    fn reconcile_batches_with_download_list_and_skips_unchanged_rows() {
        let bridge = ListBridge::new(true);
        let value = task_value(10, 2, 10, "dedup:list");
        bridge.put(value.clone());
        let (port, conn) = port_with(bridge.clone());
        {
            let guard = conn.lock().unwrap();
            let record = TaskRecord::from_module_value(&value).unwrap();
            upsert_record(&guard, &record, 1).unwrap();
            // Terminal core row omitted from the module must be left alone.
            guard
                .execute(
                    "INSERT INTO download_task
                     (module_task_id, dedup_key, status, created_at, updated_at)
                     VALUES ('11', 'dedup:terminal', 'completed', 1, 1)",
                    [],
                )
                .unwrap();
        }

        let first = port.reconcile().unwrap();
        assert_eq!(first.checked, 2);
        assert!(first.needs_restart.is_empty());
        assert_eq!(bridge.list_calls.load(Ordering::SeqCst), 1, "one batch list call");
        assert_eq!(
            bridge.get_calls.load(Ordering::SeqCst),
            0,
            "a bridge supporting download.list must not use per-row get"
        );
        {
            let guard = conn.lock().unwrap();
            let row = crate::download::load_task(&guard, "10").unwrap().unwrap();
            assert_eq!(row.updated_at, 1, "unchanged row must not be rewritten");
            let terminal = crate::download::load_task(&guard, "11").unwrap().unwrap();
            assert_eq!(terminal.status, "completed");
            assert_eq!(terminal.updated_at, 1, "terminal row must stay untouched");
        }

        let mut changed = value;
        changed["received"] = json!(25);
        bridge.put(changed);
        let second = port.reconcile().unwrap();
        assert_eq!(second.checked, 2);
        assert_eq!(bridge.list_calls.load(Ordering::SeqCst), 2);
        assert_eq!(bridge.get_calls.load(Ordering::SeqCst), 0);
        let guard = conn.lock().unwrap();
        let row = crate::download::load_task(&guard, "10").unwrap().unwrap();
        assert_eq!(row.bytes_done, 25);
        assert!(row.updated_at > 1, "changed row is persisted");
    }

    #[test]
    fn reconcile_falls_back_to_get_for_bridges_without_list() {
        let bridge = ListBridge::new(false);
        let value = task_value(10, 2, 10, "dedup:fallback");
        bridge.put(value.clone());
        let (port, conn) = port_with(bridge.clone());
        {
            let guard = conn.lock().unwrap();
            let record = TaskRecord::from_module_value(&value).unwrap();
            upsert_record(&guard, &record, 1).unwrap();
            guard
                .execute(
                    "INSERT INTO download_task
                     (module_task_id, dedup_key, status, created_at, updated_at)
                     VALUES ('11', 'dedup:terminal', 'completed', 1, 1)",
                    [],
                )
                .unwrap();
        }
        let report = port.reconcile().unwrap();
        assert_eq!(report.checked, 2);
        assert!(report.needs_restart.is_empty());
        assert_eq!(bridge.list_calls.load(Ordering::SeqCst), 1);
        assert_eq!(
            bridge.get_calls.load(Ordering::SeqCst),
            1,
            "fallback only queries the active row"
        );
    }

    #[test]
    fn reconcile_projects_error_retries_and_clears_empty_segments() {
        let bridge = ListBridge::new(true);
        let mut initial = task_value(20, 5, 100, "dedup:segments");
        initial["segments"] = json!([
            {"index": 0, "startByte": 0, "endByte": 99, "received": 100}
        ]);
        initial["error"] = json!("boom");
        initial["retries"] = json!(2);
        initial["priority"] = json!(7);
        initial["serverMeta"] = json!("{\"etag\":\"v1\"}");
        initial["headers"] = json!([["X-Test", "1"]]);
        bridge.put(initial.clone());
        let (port, conn) = port_with(bridge.clone());
        {
            let guard = conn.lock().unwrap();
            let record = TaskRecord::from_module_value(&initial).unwrap();
            upsert_record(&guard, &record, 1).unwrap();
        }
        {
            let guard = conn.lock().unwrap();
            let row = crate::download::load_task(&guard, "20").unwrap().unwrap();
            assert_eq!(row.error.as_deref(), Some("boom"));
            assert_eq!(row.retries, 2);
            assert_eq!(row.priority, 7);
            assert_eq!(row.server_meta.as_deref(), Some("{\"etag\":\"v1\"}"));
            assert_eq!(row.headers_json.as_deref(), Some("[[\"X-Test\",\"1\"]]"));
            assert!(row.segments_json.is_some());
        }

        // Reopen the task as active; module reports an explicit empty segment
        // list and clears the error, while omitting optional metadata columns.
        let mut cleared = initial.clone();
        cleared["status"] = json!(2);
        cleared["segments"] = json!([]);
        cleared["error"] = Value::Null;
        cleared["retries"] = json!(3);
        {
            let map = cleared.as_object_mut().unwrap();
            map.remove("priority");
            map.remove("serverMeta");
            map.remove("headers");
        }
        let cleared_record = TaskRecord::from_module_value(&cleared).unwrap();
        bridge.put(cleared.clone());
        {
            let guard = conn.lock().unwrap();
            upsert_record(&guard, &cleared_record, now_secs()).unwrap();
        }
        let report = port.reconcile().unwrap();
        assert!(report.needs_restart.is_empty());
        {
            let guard = conn.lock().unwrap();
            let row = crate::download::load_task(&guard, "20").unwrap().unwrap();
            assert_eq!(
                row.segments_json, None,
                "empty segment list must clear stale segments_json"
            );
            assert_eq!(row.error, None);
            assert_eq!(row.retries, 3);
            assert_eq!(row.priority, 7, "absent priority preserves the core value");
            assert_eq!(
                row.server_meta.as_deref(),
                Some("{\"etag\":\"v1\"}"),
                "absent serverMeta must not erase the core metadata"
            );
            assert_eq!(
                row.headers_json.as_deref(),
                Some("[[\"X-Test\",\"1\"]]")
            );
        }

        // Non-empty snapshot repopulates; an absent segments key preserves it
        // even when another field changes enough to trigger an update.
        let mut with_segments = cleared.clone();
        with_segments["segments"] = json!([
            {"index": 0, "startByte": 0, "endByte": 49, "received": 10}
        ]);
        bridge.tasks.lock().unwrap().insert(
            20,
            serde_json::from_value(with_segments.clone()).unwrap(),
        );
        // drive through reconcile with module value; then task becomes terminal
        // to keep reconcile from rewriting again, then re-open for a progress update.
        port.reconcile().unwrap();
        let mut absent = cleared.clone();
        absent.as_object_mut().unwrap().remove("segments");
        absent["received"] = json!(42);
        bridge.tasks.lock().unwrap().insert(
            20,
            serde_json::from_value(absent).unwrap(),
        );
        // core still active so this triggers an update because received changed
        port.reconcile().unwrap();
        let guard = conn.lock().unwrap();
        let row = crate::download::load_task(&guard, "20").unwrap().unwrap();
        assert_eq!(row.bytes_done, 42);
        let segments = row
            .segments_json
            .expect("absent segments key must preserve the previous snapshot");
        assert!(segments.contains("startByte"));
    }
}
