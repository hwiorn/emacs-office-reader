//! Ports of wordcraft's command-level editing tests (`crates/engine/src/tests.rs`,
//! `tests/typing.rs`), driven through the adapter's `WordDoc::execute` as the Emacs commands
//! drive it: typing incl. Korean, delete, paragraph split and join, undo and redo, character
//! and paragraph format, lists, tables, section breaks, page setup. Each test names the upstream
//! test it ports in docs/plans/2026-12-12-upstream-test-port-word-hwp.md.

use std::path::PathBuf;

use office_reader_word_dyn::word::WordDoc;
use serde_json::{Value, json};

fn scratch(name: &str) -> PathBuf {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("upstream_edit");
    std::fs::create_dir_all(&dir).expect("tmp dir");
    dir.join(name)
}

/// An empty document opened as the module opens a file: saved blank, then read back.
fn blank(case: &str) -> WordDoc {
    let path = scratch(&format!("{case}.docx"));
    wordcraft_engine::io::save_path(&path, &wordcraft_doc::Document::new()).expect("save blank");
    WordDoc::open(&path).expect("open blank")
}

fn run(doc: &mut WordDoc, id: &str, params: Value) -> Value {
    doc.execute(id, &params).unwrap_or_else(|e| panic!("{id}: {e}"))
}

fn type_text(doc: &mut WordDoc, text: &str) {
    run(doc, "text.insert", json!({ "text": text }));
}

/// Type like a person: `\n` is Enter, `\t` is Tab, `\u{8}` is Backspace, anything else one
/// character at a time.
fn keys(doc: &mut WordDoc, keys: &str) {
    for c in keys.chars() {
        match c {
            '\n' => run(doc, "text.newParagraph", json!({})),
            '\t' => run(doc, "text.tab", json!({})),
            '\u{8}' => run(doc, "text.backspace", json!({})),
            c => run(doc, "text.insert", json!({ "text": c.to_string() })),
        };
    }
}

/// The body paragraphs from `document.inspect`: (text, list level if numbered).
fn paras(doc: &mut WordDoc) -> Vec<String> {
    let inspect = run(doc, "document.inspect", json!({}));
    inspect["blocks"].as_array().expect("blocks").iter().filter(|b| b["type"] == "paragraph").map(|b| b["text"].as_str().unwrap_or_default().to_string()).collect()
}

#[test]
fn typing_enter_and_undo_walk_back_one_step_at_a_time() {
    let mut doc = blank("typing_enter_undo");
    type_text(&mut doc, "Hello");
    type_text(&mut doc, " world");
    run(&mut doc, "text.newParagraph", json!({}));
    type_text(&mut doc, "Second");
    assert_eq!(doc.text(), "Hello world\nSecond");
    for want in ["Hello world\n", "Hello world", ""] {
        assert!(doc.undo().expect("undo"));
        assert_eq!(doc.text(), want);
    }
    assert!(doc.redo().expect("redo"));
    assert_eq!(doc.text(), "Hello world");
}

#[test]
fn backspace_and_delete_take_one_character_and_join_paragraphs() {
    let mut doc = blank("backspace_and_delete");
    type_text(&mut doc, "abc");
    run(&mut doc, "text.backspace", json!({}));
    assert_eq!(doc.text(), "ab");
    run(&mut doc, "text.newParagraph", json!({}));
    type_text(&mut doc, "cd");
    run(&mut doc, "caret.home", json!({}));
    run(&mut doc, "text.backspace", json!({}));
    // Enter capitalised the first word, as Word's AutoCorrect does.
    assert_eq!(doc.text(), "Abcd");
    run(&mut doc, "caret.docStart", json!({}));
    run(&mut doc, "text.delete", json!({}));
    assert_eq!(doc.text(), "bcd");
    run(&mut doc, "caret.docEnd", json!({}));
    run(&mut doc, "text.deleteWordBack", json!({}));
    assert_eq!(doc.text(), "");
}

#[test]
fn a_command_that_changes_nothing_is_not_an_edit() {
    let mut doc = blank("no_op");
    run(&mut doc, "text.backspace", json!({}));
    run(&mut doc, "text.insert", json!({"text": ""}));
    assert!(doc.undo_history().is_empty(), "no undo step: {:?}", doc.undo_history());
    assert!(!doc.modified());
    type_text(&mut doc, "Hello");
    run(&mut doc, "para.align", json!({"value": "center"}));
    let depth = doc.undo_history().len();
    run(&mut doc, "para.align", json!({"value": "center"}));
    assert_eq!(doc.undo_history().len(), depth, "setting the alignment it already has is no step");
}

