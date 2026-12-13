//! Writes the Emacs test fixtures (`test/fixtures/comic/sample.*`): the standard
//! comic in every container.  Run on demand:
//! `COMIC_FIXTURE_DIR=test/fixtures/comic cargo test --release --test fixtures -- --ignored`

mod support;

use std::path::PathBuf;
use support::*;

#[test]
#[ignore = "writes files into COMIC_FIXTURE_DIR"]
fn write_sample_comics() {
    let dir = PathBuf::from(std::env::var("COMIC_FIXTURE_DIR").expect("COMIC_FIXTURE_DIR"));
    let entries = standard_entries();
    write_zip(&dir.join("sample.cbz"), &entries);
    write_tar(&dir.join("sample.cbt"), &entries);
    write_7z(&dir.join("sample.cb7"), &entries, true);
    write_rar(&dir.join("sample.cbr"), &entries, rars::ArchiveVersion::Rar50, false, None);
    write_ace(&dir.join("sample.cba"), &entries);
}
