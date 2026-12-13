//! DRM-protected books are refused with the name of the scheme; font
//! obfuscation is ordinary and stays readable.

use office_reader_epub_dyn::book::Book;
use office_reader_epub_dyn::drm;
use office_reader_epub_dyn::store::Store;
use office_reader_epub_dyn::validate::{self, Severity};
use std::path::PathBuf;

const ADEPT_NS: &str = "http://ns.adobe.com/adept";
const AES: &str = "http://www.w3.org/2001/04/xmlenc#aes128-cbc";

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/epub").join(name)
}

/// The `epub2.epub` fixture with the given extra entries added.
fn with_entries(entries: &[(&str, &str)]) -> Vec<u8> {
    let mut store = Store::new(std::fs::read(fixture("epub2.epub")).unwrap().into()).unwrap();
    for (name, body) in entries {
        store.put(name, body.as_bytes().to_vec());
    }
    store.to_bytes().unwrap()
}

fn encryption(algorithm: &str, extra: &str) -> String {
    format!(
        r#"<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:EncryptionMethod Algorithm="{algorithm}"/>{extra}<enc:CipherData><enc:CipherReference URI="EPUB/text/ch001.xhtml"/></enc:CipherData></enc:EncryptedData></encryption>"#
    )
}

fn refusal(entries: &[(&str, &str)]) -> String {
    Book::from_bytes(with_entries(entries)).err().expect("a DRM-protected book must be refused")
}

#[test]
fn a_plain_book_has_no_drm() {
    let store = Store::new(std::fs::read(fixture("epub2.epub")).unwrap().into()).unwrap();
    assert_eq!(drm::detect(&store), None);
    assert!(Book::open(&fixture("epub2.epub")).is_ok());
}

#[test]
fn adobe_adept_rights_are_refused_by_name() {
    let rights = format!(r#"<adept:rights xmlns:adept="{ADEPT_NS}"><adept:licenseToken/></adept:rights>"#);
    assert_eq!(refusal(&[("META-INF/rights.xml", &rights)]), "DRM-protected (Adobe ADEPT); office-reader does not remove DRM");
}

#[test]
fn kobo_rights_are_refused_by_name() {
    let rights = r#"<rights><kdrm>kobo license</kdrm></rights>"#;
    assert_eq!(refusal(&[("META-INF/rights.xml", rights)]), "DRM-protected (Kobo); office-reader does not remove DRM");
}

#[test]
fn unidentified_rights_are_still_refused() {
    let message = refusal(&[("META-INF/rights.xml", "<rights/>")]);
    assert_eq!(message, "DRM-protected (rights.xml license); office-reader does not remove DRM");
}

#[test]
fn fairplay_and_lcp_markers_are_refused_by_name() {
    assert_eq!(
        refusal(&[("META-INF/sinf.xml", "<sinf/>")]),
        "DRM-protected (Apple FairPlay); office-reader does not remove DRM"
    );
    assert_eq!(
        refusal(&[("META-INF/license.lcpl", "{}")]),
        "DRM-protected (Readium LCP); office-reader does not remove DRM"
    );
}

#[test]
fn encrypted_resources_are_refused_with_their_algorithm() {
    let message = refusal(&[("META-INF/encryption.xml", &encryption(AES, ""))]);
    assert_eq!(message, format!("DRM-protected (encrypted resources, {AES}); office-reader does not remove DRM"));
    let keyed = encryption(AES, &format!(r#"<enc:KeyInfo><resource xmlns="{ADEPT_NS}"/></enc:KeyInfo>"#));
    assert_eq!(
        refusal(&[("META-INF/encryption.xml", &keyed)]),
        "DRM-protected (Adobe ADEPT); office-reader does not remove DRM"
    );
}

#[test]
fn font_obfuscation_is_not_drm() {
    for algorithm in ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"] {
        let bytes = with_entries(&[("META-INF/encryption.xml", &encryption(algorithm, ""))]);
        assert!(Book::from_bytes(bytes).is_ok(), "{algorithm} is font obfuscation");
    }
}

#[test]
fn a_marker_wins_over_obfuscation_declared_next_to_it() {
    let obfuscated = encryption("http://www.idpf.org/2008/embedding", "");
    let message = refusal(&[("META-INF/encryption.xml", &obfuscated), ("META-INF/license.lcpl", "{}")]);
    assert!(message.contains("Readium LCP"), "{message}");
}

#[test]
fn opening_a_file_refuses_the_same_way() {
    let dir = std::env::temp_dir().join(format!("office-reader-epub-drm-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("locked.epub");
    std::fs::write(&path, with_entries(&[("META-INF/sinf.xml", "<sinf/>")])).unwrap();
    let message = Book::open(&path).err().expect("refused");
    assert_eq!(message, "DRM-protected (Apple FairPlay); office-reader does not remove DRM");
    assert_eq!(drm::refusal(&path).unwrap().as_deref(), Some(message.as_str()));
    assert_eq!(drm::refusal(&fixture("epub2.epub")).unwrap(), None);
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn validation_reports_drm_as_an_error() {
    let store = Store::new(with_entries(&[("META-INF/rights.xml", "<rights/>")]).into()).unwrap();
    let found = validate::internal(&store, "EPUB/content.opf");
    let drm_finding = found.iter().find(|f| f.message.contains("DRM-protected")).expect("a DRM finding");
    assert_eq!(drm_finding.severity, Severity::Error);
    assert_eq!(drm_finding.file, "META-INF/rights.xml");
}
