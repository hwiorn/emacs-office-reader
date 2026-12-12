# Highlights and annotations: design (2026-12-12)

Request (user, 2026-12-12): add highlights and annotations, of two kinds —
those the document format itself stores, and those kept in an org-mode, TSV
or Emacs Lisp file that names positions in the document and are drawn on
it, so sharing that one file shares the annotations.

## Kinds

**Native**: written into the document with the format's own feature, saved
with it, visible in other office programs.

| Format | Highlight | Note |
|---|---|---|
| PDF | highlight / underline / strike annotation | text (sticky) note, free text |
| DOCX | character highlight | comment (review) |
| HWP | character shade colour (wired once the HWP char-shape command lands) | memo (`insert:comment`) |
| XLSX | cell fill | cell note / threaded comment |
| PPTX | text highlight | slide comment |
| EPUB | — (no standard) | — |

**External** (sidecar): kept outside the document, never modifying it.
Works for every format, including read-only files and EPUB.

## Sidecar files

One sidecar holds the annotations of one document. Three interchangeable
encodings carry the same records; a sidecar is read whichever it is, and
written in `office-reader-annotation-format` (`org` default).

Discovery when a document opens (all found are loaded, merged by id):
1. `DOC.annotations.org`, `DOC.annotations.tsv`, `DOC.annotations.el`
   beside the document (`DOC` = full file name, e.g. `report.pdf`);
2. the same names in `office-reader-annotation-directory`
   (default `~/.emacs.d/office-reader/annotations/`);
3. org files listed in `office-reader-annotation-org-files` whose
   `#+OFFICE_READER_DOCUMENT:` or org-noter `:NOTER_DOCUMENT:` names the
   document (base name match, then SHA-256 match);
4. any file loaded by hand with `M-x office-reader-annotations-load`.

New annotations go to the first writable sidecar already loaded, else a new
one beside the document (else in the annotation directory when the
document's folder is read-only).

### Location string

Every encoding stores a position as one location string, `key=value`
pairs separated by `;`:

| Format | Location | Example |
|---|---|---|
| PDF, HWP, DOCX | page (1-based) and rectangles in page points `x,y,w,h` | `page=3;rect=72,100.5,200,14;rect=72,116,120,14` |
| XLSX/CSV | sheet and A1 range | `sheet=Budget;range=B2:C4` |
| PPTX | slide (1-based), optional shape id | `slide=4;shape=12` |
| EPUB | CFI | `cfi=epubcfi(/6/8!/4/2[ch1]/10/1:0)` |

Each record also stores the selected text (`quote`). When the document
changed since (the SHA-256 recorded in the sidecar differs), the quote is
searched near the old location to re-anchor; an annotation whose quote is
gone is listed as orphaned, not drawn.

### Record fields

`id` (random hex), `kind` (`highlight` or `note`), `location`, `quote`,
`color` (name or `#rrggbb`), `note` (text, may be multi-line), `author`
(`user-full-name`), `created`, `modified` (ISO 8601).

### Org

```org
#+TITLE: Annotations: report.pdf
#+OFFICE_READER_DOCUMENT: report.pdf
#+OFFICE_READER_SHA256: 9f2c…

* Revenue grew 12% in Q3
:PROPERTIES:
:OR_ID:       5b1e0c7a
:OR_KIND:     highlight
:OR_LOCATION: page=3;rect=72,100.5,200,14
:OR_COLOR:    yellow
:OR_AUTHOR:   Tim
:OR_CREATED:  2026-12-12T09:30:00+0900
:END:
Check against the audited figure.
```

The heading is the quote (shortened); the body is the note. org-noter
files are read too: a heading with `:NOTER_PAGE: 3` (or `(3 . 0.4)`)
becomes a page note at that page (and vertical position).

### TSV

Header line then one record per line; tabs and newlines in values are
written as `\t` and `\n`:

```
id	kind	location	quote	color	note	author	created	modified
5b1e0c7a	highlight	page=3;rect=72,100.5,200,14	Revenue grew 12% in Q3	yellow	Check against the audited figure.	Tim	2026-12-12T09:30:00+0900	
```

A `#document: report.pdf` and `#sha256: …` comment line may precede the
header.

### Emacs Lisp

A single readable form (never evaluated, read with `read`):

```elisp
(office-reader-annotations
 :document "report.pdf" :sha256 "9f2c…"
 :records ((:id "5b1e0c7a" :kind highlight :location "page=3;rect=72,100.5,200,14"
            :quote "Revenue grew 12% in Q3" :color "yellow"
            :note "Check against the audited figure." :author "Tim"
            :created "2026-12-12T09:30:00+0900")))
```

## Display

- Paged views (PDF, HWP, DOCX): translucent rectangles in the record's
  colour on the page image; a note shows a small marker at the first
  rectangle's corner; hovering shows the note (image map `help-echo`).
- Grid: cell background in the colour, note marker in the cell corner.
- Deck: rectangle over the shape (or slide corner marker).
- EPUB text view: overlay face on the text range, note in `help-echo`.
- `office-reader-annotations-mode` (on by default in office-reader
  buffers) toggles drawing; native annotations are drawn by the engine.

## Commands (also in menus, context menus, Embark, tool strip)

| Command | Key | Action |
|---|---|---|
| `office-reader-annotate-highlight` | `C-c a h` | highlight the selection (external) |
| `office-reader-annotate-note` | `C-c a n` | note on the selection or page (external) |
| `office-reader-annotate-native-highlight` | `C-c a H` | highlight written into the document |
| `office-reader-annotate-native-note` | `C-c a N` | comment written into the document |
| `office-reader-annotations-list` | `C-c a l` | list the external set, jump on RET, `d` deletes (native ones: the format's comments pane) |
| `office-reader-annotation-next` / `-previous` | `C-c a ]` / `C-c a [` | move between annotations |
| `office-reader-annotation-edit` / `-delete` | `C-c a e` / `C-c a d` | at point or chosen |
| `office-reader-annotations-load` | `C-c a o` | load a shared sidecar |
| `office-reader-annotations-export` | `C-c a x` | write the external set as org/tsv/el |

External annotations need no edit mode (the document is not touched);
native ones need edit mode like any document edit, and undo with it.

## Decisions taken (reversible; the user may override)

- Default sidecar encoding org, beside the document — the user named org
  first, and beside-the-document makes "share this file" literal.
- org-noter compatibility is read-only: its files are shown, never
  rewritten in another layout.
- Rectangles are stored in page points (not pixels) so zoom, rotation and
  HiDPI do not move them.
- Sidecars are read with `read`/parsers only; no sidecar content is ever
  evaluated.
