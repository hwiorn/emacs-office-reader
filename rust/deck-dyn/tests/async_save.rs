//! A background save writes the presentation as it was when the save began; edits made while
//! the worker runs stay in the session, and a cancelled or failed write keeps the file.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use office_common::job::{self, CANCELLED};
use office_reader_deck_dyn::deck::{Deck, SaveSnapshot};

fn scratch(name: &str) -> String {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("deck-async-save");
    std::fs::create_dir_all(&dir).expect("tmp dir");
    dir.join(name).to_string_lossy().into_owned()
}

fn own_copy(name: &str) -> String {
    let path = scratch(name);
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/deck/sample.pptx");
    std::fs::copy(source, &path).expect("copy the fixture");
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

fn duplicate(deck: &mut Deck) {
    deck.execute("slide.duplicate", r#"{"index":0}"#).expect("duplicate a slide");
}

#[test]
fn the_file_holds_the_slides_as_the_save_began() {
    let path = own_copy("snapshot.pptx");
    let mut deck = Deck::open(&path).unwrap();
    let count = deck.slide_count().unwrap();
    duplicate(&mut deck);
    let snapshot = deck.begin_save(&path).unwrap().expect("a pptx saves in the background");
    duplicate(&mut deck);
    deck.finish_save(run(snapshot).expect("the worker succeeds")).unwrap();

    assert_eq!(deck.slide_count().unwrap(), count + 2, "the session keeps the later edit");
    assert!(deck.modified_p().unwrap(), "an edit made during the save keeps the deck modified");
    assert_eq!(Deck::open(&path).unwrap().slide_count().unwrap(), count + 1);
}

#[test]
fn an_unedited_deck_is_clean_after_the_save() {
    let path = own_copy("clean.pptx");
    let mut deck = Deck::open(&path).unwrap();
    duplicate(&mut deck);
    assert!(deck.modified_p().unwrap());
    let snapshot = deck.begin_save(&path).unwrap().unwrap();
    deck.finish_save(run(snapshot).unwrap()).unwrap();
    assert!(!deck.modified_p().unwrap());
}

#[test]
fn a_format_the_engine_must_write_itself_is_not_taken() {
    let deck = Deck::open(&own_copy("other.pptx")).unwrap();
    assert!(deck.begin_save(&scratch("other.pdf")).unwrap().is_none());
}

#[test]
fn a_cancelled_save_keeps_the_file_and_the_modified_state() {
    let path = own_copy("cancel.pptx");
    let original = std::fs::read(&path).unwrap();
    let mut deck = Deck::open(&path).unwrap();
    duplicate(&mut deck);
    let snapshot = deck.begin_save(&path).unwrap().unwrap();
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
    assert!(deck.modified_p().unwrap());
}

#[test]
fn a_failed_write_is_an_error() {
    let mut deck = Deck::open(&own_copy("fail.pptx")).unwrap();
    duplicate(&mut deck);
    let path = scratch("no-such-folder/fail.pptx");
    let snapshot = deck.begin_save(&path).unwrap().unwrap();
    let err = run(snapshot).err().expect("the write fails");
    assert!(err.contains("cannot create a temporary file"), "{err}");
}
