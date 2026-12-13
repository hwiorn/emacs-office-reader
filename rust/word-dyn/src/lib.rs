//! `office-reader-word-dyn-*`: the wordcraft engine as an Emacs dynamic module.
//!
//! A document is a user-ptr from `office-reader-word-dyn-open`. Pages are 0-based. A position
//! is the vector `[STORY PATH CHAR]`: STORY is nil for the body or the number of a header,
//! footer, note or text box story, PATH a vector of block indexes (four or more inside a table
//! cell), CHAR a character offset into that paragraph. Rectangles are `(PAGE X Y W H)` in page
//! points. Engine errors and panics signal `rust-error` with the engine's message.

pub mod word;

use std::cell::RefCell;
use std::path::Path as FsPath;

use emacs::{Env, IntoLisp, Result, Value, Vector, defun};
use office_common::{guard, with_mut, with_ref};
use serde_json::json;
use wordcraft_doc::StoryRef;

use crate::word::{CharPos, Direction, ObjectInfo, PageRect, Press, Unit, WordDoc};

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-word-dyn", defun_prefix = "office-reader-word-dyn", separator = "-")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

type Doc = RefCell<WordDoc>;

fn index(v: Value<'_>, what: &str) -> Result<usize> {
    let n: i64 = v.into_rust()?;
    usize::try_from(n).map_err(|_| emacs::Error::msg(format!("{what} must not be negative: {n}")))
}

/// A Lisp number (integer or float) as f32.
fn number(v: Value<'_>) -> Result<f32> {
    match v.into_rust::<f64>() {
        Ok(f) => Ok(f as f32),
        Err(_) => Ok(v.into_rust::<i64>()? as f32),
    }
}

fn symbol_name(env: &Env, v: Value<'_>) -> Result<String> {
    env.call("symbol-name", [v])?.into_rust()
}

fn pos_to_lisp<'e>(env: &'e Env, p: &CharPos) -> Result<Value<'e>> {
    let story = match p.story {
        StoryRef::Body => ().into_lisp(env)?,
        StoryRef::Part(n) => (n as i64).into_lisp(env)?,
    };
    let path: Vec<Value<'_>> = p.path.iter().map(|i| (*i as i64).into_lisp(env)).collect::<Result<_>>()?;
    let path = env.vector(&path[..])?;
    env.vector([story, path, (p.ch as i64).into_lisp(env)?])
}

fn plist<'e>(env: &'e Env, items: Vec<(&str, Value<'e>)>) -> Result<Value<'e>> {
    let mut flat = Vec::with_capacity(items.len() * 2);
    for (key, value) in items {
        flat.push(env.intern(&format!(":{key}"))?);
        flat.push(value);
    }
    env.call("list", &flat)
}

fn object_to_lisp<'e>(env: &'e Env, o: &ObjectInfo) -> Result<Value<'e>> {
    plist(
        env,
        vec![
            ("page", (o.page as i64).into_lisp(env)?),
            ("x", (o.x as f64).into_lisp(env)?),
            ("y", (o.y as f64).into_lisp(env)?),
            ("w", (o.w as f64).into_lisp(env)?),
            ("h", (o.h as f64).into_lisp(env)?),
            ("kind", o.kind.into_lisp(env)?),
            ("pos", pos_to_lisp(env, &o.pos)?),
            ("floating", o.floating.into_lisp(env)?),
        ],
    )
}

fn pos_from_lisp(v: Value<'_>) -> Result<CharPos> {
    let parts: Vector<'_> = v.into_rust()?;
    if parts.len() != 3 {
        return Err(emacs::Error::msg("a position is [STORY PATH CHAR]"));
    }
    let story_v: Value<'_> = parts.get(0)?;
    let story = if story_v.is_not_nil() {
        let n: i64 = story_v.into_rust()?;
        StoryRef::Part(u32::try_from(n).map_err(|_| emacs::Error::msg(format!("bad story number {n}")))?)
    } else {
        StoryRef::Body
    };
    let path_v: Vector<'_> = parts.get(1)?;
    let path = (0..path_v.len())
        .map(|i| {
            let n: i64 = path_v.get(i)?;
            u32::try_from(n).map_err(|_| emacs::Error::msg(format!("bad path index {n}")))
        })
        .collect::<Result<Vec<u32>>>()?;
    let ch = index(parts.get(2)?, "CHAR")?;
    Ok(CharPos { story, path, ch })
}

fn rect_to_lisp<'e>(env: &'e Env, r: &PageRect) -> Result<Value<'e>> {
    env.list((r.page as i64, r.x as f64, r.y as f64, r.w as f64, r.h as f64))
}

