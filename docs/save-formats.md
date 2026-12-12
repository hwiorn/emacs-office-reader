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

## EPUB (rbook 0.7.13 + zip, `rust/epub-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| EPUB 2.0.1 | .epub | yes | yes, **visits** | the package keeps the version it was opened with: an EPUB 2 book saves as `version="2.0"` | `epub-dyn-save` (atomic zip rewrite) | metadata `:version` "2.0" after reopening epub2.epub copy |
| EPUB 3.x (incl. fixed-layout) | .epub | yes | yes, **visits** | same: EPUB 3 saves as "3.0" | `epub-dyn-save` | metadata `:version` "3.0" for epub3-ko.epub copy |
| EPUB 2 <-> 3 conversion | - | - | no | the engine edits the package in place; nothing rewrites the OPF version, the navigation document or the NCX | - | `book.rs:680` `save` only re-zips the store |
| Plain text | .txt | - | yes, copy | every spine item rendered by shr, chapters separated by a blank line | `epub-dyn-chapter-xhtml` + shr | read back; contains the first chapter's text |
| Image / PDF | - | - | no | the module has no layout engine (pages are shr text); print goes through ps-print | - | - |

## Grid: XLSX, XLS, ODS, CSV (gridcraft 2acbe10, `rust/grid-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| Excel workbook | .xlsx | yes | yes, **visits** | all sheets, styles, charts | `grid-dyn-save` | M=grid reopen: 3 sheets |
| Macro-enabled workbook | .xlsm | yes | yes, copy | package kind from the extension (keeps the VBA project when the source had one) | execute `file.saveAs` | content type `...macroEnabled.main+xml`, M=grid reopen |
| Template | .xltx .xltm | yes | yes, copy | template package kind | `file.saveAs` | content type `...template.main+xml`, M=grid reopen (.xltx) |
| Excel 97-2003 | .xls .xlt | yes | no | "supported for import only" (`io.rs` save_bytes_as) | - | error text |
| Excel binary, ODS, SYLK | .xlsb .ods .slk | yes | no | "supported for (data) import only" | - | error text |
| CSV | .csv | yes | yes, copy | active sheet or every sheet (`<base>-<sheet>.csv`); delimiter comma, semicolon, tab, pipe, space or custom; UTF-8, UTF-8 with BOM, UTF-16LE/BE with BOM, Latin-1, CP949, EUC-KR, Shift-JIS, GBK ...; quoting minimal or all; shown text or raw values; formulas always as values | `office-reader-grid-save-text` (Lisp, from `grid-dyn-viewport`) | round trip through the import wizard, cell for cell |
| TSV | .tsv .tab .txt | yes | yes, copy | same options, tab delimiter | same | same |
| gridcraft JSON | .json | yes | yes, copy | native lossless format | `file.saveAs` | M=grid reopen |
| HTML table | .html .htm | yes | yes, copy | active sheet | `file.saveAs` / `file.exportHtml` | M=grid reopen (reads the table back) |
| PDF | .pdf | no | yes, copy | sheets active/all, cell range `A1:F40`, fit to page, honours Page Setup | `file.exportPdf` | M=pdf page count (3 for the 3-sheet fixture, 1 for A1:B3) |
| Markdown, ODS, DBF | - | - | no | `file.saveAs` answers "unknown file format. Save as .xlsx, .csv, .tsv, .json or .html." | - | error text |

## Deck: PPTX, PPT, ODP (deckcraft 463487f, `rust/deck-dyn`)

| format | ext | read | write | variants / options | how | verified by |
|---|---|---|---|---|---|---|
| PowerPoint presentation | .pptx | yes | yes, **visits** | | `deck-dyn-save` | M=deck reopen, 8 slides |
| PowerPoint show | .ppsx | yes | yes, copy | content type `...slideshow.main+xml` | `file.export` (does not reset the modified flag, unlike `file.saveAs`) | content type; M=deck reopen |
| PowerPoint template | .potx | yes | yes, copy | content type `...template.main+xml` | `file.export` | content type; M=deck reopen |
| DeckCraft native | .deckcraft | yes | yes, copy | zip with the engine's own model | `file.export` | M=deck reopen |
| PowerPoint 97-2003, shows | .ppt .pps | yes (old-talk.pps fixture) | no | "DeckCraft cannot save this file type; save as .pptx, .potx, .ppsx, .deckcraft, .pdf, .png, .jpg/.jpeg, .gif, .txt, .md or .rtf" | - | error text |
| Macro-enabled, ODP, Keynote, HTML, SVG | .pptm .odp .key | pptm: yes | no | same error | - | error text |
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

## Notes

- Image formats other than PNG, JPEG, TIFF, GIF are not produced by any engine.
- Every engine's `save` can encode only the formats above; the Lisp layer never relies on file-name
  detection for a format the engine writes by explicit argument (see the HWP pitfall).
- Printing uses PDF as the exchange format; see README "Saving, exporting and printing".
