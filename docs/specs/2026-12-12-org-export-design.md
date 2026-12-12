# Org export to office formats: design (2026-12-12)

Request (user, 2026-12-12): the package can edit and save office files, so
add an Org export that continues from existing Org documents.  References:
orgmk (batch export with stale-only rebuilds) and ox-odt (named styles,
template file, `#+ATTR_ODT` vocabulary, per-category caption numbering).
The export goes through this package's own engines (Rust dynamic modules);
never pandoc or LibreOffice.

`lisp/office-reader-org-export.el` defines the Org export backend `office`.

| Format | Engine | Built from |
|---|---|---|
| DOCX, PDF | word module (`office-reader-word-dyn`) | ox-html transcoding, HTML import, then a post-pass of engine commands |
| PPTX | deck module | block list |
| XLSX | grid module | the Org tables |
| EPUB | epub module (`office-reader-epub-dyn-new`, added for this) | ox-html transcoding split at top-level headings |
| HWPX, HWP | hwp module | block list, typed into the engine |

## Use

- Dispatcher: `C-c C-e O`, then `d p s x e h w` for DOCX PDF PPTX XLSX EPUB
  HWPX HWP, the capital letter exports and opens the file.  Load the backend
  first: `(with-eval-after-load 'ox (require 'office-reader-org-export))`.
- Lisp: `(office-reader-org-export-to-file 'docx)`.
- Batch: `emacs --batch -l office-reader-org-export FILE.org -f
  office-reader-org-export-batch docx pptx`.  Without format names the
  `#+EXPORT_FORMAT: docx pdf` keyword decides; neither is an error that
  lists the known formats, and any export failure exits with status 1.
- `tools/org2office [-r] [-f] [-n] [FORMAT...] PATH...` and
  `tools/org2office.mk` (`%.docx: %.org` ... pattern rules) rebuild only
  outputs older than their Org file, like orgmk; `-r` recurses.
- Tables (`#+TBLFM:`) and dynamic blocks are updated first, in a copy of the
  buffer (`office-reader-org-export-update-before-export`); the source is
  never touched.  A subtree export is not updated.
- Images and templates resolve relative to the Org file.  A missing file is
  an error that names it; a remote picture is an error.

## Keywords

| Keyword | Format | Meaning |
|---|---|---|
| `#+TITLE:` `#+AUTHOR:` `#+DATE:` `#+LANGUAGE:` | all | title block / title slide / EPUB and document metadata; `ko` also makes HWPX captions `표` `그림` |
| `#+DOCX_TEMPLATE: file` | DOCX, PDF | `tools.updateStyles` takes the template's styles; direct formatting of the HTML import is reset and the inline emphasis re-applied, so the styles show |
| `#+PPTX_TEMPLATE: file` | PPTX | the deck is opened from the file, so its layouts and theme apply; its own slides are removed |
| `#+HWP_TEMPLATE: file` | HWPX, HWP | the document is opened from the file and its body replaced; styles and page setup stay |
| `#+PPTX_SLIDE_LEVEL: n` | PPTX | headings of level n are slides (default 1); shallower ones are section slides, deeper ones bullets |
| `#+EXPORT_FORMAT: f ...` | batch, tool | formats to build when none is named |
| `#+TOC: headlines [N]` | DOCX, PDF | a real table of contents with page numbers; the other formats ignore it (EPUB has its navigation document) |
| `#+TOC: tables` / `figures` / `listings` | DOCX, PDF | a list of the captions (no page numbers) |
| `#+PAGEBREAK:` | DOCX, PDF, HWPX, HWP | page break (DOCX: the next paragraph starts the page); EPUB breaks the page in CSS; PPTX ignores it |
| `#+CAPTION:` | tables, figures, code | `Table N`, `Figure N`, `Listing N`, numbered per category |
| `#+NAME:` / caption | XLSX | sheet name |
| `#+BEGIN_NOTES` or a `:NOTES:` drawer | PPTX | speaker notes; left out of other formats |

Attributes follow the ox-odt vocabulary.  `#+ATTR_DOCX:`:

| Attribute | On | Meaning |
|---|---|---|
| `:width 8cm` | picture | width; a bare number is cm, units `cm mm in pt px` |
| `:scale 0.5` | picture | factor of the natural size |
| `:rel-width 60` | picture, table | percent of the text width |
| `:span t` | table | a cell `<` joins the cell on its left, `^` the one above |
| `:widths "3 1 1 1"` | table | relative column widths |
| `:style Name` | table | table style (`table.style`) |

`#+ATTR_XLSX: :chart column` makes a chart (`column bar line pie ...`) of
the table.  The table attributes `:span` also apply to PPTX and HWPX tables.
Any other attribute is an error that names it.

