# Authoring `.org` Files for `emacs-office-reader`

`emacs-office-reader` converts `.org` files directly through its native Rust engines (`word`, `deck`, `grid`, `epub`, `hwp`) and embedded **Weavon** (`weavon-dyn`) without external pandoc or LibreOffice.

## Precedence & Validation Rules

1. **Strict validation**: Unknown keywords, attributes, or properties for the *active* target signal `user-error`.
2. **Multi-target safety**: Keywords belonging to *other* targets are ignored, so a single `.org` file can target multiple formats via `#+EXPORT_FORMAT: docx hwpx pdf`.
3. **Override order**:
   - Target-specific keyword (`#+DOCX_PAGE_SIZE:`) > shared keyword (`#+PAGE_SIZE:`) > `ox-odt` alias.
   - Element attribute (`#+ATTR_DOCX:`) > headline property (`:DOCX_STYLE:`) > file keyword (`#+DOCX_STYLE:`).

---

## Export Targets (64 Formats)

| Engine | Target format names for `org-export` / `#+EXPORT_FORMAT:` |
|---|---|
| **Word** | `docx`, `docm`, `dotx`, `dotm`, `odt`, `ott`, `fodt`, `rtf`, `html`, `md`, `txt`, `tex`, `xml`, `wordml2003`, `pdf`, `png` |
| **Deck** | `pptx`, `ppsx`, `potx`, `odp`, `slides-pdf`, `notes-pdf`, `handouts-pdf`, `slides-png`, `slides-jpg`, `slides-gif`, `outline-md`, `outline-rtf`, `outline-txt` |
| **Grid** | `xlsx`, `xlsm`, `xltx`, `xltm`, `ods`, `csv`, `tsv`, `xlsx-json`, `xlsx-html`, `xlsx-pdf` |
| **EPUB** | `epub`, `epub3`, `epub2` |
| **HWP** | `hwpx`, `hwp`, `hwp-pdf`, `hwp-html`, `hwp-txt` |
| **Weavon** | `gfm`, `commonmark`, `llm-markdown`, `rst`, `typst`, `asciidoc`, `djot`, `docbook5`, `jats`, `mediawiki`, `jira`, `ipynb`, `revealjs`, `beamer`, `man`, `texinfo`, `pandoc-json` |

---

## Shared Keywords

| Keyword | Values | Applies to |
|---|---|---|
| `#+TITLE:` / `#+AUTHOR:` / `#+DATE:` | Plain text | All |
| `#+LANGUAGE:` | `en`, `ko`, etc. (`ko` switches HWPX captions to `표`/`그림`) | All |
| `#+EXPORT_FORMAT:` | Space-separated targets (e.g., `docx hwpx pdf`) | Batch `org2office` |
| `#+PAGE_SIZE:` | `A3`, `A4`, `A5`, `B4`, `B5`, `Letter`, `Legal`, `Tabloid`, or `WxH` (`210mmx297mm`) | Word, HWP |
| `#+PAGE_ORIENTATION:` | `portrait` \| `landscape` | Word, HWP |
| `#+PAGE_MARGINS:` | `normal` \| `narrow` \| `moderate` \| `wide` \| `mirrored`, or 1/2/4 lengths (`20mm`) | Word, HWP |
| `#+FONT:` | `Latin` or `Latin; East Asian` (e.g., `Inter; Noto Sans KR`) | Word, HWP |
| `#+FONT_SIZE:` | Points (e.g., `10.5`) | Word, HWP |
| `#+TOC:` | `headlines [N]`, `tables`, `figures`, `listings` | Word, HWP, EPUB |
| `#+PAGEBREAK:` | Explicit page break | Word, HWP |
| `#+CAPTION:` / `#+NAME:` | Element caption / cross-reference or sheet name | All |

---

## Engine-Specific Keywords, Attributes, and Properties

### Word (`docx`, `odt`, `pdf`, etc.)

- **Keywords**:
  - `#+DOCX_TEMPLATE:` — base `.docx`/`.dotx` style template
  - `#+DOCX_PAGE_SIZE:`, `#+DOCX_ORIENTATION:`, `#+DOCX_MARGINS:`, `#+DOCX_FONT:`, `#+DOCX_FONT_SIZE:`, `#+DOCX_LANGUAGE:`
  - `#+DOCX_HEADER:`, `#+DOCX_FOOTER:` — supports `{page}` and `{pages}`
  - `#+DOCX_STYLE:` — `"Style Name" prop=val ...` (repeatable)
  - `#+DOCX_COLUMNS:` — `N [gap=LEN] [rule]` (e.g., `2 gap=10mm rule`)
  - `#+DOCX_LINE_SPACING:` — `1.15`, `exactly 14pt`, or `atleast 12pt`
  - `#+DOCX_TOC_LEVELS:` — `1`..`9`
- **Attributes (`#+ATTR_DOCX:`)**:
  - Images: `:width 120mm`, `:scale 0.8`, `:rel-width 0.5`
  - Tables: `:widths "3 1 1"`, `:span t` (use `<` to merge left, `^` to merge above), `:style TableGrid`
- **Headline Properties**:
  - `:DOCX_PAGE_BREAK_BEFORE: t`
  - `:DOCX_SECTION: landscape` (or section break config)
  - `:DOCX_STYLE: CustomHeading`

### Deck (`pptx`, `odp`, `slides-pdf`, etc.)

