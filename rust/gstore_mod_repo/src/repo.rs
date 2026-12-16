// F-Droid 仓库管理器实现
use rusqlite::{Connection, Result as SqliteResult, ToSql};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use crate::models::*;

// 调试打印宏
macro_rules! debug_print {
    ($($arg:tt)*) => {
        #[cfg(target_os = "android")]
        log::info!($($arg)*);

        #[cfg(not(target_os = "android"))]
        println!($($arg)*);
    };
}

/// 读取可选取消标志（None 表示不可取消）
/// 增量合并的基线体积上限：合并是内存操作（全量下载同样是），基线过大就不折腾
const MAX_INCREMENTAL_BASELINE_BYTES: usize = 32 * 1024 * 1024;

/// 增量更新结果
enum IncrementalOutcome {
    /// 已把 diff 合并并落库
    Applied(IndexFetch),
    /// 本地索引已是最新（无需下载）：保留现有 repo_meta
    UpToDate {
        meta: RepoMeta,
        verified: bool,
        signature_verified: bool,
        fingerprint_matched: Option<bool>,
        resolved_url: String,
    },
    /// 需要回退全量下载（无基线 / 链不完整 / 校验失败 / 超体积）
    Fallback,
}

/// 进度上报节流：跨过下一个 5% 档位时返回该档位（避免逐块上报把事件流刷爆）
fn next_progress_mark(loaded: u64, total: u64, last_mark: u64) -> Option<u64> {
    if total == 0 { return None; }
    let pct = (loaded.saturating_mul(100)) / total;
    if pct >= last_mark + 5 { Some(pct - (pct % 5)) } else { None }
}

/// **流式下载**：边下边算 sha256、边报进度
///
/// 相比 `resp.bytes()`：
/// - sha256 与下载**同一次遍历**完成（不再二次扫描）
/// - 每跨 5% 档位 emit 一次进度（经 Task 流到达 Dart——大索引 8~33MB，进度对体验很关键）
async fn fetch_with_progress(
    client: &reqwest::Client,
    url: &str,
    instance_id: u64,
    cancel: Option<&std::sync::atomic::AtomicBool>,
) -> Result<(Vec<u8>, String), String> {
    use sha2::{Digest, Sha256};
    let mut resp = client.get(url).send().await.map_err(|e| e.to_string())?;
    if !resp.status().is_success() {
        return Err(format!("HTTP {}", resp.status().as_u16()));
    }
    let total = resp.content_length().unwrap_or(0);
    let mut hasher = Sha256::new();
    let mut buf: Vec<u8> = Vec::with_capacity(total as usize);
    let mut last_mark = 0u64;
    while let Some(chunk) = resp.chunk().await.map_err(|e| e.to_string())? {
        if is_cancelled(cancel) {
            return Err("cancelled".to_string());
        }
        hasher.update(&chunk);
        buf.extend_from_slice(&chunk);
        if let Some(mark) = next_progress_mark(buf.len() as u64, total, last_mark) {
            last_mark = mark;
            crate::emit_event(
                instance_id,
                "progress",
                format!(
                    r#"{{"phase":"index","loaded":{},"total":{},"percent":{}}}"#,
                    buf.len(), total, mark
                )
                .as_bytes(),
            );
        }
    }
    let hex: String = hasher.finalize().iter().map(|b| format!("{b:02x}")).collect();
    Ok((buf, hex))
}

/// 简易 GET → bytes
async fn fetch_bytes(client: &reqwest::Client, url: &str) -> Result<Vec<u8>, String> {
    let resp = client.get(url).send().await.map_err(|e| e.to_string())?;
    if !resp.status().is_success() {
        return Err(format!("HTTP {}", resp.status().as_u16()));
    }
    resp.bytes().await.map(|b| b.to_vec()).map_err(|e| e.to_string())
}

fn is_cancelled(cancel: Option<&std::sync::atomic::AtomicBool>) -> bool {
    cancel
        .map(|c| c.load(std::sync::atomic::Ordering::SeqCst))
        .unwrap_or(false)
}


/// 下载规格：源地址 + 该源配置的镜像 + 是否优先走镜像。
///
/// 语义（对齐"源是身份、镜像是从属配置"）：
/// - `mirror_first=true`：先尝试镜像（国内用户默认，避免先卡在官方站超时）
/// - `mirror_first=false`：只把镜像作为回退
#[derive(Clone, Debug, Default)]
pub struct DownloadSpec {
    pub url: String,
    pub mirrors: Vec<String>,
    pub mirror_first: bool,
    /// 源配置的期望仓库签名指纹（可空；归一化比较，忽略冒号/大小写）
    pub expected_fingerprint: String,
    /// 下载模式："main"（默认）或 "archive"（旧版本归档，仅合并 versions）
    pub mode: String,
}

impl DownloadSpec {
    /// 解析 payload：兼容裸 URL（历史）与 JSON 规格
    pub fn parse(bytes: &[u8]) -> Self {
        let text = String::from_utf8_lossy(bytes);
        let trimmed = text.trim();
        if trimmed.starts_with('{') {
            if let Ok(v) = serde_json::from_str::<serde_json::Value>(trimmed) {
                let mode = v["mode"]
                    .as_str()
                    .map(|s| s.trim().to_ascii_lowercase())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| "main".to_string());
                return DownloadSpec {
                    url: v["url"].as_str().unwrap_or_default().to_string(),
                    mirrors: v["mirrors"]
                        .as_array()
                        .map(|a| {
                            a.iter()
                                .filter_map(|x| x.as_str().map(|s| s.to_string()))
                                .collect()
                        })
                        .unwrap_or_default(),
                    mirror_first: v["mirror_first"].as_bool().unwrap_or(false),
                    expected_fingerprint: v["expected_fingerprint"]
                        .as_str()
                        .unwrap_or_default()
                        .trim()
                        .to_string(),
                    mode,
                };
            }
        }
        DownloadSpec {
            url: trimmed.to_string(),
            mode: "main".to_string(),
            ..Default::default()
        }
    }

    fn is_archive(&self) -> bool {
        self.mode.eq_ignore_ascii_case("archive")
    }
}

/// 指纹归一化：只保留十六进制字符并大写（`AB:CD` 与 `abcd` 等价）
fn normalize_fingerprint(fp: &str) -> String {
    fp.chars()
        .filter(|c| c.is_ascii_hexdigit())
        .collect::<String>()
        .to_ascii_uppercase()
}

/// 下载内部错误：`fatal=true` 表示信任链失败/取消，必须立即拒绝且不得写库
#[derive(Debug)]
struct FetchErr {
    msg: String,
    fatal: bool,
}

impl FetchErr {
    fn fatal(msg: impl Into<String>) -> Self {
        Self {
            msg: msg.into(),
            fatal: true,
        }
    }
    fn nonfatal(msg: impl Into<String>) -> Self {
        Self {
            msg: msg.into(),
            fatal: false,
        }
    }
}

/// 由 entry.jar / entry.json 拿到的入口信息
#[derive(Clone, Debug)]
struct FetchedEntry {
    entry: crate::fdroid_url::EntryInfo,
    fingerprint: String,
    signature_verified: bool,
    fingerprint_matched: Option<bool>,
}

/// 拉取/解析出的完整索引结果
#[derive(Clone, Debug)]
struct IndexFetch {
    apps: Vec<AppInfo>,
    meta: RepoMeta,
    verified: bool,
    signature_verified: bool,
    fingerprint_matched: Option<bool>,
}

fn check_expected_fingerprint(
    expected: &str,
    actual_fp: &str,
    context: &str,
) -> Result<Option<bool>, FetchErr> {
    let exp = normalize_fingerprint(expected);
    if exp.is_empty() {
        return Ok(None);
    }
    if actual_fp.is_empty() {
        return Err(FetchErr::fatal(format!(
            "{context}: 仓库没有可验证的签名指纹，无法匹配配置的指纹 {exp}"
        )));
    }
    let actual = normalize_fingerprint(actual_fp);
    if actual != exp {
        return Err(FetchErr::fatal(format!(
            "{context}: 签名指纹不匹配（期望 {exp}，实际 {actual}）"
        )));
    }
    Ok(Some(true))
}

/// 由镜像 URL 生成候选仓库地址。
///
/// 已核实：`config/mirrors.yml` 里的 url 指向 **`.../fdroid` 目录**（如 `https://ftp.fau.de/fdroid`），
/// 而仓库索引在 `.../fdroid/repo/` 下，所以必须先补 `/repo`；再兜底尝试原样地址
/// （也兼容"镜像直接就是仓库根"的自建源）。
pub fn mirror_candidates(mirror: &str) -> Vec<String> {
    let m = mirror.trim().trim_end_matches('/');
    if m.is_empty() {
        return Vec::new();
    }
    // **顺序很重要**：索引声明的镜像 URL 往往**本身就是仓库根**
    // （如 https://mobileapp.bitwarden.com/fdroid/repo），而官方 mirrors.yml
    // 给的是 `.../fdroid`（需再补 `/repo`）。所以原样优先，再试补 /repo。
    // **顺序很重要，且两种形态都存在**：
    // - 索引声明的镜像多为**仓库根**（…/fdroid/repo，Bitwarden 源就是这样）→ 原样优先
    // - 官方 mirrors.yml 给的是 `…/fdroid`（需再补 `/repo`）→ 补 /repo 优先
    // 判据：剥掉 scheme 后路径段数 > 2 视为已是仓库根，否则补 /repo。
    let rest = m.trim_start_matches("https://").trim_start_matches("http://");
    let is_repo_root = m.ends_with("/repo") || rest.split('/').count() > 2;
    let mut out = if is_repo_root {
        vec![m.to_string(), format!("{m}/repo")]
    } else {
        vec![format!("{m}/repo"), m.to_string()]
    };
    out.extend(crate::fdroid_url::normalize_repo_urls(m));
    let mut seen = std::collections::HashSet::new();
    out.retain(|u| seen.insert(u.clone()));
    out
}

/// 仓库元信息（索引 `repo` 头部 + 镜像列表）
#[derive(Clone, Debug, Default)]
struct RepoMeta {
    /// 仓库签名指纹（从 JAR 签名提取；空 = 未取到）
    fingerprint: String,
    name: String,
    description: String,
    icon: String,
    timestamp: i64,
    mirrors: Vec<String>,
}

/// LocalizedText / LocalizedFile 取值：字符串直接取，对象取 name 或首选语言
fn localized_repo_str(v: &serde_json::Value) -> String {
    match v {
        serde_json::Value::String(s) => s.clone(),
        serde_json::Value::Object(o) => {
            if let Some(n) = o.get("name") {
                if let Some(s) = n.as_str() {
                    return s.to_string();
                }
            }
            for key in ["en-US", "en", "zh-CN", "zh"] {
                if let Some(x) = o.get(key) {
                    let s = localized_repo_str(x);
                    if !s.is_empty() {
                        return s;
                    }
                }
            }
            for x in o.values() {
                let s = localized_repo_str(x);
                if !s.is_empty() {
                    return s;
                }
            }
            String::new()
        }
        _ => String::new(),
    }
}

/// 解析仓库元信息：`repo.{name,description,icon,timestamp}` + 镜像列表
/// 兼容 v1 顶层 `mirrors` 与 v2 `repo.mirrors`（两处都读、去重）。
fn parse_repo_meta(json: &serde_json::Value) -> RepoMeta {
    let mut meta = RepoMeta::default();
    if let Some(repo) = json.get("repo") {
        meta.name = repo
            .get("name")
            .map(localized_repo_str)
            .unwrap_or_default();
        meta.description = repo
            .get("description")
            .map(localized_repo_str)
            .unwrap_or_default();
        meta.icon = repo
            .get("icon")
            .map(localized_repo_str)
            .unwrap_or_default();
        meta.timestamp = repo.get("timestamp").and_then(|v| v.as_i64()).unwrap_or(0);
    }
    let mut seen = std::collections::HashSet::new();
    let mut push_mirror = |m: &serde_json::Value, out: &mut Vec<String>| {
        let url = m
            .as_str()
            .or_else(|| m.get("url").and_then(|v| v.as_str()))
            .unwrap_or("");
        let url = url.trim().trim_end_matches('/');
        if !url.is_empty() && seen.insert(url.to_string()) {
            out.push(url.to_string());
        }
    };
    if let Some(list) = json.get("mirrors").and_then(|v| v.as_array()) {
        for m in list {
            push_mirror(m, &mut meta.mirrors);
        }
    }
    if let Some(list) = json
        .get("repo")
        .and_then(|r| r.get("mirrors"))
        .and_then(|v| v.as_array())
    {
        for m in list {
            push_mirror(m, &mut meta.mirrors);
        }
    }
    meta
}

/// v1 JAR 中内容条目名（标准 `index-v1.json` 优先，其次 XML 兜底）
fn v1_jar_entry_name(jar_bytes: &[u8]) -> Result<String, String> {
    let mut zip = zip::ZipArchive::new(std::io::Cursor::new(jar_bytes))
        .map_err(|e| format!("Failed to parse JAR: {e}"))?;
    let names: Vec<String> = (0..zip.len())
        .filter_map(|i| zip.by_index(i).ok().map(|e| e.name().to_string()))
        .collect();
    for cand in [
        "index-v1.json",
        "index.json",
        "src/index-v1.json",
        "index.xml",
        "src/index.xml",
    ] {
        if let Some(hit) = names.iter().find(|n| n.as_str() == cand) {
            return Ok(hit.clone());
        }
    }
    Err("JAR 内未找到 index-v1.json / index.xml".to_string())
}

fn read_jar_entry_bytes(jar_bytes: &[u8], name: &str) -> Result<Vec<u8>, String> {
    use std::io::Read;
    let mut zip = zip::ZipArchive::new(std::io::Cursor::new(jar_bytes))
        .map_err(|e| format!("Failed to parse JAR: {e}"))?;
    let mut f = zip
        .by_name(name)
        .map_err(|e| format!("Failed to open {name}: {e}"))?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf)
        .map_err(|e| format!("Failed to read {name}: {e}"))?;
    Ok(buf)
}

