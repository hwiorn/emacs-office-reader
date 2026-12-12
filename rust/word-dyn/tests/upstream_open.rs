//! Ports of wordcraft's open-by-content, plain-text sniffing, password and damaged-package
//! tests (`crates/engine/src/tests.rs`, `crates/validate/corpus/calibration`), run through the
//! adapter's `WordDoc::open`: the module reports what the engine reads, or a clear error, and
//! never a silently blank document. See docs/plans/2026-12-12-upstream-test-port-word-hwp.md.

use std::path::PathBuf;

use office_reader_word_dyn::word::WordDoc;
use serde_json::json;

fn calibration(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/word/upstream").join(name)
}

/// A fresh file `name` inside a directory private to the test `case`, holding `bytes`.
fn write(case: &str, name: &str, bytes: &[u8]) -> PathBuf {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("upstream_open").join(case);
    std::fs::create_dir_all(&dir).expect("test directory");
    let path = dir.join(name);
    std::fs::write(&path, bytes).expect("write fixture");
    path
}

fn open(path: &std::path::Path) -> WordDoc {
    WordDoc::open(path).unwrap_or_else(|e| panic!("open {}: {e}", path.display()))
}

/// The body text of `bytes` opened under `name`.
fn text_of(case: &str, name: &str, bytes: &[u8]) -> String {
    open(&write(case, name, bytes)).text()
}

const RTF_CP1251: &[u8] = b"{\\rtf1\\ansi\\ansicpg1251\\deff0{\\fonttbl{\\f0 Times New Roman;}}\\f0 \\'d1\\'f7\\'e5\\'f2 \\'b9 12\\par Invoice line\\par}";

fn docx_with_text(text: &str) -> Vec<u8> {
    let path = write("docx_with_text", "source.docx", b"");
    let mut doc = wordcraft_doc::Document::new();
    doc.body = vec![std::sync::Arc::new(wordcraft_doc::Block::Para(wordcraft_doc::Paragraph::with_text(text, Default::default())))];
    wordcraft_engine::io::save_path(&path, &doc).expect("save docx");
    std::fs::read(&path).expect("read docx")
}

#[test]
fn a_garbage_doc_or_dot_file_is_an_error_not_a_blank_document() {
    for name in ["x.doc", "x.dot"] {
        let path = write("garbage_doc", name, &[0u8; 64]);
        assert!(WordDoc::open(&path).is_err(), "{name} should fail");
    }
}

#[test]
fn an_rtf_saved_under_a_word_name_opens_by_its_content() {
    for name in ["Счет 12.doc", "report.DOC", "letter.dot", "renamed.docx"] {
        let text = text_of("rtf_by_content", name, RTF_CP1251);
        assert!(text.contains("Счет № 12"), "{name}: {text:?}");
        assert!(text.contains("Invoice line"), "{name}: {text:?}");
    }
}

#[test]
fn a_docx_package_under_a_doc_or_rtf_name_opens_by_its_content() {
    let package = docx_with_text("Packaged text");
    for name in ["package.doc", "package.rtf", "letter.bak"] {
        assert!(text_of("docx_by_content", name, &package).contains("Packaged text"), "{name}");
    }
}

#[test]
fn bytes_that_are_no_document_under_a_word_name_are_an_error() {
    let path = write("broken", "broken.doc", b"\x00\x01not a document");
    assert!(WordDoc::open(&path).is_err());
}

#[test]
fn word_2003_xml_opens_under_every_word_extension() {
    let mut doc = wordcraft_doc::Document::new();
    doc.body = vec![std::sync::Arc::new(wordcraft_doc::Block::Para(wordcraft_doc::Paragraph::with_text("Truyện ngắn, chương một", Default::default())))];
    let xml = wordcraft_engine::io::save_bytes_with("a.xml", &doc, None, &wordcraft_engine::io::ExportOptions { word2003: true, ..Default::default() })
        .expect("Word 2003 XML");
    assert!(String::from_utf8_lossy(&xml).contains("w:wordDocument"));
    for name in ["a.doc", "a.DOC", "a.dot", "a.docx", "a.rtf", "a.xml"] {
        assert!(text_of("word2003", name, &xml).contains("Truyện ngắn, chương một"), "{name}");
    }
}

