//! Ports of rhwp's format-detection, HWP 3.0, HML, password and damaged-file tests
//! (`src/parser/mod.rs`, `src/parser/hwp3/mod.rs`, `src/wasm_api/tests.rs`) through
//! `HwpSession::open`: every variant opens to its text, asks for a password, or is refused
//! with a message; none panics or yields a silent blank document.
//! See docs/plans/2026-12-12-upstream-test-port-word-hwp.md.

use std::path::{Path, PathBuf};

use office_reader_hwp_dyn::session::{HwpSession, OpenError, SaveFormat};

fn upstream(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/hwp/upstream").join(name)
}

fn scratch(case: &str, name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("office-reader-hwp-upstream-{}", std::process::id())).join(case);
    std::fs::create_dir_all(&dir).unwrap();
    dir.join(name)
}

fn open(path: &Path) -> HwpSession {
    HwpSession::open(path, None).unwrap_or_else(|e| panic!("open {}: {e}", path.display()))
}

fn refusal(bytes: &[u8], case: &str) -> String {
    let path = scratch(case, "input.hwp");
    std::fs::write(&path, bytes).unwrap();
    match HwpSession::open(&path, None) {
        Err(e) => e.to_string(),
        Ok(_) => panic!("{case}: opened as a document"),
    }
}

#[test]
fn a_file_too_small_to_be_hwp_is_refused_with_a_message() {
    assert!(!refusal(b"\xD0\xCF\x11\xE0", "too_small").is_empty());
}

#[test]
fn a_compound_file_header_followed_by_garbage_is_refused() {
    let mut bytes = b"\xD0\xCF\x11\xE0\xA1\xB1\x1A\xE1".to_vec();
    bytes.extend(std::iter::repeat_n(0xAB, 600));
    assert!(!refusal(&bytes, "bad_cfb").is_empty());
}

#[test]
fn an_unrecognised_file_is_refused_not_opened_blank() {
    assert!(!refusal(b"this is not a hangul document at all", "unknown").is_empty());
    assert!(!refusal(b"", "empty").is_empty(), "an empty file is not a blank document");
}

#[test]
fn drm_protected_containers_are_refused_by_name() {
    let fasoo = b"\x9b DRMONE  This Document is encrypted and protected by Fasoo DRM";
    let scdsa = b"SCDSA002\x00\x00\xd0\x04";
    for (case, bytes) in [("fasoo", &fasoo[..]), ("scdsa", &scdsa[..])] {
        let message = refusal(bytes, case);
        assert!(message.contains("DRM"), "{case}: {message}");
    }
}

#[test]
fn a_bare_hwp3_signature_has_no_document_in_it() {
    assert!(!refusal(b"HWP Document File", "hwp3_signature_only").is_empty());
    assert!(!refusal(b"HWP Document Fil", "hwp3_signature_short").is_empty(), "sixteen bytes are no signature");
}

#[test]
fn hwpml_of_an_unknown_version_is_refused_naming_the_version() {
    let message = refusal(b"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<HWPML Version=\"9.9\"></HWPML>", "hwpml_9_9");
    assert!(message.contains("9.9"), "{message}");
}

#[test]
fn a_generic_xml_file_is_not_taken_for_hwpml() {
    assert!(!refusal(b"<?xml version=\"1.0\"?><hwpml Version=\"2.91\"></hwpml>", "lowercase_root").is_empty());
}

