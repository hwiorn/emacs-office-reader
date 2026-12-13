//! Emacs dynamic module `office-reader-deck-dyn`: PPTX decks through the deckcraft engine.
//!
//! Every defun is `office-reader-deck-dyn-NAME`. A deck is a `user-ptr` returned by `open` or
//! `new`, one per buffer. Coordinates are pixels of the slide rendered WIDTH pixels wide. Engine
//! errors and panics signal `rust-error` with a message.

mod deck;
mod odp;
#[cfg(test)]
mod tests;
#[cfg(test)]
mod tests_async_save;
#[cfg(test)]
mod tests_upstream;
#[cfg(test)]
mod upstream;

use deck::{Deck, PointerAction, R, guard, mods_from_names};
use emacs::{Env, IntoLisp, Result, Value, defun};
use serde_json::Value as Json;

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-deck-dyn", separator = "-")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

fn lisp_err<T>(r: R<T>) -> Result<T> {
    r.map_err(emacs::Error::msg)
}

/// Run `f` on the deck with panics caught. The `defun` macro borrows the deck out of its
/// `user-ptr` `RefCell`, signalling an error on a re-entrant call.
fn with<T>(doc: &mut Deck, f: impl FnOnce(&mut Deck) -> R<T>) -> Result<T> {
    lisp_err(guard(|| f(doc)))
}

fn index(i: i64) -> Result<usize> {
    usize::try_from(i).map_err(|_| emacs::Error::msg(format!("negative index {i}")))
}

fn pixels(width: i64) -> Result<u32> {
    u32::try_from(width).ok().filter(|w| *w > 0).ok_or_else(|| emacs::Error::msg(format!("invalid width {width}")))
}

/// JSON as Lisp data, as `json-parse-string` gives it with plists and nil for null/false.
fn to_lisp<'e>(env: &'e Env, v: &Json) -> Result<Value<'e>> {
    if v.is_null() {
        return ().into_lisp(env);
    }
    let text = serde_json::to_string(v)?;
    let (object_type, plist, null_object, false_object) =
        (env.intern(":object-type")?, env.intern("plist")?, env.intern(":null-object")?, env.intern(":false-object")?);
    env.call("json-parse-string", (text, object_type, plist, null_object, (), false_object, ()))
}

fn rect<'e>(env: &'e Env, r: Option<[f64; 4]>) -> Result<Value<'e>> {
    match r {
        Some([a, b, c, d]) => env.list((a, b, c, d)),
        None => ().into_lisp(env),
    }
}

/// A Lisp number (integer or float) as `f64`.
fn num(env: &Env, v: Value<'_>) -> Result<f64> {
    env.call("float", (v,))?.into_rust()
}

/// Elements of a Lisp list or vector.
fn items<'e>(env: &'e Env, seq: Value<'e>) -> Result<Vec<Value<'e>>> {
    let mut cur = env.call("append", (seq, ()))?;
    let mut out = Vec::new();
    while cur.is_not_nil() {
        out.push(env.call("car", (cur,))?);
        cur = env.call("cdr", (cur,))?;
    }
    Ok(out)
}

/// Name of a symbol or string.
fn name_of(env: &Env, v: Value<'_>) -> Result<String> {
    env.call("format", ("%s", v))?.into_rust()
}

fn mods(env: &Env, list: Value<'_>) -> Result<deckcraft_engine::Mods> {
    let names = items(env, list)?.into_iter().map(|v| name_of(env, v)).collect::<Result<Vec<_>>>()?;
    Ok(mods_from_names(&names))
}

/// Open the presentation at PATH (PPTX); returns a deck object.
#[defun(user_ptr)]
fn open(path: String) -> Result<Deck> {
    lisp_err(guard(|| Deck::open(&path)))
}

/// A new presentation with one title slide; returns a deck object.
#[defun(user_ptr)]
fn new() -> Result<Deck> {
    lisp_err(guard(Deck::new_blank))
}

