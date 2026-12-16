//! Generated engine config (Todo 13 of the proxy kernel plan).
//!
//! `config.generate` / `profile.export_clash` render a Clash-compatible YAML
//! document from the persisted canonical profile ([`crate::profile`]) plus the
//! module's live overlays: the DNS config (Todo 8), the rule lines (Todo 9) and
//! a `tun` block carrying only `stack`/`mtu`. The engine never receives raw
//! provider YAML: the template is authored here, and the only fields that
//! survive from a stored profile are the whitelisted node/group fields.
//!
//! ## Template guarantees (pinned)
//!
//! * `external-controller` and `secret` are **never** emitted (the module runs
//!   no control server). A subscription cannot configure a control port/secret.
//! * `proxy-providers`, `rule-providers`, `script` nodes and any `dns`/`tun`
//!   override carried by imported content are not merged — the DNS/tun blocks
//!   come from module-owned config, never from the profile. The profile's
//!   captured `rules:` are re-emitted through this template (see
//!   [`resolve_rules`]); nothing else from the provider document is.
//! * `tun.file-descriptor` is **not** emitted: meow's `RawTun` has no such
//!   field (the TUN fd is injected out-of-band into our netstack pump, Todo 6).
//! * `tun` carries only `enable`, `stack` and `mtu`.
//!
//! ## Registry build
//!
//! [`build_registry`] turns the parsed raw config into the
//! `HashMap<SmolStr, Arc<dyn Proxy>>` meow's tunnel expects, wiring
//! selector/url-test/fallback groups to the process-wide [`SelectorStore`]
//! opened by [`crate::nodes::ensure_selector_store`], and returns structured
//! warnings for nodes/groups the enabled protocol set cannot build. A node that
//! cannot be built is skipped, never fatal.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{Arc, Mutex, OnceLock};

use gstore_contract::error::{ModuleError, StatusCode};
use meow_common::Proxy;
use meow_config::proxy_parser::{
    parse_proxy_group_lenient_with_store, parse_proxy_provider_node, WrappedProxy,
};
use meow_config::raw::{RawConfig, RawProxyGroup};
use meow_proxy::dialer::{DirectDialer, TcpDialer};
use meow_proxy::{DirectAdapter, RejectAdapter, SelectorStore, SelectorWriter};
use serde::Deserialize;
use serde_json::{json, Value};
use serde_yaml::{Mapping, Value as Yaml};
use smol_str::SmolStr;

use crate::dns::{DnsConfig, FakeIpFilterMode};
use crate::profile::{ProfileStore, StoredProfile};
use crate::subscription::{ProxyGroup, ProxyNode};

pub(crate) const ERR_CONFIG_PROFILE_REQUIRED: &str = "PROXY_CONFIG_PROFILE_REQUIRED";
pub(crate) const ERR_CONFIG_INVALID: &str = "PROXY_CONFIG_INVALID";
pub(crate) const ERR_CONFIG_NODE_UNSUPPORTED: &str = "PROXY_CONFIG_NODE_UNSUPPORTED";

pub(crate) const TEMPLATE_ID: &str = "gstore-controlled-v1";
pub(crate) const DEFAULT_STACK: &str = "gvisor";
pub(crate) const DEFAULT_MTU: u16 = 1500;
const MIN_MTU: u16 = 1280;
const MAX_STACK_LEN: usize = 32;

/// `HashMap` meow's route table uses for its proxy registry.
pub(crate) type ProxyMap = HashMap<SmolStr, Arc<dyn Proxy>>;

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct GenerateRequest {
    #[serde(default)]
    pub profile_id: Option<String>,
    #[serde(default)]
    pub stack: Option<String>,
    #[serde(default)]
    pub mtu: Option<u16>,
    #[serde(default)]
    pub dns: Option<Value>,
    #[serde(default)]
    pub rules: Option<Vec<String>>,
    /// Device UTC offset in seconds (seconds east of UTC) for the persistent
    /// traffic ledger's local day buckets.
    #[serde(default)]
    pub timezone_offset_seconds: Option<i32>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ExportRequest {
    #[serde(alias = "profileId")]
    pub id: String,
    #[serde(default)]
    pub stack: Option<String>,
    #[serde(default)]
    pub mtu: Option<u16>,
    #[serde(default)]
    pub dns: Option<Value>,
    #[serde(default)]
    pub rules: Option<Vec<String>>,
}

#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ConfigWarning {
    pub code: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub node: Option<String>,
    pub message: String,
}

impl ConfigWarning {
    fn node(node: &str, message: impl Into<String>) -> Self {
        Self {
            code: ERR_CONFIG_NODE_UNSUPPORTED.to_string(),
            node: Some(node.to_string()),
            message: message.into(),
        }
    }

    fn group(group: &str, message: impl Into<String>) -> Self {
        Self {
            code: ERR_CONFIG_INVALID.to_string(),
            node: Some(group.to_string()),
            message: message.into(),
        }
    }
}

#[derive(Debug, Clone)]
pub(crate) struct GeneratedConfig {
    pub yaml: String,
    pub raw: RawConfig,
    pub profile_id: Option<String>,
    pub profile_name: String,
    pub node_count: usize,
    pub group_count: usize,
    pub rule_count: usize,
    pub warnings: Vec<ConfigWarning>,
    pub hash: String,
    pub generated_at_ms: u64,
    pub stack: String,
    pub mtu: u16,
}

impl GeneratedConfig {
    pub(crate) fn to_data(&self) -> Value {
        json!({
            "config": self.yaml,
            "format": "clash",
            "template": TEMPLATE_ID,
            "profileId": self.profile_id,
            "profileName": self.profile_name,
            "hash": self.hash,
            "generatedAtMs": self.generated_at_ms,
            "counts": {
                "proxies": self.node_count,
                "groups": self.group_count,
                "rules": self.rule_count,
            },
            "overlays": {
                "stack": self.stack,
                "mtu": self.mtu,
            },
            "warnings": self.warnings,
        })
    }
}

pub(crate) fn parse_request(payload: &[u8]) -> Result<GenerateRequest, ModuleError> {
    if payload.is_empty() {
        return Ok(GenerateRequest::default());
    }
    let value: Value = serde_json::from_slice(payload)
        .map_err(|e| invalid(format!("payload must be a JSON object: {e}")))?;
    if !value.is_object() {
        return Err(invalid("payload must be a JSON object"));
    }
    serde_json::from_value(value)
        .map_err(|e| invalid(format!("invalid config request: {e}")))
}

pub(crate) fn parse_export_request(payload: &[u8]) -> Result<ExportRequest, ModuleError> {
    if payload.is_empty() {
        return Err(invalid("profile.export_clash requires {id}"));
    }
    serde_json::from_slice(payload)
        .map_err(|e| invalid(format!("profile.export_clash payload: {e}")))
}

pub(crate) fn reload_payload(yaml: &str) -> Vec<u8> {
    serde_json::to_vec(&json!({ "config": yaml })).unwrap_or_default()
}

fn invalid(message: impl Into<String>) -> ModuleError {
    ModuleError::new(StatusCode::InvalidArgument, ERR_CONFIG_INVALID, message)
}

/// Bounded process-wide cache of rendered configs, keyed by data dir, resolved
/// profile request, request overlays, profile-store generation and the current
/// global DNS/rules overlays. Bounded at [`CONFIG_CACHE_CAP`] entries; writes
/// bump `profile::generation()` so stale entries are unreachable.
const CONFIG_CACHE_CAP: usize = 32;
static CONFIG_CACHE: OnceLock<Mutex<HashMap<ConfigCacheKey, GeneratedConfig>>> = OnceLock::new();

#[derive(Clone, PartialEq, Eq, Hash)]
struct ConfigCacheKey {
    data_dir: String,
    profile_id: Option<String>,
    generation: u64,
    stack: Option<String>,
    mtu: Option<u16>,
    dns_overlay: Option<String>,
    rules_overlay: Option<Vec<String>>,
    dns_state: String,
    rules_state: String,
}

fn config_cache() -> &'static Mutex<HashMap<ConfigCacheKey, GeneratedConfig>> {
    CONFIG_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn config_cache_get(key: &ConfigCacheKey) -> Option<GeneratedConfig> {
    config_cache()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(key)
        .cloned()
}

fn config_cache_put(key: ConfigCacheKey, value: &GeneratedConfig) {
    let mut cache = config_cache().lock().unwrap_or_else(|e| e.into_inner());
    if cache.len() >= CONFIG_CACHE_CAP {
        cache.clear();
    }
    cache.insert(key, value.clone());
}