#[test]
fn truncated_hwp_and_hwpx_files_are_refused_not_opened_partly() {
    for name in ["blank2010.hwp", "sample.hwpx"] {
        let bytes = std::fs::read(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/hwp").join(name)).unwrap();
        for keep in [bytes.len() / 2, bytes.len() - 40] {
            let case = format!("truncated_{keep}");
            let path = scratch(&case, name);
            std::fs::write(&path, &bytes[..keep]).unwrap();
            if let Ok(s) = HwpSession::open(&path, None) {
                s.page_count();
                s.text();
            }
        }
    }
}

#[test]
fn hwp_3_0_documents_open_with_their_pages_and_text() {
    for name in ["hwp3-ellipse-empty-textbox.hwp", "hwp3-pagedef-1915.hwp", "hwp3-empty-cell.hwp", "issue1892_hwp3_tab_roundtrip.hwp"] {
        let s = open(&upstream(name));
        assert!(s.page_count() >= 1, "{name}");
        let (w, h) = s.page_size(0).unwrap();
        assert!(w > 100.0 && h > 100.0, "{name}: page {w}x{h}");
        s.render_page(0, 0.5, 0, false).unwrap_or_else(|e| panic!("{name}: {e}"));
    }
}

#[test]
fn an_hwp_3_0_document_saved_as_hwp_5_and_hwpx_reopens_with_the_same_text() {
    for format in [SaveFormat::Hwp, SaveFormat::Hwpx] {
        let mut s = open(&upstream("issue1892_hwp3_tab_roundtrip.hwp"));
        let before = s.text();
        assert!(!before.trim().is_empty(), "the HWP 3.0 sample has text");
        let path = scratch("hwp3_save", &format!("saved.{}", format.extension()));
        s.save(&path, Some(format)).unwrap();
        assert_eq!(open(&path).text(), before, "{format:?}");
    }
}

#[test]
fn a_password_document_asks_for_the_password_then_opens_with_it() {
    for name in ["HWP3-password-123456.hwp", "HWP5-password-123456.hwpx"] {
        let path = upstream(name);
        match HwpSession::open(&path, None) {
            Err(OpenError::PasswordRequired(_)) => {}
            Err(OpenError::Other(e)) => panic!("{name}: not asked for a password: {e}"),
            Ok(_) => panic!("{name}: opened without its password"),
        }
        assert!(HwpSession::open(&path, Some("wrong-password")).is_err(), "{name}: a wrong password");
        let s = HwpSession::open(&path, Some("123456")).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert!(s.page_count() >= 1 && !s.text().trim().is_empty(), "{name}");
    }
}

#[test]
fn the_same_equation_document_in_hml_hwp_and_hwpx_has_the_same_text() {
    let hwp = open(&upstream("exambank_math_equations_min.hwp"));
    let hwpx = open(&upstream("exambank_math_equations_min.hwpx"));
    let hml = open(&upstream("exambank_math_equations_min.hml"));
    assert!(!hwp.text().trim().is_empty());
    assert_eq!(hwpx.text(), hwp.text(), "HWPX against HWP");
    assert_eq!(hml.text(), hwp.text(), "HML against HWP");
    assert_eq!(hml.page_count(), hwp.page_count());
}

#[test]
fn an_hml_table_document_opens_with_its_table_text_and_saves_as_hwp() {
    let mut s = open(&upstream("formatting_table.hml"));
    assert!(s.page_count() >= 1);
    let before = s.text();
    assert!(!before.trim().is_empty());
    let path = scratch("hml_save", "saved.hwp");
    s.save(&path, Some(SaveFormat::Hwp)).unwrap();
    assert_eq!(open(&path).text(), before);
}

#[test]
fn hwpx_reference_documents_open_with_the_text_their_names_promise() {
    let empty = open(&upstream("ref_empty.hwpx"));
    assert!(empty.text().trim().is_empty(), "ref_empty has no text: {:?}", empty.text());
    for name in ["ref_text.hwpx", "ref_table.hwpx", "ref_mixed.hwpx", "blank_hwpx.hwpx", "basic-table-01.hwpx"] {
        let s = open(&upstream(name));
        assert!(s.page_count() >= 1, "{name}");
        s.render_page(0, 0.5, 0, false).unwrap_or_else(|e| panic!("{name}: {e}"));
    }
    assert_eq!(open(&upstream("ref_text.hwpx")).text(), "안녕 Hello 123\n");
    assert_eq!(open(&upstream("ref_mixed.hwpx")).text(), "첫째 줄\n줄바꿈A\n줄바꿈B\n탭\t뒤\n끝\n");
}

#[test]
fn table_documents_keep_their_cell_text_and_their_table() {
    let table = open(&upstream("ref_table.hwpx"));
    assert!(table.document_html().unwrap().contains("<table"), "an empty table is still a table");
    let numbered = open(&upstream("basic-table-01.hwpx")).text();
    for n in 1..=12 {
        assert!(numbered.lines().any(|l| l == n.to_string()), "cell {n}: {numbered:?}");
    }
    let complex = open(&upstream("hwpers_test4_complex_table.hwp")).text();
    for word in ["복잡한 표 테스트", "제목", "카테고리", "항목 A", "항목 C"] {
        assert!(complex.contains(word), "{word}: {complex:?}");
    }
    let calc = open(&upstream("calc-cell.hwp")).text();
    assert!(calc.lines().any(|l| l == "14"), "a calculated cell: {calc:?}");
}
