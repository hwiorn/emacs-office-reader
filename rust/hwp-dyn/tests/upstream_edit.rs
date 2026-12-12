//! Ports of rhwp's editing and round-trip tests (`src/wasm_api/tests.rs`, `tests/hwp5_roundtrip_baseline.rs`,
//! `tests/issue_1391_memo_field_roundtrip.rs`, `tests/issue_3236_split_single_cell_table.rs`) through
//! `HwpSession::execute` and `HwpSession::edit_command`: cell text edits, table structure, saving to HWP and
//! HWPX and reading the file back, memos and bookmarks that survive a save.
//! See docs/plans/2026-12-12-upstream-test-port-word-hwp.md.

use std::path::{Path, PathBuf};

use office_reader_hwp_dyn::session::{HwpSession, SaveFormat};
use serde_json::{json, Value};

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/hwp").join(name)
}

fn open_path(path: &Path) -> HwpSession {
    HwpSession::open(path, None).unwrap_or_else(|e| panic!("open {}: {e}", path.display()))
}

fn blank() -> HwpSession {
    open_path(&fixture("blank2010.hwp"))
}

fn scratch(case: &str, name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("office-reader-hwp-edit-{}", std::process::id())).join(case);
    std::fs::create_dir_all(&dir).unwrap();
    dir.join(name)
}

fn run(s: &mut HwpSession, id: &str, params: Value) -> Value {
    s.execute(id, &params.to_string()).unwrap_or_else(|e| panic!("{id}: {e}")).result.unwrap_or(Value::Null)
}

fn key(s: &mut HwpSession, command: &str) {
    s.edit_command(&json!({"command": command}).to_string()).unwrap_or_else(|e| panic!("{command}: {e}"));
}

fn table_session(rows: u64, columns: u64) -> HwpSession {
    let mut s = blank();
    s.insert_text("표 앞").unwrap();
    key(&mut s, "end");
    key(&mut s, "splitParagraph");
    run(&mut s, "table:create", json!({"rows": rows, "columns": columns}));
    s
}

fn cells(s: &HwpSession) -> usize {
    s.document_html().unwrap().matches("<td").count()
}

fn tables(s: &HwpSession) -> usize {
    s.document_html().unwrap().matches("<table").count()
}

fn saved_and_reopened(s: &mut HwpSession, case: &str, format: SaveFormat) -> HwpSession {
    let path = scratch(case, &format!("saved.{}", format.extension()));
    s.save(&path, Some(format)).unwrap_or_else(|e| panic!("{case}: save as {format:?}: {e}"));
    open_path(&path)
}

const FORMATS: [SaveFormat; 2] = [SaveFormat::Hwp, SaveFormat::Hwpx];

#[test]
fn a_blank_document_takes_korean_text_and_saves_to_both_formats() {
    for format in FORMATS {
        let mut s = blank();
        s.insert_text("새 문서입니다").unwrap();
        assert_eq!(saved_and_reopened(&mut s, "blank_text", format).text().trim(), "새 문서입니다", "{format:?}");
    }
}

#[test]
fn enter_on_an_empty_paragraph_can_be_repeated_and_undone_one_at_a_time() {
    let mut s = blank();
    s.insert_text("끝").unwrap();
    let before = s.text();
    for _ in 0..30 {
        key(&mut s, "splitParagraph");
    }
    assert_eq!(s.text().matches('\n').count(), before.matches('\n').count() + 30);
    s.undo().unwrap();
    assert_eq!(s.text().matches('\n').count(), before.matches('\n').count() + 29);
}

#[test]
fn typing_and_deleting_in_a_table_cell_changes_only_that_cell() {
    let mut s = table_session(2, 2);
    s.insert_text("가나다").unwrap();
    assert!(s.document_html().unwrap().contains("가나다"));
    key(&mut s, "deleteBackward");
    let html = s.document_html().unwrap();
    assert!(html.contains("가나") && !html.contains("가나다"), "{html}");
    assert_eq!(cells(&s), 4, "no cell appears or goes");
    s.undo().unwrap();
    assert!(s.document_html().unwrap().contains("가나다"));
}

#[test]
fn table_rows_and_columns_are_inserted_and_deleted_and_survive_a_save() {
    let mut s = table_session(2, 2);
    assert_eq!(cells(&s), 4);
    run(&mut s, "table:insert-row-below", json!({}));
    assert_eq!(cells(&s), 6);
    run(&mut s, "table:insert-col-right", json!({}));
    assert_eq!(cells(&s), 9, "three rows of three");
    for format in FORMATS {
        let reopened = saved_and_reopened(&mut s, "rows_cols", format);
        assert_eq!(cells(&reopened), 9, "{format:?}");
        assert_eq!(tables(&reopened), 1, "{format:?}");
    }
    run(&mut s, "table:delete-col", json!({}));
    run(&mut s, "table:delete-row", json!({}));
    assert_eq!(cells(&s), 4);
    s.undo().unwrap();
    s.undo().unwrap();
    assert_eq!(cells(&s), 9);
}

