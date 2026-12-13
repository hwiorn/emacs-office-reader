# Dired and image-dired integration: design (2026-12-13)

Request (user, 2026-12-13): strengthen image viewing and the dired /
image-dired integration so office documents, comics and images behave well
from dired, and round-trip between dired and the office viewers.

Everything is in new files and talks to the other formats only through the
registries, so a format that registers itself (comics, photo layers, ...)
appears here without a change:

| Registry | Used for |
|---|---|
| `office-reader-formats` (`office-reader.el`) | which file names are documents, which Lisp library and module serve them |
| `office-reader-backend-*` generics (`office-reader-core.el`) | open, page count, page size, render page, text, info, search |
| `office-reader-save-formats` (`office-reader-formats.el`) | convert / save as, export per format |
| `office-reader-print.el`, `office-reader-org-export.el`, `office-reader-org-template.el`, `office-reader-annotate.el` | print, Org export, template merge, sidecars |

Optional neighbours (`office-reader-photo-process-image`, a comic or API
module) are used behind `fboundp`.

## Files

| File | Contents |
|---|---|
| `lisp/office-reader-preview.el` | the public preview API (`office-reader-preview-file`, `-buffer`, `-display`, `-render`, `-register`), documents read without a buffer, the dirvish, consult and embark hooks |
| `lisp/office-reader-dired.el` | the minor mode `office-reader-dired-mode`: preview side window that follows point, info, metadata columns, lock/sidecar display, key map |
| `lisp/office-reader-dired-actions.el` | commands on marked files: convert, export pages, print, merge/extract PDF, Org export, template merge, text extract, search, sidecar listing, open |
| `lisp/office-reader-dired-menu.el` | transient menu and dired context menu |
| `lisp/office-reader-dired-nav.el` | round trips from a document buffer: `dired-jump`, neighbouring documents, dired refresh after save/convert |
| `lisp/office-reader-image-dired.el` | thumbnails and display for image-dired |
| `lisp/office-reader-image.el` | `office-reader-image-mode`, a minor mode for plain images in `image-mode` |

`office-reader.el` only gains one `with-eval-after-load` line per library
(`dired`, `image-dired`, `image-mode`); each library does nothing until its
own option or mode is switched on, except image-dired thumbnails, which are
on because without them image-dired answers "No images selected" for these
files.

## image-dired thumbnails

Hook points (checked in Emacs 31.1 `lisp/image/image-dired*.el`):

- `image-dired--file-name-regexp` decides which marked files are thumbnailed
  (`image-dired-display-thumbs`, `image-dired-show-all-from-dir`,
  `image-dired--get-create-thumbnail-file`).  A `:filter-return` advice adds
  the regexps of `office-reader-formats`.  `image-file-name-regexp` itself is
  untouched, so Emacs does not treat these files as images anywhere else.
  Emacs 29/30's `image-dired-image-file-name-regexp` is advised the same way
  when it exists.
- `image-dired-thumb-name` gets a `:filter-return` advice that gives the
  thumbnails of documents a `.png` name (the stock `.jpg` would hold PNG
  bytes).
- `image-dired--get-create-thumbnail-file` and `image-dired-create-thumb`
  get an `:around` advice for documents: the first page (cover for an EPUB or
  comic, composite for a layered image) is rendered through the module
  synchronously and written as a PNG of `image-dired--thumb-size` pixels.
  Documents are cheap to render; images stay on the stock external-program
  queue.
- A thumbnail is fresh when its modification time equals the document's:
  the thumbnail file is given the document's mtime (`set-file-times`), so
  both a newer and an older document invalidate it.  Cache location is
  whatever `image-dired-thumb-name` says (`image-dired-dir`, the standard
  XDG directories, or per-directory).
- Module missing, encrypted or unreadable: an SVG tile with the format name
  and file name is written instead and the reason is kept in
  `office-reader-image-dired-failures`.  Spreadsheets (an SVG of the first
  rows) and EPUBs without a cover (a title tile) are thumbnailed as SVG too:
  a graphical Emacs shows them, batch cannot.
- `image-dired-display-image` (RET, SPC in the thumbnail buffer) gets an
  `:around` advice: the display buffer shows a rendered page image of the
  document (`office-reader-image-dired-display-size`) instead of the raw
  bytes in `normal-mode`.  `C-RET`-style opening is
  `office-reader-image-dired-open-document` (`o` in the thumbnail buffer), which visits the document with office-reader.

### The image-dired display and thumbnail buffers

Files: `office-reader-image-dired.el` (thumbnails, the display advice, the
cached document information), `office-reader-image-dired-view.el` (display
buffer), `office-reader-image-dired-thumbs.el` (thumbnail buffer),
`office-reader-image-dired-menu.el` (the transient, autoloaded).

