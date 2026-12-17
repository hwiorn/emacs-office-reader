# Formats, Queries, and Commands Reference

## 1. All 11 Document Modes & Export Format IDs

Use `tools/office-reader --json document-formats` to check which native Rust modules are built and available, and `tools/office-reader --json formats FILE` to list exact export IDs for a given document.

| Mode | Input Extensions | Unit | Key Export / Save Format IDs |
|---|---|---|---|
| **word** | `.docx` `.docm` `.dotx` `.dotm` `.odt` `.ott` `.fodt` `.rtf` `.html` `.md` `.txt` `.tex` `.xml` | page | `word-docx`, `word-odt`, `word-rtf`, `word-html`, `word-md`, `word-text`, `word-tex`, `word-pdf`, `word-png`, **`word-org`** |
| **hwp** | `.hwp` `.hwpx` | page | `hwp-hwp`, `hwp-hwpx`, `hwp-pdf`, `hwp-html`, `hwp-text`, **`hwp-org`** |
| **pdf** | `.pdf` `.azw4` | page | `pdf-save`, `pdf-copy`, `pdf-optimized`, `pdf-reduced`, `pdf-a2b`, `pdf-a3b`, `pdf-encrypted`, `pdf-flattened`, `pdf-pages`, `pdf-png`, `pdf-jpeg`, `pdf-text`, `pdf-docx`, `pdf-pptx`, `pdf-html`, `pdf-rtf`, `pdf-md`, `pdf-xfdf`, **`pdf-org`** |
| **epub** | `.epub` | chapter | `epub-save`, `epub-text`, **`epub-org`** |
| **deck** | `.pptx` `.ppsx` `.potx` `.odp` `.deckcraft` | slide | `deck-pptx`, `deck-odp`, `deck-ppsx`, `deck-potx`, `deck-text`, `deck-rtf`, `deck-md`, `deck-pdf`, `deck-png`, `deck-jpeg`, `deck-gif`, **`deck-org`** |
| **grid** | `.xlsx` `.xlsm` `.xltx` `.xltm` `.ods` `.csv` `.tsv` | sheet | `grid-xlsx`, `grid-xlsm`, `grid-xltx`, `grid-xltm`, `grid-ods`, `grid-json`, `grid-html`, `grid-pdf`, **`grid-org`** |
| **djvu** | `.djvu` `.djv` | page | `djvu-png`, `djvu-text`, **`djvu-org`** |
| **comic** | `.cbz` `.cb7` `.cbt` `.cbr` | page | `comic-cbz`, `comic-cb7`, `comic-cbt`, `comic-images` |
| **photo** | `.png` `.jpg` `.jpeg` `.webp` `.tif` `.tiff` `.bmp` `.gif` `.avif` `.heic` `.jxl` | image | `photo-save`, `photo-png`, `photo-jpeg`, `photo-webp`, `photo-tiff`, `photo-pdf`, etc. |
| **vector** | `.svg` `.eps` `.ai` | page | Native vector rendering and commands |
| **audio** | `.wav` `.flac` `.mp3` `.ogg` `.opus` `.m4a` `.aiff` `.caf` `.scraft` | track | `audio-scraft`, `audio-wav`, `audio-flac`, `audio-aiff`, `audio-mp3`, `audio-raw`, `audio-ogg`, `audio-opus`, `audio-m4a`, `audio-caf` |

---

## 2. Format-Specific Queries (`query` / `queries`)

Run `tools/office-reader --json query FILE <kind> [--args '<json>'] [--edit --save|--output OUT]`.

