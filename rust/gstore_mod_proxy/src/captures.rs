//! Bounded capture ring + rolling SQLite persistence (Todo 13 of the
//! proxy-http-capture plan).
//!
//! This module is the **store** behind the MITM capture surface: the bounded
//! in-memory ring of [`CaptureSummary`] records plus the durable, authoritative
//! copy in `<dataDir>/proxy_captures.db`. It deliberately mirrors
//! [`crate::requests`]: same ring/cursor/eviction paradigm, same WAL +
//! batched-single-transaction persistence, same cap-first-then-time-window prune
//! and the same *single* driver for the `proxy.request` dirty signal.
//!
//! ## Memory / disk split (hard)
//!
//! The ring holds **summaries only** — truncated url (≤
//! [`CAPTURE_URL_MAX_BYTES`](crate::limits::CAPTURE_URL_MAX_BYTES)), host,
//! ≤256 B/side previews and ≤512 B/side truncated headers. The **full** request
//! and response bodies (≤ [`CAPTURE_BODY_MAX_BYTES`](crate::limits::CAPTURE_BODY_MAX_BYTES)
//! each), the full url and the full headers are disk-only: they ride the
//! pending-flush queue and are written to SQLite in one transaction at most
//! every [`CAPTURE_PERSIST_INTERVAL_MS`]. The queue is bounded by both a record
//! cap and a byte cap, so a burst can never grow memory without bound.
//!
//! ## Dirty signal reuse
//!
//! A capture change **never** emits an event by itself. It bumps the shared
//! dirty counter in [`crate::requests`] (via
//! [`crate::requests::mark_external_dirty`]) and the one and only
//! `proxy.request` signal is still produced by [`crate::requests::tick`], whose
//! payload stays payload-free (`{seq,count,tsMs}`) — no record ever leaks onto
//! the host event ring.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, RwLock};
#[cfg(test)]
use std::cell::RefCell;

use gstore_contract::error::{ModuleError, StatusCode};
use serde::{Deserialize, Serialize};

use crate::limits::{
    CAPTURE_BODY_MAX_BYTES, CAPTURE_RING_CAP, CAPTURE_RULE_CAP, CAPTURE_RULE_ENTRY_MAX_BYTES,
    CAPTURE_URL_MAX_BYTES,
};
use crate::mitm::{
    CaptureRecord, CaptureSink, WsDirection, WsFrameRecord, WsFrameSink, CAPTURE_HEADERS_MAX_BYTES,
    CAPTURE_PREVIEW_MAX_BYTES,
};

// ==================== Todo 12: `captures.*` contract errors ====================

/// `captures.detail` asked for a `recordId` that is not retained (ring, pending
/// flush or disk). 404, `rust/ERROR_CODES.md`.
pub(crate) const ERR_CAPTURE_NOT_FOUND: &str = "PROXY_CAPTURE_NOT_FOUND";
/// `captures.get` was given a present-but-non-`u64` `cursor`. 422.
pub(crate) const ERR_CAPTURE_CURSOR_INVALID: &str = "PROXY_CAPTURE_CURSOR_INVALID";
/// A durable read/write failed. 500; the in-memory summary ring is untouched.
pub(crate) const ERR_CAPTURE_STORE_FAILED: &str = "PROXY_CAPTURE_STORE_FAILED";
/// Defensive guard: a `captures.detail` body exceeded the on-disk read cap.
/// 507 (resource exhausted).
pub(crate) const ERR_CAPTURE_BODY_TOO_LARGE: &str = "PROXY_CAPTURE_BODY_TOO_LARGE";

// ==================== Todo 14: `capture.rules.*` rewrite rules ====================

/// `capture.rules.set` payload invalid: a bad `url` (not an absolute `http(s)`
/// URL), an unknown `kind` (not `replace`/`local`) or a malformed `id`. 422.
pub(crate) const ERR_CAPTURE_RULE_INVALID: &str = "PROXY_CAPTURE_RULE_INVALID";
/// `capture.rules.set` would grow the table past [`CAPTURE_RULE_CAP`] distinct
/// rules, or a single rule serializes past [`CAPTURE_RULE_ENTRY_MAX_BYTES`]. 507
/// (resource exhausted). A rejected `set` never mutates or persists the table.
pub(crate) const ERR_CAPTURE_RULE_LIMIT: &str = "PROXY_CAPTURE_RULE_LIMIT";

/// Default `captures.get` page size when `limit` is omitted.
pub(crate) const DEFAULT_CAPTURE_LIMIT: usize = 256;

/// Hard cap on the durable capture timeline (`proxy_captures.db`). Prune is
/// **cap-first**: rows beyond this many are deleted oldest-`finished_at_ms`-first,
/// THEN rows older than [`CAPTURE_RETENTION_MS`] are deleted.
pub(crate) const CAPTURE_MAX_ROWS: usize = 20_000;
/// Rolling persistence window for the durable capture timeline (7 days).
pub(crate) const CAPTURE_RETENTION_MS: u64 = 7 * 24 * 60 * 60 * 1000;
/// Durable flush spacing: bodies are batched into one transaction at most this
/// often, never written per-close / per-packet.
pub(crate) const CAPTURE_PERSIST_INTERVAL_MS: u64 = 5000;
/// Bound on the pending-flush queue (in records). Over capacity the **oldest**
/// queued full record is dropped and counted, so the sink can never grow memory
/// without bound during a burst between two flushes.
pub(crate) const CAPTURE_FLUSH_QUEUE_CAP: usize = CAPTURE_RING_CAP;
/// Bound on the pending-flush queue (in bytes). A handful of 1 MiB/side bodies
/// can otherwise dwarf the ring's RAM budget; the byte cap dominates it. The cap
/// is part of the reviewed `worst_case_bytes()` budget (see `limits.rs`), so it
/// stays small enough that the ≤32 MiB claim holds; a record larger than the cap
/// is dropped (and counted) between two 5 s flushes, the ring summary remains.
pub(crate) const CAPTURE_FLUSH_QUEUE_BYTES: usize = 128 * 1024;
/// Explicit SQLite busy timeout: a concurrent writer waits instead of failing
/// immediately with `SQLITE_BUSY`.
const CAPTURE_BUSY_TIMEOUT_MS: u64 = 5000;

/// In-ring host bound (a DNS name is ≤253 bytes).
const CAPTURE_HOST_MAX_BYTES: usize = 253;
/// In-ring `contentType` bound (a long header cannot grow the ring unbounded).
const CAPTURE_CONTENT_TYPE_MAX_BYTES: usize = 128;
/// In-ring `connId` bound (meow connection ids are short; defensive).
const CAPTURE_CONN_ID_MAX_BYTES: usize = 64;

/// Max WS frames retained per open session before further frames are dropped
/// (memory bound). The full WS timeline is bounded by the session count too.
pub(crate) const CAPTURE_WS_FRAMES_MAX: usize = 64;
/// In-ring WS frame preview bound (the ring is the tightly budgeted copy; the
/// full preview rides the disk-bound full record / SQLite).
pub(crate) const CAPTURE_WS_RING_PREVIEW_BYTES: usize = 64;
/// In-ring WS frame count bound (see [`CaptureSummary::ws_frames`]).
pub(crate) const CAPTURE_WS_RING_FRAMES: usize = 1;

/// Preview/base64 wire codec: the ring would blow `CAPTURE_RECORD_MAX_BYTES` if a
/// `Vec<u8>` preview were serialized as a JSON number array (up to 4 B per byte),
/// so every byte string crosses the contract as a base64 string.
mod wire_bytes {
    use base64::Engine as _;
    use serde::{Deserialize, Deserializer, Serializer};

    pub(crate) fn serialize<S: Serializer>(v: &[u8], s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&base64::engine::general_purpose::STANDARD.encode(v))
    }

    pub(crate) fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Vec<u8>, D::Error> {
        let encoded = String::deserialize(d)?;
        base64::engine::general_purpose::STANDARD
            .decode(encoded)
            .map_err(serde::de::Error::custom)
    }
}

/// An absent/blank string filter matches everything (mirrors `requests.get`).
fn non_blank(v: &Option<String>) -> Option<&str> {
    v.as_deref().map(str::trim).filter(|s| !s.is_empty())
}

/// `captures.get` filters. Every field is optional; absent/blank string filters
/// are ignored. `requestRecordId: 0` is meaningful — it selects the orphan
/// captures whose flow never produced a `requests.*` record.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CaptureFilter {
    #[serde(default)]
    pub host: Option<String>,
    #[serde(default)]
    pub method: Option<String>,
    #[serde(default)]
    pub status_class: Option<u16>,
    #[serde(default)]
    pub protocol: Option<String>,
    #[serde(default)]
    pub request_record_id: Option<u64>,
}

impl CaptureFilter {
    /// `host` is a case-insensitive substring; `method`/`protocol` are
    /// case-insensitive exact; `statusClass` is `statusCode / 100`; and
    /// `requestRecordId` is an exact link key.
    pub(crate) fn matches(&self, r: &CaptureSummary) -> bool {
        if let Some(h) = non_blank(&self.host) {
            if !r.host.to_ascii_lowercase().contains(&h.to_ascii_lowercase()) {
                return false;
            }
        }
        if let Some(m) = non_blank(&self.method) {
            if !r.method.eq_ignore_ascii_case(m) {
                return false;
            }
        }
        if let Some(sc) = self.status_class {
            if sc == 0 || r.status_code / 100 != sc {
                return false;
            }
        }
        if let Some(p) = non_blank(&self.protocol) {
            if !r.protocol.eq_ignore_ascii_case(p) {
                return false;
            }
        }
        if let Some(rid) = self.request_record_id {
            if r.request_record_id != rid {
                return false;
            }
        }
        true
    }
}

/// One recorded WebSocket frame in the contract (ring summary or full detail).
/// The payload preview crosses the wire base64-encoded and is bounded (≤
/// `WS_PREVIEW_MAX_BYTES` in the detail, further clipped in the ring).
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CaptureWsFrame {
    /// `"clientToServer"` | `"serverToClient"`.
    pub direction: String,
    pub opcode: String,
    pub payload_len: u64,
    #[serde(with = "wire_bytes")]
    pub preview: Vec<u8>,
    pub truncated: bool,
    pub at_ms: u64,
}

/// One captured exchange as retained in the bounded in-memory ring: the summary
/// fields only. The full bodies/url/headers live in `proxy_captures.db` and are
/// fetched by `captures.detail` on demand (Todo 12) — never resident here.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CaptureSummary {
    pub record_id: u64,
    /// Foreign key into `requests.*`; `0` = no matching flow record.
    pub request_record_id: u64,
    pub conn_id: String,
    pub host: String,
    pub method: String,
    pub scheme: String,
    /// Truncated to [`CAPTURE_URL_MAX_BYTES`]; `truncated` records the clip.
    pub url: String,
    pub status_code: u16,
    pub protocol: String,
    pub req_headers: String,
    pub resp_headers: String,
    #[serde(with = "wire_bytes")]
    pub req_body_preview: Vec<u8>,
    #[serde(with = "wire_bytes")]
    pub resp_body_preview: Vec<u8>,
    pub req_bytes: u64,
    pub resp_bytes: u64,
    pub content_type: String,
    pub started_at_ms: u64,
    pub finished_at_ms: u64,
    pub duration_ms: u64,
    pub truncated: bool,
    pub mitm_failed: bool,
    /// MITM failure stage/reason; empty when the exchange did not fail.
    #[serde(default)]
    pub failure_reason: String,
    /// WS frames attached to this exchange. Empty until the WS capture path
    /// emits a `"ws"` record; carried in the ring shape so `records` and
    /// `detail` share one contract.
    #[serde(default)]
    pub ws_frames: Vec<CaptureWsFrame>,
}

/// The full `captures.detail` record: the ring summary fields **plus** the full
/// request/response bodies, full url and full headers, and the full WS frame
/// list — read from `proxy_captures.db` (or the still-unflushed pending queue).
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CaptureDetail {
    pub record_id: u64,
    pub request_record_id: u64,
    pub conn_id: String,
    pub host: String,
    pub method: String,
    pub scheme: String,
    pub url: String,
    pub status_code: u16,
    pub protocol: String,
    pub req_headers: String,
    pub resp_headers: String,
    #[serde(with = "wire_bytes")]
    pub req_body_preview: Vec<u8>,
    #[serde(with = "wire_bytes")]
    pub resp_body_preview: Vec<u8>,
    #[serde(with = "wire_bytes")]
    pub req_body: Vec<u8>,
    #[serde(with = "wire_bytes")]
    pub resp_body: Vec<u8>,
    pub req_bytes: u64,
    pub resp_bytes: u64,
    pub content_type: String,
    pub started_at_ms: u64,
    pub finished_at_ms: u64,
    pub duration_ms: u64,
    pub truncated: bool,
    pub mitm_failed: bool,
    pub failure_reason: String,
    pub ws_frames: Vec<CaptureWsFrame>,
}

impl CaptureDetail {
    /// Detail from a still-queued full record (before its 5s flush): the full
    /// bodies are resident in the pending queue, so no disk read is needed.
    fn from_full(r: &CaptureRecord) -> Self {
        Self {
            record_id: r.record_id,
            request_record_id: r.request_record_id,
            conn_id: r.conn_id.clone(),
            host: r.host.clone(),
            method: r.method.clone(),
            scheme: r.scheme.clone(),
            url: r.url.clone(),
            status_code: r.status_code,
            protocol: r.protocol.clone(),
            req_headers: r.req_headers.clone(),
            resp_headers: r.resp_headers.clone(),
            req_body_preview: r.req_body_preview.clone(),
            resp_body_preview: r.resp_body_preview.clone(),
            req_body: r.req_body.clone(),
            resp_body: r.resp_body.clone(),
            req_bytes: r.req_bytes,
            resp_bytes: r.resp_bytes,
            content_type: r.content_type.clone(),
            started_at_ms: r.started_at_ms,
            finished_at_ms: r.finished_at_ms,
            duration_ms: r.duration_ms,
            truncated: r.truncated,
            mitm_failed: r.mitm_failed,
            failure_reason: r.failure_reason.clone(),
            ws_frames: r.ws_frames.iter().map(ws_frame_to_summary).collect(),
        }
    }

    /// Detail from a ring summary only (memory-only degrade): the full bodies
    /// were never persisted, so the preview stands in for them.
    fn from_summary(s: &CaptureSummary) -> Self {
        Self {
            record_id: s.record_id,
            request_record_id: s.request_record_id,
            conn_id: s.conn_id.clone(),
            host: s.host.clone(),
            method: s.method.clone(),
            scheme: s.scheme.clone(),
            url: s.url.clone(),
            status_code: s.status_code,
            protocol: s.protocol.clone(),
            req_headers: s.req_headers.clone(),
            resp_headers: s.resp_headers.clone(),
            req_body_preview: s.req_body_preview.clone(),
            resp_body_preview: s.resp_body_preview.clone(),
            req_body: s.req_body_preview.clone(),
            resp_body: s.resp_body_preview.clone(),
            req_bytes: s.req_bytes,
            resp_bytes: s.resp_bytes,
            content_type: s.content_type.clone(),
            started_at_ms: s.started_at_ms,
            finished_at_ms: s.finished_at_ms,
            duration_ms: s.duration_ms,
            truncated: s.truncated,
            mitm_failed: s.mitm_failed,
            failure_reason: s.failure_reason.clone(),
            ws_frames: s.ws_frames.clone(),
        }
    }
}

/// A page of the capture timeline (`captures.get`, Todo 12). `records` are
/// ordered `recordId` ascending (insertion order); `nextCursor` is the
/// high-water mark and is **never reclaimed** by eviction or a clear.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CapturePage {
    pub records: Vec<CaptureSummary>,
    pub next_cursor: u64,
    pub first_cursor: u64,
    pub retained: usize,
    pub capacity: usize,
    pub dropped: u64,
    pub evicted: u64,
}

/// One in-flight WebSocket session's accumulated frames, keyed by
/// `(host, connId)` until `on_ws_close` emits the record.
struct WsSession {
    method: String,
    url: String,
    started_at_ms: u64,
    frames: Vec<WsFrameRecord>,
}

/// Bounded in-memory ring of [`CaptureSummary`]s plus its cursor bookkeeping and
/// the disk-bound pending queue.
pub(crate) struct CaptureStore {
    pub(crate) records: VecDeque<CaptureSummary>,
    /// `recordId → absolute ring slot` below. The slot is relative to the ring's
    /// lifetime base, so evicting the front is O(1) and never reindexes the map:
    /// `index = slot - ring_base`. Deleting a middle record decrements later
    /// slots once instead of rebuilding the whole map.
    pub(crate) by_record_id: HashMap<u64, usize>,
    /// Absolute slot of `records.front()`. Incremented on front eviction.
    ring_base: usize,
    /// Next `recordId` to assign. Restored from the DB high-water mark on a
    /// restart so numbering never restarts from 0.
    pub(crate) next_record_id: u64,
    /// Highest `recordId` ever issued. Never reclaimed.
    pub(crate) next_cursor: u64,
    pub(crate) cap: usize,
    /// Full records dropped because the pending-flush queue hit its cap.
    pub(crate) dropped: u64,
    /// Ring records dropped because the ring was over capacity.
    pub(crate) evicted: u64,
    /// `startedAtMs` of the oldest retained record, or 0 when empty.
    pub(crate) window_start_ms: u64,
    /// Durable timeline, when a data dir was configured. `None` is memory-only.
    /// Wrapped in its own mutex so SQLite I/O happens outside the global store
    /// lock (data-plane pushes never wait on a flush/detail read).
    pub(crate) db: Option<Arc<Mutex<Persist>>>,
    /// Bounded queue of full records awaiting the next durable flush.
    pub(crate) pending: VecDeque<Arc<CaptureRecord>>,
    /// Running byte estimate of `pending` (the bodies dominate).
    pub(crate) pending_bytes: usize,
    /// `now_ms` of the last durable flush (0 = never), for the 5s gate.
    pub(crate) last_persist_ms: u64,
    /// Count of rows removed by a durable prune (cap-first or 7-day window).
    pub(crate) lost_records: u64,
    /// Effective read floor (`now - CAPTURE_RETENTION_MS`) once the durable sink
    /// is configured.
    pub(crate) retention_floor_ms: Option<u64>,
    /// Open WS sessions accumulating frames until close (bounded by session cap).
    ws_sessions: HashMap<(String, String), WsSession>,
}

impl CaptureStore {
    pub(crate) fn fresh() -> Self {
        Self {
            records: VecDeque::with_capacity(CAPTURE_RING_CAP),
            by_record_id: HashMap::new(),
            ring_base: 0,
            next_record_id: 1,
            next_cursor: 0,
            cap: CAPTURE_RING_CAP,
            dropped: 0,
            evicted: 0,
            window_start_ms: 0,
            db: None,
            pending: VecDeque::new(),
            pending_bytes: 0,
            last_persist_ms: 0,
            lost_records: 0,
            retention_floor_ms: None,
            ws_sessions: HashMap::new(),
        }
    }

    /// Resolve a `recordId` to its current deque index without rebuilding a map.
    fn ring_index(&self, record_id: u64) -> Option<usize> {
        let slot = *self.by_record_id.get(&record_id)?;
        let idx = slot.checked_sub(self.ring_base)?;
        (idx < self.records.len()).then_some(idx)
    }

    /// Append `record`, assigning it the next monotonic `record_id` (the value
    /// already in `record.record_id`, minted by the MITM layer for its own
    /// bookkeeping, is ignored — the store is the authority). The full record is
    /// queued for the next durable flush; only its summary enters the ring. Over
    /// capacity the oldest ring record is evicted and counted. Returns the
    /// assigned `record_id`.
    pub(crate) fn push_full(&mut self, mut record: CaptureRecord, _now: u64) -> u64 {
        let id = self.next_record_id;
        self.next_record_id += 1;
        self.next_cursor = id;
        record.record_id = id;
        let summary = summarize(&record);
        self.by_record_id.insert(id, self.ring_base + self.records.len());
        self.records.push_back(summary);
        self.enqueue_pending(record);
        while self.records.len() > self.cap {
            let Some(front) = self.records.pop_front() else {
                break;
            };
            self.by_record_id.remove(&front.record_id);
            self.ring_base += 1;
            self.evicted += 1;
        }
        self.window_start_ms = self.records.front().map(|r| r.started_at_ms).unwrap_or(0);
        id
    }

