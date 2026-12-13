# Save formats per engine

What each engine can read and write, found in the engine sources (wordcraft
56d7f3a, deckcraft 463487f, gridcraft 2acbe10, pdfcraft fork ea4796d, rhwp 0.9.2, rbook 0.7.13 plus zip
in `rust/epub-dyn`) and then proved by saving a fixture in every listed format and opening the result
again with our own module (or `file(1)` / a content-type check where no module reads the format).
`office-reader-save-formats` (lisp/office-reader-formats.el) lists exactly the "write: yes" rows;
`test/office-reader-formats-test.el` writes every registry entry and reopens it.

Columns: **how** is the engine call behind the registry id; **verified by** names the reopen check.
"M" is the module that reopened the file.  Rows marked `no` have no writer and say why.

Unsaved edits are included in every copy: each writer reads the live engine document, not the file.
Copies never touch the buffer's file, modified flag or undo history, except the rows marked
**visits**, which go through `office-reader-write-file` and so leave the buffer visiting the new file.

## HWP (rhwp 0.9.2, `rust/hwp-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| HWP 5.x | .hwp | yes | yes, **visits** | binary CFB (what Hancom 2010-2024 open) | `hwp-dyn-save doc file "hwp"` | M=hwp reopen, 3 pages |
| HWPX | .hwpx | yes | yes, **visits** | OWPML zip | `hwp-dyn-save doc file "hwpx"` | M=hwp reopen, 3 pages; .hwp source saved as .hwpx reopens |
| HWP 3.0, HML | .hwp (3.0), .hml | yes | no | rhwp parses them (`FileFormat::Hwp3`, `Hml`); it has no serializer for either | - | - |
| PDF | .pdf | no | yes, copy | all pages, vector text, from the page SVGs; no range, no PDF/A | execute `file:print-to-pdf` | M=pdf page count equals HWP page count |
| HTML | .html | no | yes, copy | one file, the document HTML the viewer uses | execute `file:export-html` | content check (`<html`, text of the first paragraph) |
| Text | .txt | no | yes, copy | UTF-8 or UTF-16 (chosen), BOM optional | `hwp-dyn-text` then `write-region` | read back, text equal |
| DOC / DOCX / ODT | - | no | no | `file:export-doc` is not an engine command in rhwp 0.9.2 | - | execute returns "not an engine command of the hwp catalog" |

Pitfall found while auditing: `hwp-dyn-save` with a nil format writes the format the document was opened
in whatever the file name says, so `save(... "x.pdf")` silently produces an HWPX zip.  The registry always
passes the format explicitly and never offers a name-driven save.

