# office-reader implementation plan (overnight run, 2026-12-12)

Spec: `docs/specs/2026-12-11-office-reader-design.md`. Command maps:
`command-map/*.eld` (validated by `make test`). This plan is the shared brief
for every worker; read the spec sections it names before touching code.

## Repository layout (fixed — do not rename)

```
Cargo.toml                 workspace; [patch.crates-io] blocks copied from engines as needed
rust/office-common/        rlib: shared helpers (emacs value conversion, PNG encode,
                           byte<->char offset, catch_unwind wrapper, JSON in/out)
rust/hwp-dyn/              cdylib office_reader_hwp_dyn   (rhwp 0.9.2, native-skia)
rust/pdf-dyn/              cdylib office_reader_pdf_dyn   (pdfcraft fork pin)
rust/epub-dyn/             cdylib office_reader_epub_dyn  (rbook 0.7.13 + zip raw copy)
rust/grid-dyn/             cdylib office_reader_grid_dyn  (gridcraft 2acbe10)
rust/deck-dyn/             cdylib office_reader_deck_dyn  (deckcraft 463487f)
rust/word-dyn/             cdylib office_reader_word_dyn  (wordcraft 56d7f3a)
lisp/office-reader.el            entry: auto-mode-alist, module loader, download cmd
lisp/office-reader-core.el       paged viewer (from hwp-reader): nav, zoom, cache,
                                 image/text toggle, outline, search, bookmarks,
                                 saveplace, read/edit toggle, save dispatch, undo routing
lisp/office-reader-commands.el   keymaps/menus/context menu/transient/embark built from
                                 command-map/*.eld via office-reader-command-map
lisp/office-reader-{hwp,pdf,epub,grid,deck,word}.el   format modes
lisp/office-reader-evil.el       optional
test/                            ERT; fixtures in test/fixtures/
.github/workflows/ci.yml         test + build per format (macOS arm64, Linux x86_64)
.github/workflows/release.yml    on tag v*: build per-format modules, upload assets
```

Each Rust module exposes `office-reader-<fmt>-dyn-*` defuns. Common surface
(every paged format): `open path -> user-ptr`, `page-count`, `render-page doc
page width -> PNG unibyte string`, `text doc -> string`, `outline doc -> list`,
`execute doc id json -> json`, `undo`, `redo`, `save doc path`, `modified-p`.
Editing formats add `hit-test`, `caret-rect`, `selection-rects`, `insert-text`,
`changed-pages`. Errors signal `rust-error` with a message, never panic across
the FFI (wrap in catch_unwind).

## Order and done-criteria per slice

1. core + hwp view/edit (port ~/emacs-hwp-reader, rhwp edit API)
2. pdf  3. epub  4. grid  5. deck  6. word

A slice is done when: `cargo build --release -p <fmt>-dyn` succeeds; an ERT
batch test loads the built module in `emacs --batch`, opens a real fixture,
renders a page to a valid PNG (checked by size/magic), runs one edit command,
saves, reopens and sees the edit; the major mode opens the fixture via
`find-file` in batch with the expected mode, read-only on open, `C-x C-q`
toggles edit; `make test` stays green.

## Release

`git tag v0.1.0` -> release workflow uploads
`office-reader-<fmt>-dyn-<os>-<arch>.{dylib,so}`; verify with `gh release view`
and download+load one asset in batch Emacs.
