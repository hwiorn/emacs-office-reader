# emacs-office-reader — Design Spec

- Status: interview closed (grill-me, 8 rounds; engine probes done), 2026-12-11
- Supersedes: `emacs-hwp-reader` (to be archived; this project takes over HWP fully)

## Problem statement

Office documents (HWP/HWPX, PDF, EPUB, XLSX, PPTX, DOCX) cannot be viewed with
fidelity, let alone edited, inside Emacs. `emacs-hwp-reader` covered HWP
viewing only. The user wants one Emacs package that opens every common office
format read-only with high-fidelity rendering and, on toggle, edits it fully
and saves it back to the original format.

## Solution

A single Emacs package backed by per-format Rust dynamic modules that embed the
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
| `command-map` | Per-format command map data (engine id, labels, Office/Emacs/Evil keys, menu path, context targets, Embark target) and generators for keymaps, menus, tool strip, transient, context menus, Embark | `dyn-module` |
| `dyn-module` | One Rust cdylib per format (hwp, pdf, epub, grid, deck, word), loaded lazily; shared adapter crate for common conversions (byte↔char offsets, PNG, JSON command calls, catch_unwind); engines as pinned git deps | engines |
| `viewer-core` | Paged viewer shared by HWP/PDF/DOCX: navigation, zoom, render cache, image/text view toggle, outline, search, bookmarks, saveplace, read/edit toggle, save dispatch | `dyn-module` |
| `engine-commands` | Generic access to every engine command ID via `completing-read`, plus transient menus (ribbon replacement) and key bindings for frequent commands | `dyn-module` |
| `page-editing` | WYSIWYG caret editing on rendered pages via engine hit-test; key input -> engine commands -> re-render affected page (debounced); text-buffer editing fallback in terminal | `viewer-core`, `engine-commands` |
| `hwp` | HWP/HWPX view + edit (rhwp) | `page-editing` |
| `pdf` | PDF view + edit (pdfcraft) | `viewer-core`, `engine-commands` |
| `grid` | Spreadsheet UI + edit (gridcraft) | `dyn-module`, `engine-commands` |
| `deck` | Slide view, deck layout, slide show + edit (deckcraft) | `dyn-module`, `engine-commands` |
| `word` | DOCX view + edit (wordcraft) | `page-editing` |
| `epub` | EPUB reflowable view (shr), fixed-layout image view, source-first edit with live preview, position/bookmarks, read-aloud | `dyn-module`, `viewer-core` |

Build order: `command-map` (authored + user-reviewed before UI work) ->
`viewer-core` + `hwp` view (extracted from hwp-reader) -> `pdf` -> `epub`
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

- Engine integration: embed engine crates (no egui/wgpu UI crates) into one Rust dynamic module per format via the `emacs` crate (see round 7); git dependencies pinned by rev; thin adapter per engine to absorb internal API churn (only pdfcraft documents a public API).
- Renderers: rhwp (Skia PNG, SVG fallback), pdfcraft render, wordcraft render (vello_cpu), deckcraft render (vello_cpu). All CPU, no GPU required.
- Spreadsheet: new elisp implementation; text properties/overlays for cells, header-line for column letters, tab-line for sheets, virtual scrolling; exc.el is a UX reference only (GPL-compatible snippets may be borrowed with attribution). No second formula engine: gridcraft is the sole source of values, formats and recalculation.
- Read/edit toggle uses `read-only-mode`; save goes through the engine writer for the buffer's format.
- hwp-reader code is copied in (no subtree/history); viewer-core is extracted from it; `hwp-reader-*` names kept as obsolete aliases.
- License: GPL-3.0-or-later (engines are MIT/Apache-2.0).
- Toolchain: Rust 1.95+, Emacs 29+ with module support; GUI primary, terminal supports text view and grid.

## EPUB decisions (round 5; reference: s4rt4/reed-pro, GPL-3.0, Python/PyQt6 + foliate-js — features and editing model only, no code reuse)

- Rendering: reflowable EPUB rendered as Emacs text with `shr`; Rust module
  parses the container/OPF/spine/nav. Paginated mode (window-height pages) and
  continuous-scroll mode. Browser-based rendering is impossible: the installed
  Emacs 31.1 has no xwidgets.
- Fixed-layout EPUB: image-centric books shown in image view; complex CSS
  positioning approximated within shr limits. Primary target is reflowable.
