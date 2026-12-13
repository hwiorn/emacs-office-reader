//! Emacs dynamic module `office-reader-vector-dyn`: vector drawings through the vectorcraft engine.
//!
//! Every defun is `office-reader-vector-dyn-NAME`. A drawing is a `user-ptr` returned by `open`,
//! one per buffer. Engine errors and panics signal `rust-error` with a message.

mod vector;

use emacs::{Env, Result, defun};
use vector::{R, Vector};

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-vector-dyn", separator = "-")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

fn with<T>(doc: &mut Vector, f: impl FnOnce(&mut Vector) -> R<T>) -> Result<T> {
    office_common::guard(|| f(doc))
}

fn pixels(n: i64) -> Result<u32> {
    u32::try_from(n).ok().filter(|n| *n > 0).ok_or_else(|| emacs::Error::msg(format!("invalid pixel size {n}")))
}

/// Open the drawing at PATH; returns a drawing object.
#[defun(user_ptr)]
fn open(path: String) -> Result<Vector> {
    office_common::guard(|| Vector::open(&path))
}

/// Run engine command ID with PARAMS (a JSON string); returns the result as a JSON string.
#[defun]
fn execute(doc: &mut Vector, id: String, params: String) -> Result<String> {
    with(doc, |d| d.execute(&id, &params))
}

/// Every engine command as a JSON string: [{id, label, menu, shortcut, params, enabled, schema}].
#[defun]
fn commands(doc: &mut Vector) -> Result<String> {
    with(doc, |d| d.commands())
}

/// First artboard as (X0 Y0 X1 Y1) in points.
#[defun]
fn bounds<'e>(env: &'e Env, doc: &mut Vector) -> Result<emacs::Value<'e>> {
    let [a, b, c, d] = with(doc, |d| d.bounds())?;
    env.list((a, b, c, d))
}

/// View fitting the first artboard into WIDTH x HEIGHT pixels: (ZOOM CX . CY).
#[defun]
fn fit_view<'e>(env: &'e Env, doc: &mut Vector, width: i64, height: i64) -> Result<emacs::Value<'e>> {
    let (w, h) = (pixels(width)?, pixels(height)?);
    let (z, cx, cy) = with(doc, |d| d.fit_view(w, h))?;
    env.cons(z, env.cons(cx, cy)?)
}

/// The drawing as a unibyte PNG string, WIDTH x HEIGHT pixels, ZOOM pixels per point, centred on (CX, CY).
#[defun]
fn render(doc: &mut Vector, width: i64, height: i64, zoom: f64, cx: f64, cy: f64) -> Result<Vec<u8>> {
    let (w, h) = (pixels(width)?, pixels(height)?);
    with(doc, |d| d.render(w, h, zoom, cx, cy))
}

/// Undo one step; nil when there is nothing to undo.
#[defun]
fn undo(doc: &mut Vector) -> Result<bool> {
    with(doc, |d| d.undo())
}

/// Redo one step; nil when there is nothing to redo.
#[defun]
fn redo(doc: &mut Vector) -> Result<bool> {
    with(doc, |d| d.redo())
}

/// Non-nil when DOC differs from its last saved state.
#[defun]
fn modified_p(doc: &mut Vector) -> Result<bool> {
    with(doc, |d| d.modified_p())
}

/// Write a copy of DOC to PATH in FORMAT (vectorcraft, svg, svgz, pdf or ai).
#[defun]
fn save(doc: &mut Vector, path: String, format: String) -> Result<()> {
    with(doc, |d| d.save(&path, &format))
}