/// Open the DOCX (or other wordcraft-readable) file PATH and return its document.
#[defun(user_ptr)]
fn open(path: String) -> Result<Doc> {
    guard(|| WordDoc::open(FsPath::new(&path))).map(RefCell::new)
}

/// Number of pages of DOC.
#[defun]
fn page_count(doc: &Doc) -> Result<i64> {
    with_mut(doc, |d| Ok(d.page_count() as i64))
}

/// Size of PAGE of DOC as (WIDTH . HEIGHT) in points.
#[defun]
fn page_size<'e>(env: &'e Env, doc: &Doc, page: Value<'e>) -> Result<Value<'e>> {
    let page = index(page, "PAGE")?;
    let (w, h) = with_mut(doc, |d| d.page_size(page))?;
    env.cons(w as f64, h as f64)
}

/// PAGE of DOC as PNG bytes (a unibyte string) WIDTH pixels wide.
#[defun]
fn render_page<'e>(env: &'e Env, doc: &Doc, page: Value<'e>, width: Value<'e>) -> Result<Value<'e>> {
    let page = index(page, "PAGE")?;
    let width = u32::try_from(index(width, "WIDTH")?).map_err(|_| emacs::Error::msg("WIDTH too large"))?;
    with_mut(doc, |d| d.render_page(page, width, false))?.into_lisp(env)
}

/// PAGE of DOC as PNG bytes WIDTH pixels wide before turning it clockwise by ROTATION degrees
/// (a multiple of 90), drawn on a dark page (lightness inverted, hues and pictures kept) when
/// INVERT is non-nil.
#[defun]
fn render_page_view<'e>(
    env: &'e Env,
    doc: &Doc,
    page: Value<'e>,
    width: Value<'e>,
    rotation: i64,
    invert: Value<'e>,
) -> Result<Value<'e>> {
    let page = index(page, "PAGE")?;
    let width = u32::try_from(index(width, "WIDTH")?).map_err(|_| emacs::Error::msg("WIDTH too large"))?;
    let dark = invert.is_not_nil();
    with_mut(doc, |d| office_common::image::transform_png(d.render_page(page, width, dark)?, rotation, false))?
        .into_lisp(env)
}

/// The body text of DOC, a line per paragraph.
#[defun]
fn text(doc: &Doc) -> Result<String> {
    with_ref(doc, |d| Ok(d.text()))
}

/// Headings of DOC as a list of (LEVEL TITLE POSITION PAGE); LEVEL 1 is Heading 1.
#[defun]
fn outline<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    let headings = with_mut(doc, |d| Ok(d.outline()))?;
    let items = headings
        .iter()
        .map(|h| env.list((h.level as i64, h.title.as_str(), pos_to_lisp(env, &h.pos)?, h.page as i64)))
        .collect::<Result<Vec<_>>>()?;
    env.list(&items[..])
}

/// The position under pixel X, Y of PAGE of DOC rendered WIDTH pixels wide, or nil.
#[defun]
fn hit<'e>(env: &'e Env, doc: &Doc, page: Value<'e>, x: Value<'e>, y: Value<'e>, width: Value<'e>) -> Result<Value<'e>> {
    let page = index(page, "PAGE")?;
    let (x, y) = (number(x)?, number(y)?);
    let width = u32::try_from(index(width, "WIDTH")?).map_err(|_| emacs::Error::msg("WIDTH too large"))?;
    match with_mut(doc, |d| d.hit(page, x, y, width))? {
        Some(p) => pos_to_lisp(env, &p),
        None => ().into_lisp(env),
    }
}

/// The caret bar at POSITION of DOC as (PAGE X Y W H) in points, or nil when not laid out.
#[defun]
fn caret_rect<'e>(env: &'e Env, doc: &Doc, pos: Value<'e>) -> Result<Value<'e>> {
    let pos = pos_from_lisp(pos)?;
    match with_mut(doc, |d| d.caret_rect(&pos))? {
        Some(r) => rect_to_lisp(env, &r),
        None => ().into_lisp(env),
    }
}

/// The picture, shape or text box a press at (X Y) of PAGE grabs in DOC, as a plist (`:page :x :y
/// :w :h :kind :pos :floating`, the frame in page points), or nil.
#[defun]
fn object_at<'e>(env: &'e Env, doc: &Doc, page: Value<'e>, x: f64, y: f64) -> Result<Value<'e>> {
    let page = index(page, "PAGE")?;
    match with_mut(doc, |d| d.object_at(page, x as f32, y as f32))? {
        Some(o) => object_to_lisp(env, &o),
        None => ().into_lisp(env),
    }
}

/// The selected picture, shape or text box of DOC as for `object-at`, or nil.
#[defun]
fn selected_object<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    match with_mut(doc, |d| d.selected_object())? {
        Some(o) => object_to_lisp(env, &o),
        None => ().into_lisp(env),
    }
}

