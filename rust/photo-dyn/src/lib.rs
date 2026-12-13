//! Emacs dynamic module `office-reader-photo-dyn`: images through the photocraft engine.
//!
//! Every defun is `office-reader-photo-dyn-NAME`. A document is a `user-ptr` returned by `open`,
//! `new` or `open-bytes`, one per buffer. Coordinates are pixels of the image at 100%. Engine
//! errors and panics signal `rust-error` with a message.

pub mod photo;

use emacs::{Env, Result, Value, defun};
use photo::{Photo, R, View, guard};
use serde_json::Value as Json;

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-photo-dyn", separator = "-")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

fn lisp_err<T>(r: R<T>) -> Result<T> {
    r.map_err(emacs::Error::msg)
}

/// Run `f` on the document with panics caught. The `defun` macro borrows the document out of
/// its `user-ptr` `RefCell`, signalling an error on a re-entrant call.
fn with<T>(doc: &mut Photo, f: impl FnOnce(&mut Photo) -> R<T>) -> Result<T> {
    lisp_err(guard(|| f(doc)))
}

fn json_arg(text: &str) -> Result<Json> {
    if text.trim().is_empty() {
        return Ok(Json::Null);
    }
    serde_json::from_str(text).map_err(|e| emacs::Error::msg(format!("invalid JSON parameters: {e}")))
}

fn to_text(v: &Json) -> R<String> {
    serde_json::to_string(v).map_err(|e| e.to_string())
}

fn pixels(n: i64, what: &str) -> Result<u32> {
    u32::try_from(n).ok().filter(|n| *n > 0).ok_or_else(|| emacs::Error::msg(format!("invalid {what} {n}")))
}

/// A Lisp number (integer or float) as `f64`.
fn num(env: &Env, v: Value<'_>) -> Result<f64> {
    env.call("float", (v,))?.into_rust()
}

/// Open the image, layered document or `.pcraft` bundle at PATH; returns a document object.
#[defun(user_ptr)]
fn open(path: String) -> Result<Photo> {
    lisp_err(guard(|| Photo::open(&path)))
}

/// Open the image DATA (a unibyte string) whose file name is NAME; returns a document object.
#[defun(user_ptr)]
fn open_bytes(name: String, data: Vec<u8>) -> Result<Photo> {
    lisp_err(guard(|| Photo::open_bytes(&name, &data)))
}

/// A new WIDTH x HEIGHT document with BACKGROUND ("white", "black", "transparent", ...).
#[defun(user_ptr)]
fn new(width: i64, height: i64, background: String) -> Result<Photo> {
    let (w, h) = (pixels(width, "width")?, pixels(height, "height")?);
    lisp_err(guard(|| Photo::new(w, h, &background)))
}

/// Notes about anything the import approximated or dropped, as a JSON array string.
#[defun]
fn warnings(doc: &mut Photo) -> Result<String> {
    with(doc, |d| to_text(&Json::from(d.warnings().to_vec())))
}

/// Non-nil when DOC was read from a format it cannot be written back to (XCF, KRA, ...).
#[defun]
fn source_read_only_p(doc: &mut Photo) -> Result<bool> {
    with(doc, |d| Ok(d.source_read_only()))
}

/// (WIDTH . HEIGHT) of DOC in pixels.
#[defun]
fn size<'e>(env: &'e Env, doc: &mut Photo) -> Result<Value<'e>> {
    let (w, h) = with(doc, |d| d.size())?;
    env.cons(i64::from(w), i64::from(h))
}

/// The document as the engine describes it, a JSON string: size, mode, layers (id, name,
/// visible, opacity, blend, bounds), history labels, selection, `canUndo`, `canRedo`.
#[defun]
fn inspect(doc: &mut Photo) -> Result<String> {
    with(doc, |d| to_text(&d.inspect()?))
}

/// Run engine command ID with PARAMS (a JSON string); returns the result as a JSON string.
#[defun]
fn execute(doc: &mut Photo, id: String, params: String) -> Result<String> {
    let params = json_arg(&params)?;
    with(doc, |d| to_text(&d.execute(&id, params)?))
}

/// Every engine command of DOC as a JSON string: [{id, label, menu, shortcut, params, enabled}].
#[defun]
fn commands(doc: &mut Photo) -> Result<String> {
    with(doc, |d| to_text(&d.commands()))
}

/// Undo one step; nil when there is nothing to undo.
#[defun]
fn undo(doc: &mut Photo) -> Result<bool> {
    with(doc, |d| step(d, "canUndo", "edit.undo"))
}

/// Redo one step; nil when there is nothing to redo.
#[defun]
fn redo(doc: &mut Photo) -> Result<bool> {
    with(doc, |d| step(d, "canRedo", "edit.redo"))
}

