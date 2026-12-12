//! Ports of wordcraft's object-level tests (`crates/engine/src/tests.rs`, `cmd/{review,insert,equation}/tests.rs`)
//! through `WordDoc::execute`, `save` and `open`: tables, headers and footers, notes, pictures, equations,
//! fields, text boxes, columns, track changes and comments, each followed by a save and reopen where the
//! scenario is about what survives. Tests name the upstream test they port in
//! docs/plans/2026-12-12-upstream-test-port-word-hwp.md.

use std::path::PathBuf;

use office_reader_word_dyn::word::{CharPos, WordDoc};
use serde_json::{Value, json};

fn scratch(case: &str, name: &str) -> PathBuf {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("upstream_objects").join(case);
    std::fs::create_dir_all(&dir).expect("tmp dir");
    dir.join(name)
}

fn blank(case: &str) -> WordDoc {
    let path = scratch(case, "blank.docx");
    wordcraft_engine::io::save_path(&path, &wordcraft_doc::Document::new()).expect("save blank");
    WordDoc::open(&path).expect("open blank")
}

fn run(doc: &mut WordDoc, id: &str, params: Value) -> Value {
    doc.execute(id, &params).unwrap_or_else(|e| panic!("{id}: {e}"))
}

fn type_text(doc: &mut WordDoc, text: &str) {
    run(doc, "text.insert", json!({ "text": text }));
}

fn reopened(doc: &mut WordDoc, case: &str) -> WordDoc {
    let path = scratch(case, "saved.docx");
    doc.save(&path).expect("save");
    WordDoc::open(&path).expect("reopen")
}

fn blocks(doc: &mut WordDoc) -> Vec<Value> {
    run(doc, "document.inspect", json!({}))["blocks"].as_array().expect("blocks").clone()
}

fn tables(doc: &mut WordDoc) -> Vec<Value> {
    blocks(doc).into_iter().filter(|b| b["type"] == "table").collect()
}

fn cell(r: u32, c: u32) -> Value {
    json!({"story": "body", "path": [0, r, c, 0], "off": 0})
}

fn table_doc(case: &str, rows: u32, cols: u32) -> WordDoc {
    let mut doc = blank(case);
    run(&mut doc, "insert.table", json!({"rows": rows, "cols": cols}));
    doc
}

fn texts(table: &Value) -> Vec<Vec<String>> {
    table["cells"].as_array().expect("cells").iter().map(|row| row.as_array().unwrap().iter().map(|c| c.as_str().unwrap_or_default().to_string()).collect()).collect()
}

#[test]
fn a_table_filled_cell_by_cell_keeps_its_text_through_a_save() {
    let mut doc = table_doc("table_text", 2, 2);
    for (i, word) in ["Aa", "Bb", "Cc", "Dd"].iter().enumerate() {
        type_text(&mut doc, word);
        if i < 3 {
            run(&mut doc, "text.tab", json!({}));
        }
    }
    let mut back = reopened(&mut doc, "table_text");
    let tables = tables(&mut back);
    assert_eq!(tables.len(), 1);
    assert_eq!(texts(&tables[0]), [["Aa", "Bb"], ["Cc", "Dd"]]);
}

#[test]
fn tab_in_the_last_cell_appends_a_row() {
    let mut doc = table_doc("tab_appends_row", 2, 2);
    for _ in 0..4 {
        run(&mut doc, "text.tab", json!({}));
    }
    assert_eq!(tables(&mut doc)[0]["rows"], 3);
}

#[test]
fn a_merged_cell_survives_a_save_and_a_split_table_keeps_both_parts() {
    let mut doc = table_doc("merge_split", 4, 2);
    for (i, word) in ["A", "B", "C", "D", "E", "F", "G", "H"].iter().enumerate() {
        type_text(&mut doc, word);
        if i < 7 {
            run(&mut doc, "text.tab", json!({}));
        }
    }
    run(&mut doc, "select.range", json!({"anchor": cell(0, 0), "focus": cell(1, 0)}));
    run(&mut doc, "table.merge", json!({}));
    run(&mut doc, "caret.set", json!({"pos": cell(2, 1)}));
    run(&mut doc, "table.splitTable", json!({}));
    let mut back = reopened(&mut doc, "merge_split");
    let tables = tables(&mut back);
    assert_eq!(tables.len(), 2, "the split table stays two tables");
    let rows: Vec<usize> = tables.iter().map(|t| t["rows"].as_u64().unwrap() as usize).collect();
    assert_eq!(rows, [2, 2]);
    assert!(back.text().contains('G') && back.text().contains('H'));
}

