---
name: emacs-office-reader
description: "Operate, inspect, edit, import, convert, and generate Office and markup documents (DOCX/ODT/RTF, HWP/HWPX, PDF, EPUB, PPTX/ODP, XLSX/ODS/CSV, DjVu, CBZ, Photo, SVG/Vector, Audio, plus 56 Weavon input and 83 output formats including Markdown, Obsidian, Notion, Confluence, LaTeX, RST, Typst, AsciiDoc, Djot, IPYNB, Org) through emacs-office-reader's CLI, MCP server, and Elisp API. Use when an AI agent needs to open documents, extract text/structure/renders, run format-specific queries or editing commands, import external documents via Weavon, convert documents to Org (.org) or other formats, author .org files for org-export (native Office or Weavon targets), or fill office templates via org-template/mail-merge."
---

# emacs-office-reader Skill

Use `emacs-office-reader` to read, query, edit, convert, and generate 11 document families natively via Rust dynamic modules inside Emacs — with no LibreOffice or pandoc dependency.

## Choose the Right Interface

| Interface | Entry point | Best for |
|---|---|---|
| **CLI** | `tools/office-reader [--json] <cmd> ...` | One-shot shell automation, scripts, batch conversion |
| **MCP server** | `tools/office-reader mcp [--server [NAME]]` | Stateful multi-step AI sessions (handles stay open across calls) |
| **Live Emacs** | Add `--server [NAME]` and optionally `--buffer NAME` | Operating on a buffer already open in the user's Emacs |
| **Elisp API** | `(require 'office-reader-api)` (`office-reader-api-*`) | Direct Emacs Lisp automation |

Set `OFFICE_READER_EMACS` to override the Emacs binary and `OFFICE_READER_MODULE_DIR` if dynamic modules live outside `lisp/`. Always pass `--json` on the CLI when parsing output programmatically.

## Choose the Right Workflow

| Goal | Workflow |
|---|---|
| **Read / inspect / search** a file | `info`, `text`, `structure`, `search`, `render`, `query` |
| **Import any external format** (MD/Obsidian/Notion/LaTeX/RST/Typst/IPYNB/HTML/Office) | `import FILE [--from FMT] [--to org\|docx\|...] [--output OUT]` (Weavon) |
| **Convert an openable office document to `.org`** | `convert DOC out.org` (Word, HWP, PDF, EPUB, Deck, Grid, DjVu via Weavon) |
| **Create a new document from scratch** | Author an `.org` file and run `org-export FILE.org <format> --output OUT` (64 targets: native Office + Weavon) |
| **Fill an existing branded template** | Author an `.org` data file with `#+TEMPLATE:` and run `org-template DATA.org` |
| **Surgically edit an existing file** | Open with `--edit` (or `set_edit_mode`), run `query` / `exec`, then `--save` or `--output` |
| **Round-trip edit via Org** | `convert src.docx draft.org` (or `import src.md --to org`) -> edit `draft.org` -> `org-export draft.org <target>` |

## 1. Opening and Inspecting Documents

Documents open **read-only by default**. Pass `--password PASS` for encrypted PDF/HWP/Office files.

```bash
# Metadata, unit count, editability
tools/office-reader --json info report.docx

# Plain text (whole document or 1-based page/slide/chapter range)
tools/office-reader text report.pdf --from 1 --to 3

# Outline / TOC / sheet list
tools/office-reader --json structure book.epub

# Full-text search
tools/office-reader --json search report.hwpx "결론" --limit 20

# Render a page/slide/sheet to PNG for visual inspection
tools/office-reader render deck.pptx --page 2 --scale 2.0 --output /tmp/slide2.png
tools/office-reader render budget.xlsx --sheet "Q1" --range A1:F20 --output /tmp/q1.png
```

In MCP sessions, call `open_document` first to obtain a `handle`, pass that `handle` to subsequent tools (`document_info`, `get_text`, `get_structure`, `search`, `render`, `query`, `execute_command`, `export`, `save`), and call `close_document` when finished.

### Format-Specific Queries

Inspect structured data without raw text scraping:

```bash
# Discover available queries for a document
tools/office-reader --json queries budget.xlsx

# Read workbook sheets and cells
tools/office-reader --json query budget.xlsx sheets
tools/office-reader --json query budget.xlsx cells --args '{"sheet":"Summary","range":"A1:D10"}'

# Read presentation slides and speaker notes
tools/office-reader --json query talk.pptx slides

# Read PDF form fields or EPUB metadata/TOC
tools/office-reader --json query form.pdf form-fields
tools/office-reader --json query book.epub metadata
```

See [references/formats-and-queries.md](references/formats-and-queries.md) for the complete query catalog.

## 2. Editing and Saving Safely

Mutations require explicit edit mode (`--edit` on CLI, `set_edit_mode` with `editable: true` in MCP, `(office-reader-api-edit handle)` in Elisp).

