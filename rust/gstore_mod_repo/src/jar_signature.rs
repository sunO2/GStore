//! JAR / PKCS#7 签名验签（信任链）
//!
//! F-Droid v2 的信任锚是 `entry.jar`（内含经签名的 `entry.json`），
//! 而不是裸 `entry.json`。这里实现标准的 JAR 签名验证：
//! 1. 解析 `META-INF/*.RSA` 的 PKCS#7 SignedData，验证 signedAttrs/签名；
//! 2. 验证 `.SF` 中的 `*-Digest-Manifest` 与 `MANIFEST.MF` 一致；
//! 3. 验证 `MANIFEST.MF` 中目标条目摘要与 JAR 内实际条目字节一致；
//! 4. 返回签名证书 DER 的 SHA-256 指纹。
//!
//! 只支持 RSA 密钥 / PKCS#1 v1.5 签名（F-Droid 仓库签名密钥的常规形态），
//! 不引入体积庞大的通用密码学栈；公钥验证复用 rustls 已依赖的 `ring`。

use sha1::Sha1;
use sha2::{Digest, Sha256, Sha384, Sha512};
use std::collections::BTreeMap;
use std::io::{Cursor, Read};

use crate::fingerprint::fingerprint_of;

/// JAR 验签结果
#[derive(Clone, Debug)]
pub struct VerifiedJar {
    /// 签名证书 DER 的 SHA-256 指纹（大写冒号分隔）
    pub fingerprint: String,
    /// 通过签名清单校验的目标条目字节
    pub entry_bytes: Vec<u8>,
}

/// JAR 验签失败原因：区分「完全没有签名」与「有签名但验证失败」。
#[derive(Clone, Debug)]
pub enum JarVerifyError {
    /// JAR 未包含签名文件（旧仓库兼容路径由调用方决定是否允许）
    Unsigned,
    /// JAR 有签名文件但验签/摘要校验失败（必须拒绝）
    Invalid(String),
}

impl std::fmt::Display for JarVerifyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            JarVerifyError::Unsigned => write!(f, "JAR 未签名"),
            JarVerifyError::Invalid(e) => write!(f, "{e}"),
        }
    }
}

#[derive(Clone, Copy, Debug)]
struct Tlv {
    tag: u8,
    start: usize,
    vs: usize,
    ve: usize,
}

fn read_tlv(b: &[u8], head: usize) -> Option<Tlv> {
    if head + 2 > b.len() {
        return None;
    }
    let tag = b[head];
    let l0 = b[head + 1];
    let (len, vs) = if l0 & 0x80 == 0 {
        (l0 as usize, head + 2)
    } else {
        let n = (l0 & 0x7f) as usize;
        if n == 0 || n > 4 || head + 2 + n > b.len() {
            return None;
        }
        let mut v = 0usize;
        for i in 0..n {
            v = (v << 8) | b[head + 2 + i] as usize;
        }
        (v, head + 2 + n)
    };
    let ve = vs.checked_add(len)?;
    if ve > b.len() {
        return None;
    }
    Some(Tlv {
        tag,
        start: head,
        vs,
        ve,
    })
}

fn children(b: &[u8], start: usize, end: usize) -> Vec<Tlv> {
    let mut out = Vec::new();
    let mut off = start;
    while off < end {
        match read_tlv(b, off) {
            Some(t) if t.ve <= end => {
                out.push(t);
                off = t.ve;
            }
            _ => break,
        }
    }
    out
}

fn tlv_children(b: &[u8], t: Tlv) -> Vec<Tlv> {
    children(b, t.vs, t.ve)
}

fn raw(b: &[u8], t: Tlv) -> &[u8] {
    &b[t.start..t.ve]
}

fn value(b: &[u8], t: Tlv) -> &[u8] {
    &b[t.vs..t.ve]
}

fn sequence_at(_b: &[u8], t: Tlv, what: &str) -> Result<Tlv, String> {
    if t.tag != 0x30 {
        return Err(format!("{what} 不是 SEQUENCE"));
    }
    Ok(t)
}