/// What a press at (X Y) of PAGE takes hold of in DOC, REACH points either side of a table border:
/// a plist `(:type "object" :detail KIND :object PLIST)`, `(:type "border" :detail
/// "column"|"row"|"corner")` or `(:type "spot" :detail "row"|"column"|"cell"|"handle"|...)`; nil
/// for plain text.
#[defun]
fn press_target<'e>(env: &'e Env, doc: &Doc, page: Value<'e>, x: f64, y: f64, reach: f64) -> Result<Value<'e>> {
    let page = index(page, "PAGE")?;
    let Some(Press { kind, detail, object }) = with_mut(doc, |d| d.press_target(page, x as f32, y as f32, reach as f32))? else {
        return ().into_lisp(env);
    };
    let mut items = vec![("type", kind.into_lisp(env)?), ("detail", detail.into_lisp(env)?)];
    if let Some(o) = object {
        items.push(("object", object_to_lisp(env, &o)?));
    }
    plist(env, items)
}

/// The hyperlinks of DOC's body as a list of (START END URL), the positions as in `selection`.
#[defun]
fn links<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    let spans = with_ref(doc, |d| Ok(d.links()))?;
    let items = spans
        .iter()
        .map(|l| env.list((pos_to_lisp(env, &l.start)?, pos_to_lisp(env, &l.end)?, l.url.as_str())))
        .collect::<Result<Vec<_>>>()?;
    env.call("list", &items)
}

/// A number that changes whenever DOC's text, formatting or selection may have: panes compare it
/// to know when to refresh.
#[defun]
fn revision(doc: &Doc) -> Result<i64> {
    with_ref(doc, |d| Ok(d.revision() as i64))
}

/// A number that changes whenever a command that may have changed DOC's content ran; moving the
/// caret, selecting and view commands leave it.
#[defun]
fn content_revision(doc: &Doc) -> Result<i64> {
    with_ref(doc, |d| Ok(d.content_revision() as i64))
}

/// TEXT laid out as an input method's composition at the caret of DOC, as a JSON object with
/// `page`, `x` and `baseline` (page points), `size`, `family`, `weight`, `italic` and `advances`
/// (points from the composition's start to the left of each character and past the last); nil
/// when there is nothing to draw (empty TEXT, an equation, turned text).
#[defun]
fn preedit(doc: &Doc, text: String) -> Result<Option<String>> {
    Ok(with_mut(doc, |d| d.preedit(&text))?.map(|p| {
        json!({"page": p.page, "x": p.x, "baseline": p.baseline, "size": p.size, "family": p.family,
               "weight": p.weight, "italic": p.italic, "advances": p.advances})
        .to_string()
    }))
}

/// What a selection from A to B shades in DOC: a list of (PAGE X Y W H) in points.
#[defun]
fn selection_rects<'e>(env: &'e Env, doc: &Doc, a: Value<'e>, b: Value<'e>) -> Result<Value<'e>> {
    let (a, b) = (pos_from_lisp(a)?, pos_from_lisp(b)?);
    let rects = with_mut(doc, |d| d.selection_rects(&a, &b))?;
    let items = rects.iter().map(|r| rect_to_lisp(env, r)).collect::<Result<Vec<_>>>()?;
    env.list(&items[..])
}

/// Select from ANCHOR to FOCUS in DOC (a caret when equal). Ends the typing undo step.
#[defun]
fn set_selection<'e>(env: &'e Env, doc: &Doc, anchor: Value<'e>, focus: Value<'e>) -> Result<Value<'e>> {
    let (anchor, focus) = (pos_from_lisp(anchor)?, pos_from_lisp(focus)?);
    with_mut(doc, |d| d.set_selection(&anchor, &focus))?;
    ().into_lisp(env)
}

/// The selection of DOC as (ANCHOR . FOCUS); FOCUS is the caret.
#[defun]
fn selection<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    let (a, f) = with_ref(doc, |d| d.selection())?;
    env.cons(pos_to_lisp(env, &a)?, pos_to_lisp(env, &f)?)
}

/// Move the caret of DOC towards DIRECTION (left, right, up, down) by UNIT (char, word, line,
/// paragraph, page, document) on the engine's layout; with EXTEND move only the focus.
/// Line up/down keep the goal x and cross table cells and columns. Return the new caret.
#[defun]
fn move_caret<'e>(env: &'e Env, doc: &Doc, direction: Value<'e>, unit: Value<'e>, extend: Value<'e>) -> Result<Value<'e>> {
    let dir = Direction::parse(&symbol_name(env, direction)?).map_err(emacs::Error::msg)?;
    let unit = Unit::parse(&symbol_name(env, unit)?).map_err(emacs::Error::msg)?;
    let extend = extend.is_not_nil();
    let p = with_mut(doc, |d| d.move_caret(dir, unit, extend))?;
    pos_to_lisp(env, &p)
}