fn config_cache_key(
    data_dir: &str,
    profile_id: Option<&str>,
    req: &GenerateRequest,
    generation: u64,
) -> ConfigCacheKey {
    let dns_state = {
        let cfg = crate::dns::config();
        let json = serde_json::to_string(&cfg).unwrap_or_default();
        sha256_hex(&json)
    };
    let rules_state = {
        let lines = crate::rules::current_lines();
        sha256_hex(&lines.join("\n"))
    };
    let dns_overlay = req
        .dns
        .as_ref()
        .and_then(|value| serde_json::to_string(value).ok());
    ConfigCacheKey {
        data_dir: data_dir.to_string(),
        profile_id: profile_id.map(str::to_string),
        generation,
        stack: req.stack.clone(),
        mtu: req.mtu,
        dns_overlay,
        rules_overlay: req.rules.clone(),
        dns_state,
        rules_state,
    }
}

fn normalized_profile_id(req: &GenerateRequest) -> Option<&str> {
    req.profile_id
        .as_deref()
        .map(str::trim)
        .filter(|id| !id.is_empty())
}

/// Render the controlled template. Requires a stored profile (explicit
/// `profileId`, else the first profile in stable store order).
pub(crate) fn generate_for(
    data_dir: &str,
    _cache_dir: &str,
    req: &GenerateRequest,
) -> Result<GeneratedConfig, ModuleError> {
    let profile_id = normalized_profile_id(req);
    let key = config_cache_key(
        data_dir,
        profile_id,
        req,
        crate::profile::generation(),
    );
    if let Some(cached) = config_cache_get(&key) {
        return Ok(cached);
    }
    let store = open_store(data_dir)?;
    let record = resolve_profile(&store, profile_id)?;
    let generated = generate_record(&record, req)?;
    config_cache_put(key, &generated);
    Ok(generated)
}

/// Like [`generate_for`] but returns `None` when no profile exists and the
/// caller did not name one — used by `core.start`/`core.restart` so a profile-less
/// engine can still start with the built-in DIRECT fallback.
pub(crate) fn try_generate(
    data_dir: &str,
    _cache_dir: &str,
    req: &GenerateRequest,
) -> Result<Option<GeneratedConfig>, ModuleError> {
    if data_dir.trim().is_empty() {
        return Ok(None);
    }
    let explicit = normalized_profile_id(req);
    let mut key = config_cache_key(data_dir, explicit, req, crate::profile::generation());
    if let Some(cached) = config_cache_get(&key) {
        if let Some(id) = explicit {
            if let Ok(store) = open_store(data_dir) {
                store.write_active_profile_id(id);
            }
        }
        return Ok(Some(cached));
    }
    let store = open_store(data_dir)?;
    if explicit.is_none() {
        let list = store.list()?;
        if list.profiles.is_empty() {
            return Ok(None);
        }
    }
    let record = resolve_profile(&store, explicit)?;
    if let Some(id) = explicit {
        store.write_active_profile_id(id);
        key = config_cache_key(data_dir, explicit, req, crate::profile::generation());
    }
    let generated = generate_record(&record, req)?;
    config_cache_put(key, &generated);
    Ok(Some(generated))
}

pub(crate) fn export(record: &StoredProfile, req: &ExportRequest) -> Result<GeneratedConfig, ModuleError> {
    generate_record(
        record,
        &GenerateRequest {
            profile_id: Some(record.id.clone()),
            stack: req.stack.clone(),
            mtu: req.mtu,
            dns: req.dns.clone(),
            rules: req.rules.clone(),
            timezone_offset_seconds: None,
        },
    )
}

fn open_store(data_dir: &str) -> Result<ProfileStore, ModuleError> {
    if data_dir.trim().is_empty() {
        return Err(ModuleError::new(
            StatusCode::InvalidArgument,
            ERR_CONFIG_PROFILE_REQUIRED,
            "module data_dir is empty; a profile must be stored before generating a config",
        ));
    }
    ProfileStore::open(data_dir)
}

fn resolve_profile(
    store: &ProfileStore,
    profile_id: Option<&str>,
) -> Result<StoredProfile, ModuleError> {
    let explicit = profile_id.map(str::trim).filter(|id| !id.is_empty());
    let id = match explicit {
        Some(id) => id.to_string(),
        None => {
            let summaries = store.list()?.profiles;
            // Prefer the last explicitly-selected profile when it still exists;
            // fall back to the earliest-imported profile otherwise.
            let active = store
                .read_active_profile_id()
                .filter(|active| summaries.iter().any(|summary| &summary.id == active));
            active
                .or_else(|| summaries.first().map(|summary| summary.id.clone()))
                .ok_or_else(|| {
                    ModuleError::new(
                        StatusCode::InvalidArgument,
                        ERR_CONFIG_PROFILE_REQUIRED,
                        "no profile is stored; import or create one before generating a config",
                    )
                })?
        }
    };
    let payload = serde_json::to_vec(&json!({ "id": id })).unwrap_or_default();
    store.get(&payload)
}

fn generate_record(
    record: &StoredProfile,
    req: &GenerateRequest,
) -> Result<GeneratedConfig, ModuleError> {
    let stack = resolve_stack(req.stack.as_deref());
    let mtu = resolve_mtu(req.mtu)?;
    let dns = merged_dns(req.dns.as_ref())?;

    let mut warnings = Vec::new();
    let profile = &record.profile;
    let rules = resolve_rules(req.rules.as_ref(), &profile.rules, !profile.nodes.is_empty());

    let proxies: Vec<Yaml> = profile
        .nodes
        .iter()
        .map(|node| {
            if !representable(&node.node_type) {
                warnings.push(ConfigWarning::node(
                    &node.name,
                    format!(
                        "node type '{}' is not reconstructable from the canonical model; \
                         the engine will skip it",
                        node.node_type
                    ),
                ));
            }
            proxy_value(node)
        })
        .collect();

    let groups = group_values(profile);
    let node_names: Vec<String> = profile.nodes.iter().map(|n| n.name.clone()).collect();

    let mut root = Mapping::new();
    root.insert(ys("mode"), ys("rule"));
    root.insert(ys("log-level"), ys("warning"));
    root.insert(ys("proxies"), Yaml::Sequence(proxies));
    root.insert(ys("proxy-groups"), Yaml::Sequence(groups));
    root.insert(
        ys("rules"),
        Yaml::Sequence(rules.iter().map(ys).collect()),
    );
    root.insert(ys("dns"), dns_value(&dns));
    root.insert(ys("tun"), tun_value(&stack, mtu));
    // Profile-level IPv6 switch: controls adapter dual-stack dialing and the
    // Android VPN interface's IPv6 address/route (API.md §2.5).
    root.insert(
        ys("ipv6"),
        Yaml::Bool(profile.ipv6.unwrap_or(true)),
    );
    if !dns.hosts.is_empty() {
        root.insert(ys("hosts"), hosts_value(&dns));
    }

    let value = Yaml::Mapping(root);
    let yaml = serde_yaml::to_string(&value)
        .map_err(|e| ModuleError::internal(format!("config serialize: {e}")))?;
    let raw: RawConfig = parse_raw(&yaml)?;
    let hash = sha256_hex(&yaml);
    let group_count = raw.proxy_groups.as_deref().map(|groups| groups.len()).unwrap_or(0);

    Ok(GeneratedConfig {
        yaml,
        raw,
        profile_id: Some(record.id.clone()),
        profile_name: profile.name.clone(),
        node_count: node_names.len(),
        group_count,
        rule_count: rules.len(),
        warnings,
        hash,
        generated_at_ms: crate::now_ms(),
        stack,
        mtu,
    })
}

fn resolve_stack(raw: Option<&str>) -> String {
    match raw.map(str::trim).filter(|s| !s.is_empty()) {
        Some(s) if s.len() <= MAX_STACK_LEN => s.to_string(),
        Some(s) => {
            crate::log_message(
                3,
                &format!("proxy: tun stack '{s}' exceeds {MAX_STACK_LEN} chars; using {DEFAULT_STACK}"),
            );
            DEFAULT_STACK.to_string()
        }
        None => DEFAULT_STACK.to_string(),
    }
}

fn resolve_mtu(raw: Option<u16>) -> Result<u16, ModuleError> {
    let mtu = raw.unwrap_or(DEFAULT_MTU);
    if mtu < MIN_MTU {
        return Err(invalid(format!(
            "mtu {mtu} is below the {MIN_MTU} minimum accepted by the engine"
        )));
    }
    Ok(mtu)
}

/// Terminal target; `group_values` always emits this select group when nodes exist.
const DEFAULT_MATCH_GROUP: &str = "PROXY";