const OID_SIGNED_DATA: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02];
const OID_MESSAGE_DIGEST: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x04];
const OID_RSA_ENCRYPTION: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01];
const OID_SHA1_WITH_RSA: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x05];
const OID_SHA256_WITH_RSA: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B];
const OID_SHA384_WITH_RSA: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0C];
const OID_SHA512_WITH_RSA: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0D];
const OID_SHA1: &[u8] = &[0x2B, 0x0E, 0x03, 0x02, 0x1A];
const OID_SHA256: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01];
const OID_SHA384: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02];
const OID_SHA512: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum DigestAlg {
    Sha1,
    Sha256,
    Sha384,
    Sha512,
}

impl DigestAlg {
    fn from_oid(bytes: &[u8]) -> Option<Self> {
        if bytes == OID_SHA1 {
            Some(Self::Sha1)
        } else if bytes == OID_SHA256 {
            Some(Self::Sha256)
        } else if bytes == OID_SHA384 {
            Some(Self::Sha384)
        } else if bytes == OID_SHA512 {
            Some(Self::Sha512)
        } else {
            None
        }
    }

    fn prefix(self) -> &'static str {
        match self {
            Self::Sha1 => "SHA1",
            Self::Sha256 => "SHA-256",
            Self::Sha384 => "SHA-384",
            Self::Sha512 => "SHA-512",
        }
    }

    fn digest(self, data: &[u8]) -> Vec<u8> {
        match self {
            Self::Sha1 => Sha1::digest(data).to_vec(),
            Self::Sha256 => Sha256::digest(data).to_vec(),
            Self::Sha384 => Sha384::digest(data).to_vec(),
            Self::Sha512 => Sha512::digest(data).to_vec(),
        }
    }
}

const ALL_DIGESTS: [DigestAlg; 4] = [
    DigestAlg::Sha256,
    DigestAlg::Sha384,
    DigestAlg::Sha512,
    DigestAlg::Sha1,
];

fn oid_from_alg_id(b: &[u8], alg_seq: Tlv) -> Result<Vec<u8>, String> {
    let kids = tlv_children(b, sequence_at(b, alg_seq, "AlgorithmIdentifier")?);
    let oid = kids.first().ok_or("AlgorithmIdentifier 缺少 OID")?;
    if oid.tag != 0x06 {
        return Err("AlgorithmIdentifier 首项不是 OID".to_string());
    }
    Ok(value(b, *oid).to_vec())
}

/// 从证书 DER 提取 RSA 公钥 DER（`SEQUENCE { INTEGER n, INTEGER e }`）
fn extract_rsa_public_key_der(cert_der: &[u8]) -> Result<Vec<u8>, String> {
    let root = read_tlv(cert_der, 0).ok_or("证书 DER 解析失败")?;
    let root_children = children(cert_der, root.vs, root.ve);
    let tbs = root_children.first().ok_or("证书缺少 tbsCertificate")?;
    if tbs.tag != 0x30 {
        return Err("tbsCertificate 不是 SEQUENCE".to_string());
    }
    let tbs_children = tlv_children(cert_der, *tbs);
    let base = if tbs_children.first().map(|t| t.tag) == Some(0xa0) {
        1
    } else {
        0
    };
    // version?, serial, signature, issuer, validity, subject, subjectPublicKeyInfo
    let spki = tbs_children
        .get(base + 5)
        .ok_or("证书缺少 subjectPublicKeyInfo")?;
    if spki.tag != 0x30 {
        return Err("subjectPublicKeyInfo 不是 SEQUENCE".to_string());
    }
    let spki_children = tlv_children(cert_der, *spki);
    let alg = spki_children.first().ok_or("SPKI 缺少算法")?;
    let alg_oid = oid_from_alg_id(cert_der, *alg)?;
    if alg_oid != OID_RSA_ENCRYPTION {
        return Err("不支持的签名证书公钥算法（仅支持 RSA）".to_string());
    }
    let bitstr = spki_children.get(1).ok_or("SPKI 缺少公钥位串")?;
    if bitstr.tag != 0x03 {
        return Err("公钥不是 BIT STRING".to_string());
    }
    let bits = value(cert_der, *bitstr);
    if bits.len() < 2 || bits[0] != 0 {
        return Err("公钥 BIT STRING 非法".to_string());
    }
    let key_der = &bits[1..];
    // 验证一下结构：SEQUENCE { INTEGER, INTEGER }
    let key_root = read_tlv(key_der, 0).ok_or("RSA 公钥解析失败")?;
    if key_root.tag != 0x30 || key_root.ve != key_der.len() {
        return Err("RSA 公钥不是 SEQUENCE".to_string());
    }
    let key_kids = tlv_children(key_der, key_root);
    if key_kids.len() != 2 || key_kids[0].tag != 0x02 || key_kids[1].tag != 0x02 {
        return Err("RSA 公钥结构非法".to_string());
    }
    Ok(key_der.to_vec())
}