## PDF (pdfcraft fork ea4796d, `rust/pdf-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| PDF (own file) | .pdf | yes | yes, **visits** | mode `auto` (engine chooses), `incremental` (appends a revision, keeps signatures), `full` (rewrite) | `pdf-dyn-save doc file nil\|t\|'full` | M=pdf reopen, page count |
| PDF, optimised | .pdf | - | yes, copy | preset `standard`/`mobile`; PDF version `retain`/1.4/1.5/1.6/1.7/2.0 ("PDF versions"); object streams, merge fragments, discard objects (Acrobat PDF Optimizer) | tool `doc_optimize` | file(1) says version 1.4 for 1.4; smaller than the source |
| PDF, reduced size | .pdf | - | yes, copy | Acrobat "Reduce File Size"; writes nothing when it would not be smaller (`written` false) | tool `doc_reduce` | page count; size |
| PDF/A-2b | .pdf | - | yes, copy | XMP identification, sRGB output intent, fixes what can be fixed | tool `pdfa_convert level 2b`, full save of a scratch copy | `pdfa_verify` on the saved file: `compliant true`, `pdfa PDF/A-2b` |
| PDF/A-3b | .pdf | - | yes, copy | same, level 3b (embedded files allowed) | `pdfa_convert level 3b` | `pdfa_verify level 3b` compliant |
| PDF/A-1b | - | - | no | the engine implements 2b and 3b only | - | `pdfa_convert` schema: level `2b`\|`3b` |
| PDF/UA, PDF/X | - | - | no | no converter: the engine can verify (`print_readiness`, "does not check PDF/X") and tag (`accessibility_autotag_apply`), but cannot write a PDF/UA or PDF/X conformant file or its identification | - | tool list has no writer |
| Linearized (Fast Web View) | - | - | no | no writer; pdfcraft only reads the linearization trailer (crates/preflight/src/trailer.rs) | - | `grep -ril linearize` over the crates |
| PDF, encrypted | .pdf | needs password | yes, copy | open password, permissions password, printing none/low/high, changes none/pages/fill-sign/comment-fill-sign/any-except-extract, copy, accessibility, cipher AES-256 / AES-128 / RC4-128 / RC4-40, encrypt metadata | tool `doc_protect` on a scratch copy, then full save | opening without password fails ("protected by a password"); with it 4 pages |
| PDF, flattened | .pdf | - | yes, copy | merge comments and/or form fields into the page content | tool `doc_flatten` on a scratch copy, then full save | M=pdf reopen |
| PDF, some pages | .pdf | - | yes, copy | page range (`1-3,5`) | tool `page_extract` | page count equals the range size |
| Image per page | .png .jpg .tif | - | yes, copy | PNG, JPEG (quality 1-100), TIFF; DPI 18-1200 (default 150); page range; files `<name>_page_<n>.<ext>` in a folder | tool `doc_export_images` | magic bytes; count equals range size |
| Embedded images | .jpg .png | - | yes, copy | the pictures used by the pages, minimum size | tool `doc_export_all_images` | listed in the audit only (not a document format) |
| Text | .txt | - | yes, copy | reading order, pages separated by form feed | tool `doc_export_text` | form-feed count = pages - 1 |
| Word, PowerPoint, HTML, RTF, Markdown | .docx .pptx .html .rtf .md | - | yes, copy | `docx` flow text; `pptx` one slide per page; `html` rich or simple (`html_mode`) | tool `doc_export_office` | M=word reopens .docx, M=deck reopens .pptx |
| Comments / form data | .xfdf .fdf .xml .csv .txt .xdp | - | yes, copy | `what` all / comments / fields | tool `doc_export_data` | XML parse |
| Kindle Print Replica | .azw4 | yes (the PDF inside, read-only) | **Save As PDF** extracts the PDF byte for byte (`azw4-pdf` in dired convert; in the buffer `C-x C-w` to a `.pdf`); no write-back to AZW4 | the book is a PDF in a Palm database; saving in place or under another extension is refused; the other PDF export entries work on the opened PDF | `pdf-dyn-azw4-extract` | `rust/pdf-dyn/tests/azw4.rs`, `test/office-reader-azw4-test.el` (`ora4-save-as-pdf-writes-the-pdf-that-was-inside`) |

## EPUB (rbook 0.7.13 + zip, `rust/epub-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| EPUB 2.0.1 | .epub | yes | yes, **visits** | the package keeps the version it was opened with: an EPUB 2 book saves as `version="2.0"` | `epub-dyn-save` (atomic zip rewrite) | metadata `:version` "2.0" after reopening epub2.epub copy |
| EPUB 3.x (incl. fixed-layout) | .epub | yes | yes, **visits** | same: EPUB 3 saves as "3.0" | `epub-dyn-save` | metadata `:version` "3.0" for epub3-ko.epub copy |
| EPUB 2 <-> 3 conversion | - | - | no | the engine edits the package in place; nothing rewrites the OPF version, the navigation document or the NCX | - | `book.rs:680` `save` only re-zips the store |
| Plain text | .txt | - | yes, copy | every spine item rendered by shr, chapters separated by a blank line | `epub-dyn-chapter-xhtml` + shr | read back; contains the first chapter's text |
| Image / PDF | - | - | no | the module has no layout engine (pages are shr text); print goes through ps-print | - | - |
| MOBI, PRC, AZW, AZW3 (KF8) | .mobi .prc .azw .azw3 .kf8 | yes (converted to EPUB in memory by boko 0.6.0) | no write-back; **Save As EPUB** (`epub-save`, **visits**) | a converted book is read-only: editing, saving in place and saving under any name not ending in `.epub` are refused with the Save As EPUB hint; the saved file is an EPUB 3 package and the buffer continues as that editable book | `epub-dyn-save` after `epub-dyn-open` converted the file | `rust/epub-dyn/tests/kindle.rs` (save reopens as an EPUB, wrong extensions write nothing, the source is byte-identical), `test/office-reader-epub-viewing-converted-test.el` (`orec-save-as-epub-writes-a-book-that-reopens-and-edits`) |
| FB2, FB2.zip | .fb2 .fb2.zip | yes (own converter to EPUB) | no write-back; **Save As EPUB** | same as above | `epub-dyn-save` | `rust/epub-dyn/tests/fb2.rs` (`the_real_book_saves_as_an_epub_that_reopens`), same ERT test |
| KFX, KPF, AZW8, Topaz (.tpz .azw1), DRM-protected Kindle books | .kfx .kpf .azw8 .tpz .azw1 | refused, never read or decrypted | no | KFX says `KFX is not supported; convert it to EPUB or AZW3 first`; DRM and Topaz say `DRM-protected (scheme); office-reader does not remove DRM` | `office-common::kindle` | `orec-kfx-is-refused-with-a-conversion-hint`, `orec-drm-mobi-is-refused-by-name`, `orec-topaz-is-refused-as-drm` |

