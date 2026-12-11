# emacs-office-reader — Design Spec

- Status: interview closed (grill-me, 2 rounds), 2026-12-11
- Supersedes: `emacs-hwp-reader` (to be archived; this project takes over HWP fully)

## Problem statement

Office documents (HWP/HWPX, PDF, XLSX, PPTX, DOCX) cannot be viewed with
fidelity, let alone edited, inside Emacs. `emacs-hwp-reader` covered HWP
viewing only. The user wants one Emacs package that opens every common office
format read-only with high-fidelity rendering and, on toggle, edits it fully
and saves it back to the original format.

## Solution

A single Emacs package backed by one Rust dynamic module that embeds the
document engines of rhwp (HWP), pdfcraft, gridcraft, deckcraft and wordcraft.
Each format gets a major mode with a UI that matches the document kind:

- HWP, DOCX, PDF: paged doc-view-like viewer (image view + text view), with
  WYSIWYG caret editing on the rendered page in edit mode.
- XLSX: a real spreadsheet UI (grid, column/row headers, formula bar, sheet
  tabs) built new in elisp, using exc.el only as a UX reference.
- PPTX: full-frame slide view by default (doc-view feel), toggleable to a deck
  layout (thumbnail strip, current slide, notes); full-screen slide show.

Every file opens read-only; `C-x C-q` toggles edit mode; `C-x C-s` saves to
the original format.

## Capability map

| Module id | Responsibility | Depends on |
|---|---|---|
| `dyn-module` | Rust cdylib; one Cargo feature per format (`hwp`, `pdf`, `xlsx`, `pptx`, `docx`), all on by default; per-engine adapter layer over pinned git deps | engines |
| `viewer-core` | Paged viewer shared by HWP/PDF/DOCX: navigation, zoom, render cache, image/text view toggle, outline, search, bookmarks, saveplace, read/edit toggle, save dispatch | `dyn-module` |
| `engine-commands` | Generic access to every engine command ID via `completing-read`, plus transient menus (ribbon replacement) and key bindings for frequent commands | `dyn-module` |
| `page-editing` | WYSIWYG caret editing on rendered pages via engine hit-test; key input -> engine commands -> re-render affected page (debounced); text-buffer editing fallback in terminal | `viewer-core`, `engine-commands` |
| `hwp` | HWP/HWPX view + edit (rhwp) | `page-editing` |
| `pdf` | PDF view + edit (pdfcraft) | `viewer-core`, `engine-commands` |
| `grid` | Spreadsheet UI + edit (gridcraft) | `dyn-module`, `engine-commands` |
| `deck` | Slide view, deck layout, slide show + edit (deckcraft) | `dyn-module`, `engine-commands` |
| `word` | DOCX view + edit (wordcraft) | `page-editing` |

Build order: `viewer-core` + `hwp` view (extracted from hwp-reader) -> `pdf`
-> `grid` -> `deck` -> `word` -> `hwp` edit (reuses `page-editing` from `word`).

## User stories