/// Authored mainland-China DIRECT overlay merged into the resolved rule set when
/// a profile has nodes and its rules carry no CN signal (see [`is_cn_signal`]).
///
/// The private/link-local ranges are explicit `IP-CIDR` entries because
/// `GEOIP,LAN` is a no-op in the engine (LAN is not an ISO country code, so
/// `CountryIndex::ranges_for` returns an empty set). `198.18.0.0/15` is
/// deliberately absent — it is the fake-IP pool, not a real destination.
const CN_DIRECT_RULES: [&str; 13] = [
    "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,169.254.0.0/16,DIRECT,no-resolve",
    "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
    "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
    "IP-CIDR,100.64.0.0/10,DIRECT,no-resolve",
    "IP-CIDR,224.0.0.0/4,DIRECT,no-resolve",
    "IP-CIDR,255.255.255.255/32,DIRECT,no-resolve",
    "IP-CIDR6,::1/128,DIRECT,no-resolve",
    "IP-CIDR6,fc00::/7,DIRECT,no-resolve",
    "IP-CIDR6,fe80::/10,DIRECT,no-resolve",
    "GEOSITE,cn,DIRECT",
    "GEOIP,CN,DIRECT",
];

/// Source priority: overlay → captured profile rules → current lines, plus a
/// merged CN-direct block and an appended terminal MATCH when absent.
fn resolve_rules(
    overlay: Option<&Vec<String>>,
    profile_rules: &[String],
    has_nodes: bool,
) -> Vec<String> {
    let lines = match overlay {
        Some(lines) => lines.clone(),
        None if !profile_rules.is_empty() => profile_rules.to_vec(),
        None => crate::rules::current_lines(),
    };
    let mut cleaned: Vec<String> = lines
        .into_iter()
        .map(|line| line.trim().to_string())
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .collect();
    inject_cn_direct(&mut cleaned, has_nodes);
    if !cleaned.iter().any(|line| is_terminal_match(line)) {
        cleaned.push(if has_nodes {
            format!("MATCH,{DEFAULT_MATCH_GROUP}")
        } else {
            "MATCH,DIRECT".to_string()
        });
    }
    cleaned
}

/// Merge the authored CN-direct block into `cleaned` when the profile has nodes
/// and the rules carry no CN signal. The block is inserted immediately before the
/// first terminal rule (else appended), so the terminal stays terminal and no
/// existing rule is overridden; the terminal `MATCH` is appended afterwards by
/// the caller when absent.
fn inject_cn_direct(cleaned: &mut Vec<String>, has_nodes: bool) {
    if !has_nodes || cleaned.iter().any(|line| is_cn_signal(line)) {
        return;
    }
    let insert_at = cleaned
        .iter()
        .position(|line| is_terminal_match(line))
        .unwrap_or(cleaned.len());
    for (offset, rule) in CN_DIRECT_RULES.iter().enumerate() {
        cleaned.insert(insert_at + offset, (*rule).to_string());
    }
}

/// Whether a cleaned rule line already routes CN geography direct, in which case
/// the authored block must not be merged. Matches case-insensitive `GEOIP,CN` /
/// `SRC-GEOIP,CN`, or `GEOSITE,<payload>` where the part before any `@`
/// attribute suffix is exactly `cn`.
fn is_cn_signal(line: &str) -> bool {
    let mut parts = line.split(',');
    let kind = parts.next().unwrap_or("").trim();
    let payload = parts.next().unwrap_or("").trim();
    if kind.eq_ignore_ascii_case("GEOIP") || kind.eq_ignore_ascii_case("SRC-GEOIP") {
        return payload.eq_ignore_ascii_case("CN");
    }
    if kind.eq_ignore_ascii_case("GEOSITE") {
        return payload.split('@').next().unwrap_or("").trim() == "cn";
    }
    false
}

fn is_terminal_match(line: &str) -> bool {
    let head = line.split(',').next().unwrap_or("").trim();
    head.eq_ignore_ascii_case("MATCH") || head.eq_ignore_ascii_case("FINAL")
}

fn merged_dns(overlay: Option<&Value>) -> Result<DnsConfig, ModuleError> {
    let mut cfg = crate::dns::config();
    if let Some(value) = overlay {
        let bytes = serde_json::to_vec(value)
            .map_err(|e| invalid(format!("dns overlay encode: {e}")))?;
        cfg.apply_patch(&bytes)?;
    }
    Ok(cfg)
}

fn dns_value(cfg: &DnsConfig) -> Yaml {
    let mut m = Mapping::new();
    m.insert(ys("enable"), Yaml::Bool(true));
    m.insert(ys("enhanced-mode"), ys(cfg.mode.as_str()));
    if let Some(range) = &cfg.fake_ip_range {
        m.insert(ys("fake-ip-range"), ys(range.clone()));
    }
    if !cfg.fake_ip_filter.is_empty() {
        m.insert(
            ys("fake-ip-filter"),
            Yaml::Sequence(cfg.fake_ip_filter.iter().map(ys).collect()),
        );
    }
    m.insert(
        ys("fake-ip-filter-mode"),
        ys(match cfg.fake_ip_filter_mode {
            FakeIpFilterMode::Blacklist => "blacklist",
            FakeIpFilterMode::Whitelist => "whitelist",
        }),
    );
    let mut nameservers: Vec<&String> = Vec::new();
    nameservers.extend(cfg.nameservers.iter());
    nameservers.extend(cfg.doh.iter());
    nameservers.extend(cfg.dot.iter());
    m.insert(
        ys("nameserver"),
        Yaml::Sequence(nameservers.into_iter().map(|s| ys(s.clone())).collect()),
    );
    if !cfg.fallback.is_empty() {
        m.insert(
            ys("fallback"),
            Yaml::Sequence(cfg.fallback.iter().map(|s| ys(s.clone())).collect()),
        );
    }
    if !cfg.default_nameservers.is_empty() {
        m.insert(
            ys("default-nameserver"),
            Yaml::Sequence(cfg.default_nameservers.iter().map(|s| ys(s.clone())).collect()),
        );
    }
    m.insert(ys("use-hosts"), Yaml::Bool(cfg.use_hosts));
    Yaml::Mapping(m)
}

fn hosts_value(cfg: &DnsConfig) -> Yaml {
    let mut m = Mapping::new();
    for (domain, ips) in &cfg.hosts {
        m.insert(
            ys(domain.clone()),
            Yaml::Sequence(ips.iter().map(|ip| ys(ip.clone())).collect()),
        );
    }
    Yaml::Mapping(m)
}

fn tun_value(stack: &str, mtu: u16) -> Yaml {
    let mut m = Mapping::new();
    m.insert(ys("enable"), Yaml::Bool(true));
    m.insert(ys("stack"), ys(stack));
    m.insert(ys("mtu"), Yaml::Number(u64::from(mtu).into()));
    Yaml::Mapping(m)
}

const REPRESENTABLE: [&str; 7] =
    ["ss", "vmess", "vless", "trojan", "hysteria2", "http", "socks5"];

fn representable(node_type: &str) -> bool {
    REPRESENTABLE
        .iter()
        .any(|supported| supported.eq_ignore_ascii_case(node_type))
}

fn proxy_value(node: &ProxyNode) -> Yaml {
    let node_type = node.node_type.to_ascii_lowercase();
    let mut m = Mapping::new();
    m.insert(ys("name"), ys(node.name.clone()));
    m.insert(ys("type"), ys(node_type.clone()));
    m.insert(ys("server"), ys(node.server.clone()));
    m.insert(
        ys("port"),
        Yaml::Number(u64::from(node.port).into()),
    );

    match node_type.as_str() {
        "ss" => {
            put_opt(&mut m, "cipher", node.cipher.as_deref());
            put_opt(&mut m, "password", node.password.as_deref());
            put_udp(&mut m, node);
        }
        "vmess" => {
            put_opt(&mut m, "uuid", node.uuid.as_deref());
            m.insert(
                ys("alterId"),
                Yaml::Number(u64::from(node.alter_id.unwrap_or(0)).into()),
            );
            m.insert(
                ys("cipher"),
                ys(node.security.clone().unwrap_or_else(|| "auto".to_string())),
            );
            put_tls(&mut m, node);
            put_transport(&mut m, node);
            put_udp(&mut m, node);
        }
        "vless" => {
            put_opt(&mut m, "uuid", node.uuid.as_deref());
            put_opt(&mut m, "flow", node.flow.as_deref());
            m.insert(
                ys("encryption"),
                ys(node.security.clone().unwrap_or_else(|| "none".to_string())),
            );
            put_tls(&mut m, node);
            put_reality_tls(&mut m, node);
            if let Some(reality) = &node.reality {
                let mut r = Mapping::new();
                put_opt(&mut r, "public-key", reality.public_key.as_deref());
                put_opt(&mut r, "short-id", reality.short_id.as_deref());
                put_opt(&mut r, "spider-x", reality.spider_x.as_deref());
                m.insert(ys("reality-opts"), Yaml::Mapping(r));
            }
            put_transport(&mut m, node);
            put_udp(&mut m, node);
        }
        "trojan" => {
            put_opt(&mut m, "password", node.password.as_deref());
            put_opt(&mut m, "sni", node.sni.as_deref());
            put_skip_cert_verify(&mut m, node);
            m.insert(ys("tls"), Yaml::Bool(true));
            put_udp(&mut m, node);
        }
        "hysteria2" => {
            put_opt(&mut m, "password", node.password.as_deref());
            put_opt(&mut m, "sni", node.sni.as_deref());
            put_skip_cert_verify(&mut m, node);
            put_opt(&mut m, "obfs", node.obfs.as_deref());
            put_opt(&mut m, "obfs-password", node.obfs_password.as_deref());
            m.insert(ys("udp"), Yaml::Bool(true));
        }
        "http" => {
            put_tls(&mut m, node);
            put_udp(&mut m, node);
        }
        "socks5" => {
            put_tls(&mut m, node);
            put_udp(&mut m, node);
        }
        _ => {}
    }
    Yaml::Mapping(m)
}