## Grid: XLSX, XLS, ODS, CSV (gridcraft 2acbe10, `rust/grid-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| Excel workbook | .xlsx | yes | yes, **visits** | all sheets, styles, charts | `grid-dyn-save` | M=grid reopen: 3 sheets |
| Macro-enabled workbook | .xlsm | yes | yes, copy | package kind from the extension (keeps the VBA project when the source had one) | execute `file.saveAs` | content type `...macroEnabled.main+xml`, M=grid reopen |
| Template | .xltx .xltm | yes | yes, copy | template package kind | `file.saveAs` | content type `...template.main+xml`, M=grid reopen (.xltx) |
| Excel 97-2003 | .xls .xlt | yes | no | "supported for import only" (`io.rs` save_bytes_as) | - | error text |
| Excel binary, SYLK | .xlsb .slk | yes | no | "supported for (data) import only" | - | error text |
| OpenDocument spreadsheet | .ods | yes, values only (the engine imports typed values, shown text and merges; formulas become their cached results, styles and objects are dropped) | yes, copy | written by `rust/grid-dyn/src/ods` (no LibreOffice, no other tool); see "ODS writer" below | `grid-dyn-save-ods` | independent reader `craft-ods` (values, types, formulas), M=grid reopen (sheets, values, merges), ERT `test/office-reader-ods-test.el` |
| CSV | .csv | yes | yes, copy | active sheet or every sheet (`<base>-<sheet>.csv`); delimiter comma, semicolon, tab, pipe, space or custom; UTF-8, UTF-8 with BOM, UTF-16LE/BE with BOM, Latin-1, CP949, EUC-KR, Shift-JIS, GBK ...; quoting minimal or all; shown text or raw values; formulas always as values | `office-reader-grid-save-text` (Lisp, from `grid-dyn-viewport`) | round trip through the import wizard, cell for cell |
| TSV | .tsv .tab .txt | yes | yes, copy | same options, tab delimiter | same | same |
| gridcraft JSON | .json | yes | yes, copy | native lossless format | `file.saveAs` | M=grid reopen |
| HTML table | .html .htm | yes | yes, copy | active sheet | `file.saveAs` / `file.exportHtml` | M=grid reopen (reads the table back) |
| PDF | .pdf | no | yes, copy | sheets active/all, cell range `A1:F40`, fit to page, honours Page Setup | `file.exportPdf` | M=pdf page count (3 for the 3-sheet fixture, 1 for A1:B3) |
| Markdown, DBF | - | - | no | `file.saveAs` answers "unknown file format. Save as .xlsx, .csv, .tsv, .json or .html." | - | error text |

