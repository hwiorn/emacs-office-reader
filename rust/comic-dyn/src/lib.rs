//! Emacs dynamic module `office-reader-comic-dyn`: comic book archives
//! (CBZ, CBT, CB7, CBR, CBA) and folders of images.
//!
//! Every function is `office-reader-comic-dyn-NAME`.  Documents are user
//! pointers returned by `open`.  Pages are 0-based.  A "view" is a list of
//! page numbers laid side by side (one page, or a spread).  Structured
//! results are JSON strings.  Errors and engine panics signal `rust-error`;
//! a missing or wrong password starts the message with `password required`
//! or `wrong password`.

pub mod container;
pub mod info;
pub mod model;
pub mod natural;
pub mod pixels;
pub mod store;

use std::cell::RefCell;
use std::path::{Path, PathBuf};

use emacs::{defun, Env, Result, Value};
use office_common::{guard, lisp, with_mut, with_ref};

use crate::model::Comic;
use crate::pixels::Adjust;

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-comic-dyn", separator = "-")]
fn init(_env: &Env) -> Result<()> {
    Ok(())
}

type Doc = RefCell<Comic>;

fn index(n: i64, what: &str) -> std::result::Result<usize, String> {
    usize::try_from(n).map_err(|_| format!("{what} {n} is out of range (they are 0-based)"))
}

fn indices(pages: &[i64]) -> std::result::Result<Vec<usize>, String> {
    pages.iter().map(|&p| index(p, "page")).collect()
}

/// The elements of the Lisp list LIST converted with CONVERT.
fn lisp_list<T>(env: &Env, list: Value<'_>, convert: impl Fn(Value<'_>) -> Result<T>) -> Result<Vec<T>> {
    let mut out = Vec::new();
    let mut rest = list;
    while rest.is_not_nil() {
        out.push(convert(env.call("car", [rest])?)?);
        rest = env.call("cdr", [rest])?;
    }
    Ok(out)
}

fn page_list(env: &Env, list: Value<'_>) -> Result<Vec<i64>> {
    lisp_list(env, list, |v| v.into_rust::<i64>())
}

/// Open the comic archive or folder PATH, with PASSWORD (a string or nil).
#[defun(user_ptr)]
fn open(path: String, password: Option<String>) -> Result<Doc> {
    guard(|| Comic::open(Path::new(&path), password.as_deref()).map(RefCell::new))
}

/// Number of pages of DOC.
#[defun]
fn page_count(doc: &Doc) -> Result<i64> {
    with_ref(doc, |s| Ok(s.page_count() as i64))
}

/// Size (WIDTH . HEIGHT) in pixels of 0-based PAGE at scale 1.
#[defun]
fn page_size<'e>(env: &'e Env, doc: &Doc, page: i64) -> Result<Value<'e>> {
    let (w, h) = with_mut(doc, |s| s.page_size(index(page, "page")?))?;
    env.cons(w, h)
}

/// Size (WIDTH . HEIGHT) of the list PAGES laid side by side at scale 1.
#[defun]
fn view_size<'e>(env: &'e Env, doc: &Doc, pages: Value<'e>) -> Result<Value<'e>> {
    let pages = page_list(env, pages)?;
    let (w, h) = with_mut(doc, |s| s.view_size(&indices(&pages)?))?;
    env.cons(w, h)
}

/// PNG data (unibyte) of the list PAGES side by side at SCALE, turned
/// clockwise by ROTATION degrees, colours inverted when INVERT is non-nil.
#[defun]
fn render<'e>(env: &'e Env, doc: &Doc, pages: Value<'e>, scale: f64, rotation: i64, invert: Value<'e>) -> Result<Value<'e>> {
    let pages = page_list(env, pages)?;
    let invert = invert.is_not_nil();
    let png = with_mut(doc, |s| s.render(&indices(&pages)?, scale, rotation, invert))?;
    lisp::unibyte(env, &png)
}

/// PNG data of the rectangle X Y WIDTH HEIGHT of the view PAGES rendered at
/// SCALE and ROTATION (the rectangle is in pixels of that rendering).
#[defun]
#[allow(clippy::too_many_arguments)]
fn region<'e>(
    env: &'e Env,
    doc: &Doc,
    pages: Value<'e>,
    scale: f64,
    rotation: i64,
    invert: Value<'e>,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
) -> Result<Value<'e>> {
    let pages = page_list(env, pages)?;
    let invert = invert.is_not_nil();
    let png = with_mut(doc, |s| s.region(&indices(&pages)?, scale, rotation, invert, (x, y, width, height)))?;
    lisp::unibyte(env, &png)
}

/// PNG thumbnail of PAGE fitting EDGE by EDGE pixels.
#[defun]
fn thumbnail<'e>(env: &'e Env, doc: &Doc, page: i64, edge: i64) -> Result<Value<'e>> {
    let png = with_mut(doc, |s| {
        let edge = u32::try_from(edge).ok().filter(|e| *e > 0).ok_or("thumbnail size must be positive")?;
        s.thumbnail(index(page, "page")?, edge)
    })?;
    lisp::unibyte(env, &png)
}

/// The original image file of PAGE (unibyte string).
#[defun]
fn page_data<'e>(env: &'e Env, doc: &Doc, page: i64) -> Result<Value<'e>> {
    let bytes = with_mut(doc, |s| s.page_bytes(index(page, "page")?))?;
    lisp::unibyte(env, &bytes)
}

/// The archive name of PAGE.
#[defun]
fn page_name(doc: &Doc, page: i64) -> Result<String> {
    with_ref(doc, |s| s.page_name(index(page, "page")?).map(str::to_string))
}

