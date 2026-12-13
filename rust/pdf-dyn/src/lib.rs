//! Emacs dynamic module `office-reader-pdf-dyn`: PDF via the pdfcraft engine (hwiorn fork).
//!
//! Every function is `office-reader-pdf-dyn-NAME`. Documents are user pointers returned by
//! `open`. Pages are 0-based; geometry is in points of the displayed page, origin top-left, y
//! down. Structured results are JSON strings (read them with `json-parse-string`). Errors and
//! engine panics signal `rust-error` with a message.

pub mod azw4;
pub mod fonts;
pub mod session;

use std::cell::RefCell;
use std::path::Path;

use emacs::{defun, Env, IntoLisp, Result, Value};
use office_common::{guard, lisp, with_mut, with_ref};
use serde_json::json;

use crate::fonts::{Script, Style};
use crate::session::PdfSession;

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-pdf-dyn", separator = "-")]
fn init(_env: &Env) -> Result<()> {
    Ok(())
}

type Doc = RefCell<PdfSession>;

fn page_index(page: i64) -> std::result::Result<usize, String> {
    usize::try_from(page).map_err(|_| format!("page {page} is out of range (pages are 0-based)"))
}

fn to_json(value: &serde_json::Value) -> std::result::Result<String, String> {
    office_common::json::to_json(value)
}

/// Open the PDF file PATH; return a document.
#[defun(user_ptr)]
fn open(path: String) -> Result<Doc> {
    guard(|| PdfSession::open(Path::new(&path), None).map(RefCell::new))
}

/// Write the PDF inside the Kindle Print Replica (AZW4) file PATH to the file OUT.  A protected
/// book is refused with the DRM scheme named; DRM is never removed.
#[defun]
fn azw4_extract(path: String, out: String) -> Result<()> {
    guard(|| azw4::extract_to(Path::new(&path), Path::new(&out)))
}

/// Open the encrypted PDF file PATH with PASSWORD; return a document.
#[defun(user_ptr)]
fn open_with_password(path: String, password: String) -> Result<Doc> {
    guard(|| PdfSession::open(Path::new(&path), Some(&password)).map(RefCell::new))
}

/// Number of pages of DOC.
#[defun]
fn page_count(doc: &Doc) -> Result<i64> {
    with_ref(doc, |s| Ok(s.page_count()? as i64))
}

/// Displayed size (WIDTH . HEIGHT) of 0-based PAGE in points.
#[defun]
fn page_size<'e>(env: &'e Env, doc: &Doc, page: i64) -> Result<Value<'e>> {
    let (w, h) = with_ref(doc, |s| s.page_size(page_index(page)?))?;
    env.cons(w, h)
}

/// PAGE of DOC as PNG data (a unibyte string), WIDTH pixels wide.
#[defun]
fn render_page<'e>(env: &'e Env, doc: &Doc, page: i64, width: i64) -> Result<Value<'e>> {
    let png = with_mut(doc, |s| {
        let width = u32::try_from(width).map_err(|_| format!("width {width} is out of range"))?;
        s.render_png(page_index(page)?, width)
    })?;
    lisp::unibyte(env, &png)
}

/// PAGE of DOC as PNG data WIDTH pixels wide before turning it clockwise by ROTATION degrees (a
/// multiple of 90); colours are inverted when INVERT is non-nil.
#[defun]
fn render_page_view<'e>(
    env: &'e Env,
    doc: &Doc,
    page: i64,
    width: i64,
    rotation: i64,
    invert: Value<'e>,
) -> Result<Value<'e>> {
    let invert = invert.is_not_nil();
    let png = with_mut(doc, |s| {
        let width = u32::try_from(width).map_err(|_| format!("width {width} is out of range"))?;
        office_common::image::transform_png(
            s.render_png(page_index(page)?, width)?,
            rotation,
            invert,
        )
    })?;
    lisp::unibyte(env, &png)
}

/// Text of PAGE in reading order.
#[defun]
fn text(doc: &Doc, page: i64) -> Result<String> {
    with_mut(doc, |s| s.text(page_index(page)?))
}

/// JSON list of PAGE's glyphs: {text, rect [x0 y0 x1 y1], line, space_before}.
#[defun]
fn glyph_rects(doc: &Doc, page: i64) -> Result<String> {
    with_mut(doc, |s| to_json(&s.glyphs(page_index(page)?)?))
}

/// Index of the glyph at X, Y on PAGE (or nearest it), or nil when the page has no text.
#[defun]
fn glyph_at(doc: &Doc, page: i64, x: f64, y: f64) -> Result<Option<i64>> {
    with_mut(doc, |s| {
        Ok(s.glyph_at(page_index(page)?, x, y)?.map(|i| i as i64))
    })
}

/// JSON {start, end, text, rects} of the word at X, Y on PAGE, or "null".
#[defun]
fn word_at(doc: &Doc, page: i64, x: f64, y: f64) -> Result<String> {
    with_mut(doc, |s| to_json(&s.word_at(page_index(page)?, x, y)?))
}

/// JSON {text, rects} of glyphs START..END of PAGE, one rectangle per line (selection).
#[defun]
fn line_rects(doc: &Doc, page: i64, start: i64, end: i64) -> Result<String> {
    with_mut(doc, |s| {
        let start = usize::try_from(start).map_err(|_| "start must not be negative")?;
        let end = usize::try_from(end).map_err(|_| "end must not be negative")?;
        to_json(&s.line_rects(page_index(page)?, start, end)?)
    })
}

/// JSON list of the matches of QUERY: {page, text, rects}, pages 0-based.
#[defun]
fn find(doc: &Doc, query: String) -> Result<String> {
    with_mut(doc, |s| to_json(&s.find(&query)?))
}

