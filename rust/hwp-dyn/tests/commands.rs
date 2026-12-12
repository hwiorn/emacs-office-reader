//! The engine commands that rhwp's editor does not expose, run on fixtures.

use std::path::PathBuf;

use office_reader_hwp_dyn::session::HwpSession;
use serde_json::{json, Value};

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/hwp").join(name)
}

fn open(name: &str) -> HwpSession {
    HwpSession::open(&fixture(name), None).unwrap_or_else(|e| panic!("open {name}: {e}"))
}

fn scratch(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("office-reader-hwp-cmd-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    dir.join(name)
}

fn run(s: &mut HwpSession, id: &str, params: Value) -> Value {
    let out = s.execute(id, &params.to_string()).unwrap_or_else(|e| panic!("{id}: {e}"));
    out.result.unwrap_or(Value::Null)
}

fn typed(text: &str) -> HwpSession {
    let mut s = open("blank2010.hwp");
    s.insert_text(text).unwrap();
    s
}

fn select_all_text(s: &mut HwpSession) {
    s.edit_command(r#"{"command":"home","extendSelection":true}"#).unwrap();
}

#[test]
fn every_supported_id_is_dispatched() {
    for id in HwpSession::supported_commands() {
        let mut s = typed("문서");
        if let Err(err) = s.execute(id, "{}") {
            assert!(!err.contains("not an engine command"), "{id}: {err}");
        }
    }
}

#[test]
fn character_shape_and_toggles_are_undoable() {
    let mut s = typed("윗첨자 글");
    select_all_text(&mut s);
    run(&mut s, "format:char-shape", json!({"properties": {"fontSize": 2000, "textColor": "#ff0000"}}));
    assert_eq!(s.undo_history()[0], "Character Formatting");
    run(&mut s, "format:superscript", json!({}));
    assert_eq!(s.undo_history()[0], "Superscript");
    run(&mut s, "format:emboss", json!({}));
    run(&mut s, "format:char-ratio-increase", json!({}));
    run(&mut s, "format:char-spacing-decrease", json!({}));
    let err = s.execute("format:char-shape", r#"{"properties":{"fontSize":1000}}"#);
    assert!(err.is_ok());
    s.undo().unwrap();
    s.undo().unwrap();
    assert!(s.text().contains("윗첨자 글"));
}

#[test]
fn character_shape_needs_a_selection() {
    let mut s = typed("글");
    let err = s.execute("format:char-shape", r#"{"properties":{"bold":true}}"#).unwrap_err();
    assert!(err.contains("select some text"), "{err}");
}

#[test]
fn paragraph_shape_lists_and_spacing() {
    let mut s = typed("목록 항목");
    run(&mut s, "format:para-shape", json!({"properties": {"alignment": "center", "marginLeft": 10}}));
    run(&mut s, "format:line-spacing", json!({"percent": 200}));
    run(&mut s, "format:line-spacing-increase", json!({}));
    run(&mut s, "format:toggle-bullet", json!({}));
    run(&mut s, "format:toggle-bullet", json!({}));
    run(&mut s, "format:toggle-numbering", json!({}));
    run(&mut s, "format:level-increase", json!({}));
    run(&mut s, "format:apply-bullet", json!({"char": "◆"}));
    run(&mut s, "format:para-num-shape", json!({"format": "^1.", "number_format": 8}));
    assert!(s.undo_history().len() >= 8);
}

#[test]
fn find_and_replace_one_then_all() {
    let mut s = typed("가나 가나 가나");
    s.edit_command(r#"{"command":"documentStart"}"#).unwrap();
    run(&mut s, "edit:find-replace", json!({"query": "가나", "replacement": "다라", "all": false}));
    assert_eq!(s.text().matches("다라").count(), 1, "{}", s.text());
    let out = run(&mut s, "edit:find-replace", json!({"query": "가나", "replacement": "마바", "all": true}));
    assert_eq!(out["replacedCount"], 2);
    assert!(!s.text().contains("가나"));
    s.undo().unwrap();
    assert_eq!(s.text().matches("가나").count(), 2);
}

#[test]
fn format_painter_copies_to_a_selection() {
    let mut s = typed("복사할 글");
    select_all_text(&mut s);
    run(&mut s, "format:char-shape", json!({"properties": {"fontSize": 2400}}));
    run(&mut s, "edit:format-copy", json!({}));
    s.edit_command(r#"{"command":"end"}"#).unwrap();
    s.edit_command(r#"{"command":"splitParagraph"}"#).unwrap();
    s.insert_text("붙여넣을 글").unwrap();
    select_all_text(&mut s);
    run(&mut s, "edit:format-paste", json!({}));
    assert_eq!(s.undo_history()[0], "Paste Format");
}

#[test]
fn hyperlink_insert_edit_and_remove() {
    let mut s = typed("링크 글자");
    select_all_text(&mut s);
    run(&mut s, "insert:hyperlink", json!({"uri": "https://example.org/"}));
    let link = s.query("hyperlink").unwrap();
    assert_eq!(link["uri"], "https://example.org/");
    run(&mut s, "hyperlink:edit", json!({"uri": "https://example.net/"}));
    assert_eq!(s.query("hyperlink").unwrap()["uri"], "https://example.net/");
    run(&mut s, "hyperlink:remove", json!({}));
    assert!(s.query("hyperlink").is_err());
}

#[test]
fn footnote_with_text_bookmark_memo_and_field() {
    let mut s = typed("본문");
    run(&mut s, "insert:symbols", json!({"text": "★"}));
    assert!(s.text().contains("★"));
    run(&mut s, "insert:footnote", json!({"text": "각주 내용"}));
    run(&mut s, "insert:endnote", json!({"text": "미주 내용"}));
    run(&mut s, "insert:bookmark", json!({"name": "책갈피1"}));
    run(&mut s, "insert:field", json!({"name": "이름", "guide": "여기에 입력"}));
    s.edit_command(r#"{"command":"home","extendSelection":true}"#).unwrap();
    run(&mut s, "insert:comment", json!({"text": "메모 내용", "author": "작성자"}));
    let memos = run(&mut s, "view:memo-list", json!({}));
    assert!(memos.to_string().contains("메모 내용"), "{memos}");
}

#[test]
fn header_footer_with_page_number_and_template() {
    let mut s = typed("본문");
    run(&mut s, "page:header-create", json!({"text": "머리말 글"}));
    run(&mut s, "page:footer-create", json!({"text": "쪽 "}));
    run(&mut s, "page:insert-field-pagenum", json!({"which": "footer"}));
    run(&mut s, "page:insert-field-totalpage", json!({"which": "footer"}));
    run(&mut s, "page:hide-headerfooter", json!({"which": "header"}));
    run(&mut s, "page:hide-headerfooter", json!({"which": "header"}));
    run(&mut s, "page:headerfooter-delete", json!({"which": "header"}));
    let err = s.execute("page:insert-field-filename", r#"{"which":"header"}"#).unwrap_err();
    assert!(err.contains("create one first"), "{err}");
}

#[test]
fn page_setup_breaks_columns_and_numbering() {
    let mut s = typed("쪽 설정");
    let before = s.query("page-setup").unwrap();
    assert_eq!(before["landscape"], false);
    run(&mut s, "page:setup", json!({"settings": {"landscape": true, "width": before["height"], "height": before["width"]}}));
    assert_eq!(s.query("page-setup").unwrap()["landscape"], true);
    run(&mut s, "page:break", json!({}));
    assert!(s.page_count() >= 2);
    run(&mut s, "page:new-page-num", json!({"start": 5}));
    run(&mut s, "page:col-2", json!({}));
    run(&mut s, "page:column-break", json!({}));
    run(&mut s, "page:col-3", json!({}));
    run(&mut s, "page:col-1", json!({}));
    run(&mut s, "page:hide", json!({"flags": ["header", "page-number"]}));
    run(&mut s, "page:hide-current", json!({"flags": ["footer"]}));
}

#[test]
fn view_toggles_change_what_is_drawn() {
    let mut s = typed("표시");
    let plain = s.render_page(0, 1.0, 0, false).unwrap().bytes;
    run(&mut s, "view:para-mark", json!({}));
    let marked = s.render_page(0, 1.0, 0, false).unwrap().bytes;
    assert_ne!(plain, marked, "paragraph marks are drawn");
    run(&mut s, "view:para-mark", json!({}));
    assert_eq!(plain, s.render_page(0, 1.0, 0, false).unwrap().bytes);
    run(&mut s, "view:toggle-grid", json!({}));
    assert_ne!(plain, s.render_page(0, 1.0, 0, false).unwrap().bytes, "the grid is drawn");
    run(&mut s, "view:grid-settings", json!({"width_mm": 10, "height_mm": 10}));
    run(&mut s, "view:ctrl-mark", json!({}));
    run(&mut s, "view:border-transparent", json!({}));
    run(&mut s, "view:toggle-clip", json!({}));
    assert_eq!(s.query("view").unwrap()["gridMm"], json!([10.0, 10.0]));
}

#[test]
fn print_to_pdf_export_html_and_compare() {
    let mut s = typed("출력");
    let pdf = scratch("out.pdf");
    run(&mut s, "file:print-to-pdf", json!({"path": pdf}));
    assert!(std::fs::read(&pdf).unwrap().starts_with(b"%PDF"));
    let html = scratch("out.html");
    run(&mut s, "file:export-html", json!({"path": html}));
    assert!(std::fs::read_to_string(&html).unwrap().contains("출력"));
    let diff = run(&mut s, "edit:compare-documents", json!({"path": fixture("blank2010.hwp")}));
    assert_eq!(diff["identical"], false);
    let blank = scratch("new.hwpx");
    HwpSession::write_blank(&blank).unwrap();
    assert!(std::fs::read(&blank).unwrap().starts_with(b"PK"));
}

#[test]
fn shape_objects_rotate_flip_arrange_and_delete() {
    let mut s = typed("도형");
    run(&mut s, "insert:shape", json!({"shape": "rectangle"}));
    let objects = s.query("objects").unwrap();
    let object = objects.as_array().unwrap().iter().find(|o| o["kind"] == "shape").expect("a shape").clone();
    let reference = json!({"section": object["section"], "paragraph": object["paragraph"], "control": object["control"]});
    run(&mut s, "insert:rotate-cw", json!({"object": reference}));
    run(&mut s, "insert:flip-horz", json!({"object": reference}));
    run(&mut s, "insert:arrange-front", json!({"object": reference}));
    run(&mut s, "insert:caption-toggle", json!({"object": reference}));
    run(&mut s, "format:object-properties", json!({"object": reference, "properties": {"width": 9000}}));
    run(&mut s, "insert:picture-delete", json!({"object": reference}));
    assert!(s.query("objects").unwrap().as_array().unwrap().iter().all(|o| o["kind"] != "shape"));
    let err = s.execute("insert:rotate-cw", "{}").unwrap_err();
    assert!(err.contains("no object is selected"), "{err}");
}

#[test]
fn picture_insert_and_object_at() {
    let mut s = typed("그림");
    let page = scratch("page.png");
    std::fs::write(&page, s.render_page(0, 0.25, 0, false).unwrap().bytes).unwrap();
    s.edit_command(r#"{"command":"end"}"#).unwrap();
    s.edit_command(r#"{"command":"splitParagraph"}"#).unwrap();
    run(&mut s, "insert:image", json!({"path": page}));
    let pictures: Vec<Value> = s.query("objects").unwrap().as_array().unwrap().iter().filter(|o| o["kind"] == "picture").cloned().collect();
    assert_eq!(pictures.len(), 1);
    let (width, height) = s.page_size(0).unwrap();
    let mut picture_hits = 0;
    for column in 1..40 {
        for row in 1..40 {
            let hit = s.object_at(0, width * column as f64 / 40.0, height * row as f64 / 40.0).unwrap();
            if hit["kind"] == "picture" {
                picture_hits += 1;
                assert_eq!(hit["object"]["control"], pictures[0]["control"]);
            }
        }
    }
    assert!(picture_hits > 0, "a click on the picture finds it");
    assert_eq!(s.query("selected-object").unwrap()["control"], pictures[0]["control"]);
    run(&mut s, "insert:textbox", json!({}));
    run(&mut s, "insert:equation", json!({"script": "a over b"}));
    let objects = s.query("objects").unwrap();
    let equation = objects.as_array().unwrap().iter().find(|o| o["kind"] == "equation").expect("an equation").clone();
    let reference = json!({"section": equation["section"], "paragraph": equation["paragraph"], "control": equation["control"]});
    run(&mut s, "insert:equation-edit", json!({"object": reference, "script": "x over y"}));
}

#[test]
fn table_borders_cell_props_formulas_and_numbers() {
    let mut s = typed("표");
    s.edit_command(r#"{"command":"end"}"#).unwrap();
    s.edit_command(r#"{"command":"splitParagraph"}"#).unwrap();
    run(&mut s, "table:create", json!({"rows": 3, "columns": 3}));
    for (i, n) in ["1000", "2000", "3", "4", "5", "6", "7", "8"].iter().enumerate() {
        s.insert_text(n).unwrap();
        let _ = i;
        s.edit_command(r#"{"command":"navigateTableCell","direction":"next"}"#).unwrap();
    }
    for _ in 0..8 {
        s.edit_command(r#"{"command":"navigateTableCell","direction":"previous"}"#).unwrap();
    }
    s.edit_command(r#"{"command":"selectAll"}"#).unwrap();
    s.edit_command(r#"{"command":"moveRight","extendSelection":true}"#).unwrap();
    s.edit_command(r#"{"command":"moveRight","extendSelection":true}"#).unwrap();
    run(&mut s, "table:cell-props", json!({"properties": {"verticalAlign": 1}}));
    run(&mut s, "table:border-each", json!({"properties": {"borderBottom": {"type": 1, "width": 3, "color": "#ff0000"}}}));
    run(&mut s, "table:border-one", json!({"properties": {"borderLeft": {"type": 1, "width": 3, "color": "#0000ff"}}}));
    run(&mut s, "table:thousand-sep", json!({}));
    assert!(s.text().contains("1,000"), "{}", s.text());
    run(&mut s, "table:decimal-remove", json!({}));
    assert!(!s.text().contains("1,000"));
    run(&mut s, "table:decimal-add", json!({}));
    run(&mut s, "table:block-sum", json!({}));
    run(&mut s, "table:caption-toggle", json!({}));
    run(&mut s, "table:cell-width-equal", json!({}));
    run(&mut s, "table:cell-height-equal", json!({}));
    run(&mut s, "table:transpose-copy", json!({}));
    for _ in 0..3 {
        s.edit_command(r#"{"command":"navigateTableCell","direction":"next"}"#).unwrap();
    }
    run(&mut s, "table:split", json!({}));
    s.edit_command(r#"{"command":"documentStart"}"#).unwrap();
    for _ in 0..20 {
        if !s.selection().focus.cell_path.is_empty() {
            break;
        }
        s.edit_command(r#"{"command":"moveDown"}"#).unwrap();
    }
    run(&mut s, "table:attach", json!({}));
}

fn column_text() -> String {
    "두 단 문서의 한 줄입니다. ".repeat(6)
}

/// A two-column page whose text fills the first column and runs on in the second.
fn two_columns() -> HwpSession {
    let mut s = open("blank2010.hwp");
    run(&mut s, "page:col-2", json!({}));
    for _ in 0..60 {
        s.insert_text(&column_text()).unwrap();
        s.edit_command(r#"{"command":"splitParagraph"}"#).unwrap();
    }
    s
}

#[test]
fn home_and_end_stay_in_the_carets_column() {
    let mut s = two_columns();
    let (width, _) = s.page_size(0).unwrap();
    // Find a caret in the right-hand column.
    let mut right = None;
    'search: for page in 0..s.page_count() {
        let (_, height) = s.page_size(page).unwrap();
        for step in 1..20 {
            s.hit_test(page, width * 0.75, height * step as f64 / 21.0, false).unwrap();
            let caret = s.caret_rect().unwrap().unwrap();
            if caret.x > width * 0.5 {
                right = Some((page, caret));
                break 'search;
            }
        }
    }
    let (page, caret) = right.expect("text in the second column");
    s.edit_command(r#"{"command":"lineStart"}"#).unwrap();
    let start = s.caret_rect().unwrap().unwrap();
    assert_eq!(start.page, page);
    assert!(start.x > width * 0.45, "Home stays right of the page middle, got x={}", start.x);
    assert!((start.y - caret.y).abs() < 1.0, "Home stays on the line");
    s.edit_command(r#"{"command":"lineEnd"}"#).unwrap();
    let end = s.caret_rect().unwrap().unwrap();
    assert!(end.x > start.x && end.x > width * 0.5 && (end.y - caret.y).abs() < 1.0);
}

#[test]
fn object_at_reports_hyperlinks_cells_and_cell_blocks() {
    let mut s = typed("링크 글자");
    select_all_text(&mut s);
    run(&mut s, "insert:hyperlink", json!({"uri": "https://example.org/"}));
    let caret = s.caret_rect().unwrap().unwrap();
    s.edit_command(r#"{"command":"home"}"#).unwrap();
    let caret = s.caret_rect().unwrap().unwrap_or(caret);
    let hit = s.object_at(caret.page, caret.x + 6.0, caret.y + caret.height / 2.0).unwrap();
    assert_eq!(hit["kind"], "hyperlink", "{hit}");
    let mut s = typed("표 앞");
    s.edit_command(r#"{"command":"end"}"#).unwrap();
    s.edit_command(r#"{"command":"splitParagraph"}"#).unwrap();
    run(&mut s, "table:create", json!({"rows": 2, "columns": 2}));
    let caret = s.caret_rect().unwrap().unwrap();
    let point = (caret.x + 3.0, caret.y + caret.height / 2.0);
    assert_eq!(s.object_at(caret.page, point.0, point.1).unwrap()["kind"], "table-cell");
    s.edit_command(r#"{"command":"selectAll"}"#).unwrap();
    s.edit_command(r#"{"command":"moveRight","extendSelection":true}"#).unwrap();
    assert_eq!(s.object_at(caret.page, point.0, point.1).unwrap()["kind"], "cell-block");
    s.edit_command(r#"{"command":"selectAll"}"#).unwrap();
    assert_eq!(s.object_at(caret.page, point.0, point.1).unwrap()["kind"], "table");
}

#[test]
fn properties_report_the_caret_shapes_and_per_language_fonts_apply() {
    let mut s = typed("가 abc");
    select_all_text(&mut s);
    run(&mut s, "format:char-shape", json!({"properties": {"fontNames": {"1": "Courier New"}, "bold": true}}));
    let info = s.query("properties").unwrap();
    let fonts = info["char"]["fontFamilies"].as_array().unwrap();
    assert_eq!(fonts[1], "Courier New");
    assert_ne!(fonts[0], "Courier New", "only the Latin slot changes");
    assert_eq!(info["char"]["bold"], true);
    assert_eq!(info["char"]["script"]["name"], "Korean", "the caret stands on a Hangul letter");
    assert!(info["para"]["alignment"].is_string());
    assert!(info["page"]["width"].as_i64().unwrap() > 0);
    assert_eq!(info["columns"]["count"], 1);
    assert!(info["object"].is_null());
    assert!(info["cell"].is_null(), "no table at the caret");
    s.undo().unwrap();
    assert_ne!(s.query("properties").unwrap()["char"]["fontFamilies"][1], "Courier New");
}

#[test]
fn language_follows_the_script_under_the_caret() {
    let mut s = typed("abc");
    assert_eq!(s.query("language").unwrap()["lang"], "en");
    s.insert_text("가").unwrap();
    assert_eq!(s.query("language").unwrap()["name"], "Korean");
}
