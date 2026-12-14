# emacs-office-reader 0.1.0 — As-built record (2026-12-12)

Spec: `docs/specs/2026-12-11-office-reader-design.md`. Plan:
`docs/plans/2026-12-12-office-reader-implementation.md`.

## What was built

| Format | Rust module (defuns) | Elisp | Engine pin |
|---|---|---|---|
| HWP/HWPX | `rust/hwp-dyn` (28) | `office-reader-hwp.el` | rhwp 0.9.2 (crates.io) |
| PDF | `rust/pdf-dyn` (27) | `office-reader-pdf.el` | fork hwiorn/pdfcraft `office-reader` @ fd66a6e |
| EPUB | `rust/epub-dyn` (20) | `office-reader-epub.el` | rbook 0.7.13 + own CFI/zip save |
| XLSX/CSV | `rust/grid-dyn` (18) | `office-reader-grid.el`, `-grid-render.el` | storytold/gridcraft 2acbe10 |
| PPTX | `rust/deck-dyn` (28) | `office-reader-deck.el` | storytold/deckcraft 463487f |
| DOCX | `rust/word-dyn` (24) | `office-reader-word.el` | storytold/wordcraft 56d7f3a |

Shared: `rust/office-common` (panic containment, PNG, UTF-8 offsets, JSON,
session), `lisp/office-reader.el` (registry, module discovery/download/build),
`office-reader-core.el` (paged viewer, edit SVG overlay incl. IME preedit,
undo routing, saving), `office-reader-commands.el` (keymaps, menus, tool strip,
context menus, palette, transient, Embark, Evil — all generated from
`command-map/*.eld`), `office-reader-command-map*.el` (validator, review docs).

## Architecture decisions as built

- One dynamic module per format, loaded lazily (spec round 7); each
  `rust/<fmt>-dyn` is a standalone Cargo project because engines need
  different `[patch.crates-io]` sets.
- Command maps are the single source of every surface; the validator enforces
  full engine coverage, per-keymap (view/edit) and per-layer clash freedom,
  format-only layers (`:hancom` hwp, `:show` deck), reserved keys.
- Saving: the engine writes the real file (`file-truename`) at the path it
  opened (keeps PDF incremental updates and symlinks); the original is copied
  beside it first and restored if the engine fails; permissions are restored
  after engines that replace the file (chmod errors demoted); the save format
  comes from the visited name; backups copy, never rename.
- CUA Ctrl+X/Ctrl+C bind as `menu-item` filters active only with a selection,
  so the Emacs `C-x`/`C-c` prefixes survive.
- PDF Korean: fork patches (CID collection UCS2 decoding, CFF charset glyph
  check, installed-font policy bypass, line-mode font_resource, renderer
  Korean faces) plus save-time subsetting of fonts the editing path embedded.

## Rejected hypotheses / dead ends

- Single combined module: ~200 MB, 25+ min builds (measured sizes 23–74 MB per
  engine unstripped) — replaced by per-format modules.
- Linux CI with setup-emacs: module failed to load (`libstdc++.so.6` not
  found) — CI and release use Ubuntu's Emacs 29.3 (also the minimum).
- Embedding full installed Korean fonts in PDF edits: 13.9 KB file became
  4.5 MB (macOS) / 14 MiB (Linux) and hung CI at Emacs' large-file prompt —
  fixed by subsetting (4,521,524 -> 15,142 bytes).

## Verification evidence

- Command maps: `make test-command-map` 47/47.
- Lisp + modules: `OFFICE_READER_REQUIRE_MODULES="hwp grid deck epub word" make
  test-elisp` 120/120 locally (pdf loaded from the local build).
- Rust: per-module cargo tests green locally and in CI (office-common 23,
  hwp 12, pdf 8+5, word 13, deck 11, grid 4+12, epub 27+9; pdfcraft fork edit
  728, fonts 169).