1. As a user, I want any .hwp/.hwpx/.pdf/.xlsx/.pptx/.docx file to open in its own office-reader mode automatically, so that I never leave Emacs for office files.
2. As a user, I want every file to open read-only, so that I cannot change a document by accident.
3. As a user, I want `C-x C-q` to toggle between read-only and edit mode in every format, with `[RO]`/`[EDIT]` in the mode line, so that the toggle is uniform.
4. As a user, I want `C-x C-s` to save edits back to the original format, following Emacs backup conventions, so that files stay usable in other office apps.
5. As a user, I want to run any engine command by name with completion, so that no engine feature is unreachable from Emacs.
6. As a user, I want transient menus for formatting/insert/table commands, so that frequent editing feels like a ribbon.
7. As a GUI user, I want paged documents rendered as high-fidelity images, with a text view toggle, so that I can read layout or plain text.
8. As a terminal user, I want text view and the spreadsheet grid to work, so that I can read and edit without images.
9. As a user, I want page navigation, zoom, outline, search, bookmarks and saved reading position for HWP/PDF/DOCX, so that reading matches hwp-reader today.
10. As a user, I want to edit HWP and DOCX by placing a caret on the rendered page and typing, so that editing is WYSIWYG.
11. As a user, I want to edit PDF pages (rotate, delete, insert, reorder, combine, split), annotations, forms, metadata, bookmarks, redaction and signatures, so that common PDF work is covered.
12. As a user, I want to edit existing PDF text to the extent pdfcraft supports, so that I get what the engine can do.
13. As a user, I want XLSX shown as a spreadsheet with column letters, row numbers, a formula bar, sheet tabs and frozen panes, so that it feels like a spreadsheet.
14. As a user, I want Excel-style cell editing (type to replace, `F2`/`RET` to edit, `RET`/`TAB` to commit and move, `ESC` to cancel) plus Emacs movement keys, so that both habits work.
15. As a user, I want large sheets to scroll smoothly because only visible cells are drawn, so that big workbooks are usable.
16. As a user, I want to edit values, formulas, formatting, rows/columns, sort/filter, charts and every other gridcraft command, with gridcraft recalculating, so that editing is complete and results match gridcraft.
17. As a user, I want charts shown as images over the grid, so that workbooks look right.
18. As a user, I want XLSX and CSV saved back by gridcraft, so that files round-trip.
19. As a user, I want a PPTX to open with the current slide filling the main window, like doc-view, so that reading a deck is immediate.
20. As a user, I want to toggle between full-frame slide view and the deck layout (thumbnail strip with sections, current slide, notes), and to configure which one opens first, so that I choose my default.
21. As a user, I want `F5` to start a full-screen slide show, so that I can present from Emacs.
22. As a user, I want to edit slide text, notes, add/delete/duplicate/reorder slides, and run every deckcraft command, so that deck editing is complete.
23. As a former hwp-reader user, I want my `hwp-reader-*` commands and variables to keep working as obsolete aliases, so that my config does not break.
24. As a user, I want one prebuilt module download command and a source build with per-format features, so that installation is one step.

## Implementation decisions

- Engine integration: embed engine crates (no egui/wgpu UI crates) into a single Rust module via the `emacs` crate; git dependencies pinned by rev; thin adapter per engine to absorb internal API churn (only pdfcraft documents a public API).
- Renderers: rhwp (Skia PNG, SVG fallback), pdfcraft render, wordcraft render (vello_cpu), deckcraft render (vello_cpu). All CPU, no GPU required.
- Spreadsheet: new elisp implementation; text properties/overlays for cells, header-line for column letters, tab-line for sheets, virtual scrolling; exc.el is a UX reference only (GPL-compatible snippets may be borrowed with attribution). No second formula engine: gridcraft is the sole source of values, formats and recalculation.
- Read/edit toggle uses `read-only-mode`; save goes through the engine writer for the buffer's format.
- hwp-reader code is copied in (no subtree/history); viewer-core is extracted from it; `hwp-reader-*` names kept as obsolete aliases.
- License: GPL-3.0-or-later (engines are MIT/Apache-2.0).
- Toolchain: Rust 1.95+, Emacs 29+ with module support; GUI primary, terminal supports text view and grid.

## Testing decisions

- Seams: (1) Rust adapter functions per engine (`cargo test`: open, render page, apply command, save, reopen and compare); (2) elisp mode behavior via ERT in batch Emacs (open fixture -> mode, read-only, toggle, command dispatch, save round-trip).
- Prior art: `~/emacs-hwp-reader/test/hwp-reader-test.el` and its Makefile targets (`test-rust`, `test-elisp`).
- Grid tests assert visible cell text/faces and formula-bar content against gridcraft-computed values, not elisp re-computation.
- Rendering tests assert page count, image dimensions and non-blank output, not pixel equality.

## Out of scope

- Archiving the `emacs-hwp-reader` GitHub repo (user will do it; no outward action from this project).
- Writing legacy binary formats the engines cannot write (.doc, .ppt, .xls, .xlsb, .ods are read-only per engine).
- Implementing editing features the engines lack (e.g. CJK existing-text PDF edits beyond pdfcraft).

## Open questions (parked)

- Korean IME composition with the image-overlaid caret in `page-editing`: verify with a small prototype before building `page-editing` (revisit at start of the `word` phase).
- Engine crate API stability for gridcraft/deckcraft/wordcraft `engine` crates (no documented embedding API): confirm adapter feasibility per engine at the start of each phase.