**The display buffer shows a document, not the cached page.**  The advice on
`image-dired-display-image` sets, before the original runs and with
`permanent-local` variables (`image-dired-image-mode` calls
`kill-all-local-variables`), `office-reader-image-dired--source` (the original
file, document or image), `--page` and `--pages`, plus `office-reader-image-source`
and `office-reader-image-step-function` of `office-reader-image.el`.
`office-reader-image--file` (the source, else `buffer-file-name`) is what the
file commands of `office-reader-image-mode` use: copy, move, delete, info (a
document adds pages, title and author), edit.  `o` opens the source and
`dired-jump` is remapped to jump to it.  Next / previous image
(`C-c C-i n p`) call the step function, `image-dired-display-next`, so they
follow the thumbnails' order and not the cache folder.  After move or delete
the buffer shows the next thumbnail through the same function.

**Page turning.**  `image-dired-image-mode-map` binds `n p SPC DEL` to the
next / previous file and image-mode binds the arrows and `S-SPC` to scrolling,
so pages use keys that are free in both maps: `]` `[` and `C-<next>`
`C-<prior>` (next / previous), `<next>` `<prior>` (scrolling, turns the page
when the view did not move), `M-<` `M->` (first / last) and `g` (go to a
page; `g` is `revert-buffer` there and the buffer has no file to revert).
They are a minor-mode map that is active only when the buffer shows a
document, so images keep their keys.  A page turn calls
`image-dired-display-image` again with the requested page; the page image is
written under the thumbnail folder as `<thumb>-display-p<page>-<size>.png`
and stamped with the document's mtime, which makes the cache key file, mtime,
page and size.  Page counts and the facts behind the info line come from
`office-reader-image-dired-info`, a cache keyed by file and mtime over
`office-reader-preview-info-alist`.  The header line and the mode line say
"page k/n".