| Mode | Query `kind` | Arguments (JSON) | Edit? | Returns |
|---|---|---|---|---|
| **grid** | `sheets` | `{}` | No | Sheet names & indices |
| **grid** | `used-range` | `{"sheet": "Sheet1"}` | No | A1 bounding box of non-empty cells |
| **grid** | `cell` | `{"ref": "B2", "sheet": "Sheet1", "style": true}` | No | Input, formula, display text, optional style |
| **grid** | `cells` | `{"sheet": "Sheet1", "range": "A1:D10"}` | No | Display values & raw inputs (default: used range) |
| **grid** | `set-cell` | `{"ref": "B2", "input": "=SUM(A1:A5)", "sheet": "Sheet1"}` | **Yes** | Updated cell result |
| **grid** | `set-cells` | `{"range": "A1:B2", "values": [["k","v"],["a",1]], "sheet": "Sheet1", "parse": true}` | **Yes** | Bulk update result |
| **deck** | `slides` | `{}` | No | All slides (`index`, `title`, `text`, `notes`) |
| **deck** | `slide` | `{"index": 1}` | No | Single slide (1-based) |
| **deck** | `sections` | `{}` | No | Presentation sections and slide numbers |
| **word** | `paragraphs` | `{}` | No | Non-empty paragraphs with indices |
| **word** | `links` | `{}` | No | Hyperlinks in the document |
| **hwp** | `paragraphs` | `{}` | No | Non-empty paragraphs with indices |
| **pdf** | `page-text` | `{"page": 1}` | No | Extracted text of 1-based page |
| **pdf** | `form-fields` | `{}` | No | Interactive form fields and values |
| **epub** | `metadata` | `{}` | No | Title, author, language, version, identifier |
| **epub** | `toc` | `{}` | No | Table of contents tree |
| **epub** | `spine` | `{}` | No | Spine items in reading order |
| **epub** | `chapter-source` | `{"index": 1}` | No | Raw XHTML of 1-based chapter |
| **epub** | `set-metadata` | `{"key": "title", "values": ["New Title"]}` | **Yes** | Updated metadata |

---

## 3. Command Discovery & Execution (`commands` / `exec`)

Every engine exposes hundreds of granular commands (formatting, tables, headers, slides, shapes, PDF pages, etc.). Never guess command IDs — query them first:

```bash
# Search commands by keyword with parameter JSON schema
tools/office-reader --json commands doc.docx --query "table" --schema --limit 10

# Filter by menu or mutating/read-only kind
tools/office-reader --json commands doc.docx --enabled --limit 20

# Execute a command
tools/office-reader --json exec doc.docx "<command-id>" \
  --params '{"key":"value"}' --edit --output out.docx
```

---

## 4. MCP Tools & Resources

Start the stdio JSON-RPC 2.0 server with:
```bash
tools/office-reader mcp
# Or bridged to a running Emacs server:
tools/office-reader mcp --server
```

**Tools**: `open_document`, `close_document`, `attach_buffer`, `list_documents`, `set_edit_mode`, `document_info`, `get_text`, `get_structure`, `render`, `search`, `list_commands`, `execute_command`, `undo`, `redo`, `history`, `save`, `save_as`, `export`, `list_formats`, `list_document_formats`, `print_pdf`, `annotations`, `annotate`, `list_queries`, `query`, `org_export`, `org_template`, `import_document`, `list_weavon_formats`.

**Resources**:
- `office-reader://document/<handle>/text`
- `office-reader://document/<handle>/structure`

---

## 5. Common CLI Options

| Flag | Purpose |
|---|---|
| `--json` | Emit machine-readable JSON |
| `--server [NAME]` | Run inside an existing Emacs server (`M-x server-start`) |
| `--buffer NAME` | Target an already-open Emacs buffer (with `--server`) |
| `--password PASS` | Password for encrypted documents |
| `--edit` | Enable edit mode for `exec` or mutating `query` |
| `--save` | Save edits back to the original file |
| `--output FILE` | Write edited or exported output to `FILE` |
| `--format ID` | Explicit format ID for `convert` (e.g., `pdf-org`, `word-pdf`) |
| `--from FMT` / `--to FMT` | Input/output format names for Weavon `import` (e.g., `--from rst --to org`) |
| `--no-standalone` | Omit standalone header/template in Weavon `import` |
| `--options JSON` | Format options JSON (e.g., `'{"pages":"1-3"}'` for `pdf-org`/`djvu-org`) |
