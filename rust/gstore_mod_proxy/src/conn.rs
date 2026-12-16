//! Active-connection tracking for `conn.list` / `conn.close` (Todo 10).
//!
//! meow owns the byte accounting and the connection lifecycle: every TCP flow
//! is inserted into `meow_tunnel::statistics::Statistics::connections` (a live
//! `DashMap<Uuid, ConnectionInfo>`) by `tcp::route_inbound_tcp`, its counters
//! are bumped by the relay, and its entry is removed when the `ConnectionGuard`
//! drops. This module does **not** reimplement any of that. It keeps a bounded
//! projection of the live table so `conn.list` returns a stable, capped list
//! with the fields the UI needs (start time included) and `conn.close` can
//! signal a flow.
//!
//! Bound policy: the projection is rebuilt from meow's live table on every
//! `conn.list`, reusing already-parsed start times, and is capped at
//! [`CONN_TRACK_CAP`]. If more than the cap are live, the **oldest-started**
//! entries are dropped from the projection (meow still accounts their bytes);
//! `conn.list` is therefore a bounded view, never unbounded memory.
//!
//! ## Todo 17 — list/close control contract
//!
//! * `conn.list` is **paginated** (`offset`/`limit`) and **filterable** by
//!   `domain` (case-insensitive substring) and `outbound` (case-insensitive
//!   exact). Order is stable: newest `startedAtMs` first, ties broken by `id`
//!   ascending, so a paged read never skips or duplicates a row.
//! * `conn.close(id)` is **idempotent**: a live id is signalled and reports
//!   `closed: true`; an id this module has already seen closed reports
//!   `closed: false, alreadyClosed: true` with no error; an id this module has
//!   never tracked is `PROXY_CONN_NOT_FOUND` (404). It never panics — the
//!   mechanism is meow's `Statistics::close_connection`, which only removes the
//!   entry and drops its counter guard (it cannot crash the relay loop).
//! * Connection ids are meow's opaque v4 **UUID strings** (`ConnectionInfo.id`).
//!   No raw pointers and no `&ConnectionInfo` are ever exposed across the ABI.
//! * Explicit `conn.close` / `conn.close_all` emit one `proxy.conn` event each
//!   (control-plane, user-triggered). The steady open/close stream is **not**
//!   streamed per connection: the module event ring holds only 100 entries
//!   (`event_bridge.rs:21`; the host task-stream ring's 128 is a separate
//!   channel, `task_bridge.rs:65`); it is folded
//!   into the throttled `proxy.stats` snapshot ([`crate::stats`]) and the
//!   `log.get` ring instead.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{Mutex, OnceLock};

use gstore_contract::error::{ModuleError, StatusCode};
use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::logging::{self, ConnectionLog, LogLevel};
use crate::nodes::ERR_NOT_CONFIGURED;

/// Hard cap on the projected connection list. Mirrors the host's 100-entry
/// event ring philosophy scaled for a live connection table.
pub(crate) const CONN_TRACK_CAP: usize = 1024;
/// Default page size for `conn.list` when no `limit` is supplied.
pub(crate) const DEFAULT_LIST_LIMIT: usize = 256;
/// Bound on the recently-closed id tombstone: enough to answer an idempotent
/// `conn.close` retry without growing memory with connection churn.
pub(crate) const CONN_TOMBSTONE_CAP: usize = 1024;
/// Domain error code for `conn.close` on an id this module has never tracked.
pub(crate) const ERR_CONN_NOT_FOUND: &str = "PROXY_CONN_NOT_FOUND";

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ConnRecord {
    pub id: String,
    pub src: String,
    /// Legacy `host:port` string. Kept **byte-identical** to the pre-T3 shape
    /// (`format!("{ip}:{port}")` when `dst_ip` is known, else
    /// `Metadata::remote_address()`): `API.md §2.10` and every existing fixture
    /// depend on it, so no IPv6 brackets are ever added here.
    pub dst: String,
    /// Bare destination IP taken **directly** from `metadata.dst_ip` (empty when
    /// the metadata has none). IPv6 is bare — never bracketed — because this is
    /// the structured companion to `dst`, not a re-parse of it. Internal-only:
    /// not serialized into `conn.list`, so the `API.md §2.10` `ConnInfo` shape
    /// stays byte-identical (the request projection reads the Rust field).
    #[serde(skip_serializing)]
    pub dst_ip: String,
    /// Destination port taken directly from `metadata.dst_port`. Internal-only,
    /// like `dst_ip`.
    #[serde(skip_serializing)]
    pub dst_port: u16,
    pub domain: String,
    /// `"tcp"` | `"udp"`, taken directly from `metadata.network`. Production
    /// capture is TCP ONLY (meow `Statistics::connections` is filled only by the
    /// TCP path, `API.md §2.10` says "Only TCP flows are tracked"); the field
    /// stays generic so the `from_info` mapping is spec-complete for UDP too.
    pub network: String,
    pub rule: String,
    pub rule_payload: String,
    pub outbound: String,
    pub started_at_ms: u64,
    pub upload_bytes: i64,
    pub download_bytes: i64,
}

struct ConnStore {
    map: HashMap<String, ConnRecord>,
    closed: VecDeque<String>,
    closed_set: HashSet<String>,
}

impl ConnStore {
    fn fresh() -> Self {
        Self {
            map: HashMap::new(),
            closed: VecDeque::new(),
            closed_set: HashSet::new(),
        }
    }

    #[cfg(test)]
    fn clear(&mut self) {
        self.map.clear();
        self.closed.clear();
        self.closed_set.clear();
    }

    fn mark_closed(&mut self, id: &str) {
        if !self.closed_set.insert(id.to_string()) {
            return;
        }
        self.closed.push_back(id.to_string());
        while self.closed.len() > CONN_TOMBSTONE_CAP {
            if let Some(old) = self.closed.pop_front() {
                self.closed_set.remove(&old);
            }
        }
    }

    fn is_recently_closed(&self, id: &str) -> bool {
        self.closed_set.contains(id)
    }
}

static CONN_STORE: OnceLock<Mutex<ConnStore>> = OnceLock::new();

fn store() -> &'static Mutex<ConnStore> {
    CONN_STORE.get_or_init(|| Mutex::new(ConnStore::fresh()))
}

#[cfg(test)]
pub(crate) fn reset_for_tests() {
    store()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .clear();
}

fn parse_rfc3339_ms(start: &str) -> u64 {
    use time::format_description::well_known::Rfc3339;
    time::OffsetDateTime::parse(start, &Rfc3339)
        .ok()
        .map(|dt| (dt.unix_timestamp_nanos() / 1_000_000).max(0) as u64)
        .unwrap_or(0)
}

/// meow 0.31 reports a connection's matched rule by mihomo's display name
/// (`DomainSuffix`, `Match`, …). GStore's frozen wire contract uses the config
/// spelling (`DOMAIN-SUFFIX`, `MATCH`, …), so normalize known rule types back
/// to `RuleType::as_str`; unknown/custom names pass through untouched.
fn wire_rule_name(raw: &str) -> &str {
    meow_common::RuleType::from_mihomo_name(raw)
        .map(|rule_type| rule_type.as_str())
        .unwrap_or(raw)
}