fn v1_as_i64(v: Option<&serde_json::Value>) -> Option<i64> {
    match v? {
        serde_json::Value::Number(n) => n.as_i64().or_else(|| n.as_f64().map(|f| f as i64)),
        serde_json::Value::String(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

/// v1 时间戳以秒为主；若明显是毫秒则归一到秒
fn v1_seconds(v: Option<&serde_json::Value>) -> Option<i64> {
    v1_as_i64(v).map(|t| if t > 10_000_000_000 { t / 1000 } else { t })
}

fn v1_str_field(v: &serde_json::Value, key: &str) -> Option<String> {
    let raw = v.get(key)?;
    match raw {
        serde_json::Value::String(s) => {
            if s.is_empty() { None } else { Some(s.clone()) }
        }
        serde_json::Value::Object(_) => {
            let s = localized_repo_str(raw);
            if s.is_empty() { None } else { Some(s) }
        }
        serde_json::Value::Array(arr) => arr
            .iter()
            .find_map(|x| x.as_str())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string()),
        _ => None,
    }
}

fn v1_versions_json(raw: Option<&serde_json::Value>) -> Option<String> {
    let mut map = serde_json::Map::new();
    let mut push_entry = |entry: &serde_json::Value, fallback_code: Option<i64>| {
        let code = v1_as_i64(entry.get("versionCode"))
            .or(fallback_code)
            .unwrap_or(0);
        if code <= 0 {
            return;
        }
        let apk_name = entry
            .get("apkName")
            .or_else(|| entry.get("apkname"))
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let size = v1_as_i64(entry.get("size")).unwrap_or(0);
        let hash = entry
            .get("hash")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let hash_type = entry
            .get("hashType")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let mut file = serde_json::Map::new();
        file.insert("name".into(), serde_json::json!(apk_name));
        file.insert("size".into(), serde_json::json!(size));
        if !hash.is_empty() {
            // 下游统一按 file.sha256 读取；v1 常见的 hashType=sha256 直接映射
            file.insert("sha256".into(), serde_json::json!(hash));
            if !hash_type.is_empty() {
                file.insert("hashType".into(), serde_json::json!(hash_type));
            }
        }
        let version_name = entry
            .get("versionName")
            .or_else(|| entry.get("version"))
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let mut manifest = serde_json::Map::new();
        manifest.insert("versionCode".into(), serde_json::json!(code));
        manifest.insert("versionName".into(), serde_json::json!(version_name));
        let min_sdk = v1_as_i64(entry.get("minSdk"));
        let target_sdk = v1_as_i64(entry.get("targetSdk"));
        if min_sdk.is_some() || target_sdk.is_some() {
            let mut uses_sdk = serde_json::Map::new();
            if let Some(m) = min_sdk {
                uses_sdk.insert("minSdkVersion".into(), serde_json::json!(m));
            }
            if let Some(t) = target_sdk {
                uses_sdk.insert("targetSdkVersion".into(), serde_json::json!(t));
            }
            manifest.insert("usesSdk".into(), serde_json::Value::Object(uses_sdk));
        }
        if let Some(native) = entry.get("nativecode").or_else(|| entry.get("nativeCode")) {
            let list: Vec<serde_json::Value> = match native {
                serde_json::Value::Array(arr) => arr.clone(),
                serde_json::Value::String(s) => s
                    .split(',')
                    .map(|x| x.trim())
                    .filter(|x| !x.is_empty())
                    .map(|x| serde_json::json!(x))
                    .collect(),
                _ => Vec::new(),
            };
            if !list.is_empty() {
                manifest.insert("nativecode".into(), serde_json::Value::Array(list));
            }
        }
        if let Some(signer) = entry.get("signer").and_then(|v| v.as_str()) {
            if !signer.is_empty() {
                manifest.insert("signer".into(), serde_json::json!(signer));
            }
        }
        let mut ver = serde_json::Map::new();
        ver.insert("file".into(), serde_json::Value::Object(file));
        ver.insert("manifest".into(), serde_json::Value::Object(manifest));
        if let Some(added) = v1_seconds(entry.get("added")) {
            ver.insert("added".into(), serde_json::json!(added));
        }
        for key in ["whatsNew", "antiFeatures", "releaseChannels"] {
            if let Some(v) = entry.get(key) {
                if !v.is_null() {
                    ver.insert(key.into(), v.clone());
                }
            }
        }
        map.insert(code.to_string(), serde_json::Value::Object(ver));
    };
    match raw {
        Some(serde_json::Value::Array(arr)) => {
            for e in arr {
                push_entry(e, None);
            }
        }
        Some(serde_json::Value::Object(obj)) => {
            for (k, e) in obj {
                let fallback = k.parse::<i64>().ok();
                push_entry(e, fallback);
            }
        }
        _ => {}
    }
    if map.is_empty() {
        None
    } else {
        serde_json::to_string(&serde_json::Value::Object(map)).ok()
    }
}

fn v1_metadata_json(pkg: &str, item: &serde_json::Value) -> String {
    let mut obj = item.as_object().cloned().unwrap_or_default();
    if !obj.contains_key("name") {
        obj.insert("name".into(), serde_json::json!(pkg));
    }
    if !obj.contains_key("summary") {
        obj.insert("summary".into(), serde_json::json!(""));
    }
    if !obj.contains_key("icon") {
        obj.insert("icon".into(), serde_json::json!(format!("{pkg}.png")));
    }
    // v1 字段名与 v2 metadata 基本一致；保证时间字段以秒存
    if let Some(t) = v1_seconds(item.get("added")) {
        obj.insert("added".into(), serde_json::json!(t));
    }
    if let Some(t) = v1_seconds(item.get("lastUpdated")) {
        obj.insert("lastUpdated".into(), serde_json::json!(t));
    }
    serde_json::to_string(&serde_json::Value::Object(obj)).unwrap_or_else(|_| "{}".to_string())
}

fn v1_app_from_item(
    pkg: &str,
    item: &serde_json::Value,
    versions: Option<String>,
) -> AppInfo {
    let name = v1_str_field(item, "name").unwrap_or_else(|| pkg.to_string());
    let summary = v1_str_field(item, "summary").unwrap_or_default();
    let icon = v1_str_field(item, "icon").unwrap_or_else(|| format!("{pkg}.png"));
    let license = v1_str_field(item, "license");
    let author_name = v1_str_field(item, "authorName").or_else(|| v1_str_field(item, "author"));
    let source_code = v1_str_field(item, "sourceCode");
    let web_site = v1_str_field(item, "webSite");
    let categories = item
        .get("categories")
        .and_then(|v| v.as_array())
        .map(|a| {
            a.iter()
                .filter_map(|x| x.as_str().map(|s| s.to_string()))
                .collect()
        })
        .unwrap_or_default();
    let metadata = Some(v1_metadata_json(pkg, item));
    AppInfo {
        package_name: pkg.to_string(),
        name,
        summary,
        icon,
        license,
        author_name,
        source_code,
        web_site,
        categories,
        added: v1_seconds(item.get("added")),
        last_updated: v1_seconds(item.get("lastUpdated")),
        metadata,
        versions,
    }
}

/// 解析标准 F-Droid v1 `index-v1.json`（顶层 repo/apps/packages）
fn parse_index_v1_json(bytes: &[u8]) -> Result<(Vec<AppInfo>, RepoMeta), String> {
    let value: serde_json::Value =
        serde_json::from_slice(bytes).map_err(|e| format!("解析 index-v1.json 失败: {e}"))?;
    let meta = parse_repo_meta(&value);
    let packages = value.get("packages").and_then(|v| v.as_object());
    let mut apps: Vec<AppInfo> = Vec::new();
    let mut seen = std::collections::HashSet::new();
    if let Some(arr) = value.get("apps").and_then(|v| v.as_array()) {
        for item in arr {
            let Some(pkg) = item
                .get("packageName")
                .or_else(|| item.get("id"))
                .or_else(|| item.get("package"))
                .and_then(|v| v.as_str())
            else {
                continue;
            };
            if pkg.is_empty() || !seen.insert(pkg.to_string()) {
                continue;
            }
            let versions = packages
                .and_then(|m| m.get(pkg))
                .and_then(|raw| v1_versions_json(Some(raw)));
            apps.push(v1_app_from_item(pkg, item, versions));
        }
    }
    if let Some(m) = packages {
        for (pkg, raw) in m {
            if seen.contains(pkg) {
                continue;
            }
            let versions = v1_versions_json(Some(raw));
            let fallback = serde_json::json!({"name": pkg, "summary": "", "icon": format!("{pkg}.png")});
            apps.push(v1_app_from_item(pkg, &fallback, versions));
            seen.insert(pkg.clone());
        }
    }
    if apps.is_empty() && value.get("apps").is_none() && value.get("packages").is_none() {
        return Err("index-v1.json 缺少 apps/packages".to_string());
    }
    Ok((apps, meta))
}


/// 仓库管理器 (简化版)
#[derive(Clone)]
pub struct RepoManager {
    db: Arc<Mutex<Connection>>,
    /// 库文件路径（基线索引缓存 `*.index.json.gz` 放在它旁边）
    db_path: String,
}

/// 仓库内相对路径归一化：统一取**最后一个 `/repo/` 之后**的部分
///
/// 真机形态很杂（`/repo/repo/com.x/…`、`/fdroid/repo/icons/x.png`、`/icons/x.png`、`x.png`），
/// 而基址本身已带 `/repo` —— 特判形态永远补不完，所以统一按「最后一个 /repo/ 之后」取。
pub fn normalize_asset_path(path: &str) -> String {
    let p = path.split('?').next().unwrap_or(path);
    if p.starts_with("http://") || p.starts_with("https://") {
        return p.to_string();
    }
    let p = match p.find("://") {
        Some(i) => {
            let rest = &p[i + 3..];
            match rest.find('/') { Some(j) => &rest[j..], None => "" }
        }
        None => p,
    };
    let p = match p.rfind("/repo/") { Some(i) => &p[i + 6..], None => p };
    p.trim_start_matches('/').to_string()
}

/// 基址 + 仓库内相对路径（两侧斜杠归一，避免 `…/repo//x`）
///
/// ★ 契约：`path` 若**已是绝对地址** → 原样返回。
///   必须与 [normalize_asset_path]（同样保留绝对地址）保持一致；两者契约不一致会出现
///   `https://镜像/https://第三方源/…` 的二次拼接（宿主侧同款 bug 已导致真机图标 404）。
pub fn join_repo_url(base: &str, path: &str) -> String {
    if path.starts_with("http://") || path.starts_with("https://") {
        return path.to_string();
    }
    let b = base.trim_end_matches('/');
    let p = path.trim_start_matches('/');
    if p.is_empty() { b.to_string() } else { format!("{b}/{p}") }
}

/// 把 metadata JSON 里的资源字段改成**绝对地址**（宿主就完全不需要 URL 逻辑）
fn rewrite_metadata_assets(base: &str, metadata: &str) -> String {
    let Ok(mut v) = serde_json::from_str::<serde_json::Value>(metadata) else {
        return metadata.to_string();
    };
    let Some(obj) = v.as_object_mut() else {
        return metadata.to_string();
    };
    for key in ["icon", "featureGraphic", "promoGraphic", "screenshots"] {
        if let Some(x) = obj.get_mut(key) {
            absolutize_asset_value(base, x);
        }
    }
    serde_json::to_string(&v).unwrap_or_else(|_| metadata.to_string())
}

/// **保持结构**地把资源路径换成绝对地址
///
/// 只改「路径值」，绝不改容器形状：`screenshots` 在索引里是 `{phone:{locale:路径}}`
/// 这类 Map，若被改成数组，宿主按 Map 解析就会抛类型错并回落到网络（真机踩过）。
fn absolutize_asset_value(base: &str, v: &mut serde_json::Value) {
    match v {
        serde_json::Value::String(s) => {
            if !s.is_empty() {
                *s = join_repo_url(base, &normalize_asset_path(s));
            }
        }
        serde_json::Value::Array(a) => {
            for x in a.iter_mut() {
                absolutize_asset_value(base, x);
            }
        }
        serde_json::Value::Object(o) => {
            // LocalizedFile：只改 name，保留 sha256/size 等其它键
            if let Some(n) = o.get_mut("name") {
                absolutize_asset_value(base, n);
                return;
            }
            for (_, x) in o.iter_mut() {
                absolutize_asset_value(base, x);
            }
        }
        _ => {}
    }
}

/// 把 versions JSON 里每个版本的 `file.name` 改成**绝对下载地址**
///
/// 与 metadata 资源同理：下载地址也只能有一个产出方。出口一次绝对化后，
/// 宿主侧不再需要「基址 + 相对文件名」的拼接（拼错源/二次前缀都由此杜绝）。
/// 兼容 map（key=versionCode）与数组两种形态。
fn rewrite_versions_assets(base: &str, versions: &str) -> String {
    let Ok(mut v) = serde_json::from_str::<serde_json::Value>(versions) else {
        return versions.to_string();
    };
    let mut absolutize_version = |entry: &mut serde_json::Value| {
        let Some(ver) = entry.as_object_mut() else { return };
        let Some(file) = ver.get_mut("file") else { return };
        if let Some(name) = file.get_mut("name") {
            absolutize_asset_value(base, name);
        }
    };
    match v.as_object_mut() {
        Some(obj) => {
            for (_, entry) in obj.iter_mut() {
                absolutize_version(entry);
            }
        }
        None => {
            if let Some(arr) = v.as_array_mut() {
                for entry in arr.iter_mut() {
                    absolutize_version(entry);
                }
            }
        }
    }
    serde_json::to_string(&v).unwrap_or_else(|_| versions.to_string())
}

/// `apps` 表固定 13 列投影（顺序与 [AppInfo] 字段一一对应；搜索/主键查/批量取共用）
const APP_SELECT_COLUMNS: &str = "package_name, name, summary, icon, license, author_name, \
     source_code, web_site, categories, added, last_updated, metadata, versions";

/// 两步搜索的第一步：只在覆盖索引 `idx_apps_search` 上取主键。
///
/// `?1` 是**未转义**的 `%keyword%` —— 必须保持 `%` / `_` 的 LIKE 通配语义
/// （不换 FTS5 MATCH、不 COLLATE NOCASE）。
const SEARCH_KEYS_SQL: &str = "SELECT package_name FROM apps \
     WHERE name LIKE ?1 OR summary LIKE ?1 OR package_name LIKE ?1 \
     ORDER BY name ASC, package_name ASC LIMIT ?2";

/// 批量图标查询每块的包名数（远低于 SQLite 变量上限）
const APP_ICON_CHUNK_SIZE: usize = 500;

/// `#[cfg(test)]` 专用：`get_app_icons` 实际执行的查询块数（不含生产开销）
#[cfg(test)]
static ICON_QUERY_COUNT: std::sync::atomic::AtomicUsize =
    std::sync::atomic::AtomicUsize::new(0);

/// 串行化所有读取 `ICON_QUERY_COUNT` / 调用 `get_app_icons` 的测试，
/// 避免 cargo test 并行执行时互相递增全局计数导致误报。
#[cfg(test)]
static ICON_QUERY_TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// 行 → [AppInfo] 的**唯一**映射（13 列顺序必须与 [APP_SELECT_COLUMNS] 一致）
fn app_from_row(row: &rusqlite::Row<'_>) -> SqliteResult<AppInfo> {
    Ok(AppInfo {
        package_name: row.get(0)?,
        name: row.get(1)?,
        summary: row.get(2)?,
        icon: row.get(3)?,
        license: row.get(4)?,
        author_name: row.get(5)?,
        source_code: row.get(6)?,
        web_site: row.get(7)?,
        categories: row
            .get::<_, String>(8)?
            .split(',')
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
            .collect(),
        added: row.get(9)?,
        last_updated: row.get(10)?,
        metadata: row.get(11)?,
        versions: row.get(12)?,
    })
}

/// 主键精确查语句（走 `sqlite_autoindex_apps_1`）
fn app_by_package_sql() -> String {
    format!("SELECT {APP_SELECT_COLUMNS} FROM apps WHERE package_name = ?1")
}

/// 按主键批量取 13 列的语句（占位符数量 = 包名数量）
fn apps_by_packages_sql(n: usize) -> String {
    let placeholders = std::iter::repeat("?")
        .take(n)
        .collect::<Vec<_>>()
        .join(", ");
    format!("SELECT {APP_SELECT_COLUMNS} FROM apps WHERE package_name IN ({placeholders})")
}

/// 批量图标语句（只取主键 + 图标两列）
fn icons_by_packages_sql(n: usize) -> String {
    let placeholders = std::iter::repeat("?")
        .take(n)
        .collect::<Vec<_>>()
        .join(", ");
    format!("SELECT package_name, icon FROM apps WHERE package_name IN ({placeholders})")
}

/// 单块图标查询；`#[cfg(test)]` 下计数，生产路径不增加任何行为
fn query_icons_chunk(
    conn: &Connection,
    chunk: &[String],
) -> Result<Vec<(String, String)>, String> {
    #[cfg(test)]
    ICON_QUERY_COUNT.fetch_add(1, std::sync::atomic::Ordering::SeqCst);

    let sql = icons_by_packages_sql(chunk.len());
    let mut stmt = conn
        .prepare(&sql)
        .map_err(|e| format!("Failed to prepare query: {}", e))?;
    let rows = stmt
        .query_map(rusqlite::params_from_iter(chunk.iter()), |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, Option<String>>(1)?))
        })
        .map_err(|e| format!("Query failed: {}", e))?;
    let mut out = Vec::new();
    for row in rows {
        let (package_name, icon) =
            row.map_err(|e| format!("Failed to collect results: {}", e))?;
        // 只返回图标非空的行（空串与 NULL 都视为没有图标）
        if let Some(icon) = icon {
            if !icon.is_empty() {
                out.push((package_name, icon));
            }
        }
    }
    Ok(out)
}

/// 按 `package_names` 的顺序返回 13 列（`IN (...)` 本身无序 → 用 map 重排）
///
/// 按 [APP_ICON_CHUNK_SIZE] 分块执行：`IN (?...)` 每个包名占一个变量，模块直调可能传
/// `limit: 100000`（见 `FdroidRustRepoManager.dart`），单条语句会撞 SQLite 的变量上限。
/// 分块不改变结果集合，重排仍按输入顺序（= 第一步的 key order）。
fn select_apps_by_packages(
    conn: &Connection,
    package_names: &[String],
) -> Result<Vec<AppInfo>, String> {
    if package_names.is_empty() {
        return Ok(Vec::new());
    }

    let mut by_package: std::collections::HashMap<String, AppInfo> =
        std::collections::HashMap::with_capacity(package_names.len());
    for chunk in package_names.chunks(APP_ICON_CHUNK_SIZE) {
        let sql = apps_by_packages_sql(chunk.len());
        let mut stmt = conn
            .prepare(&sql)
            .map_err(|e| format!("Failed to prepare query: {}", e))?;
        let rows = stmt
            .query_map(rusqlite::params_from_iter(chunk.iter()), app_from_row)
            .map_err(|e| format!("Query failed: {}", e))?;
        for row in rows {
            let app = row.map_err(|e| format!("Failed to collect results: {}", e))?;
            by_package.insert(app.package_name.clone(), app);
        }
    }
    // 缺失的行（两步之间被并发删除）直接跳过，不破坏其余顺序
    Ok(package_names
        .iter()
        .filter_map(|package_name| by_package.remove(package_name))
        .collect())
}

impl RepoManager {
    /// 创建新的管理器
    pub fn new(db_path: &str) -> Result<Self, String> {
        let conn = Connection::open(db_path)
            .map_err(|e| format!("Failed to open database: {}", e))?;

        // ★ 并发 hygiene（对齐 gstore_core/src/db.rs）：WAL 允许读写并行，
        //   busy_timeout 让并发初始化/写入短暂等待而不是立刻 SQLITE_BUSY。
        //   必须用 pragma_update —— `execute("PRAGMA ...")` 会因 PRAGMA 返回结果行而报错。
        //   ★ 两者都是 **best-effort**：部分文件系统无法创建 WAL/-shm，若在此硬失败，
        //   整个进程生命周期的 F-Droid 读写都会作废；所以只打印一行诊断并回落到默认 journal。
        if let Err(e) = conn.busy_timeout(Duration::from_millis(5000)) {
            eprintln!("repo: busy_timeout unavailable, continuing: {e}");
        }
        if let Err(e) = conn.pragma_update(None, "journal_mode", "WAL") {
            eprintln!("repo: journal_mode=WAL unavailable, continuing with the default journal: {e}");
        }

        // 创建表
        Self::init_database(&conn)
            .map_err(|e| format!("Failed to init database: {}", e))?;

        Ok(RepoManager {
            db: Arc::new(Mutex::new(conn)),
            db_path: db_path.to_string(),
        })
    }

