//! Scenarios of the pdfcraft test suite (crates/automation/tests/it, crates/cos/tests, the
//! sign test data) run through `PdfSession`, the way the Emacs commands reach the engine. The
//! documents are written here the way the upstream tests write them. The inventory with every
//! upstream case and its disposition is docs/plans/2026-12-12-upstream-test-port.md.

use std::path::{Path, PathBuf};

use office_reader_pdf_dyn::session::PdfSession;
use serde_json::{json, Value};

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/pdf").join(name)
}

/// A fresh temporary directory for one test.
fn dir(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("pdf-dyn-upstream-{tag}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// A classic-xref PDF whose object `n` (1-based) is `objs[n - 1]`; object 1 is the catalog.
fn pdf_of(objs: &[String]) -> Vec<u8> {
    let mut out = b"%PDF-1.7\n".to_vec();
    let mut offsets = Vec::new();
    for (i, o) in objs.iter().enumerate() {
        offsets.push(out.len());
        out.extend_from_slice(format!("{} 0 obj\n{o}\nendobj\n", i + 1).as_bytes());
    }
    let xref = out.len();
    out.extend_from_slice(format!("xref\n0 {}\n0000000000 65535 f \n", objs.len() + 1).as_bytes());
    for o in offsets {
        out.extend_from_slice(format!("{o:010} 00000 n \n").as_bytes());
    }
    out.extend_from_slice(
        format!("trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n", objs.len() + 1).as_bytes(),
    );
    out
}

fn stream(body: &str) -> String {
    format!("<< /Length {} >>\nstream\n{body}\nendstream", body.len())
}

/// `n` 200x300 pt pages reading "Page 1", "Page 2", ...; page `i` (0-based) is object `4 + 2i`.
fn pages_pdf(n: usize, catalog: &str) -> Vec<u8> {
    let kids: Vec<String> = (0..n).map(|i| format!("{} 0 R", 4 + 2 * i)).collect();
    let mut objs = vec![
        format!("<< /Type /Catalog /Pages 2 0 R {catalog} >>"),
        format!("<< /Type /Pages /Kids [{}] /Count {n} /MediaBox [0 0 200 300] >>", kids.join(" ")),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".to_string(),
    ];
    for i in 0..n {
        objs.push(format!(
            "<< /Type /Page /Parent 2 0 R /Contents {} 0 R /Resources << /Font << /F1 3 0 R >> >> >>",
            5 + 2 * i
        ));
        objs.push(stream(&format!("BT /F1 24 Tf 20 150 Td (Page {}) Tj ET", i + 1)));
    }
    pdf_of(&objs)
}

/// One 400x300 page with `content` and `extra` objects from number 5 on; `page` adds to the page.
fn one_page(catalog: &str, page: &str, content: &str, extra: &[String]) -> Vec<u8> {
    let mut objs = vec![
        format!("<< /Type /Catalog /Pages 2 0 R {catalog} >>"),
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>".to_string(),
        format!(
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> {page} >>"
        ),
        stream(content),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".to_string(),
    ];
    objs.extend_from_slice(extra);
    pdf_of(&objs)
}

fn write(d: &Path, name: &str, bytes: &[u8]) -> PathBuf {
    let p = d.join(name);
    std::fs::write(&p, bytes).unwrap();
    p
}

fn exec(s: &mut PdfSession, tool: &str, params: Value) -> Value {
    serde_json::from_str(&s.execute(tool, &params.to_string()).unwrap_or_else(|e| panic!("{tool} {params}: {e}"))).unwrap()
}

fn exec_err(s: &mut PdfSession, tool: &str, params: Value) -> String {
    match s.execute(tool, &params.to_string()) {
        Ok(out) => panic!("{tool} {params} succeeded: {out}"),
        Err(e) => e,
    }
}

fn open(path: &Path) -> PdfSession {
    PdfSession::open(path, None).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
}

/// The text of every page, in order.
fn page_texts(s: &mut PdfSession) -> Vec<String> {
    (0..s.page_count().unwrap()).map(|p| s.text(p).unwrap().trim().to_string()).collect()
}

fn save_as(s: &mut PdfSession, path: &Path) {
    s.save(Some(path.to_str().unwrap()), None).unwrap();
}

// ---- find_text.rs ---------------------------------------------------------------------------

fn find_pdf() -> Vec<u8> {
    let body = "BT /F2 14 Tf 90 700 Td (of\\200ce) Tj ET\nBT /F1 14 Tf 90 650 Td (exam-) Tj 0 -16 Td (ple) Tj ET\n";
    pdf_of(&[
        "<< /Type /Catalog /Pages 2 0 R >>".to_string(),
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>".to_string(),
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R /F2 6 0 R >> >> >>".to_string(),
        stream(body),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".to_string(),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding /Differences [128 /fi] >> >>".to_string(),
    ])
}

#[test]
fn search_finds_a_ligature_glyph_and_a_word_divided_at_a_line_end() {
    let d = dir("find");
    let mut s = open(&write(&d, "find.pdf", &find_pdf()));
    let office = s.find("office").unwrap();
    assert_eq!(office.as_array().map(Vec::len), Some(1), "{office}");
    let example = s.find("example").unwrap();
    let hit = &example.as_array().unwrap()[0];
    assert_eq!(hit["text"], "exam-\nple", "{example}");
    assert_eq!(hit["rects"].as_array().unwrap().len(), 2, "one highlight on each line: {example}");
    for q in ["exam-ple", "Exam- ple", "exam-"] {
        assert_eq!(s.find(q).unwrap().as_array().unwrap().len(), 1, "{q}");
    }
    assert!(s.find("examples").unwrap().as_array().unwrap().is_empty());
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn search_agrees_with_the_text_of_every_script_fixture() {
    for name in [
        "script-ar.pdf", "script-ar-cups.pdf", "script-de.pdf", "script-el.pdf", "script-he.pdf", "script-hi.pdf",
        "script-ja.pdf", "script-ja-cups.pdf", "script-ru.pdf", "script-th.pdf", "script-th-cups.pdf", "script-vi.pdf",
        "script-zhs.pdf", "script-zht.pdf", "korean-chrome.pdf", "korean-cupsfilter.pdf",
    ] {
        let mut s = open(&fixture(name));
        let text = s.text(0).unwrap();
        let word = text
            .split_whitespace()
            .find(|w| w.chars().count() >= 3)
            .unwrap_or_else(|| panic!("{name}: no word in {text:?}"));
        let hits = s.find(word).unwrap();
        assert!(!hits.as_array().unwrap().is_empty(), "{name}: {word:?} is on the page but not found");
    }
}

// ---- cos/tests/encryption.rs, automation protecting_through_tools ------------------------

fn protected(d: &Path) -> PathBuf {
    let src = write(d, "a.pdf", &pages_pdf(3, ""));
    let mut s = open(&src);
    let r = exec(
        &mut s,
        "doc_protect",
        json!({"open_password": "open", "permissions_password": "boss", "printing": "low", "changes": "comment-fill-sign"}),
    );
    assert_eq!(r["security"]["pending"], true, "{r}");
    assert_eq!(r["security"]["copy"], false);
    assert!(!r.to_string().contains("boss"), "passwords are never echoed");
    let out = d.join("locked.pdf");
    save_as(&mut s, &out);
    out
}

#[test]
fn a_document_protected_with_an_open_password_needs_exactly_that_password() {
    let d = dir("password");
    let locked = protected(&d);
    let missing = PdfSession::open(&locked, None).err().expect("opening without a password must fail");
    assert!(missing.to_lowercase().contains("password"), "{missing}");
    for wrong in ["", "Open", "open ", "boss-not"] {
        assert!(PdfSession::open(&locked, Some(wrong)).is_err(), "{wrong:?} was accepted");
    }
    let mut s = PdfSession::open(&locked, Some("open")).unwrap();
    assert_eq!(page_texts(&mut s), ["Page 1", "Page 2", "Page 3"]);
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn restricted_permissions_hold_in_a_new_session_and_the_owner_password_lifts_them() {
    let d = dir("permissions");
    let locked = protected(&d);
    let mut s = PdfSession::open(&locked, Some("open")).unwrap();
    assert_eq!(exec(&mut s, "doc_info", json!({}))["security"]["extract_pages"], false);
    exec_err(&mut s, "page_delete", json!({"pages": [1]}));
    exec_err(&mut s, "doc_unprotect", json!({}));
    assert!(exec_err(&mut s, "doc_optimize", json!({"path": d.join("small.pdf"), "discard": ["metadata"]}))
        .contains("don't allow changes"));
    assert!(!d.join("small.pdf").exists());
    exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [10, 10], "contents": "allowed"}));
    for (tool, args) in [
        ("text_extract", json!({})),
        ("text_word_count", json!({})),
        ("text_paragraphs", json!({"page": 1})),
        ("doc_export_text", json!({"path": d.join("out.txt")})),
        ("doc_export_images", json!({"folder": d.join("pages")})),
    ] {
        let err = exec_err(&mut s, tool, args);
        assert!(err.contains("don't allow copying"), "{tool}: {err}");
    }
    assert!(!d.join("out.txt").exists() && !d.join("pages").exists());
    assert_eq!(s.find("Page").unwrap().as_array().unwrap().len(), 3, "search keeps working");
    assert!(s.text(0).unwrap().contains("Page 1"), "the page is still shown as text");

    let mut owner = PdfSession::open(&locked, Some("boss")).unwrap();
    assert_eq!(exec(&mut owner, "doc_info", json!({}))["security"]["extract_pages"], true);
    assert!(exec(&mut owner, "text_extract", json!({}))["pages"][0]["text"].as_str().unwrap().contains("Page"));
    exec(&mut owner, "doc_unprotect", json!({}));
    let open_again = d.join("open.pdf");
    save_as(&mut owner, &open_again);
    let mut plain = open(&open_again);
    assert_eq!(page_texts(&mut plain), ["Page 1", "Page 2", "Page 3"]);
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn a_document_with_only_a_permissions_password_opens_freely_but_reports_its_limits() {
    let d = dir("owner-only");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(2, "")));
    exec(&mut s, "doc_protect", json!({"permissions_password": "boss", "changes": "none"}));
    let out = d.join("restricted.pdf");
    save_as(&mut s, &out);
    let mut free = PdfSession::open(&out, None).expect("an empty user password opens the file");
    let security = exec(&mut free, "doc_info", json!({}))["security"].clone();
    assert_eq!((security["protected"].clone(), security["modify"].clone()), (json!(true), json!(false)), "{security}");
    assert_eq!(page_texts(&mut free), ["Page 1", "Page 2"]);
    exec_err(&mut free, "page_delete", json!({"pages": [1]}));
    let mut owner = PdfSession::open(&out, Some("boss")).unwrap();
    exec(&mut owner, "page_delete", json!({"pages": [1]}));
    assert_eq!(page_texts(&mut owner), ["Page 2"]);
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn edits_saved_in_place_on_an_encrypted_document_stay_encrypted_and_every_revision_still_opens() {
    let d = dir("encrypted-incremental");
    let locked = protected(&d);
    let mut s = PdfSession::open(&locked, Some("open")).unwrap();
    exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [20, 20], "contents": "added later"}));
    s.save(Some(locked.to_str().unwrap()), Some(true)).unwrap();
    assert!(PdfSession::open(&locked, None).is_err(), "the update is still encrypted");
    let mut again = PdfSession::open(&locked, Some("open")).unwrap();
    assert_eq!(exec(&mut again, "comment_list", json!({}))["count"], 1);
    let earlier = d.join("earlier.pdf");
    again.save_revision(1, &earlier).unwrap();
    let mut old = PdfSession::open(&earlier, Some("open")).expect("an earlier revision opens with the document's own password");
    assert_eq!(exec(&mut old, "comment_list", json!({}))["count"], 0);
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn protecting_without_any_password_is_refused() {
    let d = dir("protect-none");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(1, "")));
    assert_eq!(exec(&mut s, "doc_info", json!({}))["security"]["protected"], false);
    exec_err(&mut s, "doc_protect", json!({}));
    assert!(!s.modified());
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn a_copy_restricted_document_keeps_its_text_when_the_editor_runs() {
    let d = dir("copy-restricted");
    let src = write(&d, "a.pdf", &pages_pdf(1, ""));
    let mut s = open(&src);
    exec(&mut s, "doc_protect", json!({"open_password": "o", "permissions_password": "p", "changes": "any-except-extract"}));
    let out = d.join("r.pdf");
    save_as(&mut s, &out);
    let mut r = PdfSession::open(&out, Some("o")).unwrap();
    let err = exec_err(&mut r, "text_lines", json!({"page": 1}));
    assert!(err.contains("don't allow copying"), "{err}");
    let edit = r.execute("text_edit", &json!({"page": 1, "paragraph": 1, "size": 30}).to_string());
    if let Ok(out) = edit {
        assert!(!out.contains("Page"), "the text must not leak through an edit result: {out}");
    }
    let _ = std::fs::remove_dir_all(d);
}