fn from_info(info: &meow_tunnel::statistics::ConnectionInfo, started_at_ms: u64) -> ConnRecord {
    let metadata = &info.metadata;
    let dst = match metadata.dst_ip {
        Some(ip) => format!("{ip}:{}", metadata.dst_port),
        None => metadata.remote_address().to_string(),
    };
    ConnRecord {
        id: info.id.to_string(),
        src: metadata.source_address().to_string(),
        dst,
        dst_ip: metadata
            .dst_ip
            .map(|ip| ip.to_string())
            .unwrap_or_default(),
        dst_port: metadata.dst_port,
        domain: metadata.rule_host().to_string(),
        network: metadata.network.to_string(),
        rule: wire_rule_name(info.rule.as_str()).to_string(),
        rule_payload: info.rule_payload.to_string(),
        outbound: info
            .chains
            .first()
            .map(ToString::to_string)
            .unwrap_or_else(|| "DIRECT".to_string()),
        started_at_ms,
        upload_bytes: info.counters.upload_bytes(),
        download_bytes: info.counters.download_bytes(),
    }
}

/// Incrementally refresh an existing projection row from live meow metadata:
/// reuse the already-formatted strings unless the source field actually
/// changed, and always copy the current byte counters. No per-tick formatting
/// allocation in the steady state (`scratch` is reused by the caller).
fn update_existing_record(
    record: &mut ConnRecord,
    info: &meow_tunnel::statistics::ConnectionInfo,
    scratch: &mut String,
) {
    use std::fmt::Write as _;

    let metadata = &info.metadata;

    if metadata.source_address() != record.src.as_str() {
        record.src.clear();
        let _ = write!(record.src, "{}", metadata.source_address());
    }

    let dst_ip_changed = match metadata.dst_ip {
        Some(ip) => record
            .dst_ip
            .parse::<std::net::IpAddr>()
            .map(|existing| existing != ip)
            .unwrap_or(true),
        None => !record.dst_ip.is_empty(),
    };
    if dst_ip_changed {
        record.dst_ip.clear();
        if let Some(ip) = metadata.dst_ip {
            let _ = write!(record.dst_ip, "{ip}");
        }
    }

    if record.dst_port != metadata.dst_port {
        record.dst_port = metadata.dst_port;
    }

    match metadata.dst_ip {
        Some(ip) => {
            scratch.clear();
            let _ = write!(scratch, "{ip}:{}", metadata.dst_port);
            if record.dst.as_str() != scratch.as_str() {
                record.dst.clear();
                record.dst.push_str(scratch);
            }
        }
        None => {
            if metadata.remote_address() != record.dst.as_str() {
                record.dst.clear();
                let _ = write!(record.dst, "{}", metadata.remote_address());
            }
        }
    }

    let domain = metadata.rule_host();
    if record.domain.as_str() != domain {
        record.domain.clear();
        record.domain.push_str(domain);
    }

    let network = match metadata.network {
        meow_common::Network::Tcp => "tcp",
        meow_common::Network::Udp => "udp",
    };
    if record.network.as_str() != network {
        record.network.clear();
        record.network.push_str(network);
    }

    let rule = wire_rule_name(info.rule.as_str());
    if record.rule.as_str() != rule {
        record.rule.clear();
        record.rule.push_str(rule);
    }
    if record.rule_payload.as_str() != info.rule_payload.as_str() {
        record.rule_payload.clear();
        record.rule_payload.push_str(info.rule_payload.as_str());
    }
    let outbound = info
        .chains
        .first()
        .map(|chain| chain.as_ref())
        .unwrap_or("DIRECT");
    if record.outbound.as_str() != outbound {
        record.outbound.clear();
        record.outbound.push_str(outbound);
    }

    record.upload_bytes = info.counters.upload_bytes();
    record.download_bytes = info.counters.download_bytes();
}

/// The projection diff produced by [`sync_full`]: the current bounded view plus
/// the connections that disappeared since the last sync.
pub(crate) struct SyncOutcome {
    pub live: Vec<ConnRecord>,
    pub closed: Vec<ConnRecord>,
}

/// True when `conn_id` is still present in meow's live connection table. A
/// missing/odd id (not a UUID) is treated as gone — never a panic.
fn is_live_in_meow(stats: &meow_tunnel::Statistics, conn_id: &str) -> bool {
    uuid::Uuid::parse_str(conn_id)
        .ok()
        .map(|id| stats.connections.contains_key(&id))
        .unwrap_or(false)
}

/// Rebuild the bounded projection from meow's live connection table and return
/// the records together with the open/close transitions.
///
/// Todo 15: the transition diff is the connection-log source — a record that
/// appears is an `open`, one that disappeared is a `close` (duration from its
/// start time). Logging happens **after** the store lock is released. Todo 16
/// folds the same diff into its per-domain aggregate.
///
/// Todo 2: a record that leaves the **bounded projection** while still live in
/// meow (evicted by [`CONN_TRACK_CAP`]) is NOT a close — it is marked `stale`
/// and remembered in the request store's `stale_live` set, so a later re-entry
/// does not fabricate a duplicate open and only a true departure writes the
/// single terminal close.
pub(crate) fn sync_full(stats: &meow_tunnel::Statistics) -> SyncOutcome {
    let (out, opened, closed, stale) = {
        let mut store = store().lock().unwrap_or_else(|e| e.into_inner());
        let old = std::mem::take(&mut store.map);
        let old_len = old.len();
        let mut next: HashMap<String, ConnRecord> = HashMap::with_capacity(
            stats.connections.len().min(CONN_TRACK_CAP),
        );
        let mut remaining_old: HashMap<String, ConnRecord> = HashMap::with_capacity(old_len);
        let mut existing_live: HashSet<uuid::Uuid> = HashSet::with_capacity(old_len);
        let mut scratch = String::new();

        // Reuse already-formatted rows for ids that were in the previous
        // projection and are still live: only changed metadata fields and the
        // byte counters are refreshed.
        for (id, mut record) in old {
            if let Ok(uuid) = uuid::Uuid::parse_str(&id) {
                if let Some(entry) = stats.connections.get(&uuid) {
                    update_existing_record(&mut record, entry.value(), &mut scratch);
                    next.insert(id, record);
                    existing_live.insert(uuid);
                    continue;
                }
            }
            remaining_old.insert(id, record);
        }

        // Only truly new ids (or previously cap-evicted live ids re-entering
        // the bounded view) pay `from_info` formatting.
        for entry in stats.connections.iter() {
            let uuid = *entry.key();
            if existing_live.contains(&uuid) {
                continue;
            }
            let info = entry.value();
            let started_at_ms = parse_rfc3339_ms(&info.start);
            let id = info.id.to_string();
            next.insert(id, from_info(info, started_at_ms));
        }

        let mut evicted_old: Vec<ConnRecord> = Vec::new();
        if next.len() > CONN_TRACK_CAP {
            let mut ids: Vec<String> = next.keys().cloned().collect();
            ids.sort_by_key(|id| next[id].started_at_ms);
            let excess = next.len() - CONN_TRACK_CAP;
            for id in ids.iter().take(excess) {
                if let Some(record) = next.remove(id) {
                    let is_old = uuid::Uuid::parse_str(id)
                        .map(|uuid| existing_live.contains(&uuid))
                        .unwrap_or(false);
                    if is_old {
                        evicted_old.push(record);
                    }
                }
            }
        }

        let opened: Vec<ConnRecord> = next
            .values()
            .filter(|r| {
                uuid::Uuid::parse_str(&r.id)
                    .map(|uuid| !existing_live.contains(&uuid))
                    .unwrap_or(false)
            })
            .cloned()
            .collect();
        let now = crate::now_ms();
        let mut closed: Vec<(ConnRecord, u64)> = Vec::new();
        let mut stale: Vec<ConnRecord> = Vec::new();
        for r in remaining_old
            .values()
            .chain(evicted_old.iter())
            .filter(|r| !next.contains_key(&r.id))
        {
            if is_live_in_meow(stats, &r.id) {
                stale.push(r.clone());
            } else {
                closed.push((r.clone(), now.saturating_sub(r.started_at_ms)));
            }
        }
        store.map = next;
        for (record, _) in &closed {
            store.mark_closed(&record.id);
        }
        let mut out: Vec<ConnRecord> = store.map.values().cloned().collect();
        out.sort_by(|a, b| {
            b.started_at_ms
                .cmp(&a.started_at_ms)
                .then_with(|| a.id.cmp(&b.id))
        });
        (out, opened, closed, stale)
    };
    let now = crate::now_ms();
    for record in &opened {
        logging::record_connection(LogLevel::Info, connection_log(record, "in", 0, None), "open");
        crate::requests::record_open(record, now);
    }
    for (record, duration) in &closed {
        logging::record_connection(
            LogLevel::Info,
            connection_log(record, "in", *duration, None),
            "close",
        );
        crate::requests::record_close(record, now, crate::requests::CloseReason::Closed);
    }
    for record in &stale {
        crate::requests::record_close(record, now, crate::requests::CloseReason::Stale);
    }
    crate::requests::finalize_departed_stale(now, |conn_id| is_live_in_meow(stats, conn_id));
    crate::requests::refresh_active_bytes(&out);
    SyncOutcome {
        live: out,
        closed: closed.into_iter().map(|(r, _)| r).collect(),
    }
}