#[test]
fn undo_to_takes_several_steps_back_at_once() {
    let mut doc = blank("undo_to");
    type_text(&mut doc, "Hello");
    run(&mut doc, "select.all", json!({}));
    run(&mut doc, "format.bold", json!({}));
    run(&mut doc, "caret.docEnd", json!({}));
    run(&mut doc, "text.newParagraph", json!({}));
    type_text(&mut doc, "World");
    assert_eq!(run(&mut doc, "edit.undoHistory", json!({}))["undo"], json!(["Typing", "New Paragraph", "Bold", "Typing"]));
    let r = run(&mut doc, "edit.undoTo", json!({"count": 3}));
    assert_eq!((r["undone"].as_u64(), r["depth"].as_u64()), (Some(3), Some(1)));
    assert_eq!(doc.text(), "Hello");
    assert_eq!(doc.undo_history(), ["Typing"]);
    for _ in 0..3 {
        assert!(doc.redo().expect("redo"));
    }
    assert_eq!(doc.text(), "Hello\nWorld");
    let r = run(&mut doc, "edit.undoTo", json!({"count": 1e300}));
    assert_eq!(r["undone"], 4, "more than the depth undoes everything");
    assert_eq!(doc.text(), "");
    assert!(doc.execute("edit.undoTo", &json!({"count": 1})).is_err(), "nothing left to undo");
}

#[test]
fn bold_toggles_the_selection_and_italic_the_word_at_the_caret() {
    let mut doc = blank("bold_toggles");
    type_text(&mut doc, "make this bold");
    run(&mut doc, "select.text", json!({"text": "this"}));
    run(&mut doc, "format.bold", json!({}));
    assert_eq!(run(&mut doc, "format.state", json!({}))["bold"], json!(true));
    run(&mut doc, "format.bold", json!({}));
    assert_eq!(run(&mut doc, "format.state", json!({}))["bold"], json!(false));
    // A caret inside a word formats the word.
    run(&mut doc, "caret.set", json!({"pos": {"story": "body", "path": [0], "off": 11}}));
    run(&mut doc, "format.italic", json!({}));
    assert_eq!(run(&mut doc, "format.state", json!({}))["italic"], json!(true));
    run(&mut doc, "caret.set", json!({"pos": {"story": "body", "path": [0], "off": 2}}));
    assert_ne!(run(&mut doc, "format.state", json!({}))["italic"], json!(true), "the first word is untouched");
}

#[test]
fn korean_text_splits_joins_and_survives_a_save() {
    let mut doc = blank("korean_split_join");
    keys(&mut doc, "한글 문서\n둘째 줄");
    assert_eq!(doc.text(), "한글 문서\n둘째 줄");
    run(&mut doc, "caret.home", json!({}));
    keys(&mut doc, "\u{8}");
    assert_eq!(doc.text(), "한글 문서둘째 줄", "Backspace at the start joins the paragraphs");
    run(&mut doc, "caret.docEnd", json!({}));
    keys(&mut doc, "\u{8}\u{8}");
    assert_eq!(doc.text(), "한글 문서둘째");
    let saved = scratch("korean_split_join_saved.docx");
    doc.save(&saved).expect("save");
    assert_eq!(WordDoc::open(&saved).expect("reopen").text(), "한글 문서둘째");
}

#[test]
fn a_paragraph_style_makes_a_heading_the_outline_lists() {
    let mut doc = blank("heading_style");
    type_text(&mut doc, "Overview");
    run(&mut doc, "para.style", json!({"style": "Heading1"}));
    run(&mut doc, "text.newParagraph", json!({}));
    type_text(&mut doc, "Body text");
    let titles: Vec<(u8, String)> = doc.outline().into_iter().map(|h| (h.level, h.title)).collect();
    assert_eq!(titles, [(1, "Overview".to_string())]);
    assert_eq!(run(&mut doc, "format.state", json!({}))["styleName"], json!("Normal"), "Enter after a heading returns to body text");
}

#[test]
fn a_list_item_gives_way_to_normal_text_on_a_second_enter() {
    let mut doc = blank("list_enter_twice");
    keys(&mut doc, "* item\n\ntext");
    assert_eq!(paras(&mut doc), ["Item", "text"], "the bullet is an AutoFormat, not text");
    let inspect = run(&mut doc, "document.inspect", json!({}));
    assert_ne!(inspect["blocks"][0]["list"], Value::Null, "the first paragraph is a list item: {inspect}");
    assert_eq!(inspect["blocks"][1]["list"], Value::Null, "the second is not: {inspect}");
}

