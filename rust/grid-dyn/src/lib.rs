//! Emacs dynamic module for XLSX/CSV spreadsheets, backed by the gridcraft engine.
//!
//! Every defun is `office-reader-grid-dyn-*`. A document is a `user-ptr` from `open` or `new`.
//! Errors signal `rust-error` with a message; a panic inside the engine is caught and signalled
//! as `rust-error` too, never unwinding into Emacs. Rows and columns are zero-based; cell and
//! range references in strings are A1 style. Module functions have no `&optional`: every
//! argument is passed, and nil stands for the documented default.

pub mod doc;
pub mod ods;
mod lisp;
mod svg;

use std::cell::RefCell;
use std::panic::{AssertUnwindSafe, catch_unwind};

use emacs::{Env, IntoLisp, Result, Value, defun};
use serde_json::Value as Json;

use crate::doc::{GridDoc, SaveFormat};

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-grid-dyn")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

fn panic_message(payload: &(dyn std::any::Any + Send)) -> String {
    payload
        .downcast_ref::<&str>()
        .map(|s| s.to_string())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "unknown panic".into())
}

/// Runs `f`, turning an adapter error or a panic into a `rust-error` signal.
fn guard<T>(f: impl FnOnce() -> std::result::Result<T, String>) -> Result<T> {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(v)) => Ok(v),
        Ok(Err(msg)) => Err(emacs::Error::msg(msg)),
        Err(payload) => Err(emacs::Error::msg(format!(
            "office-reader-grid-dyn: internal panic: {}",
            panic_message(&*payload)
        ))),
    }
}

/// [`guard`] over a document the defun macro has already borrowed from its `user-ptr`.
fn with_doc<T>(
    doc: &mut GridDoc,
    f: impl FnOnce(&mut GridDoc) -> std::result::Result<T, String>,
) -> Result<T> {
    guard(|| f(doc))
}

fn to_u32(n: i64, what: &str) -> Result<u32> {
    u32::try_from(n).map_err(|_| emacs::Error::msg(format!("{what} out of range: {n}")))
}

fn to_usize(n: i64, what: &str) -> Result<usize> {
    usize::try_from(n).map_err(|_| emacs::Error::msg(format!("{what} out of range: {n}")))
}

fn json_string(v: &Json) -> String {
    serde_json::to_string(v).unwrap_or_else(|_| "null".into())
}

/// A string or symbol argument as a string; nil is `None`.
fn name_arg(v: Value<'_>) -> Result<Option<String>> {
    if v.is_not_nil() {
        v.env.call("format", ("%s", v))?.into_rust().map(Some)
    } else {
        Ok(None)
    }
}

/// Open the spreadsheet at PATH (xlsx, csv and the other formats gridcraft reads).
/// Return a document handle.
#[defun(user_ptr)]
fn open(path: String) -> Result<GridDoc> {
    guard(|| GridDoc::open(&path))
}

/// Return a handle on a new, empty workbook.
#[defun(user_ptr)]
fn new() -> Result<GridDoc> {
    guard(|| Ok(GridDoc::new_workbook()))
}

/// Return the sheets of DOC as a list of [NAME VISIBILITY ACTIVE-P TAB-COLOR].
/// TAB-COLOR is "#RRGGBB" or nil.
/// VISIBILITY is `visible', `hidden' or `very-hidden'.
#[defun]
fn sheets<'e>(env: &'e Env, doc: &mut GridDoc) -> Result<Value<'e>> {
    let s = with_doc(doc, |d| d.sheets())?;
    lisp::sheets(env, &s)
}

/// Make sheet number SHEET (zero-based) active in DOC.
#[defun]
fn set_active_sheet(doc: &mut GridDoc, sheet: i64) -> Result<()> {
    let sheet = to_usize(sheet, "sheet")?;
    with_doc(doc, |d| d.set_active_sheet(sheet))
}