/// Emit the Clash `udp:` flag for TCP-carried protocols; absent means enabled because our model historically dropped the field and real subscriptions overwhelmingly set `udp: true`, while an explicit `false` is respected.
fn put_udp(m: &mut Mapping, node: &ProxyNode) {
    m.insert(ys("udp"), Yaml::Bool(node.udp.unwrap_or(true)));
}

fn put_tls(m: &mut Mapping, node: &ProxyNode) {
    if node.tls {
        m.insert(ys("tls"), Yaml::Bool(true));
    }
    put_opt(m, "servername", node.sni.as_deref());
    put_opt(m, "client-fingerprint", node.fingerprint.as_deref());
    put_skip_cert_verify(m, node);
    if !node.alpn.is_empty() {
        m.insert(
            ys("alpn"),
            Yaml::Sequence(node.alpn.iter().map(|a| ys(a.clone())).collect()),
        );
    }
}

/// meow hard-errors on a REALITY node without `tls: true` and a `client-fingerprint`; mihomo infers both, so default them here.
fn put_reality_tls(m: &mut Mapping, node: &ProxyNode) {
    if node.reality.is_some() {
        m.insert(ys("tls"), Yaml::Bool(true));
        let fingerprint = node
            .fingerprint
            .as_deref()
            .filter(|value| !value.is_empty())
            .unwrap_or("chrome");
        m.insert(ys("client-fingerprint"), ys(fingerprint));
    }
}

fn put_skip_cert_verify(m: &mut Mapping, node: &ProxyNode) {
    if let Some(skip) = node.skip_cert_verify {
        m.insert(ys("skip-cert-verify"), Yaml::Bool(skip));
    }
}

fn put_transport(m: &mut Mapping, node: &ProxyNode) {
    if let Some(network) = &node.network {
        m.insert(ys("network"), ys(network.clone()));
    }
    if let Some(ws) = &node.ws {
        let mut w = Mapping::new();
        if let Some(path) = &ws.path {
            w.insert(ys("path"), ys(path.clone()));
        }
        if let Some(host) = &ws.host {
            let mut headers = Mapping::new();
            headers.insert(ys("Host"), ys(host.clone()));
            w.insert(ys("headers"), Yaml::Mapping(headers));
        }
        m.insert(ys("ws-opts"), Yaml::Mapping(w));
    }
    if let Some(grpc) = &node.grpc {
        let mut g = Mapping::new();
        if let Some(service) = &grpc.service_name {
            g.insert(ys("grpc-service-name"), ys(service.clone()));
        }
        m.insert(ys("grpc-opts"), Yaml::Mapping(g));
    }
}

fn put_opt(m: &mut Mapping, key: &str, value: Option<&str>) {
    if let Some(value) = value.filter(|v| !v.is_empty()) {
        m.insert(ys(key), ys(value));
    }
}

fn group_values(profile: &crate::subscription::ImportedProfile) -> Vec<Yaml> {
    let node_names: Vec<String> = profile.nodes.iter().map(|n| n.name.clone()).collect();
    let mut groups: Vec<Yaml> = profile.groups.iter().map(group_value).collect();

    if !profile.groups.iter().any(|g| g.name == "PROXY") {
        groups.push(group_value(&ProxyGroup {
            name: "PROXY".to_string(),
            group_type: "select".to_string(),
            members: node_names,
        }));
    }
    groups
}

fn group_value(group: &ProxyGroup) -> Yaml {
    let mut m = Mapping::new();
    m.insert(ys("name"), ys(group.name.clone()));
    m.insert(ys("type"), ys(group.group_type.to_ascii_lowercase()));
    m.insert(
        ys("proxies"),
        Yaml::Sequence(group.members.iter().map(|member| ys(member.clone())).collect()),
    );
    Yaml::Mapping(m)
}

fn parse_raw(yaml: &str) -> Result<RawConfig, ModuleError> {
    let mut value: Yaml = serde_yaml::from_str(yaml)
        .map_err(|e| ModuleError::internal(format!("generated config parse: {e}")))?;
    value
        .apply_merge()
        .map_err(|e| ModuleError::internal(format!("generated config merge: {e}")))?;
    serde_yaml::from_value(value)
        .map_err(|e| ModuleError::internal(format!("generated config decode: {e}")))
}

fn sha256_hex(input: &str) -> String {
    use sha2::{Digest, Sha256};
    let mut hasher = Sha256::new();
    hasher.update(input.as_bytes());
    hex::encode(hasher.finalize())
}

/// Build meow's `name -> Arc<dyn Proxy>` registry from the generated raw config.
pub(crate) fn build_registry(
    raw: &RawConfig,
    store: Option<&Arc<SelectorStore>>,
) -> (ProxyMap, Vec<ConfigWarning>) {
    let mut warnings = Vec::new();
    let mut proxies = ProxyMap::new();
    proxies.insert(
        SmolStr::new_static("DIRECT"),
        Arc::new(WrappedProxy::new(Box::new(DirectAdapter::new()))),
    );
    proxies.insert(
        SmolStr::new_static("REJECT"),
        Arc::new(WrappedProxy::new(Box::new(RejectAdapter::new(false)))),
    );
    proxies.insert(
        SmolStr::new_static("REJECT-DROP"),
        Arc::new(WrappedProxy::new(Box::new(RejectAdapter::new(true)))),
    );

    let ipv6 = raw.ipv6.unwrap_or(true);
    // The generated template never emits `dialer-proxy`; a direct dialer is the
    // only backend leaf nodes need for the parser's dialer seam.
    let direct_dialer: Arc<dyn TcpDialer> = Arc::new(DirectDialer);
    // meow-config 0.31 wires persistent selector state through a SelectorWriter.
    let writer = store.map(|s| SelectorWriter::standalone(Arc::clone(s)));
    let mut static_names: HashSet<SmolStr> = HashSet::new();
    for raw_proxy in raw.proxies.as_deref().unwrap_or(&[]) {
        let name = raw_proxy
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or("?")
            .to_string();
        match parse_proxy_provider_node(raw_proxy, ipv6, false, &direct_dialer) {
            Ok(proxy) => {
                static_names.insert(SmolStr::from(name.as_str()));
                proxies.insert(SmolStr::from(name.as_str()), proxy);
            }
            Err(e) => warnings.push(ConfigWarning::node(
                &name,
                format!("node '{name}' was not built: {e}"),
            )),
        }
    }

    let mut include_all: Vec<(SmolStr, Arc<dyn Proxy>)> = static_names
        .iter()
        .filter_map(|name| proxies.get(name.as_str()).map(|p| (name.clone(), Arc::clone(p))))
        .collect();
    include_all.sort_by(|(left, _), (right, _)| left.cmp(right));
    let include_all: Vec<Arc<dyn Proxy>> =
        include_all.into_iter().map(|(_, proxy)| proxy).collect();

    let raw_groups = raw.proxy_groups.as_deref().unwrap_or(&[]);
    let declared: HashSet<String> = raw_groups.iter().map(|g| g.name.clone()).collect();
    let mut built: HashSet<String> = HashSet::new();
    let empty_providers: HashMap<String, Arc<meow_config::proxy_provider::ProxyProvider>> =
        HashMap::new();
    let mut remaining: Vec<&RawProxyGroup> = raw_groups.iter().collect();
    let mut passes = remaining.len() + 1;

    while !remaining.is_empty() && passes > 0 {
        passes -= 1;
        let mut still: Vec<&RawProxyGroup> = Vec::new();
        let mut progress = false;
        for group in &remaining {
            if has_unresolved_dependency(group, &declared, &built) {
                still.push(*group);
                continue;
            }
            match parse_proxy_group_lenient_with_store(
                group,
                &proxies,
                &include_all,
                &empty_providers,
                writer.as_ref(),
            ) {
                Ok(value) => {
                    let name = value.name().to_string();
                    built.insert(name.clone());
                    proxies.insert(SmolStr::from(name.as_str()), value);
                    progress = true;
                }
                Err(e) => {
                    warnings.push(ConfigWarning::group(
                        &group.name,
                        format!("group '{}' was not built: {e}", group.name),
                    ));
                    still.push(*group);
                }
            }
        }
        if !progress {
            break;
        }
        remaining = still;
    }

    // 恢复轮：上面按依赖短路 defer 的分组，若其依赖最终无法构建，会一直停留在
    // remaining 里被静默丢弃。这里按「声明依赖」的拓扑序逐组 lenient 重试，使引用某个
    // 可构建 defer 组的分组能把它纳入成员，一个坏组不再级联拖垮整条链；环依赖时没有拓扑
    // 序，退化为有界重试。已构建的分组绝不重写。
    let mut leftover: Vec<&RawProxyGroup> = remaining.clone();
    let mut guard = remaining.len() + 1;
    while !leftover.is_empty() && guard > 0 {
        guard -= 1;
        let ordered = dependency_order(&leftover, &declared);
        let mut still: Vec<(&RawProxyGroup, String)> = Vec::new();
        let mut progress = false;
        for group in ordered {
            if proxies.contains_key(group.name.as_str()) {
                continue;
            }
            match parse_proxy_group_lenient_with_store(
                group,
                &proxies,
                &include_all,
                &empty_providers,
                writer.as_ref(),
            ) {
                Ok(value) => {
                    let name = value.name().to_string();
                    proxies.insert(SmolStr::from(name.as_str()), value);
                    progress = true;
                }
                Err(e) => still.push((group, e.to_string())),
            }
        }
        if !progress {
            for (group, error) in &still {
                warnings.push(ConfigWarning::group(
                    &group.name,
                    format!("group '{}' was not built: {error}", group.name),
                ));
            }
            break;
        }
        leftover = still.into_iter().map(|(group, _)| group).collect();
    }

    if !proxies.contains_key("GLOBAL") {
        let mut names: Vec<String> = proxies.keys().map(ToString::to_string).collect();
        names.sort();
        let global = RawProxyGroup {
            name: "GLOBAL".to_string(),
            group_type: "select".to_string(),
            proxies: Some(names),
            ..Default::default()
        };
        if let Ok(value) = parse_proxy_group_lenient_with_store(
            &global,
            &proxies,
            &include_all,
            &empty_providers,
            writer.as_ref(),
        ) {
            proxies.insert(SmolStr::new_static("GLOBAL"), value);
        }
    }

    (proxies, warnings)
}