/// Write a copy of DOC to PATH as an OpenDocument presentation (.odp) built from the deck,
/// without LibreOffice.  Return the number of bytes written.  DOC keeps its path and its
/// modified state.
#[defun]
fn save_odp(doc: &mut Deck, path: String) -> Result<i64> {
    with(doc, |d| d.save_odp(&path).map(|n| n as i64))
}

/// Number of slides in DOC.
#[defun]
fn slide_count(doc: &mut Deck) -> Result<i64> {
    with(doc, |d| d.slide_count().map(|n| n as i64))
}

/// Slide size of DOC in points: (WIDTH . HEIGHT).
#[defun]
fn slide_size<'e>(env: &'e Env, doc: &mut Deck) -> Result<Value<'e>> {
    let (w, h) = with(doc, |d| d.slide_size())?;
    env.cons(w, h)
}

/// Sections of DOC: a vector of plists (:name NAME :slides [INDEX...]).
#[defun]
fn sections<'e>(env: &'e Env, doc: &mut Deck) -> Result<Value<'e>> {
    let v = with(doc, |d| d.sections())?;
    to_lisp(env, &v)
}

/// Speaker notes of slide I (0-based) as plain text.
#[defun]
fn notes(doc: &mut Deck, i: i64) -> Result<String> {
    let i = index(i)?;
    with(doc, |d| d.notes(i))
}

/// Replace the speaker notes of slide I with TEXT (one undo step).
#[defun]
fn set_notes(doc: &mut Deck, i: i64, text: String) -> Result<()> {
    let i = index(i)?;
    with(doc, |d| d.set_notes(i, &text))
}

/// Text of the shapes on slide I, one shape per line.
#[defun]
fn slide_text(doc: &mut Deck, i: i64) -> Result<String> {
    let i = index(i)?;
    with(doc, |d| d.slide_text(i))
}

/// Index of the current slide, the one pointer, key and hit-test calls act on.
#[defun]
fn current_slide(doc: &mut Deck) -> Result<i64> {
    with(doc, |d| d.current_slide().map(|i| i as i64))
}

/// Make slide I current.
#[defun]
fn goto_slide(doc: &mut Deck, i: i64) -> Result<()> {
    let i = index(i)?;
    with(doc, |d| d.goto_slide(i))
}

/// Render slides with editor look (placeholder prompts and outlines) when FLAG is non-nil.
#[defun]
fn set_edit_view(doc: &mut Deck, flag: Value<'_>) -> Result<()> {
    let on = flag.is_not_nil();
    with(doc, |d| {
        d.set_edit_view(on);
        Ok(())
    })
}

/// Slide I rendered WIDTH pixels wide, as a unibyte PNG string, turned ROTATION degrees
/// clockwise and with its colours inverted when INVERT is non-nil.
#[defun]
fn render_slide<'e>(doc: &mut Deck, i: i64, width: i64, rotation: i64, invert: Value<'e>) -> Result<Vec<u8>> {
    let (i, width) = (index(i)?, pixels(width)?);
    let invert = invert.is_not_nil();
    with(doc, |d| d.render_slide_as(i, width, rotation, invert))
}

/// Thumbnail of slide I, WIDTH pixels wide, as a unibyte PNG string, turned ROTATION
/// degrees clockwise and with its colours inverted when INVERT is non-nil.
#[defun]
fn thumbnail<'e>(doc: &mut Deck, i: i64, width: i64, rotation: i64, invert: Value<'e>) -> Result<Vec<u8>> {
    let (i, width) = (index(i)?, pixels(width)?);
    let invert = invert.is_not_nil();
    with(doc, |d| d.thumbnail_as(i, width, rotation, invert))
}

/// The slide masters of DOC: a vector of plists (:name NAME :layouts [NAME...]).
#[defun]
fn masters<'e>(env: &'e Env, doc: &mut Deck) -> Result<Value<'e>> {
    let v = with(doc, |d| d.masters())?;
    to_lisp(env, &v)
}