/// Run engine command ID on DOC with PARAMS (a JSON string, or nil for {}). Return the result
/// as a JSON string. Positions in both are {"story", "path", "off"} with OFF in characters.
#[defun]
fn execute(doc: &Doc, id: String, params: Option<String>) -> Result<String> {
    with_mut(doc, |d| {
        let params = serde_json::Value::Object(office_common::json::parse_params(params.as_deref().unwrap_or(""))?);
        d.execute(&id, &params).map(|v| v.to_string())
    })
}

/// The UI requests commands on DOC queued since the last call, as a JSON array string; the
/// queue is emptied.
#[defun]
fn take_ui_requests(doc: &Doc) -> Result<String> {
    with_mut(doc, |d| Ok(serde_json::Value::Array(d.take_ui_requests()).to_string()))
}

/// Type TEXT at the caret of DOC (replacing the selection); return the new caret.
#[defun]
fn insert_text<'e>(env: &'e Env, doc: &Doc, text: String) -> Result<Value<'e>> {
    let p = with_mut(doc, |d| d.insert_text(&text))?;
    pos_to_lisp(env, &p)
}

/// Every engine command as a JSON array of {id, label, location, shortcut, params, mutates}.
#[defun]
fn commands() -> Result<String> {
    guard(|| Ok(word::registry().describe().to_string()))
}

/// The engine command bound to KEY (a portable shortcut such as "Mod+B"), or nil.
#[defun]
fn by_shortcut(key: String) -> Result<Option<String>> {
    guard(|| Ok(word::registry().by_shortcut(&key).map(|c| c.id.to_string())))
}

/// Undo the newest step of DOC; nil when there is none.
#[defun]
fn undo(doc: &Doc) -> Result<bool> {
    with_mut(doc, WordDoc::undo)
}

/// Redo the newest undone step of DOC; nil when there is none.
#[defun]
fn redo(doc: &Doc) -> Result<bool> {
    with_mut(doc, WordDoc::redo)
}

/// Undo step labels of DOC, newest first.
#[defun]
fn undo_history<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    let labels = with_ref(doc, |d| Ok(d.undo_history()))?;
    let items = labels.iter().map(|l| l.as_str().into_lisp(env)).collect::<Result<Vec<_>>>()?;
    env.list(&items[..])
}

/// End the typing undo step of DOC: text typed next is a step of its own.
#[defun]
fn undo_boundary(doc: &Doc) -> Result<()> {
    with_mut(doc, |d| {
        d.undo_boundary();
        Ok(())
    })
}

/// Pages (0-based) of DOC whose drawing changed since it was opened or this was last called.
#[defun]
fn changed_pages<'e>(env: &'e Env, doc: &Doc) -> Result<Value<'e>> {
    let pages = with_mut(doc, |d| Ok(d.changed_pages()))?;
    let items = pages.iter().map(|p| (*p as i64).into_lisp(env)).collect::<Result<Vec<_>>>()?;
    env.list(&items[..])
}

/// Non-nil when DOC differs from the file it was opened from or last saved to.
#[defun]
fn modified_p(doc: &Doc) -> Result<bool> {
    with_ref(doc, |d| Ok(d.modified()))
}

office_common::job_defuns!();

/// Start saving DOC to PATH on a worker thread and return the job id; nil when the format needs
/// the engine's own save (use `office-reader-word-dyn-save`).  The document is snapshotted
/// here, so edits made while the job runs are not in the file and leave DOC modified.
#[defun]
fn save_async(doc: &Doc, path: String) -> Result<Option<i64>> {
    let snapshot = with_mut(doc, |d| d.begin_save(FsPath::new(&path)))?;
    Ok(snapshot.map(|snapshot| {
        office_common::job::spawn(move |ctx| {
            snapshot.write(ctx)?;
            Ok(snapshot)
        }) as i64
    }))
}

/// Collect the finished job ID of `save-async` and mark DOC saved at its snapshot.  Signals the
/// job's error when it failed or was cancelled.
#[defun]
fn save_commit(doc: &Doc, id: i64) -> Result<()> {
    let snapshot = office_common::job::take::<word::SaveSnapshot>(id as u64).map_err(emacs::Error::msg)?;
    with_mut(doc, |d| {
        d.finish_save(snapshot);
        Ok(())
    })
}

/// Save DOC to PATH (`.docx` writes Word) and make PATH its file.
#[defun]
fn save(doc: &Doc, path: String) -> Result<()> {
    with_mut(doc, |d| d.save(FsPath::new(&path)))
}