// ---- broken, truncated and unusual files ---------------------------------------------------

#[test]
fn files_that_are_not_pdfs_are_refused_with_a_message() {
    let d = dir("not-pdf");
    for (name, bytes) in [("empty.pdf", Vec::new()), ("text.pdf", b"hello, not a pdf".to_vec()), ("header.pdf", b"%PDF-1.7\n".to_vec())] {
        let path = write(&d, name, &bytes);
        let err = PdfSession::open(&path, None).err().unwrap_or_else(|| panic!("{name} opened"));
        assert!(!err.is_empty(), "{name}");
    }
    let err = PdfSession::open(&d.join("absent.pdf"), None).err().expect("a missing file must fail");
    assert!(!err.is_empty());
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn a_file_cut_off_before_its_xref_is_repaired_or_refused_never_misread() {
    let d = dir("truncated");
    let full = pages_pdf(3, "");
    let cut = full.len() - 120;
    let path = write(&d, "cut.pdf", &full[..cut]);
    match PdfSession::open(&path, None) {
        Ok(mut s) => assert_eq!(page_texts(&mut s), ["Page 1", "Page 2", "Page 3"], "a repair must recover every page"),
        Err(e) => assert!(!e.is_empty()),
    }
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn a_repaired_file_is_saved_with_the_repair_on_disk() {
    let d = dir("repair");
    let mut bytes = pages_pdf(2, "");
    let at = bytes.windows(9).rposition(|w| w == b"startxref").unwrap();
    bytes.splice(at + 10..at + 11, *b"9");
    let broken = write(&d, "broken.pdf", &bytes);
    let mut s = open(&broken);
    assert_eq!(page_texts(&mut s), ["Page 1", "Page 2"]);
    exec(&mut s, "page_rotate", json!({"pages": [1], "degrees": 90}));
    let fixed = d.join("fixed.pdf");
    save_as(&mut s, &fixed);
    let mut again = open(&fixed);
    assert_eq!(page_texts(&mut again), ["Page 1", "Page 2"]);
    assert_eq!(again.page_count().unwrap(), 2);
    let _ = std::fs::remove_dir_all(d);
}

/// The same three pages as `pages_pdf(3)`, with the page objects in an object stream and a
/// cross-reference stream instead of a table (nothing compressed).
fn xref_stream_pdf() -> Vec<u8> {
    let inner = [
        "<< /Type /Pages /Kids [4 0 R 5 0 R 6 0 R] /Count 3 /MediaBox [0 0 200 300] >>".to_string(),
        "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Resources << /Font << /F1 3 0 R >> >> >>".to_string(),
        "<< /Type /Page /Parent 2 0 R /Contents 8 0 R /Resources << /Font << /F1 3 0 R >> >> >>".to_string(),
        "<< /Type /Page /Parent 2 0 R /Contents 9 0 R /Resources << /Font << /F1 3 0 R >> >> >>".to_string(),
    ];
    let numbers = [2, 4, 5, 6];
    let mut header = String::new();
    let mut body = String::new();
    for (n, text) in numbers.iter().zip(&inner) {
        header.push_str(&format!("{n} {} ", body.len()));
        body.push_str(text);
        body.push('\n');
    }
    let first = header.len();
    let objstm = format!("{header}{body}");
    let mut out = b"%PDF-1.7\n".to_vec();
    let mut offsets = vec![0usize; 11];
    let mut put = |out: &mut Vec<u8>, n: usize, text: String| {
        offsets[n] = out.len();
        out.extend_from_slice(format!("{n} 0 obj\n{text}\nendobj\n").as_bytes());
    };
    put(&mut out, 1, "<< /Type /Catalog /Pages 2 0 R >>".into());
    put(&mut out, 3, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".into());
    for i in 0..3 {
        put(&mut out, 7 + i, stream(&format!("BT /F1 24 Tf 20 150 Td (Page {}) Tj ET", i + 1)));
    }
    put(
        &mut out,
        10,
        format!("<< /Type /ObjStm /N 4 /First {first} /Length {} >>\nstream\n{objstm}\nendstream", objstm.len()),
    );
    let xref_at = out.len();
    let mut table: Vec<u8> = Vec::new();
    let mut entry = |kind: u8, a: usize, b: u8| {
        table.push(kind);
        table.extend_from_slice(&(a as u16).to_be_bytes());
        table.push(b);
    };
    entry(0, 0, 255);
    entry(1, offsets[1], 0);
    entry(2, 10, 0);
    entry(1, offsets[3], 0);
    entry(2, 10, 1);
    entry(2, 10, 2);
    entry(2, 10, 3);
    for n in 7..=10 {
        entry(1, offsets[n], 0);
    }
    entry(1, xref_at, 0);
    out.extend_from_slice(
        format!("11 0 obj\n<< /Type /XRef /Size 12 /W [1 2 1] /Root 1 0 R /Length {} >>\nstream\n", table.len()).as_bytes(),
    );
    out.extend_from_slice(&table);
    out.extend_from_slice(format!("\nendstream\nendobj\nstartxref\n{xref_at}\n%%EOF\n").as_bytes());
    out
}

#[test]
fn a_file_with_a_cross_reference_stream_and_an_object_stream_reads_and_saves() {
    let d = dir("xref-stream");
    let mut s = open(&write(&d, "x.pdf", &xref_stream_pdf()));
    assert_eq!(page_texts(&mut s), ["Page 1", "Page 2", "Page 3"]);
    exec(&mut s, "page_reverse", json!({}));
    let out = d.join("out.pdf");
    save_as(&mut s, &out);
    assert_eq!(page_texts(&mut open(&out)), ["Page 3", "Page 2", "Page 1"]);
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn a_document_with_thousands_of_pages_opens_and_answers_for_the_last_page() {
    let d = dir("huge");
    let n = 3000;
    let mut s = open(&write(&d, "huge.pdf", &pages_pdf(n, "")));
    assert_eq!(s.page_count().unwrap(), n);
    assert_eq!(s.page_size(n - 1).unwrap(), (200.0, 300.0));
    assert!(s.page_size(n).is_err());
    assert!(s.text(n - 1).unwrap().contains(&format!("Page {n}")));
    assert_eq!(s.find(&format!("Page {n}")).unwrap().as_array().unwrap().len(), 1);
    let _ = std::fs::remove_dir_all(d);
}

// ---- save: incremental against full, history ------------------------------------------------

#[test]
fn an_incremental_save_keeps_the_original_bytes_and_a_full_save_rewrites_them() {
    let d = dir("incremental");
    let src = write(&d, "a.pdf", &pages_pdf(2, ""));
    let original = std::fs::read(&src).unwrap();
    let mut s = open(&src);
    exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [20, 20], "contents": "kept"}));
    let inc = d.join("inc.pdf");
    s.save(Some(inc.to_str().unwrap()), Some(true)).unwrap();
    let inc_bytes = std::fs::read(&inc).unwrap();
    assert!(inc_bytes.starts_with(&original), "an incremental save appends to the file as it was");
    assert!(inc_bytes.len() > original.len());
    let full = d.join("full.pdf");
    s.save(Some(full.to_str().unwrap()), Some(false)).unwrap();
    assert!(!std::fs::read(&full).unwrap().starts_with(&original), "a full save writes a new file");
    for path in [&inc, &full] {
        let mut again = open(path);
        assert_eq!(exec(&mut again, "comment_list", json!({}))["count"], 1, "{}", path.display());
    }
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn an_incrementally_updated_file_lists_its_revisions_and_each_reads_as_it_was() {
    let d = dir("revisions");
    let path = write(&d, "a.pdf", &pages_pdf(2, ""));
    let mut s = open(&path);
    exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [20, 20], "contents": "one"}));
    s.save(Some(path.to_str().unwrap()), Some(true)).unwrap();
    exec(&mut s, "comment_add", json!({"page": 2, "type": "note", "at": [20, 20], "contents": "two"}));
    s.save(Some(path.to_str().unwrap()), Some(true)).unwrap();
    let mut again = open(&path);
    let revisions = exec(&mut again, "doc_revisions", json!({}));
    assert_eq!(revisions["revisions"].as_array().unwrap().len(), 3, "{revisions}");
    let first = d.join("rev1.pdf");
    again.save_revision(1, &first).unwrap();
    let mut old = open(&first);
    assert_eq!(exec(&mut old, "comment_list", json!({}))["count"], 0, "the first revision predates both comments");
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn undo_and_redo_walk_one_edit_at_a_time_and_a_new_edit_clears_redo() {
    let d = dir("history");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(3, "")));
    assert!(!s.modified());
    assert_eq!(s.undo_label().unwrap(), None);
    assert!(s.undo().is_err() || !s.modified(), "nothing to undo on a fresh document");
    exec(&mut s, "page_reverse", json!({}));
    exec(&mut s, "page_delete", json!({"pages": [1]}));
    assert_eq!(page_texts(&mut s), ["Page 2", "Page 1"]);
    s.undo().unwrap();
    assert_eq!(page_texts(&mut s), ["Page 3", "Page 2", "Page 1"]);
    s.undo().unwrap();
    assert_eq!(page_texts(&mut s), ["Page 1", "Page 2", "Page 3"]);
    assert!(!s.modified(), "back at the opened state");
    assert!(s.redo_label().unwrap().is_some());
    s.redo().unwrap();
    assert_eq!(page_texts(&mut s), ["Page 3", "Page 2", "Page 1"]);
    exec(&mut s, "page_rotate", json!({"pages": [1], "degrees": 90}));
    assert_eq!(s.redo_label().unwrap(), None, "an edit after an undo drops the redo stack");
    let _ = std::fs::remove_dir_all(d);
}

