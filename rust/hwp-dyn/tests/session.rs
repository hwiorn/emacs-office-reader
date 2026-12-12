//! Session behaviour against real fixtures: view, edit, unified undo, save.

use std::path::PathBuf;

use office_reader_hwp_dyn::session::{HwpSession, OpenError, SaveFormat};

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/hwp").join(name)
}

fn open(name: &str) -> HwpSession {
    HwpSession::open(&fixture(name), None).unwrap_or_else(|e| panic!("open {name}: {e}"))
}

fn temp_path(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("office-reader-hwp-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    dir.join(name)
}

#[test]
fn opens_and_renders_a_png_page() {
    let s = open("sample.hwpx");
    assert!(s.page_count() >= 1);
    let (w, h) = s.page_size(0).unwrap();
    assert!(w > 100.0 && h > 100.0, "page size {w}x{h}");
    let page = s.render_page(0, 1.0, 0, false).unwrap();
    match page.kind {
        "png" => assert!(office_common::image::is_png(&page.bytes)),
        "svg" => assert!(String::from_utf8_lossy(&page.bytes).contains("<svg")),
        other => panic!("unexpected kind {other}"),
    }
    let rotated = s.render_page(0, 0.5, 90, true).unwrap();
    if rotated.kind == "png" {
        let img = office_common::image::decode_png(&rotated.bytes).unwrap();
        assert!(img.width > img.height, "a portrait page rotated 90 degrees is landscape");
    }
    assert!(s.render_page(99, 1.0, 0, false).is_err());
}

#[test]
fn extracts_text_html_outline_and_search() {
    let s = open("sample.hwpx");
    assert!(s.text().contains("대한민국"));
    assert!(s.document_html().unwrap().contains("Emacs HWP Reader"));
    let outline = s.outline().unwrap();
    assert!(outline.iter().any(|e| e.title.contains("제1장")), "{outline:?}");
    let hits = s.search("대한민국", false, 10);
    assert_eq!(hits[0].page, 0);
    assert!(s.info().contains('{'));
}

#[test]
fn missing_file_is_an_io_error() {
    match HwpSession::open(&fixture("missing.hwp"), None) {
        Err(OpenError::Other(msg)) => assert!(msg.contains("missing.hwp")),
        Err(OpenError::PasswordRequired(msg)) => panic!("not a password error: {msg}"),
        Ok(_) => panic!("missing file must fail"),
    }
}

#[test]
fn insert_korean_text_then_undo_and_redo() {
    let mut s = open("blank2010.hwp");
    assert!(!s.modified());
    let out = s.insert_text("한글 편집").unwrap();
    assert!(out.changed);
    assert!(out.changed_pages.contains(&0));
    assert!(s.text().contains("한글 편집"));
    assert!(s.modified());
    assert!(s.can_undo());

    s.undo().unwrap();
    assert!(!s.text().contains("한글"));
    assert!(!s.modified(), "undo back to the saved state clears modified");
    assert!(s.can_redo());

    s.redo().unwrap();
    assert!(s.text().contains("한글 편집"));
    assert!(s.modified());
}

#[test]
fn consecutive_typing_is_one_undo_step_split_at_spaces() {
    let mut s = open("blank2010.hwp");
    for piece in ["한", "글", " ", "편", "집"] {
        s.insert_text(piece).unwrap();
    }
    assert!(s.text().contains("한글 편집"));
    let history = s.undo_history();
    assert_eq!(history.len(), 2, "{history:?}");
    s.undo().unwrap();
    assert!(s.text().contains("한글 ") && !s.text().contains("편집"));
    s.undo().unwrap();
    assert!(!s.text().contains("한글"));
}

#[test]
fn caret_move_breaks_typing_group() {
    let mut s = open("blank2010.hwp");
    s.insert_text("ab").unwrap();
    s.edit_command(r#"{"command":"moveLeft"}"#).unwrap();
    s.insert_text("c").unwrap();
    assert_eq!(s.undo_history().len(), 2);
}

#[test]
fn caret_hit_test_and_selection_rects() {
    let mut s = open("sample.hwpx");
    let (w, h) = s.page_size(0).unwrap();
    let state = s.hit_test(0, w * 0.3, h * 0.15, false).unwrap();
    assert!(state.caret.is_some());
    s.edit_command(r#"{"command":"moveRight","extendSelection":true}"#).unwrap();
    let rects = s.selection_rects().unwrap();
    assert!(!rects.is_empty());
    let caret = s.caret_rect().unwrap().expect("caret");
    assert_eq!(caret.page, 0);
}

#[test]
fn adapter_motions_move_the_caret() {
    let mut s = open("sample.hwpx");
    let (w, h) = s.page_size(0).unwrap();
    s.hit_test(0, w * 0.3, h * 0.15, false).unwrap();
    let start = s.selection().focus.clone();
    s.edit_command(r#"{"command":"lineEnd"}"#).unwrap();
    let end = s.selection().focus.clone();
    assert!(end.scalar_offset > start.scalar_offset);
    s.edit_command(r#"{"command":"lineStart"}"#).unwrap();
    assert!(s.selection().focus.scalar_offset < end.scalar_offset);
    s.edit_command(r#"{"command":"wordForward"}"#).unwrap();
    s.edit_command(r#"{"command":"wordBackward"}"#).unwrap();
    s.edit_command(r#"{"command":"documentEnd"}"#).unwrap();
    s.edit_command(r#"{"command":"documentStart"}"#).unwrap();
    assert_eq!(s.selection().focus.paragraph, 0);
    assert!(s.edit_command(r#"{"command":"flyAway"}"#).is_err());
}

#[test]
fn execute_bold_toggles_on_a_selection() {
    let mut s = open("blank2010.hwp");
    s.insert_text("굵게").unwrap();
    s.edit_command(r#"{"command":"home","extendSelection":true}"#).unwrap();
    let out = s.execute("format:bold", "").unwrap();
    assert!(out.changed);
    assert_eq!(s.undo_history()[0], "Bold");
}

#[test]
fn an_id_outside_the_catalog_is_a_clear_error() {
    let mut s = open("blank2010.hwp");
    let err = s.execute("view:no-such-thing", "").unwrap_err();
    assert!(err.contains("view:no-such-thing") && err.contains("not an engine command"), "{err}");
    assert!(HwpSession::supported_commands().contains(&"format:bold"));
}

#[test]
fn table_row_insert_is_undoable_through_snapshot_epochs() {
    let mut s = open("blank2010.hwp");
    s.insert_text("표 앞").unwrap();
    s.edit_command(r#"{"command":"end"}"#).unwrap();
    s.edit_command(r#"{"command":"splitParagraph"}"#).unwrap();
    s.execute("table:create", r#"{"rows":2,"columns":2}"#).unwrap();
    assert_eq!(s.table_rows_at_caret(), Some(2));
    let out = s.execute("table:insert-row-below", "").unwrap();
    assert!(out.changed);
    assert_eq!(s.table_rows_at_caret(), Some(3));

    s.undo().unwrap();
    assert_eq!(s.table_rows_at_caret(), Some(2));
    s.redo().unwrap();
    assert_eq!(s.table_rows_at_caret(), Some(3));
    s.undo().unwrap();
    s.undo().unwrap();
    assert_eq!(s.table_rows_at_caret(), None, "table creation undone");
    s.undo().unwrap();
    s.undo().unwrap();
    assert!(!s.text().contains("표 앞"));
    assert!(!s.modified());
}

#[test]
fn save_round_trip_in_both_formats_and_modified_flag() {
    for format in [SaveFormat::Hwp, SaveFormat::Hwpx] {
        let mut s = open("sample.hwpx");
        s.insert_text("저장 확인").unwrap();
        let path = temp_path(&format!("saved.{}", format.extension()));
        s.save(&path, Some(format)).unwrap();
        assert!(!s.modified(), "saving clears modified");
        s.undo().unwrap();
        assert!(s.modified(), "undo past the saved state sets modified");
        s.redo().unwrap();
        assert!(!s.modified(), "redo back to the saved state clears modified");

        let reopened = HwpSession::open(&path, None).unwrap();
        assert!(reopened.text().contains("저장 확인"));
    }
}

fn table_session(rows: u64, columns: u64) -> HwpSession {
    let mut s = open("blank2010.hwp");
    s.insert_text("표 앞").unwrap();
    s.edit_command(r#"{"command":"end"}"#).unwrap();
    s.edit_command(r#"{"command":"splitParagraph"}"#).unwrap();
    s.execute("table:create", &format!(r#"{{"rows":{rows},"columns":{columns}}}"#)).unwrap();
    s
}

#[test]
fn tab_in_the_last_cell_appends_a_row() {
    let mut s = table_session(2, 2);
    for _ in 0..3 {
        s.edit_command(r#"{"command":"navigateTableCell","direction":"next"}"#).unwrap();
    }
    assert_eq!(s.table_rows_at_caret(), Some(2));
    let out = s.edit_command(r#"{"command":"navigateTableCell","direction":"next"}"#).unwrap();
    assert!(out.changed);
    assert_eq!(s.table_rows_at_caret(), Some(3));
    let focus = s.selection().focus;
    assert_eq!(focus.cell_path.last().unwrap().cell, 4, "caret is in the first cell of the new row");
    assert_eq!(s.undo_history()[0], "Insert Row Below");
    s.undo().unwrap();
    assert_eq!(s.table_rows_at_caret(), Some(2));
}

#[test]
fn f5_shift_arrows_grow_a_cell_block_that_merge_acts_on() {
    let mut s = table_session(3, 3);
    s.edit_command(r#"{"command":"selectAll"}"#).unwrap();
    assert!(!s.selection_rects().unwrap().is_empty(), "the block is highlighted");
    s.edit_command(r#"{"command":"moveRight","extendSelection":true}"#).unwrap();
    s.edit_command(r#"{"command":"moveDown","extendSelection":true}"#).unwrap();
    let out = s.execute("table:cell-merge", "").unwrap();
    assert!(out.changed);
    assert_eq!(s.undo_history()[0], "Merge Cells");
    let html = s.document_html().unwrap();
    assert!(html.contains("colspan=\"2\"") && html.contains("rowspan=\"2\""), "{html}");
    s.undo().unwrap();
    assert!(!s.document_html().unwrap().contains("colspan=\"2\""));
}

#[test]
fn merge_without_a_block_is_refused_and_split_restores_cells() {
    let mut s = table_session(2, 2);
    let err = s.execute("table:cell-merge", "").unwrap_err();
    assert!(err.contains("select two or more cells"), "{err}");
    s.execute("table:cell-split", r#"{"rows":1,"columns":2}"#).unwrap();
    assert!(s.document_html().unwrap().contains("colspan"), "the split widened the other cells");
}

#[test]
fn insert_row_col_dialog_adds_several() {
    let mut s = table_session(2, 2);
    s.execute("table:insert-row-col", r#"{"kind":"row","after":true,"count":2}"#).unwrap();
    assert_eq!(s.table_rows_at_caret(), Some(4));
    s.execute("table:delete-row-col", r#"{"kind":"row"}"#).unwrap();
    assert_eq!(s.table_rows_at_caret(), Some(3));
}