/// Return the used range of SHEET in DOC as [ROW0 COL0 ROW1 COL1] (inclusive), or nil.
#[defun]
fn dims<'e>(env: &'e Env, doc: &mut GridDoc, sheet: i64) -> Result<Value<'e>> {
    let sheet = to_usize(sheet, "sheet")?;
    match with_doc(doc, |d| d.dims(sheet))? {
        Some(r) => lisp::vector(
            env,
            &[
                r[0].into_lisp(env)?,
                r[1].into_lisp(env)?,
                r[2].into_lisp(env)?,
                r[3].into_lisp(env)?,
            ],
        ),
        None => ().into_lisp(env),
    }
}

/// Return what the grid draws for NROWS x NCOLS cells of SHEET from ROW0, COL0.
///
/// The value is [ROW0 COL0 NROWS NCOLS CELLS STYLES MERGES COL-WIDTHS ROW-HEIGHTS FROZEN
/// HIDDEN-ROWS HIDDEN-COLS GRIDLINES]:
///   CELLS        vector of NROWS rows, each a vector of NCOLS entries: nil for an empty cell
///                with the default look, else [DISPLAY INPUT STYLE FLAGS] plus, when a
///                conditional format draws a data bar or icon, BAR (FRACTION COLOR GRADIENT) and
///                ICON (SET . INDEX), either nil.  DISPLAY is the
///                shown text, INPUT the formula bar text, STYLE an index into STYLES, FLAGS
///                bits 1 comment, 2 hyperlink, 4 filter button, 8 formula, 16 number.
///   STYLES       vector of [BOLD ITALIC UNDERLINE STRIKE FONT-COLOR FILL-COLOR HALIGN VALIGN
///                WRAP NUMFMT BORDERS FONT-NAME FONT-SIZE INDENT ROTATION]; index 0 is the
///                default style.  Colours are "#RRGGBB" or nil (automatic); HALIGN has
///                General resolved for the value; BORDERS is [LEFT RIGHT TOP BOTTOM], each
///                nil or (STYLE . COLOR).
///   MERGES       list of [ROW0 COL0 ROW1 COL1] merged ranges intersecting the viewport.
///   COL-WIDTHS   vector of pixel widths (0 when hidden); ROW-HEIGHTS likewise.
///   FROZEN       (ROWS . COLS) or nil.
///   HIDDEN-ROWS, HIDDEN-COLS  lists of hidden indices inside the viewport.
///   GRIDLINES    non-nil when the sheet shows gridlines.
#[defun]
fn viewport<'e>(
    env: &'e Env,
    doc: &mut GridDoc,
    sheet: i64,
    row0: i64,
    col0: i64,
    nrows: i64,
    ncols: i64,
) -> Result<Value<'e>> {
    let (sheet, row0, col0, nrows, ncols) = (
        to_usize(sheet, "sheet")?,
        to_u32(row0, "row0")?,
        to_u32(col0, "col0")?,
        to_u32(nrows, "nrows")?,
        to_u32(ncols, "ncols")?,
    );
    let v = with_doc(doc, |d| d.viewport(sheet, row0, col0, nrows, ncols))?;
    lisp::viewport(env, &v)
}

/// Return engine `cell.get' for CELL (A1) as a JSON string; SHEET nil means the active one.
#[defun]
fn cell_get(doc: &mut GridDoc, cell: String, sheet: Option<i64>) -> Result<String> {
    let sheet = match sheet {
        Some(s) => Some(to_usize(s, "sheet")?),
        None => None,
    };
    with_doc(doc, |d| {
        let sheet = match sheet {
            Some(s) => s,
            None => d.selection()?.sheet,
        };
        d.cell_get(sheet, &cell).map(|v| json_string(&v))
    })
}

