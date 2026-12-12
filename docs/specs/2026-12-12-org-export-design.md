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

Every extension an engine really writes is a target (see Targets); the table above
names the engines that build the document.  Controls are in Fine-grained control and
ox-odt compatibility.

## Use

- Dispatcher: `C-c C-e O`, then `d p s x e h w` for DOCX PDF PPTX XLSX EPUB
  HWPX HWP, the capital letter exports and opens the file.  Load the backend
  first: `(with-eval-after-load 'ox (require 'office-reader-org-export))`.
  `m` (`M`: and open) asks for any other target with completion.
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

## Targets

A target is an id that names an engine and how that engine writes the file.
`office-reader-org-export-targets` (lisp/office-reader-org-export-targets.el) is
the table; the dispatcher, `#+EXPORT_FORMAT:`, the batch command and
`tools/org2office` all derive from it.  Several targets share an extension
(pdf, png, html, txt, md, rtf), so the id says which engine writes it.

| Target id | File | Engine and writer | Verified by (test `ore-target-<id>`) |
|---|---|---|---|
| `docx` `pdf` | .docx .pdf | word: `word-dyn-save` | existing DOCX and PDF tests |
| `docm` `dotx` `dotm` | .docm .dotx .dotm | word: `file.saveAs copy:true` | content type of `[Content_Types].xml` (macroEnabled, template) and the word module reopens docm and dotx |
| `odt` `ott` `fodt` | .odt .ott .fodt | word: `file.saveAs copy:true` | `mimetype` entry and `content.xml` text; `fodt` starts with `<office:document` |
| `rtf` `html` `md` `txt` `tex` | same | word: `file.saveAs copy:true` | `{\rtf`, `<html`, text, `\documentclass` |
| `xml` | .xml | word: `file.saveAs` flat OPC | `<pkg:package` |
| `wordml2003` | .xml | word: `file.saveAs format:wordml2003` | `<w:wordDocument` |
| `png` | `<base>-N.png` | word: `file.exportPng` per page | PNG magic on every page, numbered from 1 |
| `pptx` | .pptx | deck: `deck-dyn-save` | existing PPTX tests |
| `ppsx` `potx` | .ppsx .potx | deck: `file.export` | slide show and template content types |
| `slides-pdf` `notes-pdf` `handouts-pdf` | .pdf | deck: `file.export format:pdf layout:slides\|notes\|handouts` | `%PDF-` |
| `slides-png` `slides-jpg` | `<base>-N.png\|jpg` | deck: `file.export` per slide | PNG and JPEG magic, one file per slide |
| `slides-gif` | .gif | deck: `file.export format:gif` | `GIF89a` |
| `outline-md` `outline-rtf` `outline-txt` | .md .rtf .txt | deck: `file.export` | text of the outline |
| `xlsx` | .xlsx | grid: `grid-dyn-save` | existing XLSX tests |
| `xlsm` `xltx` `xltm` | .xlsm .xltx .xltm | grid: `file.saveAs` | content types (macroEnabled, template) |
| `csv` `tsv` | `<base>.csv`, or `<base>-<sheet>.csv` per table | grid: `file.saveAs` on each sheet | rows of the fruit table; one file per table |
| `xlsx-json` | .json | grid: `file.saveAs` (gridcraft JSON) | the JSON has a sheet per table |
| `xlsx-html` `xlsx-pdf` | .html .pdf | grid: `file.saveAs`, `file.exportPdf sheets:all` | `<table`, `%PDF-` |
| `epub` `epub3` | .epub | epub: version 3.0, navigation document | `office-reader-epub-dyn-metadata :version` is 3.0, `EPUB/nav.xhtml` present |
| `epub2` | .epub | epub: version 2.0, NCX, XHTML 1.1 chapters | version 2.0, `EPUB/toc.ncx`, no nav, no `epub:type`, validates |
| `hwpx` `hwp` | .hwpx .hwp | hwp: `hwp-dyn-save` | existing HWPX and HWP tests |
| `hwp-pdf` `hwp-html` `hwp-txt` | .pdf .html .txt | hwp: `file:print-to-pdf`, `file:export-html`, `hwp-dyn-text` | `%PDF-`, text |

