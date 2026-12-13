# Saving, importing and exporting without freezing Emacs: design (2026-12-13)

Request (user, 2026-12-13, Korean): keep Emacs responsive while saving,
Save As, importing (CSV wizard, Org export source, template merge) and
exporting (PDF, images, office formats, print to PDF, dired batch conversion).

## Measurements first

Fixtures were made with our own engines (60000-row workbook of 4.3 MB, a
deck of 300 slides, a Word file with 8000 paragraphs, a 2000-paragraph HWPX,
a long EPUB). "Blocked" is the time `save-buffer`, `office-reader-formats-save`
or `office-reader-formats-save-async` held the main thread, measured in a
GUI-like session (batch Emacs with `noninteractive` bound to nil).

| Operation | Before: blocked | After: blocked | After: total |
|---|---|---|---|
| save Word (`save-buffer`) | 280 ms | 14 ms | 81 ms |
| save Excel, 60000 rows | 2277 ms | 1 ms | 1973 ms |
| save PowerPoint, 300 slides | 227 ms | 13 ms | 120 ms |
| save HWPX | 66 ms | 66 ms (unchanged) | |
| save EPUB | 321 ms | 321 ms (unchanged) | |
| export Word to PDF | 2746 ms | 4 ms | 12510 ms |
| export Excel to ODS | 2849 ms | 15 ms | 6721 ms |
| export Excel to CSV (sheet re-parsed in Lisp) | 28659 ms | 12 ms | 32694 ms |
| export deck to PDF | 16761 ms | 2 ms | 16382 ms |
| export deck to ODP | 70 ms | 2 ms | 1854 ms |
| export HWPX to PDF | 33164 ms | 49 ms | 44848 ms |
| CSV import wizard, 60000 x 6 (`office-reader-grid-import-matrix`) | 41017 ms | about 0 ms | child Emacs |

What blocks, per phase:

* A native save is two phases. Taking a snapshot of the document is cheap
  (an `Arc` clone for grid and deck, a document clone for Word). Encoding and
  compressing is the cost (97% of the Excel save). Writing the file is small.
* A registry export (PDF, images, ODS, CSV...) runs through the engine session
  on the main thread: layout and rendering dominate, and the Lisp CSV
  re-parse is slower still.
* Parsing and converting an import in Lisp is the worst case (41 s for 60000
  rows); the engine's `range.setValues` that follows is comparatively cheap.
* Opening and drawing pages stayed under 300 ms on the typical files (the
  fixtures of the test suite), so rendering is out of scope.

## Architecture

Two kinds of job, one manager.

1. **Module job** (`rust/office-common/src/job.rs`). A `std::thread` runs a
   closure on a snapshot taken on the main thread; the closure gets a
   `JobCtx` (progress 0..1 with a label, cancel flag). A panic in the worker is
   caught and becomes the job's error. Progress and the end are reported
   through the Emacs module `open_channel` (Emacs 28 and later): each module
   writes `P\tID\tFRACTION\tLABEL` and `D\tID\tSTATE` lines to a pipe process
   whose filter is the Lisp manager, so nothing polls. Only where the channel
   cannot be opened does a 0.2 s timer ask `job-status`. Emacs values are never
   touched off the main thread. The result of a job (the snapshot, which the
   main thread uses to mark the document saved) is collected with
   `job-take`-style commit functions of each module.
   `office-common::atomic::write_atomic` writes a sibling temp file in chunks
   (cancel and progress between chunks), copies the target's permissions, and
   renames; a failed or cancelled write removes the temp file and leaves the
   original.
2. **Subprocess job** (`office-reader-jobs-run-emacs`). A child
   `emacs --batch -Q` evaluates a form with the package loaded and prints a
   readable result. The parent hands over only readable data, and the
   customizations of `office-reader-*`, `org-export-*`, `org-html-*`,
   `org-odt-*`, `lpr-*` and `printer-name` (those that differ from their
   defaults and print readably). This is used when the work needs the engine
   session or Lisp that cannot run on a thread: registry exports, Org export,
   template merge, the CSV import wizard, dired conversions.
A chunked job (Lisp work in 30 ms slices from an idle timer) was considered
for the Lisp-heavy tasks and dropped: every one of them measured better in a
child Emacs (the parse of a 60000-row import takes 41 s, so slices would still
stretch it across minutes of a busy Emacs), so there is no caller for it.

`lisp/office-reader-jobs.el` is the manager: `office-reader-jobs-run`
(name, start function, `:key :buffer :file :callback :errback :on-progress`),
one running job per key with the rest queued in order, a mode-line indicator
per buffer (spinner, name, percentage), `office-reader-jobs-list`
(tabulated: job, document, state, progress, elapsed; `c` cancels, `RET` visits),
`office-reader-jobs-cancel`, messages (and an optional desktop notification)
on finish, failure messages always. `kill-emacs-query-functions` and
`kill-buffer-query-functions` ask while a job runs.