/// Run engine command ID with PARAMS (a JSON object string, or nil for none) on DOC.
/// Return the command's result as a JSON string.
#[defun]
fn execute(doc: &mut GridDoc, id: String, params: Option<String>) -> Result<String> {
    let params: Json = match params.as_deref().map(str::trim) {
        None | Some("") => Json::Object(serde_json::Map::new()),
        Some(text) => serde_json::from_str(text)
            .map_err(|e| emacs::Error::msg(format!("params for {id} are not JSON: {e}")))?,
    };
    with_doc(doc, |d| d.execute_ui(&id, params).map(|v| json_string(&v)))
}

/// Return the UI requests the last `execute` of DOC queued as a JSON array string:
/// `{kind: "dialog", id, params}`, `message`, `editCell`, `insertName` or `openUrl`.
/// The queue is emptied.
#[defun]
fn take_ui_requests(doc: &mut GridDoc) -> Result<String> {
    with_doc(doc, |d| Ok(json_string(&d.take_ui_requests())))
}

/// Return the engine command catalog as a JSON array string.
/// With DOC, enabled states follow that document; without, a new workbook's.
#[defun]
fn commands(doc: Value<'_>) -> Result<String> {
    if doc.is_not_nil() {
        let doc: &RefCell<GridDoc> = doc.into_rust()?;
        let d = doc
            .try_borrow()
            .map_err(|_| emacs::Error::msg("office-reader-grid-dyn: document is busy"))?;
        guard(|| Ok(json_string(&d.commands())))
    } else {
        guard(|| Ok(json_string(&GridDoc::new_workbook().commands())))
    }
}

/// Undo STEPS (nil means 1) engine steps in DOC.  Return the result as a JSON string.
#[defun]
fn undo(doc: &mut GridDoc, steps: Option<i64>) -> Result<String> {
    let steps = to_u32(steps.unwrap_or(1), "steps")?;
    with_doc(doc, |d| d.undo(steps).map(|v| json_string(&v)))
}

/// Redo STEPS (nil means 1) engine steps in DOC.  Return the result as a JSON string.
#[defun]
fn redo(doc: &mut GridDoc, steps: Option<i64>) -> Result<String> {
    let steps = to_u32(steps.unwrap_or(1), "steps")?;
    with_doc(doc, |d| d.redo(steps).map(|v| json_string(&v)))
}

/// Return (UNDO-LABELS . REDO-LABELS) for DOC, most recent first.
#[defun]
fn undo_history<'e>(env: &'e Env, doc: &mut GridDoc) -> Result<Value<'e>> {
    let (undo, redo) = with_doc(doc, |d| d.history())?;
    env.cons(lisp::strings(env, &undo)?, lisp::strings(env, &redo)?)
}

/// Return the selection of DOC as [SHEET ACTIVE RANGES]: ACTIVE is the active cell, RANGES a
/// list of A1 ranges.
#[defun]
fn selection<'e>(env: &'e Env, doc: &mut GridDoc) -> Result<Value<'e>> {
    let s = with_doc(doc, |d| d.selection())?;
    lisp::vector(
        env,
        &[
            (s.sheet as i64).into_lisp(env)?,
            s.active.into_lisp(env)?,
            lisp::strings(env, &s.ranges)?,
        ],
    )
}

/// Select RANGES ("A1:B2,D4") on the active sheet of DOC; ACTIVE (or nil) is the active cell.
#[defun]
fn set_selection(doc: &mut GridDoc, ranges: String, active: Option<String>) -> Result<()> {
    with_doc(doc, |d| d.set_selection(&ranges, active.as_deref()))
}

/// Return the charts of SHEET in DOC as a list of [ID KIND TITLE ROW COL DX DY X Y WIDTH
/// HEIGHT]: anchor cell, offset in it, top-left from the sheet origin and size, in pixels.
#[defun]
fn charts<'e>(env: &'e Env, doc: &mut GridDoc, sheet: i64) -> Result<Value<'e>> {
    let sheet = to_usize(sheet, "sheet")?;
    let c = with_doc(doc, |d| d.charts(sheet))?;
    lisp::charts(env, &c)
}