// ---- page operations -------------------------------------------------------------------------

#[test]
fn reversing_pages_reverses_the_listed_pages_and_validates_the_list() {
    let d = dir("reverse");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(3, "")));
    exec(&mut s, "page_reverse", json!({"pages": [1, 2]}));
    assert_eq!(page_texts(&mut s), ["Page 2", "Page 1", "Page 3"]);
    s.undo().unwrap();
    exec(&mut s, "page_reverse", json!({}));
    assert_eq!(page_texts(&mut s), ["Page 3", "Page 2", "Page 1"]);
    exec_err(&mut s, "page_reverse", json!({"pages": [4]}));
    exec_err(&mut s, "page_reverse", json!({"pages": [2]}));
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn duplicating_a_page_inserts_the_copy_at_the_requested_position() {
    let d = dir("duplicate");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(3, "")));
    exec(&mut s, "page_duplicate", json!({"pages": [2], "at": 1}));
    assert_eq!(page_texts(&mut s), ["Page 2", "Page 1", "Page 2", "Page 3"]);
    exec_err(&mut s, "page_duplicate", json!({"pages": [2], "at": 0}));
    exec_err(&mut s, "page_duplicate", json!({"pages": [2], "at": 6}));
    s.undo().unwrap();
    exec(&mut s, "page_duplicate", json!({"pages": [2]}));
    assert_eq!(page_texts(&mut s), ["Page 1", "Page 2", "Page 2", "Page 3"]);
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn cropping_a_page_changes_its_size_and_a_reset_restores_it() {
    let d = dir("crop");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(2, "")));
    exec(&mut s, "page_set_box", json!({"pages": [1], "margins": [10, 20, 30, 40]}));
    assert_eq!(s.page_size(0).unwrap(), (160.0, 240.0));
    exec(&mut s, "page_set_box", json!({"pages": [2], "rect": [0, 0, 100, 150]}));
    assert_eq!(s.page_size(1).unwrap(), (100.0, 150.0));
    exec(&mut s, "page_set_box", json!({"pages": [1, 2]}));
    assert_eq!((s.page_size(0).unwrap(), s.page_size(1).unwrap()), ((200.0, 300.0), (200.0, 300.0)));
    exec_err(&mut s, "page_set_box", json!({"pages": [1], "margins": [150, 0, 150, 0]}));
    exec_err(&mut s, "page_set_box", json!({"rect": [0, 0, 10, 10]}));
    let _ = std::fs::remove_dir_all(d);
}