### Why not threads for everything

An engine session (`RefCell` user-ptr) is not `Send`, and the engines do
layout and rendering inside the session, so a registry export cannot run on a
worker thread without a copy of the document. The snapshot the engine can
take cheaply is the document itself (grid and deck share it, Word clones it),
which is what the native save uses. For everything else a child Emacs reading
the document from disk, or from a scratch copy of the unsaved state, is
simpler and safer than teaching each engine a second ownership model, and it
isolates crashes.

## Save semantics

* `save-buffer` returns at once when `office-reader-async-save` is non-nil
  (default t), Emacs is not `noninteractive` and `office-reader-synchronous`
  is nil. The automation API binds `office-reader-synchronous` to t.
* The backup copy and the safety-copy logic of the synchronous save are
  unchanged for the file kept on failure: the worker writes a temp file next
  to the target and renames, so the original is intact until the rename.
* The buffer is marked saved at the snapshot's revision only when the job
  succeeds; an edit made during the save leaves it modified, and the file has
  the text at the snapshot. A second save of the same file waits in the queue.
* Formats that cannot snapshot (PDF incremental save, HWP, EPUB, a Word file
  with a password, other extensions) keep their synchronous save; their
  `office-reader-backend-async-save-p` is nil.

## Per operation status

| Operation | Status |
|---|---|
| `save-buffer`, `write-file`, `office-reader-save` (Word, Excel, CSV, PowerPoint) | background (worker thread) |
| Save As to DOCX, XLSX, PPTX | background (worker thread), the buffer is rebound when it ends |
| Export / Save As copy of an unmodified document (any registry entry) | background (child Emacs reads the file) |
| Export of a modified Word, Excel, PowerPoint document | background (worker thread saves a scratch copy, then a child Emacs exports it) |
| Print, print preview | background (the PDF as an export, `lpr` as a process) |
| CSV import wizard (new workbook or into a sheet) | background (child Emacs parses; the engine loads the result) |
| CSV / TSV save (registry) | background (child Emacs) |
| Org export, interactive | background (child Emacs, from a copy of the buffer) |
| Org template merge, auto-generate on save | background (child Emacs) |
| dired convert, page images, print, Org export, template merge | background |
| HWP, PDF, EPUB save | synchronous (limits below) |
| Save of a modified HWP, PDF or EPUB document as an export | synchronous |
| any call from Lisp, batch Emacs, the CLI or the API | synchronous, unchanged |

## Limits (what still blocks, and why)

* HWP, PDF and EPUB saves: the engine session writes in place (PDF incremental
  saves keep signatures valid; HWP `prepare_save` and EPUB `save` re-open the
  book), and none of them can hand over a snapshot. They are measured at
  66 ms (HWPX) and 321 ms (EPUB) for the large fixtures.
* The snapshot itself: a Word snapshot clones the document on the main thread
  (14 ms for 8000 paragraphs).
* Loading the result of an import into a sheet (`range.setValues`) and
  `find-file` of a new workbook run in this Emacs.
* A page range of a print is cut from the whole PDF by the PDF module in this
  Emacs.
* Export of a modified HWP, PDF or EPUB document has no snapshot to hand to
  the child, so it runs now.
* Org Babel evaluation may ask for confirmation, so a buffer that evaluates
  blocks generates its templates now. Exports of only the visible part run now
  (the child cannot see overlays).
* A job holds a child Emacs for the length of the export: a 30 s export takes
  30 s, only without blocking you.

## Files

| File | Contents |
|---|---|
| `rust/office-common/src/job.rs`, `atomic.rs` | job runner (spawn, progress, cancel, panic to error, channel events), atomic replace |
| `rust/{word,grid,deck}-dyn` | `save-async`, `save-commit`, `save-copy-async` (grid), `job-channel`, `job-status`, `job-cancel`, `job-forget` |
| `lisp/office-reader-jobs.el` | the manager |
| `lisp/office-reader-core.el` | `office-reader-async-save`, `office-reader-synchronous`, `office-reader--write-contents` split into sync and async |
| `lisp/office-reader-formats.el` | `office-reader-formats-save-async`, `office-reader-save-format-check` |
| `lisp/office-reader-print.el`, `office-reader-grid-import.el`, `office-reader-org-export.el`, `office-reader-org-template.el`, `office-reader-dired-actions.el` | the interactive entry points |
| `test/office-reader-async-save-test.el`, `test/office-reader-jobs-test.el` | tests |
