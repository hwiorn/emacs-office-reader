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
- Saving goes through a temp file beside the target that replaces it only on
  engine success; backups copy, never rename.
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

## Known limits

- Batch tests cannot drive a real GUI window: page-editing overlay and IME
  preedit were verified by rendering SVG/PNG output and by event replay, not by
  a human typing.
- Prebuilt modules: macOS aarch64 and Linux x86_64 only.
- `epubcheck` integration was verified with a stand-in script (not installed).