// ---- bookmarks -------------------------------------------------------------------------------

#[test]
fn bookmarks_are_added_moved_renamed_retargeted_and_deleted_through_the_tools() {
    let d = dir("bookmarks");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(3, "")));
    assert_eq!(exec(&mut s, "bookmark_list", json!({}))["bookmarks"], json!([]));
    exec(&mut s, "bookmark_add", json!({"title": "Intro", "page": 1}));
    exec(&mut s, "bookmark_add", json!({"title": "Body", "page": 2}));
    exec(&mut s, "bookmark_add", json!({"title": "Detail", "page": 3, "parent": [2]}));
    exec(&mut s, "bookmark_move", json!({"path": [1], "parent": [2], "position": 1}));
    exec(&mut s, "bookmark_rename", json!({"path": [1, 2], "title": "Details"}));
    exec(&mut s, "bookmark_set_page", json!({"path": [1, 1], "page": 3}));
    let list = exec(&mut s, "bookmark_list", json!({}));
    let top = &list["bookmarks"][0];
    assert_eq!(top["title"], "Body", "{list}");
    assert_eq!(top["children"][0]["title"], "Intro");
    assert_eq!(top["children"][0]["page"], 3);
    assert_eq!(top["children"][1]["title"], "Details");
    exec_err(&mut s, "bookmark_delete", json!({"path": [9]}));
    exec_err(&mut s, "bookmark_delete", json!({"path": [0]}));
    exec(&mut s, "bookmark_delete", json!({"path": [1, 1]}));
    let out = d.join("marked.pdf");
    save_as(&mut s, &out);
    let again = open(&out);
    let outline = again.outline().unwrap();
    assert!(outline.to_string().contains("Body") && outline.to_string().contains("Details"), "{outline}");
    assert!(!outline.to_string().contains("Intro"), "{outline}");
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn a_flat_outline_of_many_entries_is_listed_in_pages_of_a_hundred() {
    let d = dir("flat-outline");
    let n = 250;
    let mut objs = vec![
        "<< /Type /Catalog /Pages 2 0 R /Outlines 5 0 R >>".to_string(),
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>".to_string(),
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] >>".to_string(),
        "<< >>".to_string(),
        format!("<< /Type /Outlines /First 6 0 R /Last {} 0 R /Count {n} >>", 5 + n),
    ];
    for k in 1..=n {
        let mut e = format!("<< /Title (Item {k}) /Parent 5 0 R /Dest [3 0 R /Fit]");
        if k > 1 {
            e.push_str(&format!(" /Prev {} 0 R", 4 + k));
        }
        if k < n {
            e.push_str(&format!(" /Next {} 0 R", 6 + k));
        }
        objs.push(e + " >>");
    }
    let mut s = open(&write(&d, "o.pdf", &pdf_of(&objs)));
    let first = exec(&mut s, "bookmark_list", json!({}));
    assert_eq!(first["bookmarks"].as_array().unwrap().len(), 100, "a first page of one hundred");
    assert_eq!(first["next"], 100);
    let last = exec(&mut s, "bookmark_list", json!({"offset": 200, "limit": 100}));
    assert_eq!(last["bookmarks"].as_array().unwrap().len(), 50);
    assert!(last["next"].is_null(), "{last}");
    exec_err(&mut s, "bookmark_list", json!({"limit": 1001}));
    exec_err(&mut s, "bookmark_list", json!({"offset": -1}));
    assert_eq!(s.outline().unwrap().as_array().map(Vec::len), Some(n), "the viewer outline holds every entry");
    let _ = std::fs::remove_dir_all(d);
}

