# Comic fixtures

The CBZ, CBT and CB7 fixtures the Rust tests use are generated in code
(`rust/comic-dyn/tests/support/mod.rs`), as are the RAR archives (written with
the `rars` crate) and the stored ACE archives.  Three archives made by real
tools are kept here because no permissive writer of their own exists.

| File | Origin | Licence |
|---|---|---|
| `testfile.rar3.cbr` | `build/testfile.rar3.cbr` of Stephan Sokolow's rar-test-files (https://github.com/ssokolow/rar-test-files), as shipped in the `rars` 0.13.4 test fixtures (`tests/fixtures/rar15_40/ppmd/ppmd_lz_repeat_rar3.cbr`).  A RAR 3 archive of a JPEG and a PNG. | CC0-1.0 |
| `ace1-license.ace` | `tests/ace/license1.ace` of the `unarc-rs` 0.8.1 crate (https://github.com/mkrueger/unarc-rs).  Made by WinACE (unregistered version) in ACE 1.0 (LZ77) mode; holds the text file `LICENSE`. | MIT OR Apache-2.0 (the crate's licence; the member is its licence text) |
| `ace2-license.ace` | `tests/ace/license2.ace` of the same crate; ACE 2.0 (blocked) mode. | MIT OR Apache-2.0 |

Neither ACE archive holds images, so they exercise the ACE decoder only; the
page-level ACE tests use stored archives built by the test helper.

## Generated samples for the Emacs tests

`sample.cbz`, `sample.cbt`, `sample.cb7`, `sample.cbr` and `sample.cba` hold the
standard test comic (five numbered pages, the third a double page, ComicInfo.xml
with `Manga` set to `YesAndRightToLeft`) in each container.  They are written by
`rust/comic-dyn/tests/fixtures.rs`:

```
COMIC_FIXTURE_DIR=$PWD/test/fixtures/comic cargo test --release \
  --manifest-path rust/comic-dyn/Cargo.toml --test fixtures -- --ignored
```
