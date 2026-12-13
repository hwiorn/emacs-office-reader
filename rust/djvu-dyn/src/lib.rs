//! Emacs dynamic module `office-reader-djvu-dyn`: DjVu documents, view only.
//!
//! Every function is `office-reader-djvu-dyn-NAME`.  Documents are user
//! pointers returned by `open`.  Pages are 0-based.  Structured results are
//! JSON strings; rectangles are `[x0, y0, x1, y1]` in page pixels at scale 1.
//! Errors and engine panics signal `rust-error`.

pub mod book;

use std::cell::RefCell;
use std::path::Path;

use emacs::{defun, Env, Result, Value};
use office_common::{guard, lisp, with_ref};
use serde_json::json;

use crate::book::Djvu;

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-djvu-dyn", separator = "-")]
fn init(_env: &Env) -> Result<()> {
    Ok(())
}

type Doc = RefCell<Djvu>;

fn index(n: i64, what: &str) -> std::result::Result<usize, String> {
    usize::try_from(n).map_err(|_| format!("{what} {n} is out of range (they are 0-based)"))
}

/// Open the DjVu file PATH.
#[defun(user_ptr)]
fn open(path: String) -> Result<Doc> {
    guard(|| Djvu::open(Path::new(&path)).map(RefCell::new))
}

/// Number of pages of DOC.
#[defun]
fn page_count(doc: &Doc) -> Result<i64> {
    with_ref(doc, |s| Ok(s.page_count() as i64))
}

/// Size (WIDTH . HEIGHT) in pixels of 0-based PAGE at scale 1.
#[defun]
fn page_size<'e>(env: &'e Env, doc: &Doc, page: i64) -> Result<Value<'e>> {
    let (w, h) = with_ref(doc, |s| s.page_size(index(page, "page")?))?;
    env.cons(w, h)
}

/// PNG data (unibyte) of PAGE at SCALE, turned clockwise by ROTATION degrees,
/// colours inverted when INVERT is non-nil.
#[defun]
fn render<'e>(env: &'e Env, doc: &Doc, page: i64, scale: f64, rotation: i64, invert: Value<'e>) -> Result<Value<'e>> {
    let invert = invert.is_not_nil();
    let png = with_ref(doc, |s| s.render(index(page, "page")?, scale, rotation, invert))?;
    lisp::unibyte(env, &png)
}

/// PNG thumbnail of PAGE fitting EDGE by EDGE pixels.
#[defun]
fn thumbnail<'e>(env: &'e Env, doc: &Doc, page: i64, edge: i64) -> Result<Value<'e>> {
    let png = with_ref(doc, |s| {
        let edge = u32::try_from(edge).map_err(|_| "thumbnail size must be positive".to_string())?;
        s.thumbnail(index(page, "page")?, edge)
    })?;
    lisp::unibyte(env, &png)
}

/// Text of PAGE (one line per text line); the empty string when the page has no text layer.
#[defun]
fn page_text(doc: &Doc, page: i64) -> Result<String> {
    with_ref(doc, |s| s.page_text(index(page, "page")?))
}

/// JSON list of the words of PAGE: objects with text, x0, y0, x1, y1 and line.
#[defun]
fn words(doc: &Doc, page: i64) -> Result<String> {
    with_ref(doc, |s| {
        let words: Vec<_> = s
            .words(index(page, "page")?)?
            .into_iter()
            .map(|w| json!({"text": w.text, "x0": w.rect[0], "y0": w.rect[1], "x1": w.rect[2], "y1": w.rect[3], "line": w.line}))
            .collect();
        office_common::json::to_json(&words)
    })
}

/// JSON list of the matches of QUERY (at most LIMIT): objects with page,
/// text, context and rects.  CASE-SENSITIVE non-nil matches case.
#[defun]
fn search(doc: &Doc, query: String, case_sensitive: Value, limit: i64) -> Result<String> {
    let case_sensitive = case_sensitive.is_not_nil();
    with_ref(doc, |s| {
        let limit = usize::try_from(limit).map_err(|_| format!("limit {limit} must not be negative"))?;
        let hits: Vec<_> = s
            .search(&query, case_sensitive, limit)?
            .into_iter()
            .map(|h| json!({"page": h.page, "text": h.text, "context": h.context, "rects": h.rects}))
            .collect();
        office_common::json::to_json(&hits)
    })
}

/// JSON list of the outline entries in reading order: objects with level, title and page (null when not a page).
#[defun]
fn outline(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| {
        let entries: Vec<_> = s.outline().into_iter().map(|e| json!({"level": e.level, "title": e.title, "page": e.page})).collect();
        office_common::json::to_json(&entries)
    })
}

/// JSON description of DOC: page count, size and dpi of each page, outline, metadata.
#[defun]
fn info(doc: &Doc) -> Result<String> {
    with_ref(doc, |s| office_common::json::to_json(&s.to_json()))
}
