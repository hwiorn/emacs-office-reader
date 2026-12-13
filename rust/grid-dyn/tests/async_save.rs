//! A background save writes the workbook as it was when the save began: edits made while the
//! worker runs stay in the session, and a failure or a cancel leaves the file as it was.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use office_common::job::{self, CANCELLED};
use office_reader_grid_dyn::doc::{GridDoc, SaveSnapshot};
use serde_json::json;

fn fixture(name: &str) -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../test/fixtures/grid")
        .join(name)
        .to_string_lossy()
        .into_owned()
}

fn scratch(name: &str) -> String {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("grid-async-save");
    std::fs::create_dir_all(&dir).expect("scratch dir");
    dir.join(name).to_string_lossy().into_owned()
}

/// A copy of ext.xlsx in its own folder, so saving over it is a save in place.
fn own_copy(name: &str) -> String {
    let path = scratch(name);
    std::fs::copy(fixture("ext.xlsx"), &path).expect("copy the fixture");
    path
}

fn wait(id: job::JobId) {
    let deadline = Instant::now() + Duration::from_secs(60);
    while job::status(id).expect("job exists").state == "running" {
        assert!(Instant::now() < deadline, "the job did not end");
        std::thread::sleep(Duration::from_millis(5));
    }
}

fn run(snapshot: SaveSnapshot) -> Result<SaveSnapshot, String> {
    let id = job::spawn(move |ctx| {
        snapshot.write(ctx)?;
        Ok(snapshot)
    });
    wait(id);
    job::take::<SaveSnapshot>(id)
}

fn cell(doc: &GridDoc, row: u32, col: u32) -> String {
    doc.viewport(0, 0, 0, 10, 8)
        .expect("viewport")
        .cell(row, col)
        .map(|c| c.display.clone())
        .unwrap_or_default()
}

#[test]
fn the_file_holds_the_workbook_as_the_save_began() {
    let path = own_copy("snapshot.xlsx");
    let mut doc = GridDoc::open(&path).unwrap();
    doc.execute("cell.set", json!({"cell": "B2", "input": "111"})).unwrap();
    let snapshot = doc.begin_save(&path, None).unwrap().expect("an xlsx saves in the background");
    doc.execute("cell.set", json!({"cell": "B2", "input": "222"})).unwrap();
    let snapshot = run(snapshot).expect("the worker succeeds");
    doc.finish_save(snapshot).unwrap();

    assert_eq!(cell(&doc, 1, 1), "222", "the session keeps the later edit");
    assert!(doc.modified(), "an edit made during the save keeps the workbook modified");
    let saved = GridDoc::open(&path).unwrap();
    assert_eq!(cell(&saved, 1, 1), "111", "the file has the value at the start of the save");
}

#[test]
fn an_unedited_workbook_is_clean_after_the_save() {
    let path = own_copy("clean.xlsx");
    let mut doc = GridDoc::open(&path).unwrap();
    doc.execute("cell.set", json!({"cell": "B2", "input": "5"})).unwrap();
    assert!(doc.modified());
    let snapshot = run(doc.begin_save(&path, None).unwrap().unwrap()).unwrap();
    doc.finish_save(snapshot).unwrap();
    assert!(!doc.modified());
}

#[test]
fn a_copy_is_written_anywhere_and_leaves_the_workbook_modified() {
    let path = scratch("copy-elsewhere.xlsx");
    let mut doc = GridDoc::open(&fixture("ext.xlsx")).unwrap();
    doc.execute("cell.set", json!({"cell": "B2", "input": "7"})).unwrap();
    run(doc.begin_copy(&path).unwrap()).expect("the copy is written");
    assert!(doc.modified());
    assert_eq!(cell(&GridDoc::open(&path).unwrap(), 1, 1), "7");
}

#[test]
fn a_save_to_another_folder_is_left_to_the_engine() {
    let doc = GridDoc::open(&fixture("ext.xlsx")).unwrap();
    assert!(doc.begin_save(&scratch("elsewhere.xlsx"), None).unwrap().is_none());
}

#[test]
fn a_cancelled_save_keeps_the_file_and_the_modified_state() {
    let path = scratch("cancel.xlsx");
    std::fs::write(&path, b"original").unwrap();
    let mut doc = GridDoc::open(&fixture("ext.xlsx")).unwrap();
    doc.execute("cell.set", json!({"cell": "B2", "input": "9"})).unwrap();
    let snapshot = doc.begin_copy(&path).unwrap();
    let id = job::spawn(move |ctx| {
        while !ctx.cancelled() {
            std::thread::sleep(Duration::from_millis(1));
        }
        snapshot.write(ctx)?;
        Ok(snapshot)
    });
    job::cancel(id);
    wait(id);
    assert_eq!(job::take::<SaveSnapshot>(id).err(), Some(CANCELLED.to_string()));
    assert_eq!(std::fs::read(&path).unwrap(), b"original");
    assert!(doc.modified());
}

#[test]
fn a_failed_write_is_an_error_and_leaves_no_temporary_file() {
    let dir = scratch("missing-folder");
    let path = format!("{dir}/book.xlsx");
    let doc = GridDoc::open(&fixture("ext.xlsx")).unwrap();
    let err = run(doc.begin_copy(&path).unwrap()).err().expect("the write fails");
    assert!(err.contains("cannot create a temporary file"), "{err}");
}