/// The live bounded view (Todo 10 `conn.list`). See [`sync_full`].
pub(crate) fn sync(stats: &meow_tunnel::Statistics) -> Vec<ConnRecord> {
    sync_full(stats).live
}

/// Build the stable, secret-free connection log payload from a projection row.
fn connection_log(
    r: &ConnRecord,
    direction: &str,
    duration_ms: u64,
    error: Option<String>,
) -> ConnectionLog {
    ConnectionLog {
        id: r.id.clone(),
        direction: direction.to_string(),
        domain: r.domain.clone(),
        outbound: r.outbound.clone(),
        rule: r.rule.clone(),
        rule_payload: r.rule_payload.clone(),
        network: r.network.clone(),
        src: r.src.clone(),
        dst: r.dst.clone(),
        upload_bytes: r.upload_bytes,
        download_bytes: r.download_bytes,
        bytes: r.upload_bytes + r.download_bytes,
        duration_ms,
        error,
    }
}

fn active_tunnel() -> Result<std::sync::Arc<meow_tunnel::Tunnel>, ModuleError> {
    crate::rules::active_tunnel().ok_or_else(|| {
        ModuleError::new(
            StatusCode::InvalidArgument,
            ERR_NOT_CONFIGURED,
            "engine is not running; start the tunnel before listing connections",
        )
    })
}

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ListRequest {
    #[serde(default)]
    offset: Option<usize>,
    #[serde(default)]
    limit: Option<usize>,
    #[serde(default)]
    domain: Option<String>,
    #[serde(default)]
    outbound: Option<String>,
}

impl ListRequest {
    fn parse(payload: &[u8]) -> Result<Self, ModuleError> {
        if payload.is_empty() {
            return Ok(Self::default());
        }
        serde_json::from_slice(payload).map_err(|e| {
            ModuleError::invalid_arg(format!("conn.list payload must be a JSON object: {e}"))
        })
    }

    fn limit(&self) -> usize {
        self.limit.unwrap_or(DEFAULT_LIST_LIMIT).clamp(1, CONN_TRACK_CAP)
    }

    fn offset(&self) -> usize {
        self.offset.unwrap_or(0)
    }

    fn matches(&self, r: &ConnRecord) -> bool {
        let domain_matches = self
            .domain
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|needle| r.domain.to_lowercase().contains(&needle.to_lowercase()))
            .unwrap_or(true);
        let outbound_matches = self
            .outbound
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|want| r.outbound.eq_ignore_ascii_case(want))
            .unwrap_or(true);
        domain_matches && outbound_matches
    }
}

/// Filter then page a pre-sorted projection. `count` is the number of rows that
/// matched the filters (before pagination).
fn page_records(records: &[ConnRecord], req: &ListRequest) -> (Vec<ConnRecord>, usize) {
    let matching: Vec<ConnRecord> = records
        .iter()
        .filter(|r| req.matches(r))
        .cloned()
        .collect();
    let count = matching.len();
    let page: Vec<ConnRecord> = matching
        .into_iter()
        .skip(req.offset().min(count))
        .take(req.limit())
        .collect();
    (page, count)
}

/// `conn.detail`: meow's `Statistics::connection_detail` for a live or recently
/// closed connection (with per-connection notes when recording is enabled),
/// enriched with an offline MaxMind geography/ASN lookup of the destination IP.
pub(crate) fn detail_arm(
    inst: &crate::ProxyInstance,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    #[derive(Deserialize, Default)]
    #[serde(rename_all = "camelCase")]
    struct DetailRequest {
        #[serde(default)]
        id: String,
    }
    let req: DetailRequest = if payload.is_empty() {
        return Err(ModuleError::invalid_arg("conn.detail requires {id}"));
    } else {
        serde_json::from_slice(payload).map_err(|e| {
            ModuleError::invalid_arg(format!("conn.detail payload must be a JSON object: {e}"))
        })?
    };
    let id = uuid::Uuid::parse_str(req.id.trim()).map_err(|e| {
        ModuleError::invalid_arg(format!("conn.detail id '{}' is not a UUID: {e}", req.id))
    })?;
    let tunnel = active_tunnel()?;
    let detail = tunnel
        .statistics()
        .connection_detail(id)
        .ok_or_else(|| {
            ModuleError::new(
                StatusCode::ModuleNotFound,
                ERR_CONN_NOT_FOUND,
                format!("connection '{}' is not tracked", req.id),
            )
        })?;
    let record = from_info(&detail.info, parse_rfc3339_ms(&detail.info.start));
    let notes: Vec<String> = detail
        .notes
        .get()
        .map(|notes| notes.texts())
        .unwrap_or_default();
    let dst_ip = detail.info.metadata.dst_ip.or_else(|| {
        record
            .dst_ip
            .parse::<std::net::IpAddr>()
            .ok()
    });
    let ip_info = dst_ip.map(|ip| crate::ip_info::lookup(&inst.data_dir, ip));
    let ip_info = ip_info.filter(|info| !info.is_empty());
    crate::ok_data(json!({
        "connection": record,
        "closed": detail.closed,
        "end": detail.end.as_ref().map(|s| s.to_string()),
        "notes": notes,
        "ipInfo": ip_info,
    }))
}