- CI run 48852625442 (commit 2ada82c): all 15 jobs green on macos-15 arm64
  and ubuntu-latest x86_64, each building the module, running its Rust tests
  and loading it in batch Emacs for the ERT suite.
- Mutation checks: each fix in eac48cf reverted fails its test; deck pointer
  mapping, EPUB raw copy/CFI, word undo, grid SVG text likewise.
- Release-asset check script loads each downloaded module from an isolated
  directory, opens a fixture, edits HWP/DOCX, saves and reopens to confirm the
  edit survives (see the release section of the final report).

## Release v0.1.0

- https://github.com/hwiorn/emacs-office-reader/releases/tag/v0.1.0 (tag on
  2ada82c; Release run 48855989134). 12 modules (6 formats x macOS aarch64 /
  Linux x86_64) + SHA256SUMS. Each module was stripped and passed its ERT
  suite in the release job before upload. The first run's epub/linux job
  failed in `apt-get update` (403 from the runner's packages.microsoft.com
  repo); rerun passed, and 053a73e removes that repo before `apt-get update`.
- Download check on macOS: `office-reader-download-module` fetched all six
  macOS modules into an empty directory; `shasum -a 256 -c` against SHA256SUMS:
  6/6 OK. With only that directory reachable, each module loaded, opened its
  fixture (HWPX, PDF, DOCX, XLSX, PPTX, EPUB), and HWPX/DOCX edits survived save
  and reopen. Full ERT with the downloaded modules: 120/120, 0 skipped.
- Later commits (eac48cf..794e5e1) change only Emacs Lisp; release modules
  are unaffected.

## Review record

- Command-map tooling: REQUEST CHANGES (R1-R4, O1-O10) -> fixed in 5c056c1.
- Completion review: REQUEST CHANGES (failed save deleted the original; CUA
  shadowed C-x/C-c; cached key tables) -> eac48cf.
- Re-review of eac48cf: REQUEST CHANGES (temp-file rename broke PDF
  incremental saves and symlinks; grid CUA copy unwired) -> 286e6c9.
- Re-review of 286e6c9: REQUEST CHANGES (HWP 0600 became 0644; link to an
  extensionless target refused) -> 0e39a8b.
- Final review of 0e39a8b: APPROVED (CEO/EM/RM approved); its two optional
  items fixed in 794e5e1. `omnia_task_review list` has no job for this
  workspace, so the verdict is recorded here.

## 0.2.0 (after v0.1.0)

Requests after the first release, all merged to `main` with tests.

| Area | What was built | Record |
|---|---|---|
| PDF in every script | Edits pick an installed font per script and style (Korean, Japanese, Chinese, Arabic, Hebrew, Thai, Devanagari, Cyrillic, Greek, Vietnamese); pdfcraft fork joins lines split at accented letters and reads Arabic presentation forms; Thonburi-like AAT-only Thai faces are skipped | `rust/pdf-dyn/src/fonts.rs`, `test/office-reader-pdf-test.el` (every-script edit test) |
| Symbols split from libraries | Release builds keep line tables, split `.dSYM` / `.debug` as separate assets with matching UUID / build id; `office-reader-download-module` fetches only the library and checks SHA256SUMS; `office-reader-download-symbols` for crash analysis | `tools/release-module.sh`, README "Prebuilt modules" |
| Gap audit | 26 gaps + D1–D11 verification defects closed (commands that only errored, missing parameter prompts, dropped dialogs, Evil, context menus, panes, dark views, places, bookmarks) | `docs/plans/2026-12-12-gap-audit.md` |
| Engine parity | Per-engine reviews against the upstream apps; features added per format (PDF panels and organizer, HWP stories/master pages/memos, Word panes and objects, grid formula bar/panes/outline, deck presenter/sorter/masters) | gap audit "Engine parity review" |
| Properties panes | `C-c C-e` in every format; language in the mode line | `lisp/office-reader-props.el` and per-format files |
| Annotations | Native (in the document) and external sidecars (org/tsv/el, org-noter) located by page/rect, sheet/range, slide/rect or EPUB CFI | `docs/specs/2026-12-12-annotations-design.md` |
| Save formats | Every engine-writable format registered and round-trip verified; ODS and ODP writers in this project (`rust/odf-writer`); CSV/TSV import wizard and export; printing through lpr.el | `docs/save-formats.md` |
| Org export | All engine-writable targets plus ODS/ODP; fine-grained keywords, headline properties, `#+ATTR_*`; ox-odt syntax honoured or refused by name | `docs/specs/2026-12-12-org-export-design.md` |
| Org templates | `{{…}}` placeholders, repeats, conditions, images; mail merge; batch, make rules, auto-mode, Babel | `docs/specs/2026-12-12-org-template-design.md` |
| Upstream tests | Applicable upstream cases ported to run through our adapters (pdfcraft, rbook, reed-pro, wordcraft, rhwp, gridcraft, deckcraft) | `docs/plans/2026-12-12-upstream-test-port*.md` |

