//! A Kindle Print Replica (AZW4) is a PDF in a Kindle container: the PDF comes out byte for byte
//! and the session opens it. The fixture is built from the documented structure around
//! four-pages.pdf (test/fixtures/azw4/SOURCES.md).

use std::path::{Path, PathBuf};

use office_reader_pdf_dyn::azw4;
use office_reader_pdf_dyn::session::PdfSession;

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures")
}

#[test]
fn the_pdf_inside_a_print_replica_comes_out_unchanged() {
    let pdf = azw4::extract(&fixtures().join("azw4/four-pages.azw4")).unwrap();
    assert_eq!(pdf, std::fs::read(fixtures().join("pdf/four-pages.pdf")).unwrap());
}

#[test]
fn the_extracted_pdf_opens_with_all_its_pages() {
    let dir = std::env::temp_dir().join(format!("pdf-dyn-azw4-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let out = dir.join("book.pdf");
    azw4::extract_to(&fixtures().join("azw4/four-pages.azw4"), &out).unwrap();
    let mut session = PdfSession::open(&out, None).unwrap();
    assert_eq!(session.page_count().unwrap(), 4);
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_drm_protected_print_replica_is_refused_by_name() {
    let dir = std::env::temp_dir().join(format!("pdf-dyn-azw4-drm-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut bytes = std::fs::read(fixtures().join("azw4/four-pages.azw4")).unwrap();
    let record0 = u32::from_be_bytes(bytes[78..82].try_into().unwrap()) as usize;
    bytes[record0 + 12..record0 + 14].copy_from_slice(&2u16.to_be_bytes());
    let file = dir.join("drm.azw4");
    std::fs::write(&file, &bytes).unwrap();
    assert_eq!(
        azw4::extract(&file).unwrap_err(),
        "DRM-protected (Mobipocket encryption); office-reader does not remove DRM"
    );
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn files_that_are_not_print_replicas_say_so() {
    let epub = fixtures().join("epub/epub2.epub");
    assert!(azw4::extract(&epub).unwrap_err().contains("not a Kindle Print Replica"));
    let mobi = fixtures().join("mobi/yellow-wallpaper-gutenberg.mobi");
    assert!(azw4::extract(&mobi).unwrap_err().contains("no embedded PDF"));
    assert!(azw4::extract(&fixtures().join("azw4/missing.azw4")).unwrap_err().contains("cannot read"));
}