#[test]
fn a_whole_table_is_deleted_and_comes_back_with_undo() {
    let mut s = table_session(2, 3);
    assert_eq!(tables(&s), 1);
    run(&mut s, "table:delete", json!({}));
    assert_eq!(tables(&s), 0);
    s.undo().unwrap();
    assert_eq!(tables(&s), 1);
    assert_eq!(cells(&s), 6);
}

#[test]
fn merged_cells_survive_a_save_in_both_formats() {
    let mut s = table_session(3, 3);
    key(&mut s, "selectAll");
    s.edit_command(r#"{"command":"moveRight","extendSelection":true}"#).unwrap();
    s.edit_command(r#"{"command":"moveDown","extendSelection":true}"#).unwrap();
    run(&mut s, "table:cell-merge", json!({}));
    for format in FORMATS {
        let html = saved_and_reopened(&mut s, "merge", format).document_html().unwrap();
        assert!(html.contains("colspan=\"2\"") && html.contains("rowspan=\"2\""), "{format:?}: {html}");
    }
}

#[test]
fn a_table_splits_in_two_at_the_caret_row_and_not_at_the_first_row() {
    let mut s = table_session(3, 2);
    assert!(s.execute("table:split", "{}").is_err(), "the first row has nothing above it");
    assert_eq!(tables(&s), 1);
    for _ in 0..2 {
        s.edit_command(r#"{"command":"navigateTableCell","direction":"next"}"#).unwrap();
    }
    run(&mut s, "table:split", json!({}));
    assert_eq!(tables(&s), 2);
    assert_eq!(cells(&s), 6, "every cell is kept");
    for format in FORMATS {
        assert_eq!(tables(&saved_and_reopened(&mut s, "split", format)), 2, "{format:?}");
    }
    s.undo().unwrap();
    assert_eq!(tables(&s), 1);
}

#[test]
fn a_table_inside_a_cell_is_created_and_saved() {
    let mut s = table_session(1, 1);
    run(&mut s, "table:nested-create", json!({"rows": 2, "columns": 2}));
    assert_eq!(tables(&s), 2);
    for format in FORMATS {
        assert_eq!(tables(&saved_and_reopened(&mut s, "nested", format)), 2, "{format:?}");
    }
}

#[test]
fn memos_and_bookmarks_survive_a_save_in_both_formats() {
    let mut s = blank();
    s.insert_text("메모 대상").unwrap();
    run(&mut s, "insert:bookmark", json!({"name": "책갈피1"}));
    s.edit_command(r#"{"command":"home","extendSelection":true}"#).unwrap();
    run(&mut s, "insert:comment", json!({"text": "메모 내용", "author": "작성자"}));
    for format in FORMATS {
        let mut reopened = saved_and_reopened(&mut s, "memo_bookmark", format);
        assert!(run(&mut reopened, "view:memo-list", json!({})).to_string().contains("메모 내용"), "{format:?}: memo");
        assert!(run(&mut reopened, "insert:bookmark-list", json!({})).to_string().contains("책갈피1"), "{format:?}: bookmark");
    }
}

#[test]
fn footnotes_and_endnotes_survive_a_save_in_both_formats() {
    let mut s = blank();
    s.insert_text("본문").unwrap();
    run(&mut s, "insert:footnote", json!({"text": "각주 내용"}));
    run(&mut s, "insert:endnote", json!({"text": "미주 내용"}));
    for format in FORMATS {
        let text = saved_and_reopened(&mut s, "notes", format).text();
        assert!(text.contains("각주 내용") && text.contains("미주 내용"), "{format:?}: {text:?}");
    }
}

#[test]
fn documents_with_structure_keep_their_text_and_pages_through_a_save_in_hwp_and_hwpx() {
    let upstream = |name: &str| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/hwp/upstream").join(name);
    let documents = [
        upstream("footnote-tbox-01.hwp"),
        upstream("endnote-01.hwp"),
        upstream("form-02.hwp"),
        upstream("hwpers_test4_complex_table.hwp"),
        upstream("calc-cell.hwp"),
        upstream("basic-table-01.hwpx"),
        upstream("ref_mixed.hwpx"),
        upstream("tbox-v-flow-01.hwpx"),
        upstream("header-footer-paper-frame.hwpx"),
        upstream("field-multipara-clickhere.hwpx"),
        fixture("sample.hwpx"),
    ];
    for path in documents {
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        for format in FORMATS {
            let mut s = open_path(&path);
            let (text, pages) = (s.text(), s.page_count());
            let reopened = saved_and_reopened(&mut s, &format!("rt_{name}"), format);
            assert_eq!(reopened.text(), text, "{name} as {format:?}: text");
            assert_eq!(reopened.page_count(), pages, "{name} as {format:?}: pages");
        }
    }
}

#[test]
fn saving_without_an_edit_leaves_the_session_unmodified_and_the_text_unchanged() {
    let mut s = open_path(&fixture("sample.hwpx"));
    let text = s.text();
    assert!(!s.modified());
    let path = scratch("no_edit", "same.hwpx");
    s.save(&path, Some(SaveFormat::Hwpx)).unwrap();
    assert!(!s.modified());
    assert_eq!(s.text(), text);
    assert_eq!(open_path(&path).text(), text);
}