    /// 初始化数据库表
    fn init_database(conn: &Connection) -> SqliteResult<()> {
        // 仓库索引表（所有应用，用于搜索）
        conn.execute(
            "CREATE TABLE IF NOT EXISTS apps (
                package_name TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                summary TEXT,
                icon TEXT,
                license TEXT,
                author_name TEXT,
                source_code TEXT,
                web_site TEXT,
                categories TEXT,
                added INTEGER,
                last_updated INTEGER,
                metadata TEXT,
                versions TEXT
            )",
            [],
        )?;

        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_apps_name ON apps(name)",
            [],
        )?;

        // 搜索覆盖索引：第一步 `SELECT package_name` 只读本索引（不碰 metadata/versions 大 JSON），
        // 且 name 是首列 → `ORDER BY name` 免排序、LIMIT 可提前终止。
        // 保留 idx_apps_name：历史路径/其它查询仍可能用到。
        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_apps_search ON apps(name, package_name, summary)",
            [],
        )?;

        conn.execute(
            "CREATE VIRTUAL TABLE IF NOT EXISTS apps_fts USING fts5(name, summary)",
            [],
        )?;

        Ok(())
    }

    /// 下载并解析 F-Droid 仓库索引
    #[allow(dead_code)] // 供模块单测/调用方使用；宿主路径走可取消版本
    pub async fn download_repo(&self, repo_url: &str) -> Result<DownloadResult, String> {
        self.download_repo_cancellable(&DownloadSpec { url: repo_url.to_string(), ..Default::default() }, 0, None)
            .await
    }

    /// 可取消的下载：在每个检查点读取 [cancel] 标志，置位即提前返回
    /// （不中断在途 HTTP，仅在阶段边界生效）
    pub async fn download_repo_cancellable(
        &self,
        spec: &DownloadSpec,
        instance_id: u64,
        cancel: Option<&std::sync::atomic::AtomicBool>,
    ) -> Result<DownloadResult, String> {
        let repo_url = spec.url.as_str();
        let start = std::time::Instant::now();
        if is_cancelled(cancel) {
            return Err("cancelled".to_string());
        }

        debug_print!("Starting download from: {} (mode={})", repo_url, spec.mode);

        let client = reqwest::Client::builder()
            .build()
            .map_err(|e| format!("Failed to create HTTP client: {}", e))?;

        let is_archive = spec.is_archive();
        // 候选地址按序尝试：主机名 → /fdroid/repo 自动发现（第三方源与独立应用私有源依赖此约定），
        // 深链 fdroidrepos:// 由 normalize_repo_urls 归一化为 https
        let mut primary = crate::fdroid_url::normalize_repo_urls(repo_url);
        if primary.is_empty() {
            return Err("仓库地址为空".to_string());
        }
        // 源上配置的镜像（用户可增删/禁用；这里是已启用的部分）
        let mut configured: Vec<String> = Vec::new();
        for m in &spec.mirrors {
            configured.extend(mirror_candidates(m));
        }
        // 索引声明并缓存的镜像（自动发现，作为回退）；archive 不得复用主仓库镜像
        let cached_mirrors = if is_archive {
            Vec::new()
        } else {
            self.load_cached_mirrors()
        };
        let mut cached: Vec<String> = Vec::new();
        for m in &cached_mirrors {
            cached.extend(mirror_candidates(m));
        }
        let mut candidates = if spec.mirror_first {
            // 优先镜像：国内网络下避免先卡在官方站
            let mut c = configured.clone();
            c.append(&mut primary);
            c.append(&mut cached);
            c
        } else {
            let mut c = primary;
            c.append(&mut configured);
            c.append(&mut cached);
            c
        };
        let mut seen = std::collections::HashSet::new();
        candidates.retain(|u| seen.insert(u.clone()));
        if candidates.len() > 1 {
            debug_print!(
                "候选地址 {} 个（含缓存镜像 {} 个）",
                candidates.len(),
                cached_mirrors.len()
            );
        }

        let expected_fp = spec.expected_fingerprint.as_str();
        let mut last_err = String::new();
        let mut fetched: Option<(IndexFetch, String)> = None;
        let mut up_to_date: Option<(
            RepoMeta,
            bool,
            bool,
            Option<bool>,
            String,
        )> = None;
        let mut is_incremental = false;
        for base in &candidates {
            if is_cancelled(cancel) {
                return Err("cancelled".to_string());
            }
            debug_print!("trying repo candidate: {}", base);
            if !is_archive {
                // ① 增量优先：只下 diff（官方实测约全量的 1%）
                match self
                    .try_incremental(&client, base, instance_id, expected_fp)
                    .await
                {
                    Ok(IncrementalOutcome::Applied(fetch)) => {
                        fetched = Some((fetch, base.clone()));
                        is_incremental = true;
                        break;
                    }
                    Ok(IncrementalOutcome::UpToDate {
                        meta,
                        verified,
                        signature_verified,
                        fingerprint_matched,
                        resolved_url,
                    }) => {
                        up_to_date = Some((
                            meta,
                            verified,
                            signature_verified,
                            fingerprint_matched,
                            resolved_url,
                        ));
                        break;
                    }
                    Ok(IncrementalOutcome::Fallback) => {}
                    Err(e) => {
                        if e.fatal {
                            return Err(e.msg);
                        }
                        last_err = format!("{base} -> {}", e.msg);
                    }
                }
            }
            // ② 全量
            match self
                .fetch_index_from(&client, base, instance_id, expected_fp, is_archive)
                .await
            {
                Ok(fetch) => {
                    fetched = Some((fetch, base.clone()));
                    break;
                }
                Err(e) => {
                    if e.fatal {
                        return Err(e.msg);
                    }
                    debug_print!("candidate failed: {} -> {}", base, e.msg);
                    last_err = format!("{base} -> {}", e.msg);
                }
            }
        }
        if let Some((meta, verified, signature_verified, fingerprint_matched, resolved_url)) =
            up_to_date
        {
            self.reset_fail_count();
            let count = self.get_app_count().unwrap_or(0);
            // 保留现有 repo_meta 的全部字段，同时刷新本次验证得到的指纹/状态
            let _ = self.save_repo_meta_status(
                &meta,
                &resolved_url,
                verified,
                signature_verified,
                fingerprint_matched,
            );
            debug_print!("索引已是最新，跳过下载（{count} 个应用）");
            return Ok(DownloadResult {
                total_apps: count,
                download_time_ms: start.elapsed().as_millis() as i32,
                resolved_url,
                verified,
                mirror_count: meta.mirrors.len() as i32,
                repo_name: meta.name.clone(),
                signer_fingerprint: meta.fingerprint.clone(),
                incremental: true,
                signature_verified,
                fingerprint: meta.fingerprint.clone(),
                fingerprint_matched,
            });
        }

        let (fetch, resolved_url) = match fetched {
            Some(v) => v,
            None => {
                // 全部候选失败 → 记一次连续失败（archive 不污染主源健康计数）
                if !is_archive {
                    self.bump_fail_count(&last_err);
                }
                return Err(format!("所有候选地址均失败: {last_err}"));
            }
        };

        if is_cancelled(cancel) {
            return Err("cancelled".to_string());
        }

        let elapsed = start.elapsed();
        if is_archive {
            // 归档模式：只把 archive 的 versions 合并进已有主仓库应用，绝不覆盖主元数据/元信息
            let updated = self.merge_archive_apps(&fetch.apps)?;
            let _ = self.save_archive_meta(&fetch, &resolved_url, updated);
            debug_print!(
                "Archive merge complete: {} existing apps updated in {}ms (verified={}, signature_verified={})",
                updated,
                elapsed.as_millis(),
                fetch.verified,
                fetch.signature_verified
            );
            return Ok(DownloadResult {
                total_apps: updated,
                download_time_ms: elapsed.as_millis() as i32,
                resolved_url,
                verified: fetch.verified,
                mirror_count: fetch.meta.mirrors.len() as i32,
                repo_name: fetch.meta.name.clone(),
                signer_fingerprint: fetch.meta.fingerprint.clone(),
                incremental: false,
                signature_verified: fetch.signature_verified,
                fingerprint: fetch.meta.fingerprint.clone(),
                fingerprint_matched: fetch.fingerprint_matched,
            });
        }

        // 保存到数据库
        let count = self.save_apps(&fetch.apps)?;
        self.save_repo_meta_status(
            &fetch.meta,
            &resolved_url,
            fetch.verified,
            fetch.signature_verified,
            fetch.fingerprint_matched,
        )?;
        self.reset_fail_count();

        debug_print!(
            "Download complete: {} apps in {}ms (verified={}, signature_verified={}, mirrors={})",
            count,
            elapsed.as_millis(),
            fetch.verified,
            fetch.signature_verified,
            fetch.meta.mirrors.len()
        );

        Ok(DownloadResult {
            total_apps: count,
            download_time_ms: elapsed.as_millis() as i32,
            resolved_url,
            verified: fetch.verified,
            mirror_count: fetch.meta.mirrors.len() as i32,
            repo_name: fetch.meta.name.clone(),
            signer_fingerprint: fetch.meta.fingerprint.clone(),
            incremental: is_incremental,
            signature_verified: fetch.signature_verified,
            fingerprint: fetch.meta.fingerprint.clone(),
            fingerprint_matched: fetch.fingerprint_matched,
        })
    }

    /// 下载并验证 entry.jar（信任锚）；entry.jar 不可用时兼容回退裸 entry.json（未验签）。
    /// 返回 Ok(None) 表示仓库既无 entry.jar 也无 entry.json（旧仓库/裸 index-v2）。
    async fn fetch_entry_verified(
        &self,
        client: &reqwest::Client,
        base: &str,
        expected_fp: &str,
    ) -> Result<Option<FetchedEntry>, FetchErr> {
        let jar_url = crate::fdroid_url::join_repo(base, "entry.jar");
        if let Ok(resp) = client.get(&jar_url).send().await {
            if resp.status().is_success() {
                let jar_bytes = resp
                    .bytes()
                    .await
                    .map_err(|e| FetchErr::fatal(format!("读取 entry.jar 失败: {e}")))?;
                match crate::jar_signature::verify_jar_entry(&jar_bytes, "entry.json") {
                    Ok(v) => {
                        let matched =
                            check_expected_fingerprint(expected_fp, &v.fingerprint, base)?;
                        let entry = crate::fdroid_url::parse_entry(&v.entry_bytes).ok_or_else(
                            || FetchErr::fatal("entry.jar 内 entry.json 解析失败".to_string()),
                        )?;
                        return Ok(Some(FetchedEntry {
                            entry,
                            fingerprint: v.fingerprint,
                            signature_verified: true,
                            fingerprint_matched: matched,
                        }));
                    }
                    Err(crate::jar_signature::JarVerifyError::Unsigned) => {
                        return Err(FetchErr::fatal(
                            "entry.jar 未签名，拒绝信任该仓库入口".to_string(),
                        ));
                    }
                    Err(crate::jar_signature::JarVerifyError::Invalid(e)) => {
                        return Err(FetchErr::fatal(format!("entry.jar 签名校验失败: {e}")));
                    }
                }
            }
        }
        // 兼容旧仓库：没有 entry.jar 时裸 entry.json（调用方按是否配置指纹决定是否接受）
        let entry_url = crate::fdroid_url::join_repo(base, "entry.json");
        let entry_bytes = match fetch_bytes(client, &entry_url).await {
            Ok(b) => b,
            Err(_) => return Ok(None),
        };
        let Some(entry) = crate::fdroid_url::parse_entry(&entry_bytes) else {
            return Ok(None);
        };
        Ok(Some(FetchedEntry {
            entry,
            fingerprint: String::new(),
            signature_verified: false,
            fingerprint_matched: None,
        }))
    }

    /// 从单个 base URL 拉取索引。
    ///
    /// 顺序：`entry.jar`（签名 entry.json，带索引 sha256 → **可校验**）→ 回退裸 `entry.json`
    /// → `index-v2.json`（裸 JSON）→ `index-v1.jar`（先 `index-v1.json`，再 XML 兜底）。
    async fn fetch_index_from(
        &self,
        client: &reqwest::Client,
        base: &str,
        instance_id: u64,
        expected_fp: &str,
        is_archive: bool,
    ) -> Result<IndexFetch, FetchErr> {
        // 1) 入口：优先验签 entry.jar；旧仓库回退裸 entry.json
        let fetched_entry = self.fetch_entry_verified(client, base, expected_fp).await?;
        let entry = fetched_entry.as_ref().map(|e| &e.entry);

        let index_name = entry
            .and_then(|e| e.index.as_ref())
            .map(|i| i.name.clone())
            .unwrap_or_else(|| "index-v2.json".to_string());
        let expected_sha256 = entry
            .and_then(|e| e.index.as_ref())
            .map(|i| i.sha256.clone())
            .unwrap_or_default();

        // 2) 索引本体（默认 index-v2.json）
        let index_url = crate::fdroid_url::join_repo(base, &index_name);
        match fetch_with_progress(client, &index_url, instance_id, None).await {
            Ok((bytes, streamed_sha)) => {
                // 完整性校验：用**下载时同趟算出**的 sha256（不再二次扫描）
                if !expected_sha256.is_empty()
                    && !streamed_sha.eq_ignore_ascii_case(&expected_sha256)
                {
                    return Err(FetchErr::nonfatal(format!(
                        "{index_name} 的 SHA-256 与 entry.json 不一致"
                    )));
                }
                let verified = !expected_sha256.is_empty();
                let sig_verified = fetched_entry
                    .as_ref()
                    .map(|e| e.signature_verified)
                    .unwrap_or(false);
                let fp = fetched_entry
                    .as_ref()
                    .map(|e| e.fingerprint.clone())
                    .unwrap_or_default();
                // 配置了指纹必须有真实签名；否则拒绝（不能只告警）
                let fingerprint_matched = check_expected_fingerprint(
                    expected_fp,
                    if sig_verified { fp.as_str() } else { "" },
                    base,
                )?;
                let head = crate::index_parse::parse_index_head(&bytes);
                let mut meta = parse_repo_meta(&head);
                if sig_verified {
                    meta.fingerprint = fp.clone();
                    if !fp.is_empty() {
                        debug_print!("{base}: 仓库指纹 {fp}（签名已验证）");
                    }
                }
                // **逐包流式解析**：不建整份索引的 Value 树（峰值内存 ≈ 单个包）
                let apps = crate::index_parse::parse_index_v2_reader(std::io::Cursor::new(&bytes))
                    .map_err(FetchErr::nonfatal)?;
                // 存下基线索引（原始字节）+ 版本号：下次可走 entry.json 的 diff 做增量更新
                // archive 不得覆盖主仓库的增量基线
                if !is_archive && self.save_index_baseline_bytes(&bytes).is_ok() {
                    if let Some(v) = entry.map(|e| e.timestamp) {
                        let _ = self.set_index_timestamp(v);
                    }
                }
                return Ok(IndexFetch {
                    apps,
                    meta,
                    verified,
                    signature_verified: sig_verified,
                    fingerprint_matched,
                });
            }
            // 索引拉取/校验失败 → 继续尝试旧格式（index-v1.jar）
            Err(e) => {
                debug_print!("{base}: 索引拉取失败 {e}");
            }
        }

        // 3) 旧格式回退：index-v1.jar（标准 v1 JSON 优先，XML 兜底）
        debug_print!("{base}: index-v2 不可用，回退 index-v1.jar");
        let resp_v1 = client
            .get(format!("{base}/index-v1.jar"))
            .send()
            .await
            .map_err(|e| FetchErr::nonfatal(format!("请求 index-v1.jar 失败: {e}")))?;
        if !resp_v1.status().is_success() {
            return Err(FetchErr::nonfatal(format!(
                "index-v1.jar 状态 {}",
                resp_v1.status()
            )));
        }
        let jar_bytes = resp_v1
            .bytes()
            .await
            .map_err(|e| FetchErr::nonfatal(format!("读取 index-v1.jar 失败: {e}")))?;
        let entry_name = v1_jar_entry_name(&jar_bytes).map_err(FetchErr::nonfatal)?;
        let (content_bytes, fingerprint, signature_verified) =
            match crate::jar_signature::verify_jar_entry(&jar_bytes, &entry_name) {
                Ok(v) => {
                    debug_print!("{base}: index-v1.jar 签名已验证，指纹 {}", v.fingerprint);
                    (v.entry_bytes, v.fingerprint, true)
                }
                Err(crate::jar_signature::JarVerifyError::Unsigned) => {
                    if !expected_fp.trim().is_empty() {
                        return Err(FetchErr::fatal(
                            "index-v1.jar 未签名，无法验证配置的仓库指纹".to_string(),
                        ));
                    }
                    let bytes =
                        read_jar_entry_bytes(&jar_bytes, &entry_name).map_err(FetchErr::nonfatal)?;
                    (bytes, String::new(), false)
                }
                Err(crate::jar_signature::JarVerifyError::Invalid(e)) => {
                    return Err(FetchErr::fatal(format!(
                        "index-v1.jar 签名校验失败: {e}"
                    )));
                }
            };
        let fingerprint_matched = check_expected_fingerprint(
            expected_fp,
            if signature_verified {
                fingerprint.as_str()
            } else {
                ""
            },
            base,
        )?;
        let (apps, mut meta) =
            self.parse_index_v1_content(&entry_name, &content_bytes).map_err(FetchErr::nonfatal)?;
        meta.fingerprint = fingerprint;
        Ok(IndexFetch {
            apps,
            meta,
            verified: false,
            signature_verified,
            fingerprint_matched,
        })
    }

    /// 写入仓库元信息与镜像列表（kv 表：缓存性质，可随时重建）
    #[allow(dead_code)]
    fn save_repo_meta(
        &self,
        meta: &RepoMeta,
        resolved_url: &str,
        verified: bool,
    ) -> Result<(), String> {
        self.save_repo_meta_status(
            meta,
            resolved_url,
            verified,
            !meta.fingerprint.is_empty(),
            None,
        )
    }

    /// 写入仓库元信息（带信任链状态）；空字符串/空 mirrors 不覆盖已有非空值。
    fn save_repo_meta_status(
        &self,
        meta: &RepoMeta,
        resolved_url: &str,
        verified: bool,
        signature_verified: bool,
        fingerprint_matched: Option<bool>,
    ) -> Result<(), String> {
        let conn = self
            .db
            .lock()
            .map_err(|e| format!("Failed to lock database: {e}"))?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS repo_meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)",
        )
        .map_err(|e| format!("创建 repo_meta 失败: {e}"))?;
        let mut existing: std::collections::HashMap<String, String> =
            std::collections::HashMap::new();
        if let Ok(mut stmt) = conn.prepare("SELECT k, v FROM repo_meta") {
            if let Ok(rows) = stmt.query_map([], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            }) {
                for row in rows.flatten() {
                    existing.insert(row.0, row.1);
                }
            }
        }
        let keep_nonempty = |key: &str, val: String| -> String {
            if val.is_empty() {
                if let Some(old) = existing.get(key) {
                    if !old.is_empty() {
                        return old.clone();
                    }
                }
            }
            val
        };
        let name = keep_nonempty("name", meta.name.clone());
        let description = keep_nonempty("description", meta.description.clone());
        let icon = keep_nonempty("icon", meta.icon.clone());
        let fingerprint = keep_nonempty("fingerprint", meta.fingerprint.clone());
        let topic_resolved = keep_nonempty("resolved_url", resolved_url.to_string());
        let mirrors_json = if meta.mirrors.is_empty() {
            existing
                .get("mirrors")
                .filter(|s| !s.is_empty() && s.as_str() != "[]")
                .cloned()
                .unwrap_or_else(|| "[]".to_string())
        } else {
            serde_json::to_string(&meta.mirrors).unwrap_or_else(|_| "[]".into())
        };
        let timestamp = if meta.timestamp == 0 {
            existing
                .get("timestamp")
                .and_then(|s| s.parse::<i64>().ok())
                .filter(|v| *v != 0)
                .map(|v| v.to_string())
                .unwrap_or_else(|| "0".to_string())
        } else {
            meta.timestamp.to_string()
        };
        let signature_verified_s = if signature_verified { "1" } else { "0" };
        let fingerprint_matched_s = match fingerprint_matched {
            Some(true) => "1",
            Some(false) => "0",
            None => "",
        };
        let rows = [
            ("resolved_url", topic_resolved),
            ("name", name),
            ("description", description),
            ("icon", icon),
            ("timestamp", timestamp),
            ("mirrors", mirrors_json),
            ("verified", if verified { "1" } else { "0" }.to_string()),
            // 仓库真实指纹（签名密钥）→ 供 Dart 侧自动回填与"同源判定"
            ("fingerprint", fingerprint),
            ("signature_verified", signature_verified_s.to_string()),
            ("fingerprint_matched", fingerprint_matched_s.to_string()),
        ];
        for (k, v) in rows {
            conn.execute(
                "INSERT INTO repo_meta (k, v) VALUES (?1, ?2)
                 ON CONFLICT(k) DO UPDATE SET v = excluded.v",
                rusqlite::params![k, v],
            )
            .map_err(|e| format!("写入 repo_meta 失败: {e}"))?;
        }
        Ok(())
    }

    /// 从当前 repo_meta 还原 RepoMeta（UpToDate 时保留已有元信息用）
    fn current_repo_meta(&self) -> RepoMeta {
        let Ok(v) = self.get_repo_meta() else {
            return RepoMeta::default();
        };
        RepoMeta {
            fingerprint: v
                .get("fingerprint")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string(),
            name: v
                .get("name")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string(),
            description: v
                .get("description")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string(),
            icon: v
                .get("icon")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string(),
            timestamp: v.get("timestamp").and_then(|x| x.as_i64()).unwrap_or(0),
            mirrors: v
                .get("mirrors")
                .and_then(|x| x.as_array())
                .map(|a| {
                    a.iter()
                        .filter_map(|m| m.as_str().map(|s| s.to_string()))
                        .collect()
                })
                .unwrap_or_default(),
        }
    }

    /// 读取仓库元信息（含镜像列表与完整性校验结果）
    pub fn get_repo_meta(&self) -> Result<serde_json::Value, String> {
        let conn = self
            .db
            .lock()
            .map_err(|e| format!("Failed to lock database: {e}"))?;
        let mut map = serde_json::Map::new();
        let Ok(mut stmt) = conn.prepare("SELECT k, v FROM repo_meta") else {
            return Ok(serde_json::Value::Object(map));
        };
        let rows = stmt
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
            .map_err(|e| format!("读取 repo_meta 失败: {e}"))?;
        for row in rows.flatten() {
            let (k, v) = row;
            if k == "mirrors" {
                // 先按 JSON 解析（mirrors 是数组），失败则保留原始字符串
                // （name/description/fingerprint 都是普通字符串，不能被吞成 []）
                map.insert(
                    k,
                    serde_json::from_str(&v).unwrap_or(serde_json::Value::String(v.clone())),
                );
            } else if k == "timestamp" || k == "index_timestamp" {
                map.insert(k, serde_json::json!(v.parse::<i64>().unwrap_or(0)));
            } else if k == "fail_count" {
                map.insert(k, serde_json::json!(v.parse::<i64>().unwrap_or(0)));
            } else if k == "verified"
                || k == "signature_verified"
                || k == "archive_verified"
                || k == "archive_signature_verified"
            {
                map.insert(k, serde_json::json!(v == "1"));
            } else if k == "archive_mirrors"
                || k == "archive_mirror_count"
                || k == "archive_timestamp"
                || k == "archive_updated_apps"
            {
                let parsed = if k == "archive_mirrors" {
                    serde_json::from_str(&v).unwrap_or(serde_json::Value::String(v.clone()))
                } else {
                    serde_json::json!(v.parse::<i64>().unwrap_or(0))
                };
                map.insert(k, parsed);
            } else if k == "fingerprint_matched" {
                map.insert(
                    k,
                    if v == "1" {
                        serde_json::json!(true)
                    } else if v == "0" {
                        serde_json::json!(false)
                    } else {
                        serde_json::Value::Null
                    },
                );
            } else {
                map.insert(k, serde_json::json!(v));
            }
        }
        Ok(serde_json::Value::Object(map))
    }

    /// 读取上次成功记录下来的镜像列表（repo_meta.mirrors）
    fn load_cached_mirrors(&self) -> Vec<String> {
        let Ok(conn) = self.db.lock() else {
            return Vec::new();
        };
        let Ok(mut stmt) = conn.prepare("SELECT v FROM repo_meta WHERE k = 'mirrors'") else {
            return Vec::new();
        };
        let list: Option<String> = stmt.query_row([], |r| r.get(0)).ok();
        list.and_then(|v| serde_json::from_str::<Vec<String>>(&v).ok())
            .unwrap_or_default()
    }

    /// 连续失败 +1（并记录最后一次错误摘要）
    fn bump_fail_count(&self, err: &str) {
        let Ok(conn) = self.db.lock() else { return };
        let _ = conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS repo_meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)",
        );
        let cur: i64 = conn
            .prepare("SELECT v FROM repo_meta WHERE k = 'fail_count'")
            .and_then(|mut s| s.query_row([], |r| r.get::<_, String>(0)))
            .ok()
            .and_then(|v| v.parse::<i64>().ok())
            .unwrap_or(0);
        let summary: String = err.chars().take(200).collect();
        let _ = conn.execute(
            "INSERT INTO repo_meta (k, v) VALUES ('fail_count', ?1)
             ON CONFLICT(k) DO UPDATE SET v = excluded.v",
            rusqlite::params![(cur + 1).to_string()],
        );
        let _ = conn.execute(
            "INSERT INTO repo_meta (k, v) VALUES ('last_error', ?1)
             ON CONFLICT(k) DO UPDATE SET v = excluded.v",
            rusqlite::params![summary],
        );
    }

    /// 成功后清零连续失败计数
    fn reset_fail_count(&self) {
        let Ok(conn) = self.db.lock() else { return };
        let _ = conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS repo_meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)",
        );
        let _ = conn.execute(
            "INSERT INTO repo_meta (k, v) VALUES ('fail_count', '0')
             ON CONFLICT(k) DO UPDATE SET v = excluded.v",
            [],
        );
    }

    /// 从索引 JSON 提取仓库元信息（repo 头部 + 镜像列表）
    fn parse_index_v2_value(&self, json: &serde_json::Value) -> Result<Vec<AppInfo>, String> {
        let mut apps = Vec::new();
        if let Some(packages) = json.get("packages").and_then(|v| v.as_object()) {
            for (package_name, package_data) in packages {
                if let Ok(app_info) = AppInfo::from_json_value_v2(package_name, package_data) {
                    apps.push(app_info);
                }
            }
        }
        Ok(apps)
    }

    /// 解析 index-v1.jar 内容：优先标准 `index-v1.json`，XML 最后兜底
    #[allow(dead_code)]
    fn parse_index_v1_jar(
        &self,
        jar_bytes: &[u8],
    ) -> Result<(Vec<AppInfo>, RepoMeta), String> {
        let entry_name = v1_jar_entry_name(jar_bytes)?;
        let bytes = read_jar_entry_bytes(jar_bytes, &entry_name)?;
        self.parse_index_v1_content(&entry_name, &bytes)
    }

    fn parse_index_v1_content(
        &self,
        entry_name: &str,
        bytes: &[u8],
    ) -> Result<(Vec<AppInfo>, RepoMeta), String> {
        if entry_name.to_ascii_lowercase().ends_with(".json") {
            parse_index_v1_json(bytes)
        } else {
            let xml_str = std::str::from_utf8(bytes)
                .map_err(|e| format!("Failed to parse XML UTF-8: {e}"))?;
            let apps = self.parse_index_v1_xml_simple(xml_str)?;
            Ok((apps, RepoMeta::default()))
        }
    }

    /// 解析 index-v1 XML 内容
    ///
    /// 流式 XML 解析（quick-xml），正确处理任意布局（紧凑单行/多行缩进/混合），
    /// 替代旧的手写字符串切片解析——后者在 `</id>` 先于 `<id>` 出现的行上会
    /// 触发 slice 越界 panic（begin > end），panic hook 符号化在 Android 上
    /// 二次崩溃为 SIGSEGV（真机崩溃根因）。
    pub(crate) fn parse_index_v1_xml_simple(&self, xml: &str) -> Result<Vec<AppInfo>, String> {
        debug_print!("Parsing index-v1 XML, length: {}", xml.len());

        let mut reader = quick_xml::Reader::from_str(xml);
        let mut buf = Vec::new();

        let mut apps: Vec<AppInfo> = Vec::new();
        let mut pkg_name = String::new();
        let mut name = String::new();
        let mut summary = String::new();
        let mut icon = String::new();
        let mut description = String::new();
        let mut author: Option<String> = None;
        let mut license: Option<String> = None;
        let mut source: Option<String> = None;
        let mut web: Option<String> = None;
        let mut added: Option<i64> = None;
        let mut last_updated: Option<i64> = None;
        let mut categories: Vec<String> = Vec::new();
        let mut in_application = false;
        // F-Droid index-v1 里 <name>/<summary>/<icon> 等字段可能嵌在 <localized> 里，
        // 只在 application 直接子节点收集，localized 内跳过（避免多语言互相覆盖）。
        let mut in_localized = false;
        let mut text = String::new();

        // <package> 版本子元素
        let mut in_package = false;
        let mut pkg_version = String::new();
        let mut pkg_code = String::new();
        let mut pkg_apk = String::new();
        let mut pkg_size = String::new();
        let mut pkg_hash = String::new();
        let mut pkg_native: Vec<String> = Vec::new();
        let mut pkg_added: Option<i64> = None;
        let mut pkg_min: Option<i64> = None;
        let mut pkg_target: Option<i64> = None;
        let mut versions_map: serde_json::Map<String, serde_json::Value> =
            serde_json::Map::new();

        let make_app = |pkg_name: &str,
                        name: &str,
                        summary: &str,
                        icon: &str,
                        description: &str,
                        author: &Option<String>,
                        license: &Option<String>,
                        source: &Option<String>,
                        web: &Option<String>,
                        added: Option<i64>,
                        last_updated: Option<i64>,
                        categories: &Vec<String>,
                        versions_map: &serde_json::Map<String, serde_json::Value>|
         -> AppInfo {
            let mut meta = serde_json::Map::new();
            meta.insert("name".into(), serde_json::json!(name));
            meta.insert("summary".into(), serde_json::json!(summary));
            if !icon.is_empty() {
                meta.insert("icon".into(), serde_json::json!(icon));
            }
            if !description.is_empty() {
                meta.insert("description".into(), serde_json::json!(description));
            }
            if let Some(a) = author {
                meta.insert("authorName".into(), serde_json::json!(a));
            }
            if let Some(l) = license {
                meta.insert("license".into(), serde_json::json!(l));
            }
            if let Some(s) = source {
                meta.insert("sourceCode".into(), serde_json::json!(s));
            }
            if let Some(w) = web {
                meta.insert("webSite".into(), serde_json::json!(w));
            }
            if !categories.is_empty() {
                meta.insert("categories".into(), serde_json::json!(categories));
            }
            if let Some(t) = added {
                meta.insert("added".into(), serde_json::json!(t));
            }
            if let Some(t) = last_updated {
                meta.insert("lastUpdated".into(), serde_json::json!(t));
            }
            let versions = if versions_map.is_empty() {
                None
            } else {
                serde_json::to_string(&serde_json::Value::Object(versions_map.clone())).ok()
            };
            AppInfo {
                package_name: pkg_name.to_string(),
                name: name.to_string(),
                summary: summary.to_string(),
                icon: icon.to_string(),
                license: license.clone(),
                author_name: author.clone(),
                source_code: source.clone(),
                web_site: web.clone(),
                categories: categories.clone(),
                added,
                last_updated,
                metadata: Some(
                    serde_json::to_string(&serde_json::Value::Object(meta))
                        .unwrap_or_else(|_| "{}".to_string()),
                ),
                versions,
            }
        };

        loop {
            match reader.read_event_into(&mut buf) {
                Ok(quick_xml::events::Event::Start(e)) => {
                    let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                    match tag.as_str() {
                        "application" => {
                            in_application = true;
                            in_localized = false;
                            pkg_name.clear(); name.clear(); summary.clear(); icon.clear();
                            description.clear(); author = None; license = None;
                            source = None; web = None; added = None; last_updated = None;
                            categories.clear();
                            versions_map.clear();
                            in_package = false;
                        }
                        "localized" => { if in_application { in_localized = true; } }
                        "package" if in_application && !in_localized => {
                            in_package = true;
                            pkg_version.clear(); pkg_code.clear(); pkg_apk.clear();
                            pkg_size.clear(); pkg_hash.clear(); pkg_native.clear();
                            pkg_added = None; pkg_min = None; pkg_target = None;
                            text.clear();
                        }
                        "id" | "name" | "summary" | "icon" | "description" | "author"
                        | "license" | "source" | "web" | "added" | "lastUpdated"
                        | "category" | "version" | "code" | "apkname" | "size"
                        | "hash" | "nativecode" | "minSdk" | "targetSdk"
                        | "minsdk" | "targetsdk"
                            if in_application && !in_localized =>
                        {
                            text.clear();
                        }
                        _ => {}
                    }
                }
                Ok(quick_xml::events::Event::Text(t)) => {
                    if in_application && !in_localized {
                        if let Ok(s) = t.unescape() {
                            let s = s.trim();
                            if !s.is_empty() { text = s.to_string(); }
                        }
                    }
                }
                Ok(quick_xml::events::Event::End(e)) => {
                    let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                    // 先处理 package 内部标签
                    if in_package && !in_localized {
                        match tag.as_str() {
                            "version" => { pkg_version = text.clone(); }
                            "code" => { pkg_code = text.clone(); }
                            "apkname" => { pkg_apk = text.clone(); }
                            "size" => { pkg_size = text.clone(); }
                            "hash" => { pkg_hash = text.clone(); }
                            "nativecode" => {
                                for part in text.split(',') {
                                    let p = part.trim();
                                    if !p.is_empty() {
                                        pkg_native.push(p.to_string());
                                    }
                                }
                            }
                            "added" => {
                                if let Ok(ts) = text.trim().parse::<i64>() {
                                    pkg_added = Some(if ts > 10_000_000_000 { ts / 1000 } else { ts });
                                }
                            }
                            "minSdk" | "minsdk" => { pkg_min = text.trim().parse::<i64>().ok(); }
                            "targetSdk" | "targetsdk" => { pkg_target = text.trim().parse::<i64>().ok(); }
                            "package" => {
                                let code = pkg_code.trim().parse::<i64>().unwrap_or(0);
                                if code > 0 {
                                    let mut file = serde_json::Map::new();
                                    file.insert("name".into(), serde_json::json!(pkg_apk));
                                    file.insert(
                                        "size".into(),
                                        serde_json::json!(pkg_size.trim().parse::<i64>().unwrap_or(0)),
                                    );
                                    if !pkg_hash.is_empty() {
                                        file.insert("sha256".into(), serde_json::json!(pkg_hash));
                                    }
                                    let mut manifest = serde_json::Map::new();
                                    manifest.insert("versionCode".into(), serde_json::json!(code));
                                    manifest.insert(
                                        "versionName".into(),
                                        serde_json::json!(pkg_version),
                                    );
                                    if pkg_min.is_some() || pkg_target.is_some() {
                                        let mut sdk = serde_json::Map::new();
                                        if let Some(m) = pkg_min {
                                            sdk.insert("minSdkVersion".into(), serde_json::json!(m));
                                        }
                                        if let Some(t) = pkg_target {
                                            sdk.insert("targetSdkVersion".into(), serde_json::json!(t));
                                        }
                                        manifest.insert(
                                            "usesSdk".into(),
                                            serde_json::Value::Object(sdk),
                                        );
                                    }
                                    if !pkg_native.is_empty() {
                                        manifest.insert(
                                            "nativecode".into(),
                                            serde_json::json!(pkg_native),
                                        );
                                    }
                                    let mut ver = serde_json::Map::new();
                                    ver.insert("file".into(), serde_json::Value::Object(file));
                                    ver.insert(
                                        "manifest".into(),
                                        serde_json::Value::Object(manifest),
                                    );
                                    if let Some(a) = pkg_added {
                                        ver.insert("added".into(), serde_json::json!(a));
                                    }
                                    versions_map.insert(
                                        code.to_string(),
                                        serde_json::Value::Object(ver),
                                    );
                                }
                                in_package = false;
                                pkg_version.clear(); pkg_code.clear(); pkg_apk.clear();
                                pkg_size.clear(); pkg_hash.clear(); pkg_native.clear();
                                pkg_added = None; pkg_min = None; pkg_target = None;
                                text.clear();
                                buf.clear();
                                continue;
                            }
                            _ => {}
                        }
                    }
                    match tag.as_str() {
                        "application" => {
                            if in_application {
                                if !pkg_name.is_empty() {
                                    apps.push(make_app(
                                        &pkg_name, &name, &summary, &icon, &description,
                                        &author, &license, &source, &web, added,
                                        last_updated, &categories, &versions_map,
                                    ));
                                }
                                in_application = false;
                                in_package = false;
                                pkg_name.clear(); name.clear(); summary.clear(); icon.clear();
                                description.clear(); author = None; license = None;
                                source = None; web = None; added = None; last_updated = None;
                                categories.clear();
                                versions_map.clear();
                            }
                        }
                        "localized" => { in_localized = false; }
                        "id" if in_application && !in_localized && !in_package => { pkg_name = text.clone(); }
                        "name" if in_application && !in_localized && !in_package => { name = text.clone(); }
                        "summary" if in_application && !in_localized && !in_package => { summary = text.clone(); }
                        "icon" if in_application && !in_localized && !in_package => { icon = text.clone(); }
                        "description" if in_application && !in_localized && !in_package => { description = text.clone(); }
                        "author" if in_application && !in_localized && !in_package => { author = Some(text.clone()); }
                        "license" if in_application && !in_localized && !in_package => { license = Some(text.clone()); }
                        "source" if in_application && !in_localized && !in_package => { source = Some(text.clone()); }
                        "web" if in_application && !in_localized && !in_package => { web = Some(text.clone()); }
                        "added" if in_application && !in_localized && !in_package => {
                            if let Ok(ts) = text.trim().parse::<i64>() {
                                added = Some(if ts > 10_000_000_000 { ts / 1000 } else { ts });
                            }
                        }
                        "lastUpdated" if in_application && !in_localized && !in_package => {
                            if let Ok(ts) = text.trim().parse::<i64>() {
                                last_updated = Some(if ts > 10_000_000_000 { ts / 1000 } else { ts });
                            }
                        }
                        "category" if in_application && !in_localized && !in_package => {
                            let cat = text.trim().to_string();
                            if !cat.is_empty() { categories.push(cat); }
                        }
                        _ => {}
                    }
                }
                Ok(quick_xml::events::Event::Eof) => {
                    // 容错：畸形 XML 可能丢失 </application> End 事件，EOF 时 flush
                    if in_application && !pkg_name.is_empty() {
                        apps.push(make_app(
                            &pkg_name, &name, &summary, &icon, &description,
                            &author, &license, &source, &web, added,
                            last_updated, &categories, &versions_map,
                        ));
                    }
                    break;
                }
                Err(e) => {
                    debug_print!("index-v1 XML event error: {e}");
                    buf.clear();
                    continue;
                }
                _ => {}
            }
            buf.clear();
        }

        debug_print!("Parsed {} apps from index-v1", apps.len());
        Ok(apps)
    }

    pub fn save_apps(&self, apps: &[AppInfo]) -> Result<i32, String> {
        let conn = self.db.lock()
            .map_err(|e| format!("Failed to lock database: {}", e))?;

        let tx = conn.unchecked_transaction()
            .map_err(|e| format!("Failed to begin transaction: {}", e))?;

        let mut count = 0;

        for app in apps {
            match self.insert_app(&tx, app) {
                Ok(_) => count += 1,
                Err(e) => {
                    eprintln!("Warning: Failed to insert app {}: {}", app.package_name, e);
                }
            }
        }

        tx.commit()
            .map_err(|e| format!("Failed to commit: {}", e))?;

        Ok(count)
    }

    /// 插入单个应用到数据库
    fn insert_app(&self, tx: &Connection, app: &AppInfo) -> SqliteResult<()> {
        tx.execute(
            "INSERT OR REPLACE INTO apps (
                package_name, name, summary, icon, license, author_name,
                source_code, web_site, categories, added, last_updated,
                metadata, versions
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
            [
                &app.package_name as &dyn ToSql,
                &app.name as &dyn ToSql,
                &app.summary as &dyn ToSql,
                &app.icon as &dyn ToSql,
                &app.license.as_deref() as &dyn ToSql,
                &app.author_name.as_deref() as &dyn ToSql,
                &app.source_code.as_deref() as &dyn ToSql,
                &app.web_site.as_deref() as &dyn ToSql,
                &app.categories.join(",") as &dyn ToSql,
                &app.added as &dyn ToSql,
                &app.last_updated as &dyn ToSql,
                &app.metadata.as_deref() as &dyn ToSql,
                &app.versions.as_deref() as &dyn ToSql,
            ],
        )?;
        Ok(())
    }

    /// 获取应用数量
    pub fn get_app_count(&self) -> Result<i32, String> {
        let conn = self.db.lock()
            .map_err(|e| format!("Failed to lock database: {}", e))?;

        let count: i64 = conn.query_row(
            "SELECT COUNT(*) FROM apps",
            [],
            |row| row.get(0),
        ).map_err(|e| format!("Query failed: {}", e))?;

        Ok(count as i32)
    }

    /// 资源基址：**镜像优先后真正生效的地址**（下载时记录为 resolved_url）
    ///
    /// 所有网络资源（索引/图标/截图）都必须与索引走同一个可达地址：
    /// 国内直连 f-droid.org 会连接超时，只有镜像可达。
    fn asset_base(&self) -> String {
        if let Ok(meta) = self.get_repo_meta() {
            if let Some(v) = meta.get("resolved_url").and_then(|v| v.as_str()) {
                if !v.is_empty() {
                    return v.trim_end_matches('/').to_string();
                }
            }
        }
        String::new()
    }

    /// 出口统一绝对化：icon / metadata 资源 / versions 里的 APK 文件名 → 绝对地址
    ///
    /// 在**读取时**解析而非写库时，因为镜像偏好会变（基址 = resolved_url，随下载更新）。
    fn absolutize_apps(&self, apps: &mut [AppInfo], base: &str) {
        if base.is_empty() {
            return;
        }
        for a in apps.iter_mut() {
            if !a.icon.is_empty() {
                a.icon = join_repo_url(base, &normalize_asset_path(&a.icon));
            }
            if let Some(meta) = a.metadata.clone() {
                a.metadata = Some(rewrite_metadata_assets(base, &meta));
            }
            if let Some(vs) = a.versions.clone() {
                a.versions = Some(rewrite_versions_assets(base, &vs));
            }
        }
    }

    /// 搜索应用（两步查询）
    ///
    /// ① 只在覆盖索引上取 `package_name`（不读大 JSON），② 按主键取 13 列并按①的顺序重排。
    /// 集合与顺序与旧的单查询实现一致（新增 `package_name` 作为同名 tie-break）。
    pub fn search_apps(&self, keyword: &str, limit: i32) -> Result<Vec<AppInfo>, String> {
        // ★ 必须在**锁外**取资源基址：asset_base() 内部同样会 self.db.lock()，
        //   而 std::sync::Mutex 不可重入 —— 持锁调用会**自死锁**
        //   （真机表现：搜索一直转圈、后续流程全卡住）
        let base = self.asset_base();

        let conn = self.db.lock()
            .map_err(|e| format!("Failed to lock database: {}", e))?;

        let pattern = format!("%{}%", keyword);
        // 防御性钳制：负数 limit 交给 SQLite 会被当作"无限制"，这里显式归零保持既有语义
        let limit = limit.max(0);

        // ① 覆盖索引取主键（LIKE 语义不变：?1 未转义）
        let package_names: Vec<String> = {
            let mut stmt = conn
                .prepare(SEARCH_KEYS_SQL)
                .map_err(|e| format!("Failed to prepare query: {}", e))?;
            let rows = stmt
                .query_map(rusqlite::params![&pattern, limit], |row| {
                    row.get::<_, String>(0)
                })
                .map_err(|e| format!("Query failed: {}", e))?;
            rows.collect::<SqliteResult<Vec<_>>>()
                .map_err(|e| format!("Failed to collect results: {}", e))?
        };

        // ② 按主键取 13 列，并按①的顺序重排
        let mut apps = select_apps_by_packages(&conn, &package_names)?;

        self.absolutize_apps(&mut apps, &base);

        Ok(apps)
    }

    /// 主键精确查（`package_name` 是 TEXT PRIMARY KEY → `sqlite_autoindex_apps_1`）
    ///
    /// 替代「模糊搜索 + LIMIT 50 后 find」：那种路径在命中行被截断时会**静默返回 None**。
    pub fn get_app_by_package(&self, package_name: &str) -> Result<Option<AppInfo>, String> {
        // 同样：资源基址必须在锁外取（Mutex 不可重入）
        let base = self.asset_base();

        let conn = self.db.lock()
            .map_err(|e| format!("Failed to lock database: {}", e))?;

        let sql = app_by_package_sql();
        let mut stmt = conn
            .prepare(&sql)
            .map_err(|e| format!("Failed to prepare query: {}", e))?;
        let mut rows = stmt
            .query_map(rusqlite::params![package_name], app_from_row)
            .map_err(|e| format!("Query failed: {}", e))?;
        let found = match rows.next() {
            Some(row) => Some(row.map_err(|e| format!("Failed to read app: {}", e))?),
            None => None,
        };
        drop(rows);
        drop(stmt);

        let mut apps: Vec<AppInfo> = found.into_iter().collect();
        self.absolutize_apps(&mut apps, &base);

        Ok(apps.pop())
    }

    /// 批量图标查询（首页每页一次）：按 500 个包名分块，只返回 icon 非空的行，
    /// 输出顺序与 `package_names` 输入顺序一致（`IN (...)` 本身无序）。
    ///
    /// ★ 出口绝对化必须与 [Self::get_app_by_package] / [Self::search_apps] 用**同一个基址**
    /// （= `resolved_url`，即镜像优先后真正可达的地址），否则"首页图标 ≡ 详情页图标"不成立：
    /// 首页会指向不可达的主源，详情页却指向镜像。
    pub fn get_app_icons(&self, package_names: &[String]) -> Result<Vec<(String, String)>, String> {
        if package_names.is_empty() {
            return Ok(Vec::new());
        }

        // 必须在**锁外**取资源基址：asset_base() 内部同样会 self.db.lock()，
        // std::sync::Mutex 不可重入 —— 持锁调用会自死锁。
        let base = self.asset_base();

        let conn = self.db.lock()
            .map_err(|e| format!("Failed to lock database: {}", e))?;

        let mut found: std::collections::HashMap<String, String> =
            std::collections::HashMap::with_capacity(package_names.len());
        for chunk in package_names.chunks(APP_ICON_CHUNK_SIZE) {
            for (package_name, icon) in query_icons_chunk(&conn, chunk)? {
                found.insert(package_name, icon);
            }
        }

        Ok(package_names
            .iter()
            .filter_map(|package_name| {
                found.get(package_name).map(|icon| {
                    // 与 [Self::absolutize_apps] 的 icon 分支逐字节一致；无基址时保留原值
                    let icon = if base.is_empty() {
                        icon.clone()
                    } else {
                        join_repo_url(&base, &normalize_asset_path(icon))
                    };
                    (package_name.clone(), icon)
                })
            })
            .collect())
    }

    /// 清空所有应用数据
    // ══ 增量更新（index-v2 entry.json + RFC 7396 diff）══

    /// 基线索引缓存文件（gzip；与库文件同目录）
    fn baseline_path(&self) -> String {
        format!("{}.index.json.gz", self.db_path)
    }

    /// 读取本地基线索引（解压 + 解析）；不存在/损坏返回 None
    fn load_index_baseline(&self) -> Option<serde_json::Value> {
        let raw = std::fs::read(self.baseline_path()).ok()?;
        let mut decoder = flate2::read::GzDecoder::new(&raw[..]);
        let mut out = Vec::new();
        std::io::Read::read_to_end(&mut decoder, &mut out).ok()?;
        serde_json::from_slice(&out).ok()
    }

    /// 写回基线索引（**直接用下载到的原始字节** gzip 落盘）
    ///
    /// 相比 `save_index_baseline(&Value)`：省掉「Value 序列化回字节」这一份全量内存拷贝。
    /// 两种写法的**内容等价**（都是同一份索引 JSON），RFC 7396 合并对格式不敏感。
    fn save_index_baseline_bytes(&self, bytes: &[u8]) -> Result<(), String> {
        use flate2::write::GzEncoder;
        use flate2::Compression;
        let mut enc = GzEncoder::new(Vec::new(), Compression::fast());
        std::io::Write::write_all(&mut enc, bytes).map_err(|e| format!("压缩索引失败: {e}"))?;
        let gz = enc.finish().map_err(|e| format!("压缩索引失败: {e}"))?;
        std::fs::write(self.baseline_path(), gz).map_err(|e| format!("写入基线索引失败: {e}"))
    }

    /// 写回基线索引（gzip 存盘，供下次增量更新使用）
    fn save_index_baseline(&self, index: &serde_json::Value) -> Result<(), String> {
        use flate2::write::GzEncoder;
        use flate2::Compression;
        let bytes = serde_json::to_vec(index).map_err(|e| format!("序列化索引失败: {e}"))?;
        let mut enc = GzEncoder::new(Vec::new(), Compression::fast());
        std::io::Write::write_all(&mut enc, &bytes).map_err(|e| format!("压缩索引失败: {e}"))?;
        let gz = enc.finish().map_err(|e| format!("压缩索引失败: {e}"))?;
        std::fs::write(self.baseline_path(), gz).map_err(|e| format!("写入基线索引失败: {e}"))
    }

    /// 本地已应用的索引版本（0 = 无基线）
    fn index_timestamp(&self) -> i64 {
        self.get_repo_meta()
            .ok()
            .and_then(|v| v.get("index_timestamp").and_then(|x| x.as_i64()))
            .unwrap_or(0)
    }

    fn set_index_timestamp(&self, timestamp: i64) -> Result<(), String> {
        let conn = self.db.lock().map_err(|e| format!("锁失败: {e}"))?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS repo_meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)",
        )
        .map_err(|e| format!("创建 repo_meta 失败: {e}"))?;
        conn.execute(
            "INSERT INTO repo_meta (k, v) VALUES (?1, ?2)
             ON CONFLICT(k) DO UPDATE SET v = excluded.v",
            rusqlite::params!["index_timestamp", timestamp.to_string()],
        )
        .map_err(|e| format!("写入索引版本失败: {e}"))?;
        Ok(())
    }

    /// 尝试增量更新：用 `entry.json` 的单级 diff 把本地基线索引补到最新。
    ///
    /// 关键事实（真机 `entry.json` 实测，别再按直觉写）：
    /// - `entry.version` 是**索引格式版本**（恒为 20002），**不是**仓库单调版本
    /// - `diffs` 的键是**上一个索引的 timestamp** → 基线应为本地已应用索引的 timestamp
    /// - `entry.index.name` / `diffs[].name` 带前导 `/` → 用 `join_repo` 拼接
    ///
    /// 返回 `Fallback` 表示"需要回退全量下载"（无基线 / 无匹配 diff / 校验失败 / 超体积保护）。
    /// 返回 `Err(FetchErr { fatal: true, .. })` 表示签名/指纹信任链失败，必须中止且不得写库。
    async fn try_incremental(
        &self,
        client: &reqwest::Client,
        base: &str,
        instance_id: u64,
        expected_fp: &str,
    ) -> Result<IncrementalOutcome, FetchErr> {
        let baseline_ts = self.index_timestamp();
        if baseline_ts <= 0 {
            return Ok(IncrementalOutcome::Fallback); // 无基线：只能全量
        }

        // 优先通过 entry.jar 验签拿到 entry.json 与指纹；旧仓库回退裸 entry.json
        let fetched = match self.fetch_entry_verified(client, base, expected_fp).await? {
            Some(f) => f,
            None => return Ok(IncrementalOutcome::Fallback),
        };
        // 配置了指纹却拿不到已验签入口时，交给全量路径尝试（可能回退签名 v1 jar）
        if !expected_fp.trim().is_empty() && !fetched.signature_verified {
            return Ok(IncrementalOutcome::Fallback);
        }
        let entry = &fetched.entry;

        // 已是最新：本地时间戳与 entry 一致 → 不下载、不重写数据
        if entry.timestamp != 0 && entry.timestamp == baseline_ts {
            let current_meta_value = self.get_repo_meta().ok();
            let existing_verified = current_meta_value
                .as_ref()
                .and_then(|v| v.get("verified").and_then(|x| x.as_bool()))
                .unwrap_or(false);
            let existing_url = current_meta_value
                .as_ref()
                .and_then(|v| v.get("resolved_url").and_then(|x| x.as_str()))
                .unwrap_or("")
                .to_string();
            let mut meta = self.current_repo_meta();
            if meta.fingerprint.is_empty()
                && fetched.signature_verified
                && !fetched.fingerprint.is_empty()
            {
                meta.fingerprint = fetched.fingerprint.clone();
            }
            let resolved_url = if existing_url.is_empty() {
                base.to_string()
            } else {
                existing_url
            };
            return Ok(IncrementalOutcome::UpToDate {
                meta,
                verified: existing_verified,
                signature_verified: fetched.signature_verified,
                fingerprint_matched: fetched.fingerprint_matched,
                resolved_url,
            });
        }
        // 用本地 timestamp 去 diffs 里找**单级**差异（不是按版本号逐级链）
        let Some((_, diff_ref)) = pick_diff(baseline_ts, entry) else {
            return Ok(IncrementalOutcome::Fallback);
        };
        let diff_url = crate::fdroid_url::join_repo(base, &diff_ref.name);

        let Some(mut index) = self.load_index_baseline() else {
            return Ok(IncrementalOutcome::Fallback); // 本地无基线索引
        };
        let baseline_bytes = serde_json::to_vec(&index).map(|v| v.len()).unwrap_or(0);
        if baseline_bytes > MAX_INCREMENTAL_BASELINE_BYTES {
            debug_print!(
                "增量：基线索引过大（{}MB），回退全量",
                baseline_bytes / 1024 / 1024
            );
            return Ok(IncrementalOutcome::Fallback);
        }

        let (diff_bytes, diff_sha) =
            match fetch_with_progress(client, &diff_url, instance_id, None).await {
                Ok(v) => v,
                Err(e) => {
                    debug_print!("增量：拉取 diff 失败 {diff_url} -> {e}");
                    return Ok(IncrementalOutcome::Fallback);
                }
            };
        if !diff_ref.sha256.is_empty() && !diff_sha.eq_ignore_ascii_case(&diff_ref.sha256) {
            debug_print!("增量：diff 校验失败 {diff_url}");
            return Ok(IncrementalOutcome::Fallback);
        }
        let diff_verified = !diff_ref.sha256.is_empty();
        let patch: serde_json::Value = match serde_json::from_slice(&diff_bytes) {
            Ok(v) => v,
            Err(e) => {
                debug_print!("增量：diff 解析失败 -> {e}");
                return Ok(IncrementalOutcome::Fallback);
            }
        };
        crate::merge_patch::apply(&mut index, &patch);

        // 合并后的索引是完整视图：省的是**带宽**，CPU 与全量一致
        let apps = match self.parse_index_v2_value(&index) {
            Ok(a) => a,
            Err(e) => {
                debug_print!("增量：合并索引解析失败 -> {e}");
                return Ok(IncrementalOutcome::Fallback);
            }
        };
        let existing_meta = self.current_repo_meta();
        let mut meta = parse_repo_meta(&index);
        // 增量视图缺失元信息字段时保留既有值
        if meta.name.is_empty() {
            meta.name = existing_meta.name;
        }
        if meta.description.is_empty() {
            meta.description = existing_meta.description;
        }
        if meta.icon.is_empty() {
            meta.icon = existing_meta.icon;
        }
        if meta.mirrors.is_empty() {
            meta.mirrors = existing_meta.mirrors;
        }
        if meta.timestamp == 0 {
            meta.timestamp = existing_meta.timestamp;
        }
        // 保留既有真实指纹；仅当既有为空时用本次 entry.jar 验签结果回填
        meta.fingerprint = if !existing_meta.fingerprint.is_empty() {
            existing_meta.fingerprint
        } else if fetched.signature_verified && !fetched.fingerprint.is_empty() {
            fetched.fingerprint.clone()
        } else {
            String::new()
        };
        let count = match self.save_apps(&apps) {
            Ok(c) => c,
            Err(e) => {
                debug_print!("增量：入库失败 -> {e}");
                return Ok(IncrementalOutcome::Fallback);
            }
        };
        // 基线换成 entry 的 timestamp：下次就靠它找 diff
        let new_baseline = if entry.timestamp != 0 {
            entry.timestamp
        } else {
            baseline_ts
        };
        if self.save_index_baseline(&index).is_err()
            || self.set_index_timestamp(new_baseline).is_err()
        {
            return Ok(IncrementalOutcome::Fallback);
        }
        self.reset_fail_count();

        debug_print!(
            "增量更新成功：ts {} → {}（1 级 diff，{} 个应用）",
            baseline_ts,
            new_baseline,
            count
        );
        Ok(IncrementalOutcome::Applied(IndexFetch {
            apps,
            meta,
            verified: diff_verified,
            signature_verified: fetched.signature_verified,
            fingerprint_matched: fetched.fingerprint_matched,
        }))
    }

    /// 把 archive 索引里的 versions 按 versionCode 合并进主仓库已有应用。
    /// - 只更新 apps 表中已存在的包（不插入已下架应用，避免污染主列表）
    /// - 主仓库同 versionCode 优先，archive 只补充缺失版本
    /// - 不触碰主元数据列（name/summary/icon/license/metadata 等）
    fn merge_archive_apps(&self, apps: &[AppInfo]) -> Result<i32, String> {
        use rusqlite::OptionalExtension;
        let conn = self
            .db
            .lock()
            .map_err(|e| format!("Failed to lock database: {e}"))?;
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| format!("Failed to begin transaction: {e}"))?;
        let mut updated = 0i32;
        for app in apps {
            let Some(archive_versions) = app.versions.as_deref() else {
                continue;
            };
            let existing: Option<Option<String>> = tx
                .query_row(
                    "SELECT versions FROM apps WHERE package_name = ?1",
                    rusqlite::params![&app.package_name],
                    |row| row.get::<_, Option<String>>(0),
                )
                .optional()
                .map_err(|e| format!("查询主应用失败: {e}"))?;
            let Some(existing_versions) = existing else {
                continue; // 主仓库没有该应用 → 跳过
            };
            let Some(merged) =
                merge_versions_json(existing_versions.as_deref(), archive_versions)
            else {
                continue;
            };
            tx.execute(
                "UPDATE apps SET versions = ?1 WHERE package_name = ?2",
                rusqlite::params![merged, &app.package_name],
            )
            .map_err(|e| format!("更新归档版本失败: {e}"))?;
            updated += 1;
        }
        tx.commit()
            .map_err(|e| format!("Failed to commit archive merge: {e}"))?;
        Ok(updated)
    }

    /// 记录 archive 元信息到独立键，绝不覆盖主仓库 name/mirrors/fingerprint/resolved_url
    fn save_archive_meta(
        &self,
        fetch: &IndexFetch,
        resolved_url: &str,
        updated: i32,
    ) -> Result<(), String> {
        let conn = self
            .db
            .lock()
            .map_err(|e| format!("Failed to lock database: {e}"))?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS repo_meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)",
        )
        .map_err(|e| format!("创建 repo_meta 失败: {e}"))?;
        let mirrors = serde_json::to_string(&fetch.meta.mirrors).unwrap_or_else(|_| "[]".into());
        let rows = [
            ("archive_url", resolved_url.to_string()),
            ("archive_name", fetch.meta.name.clone()),
            ("archive_description", fetch.meta.description.clone()),
            ("archive_icon", fetch.meta.icon.clone()),
            ("archive_timestamp", fetch.meta.timestamp.to_string()),
            ("archive_mirrors", mirrors),
            ("archive_mirror_count", fetch.meta.mirrors.len().to_string()),
            (
                "archive_verified",
                if fetch.verified { "1" } else { "0" }.to_string(),
            ),
            (
                "archive_signature_verified",
                if fetch.signature_verified { "1" } else { "0" }.to_string(),
            ),
            ("archive_fingerprint", fetch.meta.fingerprint.clone()),
            ("archive_updated_apps", updated.to_string()),
            ("archive_last_error", String::new()),
        ];
        for (k, v) in rows {
            conn.execute(
                "INSERT INTO repo_meta (k, v) VALUES (?1, ?2)
                 ON CONFLICT(k) DO UPDATE SET v = excluded.v",
                rusqlite::params![k, v],
            )
            .map_err(|e| format!("写入 archive repo_meta 失败: {e}"))?;
        }
        Ok(())
    }

    pub fn clear_apps(&self) -> Result<i32, String> {
        let conn = self.db.lock()
            .map_err(|e| format!("Failed to lock database: {}", e))?;

        let count = conn.execute("DELETE FROM apps", [])
            .map_err(|e| format!("Failed to clear apps: {}", e))?;
        // 同时清理归档相关元信息与增量基线，避免清空后仍被判定 UpToDate / 残留旧归档
        if let Ok(mut stmt) = conn.prepare("SELECT name FROM sqlite_master WHERE type='table' AND name='repo_meta'") {
            let has_table = stmt.exists([]).unwrap_or(false);
            if has_table {
                let _ = conn.execute(
                    "DELETE FROM repo_meta WHERE k LIKE 'archive_%' OR k = 'index_timestamp'",
                    [],
                );
            }
        }
        let _ = std::fs::remove_file(self.baseline_path());
        Ok(count as i32)
    }

    /// 获取一个应用（用于调试）
    pub fn get_one_app(&self) -> Result<Option<AppInfo>, String> {
        let conn = self.db.lock()
            .map_err(|e| format!("Failed to lock database: {}", e))?;

        let mut stmt = conn.prepare(
            "SELECT package_name, name, summary, icon, license, author_name,
                    source_code, web_site, categories, added, last_updated,
                    metadata, versions
             FROM apps
             LIMIT 1"
        ).map_err(|e| format!("Failed to prepare query: {}", e))?;

        let mut apps = stmt.query_map([], |row| -> SqliteResult<AppInfo> {
            Ok(AppInfo {
                package_name: row.get(0)?,
                name: row.get(1)?,
                summary: row.get(2)?,
                icon: row.get(3)?,
                license: row.get(4)?,
                author_name: row.get(5)?,
                source_code: row.get(6)?,
                web_site: row.get(7)?,
                categories: row.get::<_, String>(8)?
                    .split(',')
                    .filter(|s| !s.is_empty())
                    .map(|s| s.to_string())
                    .collect(),
                added: row.get(9)?,
                last_updated: row.get(10)?,
                metadata: row.get(11)?,
                versions: row.get(12)?,
            })
        }).map_err(|e| format!("Query failed: {}", e))?;

        match apps.next() {
            Some(Ok(app)) => Ok(Some(app)),
            Some(Err(e)) => Err(format!("Failed to get app: {}", e)),
            None => Ok(None),
        }
    }
}


