//! The PDF session against real fixtures: open, render, text, selection geometry, search,
//! annotation undo/redo, page rotation, Korean text edits, save and reopen.

use std::path::{Path, PathBuf};

use office_reader_pdf_dyn::session::PdfSession;
use serde_json::{json, Value};

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../test/fixtures/pdf")
        .join(name)
}

/// A copy of fixture `name` in a fresh temporary directory, so saving never touches it.
fn scratch(name: &str, tag: &str) -> (PathBuf, PathBuf) {
    let dir = std::env::temp_dir().join(format!("pdf-dyn-{tag}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join(name);
    std::fs::copy(fixture(name), &path).unwrap();
    (dir, path)
}

fn exec(s: &mut PdfSession, tool: &str, params: Value) -> Value {
    serde_json::from_str(
        &s.execute(tool, &params.to_string())
            .unwrap_or_else(|e| panic!("{tool}: {e}")),
    )
    .unwrap()
}

fn lines(s: &mut PdfSession) -> Vec<(u64, String)> {
    exec(s, "text_lines", json!({"page": 1}))["lines"]
        .as_array()
        .unwrap()
        .iter()
        .map(|l| {
            (
                l["line"].as_u64().unwrap(),
                l["text"].as_str().unwrap().to_owned(),
            )
        })
        .collect()
}

#[test]
fn opens_renders_and_reads_korean_text() {
    let mut s = PdfSession::open(&fixture("korean-cupsfilter.pdf"), None).unwrap();
    assert_eq!(s.page_count().unwrap(), 1);
    let (w, h) = s.page_size(0).unwrap();
    assert!(w > 500.0 && h > 700.0, "{w}x{h}");
    assert!(s.page_size(1).is_err());
    let png = s.render_png(0, 400).unwrap();
    assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n");
    let width = u32::from_be_bytes(png[16..20].try_into().unwrap());
    assert!((399..=401).contains(&width), "{width}");
    let text = s.text(0).unwrap();
    assert!(
        text.contains("서울특별시") && text.contains("Hello world"),
        "{text}"
    );
    assert!(!s.modified());
}

#[test]
fn selection_geometry_and_search_agree() {
    let mut s = PdfSession::open(&fixture("korean-chrome.pdf"), None).unwrap();
    let glyphs = s.glyphs(0).unwrap();
    let glyphs = glyphs.as_array().unwrap();
    assert!(!glyphs.is_empty());
    let hello = s.find("Hello").unwrap();
    let first = &hello.as_array().unwrap()[0];
    assert_eq!(first["page"], 0);
    let r: Vec<f64> = first["rects"][0]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_f64().unwrap())
        .collect();
    let (cx, cy) = ((r[0] + r[2]) / 2.0, (r[1] + r[3]) / 2.0);
    let word = s.word_at(0, cx, cy).unwrap();
    assert!(word["text"].as_str().unwrap().contains("Hello"), "{word}");
    let (start, end) = (
        word["start"].as_u64().unwrap() as usize,
        word["end"].as_u64().unwrap() as usize,
    );
    let i = s.glyph_at(0, cx, cy).unwrap().unwrap();
    assert!((start..end).contains(&i));
    let sel = s.line_rects(0, start, end).unwrap();
    assert_eq!(sel["text"], word["text"]);
    assert_eq!(
        sel["rects"].as_array().unwrap().len(),
        1,
        "one word, one line"
    );
    assert!(s
        .find("서울특별시")
        .unwrap()
        .as_array()
        .is_some_and(|m| !m.is_empty()));
    assert!(s
        .find("no such phrase anywhere")
        .unwrap()
        .as_array()
        .unwrap()
        .is_empty());
}

#[test]
fn highlight_undo_redo_rotate_and_korean_edit_survive_save_and_reopen() {
    let (dir, path) = scratch("korean-cupsfilter.pdf", "edit");
    let mut s = PdfSession::open(&path, None).unwrap();

    exec(
        &mut s,
        "comment_add",
        json!({"page": 1, "type": "highlight", "find": "Hello"}),
    );
    assert!(s.modified());
    assert!(s.undo_label().unwrap().is_some_and(|l| !l.is_empty()));
    let undone = s.undo().unwrap();
    assert!(!undone.is_empty());
    assert!(!s.modified(), "undo back to the file as opened");
    assert!(s.redo_label().unwrap().is_some());
    s.redo().unwrap();
    assert!(s.modified());
    let comments = exec(&mut s, "comment_list", json!({}));
    let rect: Vec<f64> = comments["comments"][0]["rect"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_f64().unwrap())
        .collect();
    let hit = s
        .hit_test(0, (rect[0] + rect[2]) / 2.0, (rect[1] + rect[3]) / 2.0)
        .unwrap();
    assert_eq!(hit["annotations"].as_array().unwrap().len(), 1, "{hit}");
    assert_eq!(hit["annotations"][0]["page"], 0);
    assert!(s.hit_test(0, 1.0, 1.0).unwrap()["annotations"]
        .as_array()
        .unwrap()
        .is_empty());

    let (w, h) = s.page_size(0).unwrap();
    exec(&mut s, "page_rotate", json!({"degrees": 90}));
    assert_eq!(s.page_size(0).unwrap(), (h, w));

    let (line, text) = lines(&mut s)
        .into_iter()
        .find(|(_, t)| t.contains("서울특별시"))
        .expect("the Korean CID line is listed");
    let replaced = text.replace("서울특별시", "부산광역시");
    let out = exec(
        &mut s,
        "text_edit",
        json!({"page": 1, "line": line, "text": replaced}),
    );
    assert!(
        out.get("korean_font").is_some() || out["line"]["text"].is_string(),
        "{out}"
    );
    assert!(
        lines(&mut s).iter().any(|(_, t)| t.contains("부산광역시")),
        "{:?}",
        lines(&mut s)
    );
    assert!(s.text(0).unwrap().contains("부산광역시"));

    let saved = dir.join("saved.pdf");
    s.save(Some(saved.to_str().unwrap()), None).unwrap();
    assert!(!s.modified(), "saved");
    let mut again = PdfSession::open(&saved, None).unwrap();
    assert_eq!(again.page_size(0).unwrap(), (h, w), "rotation saved");
    assert!(again.text(0).unwrap().contains("부산광역시"));
    assert_eq!(
        exec(&mut again, "comment_list", json!({}))["comments"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(&again.render_png(0, 300).unwrap()[..4], b"\x89PNG");
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn form_xobject_text_becomes_editable_on_the_prepared_page() {
    let mut s = PdfSession::open(&fixture("korean-hwp-form.pdf"), None).unwrap();
    assert!(
        lines(&mut s).is_empty(),
        "text inside a Form XObject is not listed"
    );
    assert_eq!(s.prepare_page(0).unwrap(), 1);
    assert!(lines(&mut s).iter().any(|(_, t)| t.contains("안녕하세요")));
    assert!(s.modified());
    s.undo().unwrap();
    assert!(lines(&mut s).is_empty());
}

#[test]
fn commands_outline_info_and_errors() {
    let mut s = PdfSession::open(&fixture("korean-chrome.pdf"), None).unwrap();
    let commands: Value = serde_json::from_str(&s.commands().unwrap()).unwrap();
    assert!(commands["commands"]
        .as_array()
        .unwrap()
        .iter()
        .any(|c| c["id"] == "edit.undo"));
    assert!(s.outline().unwrap().is_array());
    assert_eq!(s.info().unwrap()["pages"], 1);
    assert!(s.execute("no_such_tool", "{}").is_err());
    assert!(s.execute("doc_close", "{}").is_err());
    assert!(s.execute("page_rotate", "[1]").is_err());
    assert!(s.undo().is_err(), "nothing to undo");
    assert!(s.render_png(0, 0).is_err());
    assert!(PdfSession::open(Path::new("/nonexistent.pdf"), None).is_err());
}

#[test]
fn tool_schemas_describe_every_tool_with_its_command() {
    let tools = office_reader_pdf_dyn::session::tool_schemas();
    let tools = tools.as_array().unwrap();
    let rotate = tools.iter().find(|t| t["name"] == "page_rotate").unwrap();
    assert_eq!(rotate["command"], "page.rotate");
    assert!(rotate["input_schema"]["required"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r == "degrees"));
    assert_eq!(rotate["read_only"], false);
    let lines = tools.iter().find(|t| t["name"] == "text_lines").unwrap();
    assert_eq!(lines["read_only"], true);
    assert!(tools
        .iter()
        .any(|t| t["name"] == "form_fill" && t["command"].is_null()));
}

#[test]
fn a_view_only_call_refuses_every_tool_that_edits_and_leaves_the_document_as_it_was() {
    let (dir, path) = scratch("four-pages.pdf", "viewonly");
    let mut s = PdfSession::open(&path, None).unwrap();
    let first_page = |s: &mut PdfSession| format!("{:?}", lines(s));
    let before = first_page(&mut s);

    let moved = s.execute_view("page_move", &json!({"pages": [1], "to": 3}).to_string());
    assert!(
        moved.as_ref().is_err_and(|e| e.contains("C-x C-q")),
        "page_move must be refused: {moved:?}"
    );
    let hidden = s.execute_view("comments_hide", &json!({"hide": true}).to_string());
    assert!(hidden.is_err(), "comments_hide must be refused: {hidden:?}");
    assert!(!s.modified(), "a refused tool leaves the document unmodified");
    assert_eq!(first_page(&mut s), before, "page order is untouched");
    assert!(s.undo_label().unwrap().is_none(), "no step is left to undo");

    let listed = s.execute_view("doc_info", &json!({}).to_string());
    assert!(listed.is_ok(), "a read-only tool runs: {listed:?}");
    let printed = s.execute_view("comment_list", &json!({}).to_string());
    assert!(printed.is_ok(), "comment_list runs: {printed:?}");
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn an_attachment_is_saved_back_byte_for_byte() {
    let (dir, path) = scratch("four-pages.pdf", "attach");
    let mut s = PdfSession::open(&path, None).unwrap();
    let payload = dir.join("note.txt");
    std::fs::write(&payload, "첨부 파일\n").unwrap();
    exec(&mut s, "attachment_add", json!({"path": payload.to_str().unwrap(), "name": "note.txt"}));
    let out = dir.join("out.txt");
    s.save_attachment("note.txt", &out).unwrap();
    assert_eq!(std::fs::read(&out).unwrap(), "첨부 파일\n".as_bytes());
    assert!(s.save_attachment("missing.txt", &out).is_err());
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn an_earlier_revision_is_written_as_the_file_was_then() {
    let (dir, path) = scratch("four-pages.pdf", "revision");
    let mut s = PdfSession::open(&path, None).unwrap();
    exec(&mut s, "comment_add", json!({"page": 1, "type": "note", "at": [100, 100], "contents": "later"}));
    s.save(None, Some(true)).unwrap();
    let revisions = exec(&mut s, "doc_revisions", json!({}));
    assert_eq!(revisions["revisions"].as_array().unwrap().len(), 2, "{revisions}");
    let old = dir.join("rev1.pdf");
    s.save_revision(1, &old).unwrap();
    let mut first = PdfSession::open(&old, None).unwrap();
    assert_eq!(exec(&mut first, "comment_list", json!({}))["count"], 0);
    assert_eq!(exec(&mut s, "comment_list", json!({}))["count"], 1);
    assert!(s.save_revision(9, &dir.join("none.pdf")).is_err());
    let _ = std::fs::remove_dir_all(dir);
}