fn verify_rsa_signature(
    cert_der: &[u8],
    digest_alg: DigestAlg,
    msg: &[u8],
    signature: &[u8],
) -> Result<(), String> {
    use ring::signature::{
        UnparsedPublicKey, RSA_PKCS1_1024_8192_SHA1_FOR_LEGACY_USE_ONLY,
        RSA_PKCS1_1024_8192_SHA256_FOR_LEGACY_USE_ONLY,
        RSA_PKCS1_1024_8192_SHA512_FOR_LEGACY_USE_ONLY, RSA_PKCS1_2048_8192_SHA384,
    };
    let key_der = extract_rsa_public_key_der(cert_der)?;
    let ok = match digest_alg {
        DigestAlg::Sha1 => UnparsedPublicKey::new(
            &RSA_PKCS1_1024_8192_SHA1_FOR_LEGACY_USE_ONLY,
            &key_der,
        )
        .verify(msg, signature)
        .is_ok(),
        DigestAlg::Sha256 => UnparsedPublicKey::new(
            &RSA_PKCS1_1024_8192_SHA256_FOR_LEGACY_USE_ONLY,
            &key_der,
        )
        .verify(msg, signature)
        .is_ok(),
        DigestAlg::Sha384 => {
            UnparsedPublicKey::new(&RSA_PKCS1_2048_8192_SHA384, &key_der)
                .verify(msg, signature)
                .is_ok()
        }
        DigestAlg::Sha512 => UnparsedPublicKey::new(
            &RSA_PKCS1_1024_8192_SHA512_FOR_LEGACY_USE_ONLY,
            &key_der,
        )
        .verify(msg, signature)
        .is_ok(),
    };
    if ok {
        Ok(())
    } else {
        Err("PKCS#7 签名验证失败".to_string())
    }
}

