//! Offline IP attribution (country / ASN / organisation) for connection
//! details. Reads the GeoIP databases the rules module already provisions
//! under `<data_dir>/geo/` (`country.mmdb`, `GeoLite2-ASN.mmdb`); never
//! performs network I/O. Adapted from meow-android's `ip_info.rs`.
//!
//! The reader is re-mapped when a geodata update replaces the file (atomic
//! rename changes the inode / mtime), so a refreshed database takes effect on
//! the next lookup without restarting the engine.

use maxminddb::{Mmap, PathElement, Reader};
use serde::Serialize;
use std::net::IpAddr;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

const COUNTRY_DB: &str = "country.mmdb";
const ASN_DB: &str = "GeoLite2-ASN.mmdb";

#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct IpInfo {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub country: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub asn: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub org: Option<String>,
}

impl IpInfo {
    pub(crate) fn is_empty(&self) -> bool {
        self.country.is_none() && self.asn.is_none() && self.org.is_none()
    }
}

struct Db {
    path: PathBuf,
    stamp: (u64, u64, i64, i64),
    reader: Reader<Mmap>,
}

static COUNTRY: Mutex<Option<Db>> = Mutex::new(None);
static ASN: Mutex<Option<Db>> = Mutex::new(None);

fn stamp(meta: &std::fs::Metadata) -> (u64, u64, i64, i64) {
    (meta.ino(), meta.len(), meta.mtime(), meta.mtime_nsec())
}

fn with_db<T>(
    slot: &Mutex<Option<Db>>,
    path: &Path,
    f: impl FnOnce(&Reader<Mmap>) -> Option<T>,
) -> Option<T> {
    let stamp = stamp(&std::fs::metadata(path).ok()?);
    let mut slot = slot.lock().unwrap_or_else(|e| e.into_inner());
    let fresh = slot
        .as_ref()
        .is_some_and(|db| db.path == path && db.stamp == stamp);
    if !fresh {
        *slot = None;
        // SAFETY: the geo updater writes a sibling and renames it over the
        // path, leaving this mapping on the old inode; nothing rewrites the
        // mapped file in place.
        let reader = unsafe { Reader::open_mmap(path) }.ok()?;
        *slot = Some(Db {
            path: path.to_owned(),
            stamp,
            reader,
        });
    }
    f(&slot.as_ref()?.reader)
}

fn country(reader: &Reader<impl AsRef<[u8]>>, ip: IpAddr) -> Option<String> {
    let found = reader.lookup(ip).ok()?;
    ["country", "registered_country"].iter().find_map(|key| {
        let code = found
            .decode_path::<&str>(&[PathElement::Key(key), PathElement::Key("iso_code")])
            .ok()??;
        (!code.is_empty()).then(|| code.to_owned())
    })
}

fn asn(reader: &Reader<impl AsRef<[u8]>>, ip: IpAddr) -> (Option<u32>, Option<String>) {
    let Some(found) = reader.lookup(ip).ok() else {
        return (None, None);
    };
    let number = found
        .decode_path::<u32>(&[PathElement::Key("autonomous_system_number")])
        .ok()
        .flatten();
    let org = found
        .decode_path::<&str>(&[PathElement::Key("autonomous_system_organization")])
        .ok()
        .flatten()
        .filter(|org| !org.is_empty())
        .map(str::to_owned);
    (number, org)
}

/// Offline lookup in `<data_dir>/geo/`. Missing/corrupt databases yield an
/// empty [`IpInfo`] rather than an error.
pub(crate) fn lookup(data_dir: &str, ip: IpAddr) -> IpInfo {
    if data_dir.trim().is_empty() {
        return IpInfo::default();
    }
    let dir = Path::new(data_dir).join("geo");
    if !dir.is_dir() {
        return IpInfo::default();
    }
    let ip = ip.to_canonical();
    let country = with_db(&COUNTRY, &dir.join(COUNTRY_DB), |r| country(r, ip));
    let (asn, org) = with_db(&ASN, &dir.join(ASN_DB), |r| Some(asn(r, ip))).unwrap_or_default();
    IpInfo { country, asn, org }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_databases_answer_nothing() {
        let dir = std::env::temp_dir().join("gstore-ip-info-missing");
        assert!(lookup(dir.to_str().unwrap(), "8.8.8.8".parse().unwrap()).is_empty());
        assert_eq!(
            serde_json::to_string(&IpInfo::default()).unwrap(),
            "{}"
        );
        assert!(lookup("", "8.8.8.8".parse().unwrap()).is_empty());
    }
}