Multi-file targets (`png`, `slides-png`, `slides-jpg`, `csv`, `tsv`) return the
first file; `office-reader-org-export-last-files` lists them all and the batch
command prints each.  The dispatcher keeps its single keys (`d p s x e h w`,
capital: export and open) and adds `m` and `M` ("More formats...") which ask
for any target with `completing-read`.

The EPUB engine had no EPUB 2 writer and the engines do not convert 2 to 3, so
`epub-dyn-new` gained a version argument (rust/epub-dyn/src/seed.rs): a 2.0 book
has an NCX instead of the navigation document and no `dcterms:modified`.  The
module must be rebuilt (`make module-epub`) for `epub2`.

**Not targets**: `ods` and `odp`.  Another change is writing those writers; add
`(ods "ods" grid saveas)` and `(odp "odp" deck export)` to the table and they appear
in every list.  `.doc`, `.xls`, `.ppt`, `.mht`, PDF/UA and PDF/X are not written by any engine
(docs/save-formats.md).

## Fine-grained control

Every control is an Org keyword, a per-element attribute or a headline
property.  They follow ox-odt and ox-latex: `#+DOCX_FONT:` is to `#+LATEX_HEADER:` what
`#+ATTR_DOCX: :width` is to `#+ATTR_LATEX: :width`.  One value syntax serves all targets:
lengths are `2cm`, `12pt`, `0.5in`, `5mm`, `10px`; a bare number is centimetres,
except font sizes and style metrics, where it is points.  Colours are `#RRGGBB`.

### Rules

1. **Names are checked.**  A keyword that starts with `DOCX_ PDF_ PPTX_ XLSX_ EPUB_ HWP_ PAGE_ ODT_`
   and names no control is an error (`unknown keyword #+DOCX_X:`).  A bad value is an error
   that names the keyword (`#+DOCX_PAGE_SIZE: bad page size`); a bad headline property
   names `:KEY:`; a bad attribute names the attribute and the element kind.
   Nothing is ignored silently.
2. **Another target's keyword is not an error.**  `#+PPTX_SIZE:` in a file exported to DOCX is
   unused, so one Org file can export to several formats.
3. **Precedence.**  The target's own keyword (`#+DOCX_PAGE_SIZE:`), then the unprefixed one
   (`#+PAGE_SIZE:`), then the ox-odt alias.  For attributes: the target's own `#+ATTR_<TARGET>:`
   (checked, a key the target cannot honour is an error), then the keys another target's
   line shares with this one (an `#+ATTR_DOCX: :span t` also spans a PPTX table), then `#+ATTR_ODT:`.
   Headline property beats keyword for the same setting; attribute beats property.
4. **Pages.**  `#+PAGE_SIZE:`, `#+PAGE_MARGINS:`, `#+PAGE_ORIENTATION:`, `#+FONT:`, `#+FONT_SIZE:` are
   the fallbacks of every paged target (Word documents and HWP).

### Document keywords