/// 验证 PKCS#7 SignedData 签名（分离式或内嵌内容均以 `detached_content` 为内容）
/// 返回签名证书指纹。
fn verify_pkcs7(pkcs7: &[u8], detached_content: &[u8]) -> Result<String, String> {
    let root = read_tlv(pkcs7, 0).ok_or("PKCS#7 DER 解析失败")?;
    if root.tag != 0x30 {
        return Err("PKCS#7 顶层不是 SEQUENCE".to_string());
    }
    let root_kids = tlv_children(pkcs7, root);
    let oid = root_kids.first().ok_or("PKCS#7 缺少 contentType")?;
    if oid.tag != 0x06 || value(pkcs7, *oid) != OID_SIGNED_DATA {
        return Err("PKCS#7 不是 SignedData".to_string());
    }
    let content_wrap = root_kids
        .iter()
        .find(|t| t.tag == 0xa0)
        .ok_or("PKCS#7 缺少 SignedData 内容")?;
    let sd = read_tlv(pkcs7, content_wrap.vs).ok_or("SignedData 解析失败")?;
    if sd.tag != 0x30 {
        return Err("SignedData 不是 SEQUENCE".to_string());
    }
    let sd_kids = tlv_children(pkcs7, sd);
    // version, digestAlgorithms, encapContentInfo, [0] certificates, [1] crls?, signerInfos SET
    let certs_wrap = sd_kids
        .iter()
        .find(|t| t.tag == 0xa0)
        .ok_or("PKCS#7 缺少 certificates")?;
    let certs = children(pkcs7, certs_wrap.vs, certs_wrap.ve);
    let cert = certs.first().ok_or("PKCS#7 证书为空")?;
    if cert.tag != 0x30 {
        return Err("PKCS#7 证书不是 SEQUENCE".to_string());
    }
    let cert_der = raw(pkcs7, *cert);
    let fingerprint = fingerprint_of(cert_der);

    let signer_set = sd_kids
        .iter()
        .rev()
        .find(|t| t.tag == 0x31)
        .ok_or("PKCS#7 缺少 signerInfos")?;
    let signer_infos = children(pkcs7, signer_set.vs, signer_set.ve);
    let signer = signer_infos
        .iter()
        .find(|t| t.tag == 0x30)
        .ok_or("PKCS#7 缺少 SignerInfo")?;
    let si = tlv_children(pkcs7, *signer);
    // version, sid, digestAlgorithm, [0] signedAttrs?, signatureAlgorithm, signature, [1] unsignedAttrs?
    if si.len() < 5 {
        return Err("SignerInfo 字段不足".to_string());
    }
    let digest_alg_id = si[2];
    let digest_oid = oid_from_alg_id(pkcs7, digest_alg_id)?;
    let digest_alg =
        DigestAlg::from_oid(&digest_oid).ok_or("不支持的 PKCS#7 摘要算法")?;
    let mut idx = 3usize;
    let signed_attrs = if si.get(idx).map(|t| t.tag) == Some(0xa0) {
        let sa = si[idx];
        idx += 1;
        Some(sa)
    } else {
        None
    };
    let sig_alg_id = *si.get(idx).ok_or("SignerInfo 缺少 signatureAlgorithm")?;
    let sig_alg_oid = oid_from_alg_id(pkcs7, sig_alg_id)?;
    let sig_alg_ok = sig_alg_oid == OID_RSA_ENCRYPTION
        || sig_alg_oid == OID_SHA1_WITH_RSA
        || sig_alg_oid == OID_SHA256_WITH_RSA
        || sig_alg_oid == OID_SHA384_WITH_RSA
        || sig_alg_oid == OID_SHA512_WITH_RSA;
    if !sig_alg_ok {
        return Err("不支持的 PKCS#7 签名算法".to_string());
    }
    let sig_tlv = *si.get(idx + 1).ok_or("SignerInfo 缺少签名值")?;
    if sig_tlv.tag != 0x04 {
        return Err("SignerInfo 签名值不是 OCTET STRING".to_string());
    }
    let signature = value(pkcs7, sig_tlv);

    if let Some(sa) = signed_attrs {
        // signedAttrs 必须包含 messageDigest，且与 .SF 文件摘要一致
        let attrs = children(pkcs7, sa.vs, sa.ve);
        let mut found_digest: Option<Vec<u8>> = None;
        for attr in attrs {
            if attr.tag != 0x30 {
                continue;
            }
            let ak = tlv_children(pkcs7, attr);
            let Some(aoid) = ak.first() else { continue };
            if aoid.tag != 0x06 || value(pkcs7, *aoid) != OID_MESSAGE_DIGEST {
                continue;
            }
            let set = ak.get(1).ok_or("messageDigest 属性缺少值")?;
            if set.tag != 0x31 {
                return Err("messageDigest 属性值不是 SET".to_string());
            }
            let vals = tlv_children(pkcs7, *set);
            let v = vals.first().ok_or("messageDigest 属性值为空")?;
            if v.tag != 0x04 {
                return Err("messageDigest 不是 OCTET STRING".to_string());
            }
            found_digest = Some(value(pkcs7, *v).to_vec());
            break;
        }
        let expected = found_digest.ok_or("签名属性缺少 messageDigest")?;
        let actual = digest_alg.digest(detached_content);
        if expected != actual {
            return Err("PKCS#7 messageDigest 与签名内容不一致".to_string());
        }
        // 按 CMS 规范签名输入是把 signedAttrs 的 [0] IMPLICIT 标签替换为 SET(0x31)
        let mut signed_bytes = raw(pkcs7, sa).to_vec();
        if signed_bytes.is_empty() {
            return Err("signedAttrs 为空".to_string());
        }
        signed_bytes[0] = 0x31;
        verify_rsa_signature(cert_der, digest_alg, &signed_bytes, signature)?;
    } else {
        verify_rsa_signature(cert_der, digest_alg, detached_content, signature)?;
    }
    Ok(fingerprint)
}

