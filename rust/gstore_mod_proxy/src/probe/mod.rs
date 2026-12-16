//! Per-node diagnostic probes: UDP relay latency, HTTP GET, NAT behaviour
//! (RFC 5780 STUN) and bandwidth samples through one named proxy.
//!
//! Adapted from `meow-android`'s `probe/` module (same probe adapter contract,
//! bounded budgets and JSON result shapes). Each probe dials the adapter
//! directly — rules play no part — and marks its dials as probes
//! (`ConnType::Tunnel`) so they do not count as use of a group. Failures are
//! data (`ok:false`, `code`, `error`), not transport errors; only malformed
//! requests, a missing node, or a stopped engine without a stored profile are
//! structured method errors.

mod http;
mod stun;
mod udp;

use gstore_contract::error::{ModuleError, StatusCode};
use meow_common::{ConnType, Metadata, Network, ProxyAdapter};
use serde::Deserialize;
use serde_json::{json, Value};
use std::fmt;
use std::fmt::Write as _;
use std::net::SocketAddr;
use std::time::Duration;

/// Why a probe produced no measurement. `code` is for the UI to branch on;
/// `message` is shown as is.
#[derive(Debug)]
pub(crate) struct ProbeError {
    code: &'static str,
    message: String,
}

impl ProbeError {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    pub(crate) fn failed(message: impl Into<String>) -> Self {
        Self::new("failed", message)
    }

    pub(crate) fn timeout(message: impl Into<String>) -> Self {
        Self::new("timeout", message)
    }

    pub(crate) fn udp_unsupported() -> Self {
        Self::new("udp-unsupported", "the proxy does not relay UDP")
    }
}

impl fmt::Display for ProbeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} ({})", self.message, self.code)
    }
}

type ProbeResult = Result<Value, ProbeError>;

/// A dial marked as a probe: groups skip their usage bump for it, as they do
/// for the engine's own latency test.
pub(crate) fn tcp_metadata(host: &str, port: u16) -> Metadata {
    Metadata {
        network: Network::Tcp,
        conn_type: ConnType::Tunnel,
        host: host.into(),
        dst_port: port,
        ..Default::default()
    }
}

pub(crate) fn udp_metadata(dst: SocketAddr) -> Metadata {
    Metadata {
        network: Network::Udp,
        conn_type: ConnType::Tunnel,
        dst_ip: Some(dst.ip()),
        dst_port: dst.port(),
        ..Default::default()
    }
}

/// Milliseconds for the UI, never 0: a rate divides by it.
pub(crate) fn millis(elapsed: Duration) -> u64 {
    u64::try_from(elapsed.as_millis())
        .unwrap_or(u64::MAX)
        .max(1)
}

async fn probe(proxy: &dyn ProxyAdapter, kind: &str, arg: &str) -> ProbeResult {
    match kind {
        "udp-latency" => udp::latency(proxy).await,
        "http-get" => http::get(proxy, arg).await,
        "nat" => stun::nat_type(proxy).await,
        "download" => http::download(proxy).await,
        "upload" => http::upload(proxy).await,
        other => Err(ProbeError::new(
            "bad-request",
            format!("unknown probe {other:?}"),
        )),
    }
}