/// Return the floating objects of SHEET in DOC as a JSON array string of `{kind, subKind, id,
/// name, row, col, dx, dy, x, y, width, height, endRow, endCol}`; KIND is `chart`, `image`,
/// `shape`, `equation`, `slicer` or `control`, ROW/COL the anchor cell and ENDROW/ENDCOL the
/// last cell the object covers.
#[defun]
fn objects(doc: &mut GridDoc, sheet: i64) -> Result<String> {
    let sheet = to_usize(sheet, "sheet")?;
    with_doc(doc, |d| d.objects(sheet).map(|v| json_string(&v)))
}

/// Return chart INDEX of SHEET in DOC as an SVG document string, with its text.
#[defun]
fn chart_svg(doc: &mut GridDoc, sheet: i64, index: i64) -> Result<String> {
    let (sheet, index) = (to_usize(sheet, "sheet")?, to_usize(index, "index")?);
    with_doc(doc, |d| d.chart_svg(sheet, index))
}

/// Return the sparklines of SHEET in DOC as a JSON array string of `{row, col, kind, color,
/// markers, source, values}`.
#[defun]
fn sparklines(doc: &mut GridDoc, sheet: i64) -> Result<String> {
    let sheet = to_usize(sheet, "sheet")?;
    with_doc(doc, |d| d.sparklines(sheet).map(|v| json_string(&v)))
}

/// Return the comments of SHEET in DOC as a JSON array string of `{row, col, cell, author,
/// text, resolved, threaded, replies}`.
#[defun]
fn comments(doc: &mut GridDoc, sheet: i64) -> Result<String> {
    let sheet = to_usize(sheet, "sheet")?;
    with_doc(doc, |d| d.comments(sheet).map(|v| json_string(&v)))
}

/// Return the row and column outline of SHEET in DOC as a JSON string
/// `{rows, cols, show}`; see `GridDoc::outline`.
#[defun]
fn outline(doc: &mut GridDoc, sheet: i64) -> Result<String> {
    let sheet = to_usize(sheet, "sheet")?;
    with_doc(doc, |d| d.outline(sheet).map(|v| json_string(&v)))
}

/// Return the AutoFilter checklist of zero-based column COL of SHEET in DOC as a JSON array
/// string of `{label, value, identity, checked}`.
#[defun]
fn filter_choices(doc: &mut GridDoc, sheet: i64, col: i64) -> Result<String> {
    let (sheet, col) = (to_usize(sheet, "sheet")?, to_u32(col, "col")?);
    with_doc(doc, |d| d.filter_choices(sheet, col).map(|v| json_string(&v)))
}

/// Return the `data.filterBy` params, as a JSON string, that apply CHOICES (a JSON array
/// string from `filter-choices` with `checked` edited) to zero-based column COL of SHEET.
#[defun]
fn filter_params(doc: &mut GridDoc, sheet: i64, col: i64, choices: String) -> Result<String> {
    let (sheet, col) = (to_usize(sheet, "sheet")?, to_u32(col, "col")?);
    let choices: Json = serde_json::from_str(&choices)
        .map_err(|e| emacs::Error::msg(format!("filter choices are not JSON: {e}")))?;
    with_doc(doc, |d| d.filter_params(sheet, col, &choices).map(|v| json_string(&v)))
}

/// Return chart INDEX of SHEET in DOC in detail as a JSON string: kind, title, legend,
/// axis titles, source range and each series' name, categories, values and colour.
#[defun]
fn chart_detail(doc: &mut GridDoc, sheet: i64, index: i64) -> Result<String> {
    let (sheet, index) = (to_usize(sheet, "sheet")?, to_usize(index, "index")?);
    with_doc(doc, |d| d.chart_detail(sheet, index).map(|v| json_string(&v)))
}