## Deck: PPTX, PPT, ODP (deckcraft 463487f, `rust/deck-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| PowerPoint presentation | .pptx | yes | yes, **visits** | | `deck-dyn-save` | M=deck reopen, 8 slides |
| PowerPoint show | .ppsx | yes | yes, copy | content type `...slideshow.main+xml` | `file.export` (does not reset the modified flag, unlike `file.saveAs`) | content type; M=deck reopen |
| PowerPoint template | .potx | yes | yes, copy | content type `...template.main+xml` | `file.export` | content type; M=deck reopen |
| DeckCraft native | .deckcraft | yes | yes, copy | zip with the engine's own model | `file.export` | M=deck reopen |
| PowerPoint 97-2003, shows | .ppt .pps | yes (old-talk.pps fixture) | no | "DeckCraft cannot save this file type; save as .pptx, .potx, .ppsx, .deckcraft, .pdf, .png, .jpg/.jpeg, .gif, .txt, .md or .rtf" | - | error text |
| OpenDocument presentation | .odp | no (deckcraft has no ODP reader, so an `.odp` cannot be opened in this package) | yes, copy | written by `rust/deck-dyn/src/odp` (no LibreOffice, no other tool); see "ODP writer" below | `deck-dyn-save-odp` | own reader in the Rust tests (slides, texts, notes, hidden flag, shapes, pictures, tables, masters), package and XML well-formedness, ERT `test/office-reader-odp-test.el`; slides checked by eye against deckcraft's own render |
| Macro-enabled, Keynote, HTML, SVG | .pptm .key | pptm: yes | no | same error | - | error text |
| PDF | .pdf | no | yes, copy | layout slides / notes / handouts; handouts per page 1,2,3,4,6,9; paper letter/a4/legal/a3; portrait/landscape; DPI; slide range `1-3,5`; include hidden | `file.export format pdf` | M=pdf page count (8; handouts perPage 4 -> 2; range 1-2 -> 2) |
| PNG per slide | .png | no | yes, copy | scale (px per pt, default 2 = 1920x1080), one file per slide `<base>-<n>.png`, transparent background | `file.export format png slide n` | PNG IHDR 1920x1080 at scale 2, 960x540 at 1 |
| JPEG per slide | .jpg | no | yes, copy | same, quality by the engine | `file.export format jpeg slide n` | JFIF magic |
| Animated GIF | .gif | no | yes, copy | seconds per slide 0.1-600, loop, width 16-3840 or small..extraLarge | `file.export format gif` | GIF89a magic, frames 8 |
| Outline text, RTF, Markdown | .txt .rtf .md | no | yes, copy | | `file.export` | `file(1)` and read back |
| Single image of the deck | - | no | no | "saving a presentation as a single image isn't supported" | - | error text |

## Word: DOCX, DOC, ODT, RTF (wordcraft 56d7f3a, `rust/word-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| Word document | .docx | yes | yes, **visits** | optional password (CDFV2 encrypted package); strict not applicable | `word-dyn-save` | M=word reopen, 8 pages |
| Macro-enabled, template | .docm .dotx .dotm | yes | yes, copy | flavour from the extension; content types differ | `file.saveAs copy:true` | content types; M=word reopen |
| Word 97-2003 | .doc .dot | yes (sample.doc fixture) | no | `can't save as .doc`: wordcraft reads binary Word through `wordcraft_docbin` but has no writer | - | error text |
| OpenDocument | .odt .ott .fodt | yes | yes, copy | text, template, flat XML; odt/ott accept a password | `file.saveAs copy:true` | M=word reopen, `file(1)` OpenDocument Text |
| RTF | .rtf | yes | yes, copy | RTF 1, code page 1252 | same | M=word reopen (6 pages: layout differs) |
| HTML, XHTML | .html .htm .xhtml | yes | yes, copy | optional comments list at the end (`markup`) | same | M=word reopen |
| Markdown, plain text | .md .txt | yes | yes, copy | txt is UTF-8 with CRLF; list labels written | same | M=word reopen |
| LaTeX | .tex | yes | yes, copy | | same | M=word reopen |
| Word XML | .xml | yes | yes, copy | `flatopc` (Flat OPC, default) or `wordml2003` | `file.saveAs format` | M=word reopen for both |
| Web archive | .mht .mhtml | yes | no | `can't save as .mht` | - | error text |
| PDF | .pdf | no | yes, copy | Print Markup (comments in balloons), strict (refuse on unrenderable glyph), compress; page range, parity odd/even, copies, pages per sheet 1/2/4/6/9/16/booklet, paper size via `file.printPdf` | `file.saveAs copy:true`, `file.printPdf` | M=pdf page count (8; `pages "1-2"` -> 2) |
| PNG page | .png | no | yes, copy | 1-based page, scale px per pt (default 2 = 1224x1584) | `file.exportPng` | IHDR size |
| PDF/A, PDF/UA | - | no | no | no PDF/A in wordcraft; pass the exported PDF through the PDF engine's PDF/A conversion | - | grep over the crates |