fn has_unresolved_dependency(
    group: &RawProxyGroup,
    declared: &HashSet<String>,
    built: &HashSet<String>,
) -> bool {
    group
        .proxies
        .as_deref()
        .unwrap_or(&[])
        .iter()
        .any(|member| declared.contains(member) && !built.contains(member))
}

/// Order `groups` so that a group referencing another declared group comes after it.
/// Only dependencies among `groups` impose an order; a cycle leaves the blocked
/// groups appended in their original order, which the bounded retry then resolves.
fn dependency_order<'a>(
    groups: &[&'a RawProxyGroup],
    declared: &HashSet<String>,
) -> Vec<&'a RawProxyGroup> {
    let index: HashMap<&str, usize> = groups
        .iter()
        .enumerate()
        .map(|(i, group)| (group.name.as_str(), i))
        .collect();
    let mut indegree: Vec<usize> = vec![0; groups.len()];
    let mut dependents: Vec<Vec<usize>> = vec![Vec::new(); groups.len()];
    for (i, group) in groups.iter().enumerate() {
        let mut seen: HashSet<usize> = HashSet::new();
        for member in group.proxies.as_deref().unwrap_or(&[]) {
            if !declared.contains(member) {
                continue;
            }
            if let Some(&dep) = index.get(member.as_str()) {
                if dep != i && seen.insert(dep) {
                    indegree[i] += 1;
                    dependents[dep].push(i);
                }
            }
        }
    }

    let mut queue: VecDeque<usize> = indegree
        .iter()
        .enumerate()
        .filter(|(_, degree)| **degree == 0)
        .map(|(i, _)| i)
        .collect();
    let mut ordered: Vec<usize> = Vec::with_capacity(groups.len());
    while let Some(i) = queue.pop_front() {
        ordered.push(i);
        for &next in &dependents[i] {
            indegree[next] -= 1;
            if indegree[next] == 0 {
                queue.push_back(next);
            }
        }
    }
    if ordered.len() < groups.len() {
        let placed: HashSet<usize> = ordered.iter().copied().collect();
        for i in 0..groups.len() {
            if !placed.contains(&i) {
                ordered.push(i);
            }
        }
    }
    ordered.into_iter().map(|i| groups[i]).collect()
}