/// Layout LAYOUT (or the master itself when LAYOUT is nil) of master MASTER rendered WIDTH
/// pixels wide, as a unibyte PNG string, turned ROTATION degrees and inverted when INVERT.
#[defun]
fn render_layout<'e>(doc: &mut Deck, master: i64, layout: Option<i64>, width: i64, rotation: i64, invert: Value<'e>) -> Result<Vec<u8>> {
    let (master, width) = (index(master)?, pixels(width)?);
    let layout = layout.map(index).transpose()?;
    let invert = invert.is_not_nil();
    with(doc, |d| d.render_layout_as(master, layout, width, rotation, invert))
}

/// Milliseconds the last render-slide or thumbnail call of DOC took.
#[defun]
fn render_time(doc: &mut Deck) -> Result<f64> {
    with(doc, |d| Ok(d.last_render_ms()))
}

/// What pixel X, Y of the current slide rendered WIDTH wide hits: a plist such as
/// (:kind "shape" :id ID) or (:kind "resize" :id ID :handle 0..7), or nil.
#[defun]
fn hit_test<'e>(env: &'e Env, doc: &mut Deck, x: Value<'e>, y: Value<'e>, width: Value<'e>) -> Result<Value<'e>> {
    let (x, y, width) = (num(env, x)?, num(env, y)?, num(env, width)?);
    let hit = with(doc, |d| d.hit_test(x, y, width))?;
    to_lisp(env, &hit.unwrap_or(Json::Null))
}

/// Pixel box (X Y W H) of shape ID on the current slide rendered WIDTH wide, or nil.
#[defun]
fn shape_rect<'e>(env: &'e Env, doc: &mut Deck, id: i64, width: Value<'e>) -> Result<Value<'e>> {
    let width = num(env, width)?;
    let id = u32::try_from(id).map_err(|_| emacs::Error::msg(format!("invalid shape id {id}")))?;
    let r = with(doc, |d| d.shape_rect(id, width))?;
    rect(env, r)
}

/// Selection of DOC as a plist (:slide I :shapes [ID...] :text (:shape ID :caret [P C] ...) ...).
#[defun]
fn selection<'e>(env: &'e Env, doc: &mut Deck) -> Result<Value<'e>> {
    let v = with(doc, |d| d.selection())?;
    to_lisp(env, &v)
}

/// Select the shapes IDS (list or vector) on the current slide.
#[defun]
fn set_selection(env: &Env, doc: &mut Deck, ids: Value<'_>) -> Result<()> {
    let ids = items(env, ids)?
        .into_iter()
        .map(|v| {
            let n: i64 = v.into_rust()?;
            u32::try_from(n).map_err(|_| emacs::Error::msg(format!("invalid shape id {n}")))
        })
        .collect::<Result<Vec<_>>>()?;
    with(doc, |d| d.set_selection(&ids))
}

/// Mouse gesture step KIND (down, drag, up, move, double-click, triple-click, context-click) at
/// pixel X, Y of the current slide rendered WIDTH wide, with MODS (`event-modifiers` symbols).
/// Moves and resizes shapes or places the text caret; returns the engine result as a plist.
#[defun]
fn pointer<'e>(env: &'e Env, doc: &mut Deck, kind: Value<'e>, x: Value<'e>, y: Value<'e>, mods_list: Value<'e>, width: Value<'e>) -> Result<Value<'e>> {
    let (x, y, width) = (num(env, x)?, num(env, y)?, num(env, width)?);
    let action = lisp_err(PointerAction::parse(&name_of(env, kind)?))?;
    let m = mods(env, mods_list)?;
    let r = with(doc, |d| d.pointer(action, x, y, m, width))?;
    to_lisp(env, &r)
}