#[derive(Clone, Debug)]
struct ManifestSection {
    attrs: BTreeMap<String, String>,
    raw: Vec<u8>,
}

impl ManifestSection {
    fn attr_ci(&self, name: &str) -> Option<&str> {
        self.attrs
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }
    fn name(&self) -> Option<&str> {
        self.attr_ci("Name").map(|s| s.trim())
    }
}

#[derive(Clone, Debug)]
struct Manifest {
    raw: Vec<u8>,
    sections: Vec<ManifestSection>,
}

fn parse_manifest(bytes: &[u8]) -> Manifest {
    let mut sections = Vec::new();
    let mut attrs: BTreeMap<String, String> = BTreeMap::new();
    let mut section_start = 0usize;
    let mut last_content_end = 0usize;
    let mut current_key: Option<String> = None;
    let mut pos = 0usize;
    while pos < bytes.len() {
        let line_start = pos;
        let nl = bytes[pos..]
            .iter()
            .position(|&b| b == b'\n')
            .map(|i| pos + i + 1)
            .unwrap_or(bytes.len());
        let mut line_end = nl;
        if line_end > line_start && bytes[line_end - 1] == b'\n' {
            line_end -= 1;
        }
        if line_end > line_start && bytes[line_end - 1] == b'\r' {
            line_end -= 1;
        }
        let line = String::from_utf8_lossy(&bytes[line_start..line_end]).into_owned();
        if line.trim().is_empty() {
            if !attrs.is_empty() {
                sections.push(ManifestSection {
                    attrs: std::mem::take(&mut attrs),
                    raw: bytes[section_start..last_content_end].to_vec(),
                });
            }
            pos = nl;
            section_start = pos;
            last_content_end = pos;
            current_key = None;
        } else {
            last_content_end = nl;
            if let Some(rest) = line.strip_prefix(' ') {
                if let Some(k) = &current_key {
                    if let Some(v) = attrs.get_mut(k) {
                        v.push_str(rest);
                    }
                }
            } else if let Some((k, v)) = line.split_once(':') {
                let key = k.trim().to_string();
                let val = v.trim_start().to_string();
                attrs.insert(key.clone(), val);
                current_key = Some(key);
            }
            pos = nl;
        }
    }
    if !attrs.is_empty() {
        sections.push(ManifestSection {
            attrs,
            raw: bytes[section_start..last_content_end].to_vec(),
        });
    }
    Manifest {
        raw: bytes.to_vec(),
        sections,
    }
}

fn base64_decode(s: &str) -> Result<Vec<u8>, String> {
    fn val(c: u8) -> Option<u8> {
        match c {
            b'A'..=b'Z' => Some(c - b'A'),
            b'a'..=b'z' => Some(c - b'a' + 26),
            b'0'..=b'9' => Some(c - b'0' + 52),
            b'+' => Some(62),
            b'/' => Some(63),
            _ => None,
        }
    }
    let cleaned: Vec<u8> = s
        .bytes()
        .filter(|b| !matches!(b, b' ' | b'\t' | b'\r' | b'\n'))
        .collect();
    let mut out = Vec::with_capacity(cleaned.len() * 3 / 4);
    let mut i = 0usize;
    while i < cleaned.len() {
        if cleaned[i] == b'=' {
            break;
        }
        let c0 = val(*cleaned.get(i).ok_or("base64 截断")?).ok_or("base64 非法字符")?;
        let c1 = val(*cleaned.get(i + 1).ok_or("base64 截断")?).ok_or("base64 非法字符")?;
        out.push((c0 << 2) | (c1 >> 4));
        if let Some(&b2) = cleaned.get(i + 2) {
            if b2 == b'=' {
                break;
            }
            let c2 = val(b2).ok_or("base64 非法字符")?;
            out.push((c1 << 4) | (c2 >> 2));
            if let Some(&b3) = cleaned.get(i + 3) {
                if b3 == b'=' {
                    break;
                }
                let c3 = val(b3).ok_or("base64 非法字符")?;
                out.push((c2 << 6) | c3);
            }
        }
        i += 4;
    }
    Ok(out)
}