## DOCX and PDF

Org is transcoded by an ox-html derived backend (`office-reader-org-export-html`)
into flat HTML, which the word module imports.  What HTML cannot carry is a
token (`ZQ<n>QZ`) in the HTML; after import the post-pass selects each token,
deletes it and runs the engine command.  PDF is the same document saved with
a `.pdf` name.

| Org | Result |
|---|---|
| headline | `Heading N` style (heading text, TODO keyword; numbering when `num:t`) |
| paragraph, `*bold*` `/italic/` `_underline_` `+strike+` | text with the character formats |
| `~code~` `=verbatim=` | monospace |
| `H_{2}O` `x^2` | subscript, superscript |
| link | hyperlink |
| plain, ordered, nested lists; checkboxes | lists |
| description list | bold term paragraph, then text |
| table | grid table, header row for a table with a rule, column alignment, `colspan` and `rowspan` (`:span t`), numbered caption above |
| file image | picture sized by the attributes, numbered caption below |
| src, example, fixed-width block | `Code` paragraphs in Courier New, `Listing N` caption |
| quote block | `Quote` style |
| footnote | real footnote (text only, no markup) |
| `\(..\)`, `$..$`, `\[..\]`, `equation` | OMML equation (display for environments and `\[ \]`) |
| `#+BEGIN_NOTES` | dropped |

Lost: syntax colouring, markup inside footnote text, `table.el` tables
(error), `#+TOC: ... local` (error), source line numbers.

## PPTX

Title slide from `#+TITLE:` (author and date as subtitle).  Each heading of
the slide level opens a slide: the text, lists, code lines and quotes are its
bullets (depth by list nesting and by deeper headings, at most five levels),
tables and pictures stack in a right-hand column (scaled to stay on the
slide), `#+BEGIN_NOTES` are the speaker notes, and footnote marks `[n]` with
the note text appended to the notes.  Equations are text.  Lost: inline
emphasis inside bullets, code indentation and monospace, table cell markup.

## XLSX

One sheet per Org table, named by `#+NAME:`, else the caption, else
`Table N` (31 characters, no `[]:*?/\`, unique).  Numbers are numbers, the
rest text.  `#+TBLFM:` results are kept as values; a formula made of
references (`$2`, `@3$4`, ranges `@2$4..@3$4`), numbers, `+ - * / ( )` and
`vsum vmean vmax vmin vcount` is written as a spreadsheet formula
(`=B2*C2`, `=SUM(D2:D3)`), anything else keeps its value.  The rows above
the first rule are bold; `:chart` adds a chart.  No table is an error.

## EPUB

A chapter (`EPUB/text/chapter-N.xhtml`) per top-level headline, preceded by a
title page from `#+TITLE:` (and any text before the first headline).  The
navigation document nests the headlines; links between chapters are
rewritten to the chapter files; each chapter carries the footnotes it
refers to; pictures are copied to `EPUB/images/`.  Tables keep `<caption>`,
pictures `<figure>`.  Metadata: title, author as creator, language, a
`urn:uuid` identifier.  The result is checked with the module's validator
(and epubcheck when installed); an error aborts the export.

## HWPX and HWP

Typed into the engine through its caret commands: title, headings (styles
`개요 1..9`), paragraphs with bold, italic, underline, strike, sub- and
superscript and hyperlinks, lists with typed markers (`•`, `1.`), tables
(header row bold, numbers right-aligned), pictures, real footnotes,
display equations (LaTeX converted to the HWP equation script: `\frac`,
`\sqrt`, Greek letters, `\cdot`), page breaks, code lines, captions
(`표 1: ...` for `#+LANGUAGE: ko`).  HWP is the same document saved as
`.hwp`.

Engine limits that shape the output (found by experiment): the engine
cannot move the caret back into a paragraph that holds a footnote mark, so a
paragraph with several footnotes continues in a new paragraph after each
mark, and formats and links are applied before the notes.  Inline math stays
text, spans are not merged (covered cells are empty), code is not
monospace (no font command), and a footnote inside a table cell is dropped.

## Testing

`test/office-reader-org-export-test.el` exports `test/fixtures/org/sample.org`
(Korean and English: headings, emphasis, lists, a spanned and captioned
table with formulas, a charted table, picture, footnotes, links, code,
example and quote blocks, math, `#+TOC:`, `#+PAGEBREAK:`, notes) to every
format and reopens the result with the same modules.  Run with
`make test-elisp`; formats whose module is missing are skipped unless
`OFFICE_READER_REQUIRE_MODULES` lists them.