    fn ws_open(&mut self, host: &str, conn_id: &str, method: &str, url: &str) {
        if self.ws_sessions.len() >= crate::limits::MITM_MAX_INFLIGHT
            && !self.ws_sessions.contains_key(&(host.to_string(), conn_id.to_string()))
        {
            return;
        }
        self.ws_sessions.insert(
            (host.to_string(), conn_id.to_string()),
            WsSession {
                method: method.to_string(),
                url: url.to_string(),
                started_at_ms: crate::now_ms(),
                frames: Vec::new(),
            },
        );
    }

    fn ws_push_frame(&mut self, host: &str, conn_id: &str, frame: &WsFrameRecord) {
        let Some(session) = self.ws_sessions.get_mut(&(host.to_string(), conn_id.to_string())) else {
            return;
        };
        if session.frames.len() >= CAPTURE_WS_FRAMES_MAX {
            return;
        }
        session.frames.push(frame.clone());
    }

    fn ws_close(&mut self, host: &str, conn_id: &str) {
        let Some(session) = self.ws_sessions.remove(&(host.to_string(), conn_id.to_string())) else {
            return;
        };
        let now = crate::now_ms();
        let record = CaptureRecord {
            record_id: 0,
            request_record_id: 0,
            conn_id: conn_id.to_string(),
            host: host.to_string(),
            method: if session.method.is_empty() {
                "GET".to_string()
            } else {
                session.method.clone()
            },
            scheme: "https".to_string(),
            url: session.url.clone(),
            status_code: 101,
            protocol: "ws".to_string(),
            req_headers: String::new(),
            resp_headers: String::new(),
            req_body_preview: Vec::new(),
            resp_body_preview: Vec::new(),
            req_body: Vec::new(),
            resp_body: Vec::new(),
            req_bytes: 0,
            resp_bytes: 0,
            content_type: String::new(),
            started_at_ms: session.started_at_ms,
            finished_at_ms: now,
            duration_ms: now.saturating_sub(session.started_at_ms),
            truncated: session.frames.iter().any(|f| f.truncated),
            mitm_failed: false,
            failure_reason: String::new(),
            ws_frames: session.frames.clone(),
        };
        self.push_full(record, now);
    }

    /// Queue `record` for the next durable flush, enforcing both the record and
    /// byte caps. The oldest queued record is dropped (and counted) first.
    fn enqueue_pending(&mut self, mut record: CaptureRecord) {
        if self.db.is_none() {
            return;
        }
        if record.req_body.len() > CAPTURE_BODY_MAX_BYTES {
            record.req_body.truncate(CAPTURE_BODY_MAX_BYTES);
        }
        if record.resp_body.len() > CAPTURE_BODY_MAX_BYTES {
            record.resp_body.truncate(CAPTURE_BODY_MAX_BYTES);
        }
        self.enqueue_pending_shared(Arc::new(record));
    }

    /// Enqueue an already-accounted full record. Used on the initial push and
    /// when a failed flush re-queues its drained batch without re-cloning bodies.
    fn enqueue_pending_shared(&mut self, record: Arc<CaptureRecord>) {
        if self.db.is_none() {
            return;
        }
        self.pending_bytes = self.pending_bytes.saturating_add(record_size(&record));
        self.pending.push_back(record);
        while self.pending.len() > CAPTURE_FLUSH_QUEUE_CAP
            || self.pending_bytes > CAPTURE_FLUSH_QUEUE_BYTES
        {
            let Some(front) = self.pending.pop_front() else {
                break;
            };
            self.pending_bytes = self.pending_bytes.saturating_sub(record_size(&front));
            self.dropped += 1;
        }
    }

    /// Take the pending batch for a durable write, returning the DB handle and
    /// drained records. Runs under the store lock; the caller performs the
    /// SQLite transaction **after** releasing it.
    fn take_flush_batch(
        &mut self,
        now: u64,
        force: bool,
    ) -> Option<(Arc<Mutex<Persist>>, Vec<Arc<CaptureRecord>>, u64)> {
        let db = Arc::clone(self.db.as_ref()?);
        if self.pending.is_empty() {
            return None;
        }
        if !force
            && self.last_persist_ms != 0
            && now.saturating_sub(self.last_persist_ms) < CAPTURE_PERSIST_INTERVAL_MS
        {
            return None;
        }
        self.last_persist_ms = now;
        let batch: Vec<Arc<CaptureRecord>> = self.pending.drain(..).collect();
        self.pending_bytes = 0;
        Some((db, batch, now))
    }

    /// Apply the result of a flush whose SQLite transaction already ran outside
    /// the store lock. On failure re-queue the batch (bounded by the pending
    /// caps) so a transient error never loses records or memory bounds.
    fn complete_flush(
        &mut self,
        result: rusqlite::Result<usize>,
        batch: Vec<Arc<CaptureRecord>>,
        now: u64,
    ) -> usize {
        match result {
            Ok(pruned) => {
                self.lost_records += pruned as u64;
                self.retention_floor_ms = Some(now.saturating_sub(CAPTURE_RETENTION_MS));
                pruned
            }
            Err(e) => {
                crate::log_message(2, &format!("proxy.captures: flush failed: {e}"));
                if self.db.is_none() {
                    return 0;
                }
                // Keep the bodies bounded while retrying: put the failed batch
                // back ahead of anything queued while the flush was in flight,
                // then enforce both caps oldest-first.
                let batch_bytes: usize = batch.iter().map(|r| record_size(r)).sum();
                let mut combined: VecDeque<Arc<CaptureRecord>> = batch.into_iter().collect();
                combined.append(&mut self.pending);
                self.pending = combined;
                self.pending_bytes = self.pending_bytes.saturating_add(batch_bytes);
                while self.pending.len() > CAPTURE_FLUSH_QUEUE_CAP
                    || self.pending_bytes > CAPTURE_FLUSH_QUEUE_BYTES
                {
                    let Some(front) = self.pending.pop_front() else {
                        break;
                    };
                    self.pending_bytes =
                        self.pending_bytes.saturating_sub(record_size(&front));
                    self.dropped += 1;
                }
                0
            }
        }
    }

    /// Replace the ring with the seeded window rows and restore cursor
    /// continuity: `nextRecordId = max(record_id)+1` over the whole table (1
    /// when empty), `nextCursor` = the DB high-water mark.
    fn adopt_seed(&mut self, rows: Vec<CaptureSummary>, db: &Persist) {
        self.records.clear();
        self.by_record_id.clear();
        self.ring_base = 0;
        for r in rows {
            let id = r.record_id;
            self.by_record_id.insert(id, self.records.len());
            self.records.push_back(r);
        }
        let max = db.max_record_id().unwrap_or(0);
        self.next_record_id = max + 1;
        self.next_cursor = max;
        self.window_start_ms = self.records.front().map(|r| r.started_at_ms).unwrap_or(0);
    }

    /// One page ordered `recordId` ascending, `recordId > since`. DB-authoritative
    /// when a durable sink is configured; the ring is the near-term fallback.
    #[cfg(test)]
    pub(crate) fn snapshot(&self, since: u64, limit: usize, filter: &CaptureFilter) -> CapturePage {
        match &self.db {
            Some(db) => {
                let guard = db.lock().unwrap_or_else(|e| e.into_inner());
                self.snapshot_from_db(&guard, since, limit, filter)
            }
            None => self.snapshot_from_ring(since, limit, filter),
        }
    }

    #[cfg(test)]
    fn snapshot_from_db(
        &self,
        db: &Persist,
        since: u64,
        limit: usize,
        filter: &CaptureFilter,
    ) -> CapturePage {
        let floor = self.retention_floor_ms.unwrap_or(0);
        let records = match db.load_page(since, limit, floor, filter) {
            Ok(rows) => rows,
            Err(e) => {
                crate::log_message(2, &format!("proxy.captures: read failed: {e}"));
                return self.snapshot_from_ring(since, limit, filter);
            }
        };
        CapturePage {
            records,
            next_cursor: self.next_cursor,
            first_cursor: db.min_record_id(floor).unwrap_or(0),
            retained: db.count(floor).unwrap_or(0),
            capacity: self.cap,
            dropped: self.dropped,
            evicted: self.evicted,
        }
    }

    fn snapshot_from_ring(&self, since: u64, limit: usize, filter: &CaptureFilter) -> CapturePage {
        let limit = limit.min(self.cap.max(1));
        let mut matched: Vec<CaptureSummary> = self
            .records
            .iter()
            .filter(|r| r.record_id > since)
            .filter(|r| filter.matches(r))
            .cloned()
            .collect();
        matched.truncate(limit);
        CapturePage {
            records: matched,
            next_cursor: self.next_cursor,
            first_cursor: self.records.front().map(|r| r.record_id).unwrap_or(0),
            retained: self.records.len(),
            capacity: self.cap,
            dropped: self.dropped,
            evicted: self.evicted,
        }
    }

    /// One record by its captures `recordId`, with full bodies. The pending
    /// (unflushed) queue is checked first so a just-completed exchange is never
    /// a false `PROXY_CAPTURE_NOT_FOUND`; then the durable row; then the ring
    /// summary as the memory-only fallback.
    #[cfg(test)]
    pub(crate) fn detail(&self, record_id: u64) -> Result<Option<CaptureDetail>, ModuleError> {
        if let Some(full) = self.pending.iter().find(|r| r.record_id == record_id) {
            return guard_body_size(CaptureDetail::from_full(full));
        }
        if let Some(db) = &self.db {
            let row = {
                let guard = db.lock().unwrap_or_else(|e| e.into_inner());
                guard.load_detail(record_id).map_err(store_failed)?
            };
            if let Some(detail) = row {
                return guard_body_size(detail);
            }
        }
        Ok(self.detail_from_ring(record_id))
    }

    fn detail_from_ring(&self, record_id: u64) -> Option<CaptureDetail> {
        if let Some(idx) = self.ring_index(record_id) {
            return Some(CaptureDetail::from_summary(&self.records[idx]));
        }
        None
    }

    /// Drop every retained record (ring, pending flush, open WS accumulation and
    /// durable table) while keeping `recordId`/cursor numbering monotonic.
    /// Returns the count cleared.
    pub(crate) fn clear(&mut self) -> Result<u64, ModuleError> {
        let count = match &self.db {
            Some(db) => db
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .count(0)
                .map_err(store_failed)? as u64,
            None => self.records.len() as u64,
        };
        self.records.clear();
        self.by_record_id.clear();
        self.ring_base = 0;
        self.pending.clear();
        self.pending_bytes = 0;
        self.window_start_ms = 0;
        self.ws_sessions.clear();
        if let Some(db) = &self.db {
            db.lock()
                .unwrap_or_else(|e| e.into_inner())
                .clear()
                .map_err(store_failed)?;
        }
        Ok(count)
    }

    /// Remove one record from the ring (updating the slot index in one pass), the
    /// pending flush queue and the durable table. `true` when the record actually
    /// existed; idempotent — an absent id is a `false` no-op, never an error. A
    /// durable delete failure is logged and reported `false`, so `captures.get`
    /// (DB-authoritative) can never claim a success it did not persist.
    pub(crate) fn delete(&mut self, record_id: u64) -> bool {
        let db_removed = match &self.db {
            Some(db) => {
                let guard = db.lock().unwrap_or_else(|e| e.into_inner());
                match guard.delete(record_id) {
                    Ok(n) => n > 0,
                    Err(e) => {
                        crate::log_message(2, &format!("proxy.captures: delete failed: {e}"));
                        return false;
                    }
                }
            }
            None => false,
        };
        let ring_removed = if let Some(slot) = self.by_record_id.remove(&record_id) {
            let idx = slot.checked_sub(self.ring_base);
            match idx.filter(|idx| *idx < self.records.len()) {
                Some(idx) => {
                    self.records.remove(idx);
                    for v in self.by_record_id.values_mut() {
                        if *v > slot {
                            *v -= 1;
                        }
                    }
                    self.window_start_ms =
                        self.records.front().map(|r| r.started_at_ms).unwrap_or(0);
                    true
                }
                None => false,
            }
        } else {
            false
        };
        let pending_before = self.pending.len();
        if pending_before != 0 {
            let mut kept: VecDeque<Arc<CaptureRecord>> = VecDeque::with_capacity(pending_before);
            while let Some(record) = self.pending.pop_front() {
                if record.record_id == record_id {
                    self.pending_bytes = self.pending_bytes.saturating_sub(record_size(&record));
                } else {
                    kept.push_back(record);
                }
            }
            self.pending = kept;
        }
        let pending_removed = self.pending.len() != pending_before;
        db_removed || ring_removed || pending_removed
    }
}

/// Defensive `captures.detail` body cap (507) shared by the local/global paths.
fn guard_body_size(d: CaptureDetail) -> Result<Option<CaptureDetail>, ModuleError> {
    if d.req_body.len() > CAPTURE_BODY_MAX_BYTES || d.resp_body.len() > CAPTURE_BODY_MAX_BYTES {
        return Err(ModuleError::new(
            StatusCode::ResourceExhausted,
            ERR_CAPTURE_BODY_TOO_LARGE,
            format!(
                "capture record {} body exceeds CAPTURE_BODY_MAX_BYTES",
                d.record_id
            ),
        ));
    }
    Ok(Some(d))
}

/// A durable capture-store read/write failure (`PROXY_CAPTURE_STORE_FAILED`,
/// 500). The in-memory summary ring is left untouched.
fn store_failed(e: rusqlite::Error) -> ModuleError {
    ModuleError::new(
        StatusCode::InternalError,
        ERR_CAPTURE_STORE_FAILED,
        e.to_string(),
    )
}

/// Approximate resident cost of a full record (the two bodies dominate).
fn record_size(r: &CaptureRecord) -> usize {
    r.conn_id.len()
        + r.host.len()
        + r.method.len()
        + r.scheme.len()
        + r.url.len()
        + r.req_headers.len()
        + r.resp_headers.len()
        + r.content_type.len()
        + r.req_body_preview.len()
        + r.resp_body_preview.len()
        + r.req_body.len()
        + r.resp_body.len()
        + r.ws_frames
            .iter()
            .map(|f| f.preview.len() + 32)
            .sum::<usize>()
        + 64
}

fn ws_direction_str(direction: WsDirection) -> &'static str {
    match direction {
        WsDirection::ClientToServer => "clientToServer",
        WsDirection::ServerToClient => "serverToClient",
    }
}

/// Convert one MITM-layer WS frame into the store's wire shape.
fn ws_frame_to_summary(frame: &WsFrameRecord) -> CaptureWsFrame {
    CaptureWsFrame {
        direction: ws_direction_str(frame.direction).to_string(),
        opcode: frame.opcode.to_string(),
        payload_len: frame.payload_len,
        preview: frame.preview.clone(),
        truncated: frame.truncated,
        at_ms: frame.at_ms,
    }
}

/// Derive the bounded in-ring summary from a full record. Preview fields are
/// already capped by the MITM layer; every string is defensively re-clipped
/// here so the ring can never hold an unbounded field.
fn summarize(r: &CaptureRecord) -> CaptureSummary {
    let mut truncated = r.truncated;
    let url = clip_str(&r.url, CAPTURE_URL_MAX_BYTES, &mut truncated);
    CaptureSummary {
        record_id: r.record_id,
        request_record_id: r.request_record_id,
        conn_id: clip_plain(&r.conn_id, CAPTURE_CONN_ID_MAX_BYTES),
        host: clip_plain(&r.host, CAPTURE_HOST_MAX_BYTES),
        method: clip_plain(&r.method, 16),
        scheme: clip_plain(&r.scheme, 8),
        url,
        status_code: r.status_code,
        protocol: clip_plain(&r.protocol, 8),
        req_headers: clip_plain(&r.req_headers, CAPTURE_HEADERS_MAX_BYTES),
        resp_headers: clip_plain(&r.resp_headers, CAPTURE_HEADERS_MAX_BYTES),
        req_body_preview: clip_bytes(&r.req_body_preview, CAPTURE_PREVIEW_MAX_BYTES),
        resp_body_preview: clip_bytes(&r.resp_body_preview, CAPTURE_PREVIEW_MAX_BYTES),
        req_bytes: r.req_bytes,
        resp_bytes: r.resp_bytes,
        content_type: clip_plain(&r.content_type, CAPTURE_CONTENT_TYPE_MAX_BYTES),
        started_at_ms: r.started_at_ms,
        finished_at_ms: r.finished_at_ms,
        duration_ms: r.duration_ms,
        truncated,
        mitm_failed: r.mitm_failed,
        failure_reason: r.failure_reason.clone(),
        ws_frames: r
            .ws_frames
            .iter()
            .take(CAPTURE_WS_RING_FRAMES)
            .map(|f| {
                let mut frame = ws_frame_to_summary(f);
                frame.preview = clip_bytes(&frame.preview, CAPTURE_WS_RING_PREVIEW_BYTES);
                if frame.preview.len() < f.preview.len() {
                    frame.truncated = true;
                }
                frame
            })
            .collect(),
    }
}

/// Clip a UTF-8 string at a byte bound, honouring char boundaries.
fn clip_plain(s: &str, max: usize) -> String {
    if s.len() <= max {
        return s.to_string();
    }
    let mut end = max;
    while end > 0 && !s.is_char_boundary(end) {
        end -= 1;
    }
    s[..end].to_string()
}

/// [`clip_plain`] but records that a clip happened.
fn clip_str(s: &str, max: usize, flag: &mut bool) -> String {
    if s.len() <= max {
        return s.to_string();
    }
    *flag = true;
    clip_plain(s, max)
}

fn clip_bytes(v: &[u8], max: usize) -> Vec<u8> {
    if v.len() <= max {
        v.to_vec()
    } else {
        v[..max].to_vec()
    }
}

/// Durable capture timeline: WAL + batched single-transaction upserts + a
/// rolling cap-first / time-window prune.
pub(crate) struct Persist {
    conn: rusqlite::Connection,
    max_rows: usize,
}

impl Persist {
    fn open(path: &str) -> rusqlite::Result<Self> {
        Self::wrap(rusqlite::Connection::open(path)?)
    }

    fn wrap(conn: rusqlite::Connection) -> rusqlite::Result<Self> {
        conn.busy_timeout(std::time::Duration::from_millis(CAPTURE_BUSY_TIMEOUT_MS))?;
        conn.execute_batch(
            "PRAGMA journal_mode=WAL;
             PRAGMA synchronous=NORMAL;
             PRAGMA busy_timeout=5000;
             CREATE TABLE IF NOT EXISTS capture_records (
               record_id INTEGER PRIMARY KEY,
               request_record_id INTEGER NOT NULL,
               conn_id TEXT NOT NULL,
               host TEXT NOT NULL,
               method TEXT NOT NULL,
               scheme TEXT NOT NULL,
               url TEXT NOT NULL,
               status_code INTEGER NOT NULL,
               protocol TEXT NOT NULL,
               req_headers TEXT NOT NULL,
               resp_headers TEXT NOT NULL,
               req_body_preview BLOB NOT NULL,
               resp_body_preview BLOB NOT NULL,
               req_body BLOB NOT NULL,
               resp_body BLOB NOT NULL,
               req_bytes INTEGER NOT NULL,
               resp_bytes INTEGER NOT NULL,
               content_type TEXT NOT NULL,
               started_at_ms INTEGER NOT NULL,
               finished_at_ms INTEGER NOT NULL,
               duration_ms INTEGER NOT NULL,
                truncated INTEGER NOT NULL,
                mitm_failed INTEGER NOT NULL,
                ws_frames TEXT NOT NULL DEFAULT '[]',
                failure_reason TEXT NOT NULL DEFAULT ''
             );
             CREATE INDEX IF NOT EXISTS idx_capture_finished
               ON capture_records(finished_at_ms, record_id);",
        )?;
        let has_ws_frames: bool = conn.query_row(
            "SELECT COUNT(*) FROM pragma_table_info('capture_records') WHERE name='ws_frames'",
            [],
            |r| r.get::<_, i64>(0).map(|n| n > 0),
        )?;
        if !has_ws_frames {
            conn.execute_batch(
                "ALTER TABLE capture_records ADD COLUMN ws_frames TEXT NOT NULL DEFAULT '[]';",
            )?;
        }
        let has_failure_reason: bool = conn.query_row(
            "SELECT COUNT(*) FROM pragma_table_info('capture_records') WHERE name='failure_reason'",
            [],
            |r| r.get::<_, i64>(0).map(|n| n > 0),
        )?;
        if !has_failure_reason {
            conn.execute_batch(
                "ALTER TABLE capture_records ADD COLUMN failure_reason TEXT NOT NULL DEFAULT '';",
            )?;
        }
        Ok(Self {
            conn,
            max_rows: CAPTURE_MAX_ROWS,
        })
    }

