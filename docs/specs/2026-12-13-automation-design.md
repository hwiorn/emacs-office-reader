# Automation interfaces: design (2026-12-13)

Request (user, 2026-12-13, Korean): connect the engines added so far to
interfaces like an MCP server and a command line, and to Emacs Lisp
functions, so an AI assistant can use them.

Three layers, each on top of the one before:

1. **Elisp API** `lisp/office-reader-api.el` (namespace `office-reader-api-`).
2. **CLI** `tools/office-reader` (POSIX sh) running `lisp/office-reader-cli.el`
   in `emacs --batch`.
3. **MCP server** `lisp/office-reader-mcp.el` (JSON-RPC 2.0 over stdio),
   started with `tools/office-reader mcp`.

CLI and MCP share one table of named operations, `lisp/office-reader-ops.el`
(name, description, JSON Schema, handler); the MCP tools are that table, the
CLI subcommands call it, and `--server` runs the same call in another Emacs.

Nothing here adds Rust. Every call goes through what the package already has:
the backend generics (`office-reader-backend-*`), the engine command
catalogs and `office-reader-execute`, the save/export registry
(`office-reader-formats`), `office-reader-print-pdf`, the annotation sidecars
and the Org exporters.

## Principles

- **Headless first, live buffers too.** The API never needs a window. A
  handle wraps a document buffer; `office-reader-api-attach` registers a buffer
  the user already has open, so an assistant can act on it.
- **Read-only unless asked.** `open` is read-only. `:edit t` on `open` (or
  `office-reader-api-edit`) switches the buffer to edit mode. Mutations on a
  read-only handle are refused with `office-reader-api-read-only` before the
  engine runs and, for commands the map does not label, after: a command
  that left the document modified is undone and refused.
- **Files are written only where asked.** `save` writes the handle's own
  file, `save-as`, `export` and `print-pdf` write the file given. Backup
  files are off (`office-reader-api-make-backups`).
- **JSON-friendly values.** Every function returns plists, alists with string
  keys avoided, lists and numbers, strings, `t`, `nil` (false/null) so that
  `json-serialize` (with `:null-object nil :false-object nil`) works. Vectors
  from the engines are converted to lists. Binary data is a unibyte string
  and only returned when the caller asks for bytes.
- **One error type.** `office-reader-api-error` with data
  `(CODE MESSAGE . PLIST)`; `CODE` is one of `invalid-params`,
  `no-such-handle`, `unsupported`, `read-only`, `password-required`,
  `file-not-found`, `engine`, `module-missing`, `failed`. The CLI maps it to an
  exit code and the MCP server to a tool error (`isError`) or JSON-RPC error.
- **New formats plug in by registering**, no edits to the API:
  `office-reader-api-register-format` (descriptor) and, where the generic
  backends are not enough, `office-reader-api-define-query` (format specific
  queries) and `cl-defmethod`s on `office-reader-api--text`, `--structure`,
  `--render`, `--search` (all dispatch on the format symbol).

## Elisp API

Handles: `office-reader-api-open FILE &key format password read-only edit`
returns a handle plist `(:handle "h1" :file ... :format "word" :edit nil ...)`;
all other functions take the handle (string id, or the plist). `-close`,
`-handles`, `-attach BUFFER`, `-edit HANDLE &optional ON`, `-info`, `-text`,
`-structure`, `-render`, `-search`, `-commands`, `-execute`, `-undo`, `-redo`,
`-history`, `-save`, `-save-as`, `-export`, `-formats`, `-print-pdf`,
`-annotations`, `-annotate`, `-query`, `-queries`, `-org-export`,
`-org-template`, `-document-formats`.

### Format descriptor

`(office-reader-api-register-format FORMAT :unit UNIT :render RENDER-KIND)`.
UNIT names what the format's pages are (`page`, `sheet`, `slide`, `chapter`);
`info` reports it. The default methods use the backend generics; formats whose
backend lacks an operation define the `office-reader-api--OP` methods. The
formats registered here: hwp pdf word (pages), deck (slides), grid (sheets),
epub (chapters). Comic, photo and vector register the same way from their own
files (`(with-eval-after-load 'office-reader-api ...)` or by `require`-ing
`office-reader-api` and calling the two registration functions); when their
files exist at merge time their bindings are added in
`office-reader-api--builtin-formats`.

### Operations

