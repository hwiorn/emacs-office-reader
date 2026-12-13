//! A background save writes the document as it was when the save began; edits made while the
//! worker runs stay in the session, and a cancelled or failed write keeps the file.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use office_common::job::{self, CANCELLED};
use office_reader_word_dyn::word::{SaveSnapshot, WordDoc};
use serde_json::json;

fn scratch(name: &str) -> PathBuf {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("word-async-save");
    std::fs::create_dir_all(&dir).expect("tmp dir");
    dir.join(name)
}

fn blank(name: &str) -> (PathBuf, WordDoc) {
    let path = scratch(name);
    wordcraft_engine::io::save_path(&path, &wordcraft_doc::Document::new()).expect("save blank");
    let doc = WordDoc::open(&path).expect("open blank");
    (path, doc)
}

fn type_text(doc: &mut WordDoc, text: &str) {
    doc.execute("text.insert", &json!({ "text": text })).expect("insert");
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

#[test]
fn the_file_holds_the_text_as_the_save_began() {
    let (path, mut doc) = blank("snapshot.docx");
    type_text(&mut doc, "before ");
    let snapshot = doc.begin_save(&path).unwrap().expect("a docx saves in the background");
    type_text(&mut doc, "after");
    doc.finish_save(run(snapshot).expect("the worker succeeds"));

    assert!(doc.text().contains("before after"), "the session keeps the later edit");
    assert!(doc.modified(), "an edit made during the save keeps the document modified");
    let saved = WordDoc::open(&path).unwrap().text();
    assert!(saved.contains("before"), "{saved}");
    assert!(!saved.contains("after"), "{saved}");
}

#[test]
fn an_unedited_document_is_clean_after_the_save() {
    let (path, mut doc) = blank("clean.docx");
    type_text(&mut doc, "text");
    assert!(doc.modified());
    let snapshot = doc.begin_save(&path).unwrap().unwrap();
    doc.finish_save(run(snapshot).unwrap());
    assert!(!doc.modified());
}

#[test]
fn a_format_the_engine_must_write_itself_is_not_taken() {
    let (_, mut doc) = blank("other.docx");
    assert!(doc.begin_save(&scratch("other.pdf")).unwrap().is_none());
}

#[test]
fn a_cancelled_save_keeps_the_file_and_the_modified_state() {
    let (path, mut doc) = blank("cancel.docx");
    type_text(&mut doc, "unsaved");
    let original = std::fs::read(&path).unwrap();
    let snapshot = doc.begin_save(&path).unwrap().unwrap();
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
    assert_eq!(std::fs::read(&path).unwrap(), original);
    assert!(doc.modified());
}

#[test]
fn a_failed_write_is_an_error_and_leaves_the_document_modified() {
    let (_, mut doc) = blank("fail.docx");
    type_text(&mut doc, "unsaved");
    let path = scratch("no-such-folder").join("fail.docx");
    let snapshot = doc.begin_save(&path).unwrap().unwrap();
    let err = run(snapshot).err().expect("the write fails");
    assert!(err.contains("cannot create a temporary file"), "{err}");
    assert!(doc.modified());
}