1. **Discover exact command IDs and parameter schemas** before calling `exec`:
   ```bash
   tools/office-reader --json commands report.docx --query "find" --schema
   ```
2. **Execute edits** and write either in place (`--save`) or to a new copy (`--output`):
   ```bash
   # Grid cell update via query
   tools/office-reader query budget.xlsx set-cell \
     --args '{"sheet":"Q1","ref":"B2","input":"=SUM(B3:B10)"}' \
     --edit --output budget-updated.xlsx

   # Engine command execution
   tools/office-reader exec report.docx "edit.replaceAll" \
     --params '{"find":"2025","replace":"2026"}' \
     --edit --output report-2026.docx
   ```
3. **Undo/redo & annotations**: In stateful MCP/Elisp sessions, use `undo`, `redo`, `history`, `annotations`, and `annotate`.
4. **Never overwrite an unbacked source file blindly**: prefer `--output NEW_FILE` (or `save_as`) unless the user explicitly asks for in-place `--save`.

## 3. Converting Documents (Including to `.org`)

Use `convert` (CLI), `export` (MCP), or `office-reader-api-export` (Elisp). The target format is inferred from the output file extension, or set explicitly with `--format <id>`.

```bash
# List all export/save format IDs supported for a file
tools/office-reader --json formats report.docx

# Convert any structured document to Org mode (.org)
tools/office-reader convert report.docx report.org
tools/office-reader convert proposal.hwpx proposal.org
tools/office-reader convert slides.pptx slides.org
tools/office-reader convert workbook.xlsx workbook.org
tools/office-reader convert book.epub book.org
tools/office-reader convert paper.pdf paper.org --options '{"pages":"1-5"}'
tools/office-reader convert scan.djvu scan.org --options '{"pages":"1-3"}'

# Convert between office / PDF / image formats
tools/office-reader convert report.hwpx report.pdf
tools/office-reader convert slides.pptx slides-pdf.pdf --format deck-pdf
tools/office-reader print report.docx report.pdf --pages 1-4

# Import any Weavon-supported file (56 readers -> 83 writers, default --to org)
tools/office-reader --json weavon-formats
tools/office-reader --json import notes.md --output notes.org
tools/office-reader --json import wiki.rst --from rst --to docx --output wiki.docx
tools/office-reader --json import notebook.ipynb --to org --output notebook.org
tools/office-reader --json import export.html --from notion --to org --output notion.org
```

Interactive Emacs users can invoke the embedded Weavon shared module (`office-reader-weavon-dyn.so` on Linux, `.dylib` on macOS, `.dll` on Windows; install via `M-x office-reader-download-module` or `M-x office-reader-build-module` → `weavon`) directly via `M-x office-reader-import-file`, `M-x office-reader-import-to-org`, `M-x office-reader-weavon-convert-buffer`, or `M-x office-reader-export-to-org`, or call `(office-reader-weavon-convert-string ...)` / `(office-reader-weavon-convert-file-to-file ...)` from Elisp. In MCP, use `import_document` and `list_weavon_formats`.

### What `.org` Conversion Produces (Powered by Weavon)

Document-to-Org conversion uses the embedded **Weavon** engine (`office-reader-weavon-dyn`, built with `make module-weavon`; falls back to `weavon` on `PATH`), providing Pandoc 3.14-compatible AST conversion with standalone Org headers, footnotes, math, links, lists, code blocks, and tables:

| Source | Conversion pipeline & Org output |
|---|---|
| **Word (DOCX/ODT/RTF)** | Live buffer → DOCX → Weavon `docx` reader → standalone Org (metadata, headings, styles, footnotes, math, tables, links) |
| **HWP / HWPX** | Live buffer → HTML → Weavon `html` reader → standalone Org (headings, inline markup, lists, tables, links) |
| **Grid (XLSX/ODS)** | Live buffer → XLSX → Weavon `xlsx` reader → standalone Org tables per sheet |
| **Deck (PPTX/ODP)** | Live buffer → PPTX → Weavon `pptx` reader → standalone Org slide sections, bullets, and notes |
| **EPUB / MOBI / FB2** | Live buffer → EPUB → Weavon `epub` reader → standalone Org with Dublin Core metadata and chapters |
| **PDF / AZW4** | Live buffer (optional `--options '{"pages":"1-3,5"}'` slice) → Weavon layout-aware `pdf` reader → standalone Org |
| **DjVu** | OCR page text (supports `--options '{"pages":"1-3"}'`) → Weavon `markdown` reader → standalone Org |

Interactive Emacs users can also run `M-x office-reader-export-to-org` or `M-x office-reader-export` and select **Org mode**.

## 4. Creating New Documents from `.org`

