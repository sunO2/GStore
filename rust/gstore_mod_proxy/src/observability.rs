//! Persistent observability: meow's `logbook` (notable engine events, 7-day
//! retention) and `traffic-ledger` (per-host/app/policy/interface bytes per
//! local day, 62-day retention), installed under `<data_dir>/logbook` and
//! `<data_dir>/traffic`.
//!
//! The module owns the directories (never meow's global home) so the Android
//! app's sandbox stays the single storage root. Both stores are bounded by meow
//! (logbook 2 MiB, ledger 62 days) and drained asynchronously by their own
//! writer threads; this module only installs/configures them, records lifecycle
//! and control-plane events, and exposes read/clear/search methods.

use std::path::Path;
use std::sync::Mutex;
use std::time::Duration;

use gstore_contract::error::{ModuleError, StatusCode};
use meow_common::logbook::{self, Level as LogLevel};
use meow_common::traffic_ledger::{self, GroupBy, Options as LedgerOptions, TimeZone};
use serde::Deserialize;
use serde_json::{json, Value};

use crate::ProxyInstance;

static CONFIGURED_DIR: Mutex<Option<String>> = Mutex::new(None);

fn trailing_trim(dir: &str) -> &str {
    dir.trim().trim_end_matches('/')
}

/// Install/maintain both persistent stores for `data_dir` and apply the
/// device's UTC offset when supplied. Idempotent; never fatal.
pub(crate) fn configure(data_dir: &str, timezone_offset_seconds: Option<i32>) {
    let dir = trailing_trim(data_dir);
    if dir.is_empty() {
        return;
    }
    {
        let mut guard = CONFIGURED_DIR.lock().unwrap_or_else(|e| e.into_inner());
        let same = guard.as_deref() == Some(dir);
        if !same {
            let root = Path::new(dir);
            match logbook::install(&root.join(logbook::DIR_NAME), logbook::Options::default()) {
                Ok(()) => crate::log_message(1, &format!("proxy: logbook installed at {dir}/logbook")),
                Err(e) => crate::log_message(2, &format!("proxy: logbook install failed: {e}")),
            }
            match traffic_ledger::install(
                &root.join(traffic_ledger::DIR_NAME),
                LedgerOptions::default(),
            ) {
                Ok(()) => crate::log_message(
                    1,
                    &format!(
                        "proxy: traffic ledger installed at {dir}/traffic (retention {} days)",
                        traffic_ledger::RETENTION_DAYS
                    ),
                ),
                Err(e) => {
                    crate::log_message(2, &format!("proxy: traffic ledger install failed: {e}"))
                }
            }
            *guard = Some(dir.to_string());
        }
    }
    if let Some(offset) = timezone_offset_seconds {
        set_timezone(offset);
    }
    schedule_flush();
}

/// Set the device UTC offset (seconds east of UTC) used for ledger days.
pub(crate) fn set_timezone(offset_secs: i32) {
    let clamped = offset_secs.clamp(-18 * 3600, 18 * 3600);
    traffic_ledger::set_time_zone(TimeZone {
        offset: clamped,
        next: None,
    });
}

/// Periodic in-process flush so the ledger reaches disk even after crashes;
/// meow's own flush interval already covers a writer nudge, this keeps the
/// explicit embedder contract (flush on stop / background) predictable.
fn schedule_flush() {
    static ONCE: std::sync::OnceLock<()> = std::sync::OnceLock::new();
    ONCE.get_or_init(|| {
        let _ = std::thread::Builder::new()
            .name("gstore-proxy-ledger".to_string())
            .spawn(|| loop {
                std::thread::sleep(Duration::from_secs(60));
                traffic_ledger::flush();
            });
    });
}

/// Record an engine lifecycle start. Called after the tunnel is attached.
pub(crate) fn engine_started(source: &str) {
    logbook::engine_started(source);
    traffic_ledger::flush();
}

/// Record a clean engine stop and flush both stores.
pub(crate) fn engine_stopped(reason: &str) {
    logbook::engine_stopped(logbook::Stop::Requested(reason));
    traffic_ledger::flush();
}

/// Record a structured logbook event (no-op when the logbook is unavailable).
pub(crate) fn record(
    kind: &'static str,
    level: LogLevel,
    message: impl Into<String>,
    subject: Option<&str>,
    fields: &[(&str, Value)],
) {
    if !logbook::enabled() {
        return;
    }
    let mut event = logbook::event(kind, level, message);
    if let Some(subject) = subject.filter(|s| !s.is_empty()) {
        event = event.subject(subject.to_string());
    }
    for (key, value) in fields {
        event = event.field(key, value.clone());
    }
    event.record();
}