Not done, by decision: binary DOC/XLS/PPT writing (no engine writer and no
LibreOffice dependency, per the user).

### Defects found while verifying (fixed, each with a test)

- `office-reader-saveplace-mode` broke `find-file` after a restart (records in
  `save-place-alist` that Emacs reads as file names); places moved to
  `office-reader-places-file`.
- A window's page number leaked into the next document shown in it.
- Copying page text failed in every format (backend called from a temp buffer).
- Read-only PDFs could be changed by tools that edit; the engine now takes the
  change back and refuses.
- Password-protected PDFs had no text layer; EPUB TOC targets with a query,
  percent-escaped names and empty spines; 0-byte `.docx` refused; date cells
  edited as serial numbers; `.hml` saved as HWPX under its own name.
- On Emacs 30 (bug#70541) quail composed without drawing the preedit.
- Test isolation: a sweep left a transient prefix active; a prompt nobody
  answered hung the suite (stdin is now closed); tests called modules without
  checking them, which CI (one module per job) exposed.

### Verification

- `make test-command-map` 50/50; `make test-elisp` with all six modules
  975 ERT tests, 0 unexpected (9 skipped: GUI colour, Embark); the same suite
  with no module and with each module alone, 0 unexpected.
- Executability sweep: every visible engine row of every format runs
  (refusals by the engine on sample values are counted, not failures).
- CI on macOS 15 and Ubuntu with spelling dictionaries and script fonts
  required.

## Automation interfaces (2026-12-13)

Design: `docs/specs/2026-12-13-automation-design.md`.  Three layers over one
operations table, so a new format needs no change in any of them.

- `lisp/office-reader-api.el`: headless handles (`office-reader-api-open`
  ... `-close`), per-format descriptors (`office-reader-api-register-format`)
  and generic `office-reader-api-query` kinds (`office-reader-api-define-query`).
  Errors are `office-reader-api-error` with a code and structured data.
- `lisp/office-reader-ops.el`: the operations (name, JSON Schema, handler)
  that the CLI and the MCP server both call.
- `lisp/office-reader-cli.el` + `tools/office-reader`: the command line.
- `lisp/office-reader-mcp.el`: MCP over stdio (protocol 2025-06-18, falls back
  to 2025-03-26 and 2024-11-05), tools and resources, optional bridge to a
  running Emacs.

Defects found while verifying (all fixed):
- Case-sensitive search returned case-insensitive hits for engines that ignore
  the flag; the API filters again.
- Undo/redo with nothing to step reached the engine and silently succeeded;
  the API checks `:canUndo`/`:canRedo` first.
- Emacs demotes a failing major mode (encrypted PDF) to a message, so `open`
  returned a handle without a document; the mode is re-run to get the error.
- A JSON text with non-ASCII characters came back as unibyte and could not be
  embedded in the MCP response; results are decoded before embedding and an
  unencodable response is answered with -32603.
- A read-only handle ran `cell.set` before refusing; the change is now taken
  back and reported as `read-only`.

Verification: `test/office-reader-api-test.el` (40), `-cli-test.el` (20),
`-mcp-test.el` (19); whole `make test-elisp` with all six modules:
1111 run, 0 unexpected, 9 skipped; `make test-command-map`: 50.  A real run of
`tools/office-reader mcp` (open, edit, save, close, reopen) on a DOCX and an
XLSX changed and kept the text in both.  After merging main (comic, KEPUB,
dired, image): 41 API tests with the comic test.

Limits: comic books (merged before this was finished) work through the generic
path (info, render, commands, save formats; no text, search or outline because
the format has none); photo and vector use the default API descriptor (with
API test coverage).  A new format
registers with `office-reader-api-register-format` (unit, render, text range
rules) and `office-reader-api-define-query`; nothing else changes.  EPUB cannot
render images and has no engine commands.  `render` of a grid sheet goes
through the PDF module.

## Readers, image engines, input and jobs (2026-12-13)

Ten modules in all: hwp, pdf, epub, grid, deck, word, comic, photo, vector,
djvu.

| Area | What was built | Record |
|---|---|---|
| EPUB (Foliate parity) | Contents, annotations and bookmarks sidebars; whole-book search with context; copy with citation; underline, squiggly and strikethrough styles with Markdown/Org export; columns, max width, justify, hyphenation, custom theme, full screen; location and time left; image viewer | `command-map/epub.eld`, `test/office-reader-epub-views-*-test.el` |
| KEPUB and DRM | `.kepub.epub` / `.kepub` open with koboSpan kept on save; ADEPT, Kobo, FairPlay, LCP and encrypted resources refused by name, never decrypted | `rust/epub-dyn/src/drm.rs` |
| Kindle, FB2, AZW4 | MOBI/PRC/AZW/AZW3 through boko (TOC rebuilt as a tree, dead anchors relinked), FB2/FB2.zip through our converter, all read-only with Save As EPUB; KFX/KPF/AZW8/Topaz/encrypted MOBI refused by name; AZW4 opens its embedded PDF in the PDF mode | `rust/epub-dyn/src/convert/`, `test/fixtures/{mobi,azw3,fb2,kepub,azw4}/SOURCES.md` |
| Comic books | `comic-dyn`: CBZ/CBT/CB7/CBR/CBA (pure Rust readers, `unrar` avoided for its licence); YACReader keys; spreads and manga, webtoon scroll, magnifier, neighbours, bookmarks; editing pages and ComicInfo, saved in place for CBZ/CBT/CB7 and through Save As for CBR/CBA | `rust/comic-dyn`, `test/office-reader-comic-test.el` |
| DjVu | `djvu-dyn` on djvu-rs: pages, text layer search/select, outline, thumbnails, PNG/text export; view only | `rust/djvu-dyn` |
| Raster images | `photo-dyn` on photocraft: PSD/PSB/PCRAFT/ORA/layered TIFF editable, XCF/KRA/PDN/SVG/Affinity/RAW read-only; layers, properties, histogram panes; Photoshop keys; `office-reader-photo-process-image` for comic and image-mode pixel edits | `rust/photo-dyn`, `command-map/photo.eld` |
| Vector art | `vector-dyn` on vectorcraft (Rust 1.100 pinned for this crate only): AI/EPS/CDR/CMX/DXF/EMF/WMF/.vectorcraft; engine pointer API for tools; layers pane; Save As SVG/SVGZ/AI/EPS/DXF, export PDF/PNG/JPEG/WebP/EMF/WMF; stripped module 118 MiB | `rust/vector-dyn`, `command-map/vector.eld` |
| Dired and previews | Reusable `office-reader-preview-file`; image-dired thumbnails for every format; dired preview window, info line, columns, batch convert/print/export/merge/search; image-mode extras; display buffer acts on the original document and turns its pages | `docs/specs/2026-12-13-dired-integration-design.md` |
| Touch and gestures | Tap zones (reversed for manga and RTL books), swipe, pinch, double tap, long press in every viewer; opt-in `office-reader-touch-mode` with large controls; keyboard-free flows tested with mouse/touch events only; every visible command reachable by mouse | `docs/specs/2026-12-13-gesture-design.md`, `docs/specs/2026-12-13-touch-design.md` |
| Non-blocking jobs | Word/Excel/CSV/PPT saves on a worker thread from a snapshot (atomic replace, queued per file, cancel, progress in the mode line); exports, print, import wizard, Org export, template merge and dired batches in a child Emacs; batch, CLI and API stay synchronous | `docs/specs/2026-12-13-async-jobs-design.md` |

Measured freeze before → after: Excel 60k-row save 2277 ms → 1 ms;
Word → PDF export 2746 ms → 4 ms; HWPX → PDF 33.2 s → 49 ms; CSV import
60k × 6 41 s → none in the main Emacs.

Defects found while verifying (fixed, each with a test): boko's MOBI table of
contents came out flat (243 entries) and its AZW3 output pointed 55 links at
anchors that do not exist; the image-dired display buffer acted on the cached
PNG instead of the document; a dired navigation key shadowed the CUA `C-c`
copy key; a refused save left the buffer modified and visiting the wrong file;
CI tests read transient suffixes in the Emacs 31 layout only and relied on
another test loading the comic mode.

## Known limits

- Batch tests cannot drive a real GUI window: page-editing overlay, IME
  preedit and the touch and gesture paths were verified by rendering SVG/PNG
  output and by event replay, not by a human; nothing was run on a real
  touchscreen, GTK or Android.
- Prebuilt modules: macOS aarch64 and Linux x86_64 only.
- `epubcheck` integration was verified with a stand-in script (not installed).
- HWP, PDF, EPUB, Comic, Photo and Vector saves stay synchronous: their engines
  cannot hand over a snapshot (66 ms and 321 ms for large HWP/EPUB files).
- Read-only containers: CBR/CBA, MOBI/AZW3/FB2 (Save As EPUB), CDR/CMX/EMF/WMF;
  DWG and KFX are refused.  AZW4 and KFX/Topaz detection were checked on
  synthetic files only (no free real samples).
- The CSV import wizard reads a hex string such as `1e5…` as a number and
  fails with "JSON does not allow Inf or NaN".
- Kobo device position sync is deferred.

## Review record (v0.2.0, non-audio)

- **Round 1 (`ffeede6`, parallel 3-lens GStack)**: CEO APPROVED (6 non-blocking),
  EM REQUEST CHANGES (3 blocking), RM REQUEST CHANGES (3 blocking).
- **Fixes (`4e4ddbe`)**: remote ops `:false` error propagation, async job
  callback error reporting, MCP `:null` argument parsing and handler
  normalisation, `office-reader-jobs-excluded-variables` denylist for
  `office-reader-github-token`, deferred `set-visited-file-name` in async
  `office-reader-write-file` (plus sync-fallback target fix), release workflow
  gating on `command-map` + `office-common` + `odf-writer` + per-module
  `cargo test`, `atomic.rs` demoted `chmod` error, `drm.rs` fail-closed
  `encryption.xml`, and README/spec/as-built drift fixes.
- **Verification**: `make test-command-map` 57/57, modified ERT suites 191/191
  (0 failed, 0 skipped), `office-common` 52/52, `epub-dyn` DRM 10/10,
  Ubuntu Docker `make ci-linux` PASSED.
- **Round 2 (`4e4ddbe`, direct 3-lens GStack)**: CEO APPROVED, EM APPROVED,
  RM APPROVED — **Overall: APPROVED**.  (Deferred 2 non-blocking items in
  `lisp/office-reader-formats.el` until the concurrent audio session finishes.)