pub(crate) fn list_arm(payload: &[u8]) -> Result<Vec<u8>, ModuleError> {
    let req = ListRequest::parse(payload)?;
    let tunnel = active_tunnel()?;
    let records = sync(tunnel.statistics().as_ref());
    let total = records.len();
    let (page, count) = page_records(&records, &req);
    let offset = req.offset().min(count);
    let returned = page.len();
    crate::ok_data(json!({
        "connections": page,
        "count": count,
        "returned": returned,
        "total": total,
        "offset": offset,
        "limit": req.limit(),
        "hasMore": offset + returned < count,
        "capacity": CONN_TRACK_CAP,
    }))
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct CloseRequest {
    id: String,
}

fn emit_conn_event(instance_id: u64, action: &str, id: &str, record: Option<&ConnRecord>) {
    let mut payload = json!({ "action": action, "id": id });
    if let Some(r) = record {
        payload["domain"] = json!(r.domain);
        payload["outbound"] = json!(r.outbound);
        payload["uploadBytes"] = json!(r.upload_bytes);
        payload["downloadBytes"] = json!(r.download_bytes);
    }
    crate::emit_json(instance_id, crate::EVT_CONN, &payload);
}

pub(crate) fn close_arm(instance_id: u64, payload: &[u8]) -> Result<Vec<u8>, ModuleError> {
    let req: CloseRequest = if payload.is_empty() {
        return Err(ModuleError::invalid_arg("conn.close requires {id}"));
    } else {
        serde_json::from_slice(payload).map_err(|e| {
            ModuleError::invalid_arg(format!("conn.close payload must be a JSON object: {e}"))
        })?
    };
    let id = uuid::Uuid::parse_str(req.id.trim()).map_err(|e| {
        ModuleError::invalid_arg(format!("conn.close id '{}' is not a UUID: {e}", req.id))
    })?;
    let tunnel = active_tunnel()?;
    let stats = tunnel.statistics();

    let live_record = stats
        .connections
        .get(&id)
        .map(|entry| from_info(entry.value(), parse_rfc3339_ms(&entry.value().start)));
    let (projected, known) = {
        let store = store().lock().unwrap_or_else(|e| e.into_inner());
        (
            store.map.get(&req.id).cloned(),
            store.map.contains_key(&req.id) || store.is_recently_closed(&req.id),
        )
    };
    let was_live = live_record.is_some();

    if !was_live && !known {
        return Err(ModuleError::new(
            StatusCode::ModuleNotFound,
            ERR_CONN_NOT_FOUND,
            format!("connection '{}' is not tracked", req.id),
        ));
    }

    if was_live {
        stats.close_connection(id);
    }
    let record = projected.or(live_record);
    {
        let mut store = store().lock().unwrap_or_else(|e| e.into_inner());
        store.map.remove(&req.id);
        store.mark_closed(&req.id);
    }

    if was_live {
        if let Some(r) = &record {
            let duration = crate::now_ms().saturating_sub(r.started_at_ms);
            logging::record_connection(
                LogLevel::Info,
                connection_log(r, "in", duration, None),
                "close",
            );
            crate::requests::record_close(
                r,
                crate::now_ms(),
                crate::requests::CloseReason::Closed,
            );
        }
        emit_conn_event(instance_id, "close", &req.id, record.as_ref());
    }
    crate::log_message(
        1,
        &format!(
            "proxy: conn.close id={} live={was_live} alreadyClosed={}",
            req.id,
            !was_live
        ),
    );
    crate::ok_data(json!({
        "ok": true,
        "id": req.id,
        "closed": was_live,
        "alreadyClosed": !was_live,
    }))
}

pub(crate) fn close_all_arm(instance_id: u64) -> Result<Vec<u8>, ModuleError> {
    let tunnel = active_tunnel()?;
    let records: Vec<ConnRecord> = {
        let store = store().lock().unwrap_or_else(|e| e.into_inner());
        store.map.values().cloned().collect()
    };
    let closed = tunnel.statistics().close_all_connections_counted();
    {
        let mut store = store().lock().unwrap_or_else(|e| e.into_inner());
        for r in &records {
            store.mark_closed(&r.id);
        }
        store.map.clear();
    }
    let now = crate::now_ms();
    for r in &records {
        let duration = now.saturating_sub(r.started_at_ms);
        logging::record_connection(
            LogLevel::Info,
            connection_log(r, "in", duration, None),
            "close",
        );
        crate::requests::record_close(r, now, crate::requests::CloseReason::Closed);
    }
    crate::requests::finalize_all_active(now);
    if closed > 0 {
        crate::emit_json(
            instance_id,
            crate::EVT_CONN,
            &json!({ "action": "close_all", "closed": closed }),
        );
    }
    crate::log_message(1, &format!("proxy: conn.close_all closed={closed}"));
    crate::ok_data(json!({ "ok": true, "closed": closed }))
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use meow_common::{ConnType, Metadata, Network, Proxy};
    use smallvec::SmallVec;
    use smol_str::SmolStr;
    use std::collections::HashMap;
    use std::net::SocketAddr;
    use std::sync::Arc;

    use crate::TEST_SERIAL as SERIAL;

    fn fixture_metadata(host: &str, dst: &str, src: &str) -> Metadata {
        Metadata {
            network: Network::Tcp,
            conn_type: ConnType::Tun,
            host: host.into(),
            dst_ip: Some(dst.parse().unwrap()),
            dst_port: 443,
            src_ip: Some(src.parse().unwrap()),
            src_port: 40000,
            ..Default::default()
        }
    }

    fn track(stats: &meow_tunnel::Statistics, host: &str) -> uuid::Uuid {
        track_out(stats, host, "proxy-a")
    }

    fn track_out(stats: &meow_tunnel::Statistics, host: &str, outbound: &str) -> uuid::Uuid {
        stats.track_connection(
            fixture_metadata(host, "1.2.3.4", "10.10.0.2"),
            SmolStr::new("DOMAIN-SUFFIX"),
            SmolStr::new(host),
            SmallVec::from_vec(vec![Arc::<str>::from(outbound)]),
        )
    }

    fn fixture_tunnel() -> Arc<meow_tunnel::Tunnel> {
        crate::rules::reset_for_tests();
        let resolver = Arc::new(meow_dns::Resolver::new(
            Vec::new(),
            Vec::new(),
            meow_common::DnsMode::Normal,
            meow_trie::DomainTrie::new(),
            false,
            false,
        ));
        let _ = crate::dispatch::build_engine(resolver);
        crate::rules::active_tunnel().expect("engine attached")
    }

    fn rec(id: &str, domain: &str, outbound: &str, started_at_ms: u64) -> ConnRecord {
        ConnRecord {
            id: id.into(),
            src: "10.10.0.2:40000".into(),
            dst: "1.2.3.4:443".into(),
            dst_ip: "1.2.3.4".into(),
            dst_port: 443,
            domain: domain.into(),
            network: "tcp".into(),
            rule: "DOMAIN-SUFFIX".into(),
            rule_payload: domain.into(),
            outbound: outbound.into(),
            started_at_ms,
            upload_bytes: 0,
            download_bytes: 0,
        }
    }

    #[test]
    fn detail_arm_returns_connection_and_structured_errors() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        let tunnel = fixture_tunnel();
        let id = track(&tunnel.statistics(), "detail.example");
        let dir = std::env::temp_dir().join(format!(
            "gstore-conn-detail-{}",
            std::process::id()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let inst = crate::ProxyInstance {
            id: 1,
            created_at_ms: 1,
            state: std::sync::Mutex::new(crate::ProxyRunState::Running),
            mode: std::sync::Mutex::new(crate::ProxyMode::Vpn),
            last_mode: std::sync::Mutex::new(crate::ProxyMode::Vpn),
            state_since_ms: std::sync::Mutex::new(1),
            data_dir: dir.display().to_string(),
            cache_dir: dir.display().to_string(),
            abi: "test".to_string(),
            app_version: "test".to_string(),
            host_protect_fd: None,
        };
        let payload = serde_json::to_vec(&json!({ "id": id.to_string() })).unwrap();
        let bytes = detail_arm(&inst, &payload).unwrap();
        let value: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        let data = &value["data"];
        assert_eq!(data["connection"]["id"], id.to_string());
        assert_eq!(data["connection"]["domain"], "detail.example");
        assert_eq!(data["closed"], false);
        assert!(data["notes"].is_array());
        assert!(data.get("ipInfo").is_none() || data["ipInfo"].is_null());

        let missing = uuid::Uuid::new_v4().to_string();
        let err = detail_arm(&inst, serde_json::to_vec(&json!({ "id": missing })).unwrap().as_slice())
            .unwrap_err();
        assert_eq!(err.code.as_ref(), ERR_CONN_NOT_FOUND);
        let err = detail_arm(&inst, br#"{"id":"not-a-uuid"}"#).unwrap_err();
        assert_eq!(err.status, StatusCode::InvalidArgument);
        let err = detail_arm(&inst, b"").unwrap_err();
        assert_eq!(err.status, StatusCode::InvalidArgument);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn page_records_filters_and_paginates() {
        let records = vec![
            rec("id-1", "a.example", "proxy-a", 300),
            rec("id-2", "b.example", "proxy-b", 200),
            rec("id-3", "a.example", "DIRECT", 100),
        ];

        let req = ListRequest::parse(b"").unwrap();
        let (page, count) = page_records(&records, &req);
        assert_eq!((count, page.len()), (3, 3), "no filter returns everything");

        let req = ListRequest::parse(br#"{"domain":"A.EXAMPLE"}"#).unwrap();
        let (page, count) = page_records(&records, &req);
        assert_eq!(count, 2, "domain filter is a case-insensitive substring");
        assert!(page.iter().all(|r| r.domain == "a.example"));

        let req = ListRequest::parse(br#"{"outbound":"proxy-b"}"#).unwrap();
        let (page, count) = page_records(&records, &req);
        assert_eq!((count, page.len()), (1, 1));
        assert_eq!(page[0].outbound, "proxy-b");

        let req = ListRequest::parse(br#"{"outbound":"proxy"}"#).unwrap();
        let (_, count) = page_records(&records, &req);
        assert_eq!(count, 0, "outbound filter is exact, not a substring");

        let (page, count) = {
            let req = ListRequest::parse(br#"{"limit":2,"offset":0}"#).unwrap();
            page_records(&records, &req)
        };
        assert_eq!((count, page.len()), (3, 2));
        assert_eq!(page[0].id, "id-1");

        let (page, _) = {
            let req = ListRequest::parse(br#"{"limit":2,"offset":2}"#).unwrap();
            page_records(&records, &req)
        };
        assert_eq!(page.len(), 1);
        assert_eq!(page[0].id, "id-3");

        let (page, _) = {
            let req = ListRequest::parse(br#"{"limit":2,"offset":99}"#).unwrap();
            page_records(&records, &req)
        };
        assert!(page.is_empty(), "offset past the end is an empty page, no panic");
    }

    #[test]
    fn sync_order_is_stable_across_calls_for_pagination() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        for i in 0..8 {
            track_out(&stats, &format!("h{i}.example"), &format!("proxy-{i}"));
        }
        let first: Vec<String> = sync(&stats).into_iter().map(|r| r.id).collect();
        let second: Vec<String> = sync(&stats).into_iter().map(|r| r.id).collect();
        assert_eq!(first, second, "projection order must be deterministic");
        assert_eq!(first.len(), 8);
        reset_for_tests();
    }

    #[test]
    fn close_is_idempotent_and_unknown_is_not_found() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        let tunnel = fixture_tunnel();
        let stats = tunnel.statistics();
        let id = track_out(stats.as_ref(), "close.example", "proxy-a");
        assert_eq!(sync(stats.as_ref()).len(), 1);

        let payload = format!(r#"{{"id":"{id}"}}"#);
        let data = close_arm(7, payload.as_bytes()).unwrap();
        let v: serde_json::Value = serde_json::from_slice(&data).unwrap();
        assert_eq!(v["data"]["closed"], true);
        assert_eq!(v["data"]["alreadyClosed"], false);
        assert!(stats.connection_counters(id).is_none(), "live connection signalled");
        assert!(sync(stats.as_ref()).is_empty(), "closed connection leaves the projection");

        let data = close_arm(7, payload.as_bytes()).unwrap();
        let v: serde_json::Value = serde_json::from_slice(&data).unwrap();
        assert_eq!(v["data"]["closed"], false, "second close is a no-op");
        assert_eq!(v["data"]["alreadyClosed"], true);

        let unknown = uuid::Uuid::new_v4();
        let payload = format!(r#"{{"id":"{unknown}"}}"#);
        let err = close_arm(7, payload.as_bytes()).unwrap_err();
        assert_eq!(err.code, ERR_CONN_NOT_FOUND);
        assert_eq!(err.status, StatusCode::ModuleNotFound);
        assert_eq!(err.status as i32, 404);

        let malformed = close_arm(7, br#"{"id":"not-a-uuid"}"#).unwrap_err();
        assert_eq!(malformed.status, StatusCode::InvalidArgument);

        crate::rules::reset_for_tests();
        reset_for_tests();
    }

    #[test]
    fn sync_returns_fixture_connections_with_all_fields() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        let id = track(&stats, "example.com");

        let records = sync(&stats);
        assert_eq!(records.len(), 1);
        let r = &records[0];
        assert_eq!(r.id, id.to_string());
        assert_eq!(r.domain, "example.com");
        assert_eq!(r.dst, "1.2.3.4:443");
        assert_eq!(r.src, "10.10.0.2:40000");
        assert_eq!(r.network, "tcp");
        assert_eq!(r.rule, "DOMAIN-SUFFIX");
        assert_eq!(r.rule_payload, "example.com");
        assert_eq!(r.outbound, "proxy-a");
        assert!(r.started_at_ms > 1_600_000_000_000, "start parsed to epoch ms");
        assert_eq!(r.upload_bytes, 0);
        assert_eq!(r.download_bytes, 0);

        reset_for_tests();
    }

    #[test]
    fn closed_connections_leave_the_projection() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        let id = track(&stats, "a.example");
        assert_eq!(sync(&stats).len(), 1);
        stats.close_connection(id);
        assert!(sync(&stats).is_empty());
        reset_for_tests();
    }

    #[test]
    fn projection_is_bounded_by_cap() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        // The DashMap itself is unbounded for this synthetic fixture, so the
        // module's projection must clamp to CONN_TRACK_CAP.
        let extra = 8;
        for i in 0..CONN_TRACK_CAP + extra {
            track(&stats, &format!("h{i}.example"));
        }
        let records = sync(&stats);
        assert_eq!(records.len(), CONN_TRACK_CAP);
        reset_for_tests();
    }

    #[test]
    fn close_all_clears_stats_and_projection() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        track(&stats, "a.example");
        track(&stats, "b.example");
        assert_eq!(sync(&stats).len(), 2);

        let closed = stats.close_all_connections_counted();
        assert_eq!(closed, 2);
        store().lock().unwrap_or_else(|e| e.into_inner()).map.clear();
        assert!(sync(&stats).is_empty());
        reset_for_tests();
    }

    /// Todo 15: projection transitions become structured connection log records.
    #[test]
    fn sync_emits_connection_open_and_close_logs() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::logging::reset_for_tests();
        crate::logging::set_level(crate::logging::LogLevel::Debug);
        reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        let id = track(&stats, "logged.example");

        let _ = sync(&stats);
        stats.close_connection(id);
        let _ = sync(&stats);

        let snap = crate::logging::snapshot(0, 100, None);
        let conns: Vec<_> = snap
            .records
            .iter()
            .filter(|r| r.kind == "connection")
            .collect();
        assert_eq!(conns.len(), 2, "open + close recorded: {snap:?}");
        assert!(conns.iter().any(|r| {
            r.message.contains("open")
                && r.connection
                    .as_ref()
                    .map(|c| c.domain == "logged.example" && c.direction == "in")
                    .unwrap_or(false)
        }));
        assert!(conns.iter().any(|r| r.message.contains("close")));

        crate::logging::reset_for_tests();
        reset_for_tests();
    }

    // --- Todo 2: request capture at the single chokepoint ---

    fn request_records() -> Vec<crate::requests::RequestRecord> {
        crate::requests::snapshot(0, usize::MAX, &crate::requests::RequestFilter::default()).records
    }

    fn stale_pairs() -> Vec<(String, u64)> {
        request_records()
            .into_iter()
            .filter(|r| r.close_reason == crate::requests::CLOSE_REASON_STALE)
            .map(|r| (r.conn_id, r.record_id))
            .collect()
    }

    /// Malformed input: an absent / non-UUID id is treated as gone, never a
    /// panic.
    #[test]
    fn is_live_in_meow_tolerates_absent_or_malformed_ids() {
        let stats = meow_tunnel::Statistics::new();
        assert!(!is_live_in_meow(&stats, "not-a-uuid"));
        assert!(!is_live_in_meow(&stats, ""));
        assert!(!is_live_in_meow(&stats, &uuid::Uuid::new_v4().to_string()));
    }

    /// open -> `conn.close` yields one `closed`; a second close is a no-op that
    /// leaves `closeTsMs`/`durationMs` untouched; `conn.list` neither duplicates
    /// nor loses the record.
    #[test]
    fn requests_capture_open_close_is_terminal_and_idempotent() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        crate::requests::reset_for_tests();
        let tunnel = fixture_tunnel();
        let stats = tunnel.statistics();
        let id = track_out(stats.as_ref(), "req.example", "proxy-a");

        let _ = sync(stats.as_ref());
        let mut recs = request_records();
        assert_eq!(recs.len(), 1, "one open record: {recs:?}");
        assert_eq!(recs[0].conn_id, id.to_string());
        assert_eq!(recs[0].close_reason, crate::requests::CLOSE_REASON_OPEN);
        assert!(recs[0].close_ts_ms.is_none());
        let rid = recs[0].record_id;

        let payload = format!(r#"{{"id":"{id}"}}"#);
        let _ = close_arm(7, payload.as_bytes()).unwrap();
        recs = request_records();
        assert_eq!(recs.len(), 1);
        assert_eq!(recs[0].record_id, rid);
        assert_eq!(recs[0].close_reason, crate::requests::CLOSE_REASON_CLOSED);
        let close_ts = recs[0].close_ts_ms.expect("terminal closeTs");
        let duration = recs[0].duration_ms.expect("terminal duration");

        let _ = close_arm(7, payload.as_bytes()).unwrap();
        recs = request_records();
        assert_eq!(recs[0].record_id, rid, "second close mints no new record");
        assert_eq!(recs[0].close_ts_ms, Some(close_ts), "close is a no-op");
        assert_eq!(recs[0].duration_ms, Some(duration), "duration unchanged");

        assert!(sync(stats.as_ref()).is_empty());
        recs = request_records();
        assert_eq!(recs.len(), 1, "conn.list neither duplicates nor loses");
        assert_eq!(recs[0].record_id, rid);

        crate::rules::reset_for_tests();
        reset_for_tests();
        crate::requests::reset_for_tests();
    }

    /// Over `CONN_TRACK_CAP` the projection evicts the oldest-started live flows.
    /// They are still live in meow, so they must become `stale` — never a fake
    /// `closed` — and be tracked in the bounded suppression set.
    #[test]
    fn over_cap_marks_evicted_live_flows_stale_not_closed() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        crate::requests::reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        for i in 0..CONN_TRACK_CAP {
            track(&stats, &format!("cap{i}.example"));
        }
        assert_eq!(sync(&stats).len(), CONN_TRACK_CAP);
        assert_eq!(request_records().len(), CONN_TRACK_CAP);
        assert_eq!(crate::requests::stale_live_len(), 0);

        // meow stamps `ConnectionInfo.start` at SECONDS precision
        // (meow-tunnel/src/statistics.rs `chrono_now`), so same-second flows
        // cannot be ordered. Cross a real second boundary so the 8 new flows
        // are strictly newer than every projected flow and can never be chosen
        // as cap-eviction victims.
        std::thread::sleep(std::time::Duration::from_millis(1_100));
        for i in 0..8 {
            track(&stats, &format!("extra{i}.example"));
        }
        assert_eq!(sync(&stats).len(), CONN_TRACK_CAP);
        let recs = request_records();
        let stale = recs
            .iter()
            .filter(|r| r.close_reason == crate::requests::CLOSE_REASON_STALE)
            .count();
        assert_eq!(stale, 8, "the 8 evicted-yet-live flows are stale");
        assert_eq!(
            recs.iter()
                .filter(|r| r.close_reason == crate::requests::CLOSE_REASON_CLOSED)
                .count(),
            0,
            "cap eviction must not fabricate a close"
        );
        assert_eq!(crate::requests::stale_live_len(), 8);
        for r in recs.iter().filter(|r| r.close_reason == crate::requests::CLOSE_REASON_STALE) {
            assert!(r.close_ts_ms.is_none(), "stale is not terminal");
            assert!(r.duration_ms.is_none(), "stale carries no duration");
        }

        reset_for_tests();
        crate::requests::reset_for_tests();
    }

    /// When capacity frees and an evicted-yet-live id re-enters the projection it
    /// must NOT open a second record; the `recordId` stays uniquely paired from
    /// open to its single terminal close.
    #[test]
    fn cap_evicted_live_flow_reentering_has_no_duplicate_open() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        crate::requests::reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        for i in 0..CONN_TRACK_CAP {
            track(&stats, &format!("cap{i}.example"));
        }
        let _ = sync(&stats);

        let mut extra_ids = Vec::new();
        // meow stamps `ConnectionInfo.start` at SECONDS precision
        // (meow-tunnel/src/statistics.rs `chrono_now`), so same-second flows
        // cannot be ordered. Cross a real second boundary so the 8 new flows
        // are strictly newer than every projected flow and can never be chosen
        // as cap-eviction victims.
        std::thread::sleep(std::time::Duration::from_millis(1_100));
        for i in 0..8 {
            extra_ids.push(track(&stats, &format!("extra{i}.example")));
        }
        let _ = sync(&stats);
        let stale = stale_pairs();
        assert_eq!(stale.len(), 8);

        for id in &extra_ids {
            stats.close_connection(*id);
        }
        let _ = sync(&stats);

        let recs = request_records();
        for (conn_id, rid) in &stale {
            let matching: Vec<&_> = recs.iter().filter(|r| &r.conn_id == conn_id).collect();
            assert_eq!(matching.len(), 1, "no duplicate open for {conn_id}");
            assert_eq!(matching[0].record_id, *rid, "recordId changed on re-entry");
            assert_eq!(
                matching[0].close_reason,
                crate::requests::CLOSE_REASON_OPEN,
                "re-entry revives the existing record"
            );
        }
        assert_eq!(crate::requests::reentered_count(), 8);
        assert_eq!(
            recs.iter()
                .filter(|r| r.close_reason == crate::requests::CLOSE_REASON_CLOSED)
                .count(),
            8,
            "only the 8 explicitly closed extras are terminal"
        );

        let (conn_id, rid) = stale[0].clone();
        stats.close_connection(uuid::Uuid::parse_str(&conn_id).unwrap());
        let _ = sync(&stats);
        let recs = request_records();
        let matching: Vec<&_> = recs.iter().filter(|r| r.conn_id == conn_id).collect();
        assert_eq!(matching.len(), 1, "uniquely paired end-to-end");
        assert_eq!(matching[0].record_id, rid);
        assert_eq!(matching[0].close_reason, crate::requests::CLOSE_REASON_CLOSED);
        assert!(matching[0].close_ts_ms.is_some());
        assert!(matching[0].duration_ms.is_some());

        crate::rules::reset_for_tests();
        reset_for_tests();
        crate::requests::reset_for_tests();
    }

    /// `close_all` writes exactly one terminal per tracked request and is
    /// idempotent on a second call.
    #[test]
    fn close_all_finalizes_each_request_record_exactly_once() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        crate::requests::reset_for_tests();
        let tunnel = fixture_tunnel();
        let stats = tunnel.statistics();
        for i in 0..5 {
            track_out(stats.as_ref(), &format!("ca{i}.example"), "proxy-a");
        }
        let _ = sync(stats.as_ref());
        let before: Vec<(String, u64)> = request_records()
            .iter()
            .map(|r| (r.conn_id.clone(), r.record_id))
            .collect();
        assert_eq!(before.len(), 5);

        let _ = close_all_arm(9).unwrap();
        let recs = request_records();
        assert_eq!(recs.len(), 5);
        for (conn_id, rid) in &before {
            let matching: Vec<&_> = recs.iter().filter(|r| &r.conn_id == conn_id).collect();
            assert_eq!(matching.len(), 1, "exactly one record for {conn_id}");
            assert_eq!(matching[0].record_id, *rid);
            assert_eq!(matching[0].close_reason, crate::requests::CLOSE_REASON_CLOSED);
            assert!(matching[0].close_ts_ms.is_some());
        }

        let closed_at: Vec<Option<u64>> = recs.iter().map(|r| r.close_ts_ms).collect();
        let _ = close_all_arm(9).unwrap();
        let recs2 = request_records();
        let closed_at2: Vec<Option<u64>> = recs2.iter().map(|r| r.close_ts_ms).collect();
        assert_eq!(closed_at, closed_at2, "second close_all is a no-op");

        crate::rules::reset_for_tests();
        reset_for_tests();
        crate::requests::reset_for_tests();
    }

    // --- Todo 3: structured destination addressing (dstIp/dstPort/network) ---

    fn info_with_metadata(metadata: Metadata) -> meow_tunnel::statistics::ConnectionInfo {
        let stats = meow_tunnel::Statistics::new();
        let id = stats.track_connection(
            metadata,
            SmolStr::new("MATCH"),
            SmolStr::new(""),
            SmallVec::new(),
        );
        stats
            .connections
            .get(&id)
            .map(|e| e.value().clone())
            .expect("tracked connection is present")
    }

    fn metadata_tcp(host: &str, dst: Option<&str>, port: u16) -> Metadata {
        Metadata {
            network: Network::Tcp,
            conn_type: ConnType::Tun,
            host: host.into(),
            dst_ip: dst.map(|ip| ip.parse().unwrap()),
            dst_port: port,
            src_ip: Some("10.10.0.2".parse().unwrap()),
            src_port: 40000,
            ..Default::default()
        }
    }

    /// Fixture class 1 — IPv4 `dst_ip`: structured fields taken directly from the
    /// metadata, legacy `dst` string unchanged.
    #[test]
    fn from_info_maps_ipv4_dst_to_structured_fields() {
        let r = from_info(&info_with_metadata(metadata_tcp("example.com", Some("1.2.3.4"), 443)), 0);
        assert_eq!(r.dst_ip, "1.2.3.4");
        assert_eq!(r.dst_port, 443);
        assert_eq!(r.network, "tcp");
        assert_eq!(r.dst, "1.2.3.4:443", "legacy dst shape must not change");
    }

    /// Fixture class 2 — IPv6 `dst_ip`: `dstIp` is BARE (no brackets), `dst`
    /// keeps the legacy ambiguous `ip:port` shape (that is deliberate: adding
    /// brackets would break `API.md §2.10` and existing fixtures).
    #[test]
    fn from_info_maps_ipv6_dst_bare_and_keeps_legacy_dst_string() {
        let r = from_info(
            &info_with_metadata(metadata_tcp("example.com", Some("2001:db8::1"), 8443)),
            0,
        );
        assert_eq!(r.dst_ip, "2001:db8::1", "bare IPv6, no brackets");
        assert_eq!(r.dst_port, 8443);
        assert_eq!(r.network, "tcp");
        assert_eq!(r.dst, "2001:db8::1:8443", "legacy shape preserved");
    }

    /// Fixture class 3 — a bracketed `[v6]:port` host with no `dst_ip`: the `dst`
    /// string falls back to `remote_address()` and the structured IP is empty
    /// (there is no metadata `dst_ip` to take it from).
    #[test]
    fn from_info_bracketed_v6_host_falls_back_to_remote_address() {
        let r = from_info(
            &info_with_metadata(metadata_tcp("[2001:db8::1]", None, 443)),
            0,
        );
        assert_eq!(r.dst, "[2001:db8::1]:443", "remote_address shape preserved");
        assert_eq!(r.dst_ip, "", "no metadata dst_ip -> empty structured ip");
        assert_eq!(r.dst_port, 443, "port still taken from metadata");
        assert_eq!(r.network, "tcp");
    }

    /// Fixture class 4 — missing `dst_ip`: falls back to `remote_address()`
    /// without panicking; the port is still preserved.
    #[test]
    fn from_info_missing_dst_ip_falls_back_to_remote_address_without_panic() {
        let r = from_info(&info_with_metadata(metadata_tcp("example.com", None, 443)), 0);
        assert_eq!(r.dst, "example.com:443");
        assert_eq!(r.dst_ip, "");
        assert_eq!(r.dst_port, 443, "dstPort preserved when dstIp is absent");
        assert_eq!(r.network, "tcp");
    }

    /// Spec-level UDP mapping. NOT a production-coverage pass condition: meow's
    /// `Statistics::connections` is only filled by the TCP path, so the capture
    /// scope is TCP only (`API.md §2.10`). This proves `from_info` maps the
    /// generic `network` field faithfully.
    #[test]
    fn wire_rule_name_normalizes_mihomo_rule_names() {
        assert_eq!(wire_rule_name("DomainSuffix"), "DOMAIN-SUFFIX");
        assert_eq!(wire_rule_name("Match"), "MATCH");
        assert_eq!(wire_rule_name("GeoIP"), "GEOIP");
        assert_eq!(wire_rule_name("IPCIDR"), "IP-CIDR");
        assert_eq!(wire_rule_name("DOMAIN-SUFFIX"), "DOMAIN-SUFFIX");
        assert_eq!(wire_rule_name("CustomRule"), "CustomRule");
    }

    /// meow 0.31 registers controller-visible UDP flows in the shared
    /// `Statistics::connections` table, so a UDP NAT session is now listed by
    /// `conn.list` (with byte counters and `network:"udp"`) and `conn.close`
    /// tears the session down via `Statistics::close_connection`.
    #[test]
    fn udp_flow_is_visible_and_closable_through_connection_table() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        reset_for_tests();
        crate::requests::reset_for_tests();
        let tunnel = fixture_tunnel();

        let mut proxies: HashMap<SmolStr, Arc<dyn Proxy>> = HashMap::new();
        proxies.insert(
            SmolStr::from("DIRECT"),
            Arc::new(meow_config::proxy_parser::WrappedProxy::new(Box::new(
                meow_proxy::DirectAdapter::new(),
            ))) as Arc<dyn Proxy>,
        );
        crate::test_install_proxies(tunnel.as_ref(), proxies);
        tunnel.update_rules(vec![
            meow_rules::parser::parse_rule("MATCH,DIRECT", &meow_rules::ParserContext::empty())
                .expect("MATCH rule parses"),
        ]);

        let src: SocketAddr = "10.0.0.2:40000".parse().unwrap();
        let dst: SocketAddr = "127.0.0.1:5353".parse().unwrap();
        let metadata = Metadata {
            network: Network::Udp,
            conn_type: ConnType::Tun,
            src_ip: Some(src.ip()),
            src_port: src.port(),
            dst_ip: Some(dst.ip()),
            dst_port: dst.port(),
            in_name: "tun".into(),
            ..Default::default()
        };
        let rt = crate::bounded_runtime().expect("bounded_runtime");
        rt.block_on(async {
            meow_tunnel::udp::handle_udp(tunnel.inner(), b"udp-probe", src, metadata).await;
        });

        let records = sync(tunnel.statistics());
        let udp = records
            .iter()
            .find(|r| r.network == "udp")
            .expect("UDP flow must appear in the connection projection");
        assert_eq!(udp.dst, "127.0.0.1:5353");
        assert_eq!(udp.rule, "MATCH", "mihomo 'Match' maps to wire 'MATCH'");

        let payload = format!(r#"{{"id":"{}"}}"#, udp.id);
        let data = close_arm(7, payload.as_bytes()).expect("conn.close UDP flow");
        let v: serde_json::Value = serde_json::from_slice(&data).unwrap();
        assert_eq!(v["data"]["closed"], true);
        assert!(
            tunnel
                .statistics()
                .connections
                .iter()
                .all(|entry| entry.value().metadata.network != Network::Udp),
            "conn.close must remove the UDP connection row"
        );
        assert!(
            sync(tunnel.statistics()).iter().all(|r| r.network != "udp"),
            "closed UDP flow leaves the projection"
        );

        crate::rules::reset_for_tests();
        reset_for_tests();
        crate::requests::reset_for_tests();
    }

    #[test]
    fn from_info_maps_udp_network_field_spec_only() {
        let mut md = metadata_tcp("example.com", Some("1.2.3.4"), 53);
        md.network = Network::Udp;
        let r = from_info(&info_with_metadata(md), 0);
        assert_eq!(r.network, "udp");
        assert_eq!(r.dst_ip, "1.2.3.4");
        assert_eq!(r.dst_port, 53);
    }

    /// Boundary: the longest IPv6 literal and `u16::MAX` port survive verbatim.
    #[test]
    fn from_info_handles_ipv6_max_length_and_max_port() {
        let max_v6 = "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff";
        let r = from_info(
            &info_with_metadata(metadata_tcp("example.com", Some(max_v6), u16::MAX)),
            0,
        );
        assert_eq!(r.dst_ip, max_v6);
        assert_eq!(r.dst_ip.len(), 39, "longest textual IPv6 form");
        assert_eq!(r.dst_port, u16::MAX);
        assert_eq!(r.dst, format!("{max_v6}:{}", u16::MAX));
    }

    /// Regression through the `conn.list` projection path: the `dst` string is
    /// byte-identical to the pre-T3 shape while the structured fields are new.
    #[test]
    fn sync_preserves_dst_string_shape_and_adds_structured_dst() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        crate::requests::reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        let id = stats.track_connection(
            metadata_tcp("v6.example", Some("2001:db8::1"), 8443),
            SmolStr::new("DOMAIN-SUFFIX"),
            SmolStr::new("v6.example"),
            SmallVec::new(),
        );
        let records = sync(&stats);
        assert_eq!(records.len(), 1);
        let r = &records[0];
        assert_eq!(r.id, id.to_string());
        assert_eq!(r.dst, "2001:db8::1:8443", "dst byte-identical to legacy");
        assert_eq!(r.dst_ip, "2001:db8::1");
        assert_eq!(r.dst_port, 8443);
        assert_eq!(r.network, "tcp");

        let recs = request_records();
        assert_eq!(recs.len(), 1);
        assert_eq!(recs[0].dst_ip, "2001:db8::1", "propagated to the projection");
        assert_eq!(recs[0].dst_port, 8443);
        assert_eq!(recs[0].network, "tcp");

        crate::rules::reset_for_tests();
        reset_for_tests();
        crate::requests::reset_for_tests();
    }

    /// No regression: the `conn.list` `ConnInfo` JSON object is exactly the
    /// pre-T3 documented shape — the new structured fields are internal and do
    /// not leak into `API.md §2.10`.
    #[test]
    fn conn_record_json_keeps_the_pre_t3_conninfo_shape() {
        let v = serde_json::to_value(rec("id-1", "example.com", "proxy-a", 300)).unwrap();
        let keys: std::collections::BTreeSet<&str> = v
            .as_object()
            .expect("ConnRecord serializes as a JSON object")
            .keys()
            .map(String::as_str)
            .collect();
        let expected: std::collections::BTreeSet<&str> = [
            "id",
            "src",
            "dst",
            "domain",
            "network",
            "rule",
            "rulePayload",
            "outbound",
            "startedAtMs",
            "uploadBytes",
            "downloadBytes",
        ]
        .into_iter()
        .collect();
        assert_eq!(keys, expected, "ConnInfo shape changed");
        assert!(v.get("dstIp").is_none(), "dstIp must not leak into conn.list");
        assert!(v.get("dstPort").is_none(), "dstPort must not leak into conn.list");
    }

    /// Incremental projection: repeated ticks reuse metadata/start time, update
    /// only changed metadata + byte counters, and propagate bytes to the open
    /// request record via `refresh_active_bytes`.
    #[test]
    fn sync_reuses_metadata_and_updates_bytes_and_changed_fields() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_for_tests();
        crate::requests::reset_for_tests();
        let stats = meow_tunnel::Statistics::new();
        let id = track_out(&stats, "bytes.example", "proxy-a");

        let first = sync(&stats);
        assert_eq!(first.len(), 1);
        let started_at_ms = first[0].started_at_ms;
        assert_eq!(first[0].upload_bytes, 0);
        assert_eq!(first[0].download_bytes, 0);
        assert_eq!(first[0].domain, "bytes.example");
        assert_eq!(first[0].rule, "DOMAIN-SUFFIX");
        assert_eq!(first[0].rule_payload, "bytes.example");
        assert_eq!(first[0].outbound, "proxy-a");

        let counters = stats.connection_counters(id).expect("live counters");
        stats.record_upload(&counters, 120);
        stats.record_download(&counters, 340);
        let second = sync(&stats);
        assert_eq!(second.len(), 1);
        assert_eq!(second[0].id, id.to_string());
        assert_eq!(second[0].upload_bytes, 120);
        assert_eq!(second[0].download_bytes, 340);
        assert_eq!(second[0].started_at_ms, started_at_ms, "start time reused");
        assert_eq!(second[0].src, "10.10.0.2:40000");
        assert_eq!(second[0].dst, "1.2.3.4:443");
        assert_eq!(second[0].dst_ip, "1.2.3.4");
        assert_eq!(second[0].dst_port, 443);

        let recs = request_records();
        assert_eq!(recs.len(), 1);
        assert_eq!(recs[0].conn_id, id.to_string());
        assert_eq!(recs[0].upload_bytes, 120, "active request bytes refreshed");
        assert_eq!(recs[0].download_bytes, 340, "active request bytes refreshed");

        // Change metadata on the live info; the projection must detect it.
        {
            let mut entry = stats.connections.get_mut(&id).expect("live entry");
            entry.value_mut().rule = SmolStr::new("MATCH");
            entry.value_mut().rule_payload = SmolStr::new("matched.example");
        }
        let third = sync(&stats);
        assert_eq!(third.len(), 1);
        assert_eq!(third[0].rule, "MATCH");
        assert_eq!(third[0].rule_payload, "matched.example");
        assert_eq!(third[0].started_at_ms, started_at_ms);
        assert_eq!(third[0].upload_bytes, 120);
        assert_eq!(third[0].download_bytes, 340);

        stats.close_connection(id);
        let outcome = sync_full(&stats);
        assert!(outcome.live.is_empty());
        assert_eq!(outcome.closed.len(), 1);
        assert_eq!(outcome.closed[0].id, id.to_string());
        let recs = request_records();
        assert_eq!(recs.len(), 1, "no duplicate request record on close");
        assert_eq!(recs[0].conn_id, id.to_string());
        assert_eq!(recs[0].close_reason, crate::requests::CLOSE_REASON_CLOSED);

        let again = sync_full(&stats);
        assert!(again.live.is_empty());
        assert!(again.closed.is_empty());
        assert_eq!(request_records().len(), 1, "repeated sync does not reopen");

        reset_for_tests();
        crate::requests::reset_for_tests();
    }
}
