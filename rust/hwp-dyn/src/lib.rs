//! Emacs dynamic module `office-reader-hwp-dyn`: HWP/HWPX via rhwp.
//!
//! Every function is `office-reader-hwp-dyn-NAME`. Documents are user
//! pointers returned by `open`. Errors signal `rust-error` with a message
//! (panics included); an encrypted document without the right password
//! signals `office-reader-password-required`. Editing calls return a JSON
//! object (see `session::EditResult`).

pub mod html;
pub mod session;

use std::cell::RefCell;
use std::path::Path;

use emacs::{defun, Env, IntoLisp, Result, Value};
use office_common::{guard, lisp, with_mut, with_ref};

use crate::session::{HwpSession, ObjectRef, OpenError, SaveFormat};

emacs::plugin_is_GPL_compatible!();

emacs::define_errors! {
    office_reader_password_required "Document requires a password" (error)
}

#[emacs::module(name = "office-reader-hwp-dyn", separator = "-")]
fn init(_env: &Env) -> Result<()> {
    Ok(())
}

type Doc = RefCell<HwpSession>;

fn json<T: serde::Serialize>(value: &T) -> std::result::Result<String, String> {
    office_common::json::to_json(value)
}

/// Rendering backend of this build: `png' (Skia) or `svg'.
#[defun]
fn backend(env: &Env) -> Result<Value<'_>> {
    env.intern(HwpSession::backend())
}

/// Open the HWP/HWPX file PATH, with optional PASSWORD; return a document.
#[defun(user_ptr)]
fn open(env: &Env, path: String, password: Option<String>) -> Result<Doc> {
    let opened = guard(|| Ok(HwpSession::open(Path::new(&path), password.as_deref())))?;
    match opened {
        Ok(session) => Ok(RefCell::new(session)),
        Err(OpenError::PasswordRequired(msg)) => env.signal(office_reader_password_required, (msg,)),
        Err(OpenError::Other(msg)) => Err(emacs::Error::msg(msg)),
    }
}

/// Number of pages of DOC.
#[defun]
fn page_count(doc: &Doc) -> Result<u32> {
    with_ref(doc, |s| Ok(s.page_count()))
}

/// Size (WIDTH . HEIGHT) of 0-based PAGE in pixels at scale 1.
#[defun]
fn page_size<'e>(env: &'e Env, doc: &Doc, page: u32) -> Result<Value<'e>> {
    let (w, h) = with_ref(doc, |s| s.page_size(page))?;
    env.cons(w, h)
}

/// Render PAGE at SCALE, ROTATION degrees, INVERT colours: (TYPE . BYTES).
#[defun]
fn render_page<'e>(
    env: &'e Env,
    doc: &Doc,
    page: u32,
    scale: f64,
    rotation: i64,
    invert: Value<'e>,
) -> Result<Value<'e>> {
    let invert = invert.is_not_nil();
    let rendered = with_ref(doc, |s| s.render_page(page, scale, rotation, invert))?;
    lisp::image_data(env, rendered.kind, &rendered.bytes)
}

/// Plain text of DOC, one paragraph per line.
#[defun]
fn text(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| Ok(s.text()))
}

/// HTML of PAGE for shr.
#[defun]
fn page_html(doc: &Doc, page: u32) -> Result<String> {
    with_ref(doc, |s| s.page_html(page))
}

/// HTML of the whole document for shr.
#[defun]
fn document_html(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| s.document_html())
}

/// Outline as a list of (LEVEL TITLE PAGE).
#[defun]
fn outline<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    let entries = with_ref(doc, |s| s.outline())?;
    let items = entries
        .into_iter()
        .map(|e| env.list((i64::from(e.level), e.title, i64::from(e.page))))
        .collect::<Result<Vec<_>>>()?;
    lisp::list(env, items)
}

/// Search QUERY; return up to LIMIT hits as (PAGE TEXT CONTEXT).
#[defun]
fn search<'e>(
    env: &'e Env,
    doc: &Doc,
    query: String,
    case_sensitive: Value<'e>,
    limit: usize,
) -> Result<Value<'e>> {
    let case_sensitive = case_sensitive.is_not_nil();
    let hits = with_ref(doc, |s| Ok(s.search(&query, case_sensitive, limit)))?;
    let items = hits
        .into_iter()
        .map(|h| env.list((i64::from(h.page), h.text, h.context)))
        .collect::<Result<Vec<_>>>()?;
    lisp::list(env, items)
}

/// Document metadata as a JSON string.
#[defun]
fn info(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| Ok(s.info()))
}

/// Non-nil when DOC has an editable text position.
#[defun]
fn editable_p(doc: &Doc) -> Result<bool> {
    with_ref(doc, |s| Ok(s.editable()))
}