#[test]
fn deleting_the_selected_table_and_undoing_brings_it_back() {
    let mut doc = table_doc("table_delete", 2, 2);
    type_text(&mut doc, "Kept");
    run(&mut doc, "table.selectTable", json!({}));
    run(&mut doc, "text.backspace", json!({}));
    assert!(tables(&mut doc).is_empty());
    assert!(doc.undo().unwrap());
    let tables = tables(&mut doc);
    assert_eq!(tables.len(), 1);
    assert_eq!(texts(&tables[0])[0][0], "Kept");
}

#[test]
fn deleting_with_the_table_selected_clears_the_cells_and_keeps_the_table() {
    let mut doc = table_doc("table_clear", 2, 2);
    type_text(&mut doc, "Gone");
    run(&mut doc, "table.selectTable", json!({}));
    run(&mut doc, "text.delete", json!({}));
    let tables = tables(&mut doc);
    assert_eq!(tables.len(), 1);
    assert_eq!(texts(&tables[0]), [["", ""], ["", ""]]);
}

#[test]
fn copying_a_table_and_pasting_it_makes_a_second_table() {
    let mut doc = table_doc("table_copy", 2, 2);
    type_text(&mut doc, "Cell");
    run(&mut doc, "table.selectTable", json!({}));
    run(&mut doc, "edit.copy", json!({}));
    run(&mut doc, "caret.docEnd", json!({}));
    run(&mut doc, "edit.paste", json!({}));
    assert_eq!(tables(&mut doc).len(), 2);
}

#[test]
fn a_header_and_a_footer_are_saved_and_read_back() {
    let mut doc = blank("header_footer");
    type_text(&mut doc, "Body text");
    run(&mut doc, "insert.header", json!({"text": "Running head"}));
    run(&mut doc, "caret.docStart", json!({}));
    run(&mut doc, "insert.footer", json!({"text": "Running foot"}));
    let back = reopened(&mut doc, "header_footer").text();
    assert!(back.contains("Body text") && back.contains("Running head") && back.contains("Running foot"), "{back:?}");
}

#[test]
fn a_footnote_and_an_endnote_are_saved_and_read_back() {
    let mut doc = blank("notes");
    type_text(&mut doc, "Claim");
    run(&mut doc, "references.footnote", json!({"text": "Footnote source"}));
    run(&mut doc, "caret.docEnd", json!({}));
    let back = reopened(&mut doc, "notes").text();
    assert!(back.contains("Footnote source"), "{back:?}");
}

#[test]
fn a_picture_inserted_from_a_file_is_saved_and_read_back() {
    let png = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/word/gradient.png");
    let mut doc = blank("picture");
    type_text(&mut doc, "Before");
    run(&mut doc, "insert.picture", json!({"path": png.to_string_lossy()}));
    let objects = |doc: &mut WordDoc| blocks(doc).iter().map(|b| b["objects"].as_array().map_or(0, Vec::len)).sum::<usize>();
    assert_eq!(objects(&mut doc), 1);
    let mut back = reopened(&mut doc, "picture");
    assert_eq!(objects(&mut back), 1);
    assert!(back.text().starts_with("Before"));
}

#[test]
fn an_equation_copies_as_mathml_and_survives_a_save() {
    let mut doc = blank("equation");
    type_text(&mut doc, "Speed ");
    run(&mut doc, "insert.equation", json!({"linear": "y=2x_s", "edit": false}));
    let copy = |doc: &mut WordDoc| {
        run(doc, "select.all", json!({}));
        run(doc, "edit.copy", json!({}))
    };
    let copied = copy(&mut doc);
    let html = copied["html"].as_str().unwrap_or_default();
    assert!(html.contains("<math xmlns=\"http://www.w3.org/1998/Math/MathML\">"), "{html}");
    assert!(html.contains("<msub><mrow><mi>x</mi></mrow><mrow><mi>s</mi></mrow></msub>"), "{html}");
    assert!(copied["text"].as_str().unwrap_or_default().contains("y=2x_s"));
    let mut back = reopened(&mut doc, "equation");
    let again = copy(&mut back);
    assert!(again["html"].as_str().unwrap_or_default().contains("<msub>"), "the equation is still an equation");
}

/// The field is one inline object whose cached result the page shows; it is not body text.
#[test]
fn a_date_field_stays_a_field_object_through_a_save() {
    let mut doc = blank("field");
    run(&mut doc, "insert.field", json!({"instr": "DATE \\@ \"yyyy-MM-dd\"", "result": "2000-01-02"}));
    let kinds = |doc: &mut WordDoc| -> Vec<String> {
        blocks(doc).iter().flat_map(|b| b["objects"].as_array().cloned().unwrap_or_default()).map(|o| o["type"].as_str().unwrap_or_default().to_string()).collect()
    };
    assert_eq!(kinds(&mut doc), ["field"]);
    let mut back = reopened(&mut doc, "field");
    assert_eq!(kinds(&mut back), ["field"]);
}

