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
    assert_eq!(s.undo_history().first().map(String::as_str), Some("Typing '각주글'"));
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
    let lines: Vec<&str> = text.lines().collect();
    assert!(lines.contains(&"상자글") && lines.contains(&"본문"), "box text is its own paragraph: {text:?}");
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

fn lines(s: &HwpSession) -> Vec<String> {
    s.text().lines().map(str::to_string).collect()
}

#[test]
fn header_is_edited_on_the_page_with_split_delete_and_undo() {
    let mut s = typed("본문");
    run(&mut s, "page:header-create", json!({}));
    s.insert_text("머리").unwrap();
    s.insert_text("말").unwrap();
    let caret = s.caret_rect().unwrap().unwrap();
    let (_, height) = s.page_size(0).unwrap();
    assert!(caret.y < height * 0.2, "the caret is in the header area, y={}", caret.y);
    assert_eq!(s.undo_history().first().map(String::as_str), Some("Typing '머리말'"));
    cmd(&mut s, "splitParagraph");
    s.insert_text("둘째").unwrap();
    assert!(lines(&s).contains(&"머리말".to_string()) && lines(&s).contains(&"둘째".to_string()), "{:?}", lines(&s));
    cmd(&mut s, "deleteBackward");
    assert!(lines(&s).contains(&"둘".to_string()), "{:?}", lines(&s));
    cmd(&mut s, "home");
    cmd(&mut s, "deleteBackward");
    assert!(lines(&s).contains(&"머리말둘".to_string()), "backspace at a paragraph start joins: {:?}", lines(&s));
    cmd(&mut s, "documentStart");
    cmd(&mut s, "wordForward");
    cmd(&mut s, "moveRight");
    cmd(&mut s, "moveLeft");
    s.undo().unwrap();
    s.undo().unwrap();
    s.undo().unwrap();
    assert!(lines(&s).contains(&"머리말".to_string()), "undo steps back through the edits: {:?}", lines(&s));
    run(&mut s, "page:headerfooter-close", json!({}));
    s.insert_text("꼬리").unwrap();
    assert!(lines(&s).contains(&"꼬리".to_string()), "typing after close goes to the body: {:?}", lines(&s));
}

#[test]
fn header_text_is_formatted_and_selected_on_the_page() {
    let mut s = typed("본문");
    run(&mut s, "page:header-create", json!({"text": "머리말글"}));
    run(&mut s, "page:header-edit", json!({}));
    cmd(&mut s, "documentStart");
    for _ in 0..2 {
        s.edit_command(&json!({"command": "moveRight", "extendSelection": true}).to_string()).unwrap();
    }
    let out = s.state().unwrap();
    assert!(!out.collapsed);
    assert!(!s.selection_rects().unwrap().is_empty(), "a selection in the header draws");
    run(&mut s, "format:bold", json!({}));
    assert_eq!(s.undo_history().first().map(String::as_str), Some("Format"));
    run(&mut s, "edit:copy", json!({}));
}

#[test]
fn double_click_on_the_header_area_enters_it() {
    let mut s = typed("본문");
    run(&mut s, "page:header-create", json!({"text": "머리말글"}));
    run(&mut s, "page:header-edit", json!({}));
    let at = s.caret_rect().unwrap().unwrap();
    run(&mut s, "page:headerfooter-close", json!({}));
    s.hit_test(at.page, at.x + 1.0, at.y + at.height * 0.5, false).unwrap();
    cmd(&mut s, "selectWord");
    s.insert_text("X").unwrap();
    assert!(lines(&s).iter().any(|l| l.contains('X') && l.contains("머리말글")), "{:?}", lines(&s));
}

#[test]
fn footnote_body_is_entered_by_command_and_by_click() {
    let mut s = typed("본문");
    run(&mut s, "insert:footnote", json!({"text": "각주글"}));
    run(&mut s, "insert:note-edit", json!({}));
    s.insert_text("끝").unwrap();
    assert!(lines(&s).contains(&"각주글끝".to_string()) || lines(&s).iter().any(|l| l.contains("각주글") && l.contains('끝')), "{:?}", lines(&s));
    let at = s.caret_rect().unwrap().unwrap();
    run(&mut s, "insert:note-close", json!({}));
    s.insert_text("뒤").unwrap();
    assert!(lines(&s).contains(&"뒤".to_string()), "{:?}", lines(&s));
    s.hit_test(at.page, at.x, at.y + at.height * 0.5, false).unwrap();
    s.insert_text("!").unwrap();
    assert!(lines(&s).iter().any(|l| l.contains("각주글") && l.contains('!')), "a click on the note enters it: {:?}", lines(&s));
}

#[test]
fn text_box_text_is_edited_in_place_and_reentered() {
    let mut s = typed("본문");
    run(&mut s, "insert:textbox", json!({}));
    s.insert_text("상자").unwrap();
    cmd(&mut s, "splitParagraph");
    s.insert_text("둘째줄").unwrap();
    cmd(&mut s, "moveUp");
    cmd(&mut s, "end");
    s.insert_text("!").unwrap();
    assert!(lines(&s).contains(&"상자!".to_string()), "{:?}", lines(&s));
    run(&mut s, "insert:textbox-close", json!({}));
    s.insert_text("뒤").unwrap();
    assert!(lines(&s).contains(&"뒤".to_string()), "{:?}", lines(&s));
    run(&mut s, "insert:textbox-edit", json!({}));
    s.insert_text("?").unwrap();
    assert!(lines(&s).iter().any(|l| l.ends_with('?')), "{:?}", lines(&s));
}

