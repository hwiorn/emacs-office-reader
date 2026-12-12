# Org to office documents through templates: design

`lisp/office-reader-org-template.el` fills a template document (DOCX, DOTX, ODT,
OTT, PPTX, POTX, XLSX, XLTX, HWPX, HWP) with values taken from an Org buffer,
one document or one per record, and automates the run (batch, make, save hook,
Babel).  Everything runs on the office-reader engines (wordcraft, deckcraft,
gridcraft, the rhwp module); there is no LibreOffice or pandoc step.

`office-reader-org-export.el` turns an Org buffer into a document that has the
Org structure.  This file does the opposite split: the *template* owns the
layout, the Org buffer owns the data.  The two meet in one place: a value that
is formatted Org text (a subtree, a named block) is rendered by the exporter
and pasted into the template (see "Rich values").

## Org syntax

| Keyword | Meaning |
|---|---|
| `#+TEMPLATE: path` | Template file (relative to the Org file).  Repeat the keyword for several outputs. |
| `#+TEMPLATE_OUTPUT: path` | Output of the preceding `#+TEMPLATE:`; the extension picks the format (`.pdf` exports a PDF).  Default: the Org file name with the template's extension (DOTX gives DOCX, POTX PPTX, XLTX XLSX, OTT ODT). |
| `#+VAR: name value` | A value.  `name=value` also reads; a value in double quotes keeps its blanks; `[[file:logo.png]]` makes it a picture. |
| `#+MERGE_SOURCE: name` | Generate one document per record of a named table, a named list, or the child headlines of a headline (matched by `:TEMPLATE_FIELD:`, `:CUSTOM_ID:` or its title). |
| `#+MERGE_OUTPUT: out/{{name}}-{{date}}.docx` | Output name pattern of the per-record documents; values are made file-name safe; two records giving one name are an error. |
| `#+MERGE_COMBINE: t` | One extra document with every record, a page break (a slide/sheet break for the other formats) between them, written to `#+TEMPLATE_OUTPUT:`. |
| `#+TEMPLATE_MISSING: error\|leave\|empty` | What an unknown placeholder does (default `error`, checked before any file is written). |
| `#+TEMPLATE_BABEL: t` | Run the named Babel source blocks first (on a copy of the buffer; honours `org-confirm-babel-evaluate`). |
| `:TEMPLATE_FIELD: name` | Property of a headline: binds the subtree to `name`. |