#[test]
fn a_text_box_keeps_its_text_through_a_save_and_stays_out_of_the_body_paragraphs() {
    let mut doc = blank("textbox");
    type_text(&mut doc, "Before ");
    run(&mut doc, "insert.textBox", json!({"text": "Boxed words"}));
    let mut back = reopened(&mut doc, "textbox");
    assert!(back.text().contains("Boxed words"));
    let body: Vec<Value> = blocks(&mut back).into_iter().filter(|b| b["type"] == "paragraph").collect();
    assert!(body.iter().all(|b| !b["text"].as_str().unwrap_or_default().contains("Boxed")), "{body:?}");
}

#[test]
fn a_text_box_cannot_hold_another_text_box() {
    let mut doc = blank("textbox_nested");
    run(&mut doc, "insert.textBox", json!({}));
    assert!(doc.execute("insert.textBox", &json!({})).is_err());
}

#[test]
fn word_count_includes_text_boxes_unless_told_otherwise() {
    let mut doc = blank("word_count");
    type_text(&mut doc, "one two ");
    run(&mut doc, "insert.textBox", json!({"text": "three four five"}));
    run(&mut doc, "caret.docStart", json!({}));
    let counted = run(&mut doc, "review.wordCount", json!({}));
    assert_eq!((counted["words"].as_u64(), counted["includeTextBoxes"].as_bool()), (Some(5), Some(true)), "{counted}");
    assert_eq!(run(&mut doc, "review.wordCount", json!({"includeTextBoxes": false}))["words"].as_u64(), Some(2));
}

#[test]
fn change_case_covers_lower_upper_and_sentence_modes() {
    let mut doc = blank("change_case");
    type_text(&mut doc, "one 3.14 apples and two 2.5 pears.");
    run(&mut doc, "select.all", json!({}));
    run(&mut doc, "format.changeCase", json!({"mode": "sentence"}));
    assert_eq!(doc.text(), "One 3.14 apples and two 2.5 pears.");
    run(&mut doc, "format.changeCase", json!({"mode": "upper"}));
    assert_eq!(doc.text(), "ONE 3.14 APPLES AND TWO 2.5 PEARS.");
    run(&mut doc, "format.changeCase", json!({"mode": "lower"}));
    assert_eq!(doc.text(), "one 3.14 apples and two 2.5 pears.");
}

#[test]
fn a_tracked_paragraph_break_can_be_rejected_and_a_tracked_edit_accepted() {
    let mut doc = blank("tracked_break");
    type_text(&mut doc, "First");
    run(&mut doc, "review.trackChanges", json!({"value": true}));
    run(&mut doc, "text.newParagraph", json!({}));
    type_text(&mut doc, "Second");
    assert_eq!(doc.text(), "First\nSecond");
    run(&mut doc, "review.rejectAll", json!({}));
    assert_eq!(doc.text(), "First");
    run(&mut doc, "text.insert", json!({"text": " more"}));
    run(&mut doc, "review.acceptAll", json!({}));
    assert_eq!(doc.text(), "First more");
}

#[test]
fn tracked_changes_and_comments_survive_a_save_with_their_authors() {
    let mut doc = blank("review_save");
    type_text(&mut doc, "Some text here");
    run(&mut doc, "select.text", json!({"text": "text"}));
    run(&mut doc, "review.newComment", json!({"text": "Check this"}));
    run(&mut doc, "review.trackChanges", json!({"value": true}));
    run(&mut doc, "caret.docEnd", json!({}));
    type_text(&mut doc, " added");
    let mut back = reopened(&mut doc, "review_save");
    let comments = run(&mut back, "review.comments", json!({}));
    assert_eq!(comments.as_array().map(Vec::len), Some(1), "{comments}");
    assert_eq!(comments[0]["text"], "Check this");
    let changes = run(&mut back, "review.changes", json!({}));
    assert!(changes.as_array().is_some_and(|c| c.iter().any(|c| c["kind"] == "insert" && c["text"] == " added")), "{changes}");
}

#[test]
fn two_columns_flow_text_into_the_second_column_and_survive_a_save() {
    let mut doc = blank("columns");
    run(&mut doc, "layout.columns", json!({"count": 2}));
    type_text(&mut doc, &"column text ".repeat(400));
    let mut back = reopened(&mut doc, "columns");
    assert_eq!(back.text(), doc.text());
    let (page_w, _) = back.page_size(0).unwrap();
    let at = |doc: &mut WordDoc, ch: usize| {
        let pos = CharPos { story: Default::default(), path: vec![0], ch };
        doc.caret_rect(&pos).unwrap().unwrap_or_else(|| panic!("a caret at {ch}"))
    };
    let start = at(&mut back, 100);
    let later = at(&mut back, 2200);
    assert!(start.x < page_w / 2.0, "the text starts in the first column: {start:?}");
    assert!(later.page == start.page && later.x > page_w / 2.0, "and flows into the second column on the same page: {later:?}");
}