    #[cfg(test)]
    fn set_max_rows(&mut self, n: usize) {
        self.max_rows = n;
    }

    /// Upsert `records` and prune in one transaction: **cap-first** (keep the
    /// newest `max_rows` by `finished_at_ms`), then delete rows older than the
    /// 7-day window. Returns rows pruned.
    fn upsert_batch(
        &mut self,
        records: &[Arc<CaptureRecord>],
        now: u64,
    ) -> rusqlite::Result<usize> {
        let tx = self.conn.transaction()?;
        {
            let mut stmt = tx.prepare(
                "INSERT INTO capture_records
                   (record_id, request_record_id, conn_id, host, method, scheme, url,
                    status_code, protocol, req_headers, resp_headers, req_body_preview,
                    resp_body_preview, req_body, resp_body, req_bytes, resp_bytes,
                    content_type, started_at_ms, finished_at_ms, duration_ms, truncated,
                    mitm_failed, ws_frames, failure_reason)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14,
                         ?15, ?16, ?17, ?18, ?19, ?20, ?21, ?22, ?23, ?24, ?25)
                 ON CONFLICT(record_id) DO UPDATE SET
                   request_record_id=excluded.request_record_id,
                   conn_id=excluded.conn_id,
                   host=excluded.host,
                   method=excluded.method,
                   scheme=excluded.scheme,
                   url=excluded.url,
                   status_code=excluded.status_code,
                   protocol=excluded.protocol,
                   req_headers=excluded.req_headers,
                   resp_headers=excluded.resp_headers,
                   req_body_preview=excluded.req_body_preview,
                   resp_body_preview=excluded.resp_body_preview,
                   req_body=excluded.req_body,
                   resp_body=excluded.resp_body,
                   req_bytes=excluded.req_bytes,
                   resp_bytes=excluded.resp_bytes,
                   content_type=excluded.content_type,
                   started_at_ms=excluded.started_at_ms,
                   finished_at_ms=excluded.finished_at_ms,
                   duration_ms=excluded.duration_ms,
                   truncated=excluded.truncated,
                   mitm_failed=excluded.mitm_failed,
                   ws_frames=excluded.ws_frames,
                   failure_reason=excluded.failure_reason",
            )?;
            for r in records {
                let r = r.as_ref();
                let ws_frames = serde_json::to_string(
                    &r.ws_frames
                        .iter()
                        .map(ws_frame_to_summary)
                        .collect::<Vec<_>>(),
                )
                .unwrap_or_else(|_| "[]".to_string());
                stmt.execute(rusqlite::params![
                    r.record_id as i64,
                    r.request_record_id as i64,
                    r.conn_id,
                    r.host,
                    r.method,
                    r.scheme,
                    r.url,
                    r.status_code as i64,
                    r.protocol,
                    r.req_headers,
                    r.resp_headers,
                    r.req_body_preview,
                    r.resp_body_preview,
                    r.req_body,
                    r.resp_body,
                    r.req_bytes as i64,
                    r.resp_bytes as i64,
                    r.content_type,
                    r.started_at_ms as i64,
                    r.finished_at_ms as i64,
                    r.duration_ms as i64,
                    r.truncated as i64,
                    r.mitm_failed as i64,
                    ws_frames,
                    r.failure_reason,
                ])?;
            }
        }
        let mut pruned = 0usize;
        let total: i64 =
            tx.query_row("SELECT COUNT(*) FROM capture_records", [], |r| r.get(0))?;
        let max_rows = self.max_rows as i64;
        if total > max_rows {
            let excess = total - max_rows;
            pruned += tx.execute(
                "DELETE FROM capture_records WHERE record_id IN (
                   SELECT record_id FROM capture_records
                   ORDER BY finished_at_ms ASC, record_id ASC LIMIT ?1
                 )",
                rusqlite::params![excess],
            )?;
        }
        let cutoff = now.saturating_sub(CAPTURE_RETENTION_MS) as i64;
        pruned += tx.execute(
            "DELETE FROM capture_records WHERE finished_at_ms < ?1",
            rusqlite::params![cutoff],
        )?;
        tx.commit()?;
        Ok(pruned)
    }

    /// Load the window rows (newest `cap`, oldest-first for the ring deque).
    fn seed(&self, now: u64, cap: usize) -> rusqlite::Result<Vec<CaptureSummary>> {
        let cutoff = now.saturating_sub(CAPTURE_RETENTION_MS) as i64;
        let sql = format!(
            "SELECT {SUMMARY_COLUMNS} FROM capture_records
             WHERE finished_at_ms >= ?1 ORDER BY finished_at_ms DESC, record_id DESC LIMIT ?2"
        );
        let mut stmt = self.conn.prepare(&sql)?;
        let mut rows = stmt
            .query_map(rusqlite::params![cutoff, cap as i64], row_to_summary)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        rows.reverse();
        Ok(rows)
    }

    /// One page ordered `record_id ASC`, filtered in SQL so a DB page never needs
    /// the (bounded) ring.
    fn load_page(
        &self,
        since: u64,
        limit: usize,
        floor: u64,
        f: &CaptureFilter,
    ) -> rusqlite::Result<Vec<CaptureSummary>> {
        let mut sql = format!(
            "SELECT {SUMMARY_COLUMNS} FROM capture_records
             WHERE record_id > ? AND finished_at_ms >= ?"
        );
        let mut vals: Vec<rusqlite::types::Value> =
            vec![(since as i64).into(), (floor as i64).into()];
        if let Some(h) = non_blank(&f.host) {
            sql.push_str(" AND instr(lower(host), ?) > 0");
            vals.push(h.to_ascii_lowercase().into());
        }
        if let Some(m) = non_blank(&f.method) {
            sql.push_str(" AND lower(method) = ?");
            vals.push(m.to_ascii_lowercase().into());
        }
        if let Some(sc) = f.status_class {
            sql.push_str(" AND status_code / 100 = ?");
            vals.push((sc as i64).into());
        }
        if let Some(p) = non_blank(&f.protocol) {
            sql.push_str(" AND lower(protocol) = ?");
            vals.push(p.to_ascii_lowercase().into());
        }
        if let Some(rid) = f.request_record_id {
            sql.push_str(" AND request_record_id = ?");
            vals.push((rid as i64).into());
        }
        sql.push_str(" ORDER BY record_id ASC LIMIT ?");
        vals.push((limit.min(CAPTURE_MAX_ROWS) as i64).into());
        let mut stmt = self.conn.prepare(&sql)?;
        let rows = stmt
            .query_map(rusqlite::params_from_iter(vals.iter()), row_to_summary)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    }

    /// The full record (bodies + full url/headers) for one `recordId`, or `None`
    /// when it is not retained.
    fn load_detail(&self, record_id: u64) -> rusqlite::Result<Option<CaptureDetail>> {
        let sql = format!(
            "SELECT {SUMMARY_COLUMNS}, req_body, resp_body FROM capture_records
             WHERE record_id = ?1"
        );
        let mut stmt = self.conn.prepare(&sql)?;
        let mut rows = stmt.query_map(rusqlite::params![record_id as i64], |row| {
            let summary = row_to_summary(row)?;
            let req_body: Vec<u8> = row.get(SUMMARY_COLUMN_COUNT)?;
            let resp_body: Vec<u8> = row.get(SUMMARY_COLUMN_COUNT + 1)?;
            let mut detail = CaptureDetail::from_summary(&summary);
            detail.req_body = req_body;
            detail.resp_body = resp_body;
            Ok(detail)
        })?;
        match rows.next() {
            Some(row) => Ok(Some(row?)),
            None => Ok(None),
        }
    }

    fn clear(&self) -> rusqlite::Result<()> {
        self.conn.execute_batch("DELETE FROM capture_records;")
    }

    fn delete(&self, record_id: u64) -> rusqlite::Result<usize> {
        self.conn.execute(
            "DELETE FROM capture_records WHERE record_id = ?1",
            rusqlite::params![record_id as i64],
        )
    }

    fn count(&self, floor: u64) -> rusqlite::Result<usize> {
        self.conn
            .query_row(
                "SELECT COUNT(*) FROM capture_records WHERE finished_at_ms >= ?1",
                rusqlite::params![floor as i64],
                |r| r.get::<_, i64>(0),
            )
            .map(|n| n.max(0) as usize)
    }

    fn min_record_id(&self, floor: u64) -> rusqlite::Result<u64> {
        self.conn
            .query_row(
                "SELECT COALESCE(MIN(record_id),0) FROM capture_records WHERE finished_at_ms >= ?1",
                rusqlite::params![floor as i64],
                |r| r.get::<_, i64>(0),
            )
            .map(|n| n.max(0) as u64)
    }

    fn max_record_id(&self) -> rusqlite::Result<u64> {
        self.conn
            .query_row(
                "SELECT COALESCE(MAX(record_id),0) FROM capture_records",
                [],
                |r| r.get::<_, i64>(0),
            )
            .map(|n| n.max(0) as u64)
    }
}

const SUMMARY_COLUMNS: &str = "record_id, request_record_id, conn_id, host, method, scheme, url, \
     status_code, protocol, req_headers, resp_headers, req_body_preview, resp_body_preview, \
     req_bytes, resp_bytes, content_type, started_at_ms, finished_at_ms, duration_ms, \
     truncated, mitm_failed, ws_frames, failure_reason";

/// Number of columns in [`SUMMARY_COLUMNS`]; `load_detail`'s extra body columns
/// follow at this offset.
const SUMMARY_COLUMN_COUNT: usize = 23;

fn row_to_summary(row: &rusqlite::Row<'_>) -> rusqlite::Result<CaptureSummary> {
    Ok(CaptureSummary {
        record_id: row.get::<_, i64>(0)?.max(0) as u64,
        request_record_id: row.get::<_, i64>(1)?.max(0) as u64,
        conn_id: row.get(2)?,
        host: row.get(3)?,
        method: row.get(4)?,
        scheme: row.get(5)?,
        url: row.get(6)?,
        status_code: row.get::<_, i64>(7)?.max(0) as u16,
        protocol: row.get(8)?,
        req_headers: row.get(9)?,
        resp_headers: row.get(10)?,
        req_body_preview: row.get(11)?,
        resp_body_preview: row.get(12)?,
        req_bytes: row.get::<_, i64>(13)?.max(0) as u64,
        resp_bytes: row.get::<_, i64>(14)?.max(0) as u64,
        content_type: row.get(15)?,
        started_at_ms: row.get::<_, i64>(16)?.max(0) as u64,
        finished_at_ms: row.get::<_, i64>(17)?.max(0) as u64,
        duration_ms: row.get::<_, i64>(18)?.max(0) as u64,
        truncated: row.get::<_, i64>(19)? != 0,
        mitm_failed: row.get::<_, i64>(20)? != 0,
        ws_frames: parse_ws_frames(row.get::<_, String>(21)?),
        failure_reason: row.get(22)?,
    })
}

/// Decode the persisted `ws_frames` JSON column; a malformed value degrades to
/// an empty list rather than failing the whole page/detail read.
fn parse_ws_frames(raw: String) -> Vec<CaptureWsFrame> {
    serde_json::from_str(&raw).unwrap_or_default()
}

/// The capture sink the MITM layer pushes completed exchanges into. It only
/// ever queues a summary + a disk-bound full record — never emits an event and
/// never blocks the dataplane on a flush.
struct StoreSink;

impl CaptureSink for StoreSink {
    fn on_capture(&self, record: CaptureRecord) {
        ingest(record);
    }
}

/// Production sink entry: append a completed capture and bump the shared
/// `proxy.request` dirty counter (reused — no new event type).
pub(crate) fn ingest(record: CaptureRecord) {
    let now = crate::now_ms();
    with_store(|st| {
        st.push_full(record, now);
    });
    crate::requests::mark_external_dirty();
}

/// The shipping [`WsFrameSink`]: accumulates a WebSocket session's frames and
/// turns them into one `protocol:"ws"` capture record on close, so WS frames
/// reach the same bounded store/persistence path as HTTP exchanges.
struct StoreWsSink;

impl WsFrameSink for StoreWsSink {
    fn on_ws_open(&self, host: &str, conn_id: &str, method: &str, url: &str) {
        with_store(|st| st.ws_open(host, conn_id, method, url));
    }

    fn on_ws_frame(&self, host: &str, conn_id: &str, frame: &WsFrameRecord) {
        with_store(|st| st.ws_push_frame(host, conn_id, frame));
    }

    fn on_ws_close(&self, host: &str, conn_id: &str) {
        let changed = with_store(|st| {
            let before = st.next_cursor;
            st.ws_close(host, conn_id);
            st.next_cursor != before
        });
        if changed {
            crate::requests::mark_external_dirty();
        }
    }
}

#[cfg(not(test))]
static STORE: OnceLock<Mutex<CaptureStore>> = OnceLock::new();

#[cfg(not(test))]
fn with_store<R>(f: impl FnOnce(&mut CaptureStore) -> R) -> R {
    let mut guard = STORE
        .get_or_init(|| Mutex::new(CaptureStore::fresh()))
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    f(&mut guard)
}

#[cfg(test)]
thread_local! {
    static TEST_STORE: RefCell<CaptureStore> = RefCell::new(CaptureStore::fresh());
}

/// Tests use a per-thread store so capture-only tests never race the
/// process-global instance.
#[cfg(test)]
fn with_store<R>(f: impl FnOnce(&mut CaptureStore) -> R) -> R {
    TEST_STORE.with(|s| f(&mut s.borrow_mut()))
}

/// Abstraction over the store lock so the lock-releasing DB paths below run
/// identically against the process-global store and a shared test store.
trait StoreAccess {
    fn with<R>(&self, f: impl FnOnce(&mut CaptureStore) -> R) -> R;
}

struct GlobalStore;

impl StoreAccess for GlobalStore {
    fn with<R>(&self, f: impl FnOnce(&mut CaptureStore) -> R) -> R {
        with_store(f)
    }
}

/// The configured durable-sink directory (or `None` while memory-only).
static CONFIGURED_DIR: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// Install the SQLite-backed sinks for the shipping module, reusing the same
/// sink `Arc`s so repeated `configure` calls are cheap and safe. Tests exercise
/// the sinks directly (`install_store_sinks_for_tests`), never through a
/// process-global side effect.
#[cfg(not(test))]
fn install_store_sinks() {
    static CAPTURE_SINK_INST: OnceLock<Arc<dyn CaptureSink>> = OnceLock::new();
    static WS_SINK_INST: OnceLock<Arc<dyn WsFrameSink>> = OnceLock::new();
    let capture = CAPTURE_SINK_INST.get_or_init(|| Arc::new(StoreSink));
    crate::mitm::set_capture_sink(Arc::clone(capture));
    let ws = WS_SINK_INST.get_or_init(|| Arc::new(StoreWsSink));
    crate::mitm::set_ws_frame_sink(Arc::clone(ws));
}

/// Configure the durable capture sink (`<dir>/proxy_captures.db`), seed the ring
/// with the window rows and restore `recordId` continuity. An empty/absent
/// `data_dir` is an explicit **in-memory-only** degrade, never a panic.
pub(crate) fn configure(data_dir: &str) {
    configure_at(data_dir, crate::now_ms());
}

/// [`configure`] with an explicit clock, so restart/retention tests are
/// deterministic. Repeated calls with the same `data_dir` while the DB is open
/// are idempotent (no re-open, no re-seed, no lost/flushed pending).
pub(crate) fn configure_at(data_dir: &str, now: u64) {
    #[cfg(not(test))]
    install_store_sinks();
    let dir = data_dir.trim();
    if dir.is_empty() {
        crate::log_message(
            1,
            "proxy.captures: no data dir, memory-only (persistence disabled)",
        );
        return;
    }
    let same_dir = CONFIGURED_DIR
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_deref()
        == Some(dir);
    if same_dir && with_store(|st| st.db.is_some()) {
        return;
    }
    let path = format!("{}/proxy_captures.db", dir.trim_end_matches('/'));
    // Flush the old sink outside the store lock before switching/opening.
    flush_via(&GlobalStore, now, true);
    let opened = with_store(|st| match Persist::open(&path) {
        Ok(persist) => {
            match persist.seed(now, st.cap) {
                Ok(rows) => st.adopt_seed(rows, &persist),
                Err(e) => {
                    crate::log_message(2, &format!("proxy.captures: seed {path} failed: {e}"))
                }
            }
            st.pending.clear();
            st.pending_bytes = 0;
            st.last_persist_ms = 0;
            st.lost_records = 0;
            st.retention_floor_ms = Some(now.saturating_sub(CAPTURE_RETENTION_MS));
            st.db = Some(Arc::new(Mutex::new(persist)));
            crate::log_message(1, &format!("proxy.captures: persistence enabled at {path}"));
            true
        }
        Err(e) => {
            crate::log_message(2, &format!("proxy.captures: open {path} failed: {e}"));
            false
        }
    });
    if opened {
        *CONFIGURED_DIR.lock().unwrap_or_else(|e| e.into_inner()) = Some(dir.to_string());
    }
}

/// Run a durable flush outside the global store lock: drain the pending batch
/// under the lock, perform the SQLite transaction under the DB mutex only, then
/// re-acquire the store lock to apply the result/re-queue on failure.
fn flush_via<S: StoreAccess>(store: &S, now: u64, force: bool) -> usize {
    let Some((db, batch, now)) = store.with(|st| st.take_flush_batch(now, force)) else {
        return 0;
    };
    let result = {
        let mut guard = db.lock().unwrap_or_else(|e| e.into_inner());
        guard.upsert_batch(&batch, now)
    };
    store.with(|st| st.complete_flush(result, batch, now))
}

/// Flush the bounded pending queue immediately, ignoring the 5s interval gate.
/// Returns rows pruned. A no-op without a configured sink or with nothing
/// pending.
pub(crate) fn flush_now(now: u64) -> usize {
    flush_via(&GlobalStore, now, true)
}

/// Flush the bounded pending queue when the 5s interval has elapsed. Returns
/// rows pruned. A no-op without a configured sink or with nothing pending.
pub(crate) fn maybe_persist(now: u64) -> usize {
    flush_via(&GlobalStore, now, false)
}

/// One page of the capture timeline over the process-global store. The DB query
/// runs outside the store lock so a slow SQLite read never blocks captures.
fn snapshot_via<S: StoreAccess>(
    store: &S,
    since: u64,
    limit: usize,
    filter: &CaptureFilter,
) -> CapturePage {
    let plan = store.with(|st| {
        st.db.as_ref().map(|db| {
            (
                Arc::clone(db),
                st.retention_floor_ms.unwrap_or(0),
                st.next_cursor,
                st.cap,
                st.dropped,
                st.evicted,
            )
        })
    });
    if let Some((db, floor, next_cursor, capacity, dropped, evicted)) = plan {
        let result = {
            let guard = db.lock().unwrap_or_else(|e| e.into_inner());
            match guard.load_page(since, limit, floor, filter) {
                Ok(records) => {
                    let first_cursor = guard.min_record_id(floor).unwrap_or(0);
                    let retained = guard.count(floor).unwrap_or(0);
                    Ok(CapturePage {
                        records,
                        next_cursor,
                        first_cursor,
                        retained,
                        capacity,
                        dropped,
                        evicted,
                    })
                }
                Err(e) => Err(e),
            }
        };
        match result {
            Ok(page) => return page,
            Err(e) => {
                crate::log_message(2, &format!("proxy.captures: read failed: {e}"));
            }
        }
        return store.with(|st| st.snapshot_from_ring(since, limit, filter));
    }
    store.with(|st| st.snapshot_from_ring(since, limit, filter))
}