pub(crate) fn record_config_applied(profile_id: Option<&str>, hash: &str, nodes: usize) {
    record(
        logbook::kind::CONFIG_CHANGE,
        LogLevel::Info,
        format!(
            "Configuration applied for profile {}",
            profile_id.unwrap_or("default")
        ),
        profile_id,
        &[
            ("profileId", json!(profile_id)),
            ("hash", json!(hash)),
            ("proxies", json!(nodes)),
        ],
    );
}

pub(crate) fn record_config_switched(profile_id: Option<&str>) {
    record(
        logbook::kind::CONFIG_CHANGE,
        LogLevel::Info,
        format!(
            "Active profile switched to {}",
            profile_id.unwrap_or("default")
        ),
        profile_id,
        &[("profileId", json!(profile_id))],
    );
}

pub(crate) fn record_subscription_updated(profile_id: Option<&str>, name: &str) {
    record(
        logbook::kind::SUBSCRIPTION_UPDATE,
        LogLevel::Info,
        format!("Subscription updated: {name}"),
        profile_id,
        &[("profileId", json!(profile_id)), ("name", json!(name))],
    );
}

pub(crate) fn record_node_selected(group: &str, node: &str, active: &str) {
    record(
        logbook::kind::CONFIG_CHANGE,
        LogLevel::Info,
        format!("Proxy group {group} switched to {active}"),
        Some(group),
        &[
            ("group", json!(group)),
            ("node", json!(node)),
            ("active", json!(active)),
        ],
    );
}

/// Outbound interface label changed (Kotlin network callback). Returns the
/// label applied, if any.
pub(crate) fn record_network_changed(
    detail: &str,
    flush: Option<meow_tunnel::tunnel::OutboundFlush>,
) {
    let parsed: Option<Value> = serde_json::from_str(detail).ok();
    let label = parsed
        .as_ref()
        .and_then(|v| v.get("interface").or_else(|| v.get("label")))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty());
    if let Some(label) = label {
        traffic_ledger::set_interface(label);
    }
    let mut fields = vec![("detail", json!(detail))];
    if let Some(label) = label {
        fields.push(("interface", json!(label)));
    }
    if let Some(f) = flush {
        fields.push(("tcpClosed", json!(f.tcp)));
        fields.push(("udpClosed", json!(f.udp)));
        fields.push(("dnsClosed", json!(f.dns)));
        fields.push(("adaptersReset", json!(f.adapters)));
    }
    record(
        logbook::kind::NETWORK_INTERFACE,
        LogLevel::Info,
        match label {
            Some(label) => format!("Underlying network changed: {label}"),
            None => format!("Underlying network changed: {detail}"),
        },
        label,
        &fields,
    );
}

/// Flush both persistent stores (called on stop / background).
pub(crate) fn flush() {
    traffic_ledger::flush();
}

// ==================== logbook.get / logbook.clear ====================

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct LogbookRequest {
    #[serde(default)]
    limit: Option<usize>,
    #[serde(default)]
    before: Option<u64>,
    #[serde(default)]
    since: Option<u64>,
    #[serde(default)]
    level: Option<String>,
    #[serde(default)]
    kind: Option<String>,
    #[serde(default)]
    subject: Option<String>,
}

fn ensure_for_read(inst: &ProxyInstance) {
    configure(&inst.data_dir, None);
}

pub(crate) fn logbook_get_arm(
    instance_id: u64,
    instance: Option<std::sync::Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = crate::require_instance(instance_id, instance)?;
    let req: LogbookRequest = if payload.is_empty() {
        LogbookRequest::default()
    } else {
        serde_json::from_slice(payload)
            .map_err(|e| ModuleError::invalid_arg(format!("logbook.get payload: {e}")))?
    };
    let level = match req.level.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(raw) => Some(raw.parse::<LogLevel>().map_err(|e| {
            ModuleError::new(StatusCode::InvalidArgument, "PROXY_LOGBOOK_QUERY_INVALID", e)
        })?),
        None => None,
    };
    let query = logbook::Query {
        limit: req.limit,
        before: req.before,
        since: req.since,
        level,
        kind: req.kind.filter(|s| !s.trim().is_empty()),
        subject: req.subject.filter(|s| !s.trim().is_empty()),
    };
    ensure_for_read(&inst);
    let page = logbook::query(&query)
        .or_else(|| {
            let dir = Path::new(trailing_trim(&inst.data_dir)).join(logbook::DIR_NAME);
            Some(logbook::read(&dir, &query))
        })
        .transpose()
        .map_err(|e| ModuleError::internal(format!("logbook read failed: {e}")))?;
    match page {
        Some(page) => {
            let entries = serde_json::to_value(&page.entries)
                .map_err(|e| ModuleError::internal(format!("logbook encode: {e}")))?;
            crate::ok_data(json!({
                "enabled": true,
                "entries": entries,
                "rev": page.rev,
                "more": page.more,
            }))
        }
        None => crate::ok_data(json!({
            "enabled": false,
            "entries": [],
            "rev": 0,
            "more": false,
        })),
    }
}