## Photo: PSD, PSB, PCRAFT, ORA, TIFF and flat images (photocraft f58d30c, `rust/photo-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| Photoshop | .psd .psb | yes | yes, **visits** | layers, masks, blend modes kept; `.psd` over 30000 px becomes PSB | `photo-dyn-save` | test/office-reader-photo-test.el, rust/photo-dyn/tests/photo.rs: reopen, 4 layers, hidden layer stays hidden |
| PhotoCraft native | .pcraft | yes | yes, **visits** | layers, smart objects, adjustment layers | same | same |
| OpenRaster | .ora | yes | yes, **visits** | layers | same | same |
| TIFF | .tif .tiff | yes | yes, copy | `layers` keeps the Photoshop layer data (tag 37724) or flattens | same | layered.tif reopens as 4 layers; flat as 1 |
| PNG, JPEG, WebP, GIF, BMP, TGA, QOI, PNM | .png .jpg .webp .gif .bmp .tga .qoi .ppm | yes | yes, copy | JPEG quality, WebP lossless or lossy quality; the visible layers are flattened | same | reopened size 320x240 and the red square within 6 (40 for lossy) |
| ICO | .ico | yes | yes, copy | the engine refuses an image over 256 px (`rust-error`) | same | crop to 64x64 then reopen |
| OpenEXR, Radiance HDR | .exr .hdr | yes | yes, copy | scene-linear: the engine shows the stored values unconverted, so sRGB 221 reads back as 184 | same | reopened pixel |
| PDF | .pdf | no | yes, copy | the flattened image on one page; also what `office-reader-print` sends | `photo-dyn-save` | test |
| XCF, KRA, PDN, SVG, Affinity, camera RAW | | yes | no | the engine imports them; saving asks for another format | - | `source-read-only-p` |
| AVIF, HEIC, JPEG XL | | no | no | AVIF is write-only in the engine (not offered); HEIC needs the `heif` feature (not built); no JPEG XL | - | - |

## Vector: VectorCraft, SVG, AI, EPS, DXF and more (vectorcraft 8a701bd, `rust/vector-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| VectorCraft document | .vectorcraft | yes | yes, **visits** | | `file.saveCopy format vectorcraft` | Rust round trip: reopened, 600x800 pt artboard, renders non-blank; ERT reopen |
| SVG | .svg (read: any) | yes | yes, **visits** | saved with the engine's default SVG options (`svg: {}`), so no options dialog | `file.saveCopy format svg` | Rust round trip; ERT reopen |
| Compressed SVG | .svgz | yes | yes, copy | | `file.saveCopy format svgz` | Rust round trip; ERT reopen |
| PDF-compatible AI | .ai | yes | yes, **visits** | carries the native document, so editing data survives | `file.saveCopy format ai` | Rust round trip; ERT reopen |
| EPS | .eps | yes | yes, **visits** | | `file.saveCopy format eps` | Rust round trip; ERT reopen |
| DXF | .dxf | yes | yes, copy | | `document.exportDxf` | Rust: exported and reopened; ERT reopen |
| PDF | .pdf | no (use the PDF mode) | yes, copy; also the print path | | `file.saveCopy format pdf` | `%PDF` magic; Rust reopen of the PDF through the engine's own importer |
| PNG, JPEG, WebP | .png .jpg .webp | no | yes, copy | resolution (ppi, default 144), background white / transparent / black | `document.export` | magic bytes |
| EMF, WMF | .emf .wmf | yes (reader) | yes, copy (export) | | `document.export format emf|wmf` | Rust: exported, reopened, renders non-blank |
| CorelDRAW | .cdr .cmx | yes (CDR: Rust test on a file synthesised by the reader crate; CMX: engine tests only) | no | "The engine reads .cdr but cannot write it; use Save As with another format" | - | error text |
| DWG | .dwg | no | no | the engine converts DWG in a child process of its own executable, which would be Emacs; no worker is configured | - | Rust: opening a DWG fails |