Concepts that overlap with the export keywords: `#+DOCX_TEMPLATE:` and
`#+PPTX_TEMPLATE:` hand the exporter a template for its *styles* (the Org
content is generated into it, like ox-odt's `#+ODT_STYLES_FILE:`);
`#+TEMPLATE:` here supplies a *filled form*: the template's own text stays and
placeholders are replaced.  `#+EXPORT_FORMAT:` stays the exporter's.  `org2office`
(export) and `org2office-merge` (this feature) share the staleness rule: rebuild
when the Org file or a template is newer than the output.

## Sources of values

Names are normalised (lower case, runs of other characters become `_`);
`a.b` reads field `b` of record `a`.

| Org source | Name | Value |
|---|---|---|
| `#+TITLE/AUTHOR/DATE/EMAIL/DESCRIPTION/LANGUAGE` | `title` ... | text; a timestamp date is formatted with `office-reader-org-template-date-format` |
| `#+VAR: n v`, `#+PROPERTY: n v`, file-level properties | `n` | text, or a picture for a file link |
| built in | `today`, `now` | the current date, date and time |
| `#+NAME: n` + table | `n` | records; the header row (before the first rule) names the fields (`col1..` without one) |
| `#+NAME: n` + list | `n` | records with `.` and `item` (descriptive lists also `term`) |
| `#+NAME:`/`#+RESULTS: n` + `: text`, example block | `n` | text |
| `#+NAME: n` + paragraph with a file link, `#+RESULTS:` of a file result | `n` | a picture |
| `#+NAME: n` + quote, special or src block | `n` | formatted text (src block: its result when it has one) |
| headline with `:TEMPLATE_FIELD: n` | `n` | a record: `n.title`, `n.todo`, `n.tags`, `n.level`, every property as `n.prop`, `n.body` (formatted text), `n.children` (records of the child headlines, same fields) |

## Template language

Placeholders are `{{ ... }}`; a backslash makes one literal (`\{{x}}` gives `{{x}}`).

| Placeholder | Meaning |
|---|---|
| `{{name}}` `{{a.b}}` | a value (the innermost record that has it wins, then the document's) |
| `{{.}}` | the item of a list record |
| `{{@index}}` `{{@count}}` | 1-based position and number of records in a section |
| `{{#name}} ... {{/name}}` | repeat over a table/list/children; a record or true text renders once, an empty one not at all |
| `{{#if x}} ... {{else}} ... {{/if}}` `{{#unless x}}` | conditional; true means non-empty and not `false`, `no`, `nil`, `0` |
| `{{img:name}}` | a picture from an Org file link (or a literal file name) |
| `{{!note}}` | comment, removed |

A named subtree or block used as `{{name}}` is a rich value.  Where a template
format cannot hold formatted content it becomes plain text (Org ASCII export).

## Engines: what each format fills

| Format | Scalars | Rich | Pictures | `#if` | Repeat |
|---|---|---|---|---|---|
| DOCX/DOTX/ODT/OTT | body, headers, footers, notes, text boxes (`edit.replaceAll`), content controls by tag or title, MERGEFIELD through the engine's mail merge | exporter output pasted as formatted content | `insert.picture` | paragraphs, inline text, table rows | paragraph blocks, inline runs, table rows |
| PPTX/POTX | text frames, table cells, notes (`text.replace` at one match keeps run formatting) | plain text | a text frame holding only `{{img:name}}` becomes the picture in its box | a marker (`{{#if x}}{{/if}}` with nothing between) on a slide keeps or drops the slide; inline in one frame | a slide with `{{#name}}{{/name}}` (e.g. in its notes) is duplicated per record; a table row holding both markers is repeated |
| XLSX/XLTX | cells (`range.setValues`; a cell holding only a number placeholder stays a number) | plain text | `insert.picture` at the cell | a row | rows (the template row is copied first, so its formatting and formulas follow) |
| HWPX/HWP | `edit:replace-all` | plain text | not exposed | not exposed | not exposed |

Limits, each with its reason:

* Formatted values pasted into Word lose footnotes and list markers: the
  clipboard flavour the engine exports (HTML) has neither.  Pictures and
  tables survive.
* Placeholders in a header, footer, note or text box are found only for
  names with a value (the engine lists a document's text without them);
  an unknown one there is not reported.  Inside the body every unknown
  placeholder is reported before anything is written.
* A table row loop needs both markers in one row, in different cells (Word,
  PowerPoint, Excel); a paragraph loop needs both in one container (body or one
  table cell).
* The combined merge copies the body (Word, with a page break), the slides
  (PowerPoint) or each sheet (Excel, named `Sheet 1`, `Sheet 2`).  A Word
  template with MERGEFIELD marks is merged by the engine's own mail merge (one
  page per record) and its `{{ }}` placeholders then see the document-level
  values only.  Hangul has no combined merge: use `#+MERGE_OUTPUT:`.
* Content controls are filled from the values of the document (and, in a
  per-record document, of the record); a control inside a repeated block is
  not a placeholder.
* The 누름틀 (click-here) fields of HWP have no named access in the engine
  (`field:edit` acts at the caret), so Hangul templates use `{{ }}` text.

## Generation pipeline

1. `collect`: Org buffer to a context (values, origin of each, jobs).
2. Optionally Babel on a copy of the buffer first.
3. `validate`: every placeholder of the template is resolved against the
   context (inside sections: against each record).  Unknown ones are listed
   together, and with `error` nothing is written.
4. `fill`: the format's filler runs on a fresh document opened from the
   template (the template file is never modified).
5. `save`: the engine writes the output; a `.pdf` name exports a PDF.

The Word filler walks the placeholders in document order and edits each by
selecting its first remaining occurrence, so repeated blocks (copied by the
engine, formatting included) fill copy by copy.

## Automation

* `M-x office-reader-org-template-generate`: asks for what the buffer lacks.
* `emacs --batch -l office-reader-org-template FILE.org -f office-reader-org-template-batch [--force] [--dry-run] [--babel]`: exit status 1 on any error.
* `tools/org2office-merge` (and `tools/org2office-merge.mk`): the same for several files, staleness included.
* `office-reader-org-template-auto-mode`: regenerates after each save.
* `M-x office-reader-org-template-report`: the dry run: placeholders found in the template, which Org source fills each, and what is unknown.