fn step(doc: &mut Photo, flag: &str, id: &str) -> R<bool> {
    if doc.inspect()?[flag].as_bool() != Some(true) {
        return Ok(false);
    }
    doc.execute(id, Json::Null)?;
    Ok(true)
}

/// Non-nil when DOC differs from its last saved state.
#[defun]
fn modified_p(doc: &mut Photo) -> Result<bool> {
    with(doc, |d| Ok(d.modified()))
}

/// PNG of the image rectangle X0,Y0,X1,Y1 (pixels at 100%; it may reach past the canvas, which
/// shows the desk colour) scaled to OUT-W x OUT-H pixels, rotated clockwise by ROTATION degrees
/// (0, 90, 180, 270), with OVERLAYS (a JSON array of shapes, "" for none) drawn over it.
/// Transparency shows a checkerboard; DARK non-nil picks the dark tones.
#[defun]
fn render_region<'e>(
    env: &'e Env,
    doc: &mut Photo,
    x0: Value<'e>,
    y0: Value<'e>,
    x1: Value<'e>,
    y1: Value<'e>,
    out_w: i64,
    out_h: i64,
    rotation: i64,
    dark: Value<'e>,
    overlays: String,
) -> Result<Vec<u8>> {
    let rect = (num(env, x0)?, num(env, y0)?, num(env, x1)?, num(env, y1)?);
    let size = (pixels(out_w, "width")?, pixels(out_h, "height")?);
    let overlays = json_arg(&overlays)?;
    let view = View { rect, size, dark: dark.is_not_nil(), rotation: rotation.rem_euclid(360) };
    with(doc, |d| d.render_view(view, &overlays))
}

/// PNG of the whole image fitted into MAX-SIDE pixels on its longer side (never enlarged).
#[defun]
fn render_fit<'e>(doc: &mut Photo, max_side: i64, dark: Value<'e>) -> Result<Vec<u8>> {
    let side = pixels(max_side, "size")?;
    let dark = dark.is_not_nil();
    with(doc, |d| d.render_fit(side, dark))
}

/// PNG thumbnail of layer ID alone, fitted into MAX-SIDE pixels.
#[defun]
fn layer_thumbnail<'e>(doc: &mut Photo, id: i64, max_side: i64, dark: Value<'e>) -> Result<Vec<u8>> {
    let side = pixels(max_side, "size")?;
    let id = u64::try_from(id).map_err(|_| emacs::Error::msg(format!("invalid layer id {id}")))?;
    let dark = dark.is_not_nil();
    with(doc, |d| d.layer_thumbnail(id, side, dark))
}

/// 256-bin histograms of the flattened image as a JSON string: {r, g, b, luma}.
#[defun]
fn histogram(doc: &mut Photo) -> Result<String> {
    with(doc, |d| to_text(&d.histogram()?))
}

/// Save DOC to PATH in the format of its extension (or FORMAT, an extension, when non-nil).
/// OPTIONS is a JSON object: quality (JPEG 1-100), webpLossless, webpQuality, layers (layered
/// TIFF), stripExif. With COPY non-nil DOC keeps its file and modified state.  Returns the
/// engine's warnings about lost data as a JSON array string.
#[defun]
fn save<'e>(doc: &mut Photo, path: String, format: Option<String>, options: String, copy: Value<'e>) -> Result<String> {
    let options = json_arg(&options)?;
    let copy = copy.is_not_nil();
    with(doc, |d| to_text(&Json::from(d.save(&path, format.as_deref(), &options, copy)?)))
}

/// DOC encoded in format EXT ("png", "jpg", ...) as a unibyte string.
#[defun]
fn encode(doc: &mut Photo, ext: String, options: String) -> Result<Vec<u8>> {
    let options = json_arg(&options)?;
    with(doc, |d| d.encode(&ext, &options))
}

/// Apply OPS, a JSON array of operations, to the image DATA of file type EXT and return the
/// result in the same format: {"op":"rotate","degrees":90}, {"op":"crop","x","y","width",
/// "height"}, {"op":"levels","inBlack","gamma","inWhite","outBlack","outWhite"},
/// {"op":"curves","points":[[in,out],...]}, {"op":"brightness-contrast","brightness","contrast"},
/// {"op":"sharpen","amount","radius","threshold"}, {"op":"auto-levels"}.
#[defun]
fn process_image(data: Vec<u8>, ext: String, ops: String) -> Result<Vec<u8>> {
    let ops = json_arg(&ops)?;
    lisp_err(guard(|| photo::process_image(&data, &ext, &ops)))
}