fn versions_value_to_map(value: serde_json::Value) -> std::collections::BTreeMap<String, serde_json::Value> {
    let mut out = std::collections::BTreeMap::new();
    match value {
        serde_json::Value::Object(obj) => {
            for (k, v) in obj {
                out.insert(k, v);
            }
        }
        serde_json::Value::Array(arr) => {
            for item in arr {
                let code = item
                    .pointer("/manifest/versionCode")
                    .or_else(|| item.get("versionCode"))
                    .and_then(|v| {
                        v.as_i64()
                            .or_else(|| v.as_str().and_then(|s| s.parse::<i64>().ok()))
                    });
                if let Some(code) = code {
                    if code > 0 {
                        out.insert(code.to_string(), item);
                    }
                }
            }
        }
        _ => {}
    }
    out
}

/// 合并主仓库与 archive 的 versions JSON（map key=versionCode）。
/// 主仓库同 versionCode 优先；archive 只补充缺失版本。
/// 返回 None 表示 archive 没有带来任何新版本（无需写库）。
pub(crate) fn merge_versions_json(existing: Option<&str>, archive: &str) -> Option<String> {
    let archive_value: serde_json::Value = serde_json::from_str(archive).ok()?;
    let archive_map = versions_value_to_map(archive_value);
    if archive_map.is_empty() {
        return None;
    }
    let mut merged = existing
        .and_then(|s| serde_json::from_str::<serde_json::Value>(s).ok())
        .map(versions_value_to_map)
        .unwrap_or_default();
    let mut added = false;
    for (code, ver) in archive_map {
        if !merged.contains_key(&code) {
            merged.insert(code, ver);
            added = true;
        }
    }
    if !added {
        return None;
    }
    let obj: serde_json::Map<String, serde_json::Value> = merged.into_iter().collect();
    serde_json::to_string(&serde_json::Value::Object(obj)).ok()
}