| Keyword | Value | Targets | Engine command | Verified by |
|---|---|---|---|---|
| `#+DOCX_PAGE_SIZE:` / `#+PAGE_SIZE:` | `A3 A4 A5 B4 B5 Letter Legal Tabloid` or `21x29.7cm` | all Word targets, HWP | word `layout.size`; hwp `page:setup` | `ore-ctl-word-page-size-orientation-margins-columns`, `ore-ctl-word-toc-levels-and-neutral-page-size-fallback`, `ore-ctl-hwp-page-font-and-alignment` |
| `#+DOCX_ORIENTATION:` / `#+PAGE_ORIENTATION:` | `portrait` `landscape` | same | `layout.orientation`; `page:setup` | same |
| `#+DOCX_MARGINS:` / `#+PAGE_MARGINS:` | 1, 2 or 4 lengths (CSS order), or `normal narrow moderate wide mirrored` (Word) | same | `layout.margins`; `page:setup` | same |
| `#+DOCX_FONT:` / `#+FONT:` | `Latin` or `Latin; East Asian` | Word, HWP | `styles.modify Normal chr`; `format:char-shape` | `ore-ctl-word-font-size-line-spacing-and-styles`, hwp test |
| `#+DOCX_FONT_SIZE:` / `#+FONT_SIZE:` | points | Word, HWP | same | same |
| `#+DOCX_LANGUAGE:` | BCP 47, `ko-KR` | Word | `review.language default:true` | same (`<w:lang w:val="ko-KR"/>`) |
| `#+DOCX_HEADER:` `#+DOCX_FOOTER:` | text; `{page}` and `{pages}` are page number fields | Word | `insert.header`/`insert.footer`, `insert.field PAGE\|NUMPAGES` | `ore-ctl-word-header-and-footer-with-page-fields` |
| `#+DOCX_STYLE:` (repeatable) | `"Name" prop=value ...` with `font east-asia-font size bold italic color background align space-before space-after line-spacing indent first-indent page-break-before based-on` | Word | `styles.create`, `styles.modify` | same |
| `#+DOCX_COLUMNS:` | `N [gap=2cm] [rule]` | Word | `layout.columns` | `ore-ctl-word-page-size-orientation-margins-columns` |
| `#+DOCX_LINE_SPACING:` | `1.5`, `exactly 18pt`, `atleast 14pt` | Word | `styles.modify Normal para.lineSpacing` | same |
| `#+DOCX_TOC_LEVELS:` | 1-9, the depth of `#+TOC: headlines` without a number | Word | `references.toc levels` | `ore-ctl-word-toc-levels-and-neutral-page-size-fallback` |
| `#+PDF_A:` | `off 2b 3b` (`PDF/A-2b`) | every target that writes a .pdf | pdf engine `pdfa_convert`, checked with `pdfa_verify` | `ore-ctl-pdf-a-marker`, `ore-ctl-pdf-controls-also-reach-slide-pdf` |
| `#+PDF_VERSION:` | `1.4 1.5 1.6 1.7 2.0` | same | `doc_optimize compatibility` | `ore-ctl-pdf-version-encryption-and-permissions` |
| `#+PDF_PASSWORD:` `#+PDF_OWNER_PASSWORD:` | passwords | same | `doc_protect` | same: the file refuses opening without the password |
| `#+PDF_PERMISSIONS:` | `printing=none\|low\|high changes=none\|pages\|fill-sign\|comment-fill-sign\|any-except-extract copy=yes\|no`; needs the owner password | same | `doc_protect` | same |
| `#+PDF_CIPHER:` | `aes-256 aes-128 rc4-128 rc4-40` | same | `doc_protect compatibility` | same |
| `#+PPTX_SIZE:` | `16:9`, `4:3`, `WxH` | PPTX | deck `design.slideSize` (media is laid out on the new width) | `ore-ctl-pptx-size-transition-background-layout-notes-hidden` |
| `#+PPTX_THEME:` | theme name | PPTX | `design.theme` | `ore-ctl-pptx-theme-and-bad-layout-name-the-key` |
| `#+PPTX_LAYOUT:` | layout name for slides with bullets | PPTX | `slide.layout` | same, per-headline |
| `#+PPTX_TRANSITION:` | `fade 700ms`, `push`, `none` | PPTX | `transition.set` | `ore-ctl-pptx-size-transition-...` |
| `#+PPTX_BACKGROUND:` | `#RRGGBB` | PPTX | `design.background` | same |
| `#+PPTX_FOOTER:` `#+PPTX_SLIDE_NUMBERS:` | text; `yes\|no` | PPTX | `design.headerFooter` | `ore-ctl-pptx-footer-and-slide-numbers-and-notes-attribute` |
| `#+PPTX_SLIDE_LEVEL:` `#+PPTX_TEMPLATE:` `#+DOCX_TEMPLATE:` `#+HWP_TEMPLATE:` | as before | | | existing tests |
| `#+XLSX_FREEZE:` | `row`, `column`, `B2`, `none` | XLSX | grid `view.freezeTopRow`, `view.freezeFirstColumn`, `view.freezePanes` | `ore-ctl-xlsx-freeze-widths-formats-and-sheet-names` |
| `#+XLSX_COLUMN_WIDTHS:` | `A=24 B:C=12` (characters) | XLSX | `home.columnWidth` | same |
| `#+XLSX_NUMBER_FORMATS:` | `B=0.00 C=Percentage` (a name of the engine or a code; `_` is a space) | XLSX | `home.numberFormat` | same |
| `#+XLSX_SHEET_NAMES:` | comma separated, per table in order | XLSX | `sheet.rename`, `home.insertSheet` | same |
| `#+EPUB_VERSION:` | `2` or `3` | `epub` (the ids `epub2`, `epub3` fix it; a conflict is an error) | `epub-dyn-new` version | `ore-ctl-epub-version-cover-and-language`, `ore-ctl-epub-version-three-and-conflict` |
| `#+EPUB_COVER:` | picture file | EPUB | a cover page as the first chapter, picture stored as `EPUB/images/cover.*` | same |
| `#+EPUB_LANGUAGE:` | BCP 47 | EPUB | `dc:language`, `xml:lang` | same |
| `#+HWP_PAGE_SIZE:` `#+HWP_MARGINS:` `#+HWP_ORIENTATION:` `#+HWP_FONT:` `#+HWP_FONT_SIZE:` | as the Word ones | HWPX, HWP and their targets | `page:setup`, `format:char-shape` | `ore-ctl-hwp-page-font-and-alignment` |