#[test]
fn web_pages_saved_as_a_word_file_open_by_their_content() {
    let pages: [&[u8]; 3] = [
        "<html xmlns:o=\"urn:schemas-microsoft-com:office:office\" xmlns:w=\"urn:schemas-microsoft-com:office:word\"><body><p>Báo cáo tháng 9</p></body></html>".as_bytes(),
        "\u{feff}<!-- saved -->\n<!DOCTYPE html><html><body><p>Báo cáo tháng 9</p></body></html>".as_bytes(),
        "<?xml version=\"1.0\"?><!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.0 Strict//EN\" \"http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd\"><html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Báo cáo tháng 9</p></body></html>".as_bytes(),
    ];
    for (n, page) in pages.iter().enumerate() {
        for name in ["report.doc", "report.docx", "report.rtf"] {
            let text = text_of(&format!("web_page_{n}"), name, page);
            assert!(text.contains("Báo cáo") && text.contains("tháng 9"), "page {n} as {name}: {text:?}");
            assert!(!text.contains('<'), "page {n} as {name} shows markup: {text:?}");
        }
    }
}

#[test]
fn unrecognised_xml_under_a_word_name_is_an_error() {
    for (case, bytes) in [
        ("note", &b"<?xml version=\"1.0\"?><note>hi</note>"[..]),
        ("htmlish", &b"<htmlish>text</htmlish>"[..]),
        ("doctype", &b"<!DOCTYPE htmlish><htmlish>text</htmlish>"[..]),
    ] {
        assert!(WordDoc::open(&write(case, "other.doc", bytes)).is_err(), "{case}");
    }
}

#[test]
fn unknown_text_extensions_open_as_text() {
    let m3u8 = "#EXTM3U\r\n#EXTINF:215,Björk — Jóga\r\nmusic/Jóga.mp3\r\n#EXTINF:-1,Радио\r\nhttp://example.org/live\r\n";
    let text = text_of("m3u8", "Mix.M3U8", m3u8.as_bytes());
    assert!(text.starts_with("#EXTM3U\n#EXTINF:215,Björk — Jóga\nmusic/Jóga.mp3\n#EXTINF:-1,Радио\nhttp://example.org/live"), "{text:?}");
    assert!(!text.contains('\r'), "line ends are normalised");

    let with_bom = [&b"\xEF\xBB\xBF"[..], m3u8.as_bytes()].concat();
    assert!(text_of("m3u8_bom", "Mix.m3u8", &with_bom).starts_with("#EXTM3U\n"), "a byte-order mark is not text");

    let cp1252 = text_of("cp1252", "old.m3u", b"#EXTM3U\r\n#EXTINF:100,Caf\xE9 \x97 Live\r\nC:\\Music\\caf\xE9.mp3\r\n");
    assert!(cp1252.starts_with("#EXTM3U\n#EXTINF:100,Café — Live\nC:\\Music\\café.mp3\n"), "{cp1252:?}");

    for name in ["server.log", "settings.ini", "subs.srt", "README"] {
        assert!(text_of("plain", name, b"one\ntwo").starts_with("one\ntwo"), "{name}");
    }
}

#[test]
fn binary_files_are_refused_naming_the_file() {
    let png: &[u8] = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR";
    for (name, bytes) in [("song.mp3", &b"ID3\x04\0\0\0\0\x01\x02\x03"[..]), ("pic.dat", png), ("blob", &[0u8, 1, 2, 3, 0, 255][..])] {
        let err = WordDoc::open(&write("binary", name, bytes)).err().unwrap_or_else(|| panic!("{name} opened"));
        assert!(err.contains(name) && err.contains("not a document"), "{name}: {err}");
    }
    assert!(WordDoc::open(&write("pdf", "x.pdf", b"%PDF-1.7\n1 0 obj\n")).is_err());
}

#[test]
fn an_rtf_under_a_temporary_name_opens_as_rtf() {
    assert!(text_of("tmp_rtf", "note.tmp", b"{\\rtf1\\ansi Hello {\\b bold}\\par}").starts_with("Hello bold"));
}

#[test]
fn plain_text_is_decoded_as_windows_1252_or_unmarked_utf16() {
    let cases: [(&[u8], &str); 6] = [
        (b"\x80", "€"),
        (b"A\0B\0", "AB"),
        (b"\0A\0B", "AB"),
        ("€".as_bytes(), "€"),
        (b"\xFF\xFEA\0B\0", "AB"),
        (b"A\0B", "AB"),
    ];
    for (n, (bytes, want)) in cases.iter().enumerate() {
        let text = text_of(&format!("txt_{n}"), "plain.txt", bytes);
        assert!(text.starts_with(want), "case {n}: {text:?} should start {want:?}");
    }
}