impl AppInfo {
    /// 从 JSON 值创建应用信息（index-v1 格式）
    pub fn from_json_value(package_name: &str, data: &serde_json::Value) -> Result<Self, String> {
        // 辅助函数：从多语言对象中提取字符串值，优先使用 en-US
        /// 取本地化字段的字符串值。
        ///
        /// 索引 v2 里同一位置有**三种形态**（真机 Bitwarden 源上踩到过）：
        /// - 直接字符串
        /// - LocalizedText：`{"en-US": "文本"}`
        /// - **LocalizedFile：`{"en-US": {"name": "/icons/x.png", "sha256":…, "size":…}}`**
        ///   旧实现只认字符串，遇到对象就返回默认值 → `icon` 为空 → 没有图标地址。
        fn get_localized_string(value: &serde_json::Value, default: &str) -> String {
            match value {
                serde_json::Value::String(s) => s.clone(),
                serde_json::Value::Object(obj) => {
                    // LocalizedFile 本体：{name, sha256, size} → 只取 name
                    if let Some(n) = obj.get("name") {
                        if !n.is_null() {
                            let s = get_localized_string(n, "");
                            if !s.is_empty() {
                                return s;
                            }
                        }
                    }
                    // LocalizedText / LocalizedFile 包装：按语言优先，再退首个非空
                    for key in ["en-US", "en", "zh-CN", "zh"] {
                        if let Some(v) = obj.get(key) {
                            let s = get_localized_string(v, "");
                            if !s.is_empty() {
                                return s;
                            }
                        }
                    }
                    for v in obj.values() {
                        let s = get_localized_string(v, "");
                        if !s.is_empty() {
                            return s;
                        }
                    }
                    default.to_string()
                }
                _ => default.to_string(),
            }
        }

        // 处理 name 字段（多语言对象）
        let name = get_localized_string(
            &data.get("name").unwrap_or(&serde_json::Value::String(package_name.to_string())),
            package_name
        );

        // 处理 summary 字段（多语言对象）
        let summary = get_localized_string(
            &data.get("summary").unwrap_or(&serde_json::Value::String(String::new())),
            ""
        );

        // 处理 icon 字段 - index-v2.json 格式中 icon 是嵌套对象
        let icon = if let Some(icon_obj) = data.get("icon").and_then(|v| v.as_object()) {
            // 尝试获取 en-US 的 icon，如果没有则使用第一个可用的 locale
            if let Some(icon_data) = icon_obj.get("en-US").or_else(|| icon_obj.values().next()) {
                icon_data.get("name")
                    .and_then(|v| v.as_str())
                    .unwrap_or(&format!("{}.png", package_name))
                    .to_string()
            } else {
                format!("{}.png", package_name)
            }
        } else if let Some(icon_str) = data.get("icon").and_then(|v| v.as_str()) {
            // v1 格式中 icon 是字符串
            icon_str.to_string()
        } else {
            format!("{}.png", package_name)
        };

        Ok(AppInfo {
            package_name: package_name.to_string(),
            name,
            summary,
            icon,
            license: data.get("license")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            author_name: data.get("authorName")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            source_code: data.get("sourceCode")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            web_site: data.get("webSite")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            categories: data.get("categories")
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .filter_map(|v| v.as_str())
                        .map(|s| s.to_string())
                        .collect()
                })
                .unwrap_or_default(),
            // index-v2.json 中 added 和 lastUpdated 是数字（毫秒时间戳）
            // 需要转换为秒（Unix timestamp）
            added: data.get("added")
                .and_then(|v| {
                    // 优先尝试作为数字（毫秒时间戳）
                    if let Some(ms) = v.as_i64() {
                        Some(ms / 1000)
                    } else if let Some(ms) = v.as_str().and_then(|s| s.parse::<i64>().ok()) {
                        Some(ms / 1000)
                    } else {
                        None
                    }
                }),
            last_updated: data.get("lastUpdated")
                .and_then(|v| {
                    // 优先尝试作为数字（毫秒时间戳）
                    if let Some(ms) = v.as_i64() {
                        Some(ms / 1000)
                    } else if let Some(ms) = v.as_str().and_then(|s| s.parse::<i64>().ok()) {
                        Some(ms / 1000)
                    } else {
                        None
                    }
                }),
            metadata: None,  // 由 from_json_value_v2 填充
            versions: None,  // 由 from_json_value_v2 填充
        })
    }

    /// 从 JSON 值创建应用信息（index-v2 格式，包含完整 metadata 和 versions）
    pub fn from_json_value_v2(
        package_name: &str,
        package_data: &serde_json::Value,
    ) -> Result<Self, String> {
        // 提取 metadata 和 versions 的原始 JSON 字符串
        let metadata_json = package_data
            .get("metadata")
            .and_then(|v| serde_json::to_string(v).ok());
        let versions_json = package_data
            .get("versions")
            .and_then(|v| serde_json::to_string(v).ok());

        // 获取 metadata 对象用于解析字段
        let data = package_data
            .get("metadata")
            .ok_or("Missing metadata field")?;

        // 使用现有的解析逻辑
        let mut app_info = Self::from_json_value(package_name, data)?;

        // 添加原始 JSON 数据
        app_info.metadata = metadata_json;
        app_info.versions = versions_json;

        Ok(app_info)
    }
}