fn ys(value: impl Into<String>) -> Yaml {
    Yaml::String(value.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::subscription::{ImportSource, ImportedProfile, NodeSource};

    use crate::TEST_SERIAL as SERIAL;

    fn node(name: &str, node_type: &str, server: &str, port: u16, index: usize) -> ProxyNode {
        ProxyNode {
            name: name.to_string(),
            node_type: node_type.to_string(),
            server: server.to_string(),
            port,
            cipher: None,
            password: None,
            uuid: None,
            alter_id: None,
            security: None,
            flow: None,
            network: None,
            tls: false,
            sni: None,
            skip_cert_verify: None,
            alpn: Vec::new(),
            fingerprint: None,
            reality: None,
            ws: None,
            grpc: None,
            obfs: None,
            obfs_password: None,
            udp: None,
            groups: Vec::new(),
            source: NodeSource {
                format: "clash".to_string(),
                origin: "text".to_string(),
                index,
            },
        }
    }

    fn trojan(name: &str, server: &str, port: u16, index: usize) -> ProxyNode {
        ProxyNode {
            password: Some("secret".to_string()),
            tls: true,
            sni: Some("example.com".to_string()),
            skip_cert_verify: Some(true),
            ..node(name, "trojan", server, port, index)
        }
    }

    fn vless(name: &str, server: &str, port: u16, index: usize) -> ProxyNode {
        ProxyNode {
            uuid: Some("11111111-2222-3333-4444-555555555555".to_string()),
            security: Some("none".to_string()),
            tls: true,
            sni: Some("example.com".to_string()),
            network: Some("ws".to_string()),
            ws: Some(crate::subscription::WsParams {
                path: Some("/ws".to_string()),
                host: Some("example.com".to_string()),
            }),
            ..node(name, "vless", server, port, index)
        }
    }

    fn hysteria2(name: &str, server: &str, port: u16, index: usize) -> ProxyNode {
        ProxyNode {
            password: Some("secret".to_string()),
            tls: true,
            sni: Some("example.com".to_string()),
            skip_cert_verify: Some(true),
            ..node(name, "hysteria2", server, port, index)
        }
    }

    fn stored(nodes: Vec<ProxyNode>, groups: Vec<ProxyGroup>) -> StoredProfile {
        stored_with_rules(nodes, groups, Vec::new())
    }

    fn stored_with_rules(
        nodes: Vec<ProxyNode>,
        groups: Vec<ProxyGroup>,
        rules: Vec<String>,
    ) -> StoredProfile {
        let names: Vec<String> = nodes.iter().map(|n| n.name.clone()).collect();
        let groups = if groups.is_empty() {
            vec![ProxyGroup {
                name: "PROXY".to_string(),
                group_type: "select".to_string(),
                members: names,
            }]
        } else {
            groups
        };
        StoredProfile {
            schema_version: crate::profile::SCHEMA_VERSION,
            id: "p1".to_string(),
            revision: 1,
            created_at_ms: 0,
            updated_at_ms: 0,
            refresh: None,
            app_backup: None,
            profile: ImportedProfile {
                name: "Fixture".to_string(),
                format: "clash".to_string(),
                node_count: nodes.len(),
                nodes,
                groups,
                has_proxy_groups: true,
                rules,
                ipv6: None,
                userinfo: None,
                source: ImportSource::default(),
                warnings: Vec::new(),
            },
        }
    }

    fn render(record: &StoredProfile, req: &GenerateRequest) -> GeneratedConfig {
        generate_record(record, req).expect("generation should succeed")
    }

    #[test]
    fn generated_config_has_required_keys_and_no_controller() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(
            vec![
                trojan("t1", "192.0.2.10", 443, 0),
                vless("v1", "192.0.2.11", 8443, 1),
            ],
            Vec::new(),
        );
        let generated = render(&record, &GenerateRequest::default());
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();

        for key in ["proxies", "proxy-groups", "rules", "dns", "tun"] {
            assert!(value.get(key).is_some(), "missing key `{key}`");
        }
        assert_eq!(value["tun"]["enable"], Yaml::Bool(true));
        assert_eq!(value["tun"]["stack"], Yaml::String("gvisor".to_string()));
        assert_eq!(value["tun"]["mtu"].as_u64(), Some(1500));
        assert!(
            value.get("external-controller").is_none(),
            "control port must never be emitted"
        );
        assert!(value.get("secret").is_none(), "secret must never be emitted");
        assert!(
            value.get("proxy-providers").is_none(),
            "the template is ours; no provider passthrough"
        );
        assert!(
            value["tun"].get("file-descriptor").is_none(),
            "meow RawTun has no file-descriptor field"
        );
        assert!(generated.raw.external_controller.is_none());
        assert!(generated.raw.secret.is_none());
        assert!(generated.raw.proxy_providers.is_none());

        let proxies = value["proxies"].as_sequence().unwrap();
        assert_eq!(proxies.len(), 2);
        let types: Vec<&str> = proxies
            .iter()
            .map(|p| p["type"].as_str().unwrap())
            .collect();
        assert_eq!(types, vec!["trojan", "vless"]);
        assert!(generated.warnings.is_empty(), "{:?}", generated.warnings);
        assert!(!generated.hash.is_empty());
        assert!(crate::rules::current_lines().is_empty());
    }

    #[test]
    fn dns_overlay_is_rendered_but_tun_overlay_has_no_fd() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(vec![trojan("t1", "192.0.2.10", 443, 0)], Vec::new());
        let req = GenerateRequest {
            stack: Some("mixed".to_string()),
            mtu: Some(1400),
            dns: Some(serde_json::json!({"mode": "redir-host"})),
            rules: Some(vec!["DOMAIN,example.com,PROXY".to_string()]),
            ..GenerateRequest::default()
        };
        let generated = render(&record, &req);
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();
        assert_eq!(value["dns"]["enhanced-mode"], Yaml::String("redir-host".to_string()));
        assert_eq!(value["tun"]["stack"], Yaml::String("mixed".to_string()));
        assert_eq!(value["tun"]["mtu"].as_u64(), Some(1400));
        assert_eq!(
            rule_lines(&value),
            with_cn_block(&["DOMAIN,example.com,PROXY"], &["MATCH,PROXY"]),
            "the CN block is appended before the terminal MATCH,PROXY"
        );
    }

    fn rule_lines(value: &Yaml) -> Vec<String> {
        value["rules"]
            .as_sequence()
            .unwrap()
            .iter()
            .map(|r| r.as_str().unwrap().to_string())
            .collect()
    }

    fn cn_block() -> Vec<String> {
        CN_DIRECT_RULES.iter().map(|rule| rule.to_string()).collect()
    }

    fn with_cn_block(prefix: &[&str], terminal: &[&str]) -> Vec<String> {
        let mut expected: Vec<String> = prefix.iter().map(|s| s.to_string()).collect();
        expected.extend(cn_block());
        expected.extend(terminal.iter().map(|s| s.to_string()));
        expected
    }

    #[test]
    fn profile_rules_are_emitted_verbatim_with_their_terminal() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored_with_rules(
            vec![trojan("t1", "192.0.2.10", 443, 0)],
            Vec::new(),
            vec![
                "DOMAIN-SUFFIX,example.com,PROXY".to_string(),
                "GEOIP,LAN,DIRECT".to_string(),
                "GEOSITE,cn,DIRECT".to_string(),
                "MATCH,PROXY".to_string(),
            ],
        );
        let generated = render(&record, &GenerateRequest::default());
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();
        assert_eq!(
            rule_lines(&value),
            vec![
                "DOMAIN-SUFFIX,example.com,PROXY",
                "GEOIP,LAN,DIRECT",
                "GEOSITE,cn,DIRECT",
                "MATCH,PROXY",
            ],
            "a profile rule set already carrying a CN signal is left untouched"
        );
    }

    #[test]
    fn profile_without_rules_but_nodes_terminates_in_proxy_not_direct() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(vec![trojan("t1", "192.0.2.10", 443, 0)], Vec::new());
        let generated = render(&record, &GenerateRequest::default());
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();
        assert_eq!(
            rule_lines(&value),
            with_cn_block(&[], &["MATCH,PROXY"]),
            "a rule-less profile with nodes gains the authored CN block, then MATCH,PROXY"
        );
        assert!(
            !generated.yaml.contains("MATCH,DIRECT"),
            "a profile with nodes must never silently go direct:\n{}",
            generated.yaml
        );
    }

    #[test]
    fn profile_without_nodes_or_rules_terminates_in_direct() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(Vec::new(), Vec::new());
        let generated = render(&record, &GenerateRequest::default());
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();
        assert_eq!(rule_lines(&value), vec!["MATCH,DIRECT"]);
    }

    #[test]
    fn explicit_overlay_wins_over_profile_rules_and_gains_a_terminal() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored_with_rules(
            vec![trojan("t1", "192.0.2.10", 443, 0)],
            Vec::new(),
            vec![
                "DOMAIN-SUFFIX,profile.example,PROXY".to_string(),
                "MATCH,PROXY".to_string(),
            ],
        );
        let req = GenerateRequest {
            rules: Some(vec!["DOMAIN,overlay.example,PROXY".to_string()]),
            ..GenerateRequest::default()
        };
        let generated = render(&record, &req);
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();
        assert_eq!(
            rule_lines(&value),
            with_cn_block(&["DOMAIN,overlay.example,PROXY"], &["MATCH,PROXY"]),
            "the explicit overlay replaces the profile rules, then the CN block and terminal are added"
        );
    }

    #[test]
    fn cn_signal_in_rules_suppresses_the_authored_block() {
        for rules in [
            vec!["GEOIP,CN,DIRECT".to_string(), "MATCH,PROXY".to_string()],
            vec!["SRC-GEOIP,CN,DIRECT".to_string(), "MATCH,PROXY".to_string()],
            vec!["GEOSITE,cn,DIRECT".to_string(), "MATCH,PROXY".to_string()],
            vec!["GEOSITE,cn@ads,DIRECT".to_string(), "MATCH,PROXY".to_string()],
        ] {
            assert_eq!(
                resolve_rules(Some(&rules), &[], true),
                rules,
                "a rule set already routing CN direct must never gain the authored block"
            );
        }
    }

    #[test]
    fn no_nodes_never_injects_the_authored_block() {
        assert_eq!(
            resolve_rules(Some(&Vec::new()), &[], false),
            vec!["MATCH,DIRECT".to_string()],
            "without nodes the resolved set is fully direct and untouched"
        );
        let rules = vec![
            "DOMAIN-SUFFIX,example.com,PROXY".to_string(),
            "MATCH,DIRECT".to_string(),
        ];
        assert_eq!(resolve_rules(Some(&rules), &[], false), rules);
    }

    #[test]
    fn cn_block_is_inserted_immediately_before_an_existing_terminal() {
        let rules = vec![
            "DOMAIN-SUFFIX,example.com,PROXY".to_string(),
            "FINAL,DIRECT".to_string(),
        ];
        assert_eq!(
            resolve_rules(Some(&rules), &[], true),
            with_cn_block(&["DOMAIN-SUFFIX,example.com,PROXY"], &["FINAL,DIRECT"]),
            "the block lands before the terminal, which stays the last rule"
        );
    }

    #[test]
    fn authored_cn_block_is_exact_and_excludes_the_fake_ip_pool() {
        assert_eq!(
            CN_DIRECT_RULES,
            [
                "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
                "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
                "IP-CIDR,169.254.0.0/16,DIRECT,no-resolve",
                "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
                "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
                "IP-CIDR,100.64.0.0/10,DIRECT,no-resolve",
                "IP-CIDR,224.0.0.0/4,DIRECT,no-resolve",
                "IP-CIDR,255.255.255.255/32,DIRECT,no-resolve",
                "IP-CIDR6,::1/128,DIRECT,no-resolve",
                "IP-CIDR6,fc00::/7,DIRECT,no-resolve",
                "IP-CIDR6,fe80::/10,DIRECT,no-resolve",
                "GEOSITE,cn,DIRECT",
                "GEOIP,CN,DIRECT",
            ]
        );
        assert!(
            !CN_DIRECT_RULES
                .iter()
                .any(|rule| rule.contains("198.18.0.0")),
            "198.18.0.0/15 is the fake-IP pool and must never be a destination rule"
        );
    }

    #[test]
    fn mtu_below_minimum_is_rejected() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(vec![trojan("t1", "192.0.2.10", 443, 0)], Vec::new());
        let err = generate_record(
            &record,
            &GenerateRequest {
                mtu: Some(500),
                ..GenerateRequest::default()
            },
        )
        .unwrap_err();
        assert_eq!(err.code, ERR_CONFIG_INVALID);
        assert_eq!(err.status, StatusCode::InvalidArgument);
    }

    #[test]
    fn build_registry_wires_leaves_groups_and_builtins() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(
            vec![
                trojan("t1", "192.0.2.10", 443, 0),
                vless("v1", "192.0.2.11", 8443, 1),
            ],
            vec![
                ProxyGroup {
                    name: "AUTO".to_string(),
                    group_type: "select".to_string(),
                    members: vec!["t1".to_string(), "v1".to_string()],
                },
                ProxyGroup {
                    name: "PROXY".to_string(),
                    group_type: "select".to_string(),
                    members: vec!["AUTO".to_string(), "t1".to_string()],
                },
            ],
        );
        let generated = render(&record, &GenerateRequest::default());
        let (map, warnings) = build_registry(&generated.raw, None);

        assert!(warnings.is_empty(), "{warnings:?}");
        for name in ["DIRECT", "REJECT", "REJECT-DROP", "t1", "v1", "AUTO", "PROXY", "GLOBAL"] {
            assert!(map.contains_key(name), "registry missing `{name}`");
        }
        let proxy = map.get("PROXY").unwrap();
        assert_eq!(proxy.name(), "PROXY");
        assert_eq!(proxy.current().as_deref(), Some("AUTO"));
        assert_eq!(
            map.get("AUTO").unwrap().current().as_deref(),
            Some("t1")
        );
    }

    #[test]
    fn unsupported_node_is_warned_and_skipped_without_aborting() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(
            vec![
                trojan("t1", "192.0.2.10", 443, 0),
                node("s1", "snell", "192.0.2.12", 443, 1),
            ],
            Vec::new(),
        );
        let generated = render(&record, &GenerateRequest::default());
        assert!(
            generated
                .warnings
                .iter()
                .any(|w| w.node.as_deref() == Some("s1")),
            "snell must be warned about: {:?}",
            generated.warnings
        );
        let (map, warnings) = build_registry(&generated.raw, None);
        assert!(map.contains_key("t1"), "valid node still builds");
        assert!(map.contains_key("DIRECT"), "fallback survives");
        assert!(
            warnings.iter().any(|w| w.node.as_deref() == Some("s1")),
            "registry must report the skipped node: {warnings:?}"
        );
    }

    #[test]
    fn group_with_reference_to_skipped_node_still_builds() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(
            vec![
                trojan("t1", "192.0.2.10", 443, 0),
                node("s1", "snell", "192.0.2.12", 443, 1),
            ],
            Vec::new(),
        );
        let generated = render(&record, &GenerateRequest::default());
        let (map, _warnings) = build_registry(&generated.raw, None);
        let proxy = map.get("PROXY").expect("PROXY group must still build");
        assert!(proxy.current().is_some());
    }

    #[test]
    fn dependent_group_builds_despite_a_broken_dependency_group() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        // `坏组` references only an unknown node, so it can never build. `节点选择`
        // references both a valid node and `坏组`; its own node member is resolvable,
        // so it must still build (previously it was silently cascade-dropped and only
        // surfaced as `group not found` on node.select / node.delay_test).
        let record = stored(
            vec![
                trojan("t1", "192.0.2.10", 443, 0),
                trojan("t2", "192.0.2.11", 443, 1),
            ],
            vec![
                ProxyGroup {
                    name: "坏组".to_string(),
                    group_type: "select".to_string(),
                    members: vec!["ghost".to_string()],
                },
                ProxyGroup {
                    name: "节点选择".to_string(),
                    group_type: "select".to_string(),
                    members: vec!["t1".to_string(), "坏组".to_string()],
                },
                ProxyGroup {
                    name: "控制组".to_string(),
                    group_type: "select".to_string(),
                    members: vec!["t1".to_string(), "t2".to_string()],
                },
            ],
        );
        let generated = render(&record, &GenerateRequest::default());
        let (map, warnings) = build_registry(&generated.raw, None);

        assert!(
            map.contains_key("节点选择"),
            "group with a valid node member must build even if a referenced group failed: {warnings:?}"
        );
        assert_eq!(
            map.get("节点选择").unwrap().members(),
            Some(vec!["t1".to_string()]),
            "the unbuildable group member is skipped; the node member survives"
        );
        assert!(map.contains_key("控制组"), "control group builds: {warnings:?}");
        assert_eq!(
            map.get("控制组").unwrap().members(),
            Some(vec!["t1".to_string(), "t2".to_string()]),
            "a group whose members are all valid nodes is untouched by recovery"
        );
        assert!(!map.contains_key("坏组"), "the empty group is dropped");
        assert!(
            warnings.iter().any(|w| w.node.as_deref() == Some("坏组")),
            "the broken group is warned about: {warnings:?}"
        );
    }

    #[test]
    fn deferred_group_chain_builds_in_dependency_order() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        // Chain C (unbuildable) <- B <- A, declared leaf-last so `A` is recovered
        // before its dependency `B`. A single forward recovery pass emits `A` with
        // `B` already dropped, and a fixpoint that never rewrites a built group can
        // never repair it: the chain has to be resolved in dependency order.
        let record = stored(
            vec![
                trojan("t1", "192.0.2.10", 443, 0),
                trojan("t2", "192.0.2.11", 443, 1),
            ],
            vec![
                ProxyGroup {
                    name: "A".to_string(),
                    group_type: "select".to_string(),
                    members: vec!["t2".to_string(), "B".to_string()],
                },
                ProxyGroup {
                    name: "B".to_string(),
                    group_type: "select".to_string(),
                    members: vec!["t1".to_string(), "C".to_string()],
                },
                ProxyGroup {
                    name: "C".to_string(),
                    group_type: "select".to_string(),
                    members: vec!["ghost".to_string()],
                },
            ],
        );
        let generated = render(&record, &GenerateRequest::default());
        let (map, warnings) = build_registry(&generated.raw, None);

        assert!(map.contains_key("A"), "A must build: {warnings:?}");
        assert!(map.contains_key("B"), "B must build: {warnings:?}");
        assert!(!map.contains_key("C"), "the unbuildable leaf group is dropped");
        assert_eq!(
            map.get("B").unwrap().members(),
            Some(vec!["t1".to_string()]),
            "B keeps its node member and skips the unbuildable group"
        );
        assert_eq!(
            map.get("A").unwrap().members(),
            Some(vec!["t2".to_string(), "B".to_string()]),
            "A must be built after B so it includes B as a member"
        );
        assert!(
            warnings.iter().any(|w| w.node.as_deref() == Some("C")),
            "the broken group is warned about: {warnings:?}"
        );
    }

    #[test]
    fn hysteria2_node_is_built_into_the_registry() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(vec![hysteria2("h1", "192.0.2.12", 443, 0)], Vec::new());
        let generated = render(&record, &GenerateRequest::default());
        assert!(
            !generated
                .warnings
                .iter()
                .any(|w| w.node.as_deref() == Some("h1")),
            "hysteria2 must no longer be reported unsupported: {:?}",
            generated.warnings
        );
        let (map, warnings) = build_registry(&generated.raw, None);
        assert!(
            map.contains_key("h1"),
            "hysteria2 node must build: {warnings:?}"
        );
        assert!(
            !warnings.iter().any(|w| w.node.as_deref() == Some("h1")),
            "hysteria2 node must not warn during registry build: {warnings:?}"
        );
        assert!(map.contains_key("PROXY"), "group over the hy2 node builds");
    }

    #[test]
    fn reality_vless_without_fingerprint_defaults_tls_and_chrome() {
        let mut n = vless("r1", "192.0.2.30", 443, 0);
        n.tls = false;
        n.fingerprint = None;
        n.reality = Some(crate::subscription::RealityParams {
            public_key: Some("PUBKEY".to_string()),
            short_id: Some("ab".to_string()),
            spider_x: None,
        });
        let value = proxy_value(&n);
        assert_eq!(value["tls"], Yaml::Bool(true), "REALITY forces tls:true");
        assert_eq!(
            value["client-fingerprint"],
            Yaml::String("chrome".to_string()),
            "REALITY defaults client-fingerprint to chrome"
        );
        assert!(value.get("reality-opts").is_some());
    }

    #[test]
    fn reality_vless_keeps_an_explicit_fingerprint() {
        let mut n = vless("r2", "192.0.2.31", 443, 0);
        n.fingerprint = Some("firefox".to_string());
        n.reality = Some(crate::subscription::RealityParams {
            public_key: Some("PUBKEY".to_string()),
            short_id: None,
            spider_x: None,
        });
        let value = proxy_value(&n);
        assert_eq!(value["tls"], Yaml::Bool(true));
        assert_eq!(
            value["client-fingerprint"],
            Yaml::String("firefox".to_string()),
            "an explicit fingerprint wins over the default"
        );
    }

    #[test]
    fn non_reality_vless_without_tls_is_unchanged() {
        let mut n = vless("p1", "192.0.2.32", 443, 0);
        n.tls = false;
        n.fingerprint = None;
        n.reality = None;
        let value = proxy_value(&n);
        assert!(value.get("tls").is_none(), "plain vless with tls:false still omits tls");
        assert!(
            value.get("client-fingerprint").is_none(),
            "no fingerprint is invented for a non-REALITY node"
        );
        assert!(value.get("reality-opts").is_none());
    }

    #[test]
    fn dns_value_emits_cn_reachable_primary_and_international_fallback() {
        let value = dns_value(&DnsConfig::default());
        let nameserver: Vec<&str> = value["nameserver"]
            .as_sequence()
            .unwrap()
            .iter()
            .map(|v| v.as_str().unwrap())
            .collect();
        assert_eq!(nameserver, vec!["223.5.5.5", "119.29.29.29"]);
        let fallback: Vec<&str> = value["fallback"]
            .as_sequence()
            .unwrap()
            .iter()
            .map(|v| v.as_str().unwrap())
            .collect();
        assert_eq!(fallback, vec!["1.1.1.1", "8.8.8.8"]);
    }

    #[test]
    fn tcp_protocols_emit_udp_true_by_default_and_respect_explicit_false() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let record = stored(
            vec![
                trojan("t1", "192.0.2.10", 443, 0),
                vless("v1", "192.0.2.11", 8443, 1),
                node("vm1", "vmess", "192.0.2.12", 443, 2),
                node("ss1", "ss", "192.0.2.13", 8388, 3),
                node("sk1", "socks5", "192.0.2.14", 1080, 4),
                node("ht1", "http", "192.0.2.15", 8080, 5),
                hysteria2("h1", "192.0.2.16", 443, 6),
            ],
            Vec::new(),
        );
        let generated = render(&record, &GenerateRequest::default());
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();
        let proxies = value["proxies"].as_sequence().unwrap();
        let udp_of = |name: &str| {
            proxies
                .iter()
                .find(|p| p["name"] == Yaml::String(name.to_string()))
                .map(|p| p["udp"].clone())
                .unwrap()
        };
        for name in ["t1", "v1", "vm1", "ss1", "sk1", "ht1", "h1"] {
            assert_eq!(udp_of(name), Yaml::Bool(true), "{name} must emit udp:true");
        }

        let mut disabled_trojan = trojan("t2", "192.0.2.20", 443, 0);
        disabled_trojan.udp = Some(false);
        let mut disabled_vless = vless("v2", "192.0.2.21", 8443, 1);
        disabled_vless.udp = Some(false);
        let record = stored(vec![disabled_trojan, disabled_vless], Vec::new());
        let generated = render(&record, &GenerateRequest::default());
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();
        let proxies = value["proxies"].as_sequence().unwrap();
        for name in ["t2", "v2"] {
            let proxy = proxies
                .iter()
                .find(|p| p["name"] == Yaml::String(name.to_string()))
                .unwrap();
            assert_eq!(
                proxy["udp"],
                Yaml::Bool(false),
                "{name} explicit udp:false must be respected"
            );
        }
    }

    fn tmp_dir(tag: &str) -> std::path::PathBuf {
        static SEQ: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let seq = SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("gstore-config-{tag}-{nanos}-{seq}"));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// Persist a one-node profile and return its auto-assigned id.
    fn persist_profile(store: &ProfileStore, node_name: &str) -> String {
        let record = stored(vec![trojan(node_name, "192.0.2.10", 443, 0)], Vec::new());
        let payload = serde_json::to_vec(&json!({ "profile": record.profile })).unwrap();
        store.create(&payload).unwrap().id
    }

    fn proxy_names(generated: &GeneratedConfig) -> Vec<String> {
        let value: Yaml = serde_yaml::from_str(&generated.yaml).unwrap();
        value["proxies"]
            .as_sequence()
            .unwrap()
            .iter()
            .filter_map(|p| p["name"].as_str().map(str::to_string))
            .collect()
    }

    /// The offline resolution (no explicit `profileId`) must follow the persisted
    /// active pointer, falling back to the first profile only when the pointer is
    /// absent or names a profile that no longer exists.
    #[test]
    fn offline_resolution_prefers_persisted_active_profile() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let dir = tmp_dir("active");
        let data_dir = dir.display().to_string();
        let store = ProfileStore::open(&data_dir).unwrap();
        let p1 = persist_profile(&store, "old");
        let p2 = persist_profile(&store, "new");
        assert_eq!(p1, "p1");
        assert_eq!(p2, "p2");

        let generated = try_generate(&data_dir, &data_dir, &GenerateRequest::default())
            .unwrap()
            .unwrap();
        assert_eq!(generated.profile_id.as_deref(), Some("p1"));
        assert_eq!(proxy_names(&generated), vec!["old"]);

        store.write_active_profile_id("p2");
        let generated = try_generate(&data_dir, &data_dir, &GenerateRequest::default())
            .unwrap()
            .unwrap();
        assert_eq!(generated.profile_id.as_deref(), Some("p2"));
        assert_eq!(proxy_names(&generated), vec!["new"]);

        store.write_active_profile_id("p999");
        let generated = try_generate(&data_dir, &data_dir, &GenerateRequest::default())
            .unwrap()
            .unwrap();
        assert_eq!(
            generated.profile_id.as_deref(),
            Some("p1"),
            "a dangling pointer must fall back to the first profile"
        );
        assert_eq!(proxy_names(&generated), vec!["old"]);
    }

    /// An explicit `profileId` is recorded, so a later default generation (the
    /// offline paths) resolves the same profile.
    #[test]
    fn explicit_generation_persists_active_profile_for_offline_resolution() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let dir = tmp_dir("explicit");
        let data_dir = dir.display().to_string();
        let store = ProfileStore::open(&data_dir).unwrap();
        let _p1 = persist_profile(&store, "old");
        let p2 = persist_profile(&store, "new");

        let req = GenerateRequest {
            profile_id: Some(p2.clone()),
            ..GenerateRequest::default()
        };
        let generated = try_generate(&data_dir, &data_dir, &req).unwrap().unwrap();
        assert_eq!(generated.profile_id.as_deref(), Some("p2"));

        let generated = try_generate(&data_dir, &data_dir, &GenerateRequest::default())
            .unwrap()
            .unwrap();
        assert_eq!(generated.profile_id.as_deref(), Some("p2"));
        assert_eq!(proxy_names(&generated), vec!["new"]);
    }

    /// The generated-config cache must be reused for identical requests and
    /// invalidated as soon as the profile store writes (update/delete etc.).
    #[test]
    fn generation_cache_reuses_and_invalidates_on_profile_writes() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let dir = tmp_dir("cache-invalidate");
        let data_dir = dir.display().to_string();
        let store = ProfileStore::open(&data_dir).unwrap();
        let id = persist_profile(&store, "old");

        let first = try_generate(&data_dir, &data_dir, &GenerateRequest::default())
            .unwrap()
            .unwrap();
        assert_eq!(proxy_names(&first), vec!["old"]);
        let second = try_generate(&data_dir, &data_dir, &GenerateRequest::default())
            .unwrap()
            .unwrap();
        assert_eq!(proxy_names(&second), vec!["old"]);
        assert_eq!(second.hash, first.hash, "identical request keeps the same config");

        let replacement = stored(vec![trojan("new", "192.0.2.11", 443, 0)], Vec::new());
        let update = serde_json::to_vec(&json!({
            "id": id,
            "profile": replacement.profile,
        }))
        .unwrap();
        store.update(&update).unwrap();
        let third = try_generate(&data_dir, &data_dir, &GenerateRequest::default())
            .unwrap()
            .unwrap();
        assert_eq!(
            proxy_names(&third),
            vec!["new"],
            "profile update must invalidate the cached config"
        );

        // Different request overlays must not collide in the cache.
        let overlay = GenerateRequest {
            stack: Some("mixed".to_string()),
            mtu: Some(1400),
            ..GenerateRequest::default()
        };
        let custom = try_generate(&data_dir, &data_dir, &overlay).unwrap().unwrap();
        assert_eq!(custom.stack, "mixed");
        assert_eq!(custom.mtu, 1400);
        let default_again = try_generate(&data_dir, &data_dir, &GenerateRequest::default())
            .unwrap()
            .unwrap();
        assert_eq!(default_again.stack, DEFAULT_STACK);
        assert_eq!(default_again.mtu, DEFAULT_MTU);

        let delete = serde_json::to_vec(&json!({"id": id})).unwrap();
        store.delete(&delete).unwrap();
        assert!(
            try_generate(&data_dir, &data_dir, &GenerateRequest::default())
                .unwrap()
                .is_none(),
            "deleting the profile must invalidate the cached config"
        );
    }

    /// The bounded config cache stores and retrieves clones by its full key.
    #[test]
    fn generation_cache_round_trips_keyed_entries() {
        let _g = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        let record = stored(vec![trojan("cached", "192.0.2.10", 443, 0)], Vec::new());
        let generated = render(&record, &GenerateRequest::default());
        let key = ConfigCacheKey {
            data_dir: "/tmp/cache-key-test".to_string(),
            profile_id: Some("p1".to_string()),
            generation: u64::MAX - 7,
            stack: None,
            mtu: None,
            dns_overlay: None,
            rules_overlay: None,
            dns_state: "test-dns".to_string(),
            rules_state: "test-rules".to_string(),
        };
        assert!(config_cache_get(&key).is_none());
        config_cache_put(key.clone(), &generated);
        let hit = config_cache_get(&key).expect("cached entry must be retrievable");
        assert_eq!(hit.hash, generated.hash);
        assert_eq!(hit.yaml, generated.yaml);
    }
}