/// Save DOC to PATH as FORMAT (`xlsx' or `csv'; nil goes by PATH's extension).
/// Return the result as a JSON string.  DOC is unmodified afterwards.
#[defun]
fn save(doc: &mut GridDoc, path: String, format: Value<'_>) -> Result<String> {
    let format = match name_arg(format)? {
        Some(f) => Some(SaveFormat::parse(&f).map_err(emacs::Error::msg)?),
        None => None,
    };
    with_doc(doc, |d| d.save(&path, format).map(|v| json_string(&v)))
}

office_common::job_defuns!();

/// Start saving DOC to PATH on a worker thread and return the job id; nil when the save needs the
/// engine's own (use `office-reader-grid-dyn-save`).  FORMAT is as for `save`.  DOC is
/// snapshotted here, so edits made while the job runs are not in the file and leave DOC modified.
#[defun]
fn save_async(doc: &mut GridDoc, path: String, format: Value<'_>) -> Result<Option<i64>> {
    let format = match name_arg(format)? {
        Some(f) => Some(SaveFormat::parse(&f).map_err(emacs::Error::msg)?),
        None => None,
    };
    let snapshot = with_doc(doc, |d| d.begin_save(&path, format))?;
    Ok(snapshot.map(spawn_save))
}

/// Start writing a copy of DOC to PATH as an XLSX file on a worker thread and return the job id.
/// DOC keeps its path and its modified state, so there is nothing to commit:
/// `office-reader-grid-dyn-job-forget` the id once the job is done.
#[defun]
fn save_copy_async(doc: &mut GridDoc, path: String) -> Result<i64> {
    let snapshot = with_doc(doc, |d| d.begin_copy(&path))?;
    Ok(spawn_save(snapshot))
}

/// Start writing a copy of DOC to PATH as an OpenDocument spreadsheet on a worker thread and
/// return the job id.  DOC keeps its path and its modified state, so there is nothing to commit:
/// `office-reader-grid-dyn-job-forget` the id once the job is done.
#[defun]
fn save_ods_async(doc: &mut GridDoc, path: String) -> Result<i64> {
    let snapshot = with_doc(doc, |d| d.begin_save_ods(&path))?;
    Ok(spawn_save(snapshot))
}

fn spawn_save(snapshot: doc::SaveSnapshot) -> i64 {
    office_common::job::spawn(move |ctx| {
        snapshot.write(ctx)?;
        Ok(snapshot)
    }) as i64
}

/// Collect the finished job ID of `save-async` and mark DOC saved at its snapshot.  Signals the
/// job's error when it failed or was cancelled.
#[defun]
fn save_commit(doc: &mut GridDoc, id: i64) -> Result<()> {
    let snapshot = office_common::job::take::<doc::SaveSnapshot>(id as u64).map_err(emacs::Error::msg)?;
    with_doc(doc, |d| d.finish_save(snapshot))
}

/// Write a copy of DOC to PATH as an OpenDocument spreadsheet (.ods) built from the workbook,
/// without LibreOffice.  Return the result as a JSON string.  DOC keeps its path and its
/// modified state.
#[defun]
fn save_ods(doc: &mut GridDoc, path: String) -> Result<String> {
    with_doc(doc, |d| d.save_ods(&path).map(|v| json_string(&v)))
}

/// Return non-nil when DOC differs from what was last opened or saved.
#[defun]
fn modified_p(doc: &mut GridDoc) -> Result<bool> {
    with_doc(doc, |d| Ok(d.modified()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn panics_become_errors() {
        let r: Result<()> = guard(|| panic!("boom"));
        let msg = r.expect_err("a panic is an error").to_string();
        assert!(msg.contains("internal panic: boom"), "{msg}");
    }

    #[test]
    fn adapter_errors_keep_their_message() {
        let r: Result<()> = guard(|| Err("no sheet 3".into()));
        assert_eq!(r.expect_err("error").to_string(), "no sheet 3");
    }
}