`emacs-office-reader` exports `.org` files natively through its Office engines (`word`, `deck`, `grid`, `epub`, `hwp` — 47 targets) and through embedded **Weavon** (`gfm`, `commonmark`, `llm-markdown`, `rst`, `typst`, `asciidoc`, `djot`, `docbook5`, `jats`, `mediawiki`, `jira`, `ipynb`, `revealjs`, `beamer`, `man`, `texinfo`, `pandoc-json` — 17 targets, 64 total) with no external pandoc or LibreOffice.

```bash
# Native Office targets
tools/office-reader org-export report.org docx --output report.docx
tools/office-reader org-export report.org hwpx --output report.hwpx
tools/office-reader org-export slides.org pptx --output slides.pptx
tools/office-reader org-export data.org xlsx --output data.xlsx
tools/office-reader org-export book.org epub --output book.epub

# Weavon markup / publishing / notebook targets
tools/office-reader org-export report.org typst --output report.typ
tools/office-reader org-export report.org rst --output report.rst
tools/office-reader org-export report.org gfm --output README.md
tools/office-reader org-export slides.org revealjs --output slides.html
tools/office-reader org-export analysis.org ipynb --output analysis.ipynb

# Batch export (uses #+EXPORT_FORMAT: inside each .org file when formats are omitted)
tools/org2office report.org
tools/org2office docx pdf hwpx typst gfm report.org
```

### Minimal `.org` Recipes by Target

**Word / HWPX / PDF document**:
```org
#+TITLE: Q4 Engineering Report
#+AUTHOR: Team Alpha
#+LANGUAGE: ko
#+EXPORT_FORMAT: docx hwpx pdf
#+PAGE_SIZE: A4
#+PAGE_MARGINS: normal
#+FONT: Inter; Noto Sans KR
#+FONT_SIZE: 10.5
#+DOCX_FOOTER: {page} / {pages}

* Executive Summary
Key findings with *bold*, /italic/, and ~code~.

#+CAPTION: Release Metrics
#+ATTR_DOCX: :widths "2 1 1"
| Metric | Q3 | Q4 |
|--------+----+----|
| Uptime | 99.8% | 99.95% |
```

**Presentation (PPTX / ODP / Slides PDF)**:
```org
#+TITLE: Architecture Review
#+PPTX_SLIDE_LEVEL: 1
#+PPTX_SIZE: 16:9
#+PPTX_TRANSITION: fade 500ms

* Agenda
- Goals
- Trade-offs

#+begin_notes
Keep this slide under 2 minutes.
#+end_notes
```

**Spreadsheet (XLSX / ODS / CSV)**:
```org
#+TITLE: Quarterly Budget
#+XLSX_FREEZE: A2

#+NAME: Summary
| Item | Cost | Qty | Total |
|------+------+-----+-------|
| Server | 120 | 3 | 360 |
| Storage | 40 | 5 | 200 |
#+TBLFM: $4=$2*$3
```

**Template Fill / Mail-Merge** (when matching an existing corporate `.docx`/`.pptx`/`.xlsx`/`.hwpx` template):
```org
#+TEMPLATE: templates/invoice.docx
#+TEMPLATE_OUTPUT: out/invoice-001.docx
#+VAR: client Acme Corp
#+VAR: total $1,200

* Items
:PROPERTIES:
:TEMPLATE_FIELD: items
:END:
| name | amount |
|------+--------|
| Plan | $1,200 |
```
Run `tools/office-reader org-template invoice.org --dry-run` to validate placeholders before writing, then drop `--dry-run` to generate.

For the full list of keywords, `#+ATTR_*` attributes, headline properties, all 64 export targets (47 native + 17 Weavon), and template syntax (`{{name}}`, `{{#items}}`, `{{#if}}`, `{{img:logo}}`, `#+MERGE_SOURCE:`), read [references/org-authoring.md](references/org-authoring.md).

## 5. Verification and Guardrails

- **Strict validation**: `org-export` rejects unknown or malformed keywords/attributes/properties with `user-error`. Keywords belonging to *other* engines are ignored, so one `.org` file can declare `#+EXPORT_FORMAT: docx pptx hwpx`.
- **Verify generated artifacts**: After `org-export`, `org-template`, `convert`, or `exec`, reopen the output with `tools/office-reader --json info OUT` (and optionally `render --page 1`) to verify page/slide/sheet counts and visual layout.
- **Check `list_document_formats` (`document-formats`)** if a format fails to open — a missing native `.dylib`/`.so` module is reported there explicitly.

## Reference Files

- [references/org-authoring.md](references/org-authoring.md) — Complete `.org` authoring specification for Word, Deck, Grid, EPUB, HWP, PDF options, and `org-template` mail-merge.
- [references/formats-and-queries.md](references/formats-and-queries.md) — All 11 document modes, save/export format IDs (including `*-org`), format-specific queries, and CLI/MCP command catalog.