- **Structure**:
  - Headings at `#+PPTX_SLIDE_LEVEL:` (default `1`) start new slides.
  - Deeper headings become sub-bullets or grouped content.
  - Tables and images placed alongside bullets flow into a right-hand column.
  - `#+begin_notes ... #+end_notes` (or `:NOTES:` drawer) becomes speaker notes.
- **Keywords**:
  - `#+PPTX_TEMPLATE:`, `#+PPTX_SLIDE_LEVEL:`, `#+PPTX_THEME:`
  - `#+PPTX_SIZE:` — `16:9`, `4:3`, or `WxH`
  - `#+PPTX_LAYOUT:`, `#+PPTX_TRANSITION:` (`fade 700ms`, `push`, `none`), `#+PPTX_BACKGROUND:`, `#+PPTX_FOOTER:`, `#+PPTX_SLIDE_NUMBERS:`
- **Headline Properties**:
  - `:PPTX_LAYOUT:`, `:PPTX_BACKGROUND:`, `:PPTX_TRANSITION:`, `:PPTX_NOTES:`, `:PPTX_HIDDEN: t`

### Grid (`xlsx`, `ods`, `csv`, etc.)

- **Structure**:
  - Every Org table becomes a worksheet.
  - `#+NAME: SheetName` names the sheet; otherwise the enclosing heading or `SheetN` is used.
  - `#+TBLFM:` formulas are translated to native Excel formulas where supported.
- **Keywords**:
  - `#+XLSX_FREEZE:` (e.g., `A2`), `#+XLSX_COLUMN_WIDTHS:`, `#+XLSX_NUMBER_FORMATS:`, `#+XLSX_SHEET_NAMES:`
- **Attributes (`#+ATTR_XLSX:`)**:
  - `:chart column|bar|line|pie|...` — attaches a native chart to the table
- **Headline Properties**:
  - `:XLSX_SHEET:`, `:XLSX_FREEZE:`, `:XLSX_COLUMN_WIDTHS:`, `:XLSX_NUMBER_FORMATS:`

### HWP / HWPX (`hwpx`, `hwp`, `hwp-pdf`, etc.)

- **Structure**:
  - Headings map to Hangul outline styles (`개요 1`..`개요 9`).
  - LaTeX display math (`\[ ... \]`, `$$ ... $$`) translates to Hangul equation script.
- **Keywords**:
  - `#+HWP_TEMPLATE:`, `#+HWP_PAGE_SIZE:`, `#+HWP_ORIENTATION:`, `#+HWP_MARGINS:`, `#+HWP_FONT:`, `#+HWP_FONT_SIZE:`
- **Headline Properties**:
  - `:HWP_STYLE:`, `:HWP_PAGE_BREAK_BEFORE: t`

### EPUB (`epub`, `epub3`, `epub2`)

- **Structure**: Top-level headings become spine chapters with generated TOC and EPUB validation.
- **Keywords**: `#+EPUB_VERSION:` (`2` \| `3`), `#+EPUB_COVER:` (image path), `#+EPUB_LANGUAGE:`

### PDF Output Options (Word, Deck, Grid, HWP -> PDF)

- `#+PDF_A:` — `off` \| `2b` \| `3b`
- `#+PDF_VERSION:` — `1.4`..`2.0`
- `#+PDF_PASSWORD:`, `#+PDF_OWNER_PASSWORD:`, `#+PDF_PERMISSIONS:`, `#+PDF_CIPHER:` (`aes-256` \| `aes-128` \| `rc4-128` \| `rc4-40`)

---

## Org Templates & Mail-Merge (`org-template` / `merge`)

Fill pre-styled templates (`.docx`, `.dotx`, `.odt`, `.ott`, `.pptx`, `.potx`, `.xlsx`, `.xltx`, `.hwpx`, `.hwp`) from an `.org` data file.

### Template Placeholders (inside the Office/HWP template)

| Syntax | Meaning |
|---|---|
| `{{name}}` / `{{a.b}}` | Scalar or nested field |
| `{{#items}}...{{/items}}` | Repeat section / table row / slide per item |
| `{{.}}`, `{{@index}}`, `{{@count}}` | Current item, 1-based index, total count |
| `{{#if flag}}...{{else}}...{{/if}}` | Conditional block |
| `{{#unless flag}}...{{/unless}}` | Negated conditional |
| `{{img:logo}}` | Replace placeholder with image file path |
| `{{!comment}}` | Ignored comment |

### Data File Keywords (`.org`)

- `#+TEMPLATE: path/to/template.docx` — source template
- `#+TEMPLATE_OUTPUT: out/result.docx` — output file (may contain `{{field}}` for mail-merge)
- `#+VAR: name value` — scalar variable (`name=value` also reads; quote values with leading/trailing blanks; `[[file:logo.png]]` binds a picture)
- `:TEMPLATE_FIELD: name` — headline property binding a table/list/subtree to `name`
- `#+MERGE_SOURCE: clients` — batch mail-merge records from a named table, named list, or child headlines of a headline
- `#+MERGE_OUTPUT: out/{{id}}-letter.docx` — per-record output pattern
- `#+MERGE_COMBINE: t` — also write one combined document (with page/slide/sheet breaks) to `#+TEMPLATE_OUTPUT:`
- `#+TEMPLATE_MISSING: error|leave|empty` — missing placeholder policy (default `error`)
- `#+TEMPLATE_BABEL: t` — evaluate Org Babel source blocks before filling (or pass `--babel`)

### Commands

```bash
# Validate placeholders without writing
tools/office-reader --json org-template data.org --dry-run

# Generate document(s)
tools/office-reader --json org-template data.org --force
tools/org2office-merge data.org
```