fn answer(node: &str, kind: &str, result: ProbeResult) -> Result<Vec<u8>, ModuleError> {
    let data = match result {
        Ok(value) => {
            let mut obj = match value {
                Value::Object(map) => map,
                other => {
                    let mut map = serde_json::Map::new();
                    map.insert("value".to_string(), other);
                    map
                }
            };
            obj.insert("node".to_string(), json!(node));
            obj.insert("kind".to_string(), json!(kind));
            obj.insert("ok".to_string(), json!(true));
            json!({ "node": node, "kind": kind, "ok": true, "result": Value::Object(obj) })
        }
        Err(error) => json!({
            "node": node,
            "kind": kind,
            "ok": false,
            "code": error.code,
            "error": error.message,
        }),
    };
    // Keep result minimal: keys node/kind/ok also live inside result for
    // convenience; the top-level shape is the documented one.
    let result = if data["ok"] == json!(true) {
        let obj = data["result"].clone();
        json!({
            "node": obj["node"],
            "kind": obj["kind"],
            "ok": true,
            "result": obj,
        })
    } else {
        data
    };
    crate::ok_data(result)
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProbeRequest {
    node: String,
    kind: String,
    #[serde(default)]
    arg: Option<String>,
}

const DEFAULT_HTTP_URL: &str = "https://www.gstatic.com/generate_204";

/// `node.probe`: run one diagnostic probe through the named proxy.
pub(crate) fn node_probe_arm(
    inst: &crate::ProxyInstance,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    if payload.is_empty() {
        return Err(ModuleError::invalid_arg(
            "node.probe requires {node, kind, arg?}",
        ));
    }
    let req: ProbeRequest = serde_json::from_slice(payload).map_err(|e| {
        ModuleError::invalid_arg(format!("node.probe payload must be a JSON object: {e}"))
    })?;
    let node = req.node.trim();
    let kind = req.kind.trim();
    if node.is_empty() || kind.is_empty() {
        return Err(ModuleError::invalid_arg(
            "node.probe requires non-empty `node` and `kind`",
        ));
    }
    let arg = req
        .arg
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(DEFAULT_HTTP_URL);

    // Resolve the named proxy. Live engine: hold the route snapshot for the
    // whole probe so a dialer-proxy chain keeps its generation pinned. Stopped:
    // rebuild the registry from the stored profile so diagnostics still work.
    let live = crate::rules::active_tunnel();
    let (proxy, _route, offline_map) = if let Some(tunnel) = live {
        let routes = tunnel.route_snapshot();
        let proxy = routes.proxies.get(node).cloned().ok_or_else(|| {
            ModuleError::new(
                StatusCode::ModuleNotFound,
                crate::nodes::ERR_NODE_NOT_FOUND,
                format!("node not found: {node}"),
            )
        })?;
        (proxy, Some(routes), None)
    } else {
        let generated = crate::config::try_generate(
            &inst.data_dir,
            &inst.cache_dir,
            &crate::config::GenerateRequest::default(),
        )?
        .ok_or_else(|| {
            ModuleError::new(
                StatusCode::InvalidArgument,
                crate::nodes::ERR_NOT_CONFIGURED,
                "engine is not running and no profile is stored for offline probes",
            )
        })?;
        let store = if inst.data_dir.trim().is_empty() {
            None
        } else {
            Some(crate::nodes::ensure_selector_store(&inst.data_dir))
        };
        let (map, warnings) = crate::config::build_registry(&generated.raw, store.as_ref());
        for warning in warnings {
            crate::log_message(
                2,
                &format!(
                    "proxy: node.probe offline config warning {} node={} {}",
                    warning.code,
                    warning.node.as_deref().unwrap_or("-"),
                    warning.message
                ),
            );
        }
        let proxy = map.get(node).cloned().ok_or_else(|| {
            ModuleError::new(
                StatusCode::ModuleNotFound,
                crate::nodes::ERR_NODE_NOT_FOUND,
                format!("node not found in stored profile: {node}"),
            )
        })?;
        (proxy, None, Some(map))
    };
    let _keep = (&_route, &offline_map);

    let runtime = crate::nodes::ops_runtime()?;
    let result = runtime.block_on(probe(proxy.as_ref(), kind, arg));
    answer(node, kind, result)
}

// A tiny helper so tests can format diagnostics without pulling JSON.
#[allow(dead_code)]
pub(crate) fn describe(node: &str, kind: &str, result: &Result<Value, String>) -> String {
    let mut out = String::new();
    let _ = write!(
        out,
        "node={node} kind={kind} result={}",
        match result {
            Ok(v) => v.to_string(),
            Err(e) => e.clone(),
        }
    );
    out
}