/// Colour correction applied to every rendering: BRIGHTNESS -1..1 added,
/// CONTRAST multiplier around mid grey, GAMMA exponent (1 is neutral).
#[defun]
fn set_adjust(doc: &Doc, brightness: f64, contrast: f64, gamma: f64) -> Result<()> {
    with_mut(doc, |s| {
        s.set_adjust(Adjust { brightness: brightness.clamp(-1.0, 1.0), contrast: contrast.clamp(0.0, 4.0), gamma: gamma.clamp(0.1, 5.0) });
        Ok(())
    })
}

/// JSON description of DOC: kind, writable, manga, cover, ComicInfo fields and pages.
#[defun]
fn info(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| office_common::json::to_json(&s.to_json()))
}

/// Delete PAGE.
#[defun]
fn delete_page(doc: &Doc, page: i64) -> Result<()> {
    with_mut(doc, |s| s.delete_page(index(page, "page")?))
}

/// Move PAGE so that it becomes page TO.
#[defun]
fn move_page(doc: &Doc, page: i64, to: i64) -> Result<()> {
    with_mut(doc, |s| s.move_page(index(page, "page")?, index(to, "page")?))
}

/// Insert the image files in the list FILES before page AT; return how many.
#[defun]
fn insert_pages<'e>(env: &'e Env, doc: &Doc, at: i64, files: Value<'e>) -> Result<i64> {
    let files: Vec<PathBuf> = lisp_list(env, files, |v| v.into_rust::<String>())?.into_iter().map(PathBuf::from).collect();
    with_mut(doc, |s| {
        Ok(s.insert_pages(index(at, "position")?, &files)? as i64)
    })
}

/// Replace PAGE by the image file FILE.
#[defun]
fn replace_page(doc: &Doc, page: i64, file: String) -> Result<()> {
    with_mut(doc, |s| s.replace_page(index(page, "page")?, Path::new(&file)))
}

/// Turn PAGE clockwise by ROTATION degrees (a multiple of 90) and, when the
/// four numbers X Y WIDTH HEIGHT are given, keep that rectangle of the result.
#[defun]
fn transform_page(doc: &Doc, page: i64, rotation: i64, x: Option<i64>, y: Option<i64>, width: Option<i64>, height: Option<i64>) -> Result<()> {
    with_mut(doc, |s| {
        let crop = match (x, y, width, height) {
            (Some(x), Some(y), Some(w), Some(h)) => {
                let to = |n: i64| u32::try_from(n).map_err(|_| format!("crop value {n} is out of range"));
                Some((to(x)?, to(y)?, to(w)?, to(h)?))
            }
            (None, None, None, None) => None,
            _ => return Err("a crop needs X, Y, WIDTH and HEIGHT".to_string()),
        };
        s.transform_page(index(page, "page")?, rotation, crop)
    })
}

/// Make PAGE the front cover.
#[defun]
fn set_cover(doc: &Doc, page: i64) -> Result<()> {
    with_mut(doc, |s| s.set_cover(index(page, "page")?))
}

/// Set the ComicInfo field KEY to VALUE (empty removes it).
#[defun]
fn set_field(doc: &Doc, key: String, value: String) -> Result<()> {
    with_mut(doc, |s| s.set_field(&key, &value))
}

/// Set several ComicInfo fields from the JSON object FIELDS in one undo step.
#[defun]
fn set_fields(doc: &Doc, fields: String) -> Result<()> {
    with_mut(doc, |s| {
        let value: serde_json::Value = serde_json::from_str(&fields).map_err(|e| format!("bad fields: {e}"))?;
        let object = value.as_object().ok_or("fields must be a JSON object")?;
        let pairs: Vec<(String, String)> = object
            .iter()
            .map(|(k, v)| v.as_str().map(|v| (k.clone(), v.to_string())).ok_or_else(|| format!("field {k} must be a string")))
            .collect::<std::result::Result<_, _>>()?;
        s.set_fields(&pairs)
    })
}

/// Read right to left when RTL is non-nil.
#[defun]
fn set_manga(doc: &Doc, rtl: Value) -> Result<()> {
    let rtl = rtl.is_not_nil();
    with_mut(doc, |s| s.set_manga(rtl))
}

/// Mark or unmark PAGE as a double page.
#[defun]
fn set_double_page(doc: &Doc, page: i64, double: Value) -> Result<()> {
    let double = double.is_not_nil();
    with_mut(doc, |s| s.set_double_page(index(page, "page")?, double))
}

/// Undo the last edit; return its label.
#[defun]
fn undo(doc: &Doc) -> Result<String> {
    with_mut(doc, |s| s.undo())
}

/// Redo the last undone edit; return its label.
#[defun]
fn redo(doc: &Doc) -> Result<String> {
    with_mut(doc, |s| s.redo())
}

/// JSON list of undo labels, most recent first.
#[defun]
fn undo_labels(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| office_common::json::to_json(&serde_json::json!(s.undo_labels())))
}

/// Non-nil when DOC has unsaved edits.
#[defun]
fn modified_p(doc: &Doc) -> Result<bool> {
    with_ref(doc, |s| Ok(s.modified()))
}

/// Write DOC back to its own file (CBZ, CBT, CB7); CBR and CBA refuse.
#[defun]
fn save(doc: &Doc) -> Result<()> {
    with_mut(doc, |s| s.save())
}

/// Write DOC to PATH as CBZ, CBT or CB7 by its extension; DOC then belongs to PATH.
#[defun]
fn save_as(doc: &Doc, path: String) -> Result<()> {
    with_mut(doc, |s| s.save_as(Path::new(&path)))
}