- Editing is source-first (Sigil/Reed Pro model): chapter XHTML edited in an
  nxml-style buffer with a live shr preview; clicking the preview jumps to the
  source location; plain body-text edits may be made directly in the preview
  and are written back to the source text node; structural/style changes go
  through the source or commands. Untouched files stay byte-identical; saves
  are atomic.
- Scope: reading, editing (source + preview, metadata, chapter split/merge,
  fonts/CSS/images management, validation with epubcheck when present —
  click jumps to the source), last read position (CFI) and bookmarks, read-aloud
  (macOS `say`, Linux speech-dispatcher, sentence by sentence with the current
  sentence highlighted). Excluded by the user: library/bookshelf management,
  indexed and library-wide search, highlight/note export, dictionary, reading
  statistics. In-book search needs no feature: the text is searchable with
  `isearch`.
- EPUB parsing: `rbook` 0.7.13 (Apache-2.0) — the only one of six candidates
  passing all read checks (metadata, spine/manifest, EPUB3 nav, EPUB2 NCX,
  fixed-layout properties, TOC href#fragment -> spine, raw XHTML bytes);
  module builds in 24 s, 1.0 MB stripped. Saving is our own `zip` raw-copy
  path (`by_index_raw` + `raw_copy_file`, mimetype first and stored, temp file
  + fsync + rename): probe kept 8/8 untouched entries identical in bytes, CRC,
  timestamp and order; every library save path recompressed or reordered.
  CFI is our own implementation (parse, spine step, element/text-node walk
  with id assertions; Rust emits CFI paths per text node, Lisp keeps them as
  text properties); epub-stack's CFI fails on `<!DOCTYPE html>` documents.

## Build and PDF Korean decisions (round 7)

- Packaging (reopens round 1 "single module"): one dynamic module per format
  (`office-reader-hwp-dyn`, `-pdf-dyn`, `-grid-dyn`, `-deck-dyn`, `-word-dyn`,
  plus EPUB), loaded lazily the first time a file of that format opens; one
  elisp package; prebuilt downloads per format. Reason: measured unstripped
  sizes rhwp 26 MB, gridcraft 23.5 MB, deckcraft 33 MB, wordcraft 65.5 MB,
  pdfcraft 74 MB; a combined module would be ~200 MB with 25+ min cold builds.
- PDF Korean fonts: register installed system CJK fonts (macOS Apple SD Gothic
  Neo, Linux Noto Sans CJK, user-configurable) as engine fallback faces at
  runtime; bundling craft-fonts at build time is an opt-in fallback.
- Existing Korean text in PDFs must be editable (user rejected the
  "engine limits" exception for this case). The cupsfilter-produced fixture's
  CID lines were missing from `text_lines`; pdfcraft does have Type0 edit paths,
  Root causes (probe 2026-12-11, pdfcraft d1a2e37): (A) edit-side
  `unicode_map` (`crates/fonts/src/pdf.rs:1831`) reads only ToUnicode while
  the renderer decodes Adobe-Korea1 via UCS2 CMap, so cupsfilter/xdvipdfmx CID
  lines vanished from `text_lines`; (B) no CJK fallback face in the build;
  (C) CFF CID subsets were treated as having every glyph (notdef boxes);
  (D) text inside Form XObjects is never editable (`lines.rs:31`); forms
  `dr_font` falls back to Helvetica for Identity-H Type0.
  A 166-line patch (`collection_ucs2`, `cff_charset_cids`; 106 lines of tests;
  pdfcraft-edit 726 + pdfcraft-fonts 158 tests pass) plus runtime
  `text_font_import` + paragraph-mode `font_resource` made cupsfilter,
  xelatex (Apple SD Gothic Neo, Noto, Nanum), Chrome (Noto, Nanum, Type3
  Apple SD Gothic Neo) fixtures pass replace + append, verified by rendered
  PNG, `text_extract` and save/reopen. HWP-exported PDF (Form XObject) still
  fails.

## PDF engine fork decisions (round 8)

- pdfcraft is forked; the project's patch branch is a commit-pinned git
  dependency. Upstream PRs to storytold/pdfcraft need the user's go-ahead at
  the time they are sent.
- Fork patches: (1) the Korean CID fixes above; (2) user-installed fonts bypass
  the asset policy (Adobe-name block, name-table licence requirement, 16 MiB
  limit), and a single face is extracted from TTC collections; default face
  matches the original family (gothic/myeongjo), picked from installed fonts in
  order Noto Sans/Serif KR -> Nanum -> Apple SD Gothic Neo/AppleMyungjo,
  user-configurable; (3) line-mode `text_edit` accepts `font_resource` so a
  one-line edit does not reflow the paragraph; (4) Form XObject text is made
  editable by flattening the form into the page content only on pages being
  edited (size of this work is measured at the start of the PDF phase);
  (5) the chosen system Korean face is registered as a renderer fallback so
  Korean form appearances do not render blank.

## Undo/redo decisions (round 6)

- One undo/redo surface for every format, routed to the buffer's engine:
  Emacs `C-/`, `C-_`, `C-x u`, `undo-redo` (`C-?`, `C-M-_`); macOS ⌘Z / ⌘⇧Z /
  ⌘Y; Evil `u` / `C-r`; optional CUA Ctrl+Z / Ctrl+Y. Commands of undo-fu,
  vundo and undo-tree are remapped too. Menu bar, tool strip and context menus
  carry undo/redo (generated from the command map).
- Office-like granularity: consecutive typing is grouped; a step boundary is
  forced on caret move, formatting change, Enter, paste, a pause over 1 s, and
  word boundary (space). Where an engine merges more (wordcraft merges all
  consecutive typing), the adapter forces boundaries.
- Undo history list (Office undo dropdown): a command and the tool-strip undo
  arrow list labelled steps ("Typing '한글…'", "Bold", "Insert row") and undo
  to the chosen step in one go; wordcraft exposes `undo_history()`, other
  adapters record command labels. Embark/vundo integration when installed.
- Saving keeps the undo history. The buffer's modified flag follows engine
  revision vs saved revision, so undoing back to the saved state clears it.
- While editing a grid cell or a dialog field, undo acts on that text only
  (Emacs text undo); after commit, engine undo applies (Excel behaviour).
- EPUB preview edits are recorded as edits of the source XHTML buffer, so undo
  in either the source or the preview follows one history.
- Toggling to read-only with `C-x C-q` keeps the history; re-entering edit mode
  continues it.
- Engine facts (probes 2026-12-11): gridcraft `edit.undo`/`edit.redo`,
  deckcraft `edit.undo`/`edit.redo`, wordcraft `edit.undo`/`edit.redo` +
  `undo_history()`, rhwp `NativeEditor::undo`/`redo` (+ snapshot wrapper for
  table structure edits); pdfcraft pending.

## Interface decisions (rounds 3–4)

The interface is as important as the engines: Office users work heavily with
the mouse, context menus and Office shortcuts.

- Command map first: before any UI implementation, a per-format command map
  data file is authored and reviewed. Columns: engine command id, label (ko/en),
  Office keys (Windows, Mac, Hancom for HWP), our Emacs/Cmd key, Evil key per
  state, menu path (ribbon tab), context-menu targets, Embark target. Keymaps,
  menu bar, header-line tool strip, transient menus, context menus and Embark
  actions are all generated from it. Tests fail if an engine command is
  unreachable from every surface or if a key is bound twice in one map.
  A human-readable rendering is reviewed by the user before implementation.
- Shortcuts: on macOS, Office keys via Cmd (⌘C/V/X/Z/S/B/I/U/F/A, ⌘⇧> …);
  non-conflicting Office keys bound as-is (F2, F4, F5, F7, Shift+F3, Tab,
  Shift/Ctrl+arrows, Home/End, PgUp/PgDn, Delete, Esc, Ctrl+;, Alt+=, Ctrl+Enter,
  Shift+Enter); optional CUA-style Office keys on Linux/Windows; all Emacs keys
  keep working. HWP adds Hancom keys (Alt+L char shape, Alt+T para shape, F5
  cell block …). Office interaction flows are reproduced, not only features
  (Excel cell-edit flow, Word line/page break keys, slide-show keys B/W/n+Enter).
- Mouse: click places caret/selects cell, drag selects, Shift+click extends,
  double/triple click selects word/paragraph or edits a cell; drag-and-drop
  text, fill handle, shapes/pictures, slide/page thumbnails; resize handles for
  shapes/pictures and column/row borders; wheel scroll, Ctrl+wheel/pinch zoom;
  hover tooltips. Direct shape manipulation in decks is in scope.
- Context menus: right-click opens a menu for the object under the mouse (text,
  table, picture, shape, cell, row/column header, sheet tab, chart, slide
  thumbnail, PDF annotation/page) holding every applicable engine command,
  grouped as Office does, with enabled/checked state and key hints.
- Menu bar mirrors the Office ribbon tabs with every command; a clickable
  header-line tool strip holds frequent commands; transient menus give the same
  tree for the keyboard.
- Dialogs (font, paragraph, cell format, find/replace, page setup …) are
  widget.el forms in a child frame or side window, mouse- and keyboard-operable,
  with preview and OK/Cancel.
- Mode line: page / word count / language (Word, HWP), Sum/Average/Count of the
  selection (grid), slide n/m (deck), page (PDF), clickable zoom, [RO]/[EDIT].
- WYSIWYG editing is on the page, never via the minibuffer: IME preedit is drawn
  inside the page image at the caret; committed text goes to the engine and the
  affected page re-renders.
- All caret movement and selection follow engine layout, not Emacs text:
  arrows, word/line/paragraph, Home/End, PgUp/PgDn use engine hit-test/caret
  APIs with goal-column preservation, so multi-column flow, text boxes,
  footnotes, headers/footers and table cells behave as in Office. Where an
  engine lacks a movement API, the adapter derives it from hit-testing.
- Tables (Word/HWP/deck tables; same principles for grid cells): Tab/Shift+Tab
  cell traversal, Tab in last cell adds a row, arrows cross cell boundaries,
  cell-block selection by drag/Shift+arrows (HWP F5), merge/split, row/column
  insert/delete, table properties dialog, in-cell formatting and line breaks,
  border-drag resizing, table context menu. Grid adds fill handle, range
  copy/paste, borders and cell formats.
- Evil: optional `office-reader-evil`, evil-collection style. View mode = motion
  state (j/k scroll, J/K or ]/[ page, gg/G, /). Edit mode: normal-state motions
  drive the engine caret (hjkl, w/b/e, 0/$, {/}), operators d/c/y act on engine
  ranges, insert state types on the page, visual state is an engine selection,
  visual block = table cell block / grid range. Grid: hjkl cells, i/a/F2 edit,
  v range. Deck: Tab cycles shapes, hjkl moves the selected shape (Shift = fine).
- Embark: optional; cell, range, table, shape, slide, PDF page, annotation,
  link and picture under point are Embark targets whose actions equal the
  context-menu commands (generated from the command map).
- Hwp table structure edits (row/column insert/delete) live outside rhwp's
  `NativeEditor` (only on `DocumentCore`), so the adapter wraps them with
  `save_snapshot_native`/`restore_snapshot_native` to keep them undoable and
  manages the revision itself (round 5, Q7 A; no upstream request for now).
- Edit-mode keymaps do not inherit view-mode (special-mode) bindings: the IME
  probe showed a committed SPC being captured by special-mode's scroll binding.

## Testing decisions

- Seams: (1) Rust adapter functions per engine (`cargo test`: open, render page, apply command, save, reopen and compare); (2) elisp mode behavior via ERT in batch Emacs (open fixture -> mode, read-only, toggle, command dispatch, save round-trip).
- Prior art: `~/emacs-hwp-reader/test/hwp-reader-test.el` and its Makefile targets (`test-rust`, `test-elisp`).
- Grid tests assert visible cell text/faces and formula-bar content against gridcraft-computed values, not elisp re-computation.
- Rendering tests assert page count, image dimensions and non-blank output, not pixel equality.

## Out of scope

- Archiving the `emacs-hwp-reader` GitHub repo (user will do it; no outward action from this project).
- Writing legacy binary formats the engines cannot write (.doc, .ppt, .xls, .xlsb, .ods are read-only per engine).
- Implementing editing features the engines lack, except where the user asked
  for them explicitly (existing Korean PDF text editing is in scope).

## Verified

- Korean IME on image pages (2026-12-11, Emacs 31.1 NS): macOS preedit arrives as
  the `ns-put-working-text` key event (`nsterm.m` setMarkedText ->
  `keyboard.c` NS_TEXT_EVENT) and committed text as character key events. A GUI
  replay of the 2-set sequence for "한글" in a read-only image buffer intercepted
  all 8 preedit events (`ns-in-echo-area` nil) and both commits; the rendered
  SVG showed preedit underlined at the caret inside the page and committed text
  after. Design: page = SVG wrapping the engine PNG plus caret/selection/preedit
  layers; preedit redraws only the layer. Residual risk: real keyboard typing
  not exercised (remote session, no accessibility permission); Hanja candidate
  window follows Emacs's cursor, not the in-image caret.

## Open questions (parked)

- Engine crate API stability for gridcraft/deckcraft/wordcraft `engine` crates (no documented embedding API): confirm adapter feasibility per engine at the start of each phase.