fn read_zip_entry(zip: &mut zip::ZipArchive<Cursor<&[u8]>>, name: &str) -> Option<Vec<u8>> {
    let mut f = zip.by_name(name).ok()?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf).ok()?;
    Some(buf)
}

/// 验证 JAR 签名并提取 `entry_name`（经清单摘要校验的条目字节）
pub fn verify_jar_entry(jar: &[u8], entry_name: &str) -> Result<VerifiedJar, JarVerifyError> {
    let mut zip = zip::ZipArchive::new(Cursor::new(jar))
        .map_err(|e| JarVerifyError::Invalid(format!("JAR 解析失败: {e}")))?;
    let mut names: Vec<String> = Vec::new();
    for i in 0..zip.len() {
        if let Ok(e) = zip.by_index(i) {
            names.push(e.name().to_string());
        }
    }
    let manifest_name = names
        .iter()
        .find(|n| n.eq_ignore_ascii_case("META-INF/MANIFEST.MF"))
        .cloned();
    let sig_name = names
        .iter()
        .find(|n| {
            let upper = n.to_ascii_uppercase();
            upper.starts_with("META-INF/") && !upper["META-INF/".len()..].contains('/')
                && (upper.ends_with(".RSA")
                    || upper.ends_with(".DSA")
                    || upper.ends_with(".EC"))
        })
        .cloned();
    let (Some(manifest_name), Some(sig_name)) = (manifest_name, sig_name) else {
        return Err(JarVerifyError::Unsigned);
    };
    let sf_name = {
        let base = &sig_name[..sig_name.len().saturating_sub(4)];
        let candidate = format!("{base}.SF");
        if names.iter().any(|n| n == &candidate || n.eq_ignore_ascii_case(&candidate)) {
            names
                .iter()
                .find(|n| n.eq_ignore_ascii_case(&candidate))
                .cloned()
                .unwrap_or(candidate)
        } else {
            // 有些实现签名块与 .SF 名称不完全一致：回退到第一个 META-INF/*.SF
            names
                .iter()
                .find(|n| {
                    let upper = n.to_ascii_uppercase();
                    upper.starts_with("META-INF/") && upper.ends_with(".SF")
                })
                .cloned()
                .ok_or_else(|| {
                    JarVerifyError::Invalid("JAR 缺少 META-INF/*.SF 签名清单".to_string())
                })?
        }
    };
    let manifest_bytes = read_zip_entry(&mut zip, &manifest_name)
        .ok_or_else(|| JarVerifyError::Invalid("读取 MANIFEST.MF 失败".to_string()))?;
    let sig_block = read_zip_entry(&mut zip, &sig_name)
        .ok_or_else(|| JarVerifyError::Invalid("读取签名块失败".to_string()))?;
    let sf_bytes = read_zip_entry(&mut zip, &sf_name)
        .ok_or_else(|| JarVerifyError::Invalid("读取 .SF 失败".to_string()))?;
    let entry_bytes = read_zip_entry(&mut zip, entry_name).ok_or_else(|| {
        JarVerifyError::Invalid(format!("JAR 内缺少条目 {entry_name}"))
    })?;

    let fingerprint = verify_pkcs7(&sig_block, &sf_bytes).map_err(JarVerifyError::Invalid)?;

    let manifest = parse_manifest(&manifest_bytes);
    let sf = parse_manifest(&sf_bytes);
    let sf_main = sf
        .sections
        .first()
        .ok_or_else(|| JarVerifyError::Invalid(".SF 缺少主属性".to_string()))?;

    // 1) 校验 MANIFEST.MF 整体摘要（主流 jarsigner/apksigner 均写出）
    let mut manifest_digest_verified = false;
    for alg in ALL_DIGESTS {
        let key = format!("{}-Digest-Manifest", alg.prefix());
        if let Some(b64) = sf_main.attr_ci(&key) {
            let expected = base64_decode(b64).map_err(|e| {
                JarVerifyError::Invalid(format!(".SF {key} base64 非法: {e}"))
            })?;
            let actual = alg.digest(&manifest.raw);
            if expected != actual {
                return Err(JarVerifyError::Invalid(format!(
                    "MANIFEST.MF 的 {} 摘要与 .SF 不一致",
                    alg.prefix()
                )));
            }
            manifest_digest_verified = true;
        }
    }

    // 2) 无 Digest-Manifest 时按规范校验主属性摘要 + 每个条目节摘要
    if !manifest_digest_verified {
        let manifest_main = manifest
            .sections
            .first()
            .ok_or_else(|| JarVerifyError::Invalid("MANIFEST.MF 缺少主属性".to_string()))?;
        let mut main_ok = false;
        for alg in ALL_DIGESTS {
            let key = format!("{}-Digest-Manifest-Main-Attributes", alg.prefix());
            if let Some(b64) = sf_main.attr_ci(&key) {
                let expected = base64_decode(b64).map_err(|e| {
                    JarVerifyError::Invalid(format!(".SF {key} base64 非法: {e}"))
                })?;
                let actual = alg.digest(&manifest_main.raw);
                if expected != actual {
                    return Err(JarVerifyError::Invalid(format!(
                        "MANIFEST.MF 主属性 {} 摘要不一致",
                        alg.prefix()
                    )));
                }
                main_ok = true;
            }
        }
        if !main_ok {
            return Err(JarVerifyError::Invalid(
                ".SF 缺少 MANIFEST.MF 摘要属性".to_string(),
            ));
        }
        // .SF 的每个条目节摘要应匹配 MANIFEST.MF 中对应节的原始字节
        let mut entry_sections = 0usize;
        let mut entry_digest_ok = false;
        for sec in sf.sections.iter().skip(1) {
            let Some(name) = sec.name() else { continue };
            entry_sections += 1;
            let Some(m_sec) = manifest.sections.iter().find(|s| {
                s.name().map(|n| n == name).unwrap_or(false)
            }) else {
                return Err(JarVerifyError::Invalid(format!(
                    ".SF 条目 {name} 不在 MANIFEST.MF 中"
                )));
            };
            let mut matched = false;
            for alg in ALL_DIGESTS {
                let key = format!("{}-Digest", alg.prefix());
                if let Some(b64) = sec.attr_ci(&key) {
                    let expected = base64_decode(b64).map_err(|e| {
                        JarVerifyError::Invalid(format!(
                            ".SF 条目 {name} {key} base64 非法: {e}"
                        ))
                    })?;
                    let actual = alg.digest(&m_sec.raw);
                    if expected != actual {
                        return Err(JarVerifyError::Invalid(format!(
                            "MANIFEST.MF 条目 {name} 摘要不一致"
                        )));
                    }
                    matched = true;
                    entry_digest_ok = true;
                }
            }
            if !matched {
                return Err(JarVerifyError::Invalid(format!(
                    ".SF 条目 {name} 缺少摘要"
                )));
            }
        }
        if entry_sections > 0 && !entry_digest_ok {
            return Err(JarVerifyError::Invalid(
                ".SF 条目摘要校验失败".to_string(),
            ));
        }
    }

    // 3) 校验目标条目：MANIFEST.MF 条目节摘要 == 实际条目字节
    let target = manifest
        .sections
        .iter()
        .skip(1)
        .find(|s| s.name().map(|n| n == entry_name).unwrap_or(false))
        .ok_or_else(|| {
            JarVerifyError::Invalid(format!("MANIFEST.MF 未签入条目 {entry_name}"))
        })?;
    let mut entry_ok = false;
    for alg in ALL_DIGESTS {
        let key = format!("{}-Digest", alg.prefix());
        if let Some(b64) = target.attr_ci(&key) {
            let expected = base64_decode(b64).map_err(|e| {
                JarVerifyError::Invalid(format!("条目 {entry_name} {key} base64 非法: {e}"))
            })?;
            let actual = alg.digest(&entry_bytes);
            if expected != actual {
                return Err(JarVerifyError::Invalid(format!(
                    "条目 {entry_name} 的 {} 摘要与 MANIFEST.MF 不一致",
                    alg.prefix()
                )));
            }
            entry_ok = true;
        }
    }
    if !entry_ok {
        return Err(JarVerifyError::Invalid(format!(
            "MANIFEST.MF 中条目 {entry_name} 缺少摘要"
        )));
    }

    Ok(VerifiedJar {
        fingerprint,
        entry_bytes,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_garbage_jar() {
        match verify_jar_entry(b"not a zip", "entry.json") {
            Err(JarVerifyError::Invalid(_)) => {}
            other => panic!("unexpected: {other:?}"),
        }
    }

    #[test]
    fn unsigned_jar_is_reported_unsigned() {
        use std::io::Write;
        let mut buf = Vec::new();
        {
            let mut w = zip::ZipWriter::new(Cursor::new(&mut buf));
            let opts = zip::write::SimpleFileOptions::default();
            w.start_file("entry.json", opts).unwrap();
            w.write_all(b"{}").unwrap();
            w.finish().unwrap();
        }
        match verify_jar_entry(&buf, "entry.json") {
            Err(JarVerifyError::Unsigned) => {}
            other => panic!("unexpected: {other:?}"),
        }
    }

    #[test]
    fn base64_decode_roundtrip() {
        assert_eq!(base64_decode("aGVsbG8=").unwrap(), b"hello");
        assert_eq!(base64_decode("YWJj").unwrap(), b"abc");
        assert!(base64_decode("!!").is_err());
    }

    #[test]
    fn verifies_signed_entry_jar_and_extracts_cert_fingerprint() {
        let jar = include_bytes!("testdata/entry_signed.jar");
        let verified =
            verify_jar_entry(jar, "entry.json").expect("签名 entry.jar 应验签通过");
        assert_eq!(
            verified.fingerprint,
            "A7:6B:6B:FC:E1:CB:3E:98:FF:EA:54:5D:5D:4A:E3:21:35:28:7B:F5:C5:2E:5B:21:08:21:FC:AA:22:8C:2C:37"
        );
        let text = String::from_utf8(verified.entry_bytes).unwrap();
        assert!(text.contains("\"timestamp\":1700000000000"));
    }

    #[test]
    fn tampered_entry_json_is_rejected() {
        use std::io::{Read, Write};
        let jar = include_bytes!("testdata/entry_signed.jar");
        let mut zin = zip::ZipArchive::new(Cursor::new(&jar[..])).unwrap();
        let mut out = Vec::new();
        {
            let mut zw = zip::ZipWriter::new(Cursor::new(&mut out));
            for i in 0..zin.len() {
                let mut e = zin.by_index(i).unwrap();
                let name = e.name().to_string();
                let mut data = Vec::new();
                e.read_to_end(&mut data).unwrap();
                if name == "entry.json" {
                    data.extend_from_slice(b" ");
                }
                zw.start_file(name, zip::write::SimpleFileOptions::default())
                    .unwrap();
                zw.write_all(&data).unwrap();
            }
            zw.finish().unwrap();
        }
        match verify_jar_entry(&out, "entry.json") {
            Err(JarVerifyError::Invalid(_)) => {}
            other => panic!("篡改 entry.json 后应验签失败: {other:?}"),
        }
    }

    #[test]
    fn verifies_signed_v1_jar() {
        let jar = include_bytes!("testdata/v1_signed.jar");
        let verified = verify_jar_entry(jar, "index-v1.json").expect("签名 v1 jar 应验签通过");
        assert!(verified.fingerprint.starts_with("A7:6B:6B:FC"));
        assert!(String::from_utf8_lossy(&verified.entry_bytes).contains("com.example.v1"));
    }
}