/// 规划从 `baseline` 到 `target` 的差异链（**纯函数**，便于单测）。
///
/// F-Droid 的 diff 是**逐版本增量**（diff/<version>.json 把 (version-1) 变成 version），
/// 所以要逐级回放。任一级缺失 → 返回 None（调用方回退全量下载）。
/// 选择要应用的差异文件（**纯函数**，便于单测）。
///
/// 关键事实（真机 `entry.json` 实测）：`entry.version` 是**索引格式版本**（恒为 20002），
/// 不是仓库的单调版本；而 `diffs` 的键是**上一个索引的 timestamp**。
/// 所以正确做法是：拿本地已应用索引的 timestamp 去 `diffs` 里找**单级** diff，
/// 找到就用，找不到就回退全量——而不是按 "baseline+1..target" 逐级链。
pub fn pick_diff<'a>(
    baseline_timestamp: i64,
    entry: &'a crate::fdroid_url::EntryInfo,
) -> Option<(i64, &'a crate::fdroid_url::IndexRef)> {
    if baseline_timestamp <= 0 {
        return None;
    }
    entry
        .diffs
        .get(&baseline_timestamp)
        .map(|r| (baseline_timestamp, r))
}

#[cfg(test)]
mod repo_meta_tests {
    use super::*;

    #[test]
    fn parses_repo_header_and_mirrors() {
        let json: serde_json::Value = serde_json::from_str(
            r#"{
                "repo": {"name":"My Repo","description":"desc","icon":"i.png","timestamp":1234567},
                "mirrors": [{"url":"https://m1.example.com/fdroid/repo/"},{"url":"https://m2.example.com"}]
            }"#,
        )
        .unwrap();
        let meta = parse_repo_meta(&json);
        assert_eq!(meta.name, "My Repo");
        assert_eq!(meta.description, "desc");
        assert_eq!(meta.icon, "i.png");
        assert_eq!(meta.timestamp, 1234567);
        // 镜像 URL 去尾斜杠，便于后续拼接
        assert_eq!(
            meta.mirrors,
            vec!["https://m1.example.com/fdroid/repo", "https://m2.example.com"]
        );
    }

    #[test]
    fn progress_mark_is_throttled_to_five_percent() {
        // 32MB 总量：每 5% 才报一次
        let total = 32 * 1024 * 1024u64;
        assert_eq!(super::next_progress_mark(total / 100, total, 0), None); // 1% → 不报
        assert_eq!(super::next_progress_mark(total * 6 / 100, total, 0), Some(5));
        assert_eq!(super::next_progress_mark(total * 7 / 100, total, 5), None); // 档位未跨
        assert_eq!(super::next_progress_mark(total * 12 / 100, total, 5), Some(10));
        assert_eq!(super::next_progress_mark(total, total, 95), Some(100));
        // 无 content-length 时不上报（避免除零/乱报）
        assert_eq!(super::next_progress_mark(1024, 0, 0), None);
    }

    #[test]
    fn versions_assets_are_absolutized_at_output() {
        const BASE: &str = "https://mirrors.tuna.tsinghua.edu.cn/fdroid/repo";
        // map 形态（索引 v2：key = versionCode）
        let versions = r#"{"1000":{"file":{"name":"com.termux_1000.apk","size":9},
            "manifest":{"versionCode":1000},"added":1700000000}}"#;
        let out = super::rewrite_versions_assets(BASE, versions);
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(
            v["1000"]["file"]["name"],
            serde_json::json!(format!("{BASE}/com.termux_1000.apk"))
        );
        // 其余字段形状不变（宿主直接按原结构解析）
        assert_eq!(v["1000"]["file"]["size"], serde_json::json!(9));
        assert_eq!(v["1000"]["manifest"]["versionCode"], serde_json::json!(1000));
    }

    #[test]
    fn join_repo_url_never_double_prefixes_absolute_paths() {
        const BASE: &str = "https://mirrors.tuna.tsinghua.edu.cn/fdroid/repo";
        const ABS: &str = "https://mobileapp.bitwarden.com/fdroid/repo/com.x8bit.bitwarden/en-US/icon_x=.png";
        // 真机图标 404 根因：绝对地址被二次前缀（normalize 保留 → join 必须也保留）
        assert_eq!(
            super::join_repo_url(BASE, &super::normalize_asset_path(ABS)),
            ABS
        );
        assert!(!super::join_repo_url(BASE, ABS).contains("/https://"));
        // 相对路径照常拼接
        assert_eq!(
            super::join_repo_url(
                BASE,
                &super::normalize_asset_path("/fdroid/repo/com.x/en-US/icon_a=.png")
            ),
            format!("{BASE}/com.x/en-US/icon_a=.png")
        );
    }

    #[test]
    fn versions_assets_absolutization_is_idempotent_and_handles_arrays() {
        const BASE: &str = "https://mobileapp.bitwarden.com/fdroid/repo";
        // 数组形态 + 已是绝对地址（源切换后重复出口不得二次前缀）
        let abs = "https://mobileapp.bitwarden.com/fdroid/repo/com.x8bit.bitwarden_1.apk";
        let versions = format!(r#"[{{"file":{{"name":"{abs}"}}}}]"#);
        let out = super::rewrite_versions_assets(BASE, &versions);
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v[0]["file"]["name"], serde_json::json!(abs));
        assert!(!out.contains("/https://"));
        // 非法 JSON 原样返回（不因出口改写丢数据）
        assert_eq!(super::rewrite_versions_assets(BASE, "not json"), "not json");
    }

    fn parse_repo_meta_tolerates_missing_fields() {
        let json: serde_json::Value = serde_json::from_str(r#"{"packages":{}}"#).unwrap();
        let meta = parse_repo_meta(&json);
        assert!(meta.name.is_empty());
        assert!(meta.mirrors.is_empty());
    }

    #[test]
    fn mirror_candidates_appends_repo_first() {
        // 已核实 mirrors.yml 的 url 指向 .../fdroid 目录 → 必须先补 /repo
        let c = super::mirror_candidates("https://ftp.fau.de/fdroid");
        assert_eq!(c.first().map(|s| s.as_str()), Some("https://ftp.fau.de/fdroid/repo"));
        assert!(c.contains(&"https://ftp.fau.de/fdroid".to_string()));
        let c2 = super::mirror_candidates("https://ftp.fau.de/fdroid/");
        assert_eq!(c2.first().map(|s| s.as_str()), Some("https://ftp.fau.de/fdroid/repo"));
        assert!(super::mirror_candidates("  ").is_empty());
    }

    fn mirror_candidates_keeps_repo_root_first() {
        // 真机形态（Bitwarden 源）：镜像 URL 本身就是仓库根 → 原样优先，避免先打一次 404
        let c = super::mirror_candidates("https://mobileapp.bitwarden.com/fdroid/repo");
        assert_eq!(c.first().map(|s| s.as_str()), Some("https://mobileapp.bitwarden.com/fdroid/repo"));
        let c2 = super::mirror_candidates("https://raw.githubusercontent.com/bitwarden/f-droid/main/fdroid/repo");
        assert_eq!(c2.first().map(|s| s.as_str()),
            Some("https://raw.githubusercontent.com/bitwarden/f-droid/main/fdroid/repo"));
    }

    #[test]
    fn fail_count_bumps_and_resets() {
        let rm = fresh_manager("mirror_health");
        rm.reset_fail_count();
        rm.bump_fail_count("connection refused: xyz");
        rm.bump_fail_count("timeout");
        let v = rm.get_repo_meta().unwrap();
        assert_eq!(v["fail_count"], serde_json::json!(2));
        assert_eq!(v["last_error"], serde_json::json!("timeout"));
        rm.reset_fail_count();
        assert_eq!(rm.get_repo_meta().unwrap()["fail_count"], serde_json::json!(0));
    }

    #[test]
    fn cached_mirrors_roundtrip() {
        let rm = fresh_manager("mirror_cache");
        assert!(rm.load_cached_mirrors().is_empty());
        let meta = super::RepoMeta {
            mirrors: vec!["https://a.example/fdroid".into(), "https://b.example/fdroid".into()],
            ..Default::default()
        };
        rm.save_repo_meta(&meta, "https://x/entry.json", true).unwrap();
        let got = rm.load_cached_mirrors();
        assert_eq!(got.len(), 2);
        assert_eq!(got[0], "https://a.example/fdroid");
    }

    /// 独立库名的临时 RepoManager（各测试互不干扰）
    fn fresh_manager(tag: &str) -> RepoManager {
        let dir = std::env::temp_dir().join(format!("gstore_{tag}_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("repo.db");
        RepoManager::new(db.to_str().unwrap()).unwrap()
    }

    #[test]
    fn download_spec_parses_raw_url_and_json() {
        // 历史格式：裸 URL
        let raw = super::DownloadSpec::parse(b"https://f-droid.org/repo");
        assert_eq!(raw.url, "https://f-droid.org/repo");
        assert!(raw.mirrors.is_empty());
        assert!(!raw.mirror_first);
        // 新格式：源 + 镜像 + 优先镜像
        let json = br#"{"url":"https://f-droid.org/repo","mirrors":["https://mirror.a/fdroid"],"mirror_first":true}"#;
        let spec = super::DownloadSpec::parse(json);
        assert_eq!(spec.url, "https://f-droid.org/repo");
        assert_eq!(spec.mirrors, vec!["https://mirror.a/fdroid".to_string()]);
        assert!(spec.mirror_first);
        // 空/坏 JSON → 退化为普通 URL（不 panic）
        let bad = super::DownloadSpec::parse(b"{not json");
        assert_eq!(bad.url, "{not json");
    }

    #[test]
    fn repo_meta_roundtrip_through_db() {
        let mgr = RepoManager::new("file:repo_meta_t?mode=memory&cache=shared").unwrap();
        let meta = RepoMeta {
            fingerprint: String::new(),
            name: "R".into(),
            description: "D".into(),
            icon: "I".into(),
            timestamp: 42,
            mirrors: vec!["https://m.example.com".into()],
        };
        mgr.save_repo_meta(&meta, "https://r.example.com/fdroid/repo", true)
            .unwrap();
        let got = mgr.get_repo_meta().unwrap();
        assert_eq!(got["resolved_url"], "https://r.example.com/fdroid/repo");
        assert_eq!(got["name"], "R");
        assert_eq!(got["timestamp"], 42); // 数字类型还原，不是字符串
        assert_eq!(got["verified"], true);
        assert_eq!(got["mirrors"][0], "https://m.example.com");
    }

    /// 差异选择：按本地 timestamp **单级**匹配（真机 entry.json 的 diffs 键=上一个索引的 timestamp）
    #[test]
    fn pick_diff_matches_baseline_timestamp() {
        use crate::fdroid_url::{EntryInfo, IndexRef};
        let mut entry = EntryInfo {
            version: 20002,
            timestamp: 1_787_541_131_000,
            ..Default::default()
        };
        entry.diffs.insert(
            1_787_541_127_000,
            IndexRef { name: "/diff/1787541127000.json".into(), sha256: "aa".into(), size: 256 },
        );
        let picked = super::pick_diff(1_787_541_127_000, &entry);
        assert_eq!(picked.unwrap().1.name, "/diff/1787541127000.json");
        assert!(super::pick_diff(0, &entry).is_none());          // 无基线 → 回退全量
        assert!(super::pick_diff(1_787_541_000_000, &entry).is_none()); // 不匹配 → 回退全量
    }

    /// 真机形态（Bitwarden 源）：`icon` 是 **LocalizedFile 对象**而不是字符串
    /// → 必须取到 `name`，否则 icon 为空、详情页永远没有图标地址
    #[test]
    fn icon_from_localized_file_object() {
        let data: serde_json::Value = serde_json::from_str(
            r#"{
                "name": {"en-US": "Bitwarden"},
                "icon": {"en-US": {"name": "/com.x8bit.bitwarden/en-US/icon_x=.png",
                                   "sha256": "a07b", "size": 13229}}
            }"#,
        )
        .unwrap();
        let app = AppInfo::from_json_value("com.x8bit.bitwarden", &data).unwrap();
        assert_eq!(app.icon, "/com.x8bit.bitwarden/en-US/icon_x=.png");
        assert_eq!(app.name, "Bitwarden");
    }

    #[test]
    fn asset_path_normalization_covers_real_shapes() {
        // 真机：库里出现过 /repo/repo/... 的脏路径
        assert_eq!(
            super::normalize_asset_path("/repo/repo/com.kgurgul.cpuinfo/en-US/icon_x=.png"),
            "com.kgurgul.cpuinfo/en-US/icon_x=.png"
        );
        assert_eq!(super::normalize_asset_path("/fdroid/repo/icons/a.png"), "icons/a.png");
        assert_eq!(super::normalize_asset_path("/icons/a.png"), "icons/a.png");
        assert_eq!(super::normalize_asset_path("a.png"), "a.png");
        assert_eq!(
            super::normalize_asset_path("https://cdn.example.com/a.png"),
            "https://cdn.example.com/a.png"
        );
        // 绝对地址**原样保留**：仓库显式声明了完整 URL，不该被我们改写成镜像
        assert_eq!(
            super::normalize_asset_path("https://host/x/repo/a.png?v=1"),
            "https://host/x/repo/a.png"
        );
    }

    #[test]
    fn asset_url_join_never_doubles_repo() {
        let url = super::join_repo_url(
            "https://mirrors.tuna.tsinghua.edu.cn/fdroid/repo",
            &super::normalize_asset_path("/repo/repo/com.x/en-US/icon_a=.png"),
        );
        assert_eq!(
            url,
            "https://mirrors.tuna.tsinghua.edu.cn/fdroid/repo/com.x/en-US/icon_a=.png"
        );
        assert!(!url.contains("/repo/repo/"));
    }

    #[test]
    fn metadata_assets_are_absolutized_at_output() {
        // 真机形态：LocalizedFile 对象 + screenshots 为 {locale: [..]}
        let meta = r#"{"name":{"en-US":"CPU Info"},
            "featureGraphic":{"en-US":{"name":"/com.x/en-US/featureGraphic_a=.png","sha256":"x","size":1}},
            "screenshots":{"en-US":["/com.x/en-US/a.png","/com.x/en-US/b.png"]}}"#;
        let out = super::rewrite_metadata_assets("https://mirror/fdroid/repo", meta);
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();

        // ★ 结构保持：LocalizedFile 只改内层 name，sha256/size 原样
        assert_eq!(
            v["featureGraphic"]["en-US"]["name"],
            "https://mirror/fdroid/repo/com.x/en-US/featureGraphic_a=.png"
        );
        assert_eq!(v["featureGraphic"]["en-US"]["sha256"], "x");
        assert_eq!(v["featureGraphic"]["en-US"]["size"], 1);
        // ★ screenshots 仍是 {locale: [..]}，只是路径绝对化
        assert_eq!(
            v["screenshots"]["en-US"][0],
            "https://mirror/fdroid/repo/com.x/en-US/a.png"
        );
        assert_eq!(
            v["screenshots"]["en-US"][1],
            "https://mirror/fdroid/repo/com.x/en-US/b.png"
        );
        // 非资源字段不动
        assert_eq!(v["name"]["en-US"], "CPU Info");
    }


    /// 回归：search_apps 不得在持 db 锁时再取资源基址（不可重入锁 → 自死锁）
    ///
    /// 该用例若失败会**挂住**（死锁），这正是真机"搜索一直卡住"的形态。
    #[test]
    fn search_apps_does_not_self_deadlock_with_repo_meta() {
        let dir = std::env::temp_dir().join(format!("gstore_lock_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("a.db");
        let mgr = RepoManager::new(db.to_str().unwrap()).unwrap();
        // 先写入 resolved_url（有基址 → 出口会做绝对化，即踩到那条路径）
        mgr.save_repo_meta(&RepoMeta::default(), "https://mirror.example.com/fdroid/repo", true)
            .unwrap();
        mgr.save_apps(&[AppInfo {
            package_name: "com.x".into(),
            name: "X".into(),
            summary: String::new(),
            icon: "/com.x/en-US/icon_a=.png".into(),
            license: None,
            author_name: None,
            source_code: None,
            web_site: None,
            categories: vec![],
            added: None,
            last_updated: None,
            metadata: None,
            versions: None,
        }])
        .unwrap();
        let apps = mgr.search_apps("com.x", 10).unwrap();   // ← 死锁则永久挂住
        assert_eq!(apps.len(), 1);
        assert_eq!(
            apps[0].icon,
            "https://mirror.example.com/fdroid/repo/com.x/en-US/icon_a=.png"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }
    /// 回归：`screenshots` 是 Map（f-droid 官方形态）时**不得被改成数组**
    /// —— 否则宿主按 Map 解析抛类型错并回落到不可达的 API（真机踩过）
    #[test]
    fn metadata_screenshots_keep_map_shape() {
        let meta = r#"{"screenshots":{"phone":{"en-US":"/com.x/en-US/a.png"}}}"#;
        let out = super::rewrite_metadata_assets("https://mirror/fdroid/repo", meta);
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert!(v["screenshots"].is_object(), "screenshots 必须仍是对象");
        assert_eq!(
            v["screenshots"]["phone"]["en-US"],
            "https://mirror/fdroid/repo/com.x/en-US/a.png"
        );
    }

    // ── Todo 2/3/7/8/15 守卫测试 ────────────────────────────────

    /// 解析 `EXPLAIN QUERY PLAN` 的 detail 列（第 3 列）
    fn explain_plan(mgr: &RepoManager, sql: &str) -> Vec<String> {
        let conn = mgr.db.lock().unwrap();
        let mut stmt = conn.prepare(sql).unwrap();
        // EXPLAIN 不执行语句，但占位符仍要绑定（统一绑 0，避免参数个数不匹配）
        let params: Vec<i64> = vec![0; stmt.parameter_count()];
        let rows = stmt
            .query_map(rusqlite::params_from_iter(params.iter()), |row| {
                row.get::<_, String>(3)
            })
            .unwrap();
        rows.collect::<SqliteResult<Vec<_>>>().unwrap()
    }

    /// 确定性夹具（唯一 name；带 metadata/versions 大 JSON，逼近真实行宽）
    fn parity_fixture(i: usize) -> AppInfo {
        let (name, summary, package_name) = match i % 5 {
            0 => (
                format!("微信读书 {i:04}"),
                format!("微信 阅读器 {i}"),
                format!("com.example.wechat{i:04}"),
            ),
            1 => (
                format!("Bitwarden Vault {i:04}"),
                format!("bitwarden password manager {i}%"),
                format!("com.x8bit.bitwarden{i:04}"),
            ),
            2 => (
                format!("F_Droid Tool {i:04}"),
                format!("100% offline _ tool {i}"),
                format!("org.fdroid.tool{i:04}"),
            ),
            3 => (
                format!("通讯录助手 {i:04}"),
                format!("联系人 微信 备份 {i}"),
                format!("org.example.contacts{i:04}"),
            ),
            _ => (
                format!("Plain App {i:04}"),
                format!("plain summary {i}"),
                format!("org.example.app{i:04}"),
            ),
        };
        AppInfo {
            package_name,
            name,
            summary,
            icon: format!("/icons/{i}.png"),
            license: Some("GPL-3.0".into()),
            author_name: Some("Author".into()),
            source_code: Some("https://example.com/src".into()),
            web_site: None,
            categories: vec!["Tools".into(), "Utility".into()],
            added: Some(1_700_000_000),
            last_updated: Some(1_700_000_100),
            metadata: Some(format!(
                r#"{{"name":{{"en-US":"App {i}"}},"icon":{{"en-US":{{"name":"/icons/{i}.png"}}}}}}"#
            )),
            versions: Some(format!(
                r#"{{"1000":{{"file":{{"name":"app_{i}.apk","size":9}}}}}}"#
            )),
        }
    }

    /// **旧实现副本**（本改动前 HEAD 的 search_apps：单查询 `ORDER BY name ASC LIMIT ?2` + 出口绝对化）
    fn search_apps_legacy(
        mgr: &RepoManager,
        keyword: &str,
        limit: i32,
    ) -> Result<Vec<AppInfo>, String> {
        let base = mgr.asset_base();
        let conn = mgr
            .db
            .lock()
            .map_err(|e| format!("Failed to lock database: {}", e))?;
        let pattern = format!("%{}%", keyword);
        let sql = format!(
            "SELECT {} FROM apps \
             WHERE name LIKE ?1 OR summary LIKE ?1 OR package_name LIKE ?1 \
             ORDER BY name ASC LIMIT ?2",
            super::APP_SELECT_COLUMNS
        );
        let mut stmt = conn
            .prepare(&sql)
            .map_err(|e| format!("Failed to prepare query: {}", e))?;
        let mut apps = stmt
            .query_map(rusqlite::params![&pattern, limit], super::app_from_row)
            .map_err(|e| format!("Query failed: {}", e))?
            .collect::<SqliteResult<Vec<_>>>()
            .map_err(|e| format!("Failed to collect results: {}", e))?;
        if !base.is_empty() {
            for a in apps.iter_mut() {
                if !a.icon.is_empty() {
                    a.icon = super::join_repo_url(&base, &super::normalize_asset_path(&a.icon));
                }
                if let Some(meta) = a.metadata.clone() {
                    a.metadata = Some(super::rewrite_metadata_assets(&base, &meta));
                }
                if let Some(vs) = a.versions.clone() {
                    a.versions = Some(super::rewrite_versions_assets(&base, &vs));
                }
            }
        }
        Ok(apps)
    }

    fn assert_search_parity(mgr: &RepoManager, keyword: &str, limit: i32) {
        let new_rows = mgr.search_apps(keyword, limit).unwrap();
        let old_rows = search_apps_legacy(mgr, keyword, limit).unwrap();
        let keys = |rows: &[AppInfo]| -> Vec<(String, String, String)> {
            rows.iter()
                .map(|a| (a.package_name.clone(), a.name.clone(), a.icon.clone()))
                .collect()
        };
        assert_eq!(
            keys(&new_rows),
            keys(&old_rows),
            "keyword={keyword:?} limit={limit}: 结果集合与顺序必须一致"
        );
    }

    #[test]
    fn get_app_by_package_uses_autoindex() {
        let mgr = fresh_manager("pkg_lookup");
        let fixture = parity_fixture(1);
        mgr.save_apps(&[fixture.clone()]).unwrap();

        let plan =
            explain_plan(&mgr, &format!("EXPLAIN QUERY PLAN {}", super::app_by_package_sql()))
                .join("\n");
        assert!(plan.contains("SEARCH apps"), "必须按主键 SEARCH: {plan}");
        assert!(plan.contains("USING INDEX"), "必须走主键索引: {plan}");
        assert!(!plan.contains("SCAN apps"), "不得全表扫描: {plan}");
        println!("get_app_by_package plan: {plan}");

        let hit = mgr.get_app_by_package(&fixture.package_name).unwrap();
        assert_eq!(hit.map(|a| a.name), Some(fixture.name));
        assert!(mgr.get_app_by_package("com.example.missing").unwrap().is_none());
    }

    #[test]
    fn get_app_icons_batches_over_500() {
        let _guard = ICON_QUERY_TEST_LOCK.lock().unwrap();
        let mgr = fresh_manager("icons_batch");
        let mut fixture = Vec::with_capacity(1200);
        let mut expected: Vec<(String, String)> = Vec::new();
        for i in 0..1200 {
            let mut app = parity_fixture(i);
            if i % 3 == 1 {
                app.icon = String::new();
            } else {
                app.icon = format!("/icons/{i}.png");
                expected.push((app.package_name.clone(), app.icon.clone()));
            }
            fixture.push(app);
        }
        assert_eq!(mgr.save_apps(&fixture).unwrap(), 1200);

        let names: Vec<String> = fixture.iter().map(|a| a.package_name.clone()).collect();
        super::ICON_QUERY_COUNT.store(0, std::sync::atomic::Ordering::SeqCst);
        let got = mgr.get_app_icons(&names).unwrap();
        let queries = super::ICON_QUERY_COUNT.load(std::sync::atomic::Ordering::SeqCst);

        assert_eq!(queries, 3, "1200 个包名必须切成 3 次查询");
        assert_eq!(got, expected, "只返回图标非空的行，且顺序 = 输入顺序");
    }

    /// 首页图标与详情页图标必须用**同一个基址**（= resolved_url / 镜像），否则镜像优先后
    /// 首页指向不可达主源、详情页指向镜像 —— 用户可见的回归（首页图标 ≡ 详情页图标不成立）。
    #[test]
    fn get_app_icons_uses_the_same_asset_base_as_get_app_by_package() {
        let _guard = ICON_QUERY_TEST_LOCK.lock().unwrap();
        let mgr = fresh_manager("icons_asset_base");
        let pkg = "com.example.mirrored";
        // 配置源是主站（https://f-droid.org/repo），但实际下载落到镜像 → resolved_url 记录镜像
        mgr.save_repo_meta(&RepoMeta::default(), "https://mirror.example/repo", true)
            .unwrap();
        mgr.save_apps(&[AppInfo {
            package_name: pkg.into(),
            name: "Mirrored".into(),
            summary: String::new(),
            icon: "/icons/x.png".into(),
            license: None,
            author_name: None,
            source_code: None,
            web_site: None,
            categories: vec![],
            added: None,
            last_updated: None,
            metadata: None,
            versions: None,
        }])
        .unwrap();

        let icons = mgr.get_app_icons(&[pkg.to_string()]).unwrap();
        assert_eq!(
            icons,
            vec![(
                pkg.to_string(),
                "https://mirror.example/repo/icons/x.png".to_string()
            )],
            "首页图标必须用镜像基址绝对化"
        );
        let detail = mgr.get_app_by_package(pkg).unwrap().unwrap();
        assert_eq!(
            icons[0].1, detail.icon,
            "首页图标必须与详情页图标逐字节一致"
        );
    }

    #[test]
    fn search_uses_covering_index_and_pk_lookup() {
        let mgr = fresh_manager("search_plan");
        mgr.save_apps(&[parity_fixture(0), parity_fixture(1)])
            .unwrap();

        let step_a = explain_plan(
            &mgr,
            &format!("EXPLAIN QUERY PLAN {}", super::SEARCH_KEYS_SQL),
        )
        .join("\n");
        assert!(
            step_a.contains("COVERING INDEX"),
            "step(a) 必须走覆盖索引: {step_a}"
        );

        let step_b = explain_plan(
            &mgr,
            &format!("EXPLAIN QUERY PLAN {}", super::apps_by_packages_sql(2)),
        )
        .join("\n");
        assert!(step_b.contains("SEARCH apps"), "step(b) 必须按主键 SEARCH: {step_b}");
        assert!(step_b.contains("USING INDEX"), "step(b) 必须用主键索引: {step_b}");

        println!("step(a) plan: {step_a}");
        println!("step(b) plan: {step_b}");
    }

    #[test]
    fn search_parity() {
        let mgr = fresh_manager("search_parity");
        let fixture: Vec<AppInfo> = (0..4000).map(parity_fixture).collect();
        assert_eq!(mgr.save_apps(&fixture).unwrap(), 4000);

        // 五类关键字：`%` 通配、`_` 通配、混合大小写 ASCII、2 字中文、包名子串
        let keywords = ["%", "_", "bitWARDen", "微信", "example.app00"];
        for keyword in keywords {
            assert_search_parity(&mgr, keyword, 50);
            assert_search_parity(&mgr, keyword, 100_000);
            assert!(
                !mgr.search_apps(keyword, 50).unwrap().is_empty(),
                "关键字 {keyword:?} 未命中任何行，夹具不具代表性"
            );
        }
    }

    /// 模块直调可传 `limit: 100000`：step(b) 必须按 [super::APP_ICON_CHUNK_SIZE] 分块，
    /// 否则超长 `IN (?...)` 会撞 SQLite 变量上限而让整个搜索硬失败。
    #[test]
    fn search_apps_chunks_the_pk_fetch_over_500() {
        let mgr = fresh_manager("search_chunk");
        let fixture: Vec<AppInfo> = (0..1200).map(parity_fixture).collect();
        assert_eq!(mgr.save_apps(&fixture).unwrap(), 1200);

        let got = mgr.search_apps("%", 100_000).unwrap();
        assert_eq!(got.len(), 1200, "1200 行必须全部返回（分块不得丢行）");

        let mut seen = std::collections::HashSet::new();
        for app in &got {
            assert!(
                seen.insert(app.package_name.clone()),
                "重复行: {}",
                app.package_name
            );
        }
        assert_eq!(seen.len(), 1200, "每个 package_name 恰好出现一次");

        // 顺序仍为 name ASC, package_name ASC（夹具 name 唯一 → 与排序后完全一致）
        let mut expected: Vec<(String, String)> = fixture
            .iter()
            .map(|a| (a.name.clone(), a.package_name.clone()))
            .collect();
        expected.sort();
        let got_keys: Vec<(String, String)> = got
            .iter()
            .map(|a| (a.name.clone(), a.package_name.clone()))
            .collect();
        assert_eq!(got_keys, expected);
    }

    /// 同名 tie-break：新实现以 `package_name ASC` 作**确定性**次序；旧实现仅 `name ASC`，
    /// 同名行的相对顺序依赖索引扫描，不具备可移植保证。故本用例断言：
    /// - 新实现按 `package_name ASC` 稳定排列（可重复、可依赖）；
    /// - 结果**集合**与旧实现一致 —— 顺序在同名 tie 上允许不同，这是**有意为之**的确定性
    ///   tie-break，而现有 `search_parity` 只在 name 唯一的夹具上比较，对 tie 是空的守卫。
    #[test]
    fn search_parity_with_duplicate_names() {
        let mgr = fresh_manager("search_dup_names");
        let fixture: Vec<AppInfo> = (0..8)
            .map(|i| {
                let mut app = parity_fixture(i);
                app.name = "Dup App".into();
                app.summary = format!("duplicate name fixture {i}");
                app.package_name = format!("com.example.dup{i:03}");
                app
            })
            .collect();
        assert_eq!(mgr.save_apps(&fixture).unwrap(), 8);

        let new_rows = mgr.search_apps("Dup App", 100).unwrap();
        let new_names: Vec<String> = new_rows.iter().map(|a| a.package_name.clone()).collect();
        let mut sorted = new_names.clone();
        sorted.sort();
        assert_eq!(new_names, sorted, "同名行必须按 package_name ASC 稳定排列");
        assert_eq!(new_names.len(), 8);

        // 集合必须与旧实现一致（同名 tie 上顺序可不同）
        let old_rows = search_apps_legacy(&mgr, "Dup App", 100).unwrap();
        let mut old_names: Vec<String> =
            old_rows.iter().map(|a| a.package_name.clone()).collect();
        old_names.sort();
        assert_eq!(new_names, old_names, "结果集合必须与旧实现一致");
    }

    #[test]
    #[ignore = "release-only 计时基准：cargo test --release -p gstore_mod_repo --lib -- --ignored --nocapture"]
    fn search_apps_timing_bench() {
        let mgr = fresh_manager("search_bench");
        let fixture: Vec<AppInfo> = (0..4000).map(parity_fixture).collect();
        mgr.save_apps(&fixture).unwrap();

        let t_new = std::time::Instant::now();
        let new_len = mgr.search_apps("%", 100_000).unwrap().len();
        let new_ms = t_new.elapsed().as_millis();

        let t_old = std::time::Instant::now();
        let old_len = search_apps_legacy(&mgr, "%", 100_000).unwrap().len();
        let old_ms = t_old.elapsed().as_millis();

        println!(
            "search_apps 4000 rows: new={new_ms}ms ({new_len} rows) legacy={old_ms}ms ({old_len} rows)"
        );
        assert_eq!(new_len, old_len);
    }

    #[test]
    fn file_db_enables_wal_journal_mode() {
        let dir = std::env::temp_dir().join(format!("gstore_wal_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("repo.db");
        let mgr = RepoManager::new(db.to_str().unwrap()).unwrap();

        let (mode, busy_timeout) = {
            let conn = mgr.db.lock().unwrap();
            let mode: String = conn
                .query_row("PRAGMA journal_mode", [], |row| row.get(0))
                .unwrap();
            let busy_timeout: i64 = conn
                .query_row("PRAGMA busy_timeout", [], |row| row.get(0))
                .unwrap();
            (mode, busy_timeout)
        };
        assert_eq!(mode.to_lowercase(), "wal");
        assert_eq!(busy_timeout, 5000);

        drop(mgr);
        let _ = std::fs::remove_dir_all(&dir);
    }

    // ── 信任链 / 增量 / v1 / archive 守卫测试 ─────────────────────

    const TEST_FP: &str =
        "A7:6B:6B:FC:E1:CB:3E:98:FF:EA:54:5D:5D:4A:E3:21:35:28:7B:F5:C5:2E:5B:21:08:21:FC:AA:22:8C:2C:37";
    const TEST_FP_PLAIN: &str =
        "a76b6bfce1cb3e98ffea545d5d4ae32135287bf5c52e5b210821fcaa228c2c37";

    struct TestHttpServer {
        base: String,
        stop: Arc<std::sync::atomic::AtomicBool>,
        handle: Option<std::thread::JoinHandle<()>>,
    }

    impl TestHttpServer {
        fn start(routes: std::collections::HashMap<String, Vec<u8>>) -> Self {
            use std::io::{Read, Write};
            let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
            let addr = listener.local_addr().unwrap();
            listener.set_nonblocking(true).unwrap();
            let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let stop2 = stop.clone();
            let routes = Arc::new(routes);
            let handle = std::thread::spawn(move || {
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(15);
                while !stop2.load(std::sync::atomic::Ordering::SeqCst) {
                    if std::time::Instant::now() > deadline {
                        break;
                    }
                    match listener.accept() {
                        Ok((mut sock, _)) => {
                            let mut buf = [0u8; 8192];
                            let n = sock.read(&mut buf).unwrap_or(0);
                            let req = String::from_utf8_lossy(&buf[..n]);
                            let path = req
                                .lines()
                                .next()
                                .and_then(|l| l.split_whitespace().nth(1))
                                .unwrap_or("/")
                                .split('?')
                                .next()
                                .unwrap_or("/")
                                .to_string();
                            let (status, body) = match routes.get(&path) {
                                Some(b) => ("200 OK", b.clone()),
                                None => ("404 Not Found", b"not found".to_vec()),
                            };
                            let header = format!(
                                "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                                body.len()
                            );
                            let _ = sock.write_all(header.as_bytes());
                            let _ = sock.write_all(&body);
                            let _ = sock.flush();
                        }
                        Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                            std::thread::sleep(std::time::Duration::from_millis(5));
                        }
                        Err(_) => break,
                    }
                }
            });
            Self {
                base: format!("http://{addr}"),
                stop,
                handle: Some(handle),
            }
        }
    }

    impl Drop for TestHttpServer {
        fn drop(&mut self) {
            self.stop.store(true, std::sync::atomic::Ordering::SeqCst);
            if let Some(h) = self.handle.take() {
                let _ = h.join();
            }
        }
    }

    fn block_on<F: std::future::Future>(f: F) -> F::Output {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(f)
    }

    #[test]
    fn parse_repo_meta_reads_nested_repo_mirrors() {
        let json: serde_json::Value = serde_json::from_str(
            r#"{"repo":{"name":{"en-US":"Bitwarden"},"description":"d","icon":"i",
                "timestamp":55,
                "mirrors":[{"url":"https://mobileapp.bitwarden.com/fdroid/repo/"},
                           {"url":"https://raw.githubusercontent.com/bitwarden/f-droid/main/fdroid/repo"}]}}"#,
        )
        .unwrap();
        let meta = parse_repo_meta(&json);
        assert_eq!(meta.name, "Bitwarden");
        assert_eq!(meta.timestamp, 55);
        assert_eq!(
            meta.mirrors,
            vec![
                "https://mobileapp.bitwarden.com/fdroid/repo",
                "https://raw.githubusercontent.com/bitwarden/f-droid/main/fdroid/repo"
            ]
        );
    }

    #[test]
    fn download_spec_parses_fingerprint_and_mode() {
        let spec = super::DownloadSpec::parse(
            br#"{"url":"https://x/repo","expected_fingerprint":"ab:cd","mode":"archive"}"#,
        );
        assert_eq!(spec.url, "https://x/repo");
        assert_eq!(spec.expected_fingerprint, "ab:cd");
        assert_eq!(spec.mode, "archive");
        assert!(spec.is_archive());
        let def = super::DownloadSpec::parse(b"https://x/repo");
        assert_eq!(def.mode, "main");
        assert!(!def.is_archive());
        assert!(def.expected_fingerprint.is_empty());
    }

    #[test]
    fn save_repo_meta_preserves_nonempty_fields_on_empty_update() {
        let mgr = fresh_manager("meta_preserve");
        let first = RepoMeta {
            fingerprint: TEST_FP.into(),
            name: "Repo".into(),
            description: "desc".into(),
            icon: "icon.png".into(),
            timestamp: 123,
            mirrors: vec!["https://mirror.example/repo".into()],
        };
        mgr.save_repo_meta_status(&first, "https://main/repo", true, true, Some(true))
            .unwrap();
        // 空值更新不得覆盖
        mgr.save_repo_meta_status(
            &RepoMeta::default(),
            "",
            false,
            false,
            None,
        )
        .unwrap();
        let meta = mgr.get_repo_meta().unwrap();
        assert_eq!(meta["name"], "Repo");
        assert_eq!(meta["description"], "desc");
        assert_eq!(meta["icon"], "icon.png");
        assert_eq!(meta["fingerprint"], TEST_FP);
        assert_eq!(meta["timestamp"], 123);
        assert_eq!(meta["mirrors"][0], "https://mirror.example/repo");
        assert_eq!(meta["resolved_url"], "https://main/repo");
        assert_eq!(meta["verified"], false);
    }

    #[test]
    fn merge_versions_prefers_main_and_adds_archive_only() {
        let existing = r#"{"1":{"file":{"name":"main_1.apk"},"manifest":{"versionCode":1}},"2":{"file":{"name":"main_2.apk"}}}"#;
        let archive = r#"{"2":{"file":{"name":"archive_2.apk"}},"3":{"file":{"name":"archive_3.apk"},"manifest":{"versionCode":3}}}"#;
        let merged = super::merge_versions_json(Some(existing), archive).expect("应合并出新增版本");
        let v: serde_json::Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(v["1"]["file"]["name"], "main_1.apk");
        assert_eq!(v["2"]["file"]["name"], "main_2.apk", "同 versionCode 主仓库优先");
        assert_eq!(v["3"]["file"]["name"], "archive_3.apk");
        // 再合并同一 archive 无新增 → None
        assert!(super::merge_versions_json(Some(&merged), archive).is_none());
        // 主仓库无版本时采用归档版本
        let from_empty = super::merge_versions_json(None, archive).unwrap();
        assert!(from_empty.contains("archive_3.apk"));
    }

    #[test]
    fn parse_v1_signed_jar_reads_json_versions_metadata_and_repo_meta() {
        let mgr = fresh_manager("v1_json");
        let jar = include_bytes!("testdata/v1_signed.jar");
        let (apps, meta) = mgr.parse_index_v1_jar(jar).expect("v1 jar 应可解析");
        assert_eq!(apps.len(), 1);
        let app = &apps[0];
        assert_eq!(app.package_name, "com.example.v1");
        assert_eq!(app.name, "V1 App");
        assert_eq!(app.summary, "v1 summary");
        assert_eq!(app.license.as_deref(), Some("GPL-3.0"));
        assert_eq!(app.author_name.as_deref(), Some("Author"));
        assert_eq!(app.added, Some(1600000000));
        let metadata: serde_json::Value =
            serde_json::from_str(app.metadata.as_deref().unwrap()).unwrap();
        assert_eq!(metadata["description"], "long desc");
        assert_eq!(metadata["featureGraphic"], "fg.png");
        assert_eq!(metadata["antiFeatures"]["Tracking"], serde_json::json!([]));
        let versions: serde_json::Value =
            serde_json::from_str(app.versions.as_deref().unwrap()).unwrap();
        let ver = &versions["123"];
        assert_eq!(ver["file"]["name"], "com.example.v1_123.apk");
        assert_eq!(ver["file"]["size"], 4321);
        assert_eq!(ver["file"]["sha256"], "abc123");
        assert_eq!(ver["manifest"]["versionCode"], 123);
        assert_eq!(ver["manifest"]["versionName"], "1.2.3");
        assert_eq!(ver["manifest"]["usesSdk"]["minSdkVersion"], 21);
        assert_eq!(ver["manifest"]["usesSdk"]["targetSdkVersion"], 33);
        assert_eq!(ver["manifest"]["nativecode"][0], "arm64-v8a");
        assert_eq!(ver["manifest"]["signer"], "deadbeef");
        assert_eq!(ver["added"], 1700000000);
        assert_eq!(meta.name, "V1 Test Repo");
        assert_eq!(meta.description, "v1 desc");
        assert_eq!(meta.icon, "icon.png");
        assert_eq!(meta.timestamp, 1700000000);
        assert_eq!(meta.mirrors, vec!["https://mirror.example.org/fdroid/repo"]);
    }

    #[test]
    fn parse_v1_xml_packages_populate_versions() {
        let mgr = fresh_manager("v1_xml_pkg");
        let xml = r#"<?xml version="1.0"?>
<fdroid>
<application id="com.xml.app"><id>com.xml.app</id><name>Xml App</name><summary>S</summary><icon>i.png</icon>
<package><version>1.0</version><code>10</code><apkname>com.xml.app_10.apk</apkname><size>99</size><hash type="sha256">xy</hash><nativecode>arm64-v8a</nativecode><minSdk>21</minSdk><targetSdk>34</targetSdk></package>
</application></fdroid>"#;
        let apps = mgr.parse_index_v1_xml_simple(xml).unwrap();
        assert_eq!(apps.len(), 1);
        let versions: serde_json::Value =
            serde_json::from_str(apps[0].versions.as_deref().unwrap()).unwrap();
        assert_eq!(versions["10"]["file"]["name"], "com.xml.app_10.apk");
        assert_eq!(versions["10"]["file"]["sha256"], "xy");
        assert_eq!(versions["10"]["manifest"]["versionName"], "1.0");
        assert_eq!(versions["10"]["manifest"]["nativecode"][0], "arm64-v8a");
        assert_eq!(versions["10"]["manifest"]["usesSdk"]["minSdkVersion"], 21);
        let metadata: serde_json::Value =
            serde_json::from_str(apps[0].metadata.as_deref().unwrap()).unwrap();
        assert_eq!(metadata["name"], "Xml App");
    }

    #[test]
    fn download_repo_verifies_signed_entry_and_expected_fingerprint() {
        let mut routes = std::collections::HashMap::new();
        routes.insert(
            "/repo/entry.jar".into(),
            include_bytes!("testdata/entry_full.jar").to_vec(),
        );
        routes.insert(
            "/repo/index-v2.json".into(),
            include_bytes!("testdata/index_full.json").to_vec(),
        );
        let server = TestHttpServer::start(routes);
        let mgr = fresh_manager("trust_ok");
        let spec = super::DownloadSpec {
            url: format!("{}/repo", server.base),
            mirrors: vec![],
            mirror_first: false,
            expected_fingerprint: TEST_FP_PLAIN.to_string(),
            mode: "main".into(),
        };
        let dl = block_on(mgr.download_repo_cancellable(&spec, 0, None)).expect("签名仓库应下载成功");
        assert_eq!(dl.total_apps, 1);
        assert!(dl.verified, "索引 sha256 应通过校验");
        assert!(dl.signature_verified, "entry.jar 应通过签名校验");
        assert_eq!(dl.fingerprint_matched, Some(true));
        assert_eq!(dl.signer_fingerprint, TEST_FP);
        assert_eq!(dl.fingerprint, TEST_FP);
        assert_eq!(dl.repo_name, "Signed Full Repo");
        assert_eq!(dl.mirror_count, 1);
        let meta = mgr.get_repo_meta().unwrap();
        assert_eq!(meta["fingerprint"], TEST_FP);
        assert_eq!(meta["signature_verified"], true);
        assert_eq!(meta["fingerprint_matched"], true);
        assert_eq!(meta["mirrors"][0], "https://mirror.example.org/fdroid/repo");
    }

    #[test]
    fn download_repo_rejects_mismatched_fingerprint_without_writing() {
        let mut routes = std::collections::HashMap::new();
        routes.insert(
            "/repo/entry.jar".into(),
            include_bytes!("testdata/entry_full.jar").to_vec(),
        );
        routes.insert(
            "/repo/index-v2.json".into(),
            include_bytes!("testdata/index_full.json").to_vec(),
        );
        let server = TestHttpServer::start(routes);
        let mgr = fresh_manager("trust_mismatch");
        mgr.save_apps(&[AppInfo {
            package_name: "com.existing.keep".into(),
            name: "Keep".into(),
            summary: String::new(),
            icon: String::new(),
            license: None,
            author_name: None,
            source_code: None,
            web_site: None,
            categories: vec![],
            added: None,
            last_updated: None,
            metadata: None,
            versions: None,
        }])
        .unwrap();
        let old_meta = RepoMeta {
            fingerprint: "OLD:FP".into(),
            name: "Old Repo".into(),
            description: "old".into(),
            icon: "old.png".into(),
            timestamp: 42,
            mirrors: vec!["https://old.mirror".into()],
        };
        mgr.save_repo_meta(&old_meta, "https://old/repo", true).unwrap();
        let spec = super::DownloadSpec {
            url: format!("{}/repo", server.base),
            mirrors: vec![],
            mirror_first: false,
            expected_fingerprint: "0011".into(),
            mode: "main".into(),
        };
        let err = block_on(mgr.download_repo_cancellable(&spec, 0, None))
            .expect_err("指纹不匹配必须失败");
        assert!(err.contains("指纹不匹配"), "错误应明确说明指纹不匹配: {err}");
        assert_eq!(mgr.get_app_count().unwrap(), 1, "失败不得覆盖已有应用");
        assert_eq!(
            mgr.get_app_by_package("com.existing.keep").unwrap().unwrap().name,
            "Keep"
        );
        let meta = mgr.get_repo_meta().unwrap();
        assert_eq!(meta["name"], "Old Repo");
        assert_eq!(meta["fingerprint"], "OLD:FP");
        assert_eq!(meta["resolved_url"], "https://old/repo");
    }

    #[test]
    fn download_repo_rejects_tampered_entry_jar() {
        let mut routes = std::collections::HashMap::new();
        routes.insert("/repo/entry.jar".into(), b"not a signed jar".to_vec());
        routes.insert(
            "/repo/index-v2.json".into(),
            include_bytes!("testdata/index_full.json").to_vec(),
        );
        let server = TestHttpServer::start(routes);
        let mgr = fresh_manager("trust_tamper");
        let spec = super::DownloadSpec {
            url: format!("{}/repo", server.base),
            mirrors: vec![],
            mirror_first: false,
            expected_fingerprint: String::new(),
            mode: "main".into(),
        };
        let err = block_on(mgr.download_repo_cancellable(&spec, 0, None))
            .expect_err("损坏的 entry.jar 必须拒绝");
        assert!(err.contains("签名校验失败"), "错误应明确: {err}");
        assert_eq!(mgr.get_app_count().unwrap(), 0);
    }

    #[test]
    fn incremental_verifies_entry_jar_and_preserves_fingerprint_and_mirrors() {
        let baseline: serde_json::Value =
            serde_json::from_slice(include_bytes!("testdata/index_full.json")).unwrap();
        let mgr = fresh_manager("incremental_meta");
        mgr.save_index_baseline(&baseline).unwrap();
        mgr.set_index_timestamp(1_700_000_000_000).unwrap();
        let old_meta = RepoMeta {
            fingerprint: TEST_FP.into(),
            name: "Old".into(),
            description: "old".into(),
            icon: "old.png".into(),
            timestamp: 1,
            mirrors: vec!["https://old.mirror/repo".into()],
        };
        mgr.save_repo_meta(&old_meta, "https://old/repo", true).unwrap();

        let mut routes = std::collections::HashMap::new();
        routes.insert(
            "/repo/entry.jar".into(),
            include_bytes!("testdata/entry_inc.jar").to_vec(),
        );
        routes.insert(
            "/repo/diff/1700000000000.json".into(),
            include_bytes!("testdata/diff_1700000000000.json").to_vec(),
        );
        let server = TestHttpServer::start(routes);
        let spec = super::DownloadSpec {
            url: format!("{}/repo", server.base),
            mirrors: vec![],
            mirror_first: false,
            expected_fingerprint: TEST_FP.into(),
            mode: "main".into(),
        };
        let dl = block_on(mgr.download_repo_cancellable(&spec, 0, None))
            .expect("增量更新应成功");
        assert!(dl.incremental, "应走增量路径");
        assert!(dl.verified, "diff sha256 应校验通过");
        assert!(dl.signature_verified, "增量路径也应验证 entry.jar");
        assert_eq!(dl.signer_fingerprint, TEST_FP);
        assert_eq!(dl.fingerprint_matched, Some(true));
        let meta = mgr.get_repo_meta().unwrap();
        assert_eq!(meta["fingerprint"], TEST_FP);
        assert_eq!(meta["name"], "Signed Full Repo");
        assert_eq!(meta["mirrors"][0], "https://mirror.example.org/fdroid/repo");
        assert_eq!(meta["resolved_url"], format!("{}/repo", server.base));
        let app = mgr
            .get_app_by_package("com.example.v2")
            .unwrap()
            .unwrap();
        let versions: serde_json::Value =
            serde_json::from_str(app.versions.as_deref().unwrap()).unwrap();
        assert!(versions.get("1").is_some(), "基线版本应保留");
        assert!(versions.get("2").is_some(), "diff 新增版本应合入");
    }

    #[test]
    fn up_to_date_preserves_existing_repo_meta_and_verifies_entry_jar() {
        let baseline: serde_json::Value =
            serde_json::from_slice(include_bytes!("testdata/index_full.json")).unwrap();
        let mgr = fresh_manager("uptodate_meta");
        mgr.save_index_baseline(&baseline).unwrap();
        mgr.set_index_timestamp(1_700_000_000_000).unwrap();
        let old_meta = RepoMeta {
            fingerprint: TEST_FP.into(),
            name: "Existing Name".into(),
            description: "existing desc".into(),
            icon: "existing.png".into(),
            timestamp: 999,
            mirrors: vec!["https://existing.mirror/repo".into()],
        };
        mgr.save_repo_meta(&old_meta, "https://existing/repo", true).unwrap();

        let mut routes = std::collections::HashMap::new();
        routes.insert(
            "/repo/entry.jar".into(),
            include_bytes!("testdata/entry_full.jar").to_vec(),
        );
        let server = TestHttpServer::start(routes);
        let spec = super::DownloadSpec {
            url: format!("{}/repo", server.base),
            mirrors: vec![],
            mirror_first: false,
            expected_fingerprint: TEST_FP.into(),
            mode: "main".into(),
        };
        let dl = block_on(mgr.download_repo_cancellable(&spec, 0, None))
            .expect("UpToDate 应成功");
        assert!(dl.incremental);
        assert!(dl.verified, "保留既有 verified");
        assert!(dl.signature_verified, "UpToDate 仍应验证 entry.jar");
        assert_eq!(dl.repo_name, "Existing Name");
        assert_eq!(dl.signer_fingerprint, TEST_FP);
        assert_eq!(dl.resolved_url, "https://existing/repo");
        assert_eq!(dl.mirror_count, 1);
        let meta = mgr.get_repo_meta().unwrap();
        assert_eq!(meta["name"], "Existing Name");
        assert_eq!(meta["description"], "existing desc");
        assert_eq!(meta["icon"], "existing.png");
        assert_eq!(meta["timestamp"], 999);
        assert_eq!(meta["mirrors"][0], "https://existing.mirror/repo");
        assert_eq!(meta["resolved_url"], "https://existing/repo");
        assert_eq!(meta["fingerprint"], TEST_FP);
        assert_eq!(meta["verified"], true);
        assert_eq!(meta["signature_verified"], true);
    }

    #[test]
    fn archive_download_merges_versions_without_overwriting_main() {
        let mgr = fresh_manager("archive_merge");
        let main_app = AppInfo {
            package_name: "com.example.v1".into(),
            name: "Main Name".into(),
            summary: "main summary".into(),
            icon: "com.example.v1/en-US/icon.png".into(),
            license: Some("MIT".into()),
            author_name: Some("Main Author".into()),
            source_code: None,
            web_site: None,
            categories: vec!["Tools".into()],
            added: Some(1),
            last_updated: Some(2),
            metadata: Some(r#"{"name":"Main Name"}"#.into()),
            versions: Some(
                r#"{"1":{"file":{"name":"main_1.apk","size":1},"manifest":{"versionCode":1,"versionName":"1.0"}}}"#
                    .into(),
            ),
        };
        let other_app = AppInfo {
            package_name: "com.other.main".into(),
            name: "Other".into(),
            summary: String::new(),
            icon: String::new(),
            license: None,
            author_name: None,
            source_code: None,
            web_site: None,
            categories: vec![],
            added: None,
            last_updated: None,
            metadata: None,
            versions: Some(r#"{"9":{"file":{"name":"other.apk"}}}"#.into()),
        };
        mgr.save_apps(&[main_app, other_app]).unwrap();
        let main_meta = RepoMeta {
            fingerprint: "MAIN:FP".into(),
            name: "Main Repo".into(),
            description: "main desc".into(),
            icon: "main.png".into(),
            timestamp: 100,
            mirrors: vec!["https://main.mirror/repo".into()],
        };
        mgr.save_repo_meta(&main_meta, "https://main/repo", true).unwrap();

        let mut routes = std::collections::HashMap::new();
        routes.insert(
            "/archive/index-v1.jar".into(),
            include_bytes!("testdata/v1_signed.jar").to_vec(),
        );
        let server = TestHttpServer::start(routes);
        let spec = super::DownloadSpec {
            url: format!("{}/archive", server.base),
            mirrors: vec![],
            mirror_first: false,
            expected_fingerprint: TEST_FP_PLAIN.into(),
            mode: "archive".into(),
        };
        let dl = block_on(mgr.download_repo_cancellable(&spec, 0, None))
            .expect("archive 下载应成功");
        assert_eq!(dl.total_apps, 1, "只更新已存在应用");
        assert!(dl.signature_verified, "archive v1 jar 应验签");
        assert_eq!(dl.fingerprint_matched, Some(true));

        // 主应用：元数据不变，versions 合并（主 1 + archive 123）
        let app = mgr.get_app_by_package("com.example.v1").unwrap().unwrap();
        assert_eq!(app.name, "Main Name");
        assert_eq!(app.summary, "main summary");
        assert_eq!(app.author_name.as_deref(), Some("Main Author"));
        assert_eq!(app.metadata.as_deref(), Some(r#"{"name":"Main Name"}"#));
        let versions: serde_json::Value =
            serde_json::from_str(app.versions.as_deref().unwrap()).unwrap();
        assert!(versions.get("1").is_some(), "主仓库版本应保留");
        assert!(versions.get("123").is_some(), "archive 版本应合入");
        assert!(versions["123"]["file"]["name"]
            .as_str()
            .unwrap()
            .ends_with("com.example.v1_123.apk"));
        // 其他主应用不受影响
        let other = mgr.get_app_by_package("com.other.main").unwrap().unwrap();
        let other_versions: serde_json::Value =
            serde_json::from_str(other.versions.as_deref().unwrap()).unwrap();
        assert!(other_versions.get("9").is_some());
        assert_eq!(mgr.get_app_count().unwrap(), 2, "archive 不得插入新应用");

        // 主仓库元信息不得被 archive 覆盖；archive 信息存独立键
        let meta = mgr.get_repo_meta().unwrap();
        assert_eq!(meta["name"], "Main Repo");
        assert_eq!(meta["fingerprint"], "MAIN:FP");
        assert_eq!(meta["resolved_url"], "https://main/repo");
        assert_eq!(meta["mirrors"][0], "https://main.mirror/repo");
        assert_eq!(meta["archive_url"], format!("{}/archive", server.base));
        assert_eq!(meta["archive_fingerprint"], TEST_FP);
        assert_eq!(meta["archive_signature_verified"], true);
        assert_eq!(meta["archive_updated_apps"], 1);

        // 缺失应用不会被插入
        let missing = AppInfo {
            package_name: "com.not.in.main".into(),
            name: "Missing".into(),
            summary: String::new(),
            icon: String::new(),
            license: None,
            author_name: None,
            source_code: None,
            web_site: None,
            categories: vec![],
            added: None,
            last_updated: None,
            metadata: None,
            versions: Some(r#"{"5":{"file":{"name":"x.apk"}}}"#.into()),
        };
        assert_eq!(mgr.merge_archive_apps(&[missing]).unwrap(), 0);
        assert!(mgr.get_app_by_package("com.not.in.main").unwrap().is_none());
    }

    #[test]
    fn clear_apps_removes_archive_meta_and_index_timestamp() {
        let mgr = fresh_manager("clear_archive");
        mgr.save_repo_meta(&RepoMeta {
            fingerprint: TEST_FP.into(),
            name: "Main".into(),
            ..Default::default()
        }, "https://main/repo", true).unwrap();
        mgr.set_index_timestamp(123456).unwrap();
        let fetch = IndexFetch {
            apps: vec![],
            meta: RepoMeta {
                fingerprint: TEST_FP.into(),
                name: "Archive".into(),
                ..Default::default()
            },
            verified: false,
            signature_verified: true,
            fingerprint_matched: Some(true),
        };
        mgr.save_archive_meta(&fetch, "https://archive/repo", 3).unwrap();
        assert_eq!(mgr.get_repo_meta().unwrap()["archive_url"], "https://archive/repo");
        mgr.clear_apps().unwrap();
        let meta = mgr.get_repo_meta().unwrap();
        assert!(meta.get("archive_url").is_none());
        assert!(meta.get("index_timestamp").is_none());
        assert_eq!(meta["name"], "Main", "主仓库元信息保留");
        assert_eq!(meta["fingerprint"], TEST_FP);
    }

}