| Function | Notes |
|---|---|
| `-info` | format, file, unit and count, metadata, `:dirty`, `:revision` (a counter bumped by each mutation through the API), `:editable`, `:edit`, `:password-protected` |
| `-text &key page from to` | whole document, or page/slide/chapter N (1-based) or range; grid text is TSV per sheet |
| `-structure` | outline items `(:level :title :page)`; grid sheets; deck slides with titles and sections; epub toc and spine; pdf outline |
| `-render &key page scale dark output rotation sheet range` | PNG to OUTPUT file or, without OUTPUT, `:bytes` (unibyte). Grid renders through its PDF export and the pdf module; formats with no page images signal `unsupported` |
| `-search QUERY &key case-sensitive limit` | `(:page :text :context)` |
| `-commands &key query menu enabled-only` | engine and ui commands: id, label, menu, mode (`view`/`edit`/`both`), enabled, parsed param schema |
| `-execute HANDLE ID PARAMS` | engine command; PARAMS plist, alist or a JSON object string; ui commands refused; engine result returned |
| `-undo`, `-redo`, `-history` | engine undo stack |
| `-save`, `-save-as FILE &key format`, `-export FILE &key format options` | `format` is a registry id; omitted: by extension |
| `-print-pdf FILE &key pages options` | PDF made for printing |
| `-annotations`, `-annotate` | sidecar records; `:native t` writes into the document |
| `-query HANDLE KIND &rest args` | format specific, see below |
| `-org-export SOURCE FORMAT &key output`, `-org-template SOURCE &key force dry-run` | SOURCE is an Org file or buffer |

### Format specific queries (`-query`)

- grid: `sheets`, `cell REF &key sheet`, `cells RANGE &key sheet` (values and
  formulas), `set-cell REF INPUT &key sheet` and `set-cells RANGE VALUES &key
  sheet` (edit), `used-range &key sheet`.
- deck: `slides` (index, title, text), `slide-text N`, `notes N`, `sections`.
- word: `paragraphs`, `links`.
- pdf: `page-text N`, `form-fields`, `links`.
- epub: `metadata`, `toc`, `spine`, `chapter-source N`, `set-metadata PLIST`
  (edit).
- hwp: `paragraphs`.

`-queries` lists what a handle's format answers.

## CLI

`tools/office-reader SUBCOMMAND [OPTIONS] ARGS`. Runs `emacs --batch -Q`
with the package on the load path (`OFFICE_READER_EMACS`,
`OFFICE_READER_MODULE_DIR`). One Emacs per invocation; the elisp entry point is
`office-reader-cli-main`. Subcommands: `info text structure render commands
exec convert print search annotate org-export org-template merge formats
query mcp`. `--json` everywhere (also the default for structured results;
`text` prints plain text unless `--json`). Errors: message on stderr, exit
status 1 for failures, 2 for usage errors. `--help` per subcommand.

`--server [NAME]` sends the call to a running Emacs through `emacsclient
--eval` (`OFFICE_READER_EMACSCLIENT`), so the assistant acts on the user's
open documents; `--buffer NAME` addresses an open buffer.

## MCP server

Protocol versions `2025-06-18`, `2025-03-26`, `2024-11-05` (negotiated: the server answers with the
client's version when it knows it, else its own). JSON-RPC 2.0, one message per
line on stdin/stdout (stdio transport). Handled: `initialize`,
`notifications/initialized`, `ping`, `tools/list`, `tools/call`,
`resources/list`, `resources/read`, `notifications/cancelled`. Errors use the
standard codes (-32700 parse, -32600 invalid request, -32601 method not found,
-32602 invalid params, -32603 internal). A failing tool returns a result with
`isError: true`.

Tools (mirror the API): `open_document close_document list_documents
document_info get_text get_structure render search list_commands
execute_command undo redo history save save_as export list_formats
list_document_formats annotations annotate list_queries query org_export
org_template print_pdf set_edit_mode attach_buffer`. The command catalogs hold
thousands of commands, so they are not one tool each: `list_commands` filters
by text, menu and enabled state and returns parameter schemas parsed from the
catalog signatures; `execute_command` takes the id and a params object.

Resources: each open handle appears as `office-reader://document/ID/text` and
`.../structure`.

Server state is the handle table. `--bridge` mode (`tools/office-reader mcp
--server`) forwards every tool call to a live Emacs via `emacsclient`, where
the same functions run on the user's buffers.

## Limits (stated up front)

- Rendering regions of a page is not supported (no image cropping in batch
  Emacs); `render` renders whole pages, slides or a grid range.
- EPUB has no page images and no engine commands; its text, toc, metadata and
  chapter sources are available.
- Engine commands that need a UI (dialogs) report their request in the result
  under `:ui-requests` and do nothing else.
- One Emacs process serves one MCP session; handles die with it.

## Tests

`test/office-reader-api-test.el`, `test/office-reader-cli-test.el`,
`test/office-reader-mcp-test.el`; module-dependent tests skip without the
module (`orv-require`), and `OFFICE_READER_REQUIRE_MODULES` turns the skip
into a failure.