pub(crate) fn logbook_clear_arm(
    instance_id: u64,
    instance: Option<std::sync::Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = crate::require_instance(instance_id, instance)?;
    ensure_for_read(&inst);
    if logbook::enabled() {
        logbook::clear();
    }
    crate::log_message(1, "proxy: logbook.clear");
    crate::ok_data(json!({ "ok": true }))
}

// ==================== stats.ledger.get / stats.ledger.clear ====================

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct LedgerRequest {
    #[serde(default)]
    from: Option<String>,
    #[serde(default)]
    to: Option<String>,
    #[serde(default)]
    by: Option<String>,
    #[serde(default)]
    host: Option<String>,
    #[serde(default)]
    app: Option<String>,
    #[serde(default)]
    policy: Option<String>,
    #[serde(default)]
    interface: Option<String>,
}

fn ledger_invalid(message: impl Into<String>) -> ModuleError {
    ModuleError::new(
        StatusCode::InvalidArgument,
        "PROXY_LEDGER_QUERY_INVALID",
        message,
    )
}

fn parse_query(req: &LedgerRequest) -> Result<traffic_ledger::Query, ModuleError> {
    let today = traffic_ledger::today();
    let to = match req.to.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(raw) => traffic_ledger::day_of_date(raw)
            .ok_or_else(|| ledger_invalid(format!("invalid `to` date '{raw}' (YYYY-MM-DD)")))?,
        None => today,
    };
    let from = match req.from.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(raw) => traffic_ledger::day_of_date(raw)
            .ok_or_else(|| ledger_invalid(format!("invalid `from` date '{raw}' (YYYY-MM-DD)")))?,
        None => today.saturating_sub(29),
    };
    if from > to {
        return Err(ledger_invalid(format!(
            "`from` ({}) is after `to`",
            traffic_ledger::date_of_day(from)
        )));
    }
    if to - from > 731 {
        return Err(ledger_invalid("ledger range exceeds 731 days"));
    }
    let by = match req.by.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(raw) => raw.parse::<GroupBy>().map_err(ledger_invalid)?,
        None => GroupBy::Host,
    };
    Ok(traffic_ledger::Query {
        from,
        to,
        by,
        host: req.host.clone().filter(|s| !s.is_empty()),
        app: req.app.clone().filter(|s| !s.is_empty()),
        policy: req.policy.clone().filter(|s| !s.is_empty()),
        interface: req.interface.clone().filter(|s| !s.is_empty()),
    })
}

fn report_json(report: traffic_ledger::Report, enabled: bool) -> Value {
    let rows: Vec<Value> = report
        .rows
        .into_iter()
        .map(|r| {
            json!({
                "name": r.name,
                "upload": r.upload,
                "download": r.download,
                "requests": r.requests,
                "viaUpload": r.via_upload,
                "viaDownload": r.via_download,
                "viaRequests": r.via_requests,
            })
        })
        .collect();
    json!({
        "enabled": enabled,
        "from": report.from,
        "to": report.to,
        "by": report.by.as_str(),
        "upload": report.upload,
        "download": report.download,
        "requests": report.requests,
        "rows": rows,
    })
}

pub(crate) fn ledger_get_arm(
    instance_id: u64,
    instance: Option<std::sync::Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = crate::require_instance(instance_id, instance)?;
    let req: LedgerRequest = if payload.is_empty() {
        LedgerRequest::default()
    } else {
        serde_json::from_slice(payload)
            .map_err(|e| ModuleError::invalid_arg(format!("stats.ledger.get payload: {e}")))?
    };
    let query = parse_query(&req)?;
    ensure_for_read(&inst);
    if let Some(result) = traffic_ledger::query(&query) {
        let report = result.map_err(|e| ModuleError::internal(format!("ledger query failed: {e}")))?;
        return crate::ok_data(report_json(report, true));
    }
    let dir = Path::new(trailing_trim(&inst.data_dir)).join(traffic_ledger::DIR_NAME);
    match traffic_ledger::read(&dir, &query) {
        Ok(report) => crate::ok_data(report_json(report, true)),
        Err(e) => crate::ok_data(report_json(
            traffic_ledger::Report {
                from: traffic_ledger::date_of_day(query.from),
                to: traffic_ledger::date_of_day(query.to),
                by: query.by,
                ..Default::default()
            },
            false,
        ))
        .map_err(|_| ModuleError::internal(format!("ledger read failed: {e}"))),
    }
}