// ---- redaction -------------------------------------------------------------------------------

fn memo_pdf(lines: &[&str], catalog: &str, page: &str, extra: &[String]) -> Vec<u8> {
    let content: String = lines
        .iter()
        .enumerate()
        .map(|(i, l)| format!("BT /F1 12 Tf 20 {} Td ({l}) Tj ET\n", 250 - 20 * i))
        .collect();
    one_page(catalog, page, &content, extra)
}

#[test]
fn redaction_removes_the_marked_text_from_the_saved_bytes_and_keeps_the_rest() {
    let d = dir("redact");
    let pdf = memo_pdf(&["Call 555-123-4567 today", "SSN 123-45-6789 is private", "Public line"], "", "", &[]);
    let mut s = open(&write(&d, "memo.pdf", &pdf));
    assert_eq!(exec(&mut s, "redact_mark", json!({"find": "555-123-4567"}))["marked"], 1);
    exec(&mut s, "redact_mark", json!({"find": "123-45-6789", "overlay": "SSN"}));
    exec(&mut s, "redact_mark", json!({"find": "private"}));
    assert!(s.text(0).unwrap().contains("4567"), "marks alone remove nothing");
    let applied = exec(&mut s, "redact_apply", json!({}));
    assert_eq!(applied["applied"], 3, "{applied}");
    let text = s.text(0).unwrap();
    for gone in ["555", "6789", "private"] {
        assert!(!text.contains(gone), "{gone} survives in {text:?}");
    }
    for kept in ["Call", "today", "Public line"] {
        assert!(text.contains(kept), "{kept} lost from {text:?}");
    }
    let out = d.join("redacted.pdf");
    s.save(Some(out.to_str().unwrap()), Some(false)).unwrap();
    let bytes = std::fs::read(&out).unwrap();
    assert!(!bytes.windows(4).any(|w| w == b"4567"), "the text is still in the saved file");
    assert!(!open(&out).text(0).unwrap().contains("6789"));
    exec_err(&mut s, "redact_apply", json!({}));
    exec_err(&mut s, "redact_mark", json!({"find": "nowhere to be found"}));
    exec_err(&mut s, "redact_mark", json!({}));
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn redacting_a_word_reports_the_bookmark_and_comment_that_still_hold_it() {
    let d = dir("redact-holding");
    let mut s = open(&write(&d, "memo.pdf", &memo_pdf(&["Codename Bluefin report", "Public line"], "", "", &[])));
    exec(&mut s, "bookmark_add", json!({"title": "Bluefin plans", "page": 1}));
    exec(&mut s, "bookmark_add", json!({"title": "Annual figures", "page": 1}));
    exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [300, 100], "contents": "Ask about bluefin"}));
    exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [300, 150], "contents": "Looks good"}));
    exec(&mut s, "redact_mark", json!({"find": "Bluefin"}));
    let applied = exec(&mut s, "redact_apply", json!({}));
    let holding = &applied["still_holding"];
    assert_eq!((holding["bookmarks"].as_u64(), holding["comments"].as_u64(), holding["total"].as_u64()), (Some(1), Some(1), Some(2)), "{applied}");
    let warning = applied["warnings"][0].as_str().unwrap();
    assert!(warning.contains("1 bookmark title") && warning.contains("1 comment"), "{warning}");
    assert!(!s.text(0).unwrap().contains("Bluefin"));
    assert!(exec(&mut s, "bookmark_list", json!({})).to_string().contains("Bluefin plans"), "bookmarks are not redacted");
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn redaction_refuses_to_run_past_an_annotation_it_cannot_read_and_changes_nothing() {
    let d = dir("redact-annot");
    let note = "<< /Type /Annot /Subtype /Text /NM (problem-note) /Contents (PRIVATE-NOTE) /Rect [10 140 /Bad 80 160] >>".to_string();
    let pdf = one_page(
        "",
        "/Annots [6 0 R]",
        "BT /F1 12 Tf 20 150 Td (SECRET) Tj ET BT /F1 12 Tf 20 50 Td (Public line) Tj ET",
        &[note],
    );
    let mut s = open(&write(&d, "n.pdf", &pdf));
    assert_eq!(exec(&mut s, "redact_mark", json!({"find": "SECRET"}))["marked"], 1);
    for _ in 0..2 {
        let err = exec_err(&mut s, "redact_apply", json!({}));
        assert!(err.contains("annotation 1 on page 1") && err.contains("nothing was changed"), "{err}");
        assert!(s.text(0).unwrap().contains("SECRET"), "the document is as it was");
    }
    exec(&mut s, "comment_delete", json!({"id": "problem-note"}));
    assert_eq!(exec(&mut s, "redact_apply", json!({}))["applied"], 1);
    let out = d.join("out.pdf");
    s.save(Some(out.to_str().unwrap()), Some(false)).unwrap();
    let mut again = open(&out);
    let text = again.text(0).unwrap();
    assert!(text.contains("Public line") && !text.contains("SECRET"), "{text:?}");
    assert!(!std::fs::read(&out).unwrap().windows(12).any(|w| w == b"PRIVATE-NOTE"));
    let _ = std::fs::remove_dir_all(d);
}