/// Format DOC was opened or last saved in: `hwp' or `hwpx'.
#[defun]
fn source_format<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    let format = with_ref(doc, |s| Ok(s.source_format()))?;
    env.intern(format.extension())
}

/// Caret, selection and history state as JSON.
#[defun]
fn state(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| json(&s.state()?))
}

/// Move the caret to page coordinates X Y of PAGE; EXTEND keeps the anchor.
#[defun]
fn hit_test(doc: &Doc, page: u32, x: f64, y: f64, extend: Value<'_>) -> Result<String> {
    let extend = extend.is_not_nil();
    with_mut(doc, |s| json(&s.hit_test(page, x, y, extend)?))
}

/// Caret rectangle as JSON ({page,x,y,height,...} or null).
#[defun]
fn caret_rect(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| json(&s.caret_rect()?))
}

/// Selection rectangles as a JSON array of {page,bounds:{x,y,width,height}}.
#[defun]
fn selection_rects(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| json(&s.selection_rects()?))
}

/// Insert TEXT at the caret (replacing the selection).
#[defun]
fn insert_text(doc: &Doc, text: String) -> Result<String> {
    with_mut(doc, |s| json(&s.insert_text(&text)?))
}

/// Run caret/edit command JSON (rhwp NativeEditCommand or adapter motion).
#[defun]
fn edit_command(doc: &Doc, command: String) -> Result<String> {
    with_mut(doc, |s| json(&s.edit_command(&command)?))
}

/// Run engine catalog command ID with PARAMS (JSON object string or nil).
#[defun]
fn execute(doc: &Doc, id: String, params: Option<String>) -> Result<String> {
    with_mut(doc, |s| json(&s.execute(&id, params.as_deref().unwrap_or(""))?))
}

/// Undo one step.
#[defun]
fn undo(doc: &Doc) -> Result<String> {
    with_mut(doc, |s| json(&s.undo()?))
}

/// Redo one step.
#[defun]
fn redo(doc: &Doc) -> Result<String> {
    with_mut(doc, |s| json(&s.redo()?))
}

/// Non-nil when an undo step exists.
#[defun]
fn can_undo(doc: &Doc) -> Result<bool> {
    with_ref(doc, |s| Ok(s.can_undo()))
}

/// Non-nil when a redo step exists.
#[defun]
fn can_redo(doc: &Doc) -> Result<bool> {
    with_ref(doc, |s| Ok(s.can_redo()))
}

/// Undo step labels, most recent first.
#[defun]
fn undo_history<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    let labels = with_ref(doc, |s| Ok(s.undo_history()))?;
    let items = labels
        .into_iter()
        .map(|label| label.into_lisp(env))
        .collect::<Result<Vec<_>>>()?;
    lisp::list(env, items)
}

/// Non-nil when DOC differs from its last saved state.
#[defun]
fn modified_p(doc: &Doc) -> Result<bool> {
    with_ref(doc, |s| Ok(s.modified()))
}

/// Save DOC to PATH as FORMAT ("hwp", "hwpx", or nil for the current format).
#[defun]
fn save(doc: &Doc, path: String, format: Option<String>) -> Result<()> {
    with_mut(doc, |s| {
        let format = format.as_deref().map(SaveFormat::from_name).transpose()?;
        s.save(Path::new(&path), format)
    })
}

/// Engine catalog ids `execute' implements.
#[defun]
fn supported_commands(env: &Env) -> Result<Value<'_>> {
    let items = HwpSession::supported_commands()
        .iter()
        .map(|id| id.into_lisp(env))
        .collect::<Result<Vec<_>>>()?;
    lisp::list(env, items)
}

/// Answer the read-only query NAME about DOC as JSON (objects, styles, hyperlink,
/// page-setup, selected-object, view).
#[defun]
fn query(doc: &Doc, name: String) -> Result<String> {
    with_ref(doc, |s| json(&s.query(&name)?))
}

/// What is under page point (X, Y) of 0-based PAGE, as JSON.
#[defun]
fn object_at(doc: &Doc, page: u32, x: f64, y: f64) -> Result<String> {
    with_mut(doc, |s| json(&s.object_at(page, x, y)?))
}

/// Select the object at SECTION, PARAGRAPH, CONTROL; with nil SECTION, select none.
#[defun]
fn select_object(doc: &Doc, section: Option<u32>, paragraph: u32, control: u32) -> Result<()> {
    with_mut(doc, |s| {
        s.select_object(section.map(|section| ObjectRef {
            section: section as usize,
            paragraph: paragraph as usize,
            control: control as usize,
        }))
    })
}

/// Write an empty document to PATH (*.hwp or *.hwpx).
#[defun]
fn write_blank(path: String) -> Result<()> {
    guard(|| HwpSession::write_blank(Path::new(&path)))
}