#[test]
fn tab_and_shift_tab_change_list_levels() {
    let mut doc = blank("list_levels");
    keys(&mut doc, "1. One\nTwo\n\tSub a\nSub b\n");
    run(&mut doc, "text.backTab", json!({}));
    keys(&mut doc, "Three\n\nDone");
    assert_eq!(paras(&mut doc), ["One", "Two", "Sub a", "Sub b", "Three", "Done"]);
    let inspect = run(&mut doc, "document.inspect", json!({}));
    let levels: Vec<Value> = inspect["blocks"].as_array().unwrap().iter().map(|b| b["list"]["level"].clone()).collect();
    assert_eq!(levels, [json!(0), json!(0), json!(1), json!(1), json!(0), Value::Null], "{inspect}");
}

#[test]
fn overtype_replaces_the_characters_after_the_caret() {
    let mut doc = blank("overtype");
    keys(&mut doc, "Abcdef\nXy");
    run(&mut doc, "caret.set", json!({"pos": {"story": "body", "path": [0], "off": 1}}));
    run(&mut doc, "text.overtype", json!({"value": true}));
    keys(&mut doc, "XY");
    assert_eq!(doc.text(), "AXYdef\nXy");
    run(&mut doc, "caret.set", json!({"pos": {"story": "body", "path": [0], "off": 5}}));
    keys(&mut doc, "123");
    assert_eq!(doc.text(), "AXYde123\nXy", "the paragraph mark is not typed over");
    run(&mut doc, "text.overtype", json!({}));
    run(&mut doc, "caret.set", json!({"pos": {"story": "body", "path": [0], "off": 0}}));
    keys(&mut doc, "Z");
    assert_eq!(doc.text(), "ZAXYde123\nXy", "insert mode again");
}

#[test]
fn page_setup_orientation_size_margins_and_section_breaks() {
    let mut doc = blank("page_setup");
    run(&mut doc, "layout.orientation", json!({"value": "landscape"}));
    run(&mut doc, "layout.size", json!({"name": "A4"}));
    run(&mut doc, "layout.margins", json!({"preset": "narrow"}));
    type_text(&mut doc, "one");
    run(&mut doc, "layout.break", json!({"kind": "nextPage"}));
    type_text(&mut doc, "two");
    assert_eq!(doc.page_count(), 2);
    let (w, h) = doc.page_size(0).expect("size");
    assert!((w - 841.89).abs() < 0.1 && (h - 595.28).abs() < 0.1, "A4 landscape: {w}x{h}");
    assert!(doc.execute("layout.margins", &json!({"left": 1000.0})).is_err(), "margins that leave no room are refused");
    assert_eq!(doc.page_count(), 2, "a refused command changes nothing");
}

#[test]
fn a_custom_page_size_is_clamped_and_junk_sizes_are_refused() {
    let mut doc = blank("custom_size");
    run(&mut doc, "layout.size", json!({"width": 300.0, "height": 500.0}));
    assert_eq!(doc.page_size(0).expect("size"), (300.0, 500.0));
    run(&mut doc, "layout.margins", json!({"top": 0.0, "bottom": 0.0, "left": 0.0, "right": 0.0}));
    run(&mut doc, "layout.size", json!({"width": 40.0, "height": 5000.0}));
    assert_eq!(doc.page_size(0).expect("size"), (40.0, 1584.0), "clamped to 22 inches");
    for junk in [json!({"width": 1e300, "height": 400.0}), json!({"width": "NaN", "height": 400.0}), json!({"width": null}), json!({}), json!({"width": -50.0, "height": 400.0}), json!({"width": 1.0, "height": 400.0})] {
        assert!(doc.execute("layout.size", &junk).is_err(), "{junk}");
        assert_eq!(doc.page_size(0).expect("size"), (40.0, 1584.0), "{junk} leaves the size alone");
    }
}

#[test]
fn backspace_and_delete_remove_a_section_break() {
    for (key, caret_para, caret_off) in [("text.backspace", 1, 0), ("text.delete", 0, 4)] {
        let mut doc = blank(&format!("section_break_{key}"));
        keys(&mut doc, "One.Two.");
        run(&mut doc, "caret.set", json!({"pos": {"story": "body", "path": [0], "off": 4}}));
        run(&mut doc, "layout.break", json!({"kind": "nextPage"}));
        assert_eq!(doc.text(), "One.\nTwo.");
        assert_eq!(doc.page_count(), 2);
        run(&mut doc, "caret.set", json!({"pos": {"story": "body", "path": [caret_para], "off": caret_off}}));
        run(&mut doc, key, json!({}));
        assert_eq!(doc.text(), "One.Two.", "{key}");
        assert_eq!(doc.page_count(), 1, "{key}: the break is gone");
        assert!(doc.undo().expect("undo"));
        assert_eq!(doc.text(), "One.\nTwo.", "{key}: undo");
        assert_eq!(doc.page_count(), 2, "{key}: undo brings the break back");
    }
}
