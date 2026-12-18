//! SQLite 持久化：任务表 + 分段表。
//!
//! 相对既有 Dart 侧 Floor 库的两处工业级改进：
//! 1. **`(app_id, version, file_name)` 唯一索引** —— Dream 侧原库只有自增主键，
//!    并发两次 `getByKey` 都查不到就会插入两行（上一轮排查出的重复任务根因之一）。
//!    这里从 schema 层堵死：`INSERT ... ON CONFLICT ... DO UPDATE` 收敛到同一行。
//! 2. **分段独立成表** —— 断点续传的最小持久化单位是"每段已落盘多少"，
//!    放在任务行里用 JSON 会随分段数增长而反复全量重写。
//!
//! `Connection` 非 Send，故外部用 `Arc<Mutex<Connection>>` 包一层，只做短锁。

use std::path::Path;
use std::sync::{Arc, Mutex};

use rusqlite::{params, Connection, OptionalExtension};

use crate::model::{FailKind, Segment, ServerMeta, Task, TaskDto, TaskStatus};

/// 当前 schema 版本（`PRAGMA user_version`）。加字段/索引时 +1 并补迁移分支。
pub const SCHEMA_VERSION: i32 = 4;

pub type SharedConn = Arc<Mutex<Connection>>;

pub fn open(path: &str) -> Result<SharedConn, String> {
    let conn = if path == ":memory:" {
        Connection::open_in_memory().map_err(|e| e.to_string())?
    } else {
        if let Some(parent) = Path::new(path).parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| format!("create db directory failed: {e}"))?;
            }
        }
        Connection::open(path).map_err(|e| e.to_string())?
    };
    configure_connection(&conn, path)?;
    migrate(&conn)?;
    Ok(Arc::new(Mutex::new(conn)))
}

/// 统一配置连接级 pragma。失败必须显式返回或记录，不能静默吞掉。
fn configure_connection(conn: &Connection, path: &str) -> Result<(), String> {
    // 多连接/宿主并发访问时避免立即 SQLITE_BUSY，最多等 5s。
    conn.busy_timeout(std::time::Duration::from_millis(5_000))
        .map_err(|e| format!("pragma busy_timeout failed: {e}"))?;
    conn.pragma_update(None, "foreign_keys", "ON")
        .map_err(|e| format!("pragma foreign_keys failed: {e}"))?;
    conn.pragma_update(None, "synchronous", "NORMAL")
        .map_err(|e| format!("pragma synchronous failed: {e}"))?;
    conn.pragma_update(None, "wal_autocheckpoint", 1000)
        .map_err(|e| format!("pragma wal_autocheckpoint failed: {e}"))?;
    // WAL：读写不互斥（进度写入频繁，避免与查询争锁）。
    // :memory: 无法启用 WAL（返回 memory），文件库必须确认实际生效为 wal。
    let journal_mode: String = conn
        .query_row("PRAGMA journal_mode=WAL", [], |r| r.get(0))
        .map_err(|e| format!("pragma journal_mode=WAL failed: {e}"))?;
    if !journal_mode.eq_ignore_ascii_case("wal") && path != ":memory:" {
        log::warn!("store: journal_mode={journal_mode} (expected wal) for {path}");
    }
    Ok(())
}

/// 幂等补列：修复旧版本迁移中途失败留下的半迁移状态（列已存在但 user_version 未推进）。
fn ensure_column(conn: &Connection, table: &str, column: &str, ddl: &str) -> Result<(), String> {
    let mut exists = false;
    {
        let sql = format!("PRAGMA table_info({table})");
        let mut st = conn
            .prepare(&sql)
            .map_err(|e| format!("inspect table {table} failed: {e}"))?;
        let mut rows = st
            .query([])
            .map_err(|e| format!("inspect table {table} failed: {e}"))?;
        while let Some(row) = rows
            .next()
            .map_err(|e| format!("inspect table {table} failed: {e}"))?
        {
            let name: String = row
                .get(1)
                .map_err(|e| format!("inspect table {table} column failed: {e}"))?;
            if name == column {
                exists = true;
                break;
            }
        }
    }
    if !exists {
        conn.execute_batch(ddl)
            .map_err(|e| format!("migration add column {table}.{column} failed: {e}"))?;
    }
    Ok(())
}