/// One page of the capture timeline over the process-global store.
pub(crate) fn snapshot(since: u64, limit: usize, filter: &CaptureFilter) -> CapturePage {
    snapshot_via(&GlobalStore, since, limit, filter)
}

/// One full record by `recordId` over the process-global store. A pending record
/// is cloned as an `Arc` and a durable row is read after releasing the store
/// lock, so a large body read never blocks `push_full`.
fn detail_via<S: StoreAccess>(
    store: &S,
    record_id: u64,
) -> Result<Option<CaptureDetail>, ModuleError> {
    enum Lookup {
        Pending(Arc<CaptureRecord>),
        Db(Arc<Mutex<Persist>>),
        Ring,
    }
    let lookup = store.with(|st| {
        if let Some(full) = st.pending.iter().find(|r| r.record_id == record_id) {
            return Lookup::Pending(Arc::clone(full));
        }
        match &st.db {
            Some(db) => Lookup::Db(Arc::clone(db)),
            None => Lookup::Ring,
        }
    });
    match lookup {
        Lookup::Pending(full) => guard_body_size(CaptureDetail::from_full(&full)),
        Lookup::Db(db) => {
            let row = {
                let guard = db.lock().unwrap_or_else(|e| e.into_inner());
                guard.load_detail(record_id).map_err(store_failed)?
            };
            if let Some(detail) = row {
                return guard_body_size(detail);
            }
            store.with(|st| Ok(st.detail_from_ring(record_id)))
        }
        Lookup::Ring => store.with(|st| Ok(st.detail_from_ring(record_id))),
    }
}

/// One full record by `recordId` over the process-global store.
pub(crate) fn detail(record_id: u64) -> Result<Option<CaptureDetail>, ModuleError> {
    detail_via(&GlobalStore, record_id)
}

/// Delete one record over the process-global store. Bumps the shared dirty
/// counter only on an actual removal (reused — no new event type).
pub(crate) fn delete(record_id: u64) -> bool {
    let removed = with_store(|st| st.delete(record_id));
    if removed {
        crate::requests::mark_external_dirty();
    }
    removed
}

// ==================== Todo 12: `captures.*` dispatch arms ====================

/// `captures.get` request body:
/// `{ "cursor"?: recordId, "limit"?: number, "filter"?: { ... } }`.
#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CaptureGetRequest {
    #[serde(default)]
    pub cursor: Option<u64>,
    #[serde(default)]
    pub limit: Option<usize>,
    #[serde(default)]
    pub filter: CaptureFilter,
}

/// `captures.detail` request body: `{ "recordId": recordId }`.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CaptureDetailRequest {
    pub record_id: u64,
}

/// `captures.get` arm. A present-but-non-`u64` `cursor` is the structured
/// `PROXY_CAPTURE_CURSOR_INVALID` (422); any other malformed body is a generic
/// 422. Never a panic.
pub(crate) fn get_arm(payload: &[u8]) -> Result<Vec<u8>, ModuleError> {
    let req: CaptureGetRequest = if payload.is_empty() {
        CaptureGetRequest::default()
    } else {
        let value: serde_json::Value = serde_json::from_slice(payload).map_err(|e| {
            ModuleError::invalid_arg(format!("captures.get payload must be a JSON object: {e}"))
        })?;
        if let Some(cursor) = value.get("cursor") {
            if cursor.as_u64().is_none() {
                return Err(ModuleError::new(
                    StatusCode::InvalidArgument,
                    ERR_CAPTURE_CURSOR_INVALID,
                    format!("captures.get cursor must be a non-negative integer, got {cursor}"),
                ));
            }
        }
        serde_json::from_value(value).map_err(|e| {
            ModuleError::invalid_arg(format!("captures.get payload must be a JSON object: {e}"))
        })?
    };
    let cursor = req.cursor.unwrap_or(0);
    let limit = req.limit.unwrap_or(DEFAULT_CAPTURE_LIMIT);
    let page = snapshot(cursor, limit, &req.filter);
    crate::ok_serialized(&page)
}

/// `captures.detail` arm. An unknown `recordId` is `PROXY_CAPTURE_NOT_FOUND`
/// (404); a durable read failure is `PROXY_CAPTURE_STORE_FAILED` (500).
pub(crate) fn detail_arm(payload: &[u8]) -> Result<Vec<u8>, ModuleError> {
    let req: CaptureDetailRequest = serde_json::from_slice(payload).map_err(|e| {
        ModuleError::invalid_arg(format!("captures.detail payload must be a JSON object: {e}"))
    })?;
    match detail(req.record_id)? {
        Some(d) => crate::ok_serialized(&d),
        None => Err(ModuleError::new(
            StatusCode::ModuleNotFound,
            ERR_CAPTURE_NOT_FOUND,
            format!("capture record not found: {}", req.record_id),
        )),
    }
}

/// `captures.reset` arm. Drops every retained record (the cursor stays
/// monotonic) and reports how many were cleared.
pub(crate) fn reset_arm() -> Result<Vec<u8>, ModuleError> {
    let cleared = with_store(|st| st.clear())?;
    crate::ok_data(serde_json::json!({ "ok": true, "cleared": cleared }))
}

/// `captures.delete` request body: `{ "recordId": recordId }`.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CaptureDeleteRequest {
    pub record_id: u64,
}

/// `captures.delete` arm. Idempotent: an unknown `recordId` is
/// `{ok:true,removed:false}` (never `PROXY_CAPTURE_NOT_FOUND`).
pub(crate) fn delete_arm(payload: &[u8]) -> Result<Vec<u8>, ModuleError> {
    let req: CaptureDeleteRequest = serde_json::from_slice(payload).map_err(|e| {
        ModuleError::invalid_arg(format!("captures.delete payload must be a JSON object: {e}"))
    })?;
    let removed = delete(req.record_id);
    crate::ok_data(serde_json::json!({ "ok": true, "removed": removed }))
}

// ==================== Todo 14: `capture.rules.*` store + arms ====================

/// `capture.rules.set` `kind` values.
pub(crate) const RULE_KIND_REPLACE: &str = "replace";
pub(crate) const RULE_KIND_LOCAL: &str = "local";

/// `capture.rules.set` `matchType` values (Todo 33). `exact` is the frozen
/// default: an absent field (old clients / old on-disk rules) stays exact.
pub(crate) const RULE_MATCH_EXACT: &str = "exact";
pub(crate) const RULE_MATCH_PREFIX: &str = "prefix";
pub(crate) const RULE_MATCH_GLOB: &str = "glob";
pub(crate) const RULE_MATCH_REGEX: &str = "regex";

fn default_match_type() -> String {
    RULE_MATCH_EXACT.to_string()
}

/// Persisted rewrite-rule table filename, beside the other module JSON stores.
const CAPTURE_RULES_FILE: &str = "capture_rules.json";
/// On-disk schema version for `capture_rules.json`.
const RULE_SCHEMA_VERSION: u32 = 1;
/// Longest accepted rule id (mirrors the profile id bound).
const RULE_ID_MAX_BYTES: usize = 64;

/// One persisted HTTP rewrite rule (`capture.rules.*`, Todo 14). The rewrite
/// **matching/execution** lives in the MITM path (todo 15); this is the stored
/// table only.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CaptureRule {
    pub id: String,
    pub enabled: bool,
    /// Optional request-method filter; `null` matches any method.
    pub method: Option<String>,
    /// URL pattern; matched per [`CaptureRule::match_type`].
    pub url: String,
    /// `"replace"` | `"local"`.
    pub kind: String,
    pub status_code: Option<u16>,
    pub resp_headers: Option<String>,
    pub resp_body: Option<String>,
    /// Free-form operator note (plan task 32); stored and echoed only.
    pub remark: Option<String>,
    /// Stored only; the MITM rewrite path (todo 15) does not inject it yet.
    pub delay_ms: u64,
    pub created_at_ms: u64,
    pub hit_count: u64,
    /// URL match type (Todo 33): `exact` (default) | `prefix` | `glob` | `regex`.
    #[serde(default = "default_match_type")]
    pub match_type: String,
}

/// `capture.rules.set` request body:
/// `{ "id"?, "enabled", "method"?, "url", "kind", "statusCode"?, "headers"?, "body"?, "remark"?, "delayMs"?, "matchType"? }`.
/// `headers`/`body` are the *request* spellings of [`CaptureRule::resp_headers`] /
/// [`CaptureRule::resp_body`] (the rule describes the response to serve).
/// `matchType` is optional and defaults to `"exact"`.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct CaptureRuleSetRequest {
    #[serde(default)]
    id: Option<String>,
    enabled: bool,
    #[serde(default)]
    method: Option<String>,
    url: String,
    kind: String,
    #[serde(default)]
    status_code: Option<u16>,
    #[serde(default)]
    headers: Option<String>,
    #[serde(default)]
    body: Option<String>,
    #[serde(default)]
    remark: Option<String>,
    #[serde(default)]
    delay_ms: Option<u64>,
    #[serde(default = "default_match_type")]
    match_type: String,
}

/// `capture.rules.remove` request body: `{ "id": string }`.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct CaptureRuleRemoveRequest {
    id: String,
}

/// On-disk `capture_rules.json` shape. `nextSeq` is persisted so a minted id
/// never collides across restarts.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RuleFile {
    #[serde(default)]
    schema_version: u32,
    #[serde(default)]
    next_seq: u64,
    #[serde(default)]
    rules: Vec<CaptureRule>,
}

/// Precompiled URL matcher owned by a published [`RuleEntry`]. Building it once
/// on publish/load removes all runtime compilation/allocation (and the old
/// global regex cache mutex) from the dataplane hit path.
#[derive(Clone)]
enum CompiledMatcher {
    Exact,
    Prefix,
    /// Precompiled glob pattern tokens (`*`, `?`, or literal chars).
    Glob(Arc<[char]>),
    /// `None` when a corrupt loaded rule carries an uncompilable regex; such a
    /// rule simply never matches.
    Regex(Option<Arc<regex::Regex>>),
}

impl CompiledMatcher {
    fn compile(match_type: &str, pattern: &str) -> Self {
        match match_type {
            RULE_MATCH_PREFIX => Self::Prefix,
            RULE_MATCH_GLOB => Self::Glob(pattern.chars().collect::<Vec<_>>().into()),
            RULE_MATCH_REGEX => Self::Regex(regex::Regex::new(pattern).ok().map(Arc::new)),
            // `exact` and any unknown type degrade to exact match.
            _ => Self::Exact,
        }
    }

    fn matches(&self, pattern: &str, url: &str) -> bool {
        match self {
            Self::Exact => pattern == url,
            Self::Prefix => url.starts_with(pattern),
            Self::Glob(tokens) => glob_tokens_match(tokens, url),
            Self::Regex(re) => re.as_ref().map(|re| re.is_match(url)).unwrap_or(false),
        }
    }
}

/// One rule in the published table. `hitCount` is an atomic so a dataplane hit
/// is counted without ever taking the writer mutex; the wire `hitCount` is
/// materialized on read/persist.
struct RuleEntry {
    rule: CaptureRule,
    matcher: CompiledMatcher,
    hits: AtomicU64,
}

impl RuleEntry {
    fn new(mut rule: CaptureRule, hits: u64) -> Arc<Self> {
        rule.hit_count = 0;
        let matcher = CompiledMatcher::compile(&rule.match_type, &rule.url);
        Arc::new(Self {
            rule,
            matcher,
            hits: AtomicU64::new(hits),
        })
    }

    fn matches(&self, method: &str, url: &str) -> bool {
        self.rule.enabled
            && self
                .rule
                .method
                .as_deref()
                .map(|m| m.eq_ignore_ascii_case(method))
                .unwrap_or(true)
            && self.matcher.matches(&self.rule.url, url)
    }

    fn materialize(&self) -> CaptureRule {
        let mut rule = self.rule.clone();
        rule.hit_count = self.hits.load(Ordering::Relaxed);
        rule
    }
}

/// Authoritative, writer-only table + persistence state. The dataplane never
/// touches it.
struct RuleData {
    entries: Vec<Arc<RuleEntry>>,
    /// Next minted id sequence, persisted across restarts.
    next_seq: u64,
    /// Configured data dir; empty = memory-only.
    dir: String,
}

/// Process-global rewrite-rule table. The dataplane reads an immutable
/// [`RuleStore::snapshot`] (its `RwLock` is held only long enough to clone the
/// `Arc`) and never holds any lock across a dial; writers mutate
/// [`RuleStore::inner`] and publish the new snapshot atomically.
struct RuleStore {
    inner: Mutex<RuleData>,
    published: RwLock<Arc<Vec<Arc<RuleEntry>>>>,
}

impl RuleStore {
    fn fresh() -> Self {
        Self {
            inner: Mutex::new(RuleData {
                entries: Vec::new(),
                next_seq: 1,
                dir: String::new(),
            }),
            published: RwLock::new(Arc::new(Vec::new())),
        }
    }

    /// Current immutable read view: the lock is held only for an `Arc` clone, so
    /// a hit never waits on a writer's disk I/O.
    fn snapshot(&self) -> Arc<Vec<Arc<RuleEntry>>> {
        let guard = self.published.read().unwrap_or_else(|e| e.into_inner());
        Arc::clone(&guard)
    }

    fn publish(&self, entries: &[Arc<RuleEntry>]) {
        let mut guard = self.published.write().unwrap_or_else(|e| e.into_inner());
        *guard = Arc::new(entries.to_vec());
    }

    fn get_rules(&self) -> Vec<CaptureRule> {
        let mut out: Vec<CaptureRule> =
            self.snapshot().iter().map(|e| e.materialize()).collect();
        out.sort_by(|a, b| {
            a.created_at_ms
                .cmp(&b.created_at_ms)
                .then_with(|| a.id.cmp(&b.id))
        });
        out
    }

    /// Match the first enabled rule and count the hit without a writer lock.
    fn match_rule(&self, method: &str, url: &str) -> Option<CaptureRule> {
        let snapshot = self.snapshot();
        let entry = snapshot.iter().find(|e| e.matches(method, url))?;
        entry.hits.fetch_add(1, Ordering::Relaxed);
        Some(entry.materialize())
    }

    /// Upsert a rule. A present `id` updates in place, preserving `createdAtMs`
    /// and `hitCount`; an absent `id` mints a new one. Rejects invalid input
    /// (422) and the table/entry size caps (507) **before** mutating.
    fn upsert(&self, payload: &[u8]) -> Result<CaptureRule, ModuleError> {
        let req: CaptureRuleSetRequest = serde_json::from_slice(payload).map_err(|e| {
            rule_invalid(format!("capture.rules.set payload must be a JSON object: {e}"))
        })?;
        let url = req.url.trim().to_string();
        let match_type = normalize_match_type(&req.match_type)?;
        validate_rule_pattern(&match_type, &url)?;
        if req.kind != RULE_KIND_REPLACE && req.kind != RULE_KIND_LOCAL {
            return Err(rule_invalid(format!(
                "kind must be \"replace\" or \"local\", got {:?}",
                req.kind
            )));
        }
        if let Some(id) = &req.id {
            validate_rule_id(id)?;
        }
        let method = req
            .method
            .as_deref()
            .map(str::trim)
            .filter(|m| !m.is_empty())
            .map(str::to_string);

        let mut data = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let existing = req
            .id
            .as_ref()
            .and_then(|id| data.entries.iter().position(|e| &e.rule.id == id));
        let (id, created_at_ms, hits) = match existing {
            Some(i) => (
                data.entries[i].rule.id.clone(),
                data.entries[i].rule.created_at_ms,
                data.entries[i].hits.load(Ordering::Relaxed),
            ),
            None => {
                if data.entries.len() >= CAPTURE_RULE_CAP {
                    return Err(rule_limit(format!(
                        "capture rule table is full (cap {CAPTURE_RULE_CAP})"
                    )));
                }
                let id = match req.id.clone() {
                    Some(id) => id,
                    None => data.mint_id(),
                };
                (id, crate::now_ms(), 0)
            }
        };
        let rule = CaptureRule {
            id,
            enabled: req.enabled,
            method,
            url,
            kind: req.kind,
            status_code: req.status_code,
            resp_headers: req.headers,
            resp_body: req.body,
            remark: req.remark.filter(|r| !r.is_empty()),
            delay_ms: req.delay_ms.unwrap_or(0),
            created_at_ms,
            hit_count: hits,
            match_type,
        };
        let size = serde_json::to_vec(&rule).map(|v| v.len()).unwrap_or(0);
        if size > CAPTURE_RULE_ENTRY_MAX_BYTES {
            return Err(rule_limit(format!(
                "capture rule is {size} B > cap {CAPTURE_RULE_ENTRY_MAX_BYTES} B"
            )));
        }
        let entry = RuleEntry::new(rule.clone(), hits);
        match existing {
            Some(i) => data.entries[i] = entry,
            None => data.entries.push(entry),
        }
        data.persist();
        self.publish(&data.entries);
        Ok(rule)
    }

    /// Remove by id. Idempotent: `false` when the id is unknown. Persists only
    /// when something was actually removed.
    fn remove(&self, payload: &[u8]) -> Result<bool, ModuleError> {
        let req: CaptureRuleRemoveRequest = serde_json::from_slice(payload).map_err(|e| {
            rule_invalid(format!("capture.rules.remove payload must be a JSON object: {e}"))
        })?;
        let mut data = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let Some(i) = data.entries.iter().position(|e| e.rule.id == req.id) else {
            return Ok(false);
        };
        data.entries.remove(i);
        data.persist();
        self.publish(&data.entries);
        Ok(true)
    }
}

impl RuleData {
    fn mint_id(&mut self) -> String {
        loop {
            let id = format!("r{}", self.next_seq);
            self.next_seq += 1;
            if !self.entries.iter().any(|e| e.rule.id == id) {
                return id;
            }
        }
    }

    /// Atomic JSON write (`tmp` + rename) so a reader never sees a partial file.
    /// Runs under `inner` only — never under `published` — so a slow disk write
    /// can never stall a dataplane hit.
    fn persist(&self) {
        if self.dir.is_empty() {
            return;
        }
        let path = std::path::Path::new(&self.dir).join(CAPTURE_RULES_FILE);
        let file = RuleFile {
            schema_version: RULE_SCHEMA_VERSION,
            next_seq: self.next_seq,
            rules: self.entries.iter().map(|e| e.materialize()).collect(),
        };
        let Ok(bytes) = serde_json::to_vec(&file) else { return };
        let tmp = path.with_extension("json.tmp");
        if std::fs::write(&tmp, &bytes).is_ok() {
            let _ = std::fs::rename(&tmp, &path);
        }
    }
}