// ---- forms -----------------------------------------------------------------------------------

const AF: &str = "/AcroForm << /Fields [6 0 R 7 0 R] /DA (/Helv 12 Tf 0 g) /DR << /Font << /Helv 5 0 R >> >> >>";

fn two_text_fields() -> Vec<u8> {
    let widget = |name: &str, rect: &str| {
        format!("<< /Type /Annot /Subtype /Widget /FT /Tx /T ({name}) /Rect [{rect}] /F 4 /DA (/Helv 12 Tf 0 g) >>")
    };
    one_page(
        AF,
        "/Annots [6 0 R 7 0 R]",
        "BT /F1 12 Tf 20 100 Td (form) Tj ET",
        &[widget("narrow", "10 250 150 268"), widget("wide", "10 200 310 218")],
    )
}

fn field_value(s: &mut PdfSession, name: &str) -> Value {
    let fields = exec(s, "form_fields", json!({}));
    fields["fields"]
        .as_array()
        .unwrap()
        .iter()
        .find(|f| f["name"] == name)
        .unwrap_or_else(|| panic!("no field {name} in {fields}"))["value"]
        .clone()
}

#[test]
fn filled_text_fields_survive_save_and_reopen_and_a_value_that_does_not_fit_warns() {
    let d = dir("form-text");
    let mut s = open(&write(&d, "f.pdf", &two_text_fields()));
    let long = "Doe, Jane (represented by John Doe)";
    let r = exec(&mut s, "form_fill", json!({"values": {"narrow": long, "wide": "Ada"}}));
    let warnings = r["warnings"].as_array().unwrap_or_else(|| panic!("no warnings in {r}"));
    assert_eq!(warnings.len(), 1, "{r}");
    assert!(warnings[0].as_str().unwrap().starts_with("form field \"narrow\" (page 1): the value does not fit"), "{r}");
    let short = exec(&mut s, "form_fill", json!({"values": {"narrow": "Ada"}}));
    assert!(short.get("warnings").is_none(), "{short}");
    exec(&mut s, "form_fill", json!({"values": {"narrow": long}}));
    let out = d.join("filled.pdf");
    save_as(&mut s, &out);
    let mut again = open(&out);
    assert_eq!(field_value(&mut again, "narrow"), long, "the whole value is stored");
    assert_eq!(field_value(&mut again, "wide"), "Ada");
    exec_err(&mut again, "form_fill", json!({"values": {"no such field": "x"}}));
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn resetting_a_form_clears_what_was_filled() {
    let d = dir("form-reset");
    let mut s = open(&write(&d, "f.pdf", &two_text_fields()));
    exec(&mut s, "form_fill", json!({"values": {"wide": "Ada"}}));
    exec(&mut s, "form_reset", json!({}));
    assert!(matches!(field_value(&mut s, "wide"), Value::Null) || field_value(&mut s, "wide") == "");
    let _ = std::fs::remove_dir_all(d);
}

#[test]
fn a_radio_group_is_filled_by_the_export_value_of_the_option() {
    let d = dir("form-radio");
    let appearance = stream("0 g");
    let kid = |rect: &str, state: &str| {
        format!(
            "<< /Type /Annot /Subtype /Widget /Parent 6 0 R /Rect [{rect}] /AS /Off /F 4 /AP << /N << /{state} 9 0 R /Off 9 0 R >> >> >>"
        )
    };
    let pdf = one_page(
        "/AcroForm << /Fields [6 0 R] >>",
        "/Annots [7 0 R 8 0 R 10 0 R]",
        "BT /F1 12 Tf 20 100 Td (pick) Tj ET",
        &[
            "<< /FT /Btn /T (title) /Ff 49152 /Opt [(1) (2) (3)] /V /Off /Kids [7 0 R 8 0 R 10 0 R] >>".to_string(),
            kid("10 10 30 30", "0"),
            kid("40 10 60 30", "1"),
            appearance,
            kid("70 10 90 30", "2"),
        ],
    );
    let mut s = open(&write(&d, "r.pdf", &pdf));
    exec(&mut s, "form_fill", json!({"values": {"title": "1"}}));
    let out = d.join("r2.pdf");
    save_as(&mut s, &out);
    let mut again = open(&out);
    let fields = exec(&mut again, "form_fields", json!({}));
    let field = &fields["fields"][0];
    assert_eq!(field["value"], "1", "{fields}");
    assert_eq!(field["on_widgets"], json!([1]), "export value \"1\" is the first of /Opt, so the first button is on: {fields}");
    exec(&mut again, "form_fill", json!({"values": {"title": "3"}}));
    assert_eq!(exec(&mut again, "form_fields", json!({}))["fields"][0]["on_widgets"], json!([3]));
    let _ = std::fs::remove_dir_all(d);
}

// ---- comments --------------------------------------------------------------------------------

#[test]
fn comments_replies_edits_and_deletions_survive_save_and_reopen() {
    let d = dir("comments");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(2, "")));
    let note = exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [20, 20], "contents": "first"}));
    let id = note["comment"]["id"].as_str().unwrap_or_else(|| panic!("no id in {note}")).to_string();
    exec(&mut s, "comment_reply", json!({"id": id, "text": "answer"}));
    let listing = exec(&mut s, "comment_list", json!({}));
    let reply_id = listing["comments"][0]["replies"][0]["id"].as_str().unwrap().to_string();
    exec(&mut s, "comment_reply", json!({"id": reply_id, "text": "answer to the answer"}));
    exec(&mut s, "comment_edit", json!({"id": id, "contents": "first, edited"}));
    assert_eq!(exec(&mut s, "comment_list", json!({}))["count"], 1, "replies belong to their comment");
    let out = d.join("c.pdf");
    save_as(&mut s, &out);
    let mut again = open(&out);
    let listing = exec(&mut again, "comment_list", json!({})).to_string();
    for text in ["first, edited", "answer", "answer to the answer"] {
        assert!(listing.contains(text), "{text} lost: {listing}");
    }
    exec(&mut again, "comment_delete", json!({"id": id}));
    let after = exec(&mut again, "comment_list", json!({}));
    assert_eq!(after["count"], 0, "{after}");
    assert!(!after.to_string().contains("answer"), "the thread goes with its comment: {after}");
    let _ = std::fs::remove_dir_all(d);
}