pub(crate) fn ledger_clear_arm(
    instance_id: u64,
    instance: Option<std::sync::Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = crate::require_instance(instance_id, instance)?;
    ensure_for_read(&inst);
    traffic_ledger::clear()
        .map_err(|e| ModuleError::internal(format!("ledger clear failed: {e}")))?;
    crate::log_message(1, "proxy: stats.ledger.clear");
    crate::ok_data(json!({ "ok": true }))
}

#[cfg(test)]
pub(crate) fn reset_for_tests() {
    logbook::uninstall();
    traffic_ledger::uninstall();
    *CONFIGURED_DIR.lock().unwrap_or_else(|e| e.into_inner()) = None;
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use crate::TEST_SERIAL as SERIAL;

    fn fake_instance(dir: &str) -> std::sync::Arc<ProxyInstance> {
        std::sync::Arc::new(ProxyInstance {
            id: 1,
            created_at_ms: 1,
            state: std::sync::Mutex::new(crate::ProxyRunState::Stopped),
            mode: std::sync::Mutex::new(crate::ProxyMode::Off),
            last_mode: std::sync::Mutex::new(crate::ProxyMode::Off),
            state_since_ms: std::sync::Mutex::new(1),
            data_dir: dir.to_string(),
            cache_dir: dir.to_string(),
            abi: "test".to_string(),
            app_version: "test".to_string(),
            host_protect_fd: None,
        })
    }

    fn temp_dir(tag: &str) -> std::path::PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-observability-{tag}-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn logbook_records_queries_and_clears() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        let dir = temp_dir("logbook");
        let path = dir.to_str().unwrap();
        configure(path, Some(8 * 3600));
        record(
            logbook::kind::CONFIG_CHANGE,
            LogLevel::Info,
            "Configuration applied",
            Some("p1"),
            &[("profileId", json!("p1"))],
        );
        let data = logbook_get_arm(1, Some(fake_instance(path)), br#"{"limit":10}"#).unwrap();
        let value: Value = serde_json::from_slice::<Value>(&data).unwrap()["data"].clone();
        assert_eq!(value["enabled"], true);
        let entries = value["entries"].as_array().unwrap();
        assert!(entries.iter().any(|e| e["kind"] == "config.change"));
        assert!(entries.iter().any(|e| e["subject"] == "p1"));
        logbook_clear_arm(1, Some(fake_instance(path))).unwrap();
        let after = logbook_get_arm(1, Some(fake_instance(path)), b"{}").unwrap();
        let after: Value = serde_json::from_slice::<Value>(&after).unwrap()["data"].clone();
        assert!(after["entries"]
            .as_array()
            .unwrap()
            .iter()
            .all(|e| e["kind"] == "logbook.cleared"));
        reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn network_change_records_interface_logbook_event() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        let dir = temp_dir("network");
        let path = dir.to_str().unwrap();
        configure(path, Some(0));
        record_network_changed(
            r#"{"event":"available","interface":"Wi-Fi"}"#,
            Some(meow_tunnel::tunnel::OutboundFlush {
                tcp: 2,
                udp: 1,
                dns: 3,
                adapters: 4,
            }),
        );
        let data = logbook_get_arm(
            1,
            Some(fake_instance(path)),
            br#"{"kind":"network.interface","limit":10}"#,
        )
        .unwrap();
        let value: Value = serde_json::from_slice::<Value>(&data).unwrap()["data"].clone();
        let entry = &value["entries"][0];
        assert_eq!(entry["kind"], "network.interface");
        assert_eq!(entry["subject"], "Wi-Fi");
        assert_eq!(entry["fields"]["tcpClosed"], 2);
        assert_eq!(entry["fields"]["adaptersReset"], 4);
        reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn ledger_query_validates_and_formats_rows() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        let dir = temp_dir("ledger");
        let path = dir.to_str().unwrap();
        configure(path, Some(0));
        let err = ledger_get_arm(1, Some(fake_instance(path)), br#"{"from":"2026-13-01"}"#).unwrap_err();
        assert_eq!(err.code.as_ref(), "PROXY_LEDGER_QUERY_INVALID");
        let err = ledger_get_arm(
            1,
            Some(fake_instance(path)),
            br#"{"from":"2026-01-02","to":"2026-01-01"}"#,
        )
        .unwrap_err();
        assert_eq!(err.code.as_ref(), "PROXY_LEDGER_QUERY_INVALID");
        let data = ledger_get_arm(
            1,
            Some(fake_instance(path)),
            br#"{"from":"2026-01-01","to":"2026-01-02","by":"interface"}"#,
        )
        .unwrap();
        let value: Value = serde_json::from_slice::<Value>(&data).unwrap()["data"].clone();
        assert_eq!(value["enabled"], true);
        assert_eq!(value["by"], "interface");
        assert!(value["rows"].as_array().unwrap().is_empty());
        ledger_clear_arm(1, Some(fake_instance(path))).unwrap();
        reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }
}