/// Load `capture_rules.json` (bounded + id-sequence-safe). An absent file is a
/// normal first run; a corrupt/unreadable one is **skipped with a warn** so a
/// damaged store never bricks module creation and never panics.
fn load_rule_store(dir: &str) -> RuleStore {
    let store = RuleStore::fresh();
    let dir = dir.trim();
    if dir.is_empty() {
        return store;
    }
    let path = std::path::Path::new(dir).join(CAPTURE_RULES_FILE);
    let file = match std::fs::read(&path) {
        Ok(bytes) => match serde_json::from_slice::<RuleFile>(&bytes) {
            Ok(file) => Some(file),
            Err(e) => {
                crate::log_message(
                    2,
                    &format!("proxy.captures: {path:?} corrupt, skipping rules: {e}"),
                );
                None
            }
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => {
            crate::log_message(
                2,
                &format!("proxy.captures: {path:?} unreadable, skipping rules: {e}"),
            );
            None
        }
    };
    let (rules, next_seq) = match file {
        Some(file) => {
            let total = file.rules.len();
            let rules: Vec<CaptureRule> = file.rules.into_iter().take(CAPTURE_RULE_CAP).collect();
            if total > CAPTURE_RULE_CAP {
                crate::log_message(
                    2,
                    &format!(
                        "proxy.captures: {path:?} has {total} rules > cap {CAPTURE_RULE_CAP}, truncated"
                    ),
                );
            }
            let max_seq = rules
                .iter()
                .filter_map(|r| r.id.strip_prefix('r')?.parse::<u64>().ok())
                .max()
                .unwrap_or(0);
            (rules, file.next_seq.max(max_seq + 1).max(1))
        }
        None => (Vec::new(), 1),
    };
    let mut data = store.inner.lock().unwrap_or_else(|e| e.into_inner());
    data.entries = rules
        .into_iter()
        .map(|r| {
            let hits = r.hit_count;
            RuleEntry::new(r, hits)
        })
        .collect();
    data.next_seq = next_seq;
    data.dir = dir.to_string();
    store.publish(&data.entries);
    drop(data);
    store
}

fn rule_invalid(message: impl Into<String>) -> ModuleError {
    ModuleError::new(StatusCode::InvalidArgument, ERR_CAPTURE_RULE_INVALID, message)
}

fn rule_limit(message: impl Into<String>) -> ModuleError {
    ModuleError::new(StatusCode::ResourceExhausted, ERR_CAPTURE_RULE_LIMIT, message)
}

fn validate_rule_id(id: &str) -> Result<(), ModuleError> {
    let ok = !id.is_empty()
        && id.len() <= RULE_ID_MAX_BYTES
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_');
    if ok {
        Ok(())
    } else {
        Err(rule_invalid(format!(
            "rule id must match [A-Za-z0-9_-]{{1,{RULE_ID_MAX_BYTES}}}, got {id:?}"
        )))
    }
}

fn validate_rule_url(url: &str) -> Result<(), ModuleError> {
    let parsed = url::Url::parse(url)
        .map_err(|e| rule_invalid(format!("url must be an absolute http(s) URL: {e}")))?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err(rule_invalid(format!(
            "url scheme must be http or https, got {:?}",
            parsed.scheme()
        )));
    }
    if parsed.host_str().map(str::is_empty).unwrap_or(true) {
        return Err(rule_invalid("url must include a host"));
    }
    Ok(())
}

fn normalize_match_type(raw: &str) -> Result<String, ModuleError> {
    match raw {
        RULE_MATCH_EXACT | RULE_MATCH_PREFIX | RULE_MATCH_GLOB | RULE_MATCH_REGEX => {
            Ok(raw.to_string())
        }
        other => Err(rule_invalid(format!(
            "matchType must be one of exact/prefix/glob/regex, got {other:?}"
        ))),
    }
}

/// Validate the rule's `url` as the pattern its `match_type` requires. `exact`
/// and `prefix` are literal URLs; `glob` is an http(s)-prefixed wildcard; a
/// `regex` must compile (rejected up front, never per request).
fn validate_rule_pattern(match_type: &str, url: &str) -> Result<(), ModuleError> {
    if url.trim().is_empty() {
        return Err(rule_invalid("url must not be empty"));
    }
    match match_type {
        RULE_MATCH_EXACT | RULE_MATCH_PREFIX => validate_rule_url(url),
        RULE_MATCH_GLOB => {
            let lower = url.to_ascii_lowercase();
            if lower.starts_with("http://") || lower.starts_with("https://") {
                Ok(())
            } else {
                Err(rule_invalid("glob url must start with http:// or https://"))
            }
        }
        RULE_MATCH_REGEX => regex::Regex::new(url)
            .map(|_| ())
            .map_err(|e| rule_invalid(format!("invalid regex url: {e}"))),
        _ => Err(rule_invalid(format!("unknown matchType {match_type:?}"))),
    }
}

static RULE_STORE: OnceLock<RuleStore> = OnceLock::new();

/// The one process-global rule table. Shipping and tests share it, so the
/// dataplane read path is exercised exactly as it runs in production.
fn rule_store() -> &'static RuleStore {
    RULE_STORE.get_or_init(RuleStore::fresh)
}

/// Install the persisted rule table on module create (`lib.rs::create_impl`).
pub(crate) fn configure_rules(data_dir: &str) {
    let loaded = load_rule_store(data_dir);
    let loaded_data = std::mem::replace(
        &mut *loaded.inner.lock().unwrap_or_else(|e| e.into_inner()),
        RuleData {
            entries: Vec::new(),
            next_seq: 1,
            dir: String::new(),
        },
    );
    let store = rule_store();
    let mut data = store.inner.lock().unwrap_or_else(|e| e.into_inner());
    *data = loaded_data;
    store.publish(&data.entries);
}

/// The whole rule table, ordered `(createdAtMs asc, id asc)`.
pub(crate) fn rules_get() -> Vec<CaptureRule> {
    rule_store().get_rules()
}

/// `capture.rules.set`: validate + upsert + persist.
pub(crate) fn rules_set(payload: &[u8]) -> Result<CaptureRule, ModuleError> {
    rule_store().upsert(payload)
}

/// `capture.rules.remove`: delete by id (idempotent) + persist.
pub(crate) fn rules_remove(payload: &[u8]) -> Result<bool, ModuleError> {
    rule_store().remove(payload)
}

/// `capture.rules.get` arm.
pub(crate) fn rules_get_arm() -> Result<Vec<u8>, ModuleError> {
    crate::ok_data(serde_json::json!({ "rules": rules_get() }))
}

/// `capture.rules.set` arm.
pub(crate) fn rules_set_arm(payload: &[u8]) -> Result<Vec<u8>, ModuleError> {
    let rule = rules_set(payload)?;
    let data = serde_json::to_value(&rule).map_err(|e| ModuleError::internal(e.to_string()))?;
    crate::ok_data(data)
}

/// `capture.rules.remove` arm.
pub(crate) fn rules_remove_arm(payload: &[u8]) -> Result<Vec<u8>, ModuleError> {
    let removed = rules_remove(payload)?;
    crate::ok_data(serde_json::json!({ "ok": true, "removed": removed }))
}

/// Todo 15 read seam: an on-demand snapshot source for the rewrite rules the
/// MITM HTTP path applies. A matched rule is cloned out before the caller dials,
/// so no store lock is ever held across the dataplane.
pub(crate) trait CaptureRuleSource: Send + Sync {
    fn match_rule(&self, method: &str, url: &str) -> Option<CaptureRule>;
}

/// Production rule source: todo 14's store.
pub(crate) struct StoreRuleSource;

impl CaptureRuleSource for StoreRuleSource {
    fn match_rule(&self, method: &str, url: &str) -> Option<CaptureRule> {
        match_enabled_rule(method, url)
    }
}

/// An *enabled* rule matches its `url` **by `match_type`**, plus the optional
/// method filter (absent = any method; present = case-insensitive). Ad-hoc/test
/// helper over a plain [`CaptureRule`]; the production hit path (`match_rule`)
/// uses the precompiled [`RuleEntry`] matcher instead.
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn rule_matches(rule: &CaptureRule, method: &str, url: &str) -> bool {
    if !rule.enabled {
        return false;
    }
    if let Some(m) = rule.method.as_deref() {
        if !m.eq_ignore_ascii_case(method) {
            return false;
        }
    }
    match rule.match_type.as_str() {
        RULE_MATCH_PREFIX => url.starts_with(&rule.url),
        RULE_MATCH_GLOB => glob_matches(&rule.url, url),
        RULE_MATCH_REGEX => regex::Regex::new(&rule.url)
            .map(|re| re.is_match(url))
            .unwrap_or(false),
        // `exact` and any unknown type degrade to exact, so a corrupt store can
        // never match unexpectedly.
        _ => rule.url == url,
    }
}

/// `*` matches any run (including empty, across `/`); `?` matches exactly one
/// Unicode scalar. Two-pointer match with no allocation (byte-offset stepping,
/// preserving UTF-8 character semantics).
#[cfg_attr(not(test), allow(dead_code))]
fn glob_matches(pattern: &str, text: &str) -> bool {
    let (mut pi, mut ti) = (0usize, 0usize);
    let mut star: Option<usize> = None;
    let mut star_ti = 0usize;
    while ti < text.len() {
        let tc = text[ti..].chars().next().expect("ti is a char boundary");
        let pc = pattern[pi..].chars().next();
        if pi < pattern.len() && (pc == Some('?') || pc == Some(tc)) {
            pi += pc.map(char::len_utf8).unwrap_or(0);
            ti += tc.len_utf8();
        } else if pi < pattern.len() && pc == Some('*') {
            star = Some(pi);
            star_ti = ti;
            pi += 1;
        } else if let Some(sp) = star {
            pi = sp + 1;
            let Some(c) = text[star_ti..].chars().next() else {
                return false;
            };
            star_ti += c.len_utf8();
            ti = star_ti;
        } else {
            return false;
        }
    }
    while pi < pattern.len() && pattern[pi..].chars().next() == Some('*') {
        pi += 1;
    }
    pi == pattern.len()
}

/// Precompiled-token form of [`glob_matches`]: `pattern` is already a char
/// slice, and `text` is stepped by UTF-8 byte offsets without allocating.
fn glob_tokens_match(pattern: &[char], text: &str) -> bool {
    let (mut pi, mut ti) = (0usize, 0usize);
    let mut star: Option<usize> = None;
    let mut star_ti = 0usize;
    while ti < text.len() {
        let tc = text[ti..].chars().next().expect("ti is a char boundary");
        if pi < pattern.len() && (pattern[pi] == '?' || pattern[pi] == tc) {
            pi += 1;
            ti += tc.len_utf8();
        } else if pi < pattern.len() && pattern[pi] == '*' {
            star = Some(pi);
            star_ti = ti;
            pi += 1;
        } else if let Some(sp) = star {
            pi = sp + 1;
            let Some(c) = text[star_ti..].chars().next() else {
                return false;
            };
            star_ti += c.len_utf8();
            ti = star_ti;
        } else {
            return false;
        }
    }
    while pi < pattern.len() && pattern[pi] == '*' {
        pi += 1;
    }
    pi == pattern.len()
}

/// Match the first enabled rule, bump its `hitCount`, and return a snapshot.
/// `hitCount` is bumped in memory only: the dataplane must not write
/// `capture_rules.json` on every request (a later `set` persists it).
pub(crate) fn match_enabled_rule(method: &str, url: &str) -> Option<CaptureRule> {
    rule_store().match_rule(method, url)
}

#[cfg(test)]
pub(crate) fn rules_reset_for_tests() {
    let store = rule_store();
    let mut data = store.inner.lock().unwrap_or_else(|e| e.into_inner());
    *data = RuleData {
        entries: Vec::new(),
        next_seq: 1,
        dir: String::new(),
    };
    store.publish(&data.entries);
}

#[cfg(test)]
pub(crate) fn rules_count_for_tests() -> usize {
    rule_store().snapshot().len()
}

#[cfg(test)]
pub(crate) fn rules_seed_for_tests(rules: Vec<CaptureRule>) {
    let store = rule_store();
    let mut data = store.inner.lock().unwrap_or_else(|e| e.into_inner());
    data.entries = rules
        .into_iter()
        .map(|r| {
            let hits = r.hit_count;
            RuleEntry::new(r, hits)
        })
        .collect();
    store.publish(&data.entries);
}

/// Serialises tests that mutate the process-global rule table. T16 promotes the
/// rule store to a process-global (the dataplane read path runs on tokio worker
/// threads), so rule tests must not interleave their set/remove cycles.
#[cfg(test)]
pub(crate) fn rules_test_guard() -> std::sync::MutexGuard<'static, ()> {
    static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
    LOCK.lock().unwrap_or_else(|e| e.into_inner())
}

/// The directory the capture sink is configured against (test proof).
#[cfg(test)]
pub(crate) fn configured_dir_for_tests() -> Option<String> {
    CONFIGURED_DIR
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}

#[cfg(test)]
pub(crate) fn reset_for_tests() {
    with_store(|st| *st = CaptureStore::fresh());
}

/// Install the shipping store-backed capture/WS sinks, which the non-test
/// module does at `configure` time. Tests drive the production dataplane and
/// then read back through `snapshot`/`detail`, so the real sink must be live.
#[cfg(test)]
pub(crate) fn install_store_sinks_for_tests() {
    crate::mitm::set_capture_sink(Arc::new(StoreSink));
    crate::mitm::set_ws_frame_sink(Arc::new(StoreWsSink));
}

/// Flush the pending queue immediately (no interval gate). Test seam.
#[cfg(test)]
pub(crate) fn flush_for_tests(now: u64) -> usize {
    flush_via(&GlobalStore, now, true)
}

/// Flush pending writes and drop the connection — simulates a process close in
/// the restart round-trip test.
#[cfg(test)]
pub(crate) fn close_for_tests(now: u64) {
    let _ = flush_via(&GlobalStore, now, true);
    with_store(|st| {
        st.db = None;
    });
}

#[cfg(test)]
pub(crate) fn db_configured_for_tests() -> bool {
    with_store(|st| st.db.is_some())
}

#[cfg(test)]
pub(crate) fn next_record_id_for_tests() -> u64 {
    with_store(|st| st.next_record_id)
}