// ---- signatures ------------------------------------------------------------------------------

#[test]
fn a_signature_made_by_another_program_is_listed_with_its_verdict() {
    for (name, kind) in [("openssl-signed.pdf", "detached PKCS#7"), ("x509-rsa-sha1.pdf", "legacy x509.rsa_sha1")] {
        let mut s = open(&fixture(name));
        let listing = exec(&mut s, "sign_list", json!({}));
        assert_eq!(listing["count"], 1, "{kind}: {listing}");
        let signature = &listing["signatures"][0];
        assert!(signature["status"].is_string() && signature["page"] == 1, "{kind}: {signature}");
        assert_eq!(exec(&mut s, "sign_list", json!({}))["signatures"][0]["status"], signature["status"], "stable on a second ask");
    }
    let mut s = open(&fixture("openssl-signed.pdf"));
    let listing = exec(&mut s, "sign_list", json!({}));
    assert_ne!(listing["signatures"][0]["status"], "invalid", "{listing}");
}

#[test]
fn a_signed_document_stays_valid_after_a_comment_and_refuses_a_full_rewrite() {
    let d = dir("sign");
    let src = write(&d, "a.pdf", &pages_pdf(1, ""));
    let mut s = open(&src);
    let id = d.join("ada.p12");
    let created = exec(
        &mut s,
        "sign_id_create",
        json!({"name": "Ada Lovelace", "organization": "Analytical Engines", "email": "ada@example.com", "country": "GB", "key": "p256", "password": "long-enough-1", "path": id}),
    );
    assert_eq!(created["certificate"]["self_signed"], true, "{created}");
    assert!(created["certificate"]["subject"].as_str().unwrap().contains("CN=Ada Lovelace"));
    exec_err(&mut s, "sign_id_create", json!({"name": "x", "key": "p256", "password": "short", "path": d.join("x.p12")}));
    exec_err(&mut s, "sign_document", json!({"id": id, "password": "wrong password", "page": 1, "rect": [10, 10, 100, 40], "out": d.join("bad.pdf")}));
    let signed = d.join("signed.pdf");
    let r = exec(
        &mut s,
        "sign_document",
        json!({"id": id, "password": "long-enough-1", "page": 1, "rect": [10, 10, 100, 40], "reason": "Approved", "out": signed}),
    );
    assert_eq!(r["signature"]["signer"].as_str().map(|n| n.contains("Ada Lovelace")), Some(true), "{r}");
    let mut s = open(&signed);
    let listing = exec(&mut s, "sign_list", json!({}));
    assert_eq!(listing["count"], 1, "{listing}");
    exec(&mut s, "sign_trust", json!({"paths": [id], "password": "long-enough-1"}));
    let listing = exec(&mut s, "sign_list", json!({}));
    assert_eq!(listing["signatures"][0]["status"], "valid", "trusted: {listing}");
    exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [50, 200], "contents": "after signing"}));
    let listing = exec(&mut s, "sign_list", json!({}));
    assert_eq!(listing["signatures"][0]["status"], "valid", "{listing}");
    assert_eq!(listing["signatures"][0]["modification"], "allowed", "{listing}");
    let err = s.save(Some(d.join("full.pdf").to_str().unwrap()), Some(false)).unwrap_err();
    assert!(!err.is_empty() && !d.join("full.pdf").exists(), "a full rewrite would break the signature");
    exec(&mut s, "sign_trust", json!({"clear": true}));
    assert_eq!(exec(&mut s, "sign_list", json!({}))["signatures"][0]["status"], "unknown", "no longer trusted");
    let _ = std::fs::remove_dir_all(d);
}