/// JSON outline (bookmarks) of DOC: {title, page, children}.
#[defun]
fn outline(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| to_json(&s.outline()?))
}

/// JSON metadata of DOC.
#[defun]
fn info(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| to_json(&s.info()?))
}

/// Run engine tool TOOL on DOC with the JSON object PARAMS; return its JSON result.
#[defun]
fn execute(doc: &Doc, tool: String, params: String) -> Result<String> {
    with_mut(doc, |s| s.execute(&tool, &params))
}

/// Write the document attachment NAME of DOC (as `doc_info' lists it) to the file PATH.
#[defun]
fn save_attachment(doc: &Doc, name: String, path: String) -> Result<()> {
    with_mut(doc, |s| s.save_attachment(&name, Path::new(&path)))
}

/// Write saved revision REVISION (1 is the oldest) of DOC to the file PATH.
#[defun]
fn save_revision(doc: &Doc, revision: u64, path: String) -> Result<()> {
    with_mut(doc, |s| s.save_revision(revision, Path::new(&path)))
}

/// Like `execute' for a document that may not be edited: a tool that changes DOC is taken back
/// and signals an error naming `C-x C-q'.
#[defun]
fn execute_view(doc: &Doc, tool: String, params: String) -> Result<String> {
    with_mut(doc, |s| s.execute_view(&tool, &params))
}

/// JSON list of the engine's commands (menu, label, shortcut, enabled, tool) for DOC.
#[defun]
fn commands(doc: &Doc) -> Result<String> {
    with_mut(doc, |s| s.commands())
}

/// JSON list of every engine tool: {name, title, description, input_schema, command,
/// read_only, destructive}; `command` is the command id the tool runs, or null.
#[defun]
fn tools() -> Result<String> {
    guard(|| to_json(&session::tool_schemas()))
}

/// Undo the last edit of DOC; return its label.
#[defun]
fn undo(doc: &Doc) -> Result<String> {
    with_mut(doc, |s| s.undo())
}

/// Redo the last undone edit of DOC; return its label.
#[defun]
fn redo(doc: &Doc) -> Result<String> {
    with_mut(doc, |s| s.redo())
}

/// Label of what undo would undo in DOC, or nil.
#[defun]
fn undo_label(doc: &Doc) -> Result<Option<String>> {
    with_ref(doc, |s| s.undo_label())
}

/// Label of what redo would redo in DOC, or nil.
#[defun]
fn redo_label(doc: &Doc) -> Result<Option<String>> {
    with_ref(doc, |s| s.redo_label())
}

/// Non-nil when DOC differs from the file it was last saved to or opened from.
#[defun]
fn modified_p<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    with_ref(doc, |s| Ok(s.modified()))?.into_lisp(env)
}

/// Save DOC to PATH (nil: its own file). INCREMENTAL non-nil appends an update; the symbol
/// `full' rewrites the file; nil lets the engine choose.
#[defun]
fn save<'e>(
    env: &'e Env,
    doc: &Doc,
    path: Option<String>,
    incremental: Value<'e>,
) -> Result<Value<'e>> {
    let full = env.intern("full")?;
    let mode = if incremental == full {
        Some(false)
    } else if incremental.is_not_nil() {
        Some(true)
    } else {
        None
    };
    with_mut(doc, |s| s.save(path.as_deref(), mode))?;
    env.intern("t")
}

/// JSON {annotations, fields} at X, Y on PAGE of DOC.
#[defun]
fn hit_test(doc: &Doc, page: i64, x: f64, y: f64) -> Result<String> {
    with_mut(doc, |s| to_json(&s.hit_test(page_index(page)?, x, y)?))
}

/// Make the text in Form XObjects on PAGE editable (draws them into the page; undoable).
/// Return how many groups were opened.
#[defun]
fn prepare_page(doc: &Doc, page: i64) -> Result<i64> {
    with_mut(doc, |s| Ok(s.prepare_page(page_index(page)?)? as i64))
}

/// Use face FACE (nil: the best face for SCRIPT) of the font file PATH for new text of SCRIPT
/// (`korean', `japanese', `chinese-simplified', `chinese-traditional', `arabic', `hebrew',
/// `thai', `devanagari' or `other') in STYLE (`sans' or `serif'; nil: sans).
/// Return JSON {name, path, face}.
#[defun]
fn set_script_font(
    script: String,
    path: String,
    face: Option<i64>,
    style: Option<String>,
) -> Result<String> {
    guard(|| {
        let script = Script::parse(&script)?;
        let style = style
            .as_deref()
            .map(Style::parse)
            .transpose()?
            .unwrap_or(Style::Sans);
        let face = face
            .map(|f| u32::try_from(f).map_err(|_| format!("face {f} is out of range")))
            .transpose()?;
        let font = fonts::set(script, style, Path::new(&path), face)?;
        to_json(&json!({ "name": font.name, "path": font.path, "face": font.face }))
    })
}

/// JSON {SCRIPT: {sans, serif}} of the installed faces in use for every script ({name, path,
/// face} or null), searching the installed fonts for those not chosen yet.
#[defun]
fn script_fonts() -> Result<String> {
    guard(|| {
        let describe = |script, style| {
            fonts::current(script, style)
                .map(|f| json!({ "name": f.name, "path": f.path, "face": f.face }))
        };
        let mut all = serde_json::Map::new();
        for script in fonts::SCRIPTS.into_iter().filter(|s| *s != Script::Other) {
            all.insert(
                script.name().into(),
                json!({ "sans": describe(script, Style::Sans), "serif": describe(script, Style::Serif) }),
            );
        }
        to_json(&serde_json::Value::Object(all))
    })
}