#[cfg(test)]
pub(crate) fn db_row_count_for_tests() -> Option<usize> {
    let db = with_store(|st| st.db.clone())?;
    let guard = db.lock().unwrap_or_else(|e| e.into_inner());
    guard.count(0).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A full record fixture: distinct url/host/preview per `seq` so a paged
    /// read can be checked field-by-field against what was written.
    fn fixture(seq: usize, now: u64) -> CaptureRecord {
        CaptureRecord {
            record_id: 0,
            request_record_id: seq as u64,
            conn_id: format!("conn-{seq}"),
            host: format!("h{seq}.example"),
            method: "GET".to_string(),
            scheme: "https".to_string(),
            url: format!("https://h{seq}.example/path/{seq}"),
            status_code: 200,
            protocol: "h1".to_string(),
            req_headers: format!("host: h{seq}.example\r\n"),
            resp_headers: "content-type: text/plain\r\n".to_string(),
            req_body_preview: vec![b'a'; 8],
            resp_body_preview: format!("body-{seq}").into_bytes(),
            req_body: vec![b'a'; 8],
            resp_body: format!("body-{seq}").into_bytes(),
            req_bytes: 8,
            resp_bytes: 7,
            content_type: "text/plain".to_string(),
            started_at_ms: now,
            finished_at_ms: now + 5,
            duration_ms: 5,
            truncated: false,
            mitm_failed: false,
            failure_reason: String::new(),
            ws_frames: Vec::new(),
        }
    }

    fn take_request_events() -> Vec<serde_json::Value> {
        let drained = std::mem::take(
            &mut *crate::TEST_EMITTED
                .lock()
                .unwrap_or_else(|e| e.into_inner()),
        );
        drained
            .into_iter()
            .filter(|(kind, _)| kind == crate::EVT_REQUEST)
            .map(|(_, payload)| {
                serde_json::from_slice(&payload).expect("proxy.request payload must be JSON")
            })
            .collect()
    }

    fn unique_temp_dir(tag: &str) -> std::path::PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let dir = std::env::temp_dir().join(format!("gstore_captures_{tag}_{nanos}"));
        std::fs::create_dir_all(&dir).expect("create temp dir");
        dir
    }

    /// Acceptance: write → paged read is consistent (every returned field equals
    /// what was written; the pages cover exactly the written records in order).
    #[test]
    fn captures_store_write_read_paged_consistent() {
        let mut st = CaptureStore::fresh();
        let mut ids = Vec::new();
        for i in 0..5 {
            ids.push(st.push_full(fixture(i, 1_000 + i as u64), 1_000 + i as u64));
        }

        let p1 = st.snapshot(0, 2, &CaptureFilter::default());
        assert_eq!(p1.records.len(), 2, "first page honors the limit");
        assert_eq!(p1.retained, 5);
        assert_eq!(p1.capacity, CAPTURE_RING_CAP);
        assert_eq!(p1.first_cursor, 1);
        assert_eq!(p1.next_cursor, 5, "high-water mark is the last issued id");
        let p2 = st.snapshot(p1.records.last().unwrap().record_id, 2, &CaptureFilter::default());
        assert_eq!(p2.records.len(), 2);
        let p3 = st.snapshot(p2.records.last().unwrap().record_id, 2, &CaptureFilter::default());
        assert_eq!(p3.records.len(), 1);

        let all: Vec<&CaptureSummary> = p1
            .records
            .iter()
            .chain(p2.records.iter())
            .chain(p3.records.iter())
            .collect();
        assert_eq!(all.len(), 5, "pages cover every written record exactly once");
        let mut seen: Vec<u64> = all.iter().map(|s| s.record_id).collect();
        seen.sort_unstable();
        assert_eq!(seen, ids, "recordId set matches the write order");

        for (i, s) in all.iter().enumerate() {
            let f = fixture(i, 1_000 + i as u64);
            assert_eq!(s.record_id, ids[i]);
            assert_eq!(s.request_record_id, f.request_record_id);
            assert_eq!(s.url, f.url);
            assert_eq!(s.host, f.host);
            assert_eq!(s.method, f.method);
            assert_eq!(s.status_code, f.status_code);
            assert_eq!(s.req_headers, f.req_headers);
            assert_eq!(s.resp_headers, f.resp_headers);
            assert_eq!(s.req_body_preview, f.req_body_preview);
            assert_eq!(s.resp_body_preview, f.resp_body_preview);
            assert_eq!(s.req_bytes, f.req_bytes);
            assert_eq!(s.resp_bytes, f.resp_bytes);
            assert_eq!(s.content_type, f.content_type);
            assert_eq!(s.started_at_ms, f.started_at_ms);
            assert_eq!(s.finished_at_ms, f.finished_at_ms);
            assert_eq!(s.duration_ms, f.duration_ms);
            assert!(!s.truncated && !s.mitm_failed);
        }
    }

    /// Characterization (Todo 22, STEP 0): freezes the CURRENT `snapshot`
    /// cursor semantics so the "by default returns the oldest 200" suspicion is
    /// pinned down.
    ///
    /// The contract is: `since = 0` returns the OLDEST page, ordered
    /// `recordId` ascending; the next page is requested by passing the **last
    /// returned `recordId`** as `since` (NOT `nextCursor`, which is the
    /// never-reclaimed high-water mark); pages are disjoint; and paging past
    /// the high-water mark yields an empty page (the stop signal).
    ///
    /// If this test passes, the Rust cursor primitive is correct and Todo 22
    /// must do the pagination purely in Dart (no Rust change).
    #[test]
    fn captures_snapshot_cursor_semantics_characterization() {
        fn page_ids(page: &CapturePage) -> Vec<u64> {
            page.records.iter().map(|r| r.record_id).collect()
        }

        let mut st = CaptureStore::fresh();
        for i in 0..5 {
            st.push_full(fixture(i, 1_000 + i as u64), 1_000 + i as u64);
        }

        // Default cursor (since = 0) returns the OLDEST records first, ascending.
        let p1 = st.snapshot(0, 2, &CaptureFilter::default());
        assert_eq!(page_ids(&p1), vec![1, 2], "default page is the oldest 2");
        // `nextCursor` is the high-water mark, NOT the page tail.
        assert_eq!(p1.next_cursor, 5, "nextCursor is the high-water mark");
        assert_ne!(
            p1.next_cursor,
            p1.records.last().unwrap().record_id,
            "nextCursor must not be mistaken for the next `since`"
        );

        // Forward paging uses the last returned id as the next `since`.
        let p2 = st.snapshot(
            p1.records.last().unwrap().record_id,
            2,
            &CaptureFilter::default(),
        );
        assert_eq!(page_ids(&p2), vec![3, 4]);
        let p3 = st.snapshot(
            p2.records.last().unwrap().record_id,
            2,
            &CaptureFilter::default(),
        );
        assert_eq!(page_ids(&p3), vec![5]);

        // Exhausted: advancing past the high-water mark yields an empty page.
        let p4 = st.snapshot(
            p3.records.last().unwrap().record_id,
            2,
            &CaptureFilter::default(),
        );
        assert!(
            p4.records.is_empty(),
            "cursor exhausted at the high-water mark"
        );

        // Pages are disjoint: no duplicate `recordId` across the pages.
        let mut all = page_ids(&p1);
        all.extend(page_ids(&p2));
        all.extend(page_ids(&p3));
        let unique: std::collections::HashSet<u64> = all.iter().copied().collect();
        assert_eq!(unique.len(), all.len(), "pages never overlap");
    }

    /// Acceptance: over cap the oldest is evicted first and the eviction is
    /// counted; the index never goes stale.
    #[test]
    fn captures_store_over_cap_evicts_oldest_and_counts() {
        let mut st = CaptureStore::fresh();
        for i in 0..(CAPTURE_RING_CAP + 1) {
            st.push_full(fixture(i, 1_000 + i as u64), 1_000 + i as u64);
        }
        assert_eq!(st.records.len(), CAPTURE_RING_CAP);
        assert_eq!(st.evicted, 1, "exactly the overflow was evicted");
        assert!(
            !st.by_record_id.contains_key(&1),
            "the oldest recordId is gone from the index"
        );
        assert_eq!(st.by_record_id.len(), CAPTURE_RING_CAP);

        let page = st.snapshot(0, CAPTURE_RING_CAP + 10, &CaptureFilter::default());
        assert_eq!(page.records.len(), CAPTURE_RING_CAP);
        assert_eq!(page.records.first().unwrap().record_id, 2, "oldest evicted");
        assert_eq!(
            page.records.last().unwrap().record_id,
            (CAPTURE_RING_CAP + 1) as u64
        );
        assert_eq!(page.evicted, 1);
        assert_eq!(page.first_cursor, 2, "firstCursor advanced past the eviction");
    }

    /// Acceptance: after a restart seed, `recordId` continues incrementing and
    /// the seeded page content equals what was written.
    #[test]
    fn captures_store_restart_seed_record_id_continues() {
        reset_for_tests();
        let dir = unique_temp_dir("restart");
        let dir_s = dir.to_str().unwrap().to_string();

        configure_at(&dir_s, 1_000);
        assert!(db_configured_for_tests());
        for i in 0..3 {
            with_store(|st| st.push_full(fixture(i, 1_000 + i as u64), 1_000 + i as u64));
        }
        assert_eq!(db_row_count_for_tests(), Some(0), "not flushed yet");
        assert_eq!(flush_for_tests(2_000), 0, "no prune below both caps");
        close_for_tests(2_000);

        // Restart: same dir, fresh seed.
        configure_at(&dir_s, 3_000);
        assert_eq!(next_record_id_for_tests(), 4, "numbering continues past the DB");
        let page = snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(page.records.len(), 3, "seed restored the window rows");
        assert_eq!(page.next_cursor, 3);

        let next = with_store(|st| st.push_full(fixture(3, 4_000), 4_000));
        assert_eq!(next, 4, "post-restart id continues incrementing");
        assert_eq!(next_record_id_for_tests(), 5);
        flush_for_tests(4_000);
        assert_eq!(snapshot(0, 10, &CaptureFilter::default()).records.len(), 4, "the 4th row reached the DB");

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// todo 1: `failureReason` survives the durable store in both the ring
    /// `snapshot` and the full `detail`; an exchange that did not fail reads
    /// back an empty reason.
    #[test]
    fn captures_store_failure_reason_round_trips() {
        reset_for_tests();
        let dir = unique_temp_dir("failure-reason");
        let dir_s = dir.to_str().unwrap().to_string();
        let reason = "dial via DIRECT exceeded the 12s deadline";

        configure_at(&dir_s, 1_000);
        let mut failed = fixture(0, 1_000);
        failed.mitm_failed = true;
        failed.failure_reason = reason.to_string();
        let failed_id = with_store(|st| st.push_full(failed, 1_000));
        let clean_id = with_store(|st| st.push_full(fixture(1, 1_001), 1_001));
        flush_for_tests(2_000);
        close_for_tests(2_000);

        // Reopen the same DB: the ring is now seeded straight from disk.
        configure_at(&dir_s, 3_000);

        let page = snapshot(0, 10, &CaptureFilter::default());
        let by_id = |id: u64| page.records.iter().find(|r| r.record_id == id).unwrap();
        assert_eq!(by_id(failed_id).failure_reason, reason);
        assert_eq!(by_id(clean_id).failure_reason, "");

        let failed_detail = detail(failed_id).unwrap().unwrap();
        assert_eq!(failed_detail.failure_reason, reason);
        assert!(failed_detail.mitm_failed);
        let clean_detail = detail(clean_id).unwrap().unwrap();
        assert_eq!(clean_detail.failure_reason, "");

        let _ = std::fs::remove_dir_all(&dir);
        reset_for_tests();
    }

    /// todo 1: a pre-`failure_reason` database opens cleanly (the column is
    /// added by ALTER), old rows read back an empty reason, and a second open
    /// is idempotent.
    #[test]
    fn captures_legacy_schema_migrates_failure_reason_column() {
        let dir = unique_temp_dir("legacy-schema");
        let path = format!("{}/proxy_captures.db", dir.display());
        {
            let conn = rusqlite::Connection::open(&path).unwrap();
            conn.execute_batch(
                "CREATE TABLE capture_records (
                   record_id INTEGER PRIMARY KEY,
                   request_record_id INTEGER NOT NULL,
                   conn_id TEXT NOT NULL,
                   host TEXT NOT NULL,
                   method TEXT NOT NULL,
                   scheme TEXT NOT NULL,
                   url TEXT NOT NULL,
                   status_code INTEGER NOT NULL,
                   protocol TEXT NOT NULL,
                   req_headers TEXT NOT NULL,
                   resp_headers TEXT NOT NULL,
                   req_body_preview BLOB NOT NULL,
                   resp_body_preview BLOB NOT NULL,
                   req_body BLOB NOT NULL,
                   resp_body BLOB NOT NULL,
                   req_bytes INTEGER NOT NULL,
                   resp_bytes INTEGER NOT NULL,
                   content_type TEXT NOT NULL,
                   started_at_ms INTEGER NOT NULL,
                   finished_at_ms INTEGER NOT NULL,
                   duration_ms INTEGER NOT NULL,
                   truncated INTEGER NOT NULL,
                   mitm_failed INTEGER NOT NULL,
                   ws_frames TEXT NOT NULL DEFAULT '[]'
                 );
                 INSERT INTO capture_records
                   (record_id, request_record_id, conn_id, host, method, scheme, url,
                    status_code, protocol, req_headers, resp_headers, req_body_preview,
                    resp_body_preview, req_body, resp_body, req_bytes, resp_bytes,
                    content_type, started_at_ms, finished_at_ms, duration_ms, truncated,
                    mitm_failed, ws_frames)
                 VALUES (1, 5, 'conn', 'legacy.example', 'GET', 'https', 'https://legacy.example/p',
                         200, 'h1', 'host: legacy.example', 'content-type: text/plain',
                         x'61', x'62', x'63', x'64', 1, 1, 'text/plain', 1000, 1005, 5,
                         0, 0, '[]');",
            )
            .unwrap();
        }

        let p1 = Persist::open(&path).expect("a legacy schema must migrate");
        let page = p1.load_page(0, 10, 0, &CaptureFilter::default()).unwrap();
        assert_eq!(page.len(), 1);
        assert_eq!(page[0].host, "legacy.example");
        assert_eq!(
            page[0].failure_reason, "",
            "a row written before the column existed reads back an empty reason"
        );
        let detail = p1.load_detail(1).unwrap().unwrap();
        assert_eq!(detail.failure_reason, "");
        assert_eq!(detail.req_body, b"c");
        drop(p1);

        let p2 = Persist::open(&path).expect("opening an already-migrated schema is idempotent");
        assert_eq!(p2.count(0).unwrap(), 1);

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// D8a acceptance: `delete` removes a record from the ring (rebuilding the
    /// index), the pending-flush queue and the durable row; a missing id is an
    /// idempotent `false` no-op; the ring index stays consistent for survivors.
    #[test]
    fn captures_store_delete_removes_ring_pending_and_disk() {
        reset_for_tests();
        let dir = unique_temp_dir("delete");
        let dir_s = dir.to_str().unwrap().to_string();
        configure_at(&dir_s, 1_000);
        assert!(db_configured_for_tests());

        let id1 = with_store(|st| st.push_full(fixture(0, 1_000), 1_000));
        let id2 = with_store(|st| st.push_full(fixture(1, 1_001), 1_001));
        flush_for_tests(2_000);
        assert_eq!(db_row_count_for_tests(), Some(2), "two rows reached the DB");
        let id3 = with_store(|st| st.push_full(fixture(2, 1_002), 1_002));
        assert_eq!(db_row_count_for_tests(), Some(2), "id3 is still pending");

        assert!(delete(id2), "an existing record is removed");
        assert!(
            !snapshot(0, 10, &CaptureFilter::default())
                .records
                .iter()
                .any(|r| r.record_id == id2),
            "deleted id is gone from the ring page"
        );
        assert!(detail(id2).unwrap().is_none(), "deleted id is gone from detail");
        assert_eq!(db_row_count_for_tests(), Some(1), "the durable row was deleted");

        assert_eq!(detail(id1).unwrap().unwrap().record_id, id1);
        assert_eq!(detail(id3).unwrap().unwrap().record_id, id3, "pending ok");
        assert!(with_store(|st| st.by_record_id.len() == st.records.len()));

        assert!(delete(id3));
        assert!(
            with_store(|st| !st.pending.iter().any(|r| r.record_id == id3)),
            "deleted id is gone from the pending flush queue"
        );
        assert!(detail(id3).unwrap().is_none());

        crate::requests::reset_for_tests();
        let dirty_before = crate::requests::external_dirty_for_tests();
        assert!(!delete(9_999), "a missing id is an idempotent no-op");
        assert_eq!(
            crate::requests::external_dirty_for_tests(),
            dirty_before,
            "a miss never bumps the shared dirty signal"
        );

        reset_for_tests();
        let ids: Vec<u64> = (0..3)
            .map(|i| with_store(|st| st.push_full(fixture(i, 1_000), 1_000)))
            .collect();
        assert!(delete(ids[1]));
        let page = snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(page.records.len(), 2, "one ring record removed");
        assert_eq!(page.records[0].record_id, ids[0]);
        assert_eq!(page.records[1].record_id, ids[2]);
        assert!(detail(ids[1]).unwrap().is_none());
        assert_eq!(detail(ids[0]).unwrap().unwrap().record_id, ids[0]);
        assert_eq!(detail(ids[2]).unwrap().unwrap().record_id, ids[2]);
        assert!(
            with_store(|st| st.by_record_id.len() == st.records.len()
                && st.by_record_id.get(&ids[2]) == Some(&1)),
            "the ring index was rebuilt after the middle record was removed"
        );

        let _ = std::fs::remove_dir_all(&dir);
        reset_for_tests();
    }

    /// Acceptance: a capture change bumps the shared dirty counter but never
    /// emits on its own; `requests::tick` emits the one payload-free
    /// `proxy.request` signal with no record data.
    #[test]
    fn captures_store_tick_emits_dirty_signal_without_records() {
        crate::requests::reset_for_tests();
        reset_for_tests();
        let _ = take_request_events();

        ingest(fixture(0, 1_000));
        assert_eq!(
            crate::requests::external_dirty_for_tests(),
            1,
            "a capture change bumps the shared dirty counter"
        );
        assert!(
            take_request_events().is_empty(),
            "captures must never emit a per-record event"
        );

        assert!(
            crate::requests::tick(7, crate::ProxyMode::Vpn, crate::now_ms()),
            "tick must emit because the capture dirty counter is set"
        );
        let events = take_request_events();
        for ev in &events {
            let obj = ev.as_object().unwrap();
            for leaked in ["records", "recordId", "url", "host", "reqBody"] {
                assert!(
                    obj.get(leaked).is_none(),
                    "proxy.request payload must not leak {leaked}"
                );
            }
        }
        assert!(events.len() <= 1, "tick emits at most one signal");
    }

    /// Acceptance (failure): an empty/blank data dir degrades to pure
    /// in-memory, never panics, and still captures.
    #[test]
    fn captures_store_empty_data_dir_is_memory_only_no_panic() {
        reset_for_tests();
        configure_at("", 1_000);
        configure_at("   ", 1_000);
        assert!(!db_configured_for_tests(), "blank dir means memory-only");

        ingest(fixture(0, 1_000));
        let page = snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(page.records.len(), 1);
        assert_eq!(page.next_cursor, 1);
        assert_eq!(page.evicted, 0);
    }

    /// The ring summary is bounded even if the MITM layer ever handed in an
    /// unbounded url/header field: the clip is applied and flagged.
    #[test]
    fn captures_store_truncates_over_long_ring_fields() {
        let mut st = CaptureStore::fresh();
        let mut r = fixture(0, 1_000);
        r.url = format!("https://x.example/{}", "u".repeat(CAPTURE_URL_MAX_BYTES * 2));
        r.req_headers = "h".repeat(CAPTURE_HEADERS_MAX_BYTES * 2);
        r.content_type = "t".repeat(CAPTURE_CONTENT_TYPE_MAX_BYTES * 2);
        st.push_full(r, 1_000);
        let s = st.snapshot(0, 1, &CaptureFilter::default()).records.pop().unwrap();
        assert!(s.truncated, "url clip is flagged");
        assert!(s.url.len() <= CAPTURE_URL_MAX_BYTES);
        assert!(s.req_headers.len() <= CAPTURE_HEADERS_MAX_BYTES);
        assert!(s.content_type.len() <= CAPTURE_CONTENT_TYPE_MAX_BYTES);
    }

    /// A worst-case ring summary (every bounded field at its maximum) must fit
    /// `CAPTURE_RECORD_MAX_BYTES` once base64-encoded onto the wire.
    #[test]
    fn captures_worst_case_record_serializes_within_cap() {
        let s = CaptureSummary {
            record_id: u64::MAX,
            request_record_id: u64::MAX,
            conn_id: "c".repeat(CAPTURE_CONN_ID_MAX_BYTES),
            host: "h".repeat(CAPTURE_HOST_MAX_BYTES),
            method: "M".repeat(16),
            scheme: "https".to_string(),
            url: "u".repeat(CAPTURE_URL_MAX_BYTES),
            status_code: u16::MAX,
            protocol: "ws".to_string(),
            req_headers: "r".repeat(CAPTURE_HEADERS_MAX_BYTES),
            resp_headers: "s".repeat(CAPTURE_HEADERS_MAX_BYTES),
            req_body_preview: vec![0xFF; CAPTURE_PREVIEW_MAX_BYTES],
            resp_body_preview: vec![0xFF; CAPTURE_PREVIEW_MAX_BYTES],
            req_bytes: u64::MAX,
            resp_bytes: u64::MAX,
            content_type: "t".repeat(CAPTURE_CONTENT_TYPE_MAX_BYTES),
            started_at_ms: u64::MAX,
            finished_at_ms: u64::MAX,
            duration_ms: u64::MAX,
            truncated: true,
            mitm_failed: true,
            failure_reason: String::new(),
            ws_frames: (0..CAPTURE_WS_RING_FRAMES)
                .map(|i| CaptureWsFrame {
                    direction: "clientToServer".to_string(),
                    opcode: "binary".to_string(),
                    payload_len: u64::MAX,
                    preview: vec![0xFF; CAPTURE_WS_RING_PREVIEW_BYTES],
                    truncated: true,
                    at_ms: u64::MAX - i as u64,
                })
                .collect(),
        };
        let bytes = serde_json::to_vec(&s).expect("serialize worst-case capture record");
        assert!(
            bytes.len() <= crate::limits::CAPTURE_RECORD_MAX_BYTES,
            "worst-case capture record {} B > cap {} B",
            bytes.len(),
            crate::limits::CAPTURE_RECORD_MAX_BYTES
        );
        assert!(
            bytes.len() > 3000,
            "not a real worst case: {} B",
            bytes.len()
        );
    }

    /// An IPv6 authority in `host`/`url` survives both the paged read and the
    /// detail read (the Dart side derives `path` from the bracketed url).
    #[test]
    fn captures_ipv6_host_round_trips_through_page_and_detail() {
        let mut st = CaptureStore::fresh();
        let mut r = fixture(0, 1_000);
        r.host = "[2001:db8::1]".to_string();
        r.url = "https://[2001:db8::1]:8443/v6?a=1".to_string();
        st.push_full(r, 1_000);

        let page = st.snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(page.records[0].host, "[2001:db8::1]");
        assert!(page.records[0].url.starts_with("https://[2001:db8::1]:8443/"));

        let d = st.detail(page.records[0].record_id).unwrap().unwrap();
        assert_eq!(d.host, "[2001:db8::1]");
        assert_eq!(d.url, "https://[2001:db8::1]:8443/v6?a=1");
    }

    /// `requestRecordId == 0` (a short-lived cross-tick flow with no `requests.*`
    /// record) is a first-class row: retained, returned, and filterable.
    #[test]
    fn captures_orphan_request_record_id_zero_is_retained_and_filterable() {
        let mut st = CaptureStore::fresh();
        let mut orphan = fixture(0, 1_000);
        orphan.request_record_id = 0;
        let id = st.push_full(orphan, 1_000);
        st.push_full(fixture(1, 1_001), 1_001);

        let all = st.snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(all.records.len(), 2, "orphan capture must not be dropped");
        assert_eq!(all.records[0].record_id, id);
        assert_eq!(all.records[0].request_record_id, 0);

        let orphans = st.snapshot(
            0,
            10,
            &CaptureFilter {
                request_record_id: Some(0),
                ..Default::default()
            },
        );
        assert_eq!(orphans.records.len(), 1);
        assert_eq!(orphans.records[0].record_id, id);
    }

    /// `captures.get` filters: case-insensitive host substring, exact method /
    /// protocol, and `statusClass`.
    #[test]
    fn captures_page_filter_matches_host_method_status_protocol() {
        let mut st = CaptureStore::fresh();
        let mut a = fixture(0, 1_000);
        a.host = "api.example.com".to_string();
        a.method = "POST".to_string();
        a.status_code = 404;
        a.protocol = "h2".to_string();
        st.push_full(a, 1_000);
        let mut b = fixture(1, 1_001);
        b.host = "cdn.example.com".to_string();
        b.method = "GET".to_string();
        b.status_code = 200;
        b.protocol = "h1".to_string();
        st.push_full(b, 1_001);

        let f = CaptureFilter {
            host: Some("API".into()),
            ..Default::default()
        };
        assert_eq!(st.snapshot(0, 10, &f).records.len(), 1);
        let f = CaptureFilter {
            method: Some("get".into()),
            ..Default::default()
        };
        assert_eq!(st.snapshot(0, 10, &f).records[0].host, "cdn.example.com");
        let f = CaptureFilter {
            status_class: Some(4),
            ..Default::default()
        };
        assert_eq!(st.snapshot(0, 10, &f).records[0].status_code, 404);
        let f = CaptureFilter {
            protocol: Some("H2".into()),
            ..Default::default()
        };
        assert_eq!(st.snapshot(0, 10, &f).records.len(), 1);
    }

    /// `captures.detail` returns the full body from the pending queue before the
    /// flush and from SQLite after it; an unknown id is `None`.
    #[test]
    fn captures_detail_reads_full_body_from_pending_and_db() {
        reset_for_tests();
        let dir = unique_temp_dir("detail");
        let dir_s = dir.to_str().unwrap().to_string();
        configure_at(&dir_s, 1_000);
        assert!(db_configured_for_tests());

        let mut r = fixture(0, 1_000);
        r.req_body = b"full-request-body".to_vec();
        r.resp_body = b"full-response-body".to_vec();
        let id = with_store(|st| st.push_full(r, 1_000));

        let pending = detail(id).unwrap().unwrap();
        assert_eq!(pending.req_body, b"full-request-body");
        assert_eq!(pending.resp_body, b"full-response-body");

        assert_eq!(flush_for_tests(2_000), 0);
        let durable = detail(id).unwrap().unwrap();
        assert_eq!(durable.req_body, b"full-request-body");
        assert_eq!(durable.resp_body, b"full-response-body");
        assert!(detail(999).unwrap().is_none(), "unknown record is None");

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// `captures.get` rejects a present-but-non-`u64` cursor with the frozen 422
    /// `PROXY_CAPTURE_CURSOR_INVALID`.
    #[test]
    fn captures_get_arm_rejects_invalid_cursor() {
        let err = get_arm(br#"{"cursor":"nope"}"#).unwrap_err();
        assert_eq!(err.status, StatusCode::InvalidArgument);
        assert_eq!(err.code, ERR_CAPTURE_CURSOR_INVALID);
    }

    /// `captures.detail` of an unknown id is `PROXY_CAPTURE_NOT_FOUND`.
    #[test]
    fn captures_detail_arm_unknown_is_not_found() {
        reset_for_tests();
        let err = detail_arm(br#"{"recordId":42}"#).unwrap_err();
        assert_eq!(err.status, StatusCode::ModuleNotFound);
        assert_eq!(err.code, ERR_CAPTURE_NOT_FOUND);
    }

    /// `captures.reset` clears every row but keeps the cursor monotonic, and a
    /// cleared record is no longer detail-able (never stale).
    #[test]
    fn captures_reset_clears_records_but_keeps_cursor_monotonic() {
        reset_for_tests();
        with_store(|st| {
            st.push_full(fixture(0, 1_000), 1_000);
            st.push_full(fixture(1, 1_001), 1_001);
        });
        let before = snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(before.next_cursor, 2);
        let id = before.records[0].record_id;

        let out = reset_arm().unwrap();
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["cleared"], 2);

        let after = snapshot(0, 10, &CaptureFilter::default());
        assert!(after.records.is_empty());
        assert_eq!(after.next_cursor, 2, "cursor is never recycled");
        assert!(detail(id).unwrap().is_none(), "detail must not be stale");
    }

    // ==================== Todo 14: `capture.rules.*` ====================

    fn set_rule(payload: &str) -> Result<CaptureRule, ModuleError> {
        rules_set(payload.as_bytes())
    }

    fn rule_fixture(id: &str, created_at_ms: u64) -> CaptureRule {
        CaptureRule {
            id: id.to_string(),
            enabled: true,
            method: None,
            url: format!("https://order.example/{id}"),
            kind: RULE_KIND_REPLACE.to_string(),
            status_code: None,
            resp_headers: None,
            resp_body: None,
            remark: None,
            delay_ms: 0,
            created_at_ms,
            hit_count: 0,
            match_type: RULE_MATCH_EXACT.to_string(),
        }
    }

    /// Acceptance: set → get → upsert (id preserved, createdAt/hitCount kept) →
    /// remove (idempotent) round trip, asserted field-by-field.
    #[test]
    fn capture_rules_upsert_remove_round_trip() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let created = set_rule(
            r#"{"enabled":true,"method":"get","url":"https://api.example.com/p/1","kind":"replace","statusCode":201,"headers":"content-type: application/json","body":"{\"ok\":true}","remark":"note","delayMs":250}"#,
        )
        .unwrap();
        assert!(created.enabled);
        assert_eq!(created.method.as_deref(), Some("get"));
        assert_eq!(created.url, "https://api.example.com/p/1");
        assert_eq!(created.kind, "replace");
        assert_eq!(created.status_code, Some(201));
        assert_eq!(
            created.resp_headers.as_deref(),
            Some("content-type: application/json")
        );
        assert_eq!(created.resp_body.as_deref(), Some("{\"ok\":true}"));
        assert_eq!(created.remark.as_deref(), Some("note"));
        assert_eq!(created.hit_count, 0);
        assert_eq!(created.delay_ms, 250);

        let out = rules_get_arm().unwrap();
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["rules"].as_array().unwrap().len(), 1);
        assert_eq!(v["data"]["rules"][0]["id"], created.id);
        assert_eq!(v["data"]["rules"][0]["respBody"], "{\"ok\":true}");
        assert_eq!(v["data"]["rules"][0]["remark"], "note");
        assert_eq!(v["data"]["rules"][0]["delayMs"], 250);

        let updated = set_rule(&format!(
            r#"{{"id":"{}","enabled":false,"url":"https://api.example.com/p/1","kind":"local","statusCode":200}}"#,
            created.id
        ))
        .unwrap();
        assert_eq!(updated.id, created.id);
        assert!(!updated.enabled);
        assert_eq!(updated.kind, "local");
        assert_eq!(
            updated.created_at_ms, created.created_at_ms,
            "createdAtMs is preserved across an upsert"
        );
        assert_eq!(updated.hit_count, created.hit_count);
        assert!(updated.method.is_none(), "an upsert replaces optional fields");
        assert!(updated.remark.is_none(), "remark is replaced on upsert");
        assert_eq!(updated.delay_ms, 0, "delayMs defaults to 0 when omitted");
        assert_eq!(rules_count_for_tests(), 1, "upsert must not duplicate");

        let out = rules_remove_arm(format!(r#"{{"id":"{}"}}"#, created.id).as_bytes()).unwrap();
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["ok"], true);
        assert_eq!(v["data"]["removed"], true);
        let out = rules_remove_arm(format!(r#"{{"id":"{}"}}"#, created.id).as_bytes()).unwrap();
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["removed"], false, "remove is idempotent");
        assert_eq!(rules_count_for_tests(), 0);
    }

    /// Failure QA: a bad url/kind/id is the frozen 422 and never stores a rule.
    #[test]
    fn capture_rules_invalid_url_kind_id_are_422() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        for payload in [
            r#"{"enabled":true,"url":"not-a-url","kind":"replace"}"#,
            r#"{"enabled":true,"url":"ftp://x.example/f","kind":"replace"}"#,
            r#"{"enabled":true,"url":"https://x.example/f","kind":"bogus"}"#,
            r#"{"enabled":true,"url":"https://x.example/f","kind":"replace","id":"bad id!"}"#,
            r#"{"enabled":true,"url":"https://x.example/f","kind":"replace","bogus":1}"#,
        ] {
            let err = set_rule(payload).unwrap_err();
            assert_eq!(err.status, StatusCode::InvalidArgument, "{payload}");
            assert_eq!(err.code, ERR_CAPTURE_RULE_INVALID, "{payload}");
        }
        assert_eq!(rules_count_for_tests(), 0, "no invalid rule is stored");
    }

    /// Adversarial: the table is bounded to `CAPTURE_RULE_CAP`; the overflow set
    /// is the frozen 507 and never mutates the table. An in-place update at the
    /// cap is still allowed.
    #[test]
    fn capture_rules_cap_enforced_is_507() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        for i in 0..CAPTURE_RULE_CAP {
            set_rule(&format!(
                r#"{{"enabled":true,"url":"https://cap.example/{i}","kind":"replace"}}"#
            ))
            .unwrap();
        }
        assert_eq!(rules_count_for_tests(), CAPTURE_RULE_CAP);

        let err = set_rule(
            r#"{"enabled":true,"url":"https://cap.example/overflow","kind":"replace"}"#,
        )
        .unwrap_err();
        assert_eq!(err.status, StatusCode::ResourceExhausted);
        assert_eq!(err.code, ERR_CAPTURE_RULE_LIMIT);
        assert_eq!(
            rules_count_for_tests(),
            CAPTURE_RULE_CAP,
            "a rejected set must not mutate the table"
        );

        let existing = rules_get()[0].id.clone();
        assert!(
            set_rule(&format!(
                r#"{{"id":"{existing}","enabled":false,"url":"https://cap.example/0","kind":"local"}}"#
            ))
            .is_ok(),
            "updating an existing rule at the cap needs no new slot"
        );
        assert_eq!(rules_count_for_tests(), CAPTURE_RULE_CAP);
    }

    /// Adversarial: one oversized rule is the frozen 507, not an unbounded store.
    #[test]
    fn capture_rules_oversize_entry_is_507() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let body = "x".repeat(CAPTURE_RULE_ENTRY_MAX_BYTES);
        let err = set_rule(&format!(
            r#"{{"enabled":true,"url":"https://big.example/","kind":"local","body":"{body}"}}"#
        ))
        .unwrap_err();
        assert_eq!(err.status, StatusCode::ResourceExhausted);
        assert_eq!(err.code, ERR_CAPTURE_RULE_LIMIT);
        assert_eq!(rules_count_for_tests(), 0);
    }

    /// Adversarial: `capture.rules.get` is stable — `createdAtMs asc, id asc`,
    /// independent of insertion order.
    #[test]
    fn capture_rules_get_orders_by_created_at_then_id() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        rules_seed_for_tests(vec![
            rule_fixture("rB", 200),
            rule_fixture("rC", 100),
            rule_fixture("rA", 200),
            rule_fixture("rD", 100),
        ]);
        let ids: Vec<String> = rules_get().into_iter().map(|r| r.id).collect();
        assert_eq!(ids, vec!["rC", "rD", "rA", "rB"]);
    }

    /// Adversarial: the table persists to `capture_rules.json` and is restored on
    /// a restart; a post-restart minted id does not collide with restored ones.
    #[test]
    fn capture_rules_persist_across_restart() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let dir = unique_temp_dir("rules-restart");
        let dir_s = dir.to_str().unwrap().to_string();
        configure_rules(&dir_s);

        let r1 = set_rule(
            r#"{"enabled":true,"url":"https://persist.example/a","kind":"replace","statusCode":204}"#,
        )
        .unwrap();
        assert!(
            std::path::Path::new(&dir_s).join(CAPTURE_RULES_FILE).exists(),
            "capture_rules.json must be written"
        );

        // Simulate a process close + restart against the same data dir.
        rules_reset_for_tests();
        configure_rules(&dir_s);
        let restored = rules_get();
        assert_eq!(restored.len(), 1);
        assert_eq!(restored[0].id, r1.id);
        assert_eq!(restored[0].url, "https://persist.example/a");
        assert_eq!(restored[0].status_code, Some(204));
        assert_eq!(restored[0].created_at_ms, r1.created_at_ms);

        let r2 = set_rule(
            r#"{"enabled":true,"url":"https://persist.example/b","kind":"local"}"#,
        )
        .unwrap();
        assert_ne!(r1.id, r2.id, "minted ids never collide across restarts");
        assert_eq!(rules_get().len(), 2);

        rules_reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    // ==================== Todo 16: hot-apply / bounds / persistence ====================

    /// T16 hot-apply (unit seam): a runtime `set` is visible to the very next
    /// matching hit, including an in-place update of the same id — no restart.
    #[test]
    fn capture_rules_hot_set_takes_effect_on_next_hit() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        assert!(
            match_enabled_rule("GET", "https://hot.test/a").is_none(),
            "no rule yet -> no match"
        );

        let created = set_rule(
            r#"{"enabled":true,"url":"https://hot.test/a","kind":"local","statusCode":418,"body":"hot"}"#,
        )
        .unwrap();
        let hit = match_enabled_rule("GET", "https://hot.test/a")
            .expect("the next hit must see the freshly set rule");
        assert_eq!(hit.id, created.id);
        assert_eq!(hit.kind, RULE_KIND_LOCAL);
        assert_eq!(hit.status_code, Some(418));
        assert_eq!(hit.resp_body.as_deref(), Some("hot"));

        set_rule(&format!(
            r#"{{"id":"{}","enabled":true,"url":"https://hot.test/a","kind":"replace","statusCode":201}}"#,
            created.id
        ))
        .unwrap();
        let updated = match_enabled_rule("GET", "https://hot.test/a")
            .expect("an upsert must be visible to the next hit");
        assert_eq!(updated.kind, RULE_KIND_REPLACE);
        assert_eq!(updated.status_code, Some(201));
    }

    // ==================== Todo 33: matchType (exact/prefix/glob/regex) ====================

    /// Todo 33: `matchType` defaults to `exact` (frozen) and round-trips through
    /// `set` → `get` for every supported type.
    #[test]
    fn capture_rules_match_type_defaults_to_exact_and_round_trips() {
        let _g = rules_test_guard();
        rules_reset_for_tests();

        let defaulted = set_rule(
            r#"{"enabled":true,"url":"https://mt.test/exact","kind":"replace"}"#,
        )
        .unwrap();
        assert_eq!(
            defaulted.match_type, RULE_MATCH_EXACT,
            "absent matchType defaults to exact"
        );

        for (mt, url) in [
            (RULE_MATCH_PREFIX, "https://mt.test/pre/"),
            (RULE_MATCH_GLOB, "https://mt.test/*/end"),
            (RULE_MATCH_REGEX, r"^https://mt\\.test/re/[0-9]+$"),
        ] {
            let created = set_rule(&format!(
                r#"{{"enabled":true,"url":"{url}","kind":"replace","matchType":"{mt}"}}"#
            ))
            .unwrap();
            assert_eq!(created.match_type, mt);
            let echoed = rules_get()
                .into_iter()
                .find(|r| r.id == created.id)
                .unwrap();
            assert_eq!(echoed.match_type, mt, "matchType must round-trip through get");
        }
    }

    /// Todo 33: the dataplane matcher honours each match type (exact / prefix /
    /// glob / regex), still gated by `enabled` + the optional method filter.
    #[test]
    fn capture_rules_match_types_hit_expected_urls() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        set_rule(r#"{"enabled":true,"url":"https://mt.test/a","kind":"replace"}"#).unwrap();
        set_rule(
            r#"{"enabled":true,"url":"https://mt.test/pre/","kind":"replace","matchType":"prefix"}"#,
        )
        .unwrap();
        set_rule(
            r#"{"enabled":true,"url":"https://mt.test/glob/*/end","kind":"replace","matchType":"glob"}"#,
        )
        .unwrap();
        set_rule(
            r#"{"enabled":true,"url":"^https://mt\\.test/re/[0-9]+$","kind":"replace","matchType":"regex"}"#,
        )
        .unwrap();

        assert!(
            match_enabled_rule("GET", "https://mt.test/a").is_some(),
            "exact hit"
        );
        assert!(
            match_enabled_rule("GET", "https://mt.test/a?x=1").is_none(),
            "exact matches the whole url"
        );
        assert!(
            match_enabled_rule("GET", "https://mt.test/pre/deep").is_some(),
            "prefix hit"
        );
        assert!(
            match_enabled_rule("GET", "https://mt.test/pre").is_none(),
            "prefix needs the literal prefix"
        );
        assert!(
            match_enabled_rule("GET", "https://mt.test/glob/mid/end").is_some(),
            "glob hit"
        );
        assert!(
            match_enabled_rule("GET", "https://mt.test/glob/mid/nope").is_none(),
            "glob miss"
        );
        assert!(
            match_enabled_rule("GET", "https://mt.test/re/123").is_some(),
            "regex hit"
        );
        assert!(
            match_enabled_rule("GET", "https://mt.test/re/abc").is_none(),
            "regex miss"
        );

        // A disabled regex rule never matches.
        let regex_rule = rules_get()
            .into_iter()
            .find(|r| r.match_type == RULE_MATCH_REGEX)
            .unwrap();
        set_rule(&format!(
            r#"{{"id":"{}","enabled":false,"url":"^https://mt\\.test/re/[0-9]+$","kind":"replace","matchType":"regex"}}"#,
            regex_rule.id
        ))
        .unwrap();
        assert!(
            match_enabled_rule("GET", "https://mt.test/re/9").is_none(),
            "a disabled regex rule does not match"
        );
    }

    /// Failure QA: an unknown `matchType`, an invalid regex, or a non-http glob
    /// is the frozen 422 and never stores a rule.
    #[test]
    fn capture_rules_invalid_match_type_and_regex_are_422() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        for payload in [
            r#"{"enabled":true,"url":"https://x.example/f","kind":"replace","matchType":"bogus"}"#,
            r#"{"enabled":true,"url":"(","kind":"replace","matchType":"regex"}"#,
            r#"{"enabled":true,"url":"ftp://x.example/f","kind":"replace","matchType":"glob"}"#,
            r#"{"enabled":true,"url":"","kind":"replace","matchType":"regex"}"#,
        ] {
            let err = set_rule(payload).unwrap_err();
            assert_eq!(err.status, StatusCode::InvalidArgument, "{payload}");
            assert_eq!(err.code, ERR_CAPTURE_RULE_INVALID, "{payload}");
        }
        assert_eq!(rules_count_for_tests(), 0, "no invalid rule is stored");
    }

    /// T16 hot-apply: `remove` invalidates on the very next hit.
    #[test]
    fn capture_rules_hot_remove_invalidates_immediately() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let created = set_rule(
            r#"{"enabled":true,"url":"https://hot.test/rm","kind":"local","statusCode":200,"body":"x"}"#,
        )
        .unwrap();
        assert!(match_enabled_rule("GET", "https://hot.test/rm").is_some());

        let removed = rules_remove(format!(r#"{{"id":"{}"}}"#, created.id).as_bytes()).unwrap();
        assert!(removed, "remove reports the deletion");
        assert!(
            match_enabled_rule("GET", "https://hot.test/rm").is_none(),
            "the very next hit after remove must not match"
        );
    }

    /// T16 concurrency: `set`/`remove` racing live hits must not deadlock, and
    /// the hit path must keep observing rule changes (no lost read).
    #[test]
    fn capture_rules_hot_concurrent_set_and_hit_no_deadlock() {
        use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let seed = |status: u16| {
            format!(
                r#"{{"id":"hot-race","enabled":true,"url":"https://hot.test/race","kind":"local","statusCode":{status},"body":"r"}}"#
            )
        };
        set_rule(&seed(200)).unwrap();

        let stop = Arc::new(AtomicBool::new(false));
        let hits = Arc::new(AtomicU64::new(0));
        let mut hitters = Vec::new();
        for _ in 0..4 {
            let stop = Arc::clone(&stop);
            let hits = Arc::clone(&hits);
            hitters.push(std::thread::spawn(move || {
                while !stop.load(Ordering::Relaxed) {
                    if match_enabled_rule("GET", "https://hot.test/race").is_some() {
                        hits.fetch_add(1, Ordering::Relaxed);
                    }
                }
            }));
        }

        for i in 0..200 {
            let _ = set_rule(&seed(200 + (i % 5) as u16));
            if i % 3 == 0 {
                let _ = rules_remove(br#"{"id":"hot-race"}"#);
                let _ = set_rule(&seed(200));
            }
        }
        stop.store(true, Ordering::SeqCst);
        for t in hitters {
            t.join().expect("a hit thread must not deadlock");
        }
        assert!(
            hits.load(Ordering::Relaxed) > 0,
            "live hits must have observed the rule table"
        );
        assert_eq!(rules_count_for_tests(), 1, "the racing cycles stay bounded");
    }

    /// T16 persistence: the table survives a cold restart and `capture.rules.get`
    /// stays ordered `(createdAtMs asc, id asc)` across reads and a reload.
    #[test]
    fn capture_rules_hot_restart_restores_stable_order() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let dir = unique_temp_dir("rules-hot-restart");
        let dir_s = dir.to_str().unwrap().to_string();
        configure_rules(&dir_s);

        let a = set_rule(
            r#"{"enabled":true,"url":"https://hot.test/persist-a","kind":"local","body":"a"}"#,
        )
        .unwrap();
        let b = set_rule(
            r#"{"enabled":true,"url":"https://hot.test/persist-b","kind":"local","body":"b"}"#,
        )
        .unwrap();

        rules_reset_for_tests();
        configure_rules(&dir_s);

        let restored = rules_get();
        assert_eq!(restored.len(), 2, "the rule table is restored after restart");
        let ids: Vec<&str> = restored.iter().map(|r| r.id.as_str()).collect();
        assert!(ids.contains(&a.id.as_str()) && ids.contains(&b.id.as_str()));

        let keyed: Vec<(u64, String)> =
            restored.iter().map(|r| (r.created_at_ms, r.id.clone())).collect();
        let mut sorted = keyed.clone();
        sorted.sort();
        assert_eq!(keyed, sorted, "get returns createdAtMs asc, id asc");

        let again: Vec<String> = rules_get().into_iter().map(|r| r.id).collect();
        assert_eq!(
            again,
            ids.iter().map(|s| s.to_string()).collect::<Vec<_>>(),
            "ordering is stable across reads"
        );

        rules_reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// T16 failure QA: a corrupt `capture_rules.json` is skipped with a warn and
    /// never panics; a later good `set` replaces it.
    #[test]
    fn capture_rules_hot_corrupt_file_skips_with_warn() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let dir = unique_temp_dir("rules-hot-corrupt");
        let dir_s = dir.to_str().unwrap().to_string();
        std::fs::write(
            std::path::Path::new(&dir_s).join(CAPTURE_RULES_FILE),
            b"{ not json",
        )
        .unwrap();

        crate::logging::reset_for_tests();
        configure_rules(&dir_s);
        assert!(
            rules_get().is_empty(),
            "a corrupt file degrades to an empty table"
        );

        let snap = crate::logging::snapshot(0, crate::logging::RING_CAPACITY, None);
        assert!(
            snap.records
                .iter()
                .any(|r| r.level == "warn" && r.message.contains("capture_rules")),
            "a corrupt rules file must warn, not silently skip: {:?}",
            snap.records
                .iter()
                .map(|r| (r.level.clone(), r.message.clone()))
                .collect::<Vec<_>>()
        );

        set_rule(r#"{"enabled":true,"url":"https://hot.test/after-corrupt","kind":"local"}"#)
            .unwrap();
        assert_eq!(rules_get().len(), 1, "a good set recovers the store");

        rules_reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    // ==================== R2: ring index / persistence / matcher tests ====================

    struct SharedStore(Mutex<CaptureStore>);

    impl StoreAccess for SharedStore {
        fn with<R>(&self, f: impl FnOnce(&mut CaptureStore) -> R) -> R {
            let mut guard = self.0.lock().unwrap_or_else(|e| e.into_inner());
            f(&mut guard)
        }
    }

    /// Full-cap eviction no longer rebuilds the index; small-cap eviction,
    /// deletion and the ring fallback detail lookup must agree field-by-field.
    #[test]
    fn captures_small_cap_eviction_and_delete_keep_index_consistent() {
        let mut st = CaptureStore::fresh();
        st.cap = 3;
        let ids: Vec<u64> = (0..7)
            .map(|i| st.push_full(fixture(i, 1_000 + i as u64), 1_000 + i as u64))
            .collect();
        assert_eq!(ids, vec![1, 2, 3, 4, 5, 6, 7]);
        assert_eq!(st.records.len(), 3);
        assert_eq!(st.evicted, 4);
        assert_eq!(st.window_start_ms, 1_004);
        for id in [5u64, 6, 7] {
            assert_eq!(st.detail(id).unwrap().unwrap().record_id, id);
        }
        assert!(st.detail(4).unwrap().is_none(), "evicted id has no ring detail");

        assert!(st.delete(6));
        let page = st.snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(
            page.records.iter().map(|r| r.record_id).collect::<Vec<_>>(),
            vec![5, 7],
            "middle delete keeps order"
        );
        assert!(st.detail(6).unwrap().is_none());
        assert_eq!(st.detail(5).unwrap().unwrap().record_id, 5);
        assert_eq!(st.detail(7).unwrap().unwrap().record_id, 7);
        assert_eq!(st.by_record_id.len(), st.records.len());
        assert_eq!(st.window_start_ms, 1_004);

        let id8 = st.push_full(fixture(7, 1_007), 1_007);
        let id9 = st.push_full(fixture(8, 1_008), 1_008);
        assert_eq!((id8, id9), (8, 9));
        assert_eq!(st.evicted, 5, "one more front eviction");
        let page = st.snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(
            page.records.iter().map(|r| r.record_id).collect::<Vec<_>>(),
            vec![7, 8, 9]
        );
        assert!(st.detail(5).unwrap().is_none());
        assert!(st.delete(7), "deleting the front record works");
        assert_eq!(
            st.snapshot(0, 10, &CaptureFilter::default())
                .records
                .iter()
                .map(|r| r.record_id)
                .collect::<Vec<_>>(),
            vec![8, 9]
        );
        assert!(!st.delete(7), "already-deleted id is an idempotent no-op");
        assert!(!st.delete(999));
        for (i, rec) in st.records.iter().enumerate() {
            assert_eq!(st.ring_index(rec.record_id), Some(i));
        }
    }

    /// `captures.reset` also drops in-flight WS accumulation so a pre-reset
    /// session can never emit a record after the clear; a fresh session still
    /// emits its frames normally.
    #[test]
    fn captures_clear_drops_ring_pending_and_open_ws_sessions() {
        let mut st = CaptureStore::fresh();
        st.push_full(fixture(0, 1_000), 1_000);
        let frame = WsFrameRecord {
            direction: crate::mitm::WsDirection::ClientToServer,
            opcode: "text",
            payload_len: 3,
            preview: b"abc".to_vec(),
            truncated: false,
            at_ms: 1_001,
        };
        st.ws_open("ws.test", "c1", "GET", "wss://ws.test/x");
        st.ws_push_frame("ws.test", "c1", &frame);
        st.ws_open("ws.test", "c2", "GET", "wss://ws.test/y");

        let cleared = st.clear().unwrap();
        assert_eq!(cleared, 1);
        assert!(st.ws_sessions.is_empty(), "clear drops in-flight WS sessions");
        let cursor = st.next_cursor;
        st.ws_close("ws.test", "c1");
        assert_eq!(st.next_cursor, cursor, "cleared WS session emits nothing");
        assert!(st
            .snapshot(0, 10, &CaptureFilter::default())
            .records
            .is_empty());

        st.ws_open("ws.test", "c3", "GET", "wss://ws.test/z");
        st.ws_push_frame("ws.test", "c3", &frame);
        st.ws_close("ws.test", "c3");
        let page = st.snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(page.records.len(), 1);
        assert_eq!(page.records[0].protocol, "ws");
        assert_eq!(page.records[0].ws_frames.len(), 1);
        assert_eq!(page.records[0].record_id, cursor + 1);
        assert_eq!(st.next_cursor, cursor + 1);
    }

    /// Re-running `configure_at` with the same open data dir is idempotent (no
    /// re-seed/duplicate/loss) and `flush_now` forces the pending queue to disk.
    #[test]
    fn captures_configure_idempotent_and_flush_now_persists_pending() {
        reset_for_tests();
        let dir = unique_temp_dir("configure-idempotent");
        let dir_s = dir.to_str().unwrap().to_string();
        configure_at(&dir_s, 1_000);
        assert!(db_configured_for_tests());
        with_store(|st| {
            st.push_full(fixture(0, 1_000), 1_000);
            st.push_full(fixture(1, 1_001), 1_001);
        });
        assert_eq!(db_row_count_for_tests(), Some(0), "not written yet");
        assert_eq!(flush_now(2_000), 0, "flush_now writes without pruning");
        assert_eq!(db_row_count_for_tests(), Some(2));
        assert!(with_store(|st| st.pending.is_empty()));

        // Same dir + open DB: must be a cheap no-op (no duplicate seed rows).
        configure_at(&dir_s, 3_000);
        assert!(db_configured_for_tests());
        assert_eq!(next_record_id_for_tests(), 3);
        let page = snapshot(0, 10, &CaptureFilter::default());
        assert_eq!(
            page.records.iter().map(|r| r.record_id).collect::<Vec<_>>(),
            vec![1, 2],
            "idempotent configure did not duplicate or drop rows"
        );
        assert_eq!(page.next_cursor, 2);

        // New push after idempotent configure still lands via flush_now.
        with_store(|st| st.push_full(fixture(2, 4_000), 4_000));
        assert_eq!(flush_now(5_000), 0);
        assert_eq!(db_row_count_for_tests(), Some(3));
        assert_eq!(flush_now(6_000), 0, "empty pending is a no-op");
        assert!(with_store(|st| st.pending.is_empty()));

        reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A failed flush re-queues its drained batch without exceeding the pending
    /// byte/record caps, even if new records arrived while the flush was in
    /// flight; overflowing records are dropped and counted.
    #[test]
    fn captures_flush_failure_requeues_pending_within_caps() {
        let dir = unique_temp_dir("flush-failure");
        let persisted = Persist::open(&format!("{}/proxy_captures.db", dir.display())).unwrap();
        let mut st = CaptureStore::fresh();
        st.cap = 8;
        st.db = Some(Arc::new(Mutex::new(persisted)));
        st.retention_floor_ms = Some(0);
        st.db
            .as_ref()
            .unwrap()
            .lock()
            .unwrap()
            .conn
            .execute_batch("DROP TABLE capture_records;")
            .unwrap();

        let make = |seq: usize| {
            let mut r = fixture(seq, 1_000 + seq as u64);
            r.req_body = vec![b'x'; 40 * 1024];
            r.resp_body = Vec::new();
            r
        };
        for i in 0..3 {
            st.push_full(make(i), 1_000);
        }
        assert_eq!(st.pending.len(), 3);
        assert!(st.pending_bytes <= CAPTURE_FLUSH_QUEUE_BYTES);

        let (db, batch, now) = st.take_flush_batch(1_000, true).unwrap();
        assert!(st.pending.is_empty(), "batch drained while writing");
        st.push_full(make(3), 1_000);
        let result = {
            let mut guard = db.lock().unwrap_or_else(|e| e.into_inner());
            guard.upsert_batch(&batch, now)
        };
        assert!(result.is_err(), "dropped table makes the transaction fail");
        assert_eq!(st.complete_flush(result, batch, now), 0);
        assert!(st.pending_bytes <= CAPTURE_FLUSH_QUEUE_BYTES);
        assert!(st.pending.len() <= CAPTURE_FLUSH_QUEUE_CAP);
        assert!(!st.pending.is_empty(), "failed batch is retried");
        assert!(st.dropped > 0, "overflow on requeue is counted");

        drop(st);
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Capture pushes, forced flushes, snapshots and large-detail reads running
    /// concurrently on a shared store: the SQLite work stays behind its own
    /// mutex, never under the store lock, with no panic or data corruption.
    #[test]
    fn captures_concurrent_push_flush_and_detail_are_safe() {
        use std::sync::atomic::{AtomicBool, Ordering as AtomicOrdering};
        let dir = unique_temp_dir("concurrent");
        let persisted = Persist::open(&format!("{}/proxy_captures.db", dir.display())).unwrap();
        let mut st = CaptureStore::fresh();
        st.cap = 64;
        st.db = Some(Arc::new(Mutex::new(persisted)));
        st.retention_floor_ms = Some(0);
        let shared = Arc::new(SharedStore(Mutex::new(st)));
        let stop = Arc::new(AtomicBool::new(false));

        let w_shared = Arc::clone(&shared);
        let w_stop = Arc::clone(&stop);
        let writer = std::thread::spawn(move || {
            for i in 0..120u64 {
                w_shared.with(|st| st.push_full(fixture(i as usize, 1_000 + i), 1_000 + i));
                if i % 7 == 0 {
                    let _ = flush_via(&*w_shared, 1_000 + i, true);
                }
                if i % 11 == 0 {
                    let _ = snapshot_via(&*w_shared, 0, 32, &CaptureFilter::default());
                }
            }
            w_stop.store(true, AtomicOrdering::SeqCst);
        });

        let r_shared = Arc::clone(&shared);
        let r_stop = Arc::clone(&stop);
        let reader = std::thread::spawn(move || {
            let mut probes = 0u64;
            while !r_stop.load(AtomicOrdering::Relaxed) || probes < 5 {
                let id = r_shared.with(|st| {
                    st.pending
                        .back()
                        .map(|r| r.record_id)
                        .or_else(|| st.records.back().map(|r| r.record_id))
                });
                if let Some(id) = id {
                    let detail = detail_via(&*r_shared, id).expect("detail must not error");
                    assert!(detail.is_some());
                    probes += 1;
                }
                let page = snapshot_via(&*r_shared, 0, 16, &CaptureFilter::default());
                assert!(page.records.len() <= 16);
                let mut prev = 0u64;
                for rec in &page.records {
                    assert!(rec.record_id > prev, "page is ordered ascending");
                    prev = rec.record_id;
                }
                std::thread::yield_now();
            }
            probes
        });

        writer.join().expect("writer thread must not panic");
        let probes = reader.join().expect("reader thread must not panic");
        assert!(probes >= 1);
        flush_via(&*shared, 2_000, true);
        let page = snapshot_via(&*shared, 0, 200, &CaptureFilter::default());
        let ids: Vec<u64> = page.records.iter().map(|r| r.record_id).collect();
        assert_eq!(ids, (1..=120).collect::<Vec<_>>());
        let d = detail_via(&*shared, 60).unwrap().unwrap();
        assert_eq!(d.record_id, 60);

        drop(shared);
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// `get_arm` / `detail_arm` keep the `{ok:true,data:...}` envelope after the
    /// single-pass `ok_serialized` switch.
    #[test]
    fn captures_get_and_detail_arms_keep_ok_envelope() {
        reset_for_tests();
        let id = with_store(|st| st.push_full(fixture(0, 1_000), 1_000));
        let out = get_arm(b"{}").unwrap();
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["records"][0]["recordId"], id);
        assert_eq!(v["data"]["nextCursor"], id);

        let out = detail_arm(format!(r#"{{"recordId":{id}}}"#).as_bytes()).unwrap();
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["recordId"], id);
        assert_eq!(v["data"]["host"], "h0.example");
    }

    /// Glob matching is allocation-free over pattern/text while preserving
    /// Unicode scalar semantics (`?` = one char, `*` = any run across `/`).
    #[test]
    fn capture_rules_glob_matches_unicode_chars_without_alloc() {
        assert!(glob_matches("https://例.test/?/尾", "https://例.test/中/尾"));
        assert!(!glob_matches("https://例.test/?/尾", "https://例.test/中文/尾"));
        assert!(glob_matches("https://例.test/*尾", "https://例.test/a/b/尾"));
        assert!(glob_matches("https://例.test/🦀*", "https://例.test/🦀abc"));
        assert!(!glob_matches("https://例.test/🦀?", "https://例.test/🦀"));
        assert!(glob_matches("*", "任意/路径/😀"));
        assert!(glob_matches("", ""));

        let tokens: Vec<char> = "https://例.test/?/尾".chars().collect();
        assert!(glob_tokens_match(&tokens, "https://例.test/中/尾"));
        assert!(!glob_tokens_match(&tokens, "https://例.test/中文/尾"));

        let _g = rules_test_guard();
        rules_reset_for_tests();
        set_rule(
            r#"{"enabled":true,"url":"https://例.test/*/段?","kind":"local","matchType":"glob"}"#,
        )
        .unwrap();
        assert!(
            match_enabled_rule("GET", "https://例.test/a/段中").is_some(),
            "compiled glob matches Unicode"
        );
        assert!(
            match_enabled_rule("GET", "https://例.test/a/段中文").is_none(),
            "a Unicode char counts as exactly one `?`"
        );
        rules_reset_for_tests();
    }

    /// Disabled/method/first-match semantics plus rule-update matcher replacement
    /// (exact → regex → prefix → disabled) preserving hitCount.
    #[test]
    fn capture_rules_semantics_and_update_replace_matcher() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let a = set_rule(
            r#"{"id":"a","enabled":false,"url":"https://sem.test/x","kind":"local","statusCode":200}"#,
        )
        .unwrap();
        let b = set_rule(
            r#"{"id":"b","enabled":true,"method":"POST","url":"https://sem.test/x","kind":"local","statusCode":201}"#,
        )
        .unwrap();
        let c = set_rule(
            r#"{"id":"c","enabled":true,"url":"https://sem.test/x","kind":"local","statusCode":202}"#,
        )
        .unwrap();

        let get = match_enabled_rule("GET", "https://sem.test/x").unwrap();
        assert_eq!(get.id, c.id, "disabled skipped, method-mismatch skipped");
        assert_eq!(get.status_code, Some(202));
        let post = match_enabled_rule("post", "https://sem.test/x").unwrap();
        assert_eq!(post.id, b.id, "first enabled matching rule wins; method is case-insensitive");
        assert_eq!(post.status_code, Some(201));
        let hits: HashMap<String, u64> =
            rules_get().into_iter().map(|r| (r.id, r.hit_count)).collect();
        assert_eq!(hits[&a.id], 0);
        assert_eq!(hits[&b.id], 1);
        assert_eq!(hits[&c.id], 1);

        // c: exact → regex; old URL no longer matches, hitCount preserved.
        set_rule(
            r#"{"id":"c","enabled":true,"url":"^https://sem\\.test/re/[0-9]+$","kind":"local","statusCode":203,"matchType":"regex"}"#,
        )
        .unwrap();
        assert!(
            match_enabled_rule("GET", "https://sem.test/x").is_none(),
            "old exact matcher must be replaced"
        );
        let re_hit = match_enabled_rule("GET", "https://sem.test/re/42").unwrap();
        assert_eq!(re_hit.id, c.id);
        assert_eq!(re_hit.status_code, Some(203));
        assert_eq!(re_hit.hit_count, 2, "hitCount preserved across matcher update");

        // c: regex → prefix; regex no longer matches.
        set_rule(
            r#"{"id":"c","enabled":true,"url":"https://sem.test/pre/","kind":"local","statusCode":204,"matchType":"prefix"}"#,
        )
        .unwrap();
        assert!(match_enabled_rule("GET", "https://sem.test/re/42").is_none());
        let pre_hit = match_enabled_rule("GET", "https://sem.test/pre/deep").unwrap();
        assert_eq!(pre_hit.status_code, Some(204));
        assert_eq!(pre_hit.hit_count, 3);

        set_rule(
            r#"{"id":"c","enabled":false,"url":"https://sem.test/pre/","kind":"local","matchType":"prefix"}"#,
        )
        .unwrap();
        assert!(match_enabled_rule("GET", "https://sem.test/pre/deep").is_none());
        assert_eq!(
            rules_get().into_iter().find(|r| r.id == c.id).unwrap().hit_count,
            3
        );
        rules_reset_for_tests();
    }

    /// A regex rule's `Arc<Regex>` is compiled once in the published entry and
    /// reused across repeated hits; the store hit path counts every hit and
    /// ignores misses without recompiling.
    #[test]
    fn capture_rules_regex_precompiled_repeated_hits_count() {
        let _g = rules_test_guard();
        rules_reset_for_tests();
        let rule = set_rule(
            r#"{"enabled":true,"url":"^https://re\\.test/[0-9]+$","kind":"replace","matchType":"regex"}"#,
        )
        .unwrap();

        let seed = rule_fixture("precompiled", 1);
        let entry = RuleEntry::new(
            CaptureRule {
                match_type: RULE_MATCH_REGEX.to_string(),
                url: r"^https://re\.test/[0-9]+$".to_string(),
                ..seed
            },
            0,
        );
        let ptr = match &entry.matcher {
            CompiledMatcher::Regex(Some(re)) => Arc::as_ptr(re),
            _ => panic!("regex rule must own a compiled matcher"),
        };
        for _ in 0..50 {
            assert!(entry.matches("GET", "https://re.test/123"));
        }
        match &entry.matcher {
            CompiledMatcher::Regex(Some(re)) => {
                assert_eq!(Arc::as_ptr(re), ptr, "compiled regex Arc is reused");
            }
            _ => panic!("regex matcher must stay precompiled"),
        }

        for _ in 0..25 {
            let hit = match_enabled_rule("GET", "https://re.test/7").unwrap();
            assert_eq!(hit.id, rule.id);
        }
        assert!(match_enabled_rule("GET", "https://re.test/abc").is_none());
        let got = rules_get().into_iter().find(|r| r.id == rule.id).unwrap();
        assert_eq!(got.hit_count, 25);
        rules_reset_for_tests();
    }
}