### Element attributes

`#+ATTR_DOCX:`, `#+ATTR_PPTX:`, `#+ATTR_XLSX:`, `#+ATTR_EPUB:` (also `#+ATTR_HTML:`) and
`#+ATTR_HWP:` (also `#+ATTR_HWPX:`) before an element.  A key the target does not
honour on that element is `unsupported <element> attribute :key`.

| Element | Word targets | PPTX | XLSX | EPUB | HWP |
|---|---|---|---|---|---|
| picture | `:width :height :scale :rel-width :align :anchor` (only `as-char`) `:category` | `:width :height :align` | none | `:width :height :rel-width :align` (CSS) | none |
| table | `:span :style :widths :colwidths :rel-width :align :font :size :color :bold :background :border :valign :caption-position :category :cell-style` | `:span` | `:chart :freeze :colwidths :number-format :sheet :formula :font :size :color :bold :background :align :valign :wrap` | `:align :font :size :color :bold :background :border :style` (class) | `:span` |
| paragraph | `:style :align :font :size :color :bold :background :page-break before` | `:notes t` (the paragraph becomes the speaker notes) | none | `:align :font :size :color :bold :background :border :style` (class) | `:align :style` (a style id) |

Verified by `ore-ctl-word-section-and-paragraph-properties`, `ore-ctl-word-table-and-picture-attributes`,
`ore-ctl-pptx-picture-size-and-alignment`, `ore-ctl-epub-attributes-become-css`,
`ore-ctl-xlsx-freeze-widths-formats-and-sheet-names`, `ore-ctl-hwp-page-font-and-alignment`.

`:width`, `:height` take lengths (a bare number is cm); `:colwidths "3cm 2cm"` are absolute and
`:widths "3 1"` relative; `:size` is a font size in points; `:border "1pt solid #000000"`;
`:valign top|middle|bottom`; `:caption-position below` puts a table caption after the table.

### Headline properties