// ---- tool failures ---------------------------------------------------------------------------

#[test]
fn hostile_arguments_fail_with_a_message_and_leave_the_document_unchanged() {
    let d = dir("hostile");
    let mut s = open(&write(&d, "a.pdf", &pages_pdf(2, "")));
    for (tool, args) in [
        ("page_delete", json!({"pages": [0]})),
        ("page_delete", json!({"pages": [99]})),
        ("page_delete", json!({"pages": "all of them"})),
        ("page_move", json!({"pages": [1], "to": -4})),
        ("page_rotate", json!({"pages": [1], "degrees": 45})),
        ("comment_add", json!({"page": 9, "type": "note", "at": [1, 1], "contents": "x"})),
        ("comment_add", json!({"page": 1, "type": "no such type", "at": [1, 1], "contents": "x"})),
        ("form_fill", json!({"values": []})),
        ("no_such_tool", json!({})),
    ] {
        let err = exec_err(&mut s, tool, args.clone());
        assert!(!err.is_empty(), "{tool} {args}");
    }
    assert!(!s.modified(), "no failed call may leave an edit behind");
    assert_eq!(page_texts(&mut s), ["Page 1", "Page 2"]);
    assert!(s.execute("page_delete", "[1]").is_err());
    assert!(s.execute("page_delete", "not json").is_err());
    let _ = std::fs::remove_dir_all(d);
}