/// Key NAME (Enter, Escape, Backspace, Delete, Tab, ArrowLeft, Home, End, a character...) with
/// MODS: text editing keys while editing text, nudges and shortcuts otherwise.
#[defun]
fn key<'e>(env: &'e Env, doc: &mut Deck, name: String, mods_list: Value<'e>) -> Result<Value<'e>> {
    let m = mods(env, mods_list)?;
    let r = with(doc, |d| d.key(&name, m))?;
    to_lisp(env, &r)
}

/// Type TEXT into the text being edited, or replace the selected shape's text.
#[defun]
fn type_text<'e>(env: &'e Env, doc: &mut Deck, text: String) -> Result<Value<'e>> {
    let r = with(doc, |d| d.type_text(&text))?;
    to_lisp(env, &r)
}

/// Caret line (X1 Y1 X2 Y2) in pixels at render WIDTH while editing slide text, else nil.
#[defun]
fn caret_rect<'e>(env: &'e Env, doc: &mut Deck, width: Value<'e>) -> Result<Value<'e>> {
    let width = num(env, width)?;
    let r = with(doc, |d| d.caret_rect(width))?;
    rect(env, r)
}

/// Run engine command ID with PARAMS (a JSON string); returns the result as a JSON string.
#[defun]
fn execute(doc: &mut Deck, id: String, params: String) -> Result<String> {
    with(doc, |d| d.execute(&id, &params))
}

/// Run engine command ID with PARAMS (a JSON string) like `execute`, without dropping the UI
/// requests the last `execute` queued; for the host's own reads while it draws.
#[defun]
fn query(doc: &mut Deck, id: String, params: String) -> Result<String> {
    with(doc, |d| d.query(&id, &params))
}

/// Keep DOC's AutoRecover files in the folder DIR (created on the first save), so the
/// `file.recovery.*` commands work.
#[defun]
fn set_recovery_dir(doc: &mut Deck, dir: String) -> Result<()> {
    with(doc, |d| {
        d.set_recovery_dir(&dir);
        Ok(())
    })
}

/// The UI requests the last `execute` on DOC queued, as a JSON array string:
/// `{kind: "dialog", id, params}`, `pane`, `startShow`, `message`, `pickFile`, `media`.
/// The queue is emptied.
#[defun]
fn take_ui_requests(doc: &mut Deck) -> Result<String> {
    with(doc, |d| d.take_ui_requests())
}

/// Every engine command of DOC as a JSON string: [{id, label, menu, shortcut, params, enabled}].
#[defun]
fn commands(doc: &mut Deck) -> Result<String> {
    with(doc, |d| d.commands())
}

/// Undo one step; nil when there is nothing to undo.
#[defun]
fn undo(doc: &mut Deck) -> Result<bool> {
    with(doc, |d| d.undo())
}

/// Redo one step; nil when there is nothing to redo.
#[defun]
fn redo(doc: &mut Deck) -> Result<bool> {
    with(doc, |d| d.redo())
}

/// Non-nil when DOC differs from its last saved state.
#[defun]
fn modified_p(doc: &mut Deck) -> Result<bool> {
    with(doc, |d| d.modified_p())
}

office_common::job_defuns!();

/// Start saving DOC to PATH on a worker thread and return the job id; nil when the format needs
/// the engine's own save (use `office-reader-deck-dyn-save`).  DOC is snapshotted here, so
/// edits made while the job runs are not in the file and leave DOC modified.
#[defun]
fn save_async(doc: &mut Deck, path: String) -> Result<Option<i64>> {
    let snapshot = with(doc, |d| d.begin_save(&path))?;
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
fn save_commit(doc: &mut Deck, id: i64) -> Result<()> {
    let snapshot = office_common::job::take::<deck::SaveSnapshot>(id as u64).map_err(emacs::Error::msg)?;
    with(doc, |d| d.finish_save(snapshot))
}

/// Save DOC to PATH as PPTX.
#[defun]
fn save(doc: &mut Deck, path: String) -> Result<()> {
    with(doc, |d| d.save(&path))
}
