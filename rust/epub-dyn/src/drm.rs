//! DRM detection. A protected book is refused by name and never decrypted:
//! the markers are Readium LCP's `license.lcpl`, Apple FairPlay's `sinf.xml`,
//! a `rights.xml` license (Adobe ADEPT, Kobo) and `encryption.xml` entries
//! whose algorithm is not one of the two font-obfuscation ones.

use crate::convert;
use crate::store::Store;
use crate::xml::Document;
use std::path::Path;

const LCP: &str = "META-INF/license.lcpl";
const FAIRPLAY: &str = "META-INF/sinf.xml";
const RIGHTS: &str = "META-INF/rights.xml";
const ENCRYPTION: &str = "META-INF/encryption.xml";
const ADEPT_NS: &str = "http://ns.adobe.com/adept";
const OBFUSCATION: [&str; 2] = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Drm {
    /// Human-readable name of the scheme, e.g. "Adobe ADEPT".
    pub scheme: String,
    /// The archive entry that revealed it.
    pub file: &'static str,
}

impl Drm {
    pub fn message(&self) -> String {
        office_common::kindle::drm_message(&self.scheme)
    }
}

fn text(store: &Store, name: &str) -> String {
    store.read(name).map(|bytes| String::from_utf8_lossy(&bytes).into_owned()).unwrap_or_default()
}

fn rights_scheme(src: &str) -> &'static str {
    let lower = src.to_lowercase();
    if src.contains(ADEPT_NS) {
        "Adobe ADEPT"
    } else if lower.contains("kobo") || lower.contains("kdrm") {
        "Kobo"
    } else {
        "rights.xml license"
    }
}

/// The scheme of the first encrypted resource that is not font obfuscation.
fn encryption_scheme(src: &str) -> Option<String> {
    let doc = match Document::parse(src) {
        Ok(doc) => doc,
        Err(_) => return Some("malformed encryption.xml".to_string()),
    };
    let algorithm = doc
        .elements()
        .into_iter()
        .filter(|&el| doc.local(el) == "EncryptionMethod")
        .filter_map(|el| doc.attr(el, "Algorithm"))
        .find(|a| !OBFUSCATION.contains(&a.as_str()))?;
    Some(if src.contains(ADEPT_NS) { "Adobe ADEPT".to_string() } else { format!("encrypted resources, {algorithm}") })
}

pub fn detect(store: &Store) -> Option<Drm> {
    if store.contains(LCP) {
        return Some(Drm { scheme: "Readium LCP".into(), file: LCP });
    }
    if store.contains(FAIRPLAY) {
        return Some(Drm { scheme: "Apple FairPlay".into(), file: FAIRPLAY });
    }
    if store.contains(RIGHTS) {
        return Some(Drm { scheme: rights_scheme(&text(store, RIGHTS)).into(), file: RIGHTS });
    }
    if store.contains(ENCRYPTION) {
        return encryption_scheme(&text(store, ENCRYPTION)).map(|scheme| Drm { scheme, file: ENCRYPTION });
    }
    None
}

/// The refusal message for the book at `path`, `None` when it is not refused by name: DRM of
/// any scheme, KFX, Topaz or a print replica.
pub fn refusal(path: &Path) -> Result<Option<String>, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
    if let Some(message) = convert::refusal(&bytes) {
        return Ok(Some(message));
    }
    let store = Store::new(bytes.into())?;
    Ok(detect(&store).map(|drm| drm.message()))
}