fn migrate(conn: &Connection) -> Result<(), String> {
    // 整个迁移（含 user_version 更新）在单一事务内完成：任何一步失败整体回滚，
    // 不会留下"表结构已改但 user_version 未推进"的半迁移状态。
    let tx = conn
        .unchecked_transaction()
        .map_err(|e| format!("begin migration transaction failed: {e}"))?;
    let ver: i32 = tx
        .query_row("PRAGMA user_version", [], |r| r.get(0))
        .map_err(|e| format!("read user_version failed: {e}"))?;

    // 顺序严格保持 v1 → v2 → v3 → v4；每个分支均使用幂等 DDL 以兼容半迁移旧库。
    if ver < 1 {
        tx.execute_batch(
            r#"
            CREATE TABLE IF NOT EXISTS download_task (
                id              INTEGER PRIMARY KEY AUTOINCREMENT,
                app_id          TEXT    NOT NULL,
                app_name        TEXT    NOT NULL,
                version         TEXT    NOT NULL,
                file_name       TEXT    NOT NULL,
                url             TEXT    NOT NULL,
                file_path       TEXT    NOT NULL,
                total           INTEGER NOT NULL DEFAULT 0,
                received        INTEGER NOT NULL DEFAULT 0,
                status          INTEGER NOT NULL,
                speed_bps       INTEGER NOT NULL DEFAULT 0,
                eta_sec         INTEGER,
                error           TEXT,
                fail_kind       TEXT,
                retries         INTEGER NOT NULL DEFAULT 0,
                server_meta     TEXT,
                expected_sha256 TEXT,
                actual_sha256   TEXT,
                priority        INTEGER NOT NULL DEFAULT 0,
                queue_reason    TEXT,
                created_at      INTEGER NOT NULL,
                updated_at      INTEGER NOT NULL
            );

            -- 同一下载（应用+版本+文件名）只允许一行：从 schema 层防重复任务
            CREATE UNIQUE INDEX IF NOT EXISTS ux_download_task_key
                ON download_task(app_id, version, file_name);

            -- 按状态取队列/统计（调度与面板高频查询）
            CREATE INDEX IF NOT EXISTS ix_download_task_status
                ON download_task(status, priority DESC, id ASC);

            CREATE TABLE IF NOT EXISTS download_segment (
                task_id    INTEGER NOT NULL,
                idx        INTEGER NOT NULL,
                start_byte INTEGER NOT NULL,
                end_byte   INTEGER NOT NULL,
                received   INTEGER NOT NULL DEFAULT 0,
                done       INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (task_id, idx),
                FOREIGN KEY (task_id) REFERENCES download_task(id) ON DELETE CASCADE
            );
            "#,
        )
        .map_err(|e| format!("migration v1 failed: {e}"))?;
    }

    // v2：判重键与"只能下应用"解耦，并补上真正的正确性兜底。
    //
    // 背景：v1 用 (app_id, version, file_name) 当唯一键，有两个问题：
    //   1) 展示字段（app_name）与业务字段被硬绑进键，换语言/换镜像会算出不同的键；
    //   2) file_path 毫无约束 —— 两个不同 app_id 指向同一目标路径时仍会并发写同一文件。
    // v2 把「判重」（语义）与「同一路径不能有两个活动任务」（正确性）拆成两层约束。
    if ver < 2 {
        ensure_column(
            &tx,
            "download_task",
            "dedup_key",
            "ALTER TABLE download_task ADD COLUMN dedup_key TEXT NOT NULL DEFAULT '';",
        )?;
        ensure_column(
            &tx,
            "download_task",
            "kind",
            "ALTER TABLE download_task ADD COLUMN kind TEXT NOT NULL DEFAULT 'file';",
        )?;
        ensure_column(
            &tx,
            "download_task",
            "resource_id",
            "ALTER TABLE download_task ADD COLUMN resource_id TEXT NOT NULL DEFAULT '';",
        )?;
        ensure_column(
            &tx,
            "download_task",
            "resource_version",
            "ALTER TABLE download_task ADD COLUMN resource_version TEXT NOT NULL DEFAULT '';",
        )?;
        tx.execute_batch(
            r#"
            -- 既有行回填 v1 的等价判重键（保持唯一，迁移不丢数据）
            UPDATE download_task
               SET dedup_key = 'app:' || app_id || ':' || version || ':' || file_name
             WHERE dedup_key = '';

            DROP INDEX IF EXISTS ux_download_task_key;

            -- 判重依据：逻辑唯一键（由调用方指定或按规则派生）
            CREATE UNIQUE INDEX IF NOT EXISTS ux_download_task_dedup
                ON download_task(dedup_key);

            -- ★ 正确性兜底：同一落盘路径不允许两个"活动"任务（历史行保留）
            CREATE UNIQUE INDEX IF NOT EXISTS ux_download_task_active_dest
                ON download_task(file_path)
                WHERE status IN (0, 1, 2);
            "#,
        )
        .map_err(|e| format!("migration v2 failed: {e}"))?;
    }

    // v3：持久化发起下载时携带的请求头（GitHub/OPPO 等源需要，面板要展示）
    if ver < 3 {
        ensure_column(
            &tx,
            "download_task",
            "headers",
            "ALTER TABLE download_task ADD COLUMN headers TEXT NOT NULL DEFAULT '';",
        )?;
    }

    // v4：① "下载完是否自动安装"随任务持久化（Rust 内核下 Dart 侧才有依据触发安装）
    //     ② 记录"最后一次开始时间"，列表按它置顶（重试/重新下载后仍保留）
    if ver < 4 {
        ensure_column(
            &tx,
            "download_task",
            "install_after_download",
            "ALTER TABLE download_task ADD COLUMN install_after_download INTEGER NOT NULL DEFAULT 0;",
        )?;
        ensure_column(
            &tx,
            "download_task",
            "last_started_at",
            "ALTER TABLE download_task ADD COLUMN last_started_at INTEGER NOT NULL DEFAULT 0;",
        )?;
        tx.execute(
            "UPDATE download_task SET last_started_at = created_at WHERE last_started_at = 0",
            [],
        )
        .map_err(|e| format!("migration v4 backfill failed: {e}"))?;
    }

    tx.pragma_update(None, "user_version", SCHEMA_VERSION)
        .map_err(|e| format!("write user_version failed: {e}"))?;
    tx.commit()
        .map_err(|e| format!("commit migration failed: {e}"))
}

/// 插入或按 `dedup_key` 收敛更新，返回任务 id。
///
/// 收敛键是**逻辑唯一键**，不是业务字段拼接：
/// - 展示字段（`app_name` 随语言变化）不进键
/// - URL 不进键（换镜像不该产生重复任务）
/// 命中则更新并**保留 id**（取消 token、分段归属都不会错位）。
pub fn upsert_task(conn: &SharedConn, task: &Task) -> Result<u64, String> {
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let existing: Option<i64> = {
        let mut st = c
            .prepare_cached("SELECT id FROM download_task WHERE dedup_key=?1 LIMIT 1")
            .map_err(|e| e.to_string())?;
        st.query_row(params![task.dedup_key], |r| r.get(0))
            .optional()
            .map_err(|e| e.to_string())?
    };

    let fail_kind = task
        .fail_kind
        .as_ref()
        .map(|k| serde_json::to_string(k).unwrap_or_default());
    let server_meta = serde_json::to_string(&task.server_meta).unwrap_or_default();
    let headers_json = serde_json::to_string(&task.headers).unwrap_or_else(|_| "[]".to_string());

    match existing {
        Some(id) => {
            // 单条 UPDATE 覆盖全部业务列（含 app_id/version/file_name/created_at 与 v4 列），
            // 不再额外发一条 write_v4_columns 语句。
            let mut st = c
                .prepare_cached(
                    r#"UPDATE download_task SET
                        dedup_key=?2, kind=?3, resource_id=?4, resource_version=?5,
                        app_id=?6, app_name=?7, version=?8, file_name=?9,
                        url=?10, file_path=?11, total=?12, received=?13, status=?14,
                        speed_bps=?15, eta_sec=?16, error=?17, fail_kind=?18, retries=?19,
                        server_meta=?20, expected_sha256=?21, actual_sha256=?22, priority=?23,
                        queue_reason=?24, created_at=?25, updated_at=?26, headers=?27,
                        install_after_download=?28, last_started_at=?29
                       WHERE id=?1"#,
                )
                .map_err(|e| e.to_string())?;
            st.execute(params![
                id,
                task.dedup_key,
                task.kind,
                task.resource_id,
                task.resource_version,
                task.app_id,
                task.app_name,
                task.version,
                task.file_name,
                task.url,
                task.file_path,
                task.total as i64,
                task.received as i64,
                task.status.as_i32(),
                task.speed_bps as i64,
                task.eta_sec.map(|v| v as i64),
                task.error,
                fail_kind,
                task.retries as i64,
                server_meta,
                task.expected_sha256,
                task.actual_sha256,
                task.priority,
                task.queue_reason,
                task.created_at,
                task.updated_at,
                headers_json,
                task.install_after_download as i64,
                task.last_started_at,
            ])
            .map_err(|e| e.to_string())?;
            Ok(id as u64)
        }
        None => {
            let mut st = c
                .prepare_cached(
                    r#"INSERT INTO download_task
                       (dedup_key, kind, resource_id, resource_version,
                        app_id, app_name, version, file_name, url, file_path, total, received,
                        status, speed_bps, eta_sec, error, fail_kind, retries, server_meta,
                        expected_sha256, actual_sha256, priority, queue_reason, created_at,
                        updated_at, headers, install_after_download, last_started_at)
                       VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,
                               ?19,?20,?21,?22,?23,?24,?25,?26,?27,?28)"#,
                )
                .map_err(|e| e.to_string())?;
            st.execute(params![
                task.dedup_key,
                task.kind,
                task.resource_id,
                task.resource_version,
                task.app_id,
                task.app_name,
                task.version,
                task.file_name,
                task.url,
                task.file_path,
                task.total as i64,
                task.received as i64,
                task.status.as_i32(),
                task.speed_bps as i64,
                task.eta_sec.map(|v| v as i64),
                task.error,
                fail_kind,
                task.retries as i64,
                server_meta,
                task.expected_sha256,
                task.actual_sha256,
                task.priority,
                task.queue_reason,
                task.created_at,
                task.updated_at,
                headers_json,
                task.install_after_download as i64,
                task.last_started_at,
            ])
            .map_err(|e| e.to_string())?;
            Ok(c.last_insert_rowid() as u64)
        }
    }
}