| Property | Targets | Effect |
|---|---|---|
| `:DOCX_PAGE_BREAK_BEFORE: yes` | Word | the heading starts a page (`para.pageBreakBefore`) |
| `:DOCX_SECTION: landscape columns=2 gap=1cm` | Word | a new section starts at the heading with that orientation and columns (`layout.break nextPage`, `layout.orientation`, `layout.columns`); the next `:DOCX_SECTION:` (`portrait`) ends it |
| `:DOCX_STYLE: Heading 2` | Word | the heading takes that paragraph style |
| `:PPTX_LAYOUT:` `:PPTX_BACKGROUND:` `:PPTX_TRANSITION:` `:PPTX_NOTES:` `:PPTX_HIDDEN: yes` | PPTX | the slide of that headline: `slide.layout`, `design.background`, `transition.set`, `slide.notes`, `slide.hide` |
| `:XLSX_SHEET:` `:XLSX_FREEZE:` `:XLSX_COLUMN_WIDTHS:` `:XLSX_NUMBER_FORMATS:` | XLSX | the tables under the headline; the innermost headline wins |
| `:HWP_STYLE: 12` `:HWP_PAGE_BREAK_BEFORE: yes` | HWP | the style id of the template for the heading; a page break before it |

Verified by `ore-ctl-word-section-and-paragraph-properties`, the PPTX and XLSX tests above and
`ore-ctl-unknown-headline-property-and-bad-value-name-the-property`.

### What an engine cannot honour

| Control | Why | Behaviour |
|---|---|---|
| picture `:anchor` other than `as-char` | the word engine places pictures in the text line | error naming the value |
| picture `:caption-position` | captions of pictures are numbered after the picture | not accepted (unsupported attribute) |
| `#+PDF_A: 1b`, `PDF/UA`, `PDF/X` | the pdf engine writes PDF/A-2b and 3b only | error |
| `#+PDF_A:` with a password | PDF/A forbids encryption | error |
| EPUB cover as package `cover-image` metadata | the engine adds files to the manifest but not properties | a cover page is the first chapter |
| `#+HWP_MARGINS:` presets, picture sizes in HWP | `page:setup` takes lengths; `insert:image` takes a path only | error / unsupported attribute |
| `#+PPTX_THEME:` names the engine does not have | `design.theme` | error naming `#+PPTX_THEME:` |
| table `:font` `:size` etc. in PPTX and HWP | no per-table text formatting command in the deck and hwp catalogs | unsupported attribute |

## ox-odt compatibility