#[test]
fn replace_all_counts_and_is_one_undo_step() {
    let mut s = typed("가나 가나 다라");
    let answer = run(&mut s, "edit:replace-all", json!({"query": "가나", "replacement": "마바"}));
    assert_eq!(answer["count"], 2, "{answer}");
    assert!(lines(&s).contains(&"마바 마바 다라".to_string()), "{:?}", lines(&s));
    s.undo().unwrap();
    assert!(lines(&s).contains(&"가나 가나 다라".to_string()));
}

#[test]
fn master_page_is_created_edited_listed_and_deleted() {
    let mut s = open("multipage3.hwpx");
    run(&mut s, "page:master-create", json!({"kind": "both"}));
    s.insert_text("바탕쪽글").unwrap();
    assert!(lines(&s).contains(&"바탕쪽글".to_string()), "{:?}", lines(&s));
    run(&mut s, "page:headerfooter-close", json!({}));
    let listed = run(&mut s, "page:master-list", json!({}));
    assert_eq!(listed["masterPages"].as_array().map(Vec::len), Some(1), "{listed}");
    run(&mut s, "page:master-edit", json!({}));
    s.insert_text("!").unwrap();
    assert!(lines(&s).contains(&"바탕쪽글!".to_string()), "{:?}", lines(&s));
    run(&mut s, "page:headerfooter-close", json!({}));
    run(&mut s, "page:master-delete", json!({"apply_to": 16}));
    assert!(!s.text().contains("바탕쪽글"));
}

#[test]
fn bookmarks_are_listed_renamed_and_deleted() {
    let mut s = typed("책갈피");
    run(&mut s, "insert:bookmark", json!({"name": "첫째"}));
    let listed = run(&mut s, "insert:bookmark-list", json!({}));
    assert_eq!(listed[0]["name"], "첫째", "{listed}");
    run(&mut s, "insert:bookmark-rename", json!({"name": "첫째", "new_name": "둘째"}));
    assert_eq!(run(&mut s, "insert:bookmark-list", json!({}))[0]["name"], "둘째");
    run(&mut s, "insert:bookmark-delete", json!({"name": "둘째"}));
    assert_eq!(run(&mut s, "insert:bookmark-list", json!({})).as_array().map(Vec::len), Some(0));
}

#[test]
fn memo_reply_attaches_to_the_parent_memo() {
    let mut s = typed("메모 대상");
    cmd(&mut s, "selectParagraph");
    run(&mut s, "insert:memo-here", json!({"text": "원 메모", "author": "갑"}));
    let listed = run(&mut s, "view:memo-list", json!({}));
    let id = listed[0]["id"].as_u64().unwrap_or_else(|| panic!("memo list: {listed}"));
    run(&mut s, "insert:memo-reply", json!({"parent": id, "text": "답글", "author": "을"}));
    let listed = run(&mut s, "view:memo-list", json!({}));
    assert_eq!(listed.as_array().map(Vec::len), Some(2), "{listed}");
}

#[test]
fn numbering_restart_ruby_overlap_and_nested_table() {
    let mut s = typed("덧말 대상");
    run(&mut s, "format:numbering-restart", json!({"mode": 2, "start": 5}));
    run(&mut s, "insert:ruby", json!({"main": "漢字", "ruby": "한자"}));
    run(&mut s, "insert:char-overlap", json!({"text": "12", "shape": 1}));
    s.insert_text("뒤").unwrap();
    assert!(lines(&s).iter().any(|l| l == "뒤"), "typing continues after the controls: {:?}", lines(&s));
    let mut t = typed("표");
    cmd(&mut t, "end");
    cmd(&mut t, "splitParagraph");
    run(&mut t, "table:create", json!({"rows": 2, "columns": 2}));
    run(&mut t, "table:nested-create", json!({"rows": 2, "columns": 2}));
    t.insert_text("안쪽").unwrap();
    assert!(lines(&t).contains(&"안쪽".to_string()), "{:?}", lines(&t));
}

#[test]
fn table_fits_the_page_and_takes_column_widths() {
    let mut s = typed("표");
    cmd(&mut s, "end");
    cmd(&mut s, "splitParagraph");
    run(&mut s, "table:create", json!({"rows": 2, "columns": 2}));
    run(&mut s, "table:column-widths", json!({"widths": [8000, 12000]}));
    run(&mut s, "table:fit-page", json!({}));
}

#[test]
fn column_break_in_a_single_column_keeps_a_caret() {
    let mut s = typed("한 단");
    run(&mut s, "page:column-break", json!({}));
    assert!(s.caret_rect().unwrap().is_some());
    s.insert_text("뒤").unwrap();
}

#[test]
fn memo_markers_are_drawn_and_can_be_hidden() {
    let mut s = typed("메모 대상");
    cmd(&mut s, "selectParagraph");
    run(&mut s, "insert:memo-here", json!({"text": "메모", "author": "갑"}));
    let shown = s.render_page(0, 1.0, 0, false).unwrap().bytes;
    run(&mut s, "view:memo-visibility", json!({}));
    let hidden = s.render_page(0, 1.0, 0, false).unwrap().bytes;
    assert_ne!(shown, hidden, "the marker changes the page image");
    run(&mut s, "view:memo-guides", json!({}));
    let guided = s.render_page(0, 1.0, 0, false).unwrap().bytes;
    assert_ne!(guided, hidden);
    assert_ne!(guided, shown, "leader lines add to the marker");
    assert_eq!(s.query("view").unwrap()["memos"], true);
}