/// 事务内增量 diff 持久化分段：仅写入变化行、插入新行、删除消失行。
///
/// 高频进度持久化下避免每轮全量 DELETE+INSERT 造成的写放大与 WAL 膨胀。
pub fn save_segments(conn: &SharedConn, task_id: u64, segments: &[Segment]) -> Result<(), String> {
    use std::collections::{HashMap, HashSet};

    let mut c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let tx = c.transaction().map_err(|e| e.to_string())?;
    {
        let mut existing: HashMap<u32, Segment> = HashMap::with_capacity(segments.len());
        {
            let mut st = tx
                .prepare_cached(
                    "SELECT idx, start_byte, end_byte, received, done FROM download_segment
                     WHERE task_id=?1",
                )
                .map_err(|e| e.to_string())?;
            let rows = st
                .query_map(params![task_id as i64], |r| {
                    Ok(Segment {
                        index: r.get::<_, i64>(0)? as u32,
                        start_byte: r.get::<_, i64>(1)? as u64,
                        end_byte: r.get::<_, i64>(2)? as u64,
                        received: r.get::<_, i64>(3)? as u64,
                        done: r.get::<_, i64>(4)? != 0,
                    })
                })
                .map_err(|e| e.to_string())?;
            for r in rows {
                let seg = r.map_err(|e| e.to_string())?;
                existing.insert(seg.index, seg);
            }
        }

        let mut incoming: HashSet<u32> = HashSet::with_capacity(segments.len());
        for s in segments {
            incoming.insert(s.index);
            let old = existing.get(&s.index).cloned();
            match old {
                Some(old) => {
                    if old != *s {
                        let mut st = tx
                            .prepare_cached(
                                "UPDATE download_segment
                                 SET start_byte=?3, end_byte=?4, received=?5, done=?6
                                 WHERE task_id=?1 AND idx=?2",
                            )
                            .map_err(|e| e.to_string())?;
                        st.execute(params![
                            task_id as i64,
                            s.index as i64,
                            s.start_byte as i64,
                            s.end_byte as i64,
                            s.received as i64,
                            if s.done { 1 } else { 0 },
                        ])
                        .map_err(|e| e.to_string())?;
                        existing.insert(s.index, s.clone());
                    }
                }
                None => {
                    let mut st = tx
                        .prepare_cached(
                            "INSERT INTO download_segment
                             (task_id, idx, start_byte, end_byte, received, done)
                             VALUES (?1,?2,?3,?4,?5,?6)",
                        )
                        .map_err(|e| e.to_string())?;
                    st.execute(params![
                        task_id as i64,
                        s.index as i64,
                        s.start_byte as i64,
                        s.end_byte as i64,
                        s.received as i64,
                        if s.done { 1 } else { 0 },
                    ])
                    .map_err(|e| e.to_string())?;
                    existing.insert(s.index, s.clone());
                }
            }
        }

        // 删除本轮快照中已消失的分段行。
        let mut removed: Vec<u32> = existing
            .keys()
            .copied()
            .filter(|idx| !incoming.contains(idx))
            .collect();
        removed.sort_unstable();
        for idx in removed {
            let mut st = tx
                .prepare_cached("DELETE FROM download_segment WHERE task_id=?1 AND idx=?2")
                .map_err(|e| e.to_string())?;
            st.execute(params![task_id as i64, idx as i64])
                .map_err(|e| e.to_string())?;
        }
    }
    tx.commit().map_err(|e| e.to_string())
}

fn load_segments(c: &Connection, task_id: i64) -> Result<Vec<Segment>, String> {
    let mut st = c
        .prepare_cached(
            "SELECT idx, start_byte, end_byte, received, done FROM download_segment
             WHERE task_id=?1 ORDER BY idx ASC",
        )
        .map_err(|e| e.to_string())?;
    let rows = st
        .query_map(params![task_id], |r| {
            Ok(Segment {
                index: r.get::<_, i64>(0)? as u32,
                start_byte: r.get::<_, i64>(1)? as u64,
                end_byte: r.get::<_, i64>(2)? as u64,
                received: r.get::<_, i64>(3)? as u64,
                done: r.get::<_, i64>(4)? != 0,
            })
        })
        .map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r.map_err(|e| e.to_string())?);
    }
    Ok(out)
}

const TASK_COLUMNS: &str = "id, app_id, app_name, version, file_name, url, file_path, total, received,
     status, speed_bps, eta_sec, error, fail_kind, retries, server_meta, expected_sha256,
     actual_sha256, priority, queue_reason, created_at, updated_at,
     dedup_key, kind, resource_id, resource_version, headers, install_after_download, last_started_at";