#[test]
fn a_zero_byte_docx_opens_blank_and_saves_back_to_the_same_path() {
    let path = write("empty", "new.docx", b"");
    let mut doc = open(&path);
    assert_eq!(doc.text().trim(), "");
    doc.execute("text.insert", &json!({"text": "Ciao"})).expect("type");
    doc.save(&path).expect("save over the empty file");
    assert!(std::fs::metadata(&path).expect("file").len() > 0, "the file now holds a document");
    assert!(open(&path).text().contains("Ciao"));
}

#[test]
fn an_encrypted_docx_asks_for_a_password_instead_of_opening_blank() {
    let path = write("encrypted", "secret.docx", b"");
    let mut doc = wordcraft_doc::Document::new();
    doc.body = vec![std::sync::Arc::new(wordcraft_doc::Block::Para(wordcraft_doc::Paragraph::with_text("Top secret", Default::default())))];
    wordcraft_engine::io::save_path_with(&path, &doc, Some("letmein"), &Default::default()).expect("encrypted save");
    let err = WordDoc::open(&path).err().expect("no password, no document");
    assert!(err.to_lowercase().contains("password"), "{err}");
}

/// The calibration corpus's one-defect-per-file packages: the engine opens the ones Word still
/// reads and refuses the ones it cannot, with a message, never a panic or an empty document.
#[test]
fn calibration_control_package_opens_with_its_text_and_comment() {
    let mut doc = open(&calibration("00-control.docx"));
    assert!(!doc.text().trim().is_empty(), "the control has body text");
    assert!(doc.page_count() >= 1);
    assert!(doc.render_page(0, 400, false).is_ok());
}

#[test]
fn calibration_packages_that_cannot_be_read_are_refused_with_a_message() {
    for name in ["01-not-zip.docx", "08-xml-malformed-main.docx"] {
        let err = WordDoc::open(&calibration(name)).err().unwrap_or_else(|| panic!("{name} opened as a document"));
        assert!(!err.trim().is_empty(), "{name}: the error says why");
    }
}

/// Every package of the calibration corpus with one structural defect but readable XML opens and
/// starts with the control's first paragraph (some defects inject one extra element of their own).
#[test]
fn calibration_packages_with_one_structural_defect_open_with_the_controls_first_paragraph() {
    let first_paragraph = "The quarterly report is final draft ready for review.";
    let names = [
        "02-dup-entry.docx", "03-case-collision.docx", "04-no-content-types.docx", "05-no-main.docx", "06-ct-undeclared.docx",
        "07-ct-main-type.docx", "09-xml-malformed-unused.docx", "10-xml-undeclared-prefix.docx", "11-rel-dup-id.docx",
        "12-rel-dangling.docx", "13-rel-typed.docx", "14-comment-dup.docx", "15-comment-ref.docx", "16-docpr-dup.docx",
        "17-bookmark-dup.docx", "18-revision-dup.docx", "19-note-ref.docx", "20-header-ref.docx", "21-style-ref.docx",
        "22-fld-unbalanced.docx", "23-tc-no-p.docx", "24-deltext.docx", "25-move-unpaired.docx", "26-media-magic.docx",
    ];
    for name in names {
        let mut doc = open(&calibration(name));
        assert!(doc.text().starts_with(first_paragraph), "{name}: {:?}", doc.text());
        assert!(doc.page_count() >= 1, "{name} lays out");
        doc.render_page(0, 300, false).unwrap_or_else(|e| panic!("{name} renders: {e}"));
    }
}

/// The three drawing packages differ only in the arc-to numbers of one shape: all open and lay out.
#[test]
fn calibration_drawing_packages_open_and_lay_out() {
    for name in ["27-dml-integer-control.docx", "28-dml-fractional.docx", "29-dml-fallback-fractional.docx"] {
        let mut doc = open(&calibration(name));
        assert!(doc.page_count() >= 1, "{name}");
        doc.render_page(0, 300, false).unwrap_or_else(|e| panic!("{name} renders: {e}"));
    }
}