Org files written for ox-odt (https://github.com/kjambunathan/org-mode-ox-odt, GPL-3.0) export through
this backend with the same meaning where an engine can honour it.  `#+ODT_*` keywords and `#+ATTR_ODT:`
are aliases of the neutral controls; our own `#+ATTR_<TARGET>:` wins when both are present.  What
no engine can honour is an error naming the key, except purely cosmetic ODF-only style injections, which are
a recorded warning (`office-reader-org-export-warnings`, also printed as a message).
The fixtures in test/fixtures/org were written for this package from the ox-odt manual
(test/fixtures/org/SOURCES.md): ox-odt ships no Org sample files.

### Keywords

| ox-odt | Here | Verified by (`ore-odt-*`) |
|---|---|---|
| `#+ODT_STYLES_FILE:` (a name or `("file" ("styles.xml" ...))`) | the Word template (`#+DOCX_TEMPLATE:` wins); `.docx .dotx .docm .dotm .odt .ott`; other types are an error | `styles-file-is-the-word-template`, `things-no-engine-honours...` |
| `#+ODT_PREFERRED_OUTPUT_FORMAT:` | the default batch target when `#+EXPORT_FORMAT:` is absent: `docx pdf odt rtf txt html`; `doc` is an error | `preferred-output-format-picks-the-batch-target` |
| `#+ODT_DOCUMENT_PROPERTIES:` + the named keywords | custom document properties (`file.properties custom`) | `document-properties-description-keywords-and-subtitle` |
| `#+DESCRIPTION:` `#+KEYWORDS:` `#+SUBTITLE:` | document comments, keywords and subject | same |
| `#+ODT_ENDNOTE_REGEXP:` | footnotes whose text matches become endnotes (`references.endnote`) | `header-footer-blocks-endnote-regexp-and-section-block` |
| `#+ODT_MATH_SYNTAX:` | `latex` only; `starmath` is an error (the engine converts LaTeX) | `things-no-engine-honours...` |
| `#+ODT_CONTENT_TEMPLATE_FILE:` | error: an ODF `content.xml` template has no equivalent; use `#+DOCX_TEMPLATE:` | same |
| `#+ODT_EXTRA_STYLES:` `_EXTRA_AUTOMATIC_STYLES:` `_AUTOMATIC_STYLES:` `_MASTER_STYLES:` `_EXTRA_IMAGES:` `_EXTRA_META:` `_APP:` `_PRETTIFY_XML:` `_VALIDATE:` `_DISPLAY_OUTLINE_LEVEL:` | warning: ODF XML or viewer settings | `cosmetic-keywords-warn-and-do-not-fail` |
| `#+ODT:` (raw ODF XML) | error | `things-no-engine-honours...` |
| `#+TOC: headlines N`, `tables`, `figures`, `listings`; `#+PAGEBREAK:`; `#+CAPTION:` | already supported (numbered captions; `local` stays an error) | existing tests |
| `#+begin_header` / `#+begin_footer` (with `:page-style "Standard"`) | the document header and footer; `{page}` `{pages}` fields; other page styles are an error; EPUB, PPTX, XLSX warn | `header-footer-blocks-endnote-regexp-and-section-block` |
| `#+begin_section`, `#+begin_paragraph` | their contents | same |
| `#+begin_textbox`, `#+begin_customshape`, `#+begin_annotation` | error: ODF frames, shapes and annotations | `things-no-engine-honours...` |

### `#+ATTR_ODT:`

| Key | Here | Verified by |
|---|---|---|
| `:style` | table: `table.style`; paragraph: `para.style` | `list-table-style-widths-and-category` |
| `:p-style` | `:cell-style`: the paragraph style of the whole table | same |
| `:width :height :scale :rel-width` | the same attributes (a bare number is cm, as in ox-odt) | `attributes-yield-to-our-own`, `list-table-...` |
| `:anchor` | `as-char` only; `paragraph`, `page` and `char` are errors | `ore-ctl-unsupported-attribute-names-the-key-and-element` |
| `:widths "2,1,1,8"` | relative column widths | `list-table-...` |
| `:list-table t` | the list becomes a table: a top item is a row, the items of its sub-list are cells (one paragraph each); in every target | same |
| `:caption-position below` | tables | `ore-ctl-word-table-and-picture-attributes` |
| `:category "figure"` | the caption label (`Table`, `Figure`, ...) | `list-table-...` |
| `:page-break before` | paragraphs | `ore-ctl-word-section-and-paragraph-properties` |
| `:page-style :page-number :inner-frame :outer-frame :extra :shape :other-id :name :image :target :author :date :style-prefix :style-suffix :list-style :master-page :col-cookies :transpose` | error naming the key and why (ODF master pages, frames, shapes, annotations or features no engine has) | `things-no-engine-honours...` |

`:master-page`, `:col-cookies` and `:transpose` are not in the fork's source; they are errors like any unknown key.

## Testing

`test/office-reader-org-export-test.el` exports `test/fixtures/org/sample.org`
(Korean and English: headings, emphasis, lists, a spanned and captioned
table with formulas, a charted table, picture, footnotes, links, code,
example and quote blocks, math, `#+TOC:`, `#+PAGEBREAK:`, notes) to every
format and reopens the result with the same modules.  Run with
`make test-elisp`; formats whose module is missing are skipped unless
`OFFICE_READER_REQUIRE_MODULES` lists them.
`test/office-reader-org-export-targets-test.el` exports the sample to every target in
the Targets table and checks magic or content type, and `epub2` also with the engine's
validator; `test/office-reader-org-export-controls-test.el` exports the fixtures
`test/fixtures/org/controls-*.org` and reopens the files to read each control back
(section page setup through `layout.pageSetup`, slide layout, background, transition,
hidden and notes through `slide.inspect`, EPUB version through
`office-reader-epub-dyn-metadata`, PDF/A through `pdfa_verify`, encryption by opening
without and with the password, HWP page setup through the `page-setup` query, package XML
where no module command exposes the value).  The epub module must be the one built from
rust/epub-dyn in this commit (`epub2`).