**Gestures.**  The display buffer is an `image-mode` buffer, so the gesture
format is `image` and its gestures (tap zones, swipe, wheel, pinch, double tap,
long press) are installed by `office-reader-image-dired-view-mode`.  The step
of a swipe or tap zone turns the page, and past the last (first) page shows the
next (previous) file.  The thumbnail buffer has its own format,
`image-dired-thumbs`, in `office-reader-gesture--format`: swipe and sideways
wheel move to the next / previous thumbnail (image-dired's own movement
commands, so tracking and the header line follow), vertical drags scroll, a
pinch scales the displayed thumbnails by `:scale` and lines them up again
for the new size (`office-reader-image-dired-thumbs-scale-limits`), long press
calls the `down-mouse-3` binding.  A tap is image-dired's
`image-dired-mouse-select-thumbnail`, unchanged.  Two image-dired bindings are
replaced in the thumbnail buffer: `<double-mouse-1>` opens a document in
office-reader (an image still goes to image-dired's display; RET and SPC show
a document's page) and `<down-mouse-3>` selects as before and then opens the
context menu of a document.

**Actions.**  `;` and `C-c o` (free in `image-dired-thumbnail-mode-map`) open
`office-reader-image-dired-prefix` with the letters of the dired map (`O` `v`
`i` `s` `e` `P` `T` `o` `t` `?`) and `E` (open externally).  Each action runs
the command of `office-reader-dired-actions.el` interactively in the
thumbnails' dired buffer with point on the thumbnail's file: image-dired's
marks are dired marks, so the command sees the marked files, or that file
when nothing is marked.  Nothing of the actions is copied.  The context menu
and the transient list the same commands.  Preview calls
`office-reader-preview-display` for the file at point.

**Information.**  An `:after` advice on `image-dired--update-header-line`
appends "N pages · title · author" to the header line when the thumbnail at
point is a document (`%` is doubled so titles cannot be read as mode line
constructs).

## Preview API

`office-reader-preview-file FILE &optional PAGE WIDTH HEIGHT` returns an image
spec (or a text string on a terminal, or the reason a file cannot be read),
cached by file name, mtime, page, size and display capability
(`office-reader-preview-cache-size` entries).  `office-reader-preview-buffer`
fills the reusable buffer `*Office Reader Preview*` (an
`office-reader-preview-mode` buffer: `n` `p` turn pages) and returns it, so any
`display-buffer` action can show it; `office-reader-preview-display` does that
with `office-reader-preview-display-action`.  A format whose backend has no
page renderer registers its own with `office-reader-preview-register` (a
spreadsheet previews as an SVG of its first rows, one page per sheet; an EPUB
as its cover).

Integrations, each loaded only when the package is:

| Package | Hook |
|---|---|
| dirvish | the dispatcher `office-reader` (`dirvish-define-preview`), answering `(buffer . BUFFER)`; added to `dirvish-preview-dispatchers` |
| consult | `office-reader-preview-consult-state`, a `:state` function for `consult--read` (preview on candidate, closed on exit); `office-reader-preview-find-file` uses it |
| embark | `P` in `embark-file-map` |

The dirvish and consult hooks follow those packages' documented extension
points and are tested against stand-ins (neither is installed here).

## Dired

`office-reader-dired-mode` is a buffer-local minor mode; enable it with

```elisp
(add-hook 'dired-mode-hook #'office-reader-dired-mode)
```

(`office-reader-dired-auto` does that for you.)

Keys.  The prefix `;` is unbound in `dired-mode-map`, in `dired-x`,
`image-dired` (`C-t`) and in the usual dirvish and diredfl set-ups; Evil
users who want `;` back use the second prefix `C-c o`, which is free as
well.  Both open the same map:

| Key | Command |
|---|---|
| `; v` | preview side window on/off |
| `; n` / `; p` | next / previous page in the preview |
| `; i` | info on the file at point |
| `; c` | columns (pages, title) on/off |
| `; l` | hide/show office lock files |
| `; s` | convert / save as the marked files |
| `; e` | export the pages of the marked files as images |
| `; P` | print the marked files |
| `; m` | merge the marked PDFs |
| `; x` | extract pages of the file at point to a new PDF |
| `; o` | Org export of the marked `.org` files |
| `; t` | template merge of the marked `.org` files |
| `; T` | extract the text of the marked files |
| `; /` | search text across the marked files |
| `; a` | open the marked files with their sidecars listed |
| `; O` | open in office-reader (`C-u`: external application) |
| `; ?` | transient menu (`office-reader-dired-menu`) |

Preview: `office-reader-dired-preview-mode` of the dired buffer follows point
with an idle timer (`office-reader-dired-preview-delay`).  The side window
holds the page image (width `office-reader-dired-preview-width`), a text
excerpt when the frame cannot show images, and a one-line header with the
page.  Plain images are shown as they are.  Documents with `display-images-p`
nil show the first `office-reader-dired-preview-text-limit` characters of
the text.

Metadata comes from `office-reader-backend-info` (title, author, producer ...
as the module reports them) and the page count; `office-reader-dired-info`
puts the one-line summary in the echo area, `office-reader-dired-columns`
adds it after each document line (cached per file and mtime).

Marked-file commands go through the dired convention: `dired-get-marked-files`
(the file at point without marks, the prefix argument for the next N).
Conversion visits each file with `find-file-noselect`, runs
`office-reader-formats-save` in that buffer (the registry decides which
targets exist for the file's format, asked once per distinct format) and
kills the buffer again when it was not already open.  Search results go to
an `office-reader-dired-search-mode` buffer; RET opens the document at the
page.

Sidecars (`*.annotations.org/tsv/el`) are shown dimmed
(`office-reader-dired-sidecar` face) and the document line gets a `✎` column
mark.  `~$name.docx` (Microsoft Office) and `.~lock.name#` (LibreOffice)
lock files are hidden when `office-reader-dired-hide-lock-files` is on.

## Image viewing

`office-reader-image-mode` (minor mode of `image-mode`, switched on by
`office-reader-image-auto` or by hand) adds, under the prefix `C-c C-i`
(not used by `image-mode`), keys that never replace stock `image-mode` keys:

| Key | Command |
|---|---|
| `C-c C-i n` / `p` | next / previous image in the directory (natural sort, hidden files and directories skipped, same order as dired with `dired-listing-switches` default) |
| `C-c C-i s` | slideshow on/off (`office-reader-image-slideshow-interval`) |
| `C-c C-i f` | fit mode: width, height, page, original |
| `C-c C-i r` / `l` | rotate right / left (lossless through `office-reader-photo-process-image` when it is defined, else the `image-mode` transform) |
| `C-c C-i h` / `v` | flip horizontally / vertically (same) |
| `C-c C-i +` / `-` / `0` | zoom, in step with `office-reader-enlarge-factor` / `office-reader-shrink-factor` |
| `C-c C-i i` | EXIF / file metadata (`exif.el` when it can parse the file) |
| `C-c C-i c` / `m` / `d` | copy / move / delete the file; dired buffers of the folder are reverted |
| `C-c C-i e` | edit in the photo editor when `office-reader-photo` is present |
| `C-c C-i b` | dark background on/off |

## Round trips

`office-reader-dired-nav-mode` (on in every office-reader buffer when
`office-reader-dired-nav` is non-nil, the default):

- `C-x C-j` (`dired-jump`) already lands on the file; it keeps working
  because the buffer visits the file, and a test pins it.
- `C-M-<next>` / `C-M-<prior>`: next / previous document of the same directory
  (natural order, only files of `office-reader-formats`, wrapping optional
  through `office-reader-dired-nav-wrap`), replacing the current buffer.
- After a save, a convert or a marked-file command the dired buffers of the
  affected directories are reverted (`dired-buffers-for-dir`), via
  `after-save-hook` and an advice on `office-reader-formats-save`.

## Not done

- No thumbnail grid of pages inside one document (the thumbnails view of a
  document exists in `office-reader-core.el`).
- Preview and columns open a document per call and keep none; large files
  cost their open time.  The columns are limited to
  `office-reader-dired-columns-limit` files.
- An encrypted document gets a lock tile and no preview, because a prompt
  from a timer is not acceptable.
