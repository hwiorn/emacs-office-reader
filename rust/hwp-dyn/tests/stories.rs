//! Editing inside header/footer, note and text box stories, and the caret
//! bugs around them.

use std::path::PathBuf;

use office_reader_hwp_dyn::session::HwpSession;
use serde_json::{json, Value};

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/hwp").join(name)
}

fn open(name: &str) -> HwpSession {
    HwpSession::open(&fixture(name), None).unwrap_or_else(|e| panic!("open {name}: {e}"))
}

fn run(s: &mut HwpSession, id: &str, params: Value) -> Value {
    let out = s.execute(id, &params.to_string()).unwrap_or_else(|e| panic!("{id}: {e}"));
    out.result.unwrap_or(Value::Null)
}

fn cmd(s: &mut HwpSession, command: &str) {
    s.edit_command(&json!({"command": command}).to_string())
        .unwrap_or_else(|e| panic!("{command}: {e}"));
}

fn typed(text: &str) -> HwpSession {
    let mut s = open("blank2010.hwp");
    s.insert_text(text).unwrap();
    s
}

#[test]
fn typing_after_insert_footnote_goes_into_the_note() {
    let mut s = typed("본문");
    run(&mut s, "insert:footnote", json!({}));
    let out = s.insert_text("각주글").expect("typing in the note");
    assert!(out.caret.is_some(), "the caret is drawn inside the note");
    let text = s.text();
    assert!(text.contains("각주글"), "{text}");
    assert!(text.contains("본문"), "{text}");
    assert_eq!(s.undo_history().last().map(String::as_str), Some("Typing '각주글'"));
    s.undo().unwrap();
    assert!(!s.text().contains("각주글"));
    assert!(s.text().contains("본문"));
}

#[test]
fn typing_after_insert_textbox_goes_into_the_box() {
    let mut s = typed("본문");
    run(&mut s, "insert:textbox", json!({}));
    s.insert_text("상자글").expect("typing in the text box");
    let text = s.text();
    assert!(text.contains("상자글") && text.contains("본문"), "{text}");
}

#[test]
fn inserting_a_footnote_keeps_the_caret_on_the_page_of_the_note() {
    let mut s = typed("본문 한 줄");
    let before = s.caret_rect().unwrap().unwrap();
    run(&mut s, "insert:footnote", json!({}));
    let after = s.caret_rect().unwrap().unwrap();
    assert_eq!(after.page, before.page);
    let (_, height) = s.page_size(0).unwrap();
    assert!(after.y > height * 0.5, "the caret sits in the note area at the page bottom, y={}", after.y);
}

#[test]
fn down_leaves_a_table_that_ends_the_document() {
    let mut s = typed("표 앞");
    cmd(&mut s, "end");
    cmd(&mut s, "splitParagraph");
    run(&mut s, "table:create", json!({"rows": 2, "columns": 2}));
    let mut left = false;
    for _ in 0..8 {
        cmd(&mut s, "moveDown");
        if s.selection().focus.cell_path.is_empty() {
            left = true;
            break;
        }
    }
    assert!(left, "Down walks out of the table into a new paragraph");
    s.insert_text("표 뒤").unwrap();
    assert!(s.text().contains("표 뒤"));
    s.undo().unwrap();
    s.undo().unwrap();
    assert!(!s.text().contains("표 뒤"));
}

#[test]
fn column_break_moves_the_caret_to_the_next_column() {
    let mut s = open("blank2010.hwp");
    run(&mut s, "page:col-2", json!({}));
    s.insert_text("왼쪽 단").unwrap();
    let (width, _) = s.page_size(0).unwrap();
    let left = s.caret_rect().unwrap().unwrap();
    assert!(left.x < width * 0.5);
    run(&mut s, "page:column-break", json!({}));
    let after = s.caret_rect().unwrap().unwrap();
    assert!(after.x > width * 0.5, "the caret is in the second column, x={}", after.x);
    s.insert_text("오른쪽 단").unwrap();
    let typed = s.caret_rect().unwrap().unwrap();
    assert!(typed.x > width * 0.5 && typed.page == left.page);
}

#[test]
fn home_and_end_use_the_visual_line_of_a_long_paragraph() {
    let mut s = open("blank2010.hwp");
    s.insert_text(&"긴 문단의 글자입니다 ".repeat(40)).unwrap();
    let end = s.caret_rect().unwrap().unwrap();
    cmd(&mut s, "lineStart");
    let start = s.caret_rect().unwrap().unwrap();
    assert!((start.y - end.y).abs() < 1.0, "Home stays on the last visual line");
    assert!(start.x < end.x);
    let (width, _) = s.page_size(0).unwrap();
    assert!(start.x > 0.0 && start.x < width * 0.3);
    cmd(&mut s, "documentStart");
    cmd(&mut s, "lineEnd");
    let first_line_end = s.caret_rect().unwrap().unwrap();
    assert!(first_line_end.y < end.y, "End stays on the first visual line");
}

#[test]
fn text_includes_header_footer_notes_and_text_boxes() {
    let mut s = typed("본문");
    run(&mut s, "page:header-create", json!({"text": "머리말글"}));
    run(&mut s, "page:footer-create", json!({"text": "꼬리말글"}));
    assert!(s.text().contains("머리말글") && s.text().contains("꼬리말글"), "{}", s.text());
    let mut s = typed("본문");
    run(&mut s, "insert:footnote", json!({"text": "각주글"}));
    run(&mut s, "insert:endnote", json!({"text": "미주글"}));
    assert!(s.text().contains("각주글") && s.text().contains("미주글"), "{}", s.text());
    let hits = s.search("각주글", false, 10);
    assert!(!hits.is_empty(), "search finds note text");
}