fn row_to_task(r: &rusqlite::Row<'_>) -> rusqlite::Result<Task> {
    let fail_kind_raw: Option<String> = r.get(13)?;
    let server_meta_raw: Option<String> = r.get(15)?;
    Ok(Task {
        id: r.get::<_, i64>(0)? as u64,
        app_id: r.get(1)?,
        app_name: r.get(2)?,
        version: r.get(3)?,
        file_name: r.get(4)?,
        url: r.get(5)?,
        file_path: r.get(6)?,
        total: r.get::<_, i64>(7)? as u64,
        received: r.get::<_, i64>(8)? as u64,
        status: TaskStatus::from_i32(r.get::<_, i64>(9)? as i32),
        speed_bps: r.get::<_, i64>(10)? as u64,
        eta_sec: r.get::<_, Option<i64>>(11)?.map(|v| v as u64),
        error: r.get(12)?,
        fail_kind: fail_kind_raw.and_then(|s| serde_json::from_str::<FailKind>(&s).ok()),
        retries: r.get::<_, i64>(14)? as u32,
        server_meta: server_meta_raw
            .and_then(|s| serde_json::from_str::<ServerMeta>(&s).ok())
            .unwrap_or_default(),
        expected_sha256: r.get(16)?,
        actual_sha256: r.get(17)?,
        priority: r.get::<_, i64>(18)? as i32,
        queue_reason: r.get(19)?,
        created_at: r.get(20)?,
        updated_at: r.get(21)?,
        dedup_key: r.get(22)?,
        install_after_download: r.get::<_, i64>(27)? != 0,
        last_started_at: r.get(28)?,
        kind: r.get(23)?,
        resource_id: r.get(24)?,
        resource_version: r.get(25)?,
        headers: r
            .get::<_, String>(26)
            .ok()
            .and_then(|s| serde_json::from_str::<Vec<(String, String)>>(&s).ok())
            .unwrap_or_default(),
        segments: Vec::new(),
    })
}

pub fn get_task(conn: &SharedConn, id: u64) -> Result<Option<Task>, String> {
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let sql = format!("SELECT {TASK_COLUMNS} FROM download_task WHERE id=?1");
    let mut task = {
        let mut st = c.prepare_cached(&sql).map_err(|e| e.to_string())?;
        st.query_row(params![id as i64], row_to_task)
            .optional()
            .map_err(|e| e.to_string())?
    };
    if let Some(t) = task.as_mut() {
        t.segments = load_segments(&c, id as i64)?;
    }
    Ok(task)
}

/// 清空某任务的全部分段记录（`replace` 策略 / 服务端变更后重新开始时用）。
pub fn clear_segments(conn: &SharedConn, task_id: u64) -> Result<(), String> {
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let mut st = c
        .prepare_cached("DELETE FROM download_segment WHERE task_id=?1")
        .map_err(|e| e.to_string())?;
    st.execute(params![task_id as i64])
        .map_err(|e| e.to_string())?;
    Ok(())
}

/// 按逻辑唯一键查任务（判重的唯一入口）。
pub fn find_by_dedup_key(conn: &SharedConn, dedup_key: &str) -> Result<Option<Task>, String> {
    let id: Option<i64> = {
        let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let mut st = c
            .prepare_cached("SELECT id FROM download_task WHERE dedup_key=?1 LIMIT 1")
            .map_err(|e| e.to_string())?;
        st.query_row(params![dedup_key], |r| r.get(0))
            .optional()
            .map_err(|e| e.to_string())?
    };
    match id {
        Some(id) => get_task(conn, id as u64),
        None => Ok(None),
    }
}

/// 查"占用同一落盘路径的活动任务"（排除自身）。
///
/// 这是**正确性**约束的查询面：两个活动任务写同一路径必然互相破坏，
/// schema 层用 `ux_download_task_active_dest` 兜底，这里用于给出更友好的错误。
pub fn find_active_by_dest(
    conn: &SharedConn,
    file_path: &str,
    exclude_id: Option<u64>,
) -> Result<Option<Task>, String> {
    let id: Option<i64> = {
        let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let mut st = c
            .prepare_cached(
                "SELECT id FROM download_task WHERE file_path=?1 AND status IN (0,1,2) AND id != ?2 LIMIT 1",
            )
            .map_err(|e| e.to_string())?;
        st.query_row(
            params![file_path, exclude_id.unwrap_or(0) as i64],
            |r| r.get(0),
        )
        .optional()
        .map_err(|e| e.to_string())?
    };
    match id {
        Some(id) => get_task(conn, id as u64),
        None => Ok(None),
    }
}

/// 列表查询。[status_filter] 为空 = 全部；按优先级与创建时间排序（面板顺序稳定）。
///
/// status 过滤下推到 SQL（走 `ix_download_task_status` / 主键扫描），
/// 分段用批量 IN 查询一次加载，消除逐任务 N+1。
pub fn list_tasks(conn: &SharedConn, status_filter: &[TaskStatus]) -> Result<Vec<Task>, String> {
    use std::collections::HashMap;

    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let mut out = if status_filter.is_empty() {
        let sql = format!("SELECT {TASK_COLUMNS} FROM download_task ORDER BY priority DESC, id ASC");
        let mut st = c.prepare_cached(&sql).map_err(|e| e.to_string())?;
        let rows = st.query_map([], row_to_task).map_err(|e| e.to_string())?;
        let mut v = Vec::new();
        for r in rows {
            v.push(r.map_err(|e| e.to_string())?);
        }
        v
    } else {
        let mut statuses: Vec<i32> = status_filter.iter().map(|s| s.as_i32()).collect();
        statuses.sort_unstable();
        statuses.dedup();
        let placeholders = std::iter::repeat("?")
            .take(statuses.len())
            .collect::<Vec<_>>()
            .join(",");
        let sql = format!(
            "SELECT {TASK_COLUMNS} FROM download_task WHERE status IN ({placeholders}) ORDER BY priority DESC, id ASC"
        );
        let mut st = c.prepare_cached(&sql).map_err(|e| e.to_string())?;
        let rows = st
            .query_map(
                rusqlite::params_from_iter(statuses.iter()),
                row_to_task,
            )
            .map_err(|e| e.to_string())?;
        let mut v = Vec::new();
        for r in rows {
            v.push(r.map_err(|e| e.to_string())?);
        }
        v
    };

    if out.is_empty() {
        return Ok(out);
    }

    let id_to_pos: HashMap<i64, usize> = out
        .iter()
        .enumerate()
        .map(|(i, t)| (t.id as i64, i))
        .collect();
    let ids: Vec<i64> = out.iter().map(|t| t.id as i64).collect();
    // SQLite 默认变量上限 999：分批 500 保证安全且通常只需一次查询。
    for chunk in ids.chunks(500) {
        let placeholders = std::iter::repeat("?")
            .take(chunk.len())
            .collect::<Vec<_>>()
            .join(",");
        let sql = format!(
            "SELECT task_id, idx, start_byte, end_byte, received, done
             FROM download_segment
             WHERE task_id IN ({placeholders})
             ORDER BY task_id ASC, idx ASC"
        );
        let mut st = c.prepare_cached(&sql).map_err(|e| e.to_string())?;
        let rows = st
            .query_map(rusqlite::params_from_iter(chunk.iter()), |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    Segment {
                        index: r.get::<_, i64>(1)? as u32,
                        start_byte: r.get::<_, i64>(2)? as u64,
                        end_byte: r.get::<_, i64>(3)? as u64,
                        received: r.get::<_, i64>(4)? as u64,
                        done: r.get::<_, i64>(5)? != 0,
                    },
                ))
            })
            .map_err(|e| e.to_string())?;
        for row in rows {
            let (task_id, seg) = row.map_err(|e| e.to_string())?;
            if let Some(&pos) = id_to_pos.get(&task_id) {
                out[pos].segments.push(seg);
            }
        }
    }
    Ok(out)
}