## DjVu (djvu-rs 1.0.0-rc.2, `rust/djvu-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| DjVu (bundled, indirect pages are not read) | .djvu, .djv | yes | no | view only: djvu-rs can write DjVu, the viewer does not | - | - |
| PNG per page | .png | no | yes, copy | `:dpi` (default 150, scaled from each page's own dpi), `:pages`; files `BASE-N.png` | `djvu-dyn-render` | `test/office-reader-djvu-test.el` `ord-export-writes-numbered-pngs-of-the-chosen-pages`: PNG magic and size a tenth of the page at 50 dpi |
| Text | .txt | no | yes, copy | `:pages`, encoding, line ends; pages apart by a form feed | `djvu-dyn-page-text` | `ord-export-text-writes-the-text-layer`: "FLANDERS FIELDS" in the file |

## ODS writer

`office-reader-grid-dyn-save-ods DOC PATH` builds `.ods` (ODF 1.2 package: `mimetype` stored first,
`content.xml`, `styles.xml`, `meta.xml`, `settings.xml`, manifest, `Pictures/`, `Object N/` charts)
from the live workbook with the shared `rust/odf-writer` crate.  It is a copy: the engine reads ODS
back as values only, so a visiting save would lose formulas and styles on the next open.

Written: sheets (name, order, hidden, tab colour, right-to-left); typed values (number, text,
boolean, error, and date, time, percentage or currency by the number format) with the shown text;
formulas as OpenFormula with their cached results (A1 references, other sheets, whole rows and
columns, table structured references resolved to ranges, array constants, array and spilled
formulas as matrices, newer functions under `COM.MICROSOFT.`); number formats as ODF data styles
(sections, `[>n]` conditions, colours, currency, date and time, elapsed time, scientific, fractions,
text); cell styles (font name, size, bold, italic, underline, strike, colour, super/subscript, fill,
borders with diagonals, alignment, wrap, shrink to fit, indent, rotation, protection flags); merges;
column widths and row heights (with the automatic flag); hidden and filtered rows and columns;
column and row default styles; frozen panes, zoom, grid lines and the active sheet (`settings.xml`);
defined names (workbook and sheet scope; ranges as named ranges); comments (author, date, replies
appended as paragraphs, visible flag); hyperlinks (web, mail, file, in-workbook); tables and the
sheet AutoFilter as database ranges with filter buttons; pictures (embedded, position, size, alt
text); charts of column, bar, line, area, pie, doughnut, scatter and radar kinds as embedded chart
objects (series ranges, categories, title, axis titles, legend, grid lines, data labels, smooth
lines, series colours, and a local table of the values at save time).

Dropped: conditional formatting, data validation, sheet and workbook protection, page setup and
print areas, row and column outline groups, pictures inside cells, shapes, text boxes, icons,
sparklines, slicers, form controls, pivot tables, other chart kinds (combo, bubble, histogram,
Pareto, waterfall, funnel, treemap, sunburst, box and whisker, stock), trendlines, secondary axes
and chart data tables, hyperlink tooltips, filter criteria, VBA, macros and Python cells, theme
references (colours are written as RGB), workbook view and calculation settings, phonetic text,
custom lists, table styles.  Very hidden sheets are written as hidden.  A merged range of more
than 1 000 000 cells is refused with an error.

## ODP writer

`office-reader-deck-dyn-save-odp DOC PATH` builds `.odp` the same way (one master page per used
layout, `Pictures/`) from the live presentation.  deckcraft cannot open ODP, so the file is
checked with a reader written for the tests and by drawing the slides.

Written: slides in order with names, the hidden flag, backgrounds (solid, two-colour gradient,
picture), basic transitions (fade, dissolve, push, cover, uncover, wipe, split, blinds, checker,
random bars, zoom, clock; speed class; automatic advance), speaker notes, comments (author, date,
text); slide size and orientation; document properties; one master page per used layout with its
background and the layout's and master's graphics; shapes with their inherited position, fill, line
and text resolved to explicit values: placeholders (as `presentation:class` frames), text boxes,
rectangles, rounded rectangles, ellipses, straight, elbow and curved connectors with arrowheads,
every other preset and custom geometry as `draw:path` (rotation, flips), groups (nested), pictures
(embedded, crop, flip, opacity, outline, alt text), tables (column widths, row heights, merged
cells, the fill, borders, text colour and weight of the table style, margins, vertical anchor);
fills (solid, two-colour gradient, picture, pattern as its background colour), lines (width, colour,
dash, caps, joins, arrowheads), outer shadows; text (insets, anchor, wrap, auto-fit, vertical
text, paragraph alignment, margins and indents, line and paragraph spacing, right-to-left,
bullets and numbering with nesting, start values and bullet fonts; runs with the theme's font
resolved, size, bold, italic, underline, strike, capitals, super/subscript, letter spacing, colour,
highlight, language, web and mail links; slide-number and date fields).

Dropped: animations, audio and video, ink, 3-D models, charts (the chart object is left out),
SmartArt without a fallback picture, equations (kept as their linear text), tags, sections, custom
shows, slide-show settings, notes and handout masters, embedded fonts, glow, soft edges,
reflections, bevels, gradient stops beyond the first and last, links to slides and actions,
click and hover actions on shapes, picture adjustments and artistic effects, tab stops, text
columns, comment replies.

## Notes

- Image formats other than PNG, JPEG, TIFF, GIF are not produced by any engine.
- Every engine's `save` can encode only the formats above; the Lisp layer never relies on file-name
  detection for a format the engine writes by explicit argument (see the HWP pitfall).
- Printing uses PDF as the exchange format; see README "Saving, exporting and printing".