/// 各状态任务数（供 `download.stats` 直接 SQL 聚合，避免全量加载任务/分段）。
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct StatusCounts {
    pub queued: usize,
    pub connecting: usize,
    pub downloading: usize,
    pub paused: usize,
    pub completed: usize,
    pub failed: usize,
    pub cancelled: usize,
}

pub fn status_counts(conn: &SharedConn) -> Result<StatusCounts, String> {
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let mut st = c
        .prepare_cached("SELECT status, COUNT(*) FROM download_task GROUP BY status")
        .map_err(|e| e.to_string())?;
    let rows = st
        .query_map([], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?))
        })
        .map_err(|e| e.to_string())?;
    let mut counts = StatusCounts::default();
    for row in rows {
        let (status, n) = row.map_err(|e| e.to_string())?;
        let n = n.max(0) as usize;
        match status {
            v if v == TaskStatus::Queued.as_i32() as i64 => counts.queued = n,
            v if v == TaskStatus::Connecting.as_i32() as i64 => counts.connecting = n,
            v if v == TaskStatus::Downloading.as_i32() as i64 => counts.downloading = n,
            v if v == TaskStatus::Paused.as_i32() as i64 => counts.paused = n,
            v if v == TaskStatus::Completed.as_i32() as i64 => counts.completed = n,
            v if v == TaskStatus::Failed.as_i32() as i64 => counts.failed = n,
            v if v == TaskStatus::Cancelled.as_i32() as i64 => counts.cancelled = n,
            _ => {}
        }
    }
    Ok(counts)
}

pub fn delete_task(conn: &SharedConn, id: u64) -> Result<(), String> {
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    {
        let mut st = c
            .prepare_cached("DELETE FROM download_task WHERE id=?1")
            .map_err(|e| e.to_string())?;
        st.execute(params![id as i64])
            .map_err(|e| e.to_string())?;
    }
    // foreign_keys ON 时 ON DELETE CASCADE 已清理；显式再删一次兼容旧连接配置。
    let mut st = c
        .prepare_cached("DELETE FROM download_segment WHERE task_id=?1")
        .map_err(|e| e.to_string())?;
    let _ = st.execute(params![id as i64]);
    Ok(())
}

/// 进度类字段的窄更新（高频路径，避免整行重写的写放大）。
pub fn update_progress(
    conn: &SharedConn,
    id: u64,
    received: u64,
    total: u64,
    speed_bps: u64,
    eta_sec: Option<u64>,
    status: TaskStatus,
    updated_at: i64,
) -> Result<(), String> {
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let mut st = c
        .prepare_cached(
            "UPDATE download_task SET received=?2, total=?3, speed_bps=?4, eta_sec=?5, status=?6, updated_at=?7 WHERE id=?1",
        )
        .map_err(|e| e.to_string())?;
    st.execute(params![
        id as i64,
        received as i64,
        total as i64,
        speed_bps as i64,
        eta_sec.map(|v| v as i64),
        status.as_i32(),
        updated_at
    ])
    .map_err(|e| e.to_string())?;
    Ok(())
}

/// 崩溃恢复：进程重启后 `downloading`/`connecting` 已无实际执行者。
///
/// 工业做法是**不静默续跑**（用户可能不想要流量），统一降级为 `paused` 并注明原因，
/// 由用户决定是否恢复；`queued` 保持排队，模块初始化后会被调度器重新拾起。
pub fn recover_after_restart(conn: &SharedConn) -> Result<(usize, usize), String> {
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let now = crate::model::now_ms();
    let paused = {
        let mut st = c
            .prepare_cached(
                "UPDATE download_task SET status=?1, speed_bps=0, eta_sec=NULL, queue_reason=?2, updated_at=?3
                 WHERE status IN (?4, ?5)",
            )
            .map_err(|e| e.to_string())?;
        st.execute(params![
            TaskStatus::Paused.as_i32(),
            "应用重启，已暂停（可手动继续）",
            now,
            TaskStatus::Downloading.as_i32(),
            TaskStatus::Connecting.as_i32(),
        ])
        .map_err(|e| e.to_string())?
    };
    let queued = {
        let mut st = c
            .prepare_cached("SELECT COUNT(*) FROM download_task WHERE status=?1")
            .map_err(|e| e.to_string())?;
        st.query_row(params![TaskStatus::Queued.as_i32()], |r| r.get::<_, i64>(0))
            .map_err(|e| e.to_string())?
    };
    Ok((paused, queued.max(0) as usize))
}

pub fn dto_of(task: &Task) -> TaskDto {
    TaskDto::from(task)
}

/// 只刷新「最后开始时间」（重试/继续/重新下载时调用），避免整行重写。
pub fn touch_last_started_at(conn: &SharedConn, id: u64, now: i64) -> Result<(), String> {
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let mut st = c
        .prepare_cached("UPDATE download_task SET last_started_at=?2, updated_at=?2 WHERE id=?1")
        .map_err(|e| e.to_string())?;
    st.execute(params![id as i64, now])
        .map_err(|e| e.to_string())?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::now_ms;

    /// 造一条任务：判重键与 v1 的 (app, version, file) 等价，便于对照迁移语义。
    fn sample(app: &str, ver: &str, file: &str) -> Task {
        Task {
            id: 0,
            dedup_key: format!("app:{app}:{ver}:{file}"),
            app_id: app.into(),
            app_name: "app".into(),
            version: ver.into(),
            file_name: file.into(),
            url: "http://x/f.apk".into(),
            file_path: format!("/tmp/{file}"),
            total: 0,
            received: 0,
            status: TaskStatus::Queued,
            speed_bps: 0,
            eta_sec: None,
            error: None,
            fail_kind: None,
            retries: 0,
            segments: vec![],
            server_meta: ServerMeta::default(),
            expected_sha256: None,
            actual_sha256: None,
            priority: 0,
            queue_reason: None,
            created_at: now_ms(),
            updated_at: now_ms(),
            ..Default::default()
        }
    }

    #[test]
    fn upsert_same_key_collapses_to_one_row_keep_same_id() {
        let conn = open(":memory:").unwrap();
        let mut t = sample("com.a", "1.0", "a.apk");
        let id1 = upsert_task(&conn, &t).unwrap();
        // 同键再次插入（并发/重复点击场景）→ 必须收敛到同一行
        t.received = 500;
        t.status = TaskStatus::Downloading;
        let id2 = upsert_task(&conn, &t).unwrap();
        assert_eq!(id1, id2, "同键必须复用同一 id，不能新增行");

        let all = list_tasks(&conn, &[]).unwrap();
        assert_eq!(all.len(), 1, "唯一索引必须保证同一下载只有一行");
        assert_eq!(all[0].received, 500);
    }

    #[test]
    fn different_versions_are_independent_tasks_when_destinations_differ() {
        let conn = open(":memory:").unwrap();
        upsert_task(&conn, &sample("com.a", "1.0", "v1.apk")).unwrap();
        upsert_task(&conn, &sample("com.a", "2.0", "v2.apk")).unwrap();
        upsert_task(&conn, &sample("com.a", "1.0", "other.apk")).unwrap();
        assert_eq!(
            list_tasks(&conn, &[]).unwrap().len(),
            3,
            "不同版本/文件应是独立任务"
        );
    }

    /// 正确性兜底：同一落盘路径不允许两个**活动**任务（两个 writer 会互相破坏）。
    #[test]
    fn two_active_tasks_may_not_share_one_destination() {
        let conn = open(":memory:").unwrap();
        let mut first = sample("com.a", "1.0", "same.apk");
        first.status = TaskStatus::Downloading;
        let first_id = upsert_task(&conn, &first).unwrap();

        // 另一个版本指向同一落盘路径、同处活动态 → 必须被 schema 拦下
        let second = sample("com.a", "2.0", "same.apk");
        let err = upsert_task(&conn, &second).unwrap_err();
        assert!(err.contains("file_path"), "应由落盘路径唯一索引拦下：{err}");

        // 前一个进入终态后，同一路径可以再下（例如升级覆盖）——历史行保留
        let mut done = get_task(&conn, first_id).unwrap().unwrap();
        done.status = TaskStatus::Completed;
        upsert_task(&conn, &done).unwrap();
        upsert_task(&conn, &second).unwrap();
        assert_eq!(list_tasks(&conn, &[]).unwrap().len(), 2);
    }

    #[test]
    fn segments_roundtrip_and_replace() {
        let conn = open(":memory:").unwrap();
        let t = sample("com.a", "1.0", "a.apk");
        let id = upsert_task(&conn, &t).unwrap();
        let segs = vec![
            Segment { index: 0, start_byte: 0, end_byte: 99, received: 100, done: true },
            Segment { index: 1, start_byte: 100, end_byte: 199, received: 40, done: false },
        ];
        save_segments(&conn, id, &segs).unwrap();
        let got = get_task(&conn, id).unwrap().unwrap();
        assert_eq!(got.segments.len(), 2);
        assert!(got.segments[0].done);
        assert_eq!(got.segments[1].received, 40);

        // 再次保存必须整体替换（不是追加），否则分段会无限增长
        save_segments(&conn, id, &segs[..1]).unwrap();
        assert_eq!(get_task(&conn, id).unwrap().unwrap().segments.len(), 1);
    }

    #[test]
    fn recover_marks_running_as_paused_and_counts_queued() {
        let conn = open(":memory:").unwrap();
        let mut a = sample("com.a", "1", "a.apk");
        a.status = TaskStatus::Downloading;
        let mut b = sample("com.b", "1", "b.apk");
        b.status = TaskStatus::Connecting;
        let mut c = sample("com.c", "1", "c.apk");
        c.status = TaskStatus::Queued;
        upsert_task(&conn, &a).unwrap();
        upsert_task(&conn, &b).unwrap();
        upsert_task(&conn, &c).unwrap();

        let (paused, queued) = recover_after_restart(&conn).unwrap();
        assert_eq!(paused, 2, "downloading/connecting 应降级为 paused");
        assert_eq!(queued, 1, "queued 保持排队");

        let all = list_tasks(&conn, &[]).unwrap();
        assert!(all.iter().all(|t| t.status != TaskStatus::Downloading && t.status != TaskStatus::Connecting));
        assert!(all.iter().any(|t| t.status == TaskStatus::Paused));
    }

    #[test]
    fn delete_removes_segments_too() {
        let conn = open(":memory:").unwrap();
        let id = upsert_task(&conn, &sample("com.a", "1", "a.apk")).unwrap();
        save_segments(&conn, id, &[Segment { index: 0, start_byte: 0, end_byte: 9, received: 10, done: true }]).unwrap();
        delete_task(&conn, id).unwrap();
        assert!(get_task(&conn, id).unwrap().is_none());
        let c = conn.lock().unwrap();
        let n: i64 = c
            .query_row("SELECT COUNT(*) FROM download_segment WHERE task_id=?1", params![id as i64], |r| r.get(0))
            .unwrap();
        assert_eq!(n, 0, "删任务必须级联清分段行");
    }

    #[test]
    fn find_by_key_matches_unique_index_semantics() {
        let conn = open(":memory:").unwrap();
        upsert_task(&conn, &sample("com.a", "1", "a.apk")).unwrap();
        assert!(find_by_dedup_key(&conn, "app:com.a:1:a.apk").unwrap().is_some());
        assert!(find_by_dedup_key(&conn, "app:com.a:2:a.apk").unwrap().is_none());
    }

    #[test]
    fn high_frequency_progress_update_is_narrow() {
        let conn = open(":memory:").unwrap();
        let id = upsert_task(&conn, &sample("com.a", "1", "a.apk")).unwrap();
        update_progress(&conn, id, 1234, 5000, 4096, Some(12), TaskStatus::Downloading, now_ms()).unwrap();
        let t = get_task(&conn, id).unwrap().unwrap();
        assert_eq!(t.received, 1234);
        assert_eq!(t.total, 5000);
        // 窄更新不应该动其它字段
        assert_eq!(t.app_name, "app");
        assert_eq!(t.url, "http://x/f.apk");
    }

    #[test]
    fn upsert_update_refreshes_identity_and_v4_columns_in_one_row() {
        let conn = open(":memory:").unwrap();
        let mut t = sample("com.a", "1.0", "a.apk");
        t.created_at = 111;
        t.install_after_download = false;
        t.last_started_at = 222;
        let id = upsert_task(&conn, &t).unwrap();

        t.app_id = "com.a.new".into();
        t.version = "2.0".into();
        t.file_name = "a2.apk".into();
        t.created_at = 333;
        t.install_after_download = true;
        t.last_started_at = 444;
        t.updated_at = 555;
        let id2 = upsert_task(&conn, &t).unwrap();
        assert_eq!(id, id2, "同 dedup_key 更新应保留 id");

        let got = get_task(&conn, id).unwrap().unwrap();
        assert_eq!(got.app_id, "com.a.new");
        assert_eq!(got.version, "2.0");
        assert_eq!(got.file_name, "a2.apk");
        assert_eq!(got.created_at, 333);
        assert!(got.install_after_download);
        assert_eq!(got.last_started_at, 444);
        assert_eq!(got.updated_at, 555);
    }

    #[test]
    fn save_segments_incremental_diff_preserves_unchanged_rows_and_rowids() {
        let conn = open(":memory:").unwrap();
        let id = upsert_task(&conn, &sample("com.a", "1", "a.apk")).unwrap();
        let initial = vec![
            Segment { index: 0, start_byte: 0, end_byte: 99, received: 10, done: false },
            Segment { index: 1, start_byte: 100, end_byte: 199, received: 20, done: false },
            Segment { index: 2, start_byte: 200, end_byte: 299, received: 30, done: false },
        ];
        save_segments(&conn, id, &initial).unwrap();
        let rowids_before: std::collections::HashMap<i64, i64> = {
            let c = conn.lock().unwrap();
            let mut st = c
                .prepare("SELECT idx, rowid FROM download_segment WHERE task_id=?1")
                .unwrap();
            let rows = st
                .query_map(params![id as i64], |r| Ok((r.get(0)?, r.get(1)?)))
                .unwrap();
            rows.map(|r| r.unwrap()).collect()
        };

        // 0 不变、1 变化、2 删除、3 新增
        let next = vec![
            Segment { index: 0, start_byte: 0, end_byte: 99, received: 10, done: false },
            Segment { index: 1, start_byte: 100, end_byte: 199, received: 77, done: false },
            Segment { index: 3, start_byte: 300, end_byte: 399, received: 40, done: true },
        ];
        save_segments(&conn, id, &next).unwrap();

        let got = get_task(&conn, id).unwrap().unwrap();
        assert_eq!(got.segments, next, "增量写入后结果必须与快照完全一致");

        let rowids_after: std::collections::HashMap<i64, i64> = {
            let c = conn.lock().unwrap();
            let mut st = c
                .prepare("SELECT idx, rowid FROM download_segment WHERE task_id=?1")
                .unwrap();
            let rows = st
                .query_map(params![id as i64], |r| Ok((r.get(0)?, r.get(1)?)))
                .unwrap();
            rows.map(|r| r.unwrap()).collect()
        };
        assert_eq!(rowids_after.get(&0), rowids_before.get(&0), "未变化行不应被重写");
        assert_eq!(rowids_after.get(&1), rowids_before.get(&1), "变化行应原地 UPDATE 而非 DELETE+INSERT");
        assert!(!rowids_after.contains_key(&2), "消失段应被删除");
        assert!(rowids_after.contains_key(&3), "新段应被插入");

        // 清空快照应删除所有分段
        save_segments(&conn, id, &[]).unwrap();
        assert!(get_task(&conn, id).unwrap().unwrap().segments.is_empty());
    }

    #[test]
    fn list_tasks_filters_by_status_in_sql_and_loads_segments() {
        let conn = open(":memory:").unwrap();
        let mut a = sample("com.a", "1", "a.apk");
        a.status = TaskStatus::Paused;
        let mut b = sample("com.b", "1", "b.apk");
        b.status = TaskStatus::Downloading;
        let mut c = sample("com.c", "1", "c.apk");
        c.status = TaskStatus::Paused;
        let id_a = upsert_task(&conn, &a).unwrap();
        let id_b = upsert_task(&conn, &b).unwrap();
        let _ = upsert_task(&conn, &c).unwrap();
        save_segments(
            &conn,
            id_a,
            &[Segment { index: 0, start_byte: 0, end_byte: 9, received: 5, done: false }],
        )
        .unwrap();
        save_segments(
            &conn,
            id_b,
            &[
                Segment { index: 0, start_byte: 0, end_byte: 9, received: 10, done: true },
                Segment { index: 1, start_byte: 10, end_byte: 19, received: 1, done: false },
            ],
        )
        .unwrap();

        let paused = list_tasks(&conn, &[TaskStatus::Paused]).unwrap();
        assert_eq!(paused.len(), 2);
        assert!(paused.iter().all(|t| t.status == TaskStatus::Paused));
        let a_row = paused.iter().find(|t| t.id == id_a).unwrap();
        assert_eq!(a_row.segments.len(), 1);
        assert_eq!(a_row.segments[0].received, 5);

        let downloading = list_tasks(&conn, &[TaskStatus::Downloading]).unwrap();
        assert_eq!(downloading.len(), 1);
        assert_eq!(downloading[0].id, id_b);
        assert_eq!(downloading[0].segments.len(), 2);
        assert_eq!(downloading[0].segments[1].index, 1);

        let mixed = list_tasks(&conn, &[TaskStatus::Paused, TaskStatus::Downloading]).unwrap();
        assert_eq!(mixed.len(), 3);
        let none = list_tasks(&conn, &[TaskStatus::Completed]).unwrap();
        assert!(none.is_empty());
    }

    #[test]
    fn status_counts_groups_all_statuses() {
        let conn = open(":memory:").unwrap();
        let statuses = [
            TaskStatus::Queued,
            TaskStatus::Queued,
            TaskStatus::Connecting,
            TaskStatus::Downloading,
            TaskStatus::Paused,
            TaskStatus::Completed,
            TaskStatus::Completed,
            TaskStatus::Failed,
            TaskStatus::Cancelled,
        ];
        for (i, status) in statuses.iter().enumerate() {
            let mut t = sample("com.a", &format!("{i}"), &format!("f{i}.apk"));
            t.status = *status;
            upsert_task(&conn, &t).unwrap();
        }
        let counts = status_counts(&conn).unwrap();
        assert_eq!(counts.queued, 2);
        assert_eq!(counts.connecting, 1);
        assert_eq!(counts.downloading, 1);
        assert_eq!(counts.paused, 1);
        assert_eq!(counts.completed, 2);
        assert_eq!(counts.failed, 1);
        assert_eq!(counts.cancelled, 1);
    }

    #[test]
    fn open_applies_pragmas_and_schema_version() {
        let conn = open(":memory:").unwrap();
        let c = conn.lock().unwrap();
        let busy_timeout: i64 = c
            .query_row("PRAGMA busy_timeout", [], |r| r.get(0))
            .unwrap();
        assert!(busy_timeout > 0, "busy_timeout 应生效");
        let autocheckpoint: i64 = c
            .query_row("PRAGMA wal_autocheckpoint", [], |r| r.get(0))
            .unwrap();
        assert!(autocheckpoint > 0, "wal_autocheckpoint 应生效");
        let foreign_keys: i64 = c
            .query_row("PRAGMA foreign_keys", [], |r| r.get(0))
            .unwrap();
        assert_eq!(foreign_keys, 1);
        let ver: i32 = c
            .query_row("PRAGMA user_version", [], |r| r.get(0))
            .unwrap();
        assert_eq!(ver, SCHEMA_VERSION);
    }

    fn create_v1_schema(c: &Connection) {
        c.execute_batch(
            r#"
            CREATE TABLE download_task (
                id              INTEGER PRIMARY KEY AUTOINCREMENT,
                app_id          TEXT    NOT NULL,
                app_name        TEXT    NOT NULL,
                version         TEXT    NOT NULL,
                file_name       TEXT    NOT NULL,
                url             TEXT    NOT NULL,
                file_path       TEXT    NOT NULL,
                total           INTEGER NOT NULL DEFAULT 0,
                received        INTEGER NOT NULL DEFAULT 0,
                status          INTEGER NOT NULL,
                speed_bps       INTEGER NOT NULL DEFAULT 0,
                eta_sec         INTEGER,
                error           TEXT,
                fail_kind       TEXT,
                retries         INTEGER NOT NULL DEFAULT 0,
                server_meta     TEXT,
                expected_sha256 TEXT,
                actual_sha256   TEXT,
                priority        INTEGER NOT NULL DEFAULT 0,
                queue_reason    TEXT,
                created_at      INTEGER NOT NULL,
                updated_at      INTEGER NOT NULL
            );
            CREATE UNIQUE INDEX ux_download_task_key
                ON download_task(app_id, version, file_name);
            CREATE INDEX ix_download_task_status
                ON download_task(status, priority DESC, id ASC);
            CREATE TABLE download_segment (
                task_id    INTEGER NOT NULL,
                idx        INTEGER NOT NULL,
                start_byte INTEGER NOT NULL,
                end_byte   INTEGER NOT NULL,
                received   INTEGER NOT NULL DEFAULT 0,
                done       INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (task_id, idx),
                FOREIGN KEY (task_id) REFERENCES download_task(id) ON DELETE CASCADE
            );
            "#,
        )
        .unwrap();
    }

    #[test]
    fn migrate_repairs_partial_v1_v4_half_migrated_database() {
        let conn = Connection::open_in_memory().unwrap();
        create_v1_schema(&conn);
        // 模拟旧版 v4 先于 v2 执行后中途失败：v4 列已加、user_version 仍为 0。
        conn.execute_batch(
            "ALTER TABLE download_task ADD COLUMN install_after_download INTEGER NOT NULL DEFAULT 0;
             ALTER TABLE download_task ADD COLUMN last_started_at INTEGER NOT NULL DEFAULT 0;",
        )
        .unwrap();
        conn.execute(
            "INSERT INTO download_task
             (app_id, app_name, version, file_name, url, file_path, status, created_at, updated_at)
             VALUES ('com.a','App','1.0','a.apk','http://x/a','/tmp/a',5, 12345, 12345)",
            [],
        )
        .unwrap();

        migrate(&conn).unwrap();

        let ver: i32 = conn
            .query_row("PRAGMA user_version", [], |r| r.get(0))
            .unwrap();
        assert_eq!(ver, SCHEMA_VERSION);
        for col in [
            "dedup_key",
            "kind",
            "resource_id",
            "resource_version",
            "headers",
            "install_after_download",
            "last_started_at",
        ] {
            let n: i64 = conn
                .query_row(
                    "SELECT COUNT(*) FROM pragma_table_info('download_task') WHERE name=?1",
                    params![col],
                    |r| r.get(0),
                )
                .unwrap();
            assert_eq!(n, 1, "迁移后缺少列 {col}");
        }
        let (dedup, last_started): (String, i64) = conn
            .query_row(
                "SELECT dedup_key, last_started_at FROM download_task LIMIT 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(dedup, "app:com.a:1.0:a.apk");
        assert_eq!(last_started, 12345, "v4 回填应按 created_at 补齐");
    }

    #[test]
    fn migrate_failure_rolls_back_atomically() {
        let conn = Connection::open_in_memory().unwrap();
        // 制造 v2 创建索引阶段的失败（同名对象冲突），验证 v1 建表与加列一并回滚。
        conn.execute_batch("CREATE TABLE ux_download_task_active_dest (x INTEGER);")
            .unwrap();
        let err = migrate(&conn).unwrap_err();
        assert!(err.contains("migration"), "应返回明确迁移错误: {err}");

        let ver: i32 = conn
            .query_row("PRAGMA user_version", [], |r| r.get(0))
            .unwrap();
        assert_eq!(ver, 0, "失败不得推进 user_version");
        let seg_table: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='download_segment'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(seg_table, 0, "事务回滚应撤销 v1 创建的分段表");
        let headers_col: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM pragma_table_info('download_task') WHERE name='headers'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(headers_col, 0, "事务回滚应撤销已添加的列");
    }
}
