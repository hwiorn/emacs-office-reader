//! Pure-Rust adapter over one gridcraft [`Session`] holding one workbook: everything the Emacs
//! grid needs, independent of the Emacs module API so it can be tested with `cargo test`.

use std::collections::HashMap;
use std::sync::Arc;

use office_common::job::JobCtx;

use gridcraft_engine::cf::CfCache;
use gridcraft_engine::core::{CellRef, RangeRef, Value};
use gridcraft_engine::io::FileKind;
use gridcraft_engine::model::{
    Anchor, ShapeKind, SparklineKind, BorderLine, BorderStyle, Color, HAlign, PatternType, Sheet, Style, StyleId, Underline, VAlign,
    Visibility, Workbook,
};
use gridcraft_engine::{DocState, Session, UiRequest};
use serde_json::{Value as Json, json};

use crate::svg;

pub type Result<T> = std::result::Result<T, String>;

/// Cell flag: the cell has a comment or note.
pub const FLAG_COMMENT: u32 = 1;
/// Cell flag: the cell has a hyperlink (stored, or a `HYPERLINK()` formula).
pub const FLAG_LINK: u32 = 2;
/// Cell flag: the cell shows an AutoFilter or table filter button.
pub const FLAG_FILTER: u32 = 4;
/// Cell flag: the cell holds a formula.
pub const FLAG_FORMULA: u32 = 8;
/// Cell flag: the cell's value is a number.
pub const FLAG_NUMBER: u32 = 16;

/// Width in pixels of one digit of the default font, as gridcraft's General narrowing uses.
const DIGIT_PX: f32 = 7.0;
/// Most cells one viewport call may cover.
const MAX_VIEWPORT_CELLS: u64 = 100_000;

/// The formats [`GridDoc::save`] writes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SaveFormat {
    Xlsx,
    Csv,
}

impl SaveFormat {
    pub fn parse(s: &str) -> Result<SaveFormat> {
        match s {
            "xlsx" => Ok(SaveFormat::Xlsx),
            "csv" => Ok(SaveFormat::Csv),
            other => Err(format!("unsupported save format `{other}` (xlsx or csv)")),
        }
    }
    fn kind(self) -> FileKind {
        match self {
            SaveFormat::Xlsx => FileKind::Xlsx,
            SaveFormat::Csv => FileKind::Csv,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SheetInfo {
    pub name: String,
    /// `visible`, `hidden` or `very-hidden`.
    pub visibility: &'static str,
    pub active: bool,
    /// Tab colour `#RRGGBB`, if the sheet has one.
    pub tab_color: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SelectionInfo {
    pub sheet: usize,
    pub active: String,
    pub ranges: Vec<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ChartInfo {
    pub id: u32,
    pub kind: String,
    pub title: Option<String>,
    /// Anchor cell (zero-based) and offset from its top-left corner, in pixels.
    pub row: u32,
    pub col: u32,
    pub dx: f32,
    pub dy: f32,
    /// Top-left corner from the sheet origin, in pixels.
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct BorderView {
    pub style: &'static str,
    pub color: Option<String>,
}

/// The look of a cell as the grid draws it: the cell style with table styles, conditional
/// formats and number-format colours applied, General alignment resolved for the value.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct StyleView {
    pub bold: bool,
    pub italic: bool,
    /// `None`, or `single`, `double`, `single-accounting`, `double-accounting`.
    pub underline: Option<&'static str>,
    pub strike: bool,
    /// `#RRGGBB`; `None` is the automatic (default) colour.
    pub font_color: Option<String>,
    pub fill_color: Option<String>,
    /// `left`, `center`, `right`, `fill`, `justify`, `center-across` or `distributed`.
    pub halign: &'static str,
    /// `top`, `center`, `bottom`, `justify` or `distributed`.
    pub valign: &'static str,
    pub wrap: bool,
    pub num_fmt: String,
    /// Left, right, top, bottom.
    pub borders: [Option<BorderView>; 4],
    pub font_name: String,
    /// Font size in hundredths of a point (kept integral so styles can be interned).
    pub font_size_centi: u32,
    pub indent: u8,
    pub rotation: i16,
}

#[derive(Clone, Debug, PartialEq)]
pub struct CellView {
    /// The text the grid shows.
    pub display: String,
    /// What the formula bar and cell editor start from (formula with `=`, or the value).
    pub input: String,
    /// Index into [`Viewport::styles`].
    pub style: u32,
    /// `FLAG_*` bits.
    pub flags: u32,
    /// Conditional data bar: fraction of the cell width (0..=1), colour `#RRGGBB`, gradient.
    pub bar: Option<(f32, String, bool)>,
    /// Conditional icon: icon set name and index in it (0 = lowest).
    pub icon: Option<(String, usize)>,
}

/// Everything the grid needs to draw `nrows` x `ncols` cells from (`row0`, `col0`).
#[derive(Clone, Debug, PartialEq)]
pub struct Viewport {
    pub row0: u32,
    pub col0: u32,
    pub nrows: u32,
    pub ncols: u32,
    /// Row-major; `None` for an empty cell with the default look.
    pub cells: Vec<Option<CellView>>,
    /// Distinct looks in this viewport; index 0 is the workbook's default style.
    pub styles: Vec<StyleView>,
    /// Merged ranges intersecting the viewport: `[row0, col0, row1, col1]`, inclusive.
    pub merges: Vec<[u32; 4]>,
    /// Pixels; 0 for a hidden column or row.
    pub col_widths: Vec<u32>,
    pub row_heights: Vec<u32>,
    /// Frozen (rows, columns).
    pub frozen: Option<(u32, u32)>,
    pub hidden_rows: Vec<u32>,
    pub hidden_cols: Vec<u32>,
    pub gridlines: bool,
}

impl Viewport {
    /// The cell at absolute (`row`, `col`), if inside the viewport and not empty.
    pub fn cell(&self, row: u32, col: u32) -> Option<&CellView> {
        if row < self.row0
            || col < self.col0
            || row - self.row0 >= self.nrows
            || col - self.col0 >= self.ncols
        {
            return None;
        }
        let i = (row - self.row0) as usize * self.ncols as usize + (col - self.col0) as usize;
        self.cells.get(i).and_then(Option::as_ref)
    }
    pub fn style_of(&self, cell: &CellView) -> &StyleView {
        &self.styles[cell.style as usize]
    }
}

/// A workbook taken for a background save: shared with the session, so a worker thread can
/// write it while the session goes on.
pub struct SaveSnapshot {
    wb: Arc<Workbook>,
    path: String,
    kind: FileKind,
}

impl SaveSnapshot {
    /// Encode the snapshot and replace its file; runs on a worker thread.
    pub fn write(&self, ctx: &JobCtx) -> Result<()> {
        ctx.progress(0.05, "encode");
        ctx.check()?;
        let bytes = match self.kind {
            FileKind::Ods => crate::ods::write_ods(&self.wb)?,
            kind => gridcraft_engine::io::save_bytes_as(&self.wb, &self.path, kind).map_err(engine_err)?,
        };
        ctx.progress(0.7, "encode");
        office_common::atomic::write_atomic(std::path::Path::new(&self.path), &bytes, Some(ctx), 0.7, 1.0)
    }
}

/// One open workbook.
pub struct GridDoc {
    session: Session,
    /// UI requests (dialogs, messages) the last [`GridDoc::execute_ui`] queued.
    ui: Vec<UiRequest>,
}

fn engine_err(e: gridcraft_engine::EngineError) -> String {
    e.to_string()
}

impl GridDoc {
    /// Opens an XLSX, CSV or other file gridcraft reads.
    pub fn open(path: &str) -> Result<GridDoc> {
        let mut session = Session::new();
        session
            .execute_headless("file.open", json!({"path": path}))
            .map_err(engine_err)?;
        session.doc().map_err(engine_err)?;
        Ok(GridDoc { session, ui: Vec::new() })
    }

    /// A new, empty workbook.
    pub fn new_workbook() -> GridDoc {
        let mut session = Session::new();
        session.new_workbook();
        GridDoc { session, ui: Vec::new() }
    }

    /// The engine session behind the document, read-only: for hosts and tests that inspect the
    /// workbook model the viewport and `cell.get` summarise.
    pub fn session(&self) -> &Session {
        &self.session
    }

    fn doc(&self) -> Result<&DocState> {
        self.session.doc().map_err(engine_err)
    }

    fn sheet(&self, sheet: usize) -> Result<(&Workbook, &Sheet)> {
        let wb = &*self.doc()?.wb;
        let sh = wb
            .sheet(sheet)
            .ok_or_else(|| format!("no sheet {sheet} (workbook has {})", wb.sheets.len()))?;
        Ok((wb, sh))
    }

    /// Runs engine command `id` with `params`, as a script would (no dialogs).
    pub fn execute(&mut self, id: &str, params: Json) -> Result<Json> {
        self.session
            .execute_headless(id, params)
            .map_err(engine_err)
    }

    /// Runs engine command `id` for a user at the keyboard: the UI requests the command queues
    /// (a dialog to open, a message, a cell to edit) are kept for [`GridDoc::take_ui_requests`]
    /// instead of being dropped as [`GridDoc::execute`] does.
    pub fn execute_ui(&mut self, id: &str, params: Json) -> Result<Json> {
        self.session.take_ui_requests();
        let r = self.session.execute(id, params).map_err(engine_err);
        self.ui = self.session.take_ui_requests();
        r
    }

    /// The UI requests the last [`GridDoc::execute_ui`] queued, as
    /// `[{kind: "dialog", id, params} | {kind: "message", text} | {kind: "editCell", text}
    /// | {kind: "insertName", name} | {kind: "openUrl", url}]`; empties the queue.
    pub fn take_ui_requests(&mut self) -> Json {
        Json::Array(
            std::mem::take(&mut self.ui)
                .into_iter()
                .map(|q| match q {
                    UiRequest::Dialog(id, params) => {
                        json!({"kind": "dialog", "id": id, "params": params})
                    }
                    UiRequest::Message(text) => json!({"kind": "message", "text": text}),
                    UiRequest::EditCell(text) => json!({"kind": "editCell", "text": text}),
                    UiRequest::InsertName(name) => json!({"kind": "insertName", "name": name}),
                    UiRequest::OpenUrl(url) => json!({"kind": "openUrl", "url": url}),
                })
                .collect(),
        )
    }

    /// The engine's command catalog (id, label, menu, shortcut, params, enabled state).
    pub fn commands(&self) -> Json {
        Json::Array(
            self.session
                .commands()
                .into_iter()
                .map(|c| serde_json::to_value(c).unwrap_or(Json::Null))
                .collect(),
        )
    }

    pub fn sheets(&self) -> Result<Vec<SheetInfo>> {
        let wb = &*self.doc()?.wb;
        let active = wb.active_sheet();
        Ok(wb
            .sheets
            .iter()
            .enumerate()
            .map(|(i, sh)| SheetInfo {
                name: sh.name.clone(),
                visibility: match sh.visibility {
                    Visibility::Visible => "visible",
                    Visibility::Hidden => "hidden",
                    Visibility::VeryHidden => "very-hidden",
                },
                active: i == active,
                tab_color: sh.tab_color.and_then(|c| c.resolve(&wb.theme)).map(hex),
            })
            .collect())
    }

    pub fn set_active_sheet(&mut self, sheet: usize) -> Result<()> {
        self.execute("sheet.activate", json!({"sheet": sheet}))
            .map(|_| ())
    }

    /// The used range of `sheet` as `[row0, col0, row1, col1]` (zero-based, inclusive).
    pub fn dims(&self, sheet: usize) -> Result<Option<[u32; 4]>> {
        let (_, sh) = self.sheet(sheet)?;
        Ok(sh
            .used_range()
            .map(|r| [r.start.row, r.start.col, r.end.row, r.end.col]))
    }

    /// `cell.get` on `cell` (A1) of `sheet`: value, type, formula, text, input, style, merge,
    /// comment, hyperlink and more, as the engine reports them.
    ///
    /// `input` is the text a user edits, as the viewport reports it: a date shows as a date, not
    /// its serial number, and a hidden formula shows nothing.
    pub fn cell_get(&mut self, sheet: usize, cell: &str) -> Result<Json> {
        let mut info = self.execute("cell.get", json!({"sheet": sheet, "cell": cell}))?;
        let at = CellRef::parse(cell).ok_or_else(|| format!("bad cell reference {cell:?}"))?;
        let (wb, sh) = self.sheet(sheet)?;
        info["input"] = Json::String(edit_input(wb, sh, at));
        Ok(info)
    }

    pub fn undo(&mut self, steps: u32) -> Result<Json> {
        self.execute("edit.undo", json!({"steps": steps}))
    }

    pub fn redo(&mut self, steps: u32) -> Result<Json> {
        self.execute("edit.redo", json!({"steps": steps}))
    }

    /// Undo and redo step labels, most recent first.
    pub fn history(&mut self) -> Result<(Vec<String>, Vec<String>)> {
        let h = self.execute("history.list", json!({}))?;
        let labels = |k: &str| {
            h[k].as_array()
                .map(|a| {
                    a.iter()
                        .filter_map(|x| x.as_str().map(str::to_string))
                        .collect()
                })
                .unwrap_or_default()
        };
        Ok((labels("undo"), labels("redo")))
    }

    pub fn selection(&self) -> Result<SelectionInfo> {
        let d = self.doc()?;
        Ok(SelectionInfo {
            sheet: d.wb.active_sheet(),
            active: d.selection.active.a1(),
            ranges: d.selection.ranges.iter().map(RangeRef::a1).collect(),
        })
    }

    /// Selects `ranges` (`"A1:B2,D4"`) on the active sheet, with `active` as the active cell.
    pub fn set_selection(&mut self, ranges: &str, active: Option<&str>) -> Result<()> {
        let mut p = json!({"range": ranges});
        if let Some(a) = active {
            p["active"] = json!(a);
        }
        self.execute("selection.set", p).map(|_| ())
    }

    pub fn charts(&self, sheet: usize) -> Result<Vec<ChartInfo>> {
        let (_, sh) = self.sheet(sheet)?;
        Ok(sh
            .charts
            .iter()
            .map(|ch| {
                let a = &ch.anchor;
                ChartInfo {
                    id: ch.id,
                    kind: format!("{:?}", ch.kind),
                    title: ch.title.clone(),
                    row: a.cell.row,
                    col: a.cell.col,
                    dx: a.dx,
                    dy: a.dy,
                    x: sh.col_left(a.cell.col) as f32 + a.dx,
                    y: sh.row_top(a.cell.row) as f32 + a.dy,
                    width: a.width,
                    height: a.height,
                }
            })
            .collect())
    }

    /// The floating objects of `sheet` in paint order, as `[{kind, subKind, id, name, row, col,
    /// dx, dy, x, y, width, height, endRow, endCol}]`: `kind` is `chart`, `image`, `shape`,
    /// `equation`, `slicer` or `control`; `row`/`col` the anchor cell, `dx`/`dy` the offset in it,
    /// `x`/`y` the top-left from the sheet origin and `endRow`/`endCol` the last cell the object
    /// covers. Sizes are in the engine's sheet units, like [`GridDoc::charts`].
    pub fn objects(&self, sheet: usize) -> Result<Json> {
        let (_, sh) = self.sheet(sheet)?;
        let describe = |kind: &str, sub: String, id: u32, name: String, a: &Anchor| {
            let x = sh.col_left(a.cell.col) + f64::from(a.dx);
            let y = sh.row_top(a.cell.row) + f64::from(a.dy);
            json!({
                "kind": kind, "subKind": sub, "id": id, "name": name,
                "row": a.cell.row, "col": a.cell.col, "dx": a.dx, "dy": a.dy,
                "x": x, "y": y, "width": a.width, "height": a.height,
                "endRow": sh.row_at(y + f64::from(a.height)),
                "endCol": sh.col_at(x + f64::from(a.width)),
            })
        };
        let mut out = Vec::new();
        for c in &sh.charts {
            out.push(describe("chart", format!("{:?}", c.kind), c.id, c.title.clone().unwrap_or_default(), &c.anchor));
        }
        for i in &sh.images {
            out.push(describe("image", i.mime.clone(), i.id, i.alt.clone(), &i.anchor));
        }
        for s in &sh.shapes {
            let kind = if s.kind == ShapeKind::Equation { "equation" } else { "shape" };
            out.push(describe(kind, format!("{:?}", s.kind), s.id, s.text.clone(), &s.anchor));
        }
        for s in &sh.slicers {
            out.push(describe("slicer", s.table.clone(), s.id, s.caption.clone(), &s.anchor));
        }
        for c in &sh.controls {
            out.push(describe("control", format!("{:?}", c.kind), c.id, c.name.clone(), &c.anchor));
        }
        Ok(Json::Array(out))
    }

    /// The sparklines of `sheet` as `[{row, col, kind, color, markers, values}]`; `kind` is
    /// `line`, `column` or `winLoss`, `color` `#RRGGBB`, `values` numbers with null for a gap.
    pub fn sparklines(&self, sheet: usize) -> Result<Json> {
        let (wb, sh) = self.sheet(sheet)?;
        let out = sh
            .sparklines
            .iter()
            .map(|sp| {
                let vals: Vec<Option<f64>> =
                    match gridcraft_engine::calc::evaluate(wb, sheet, sp.cell, &sp.source) {
                        Value::Array(a) => a.data.iter().map(Value::as_f64).collect(),
                        v => vec![v.as_f64()],
                    };
                let color = sp.color.resolve(&wb.theme).unwrap_or([0x2B, 0x7C, 0xD3]);
                json!({
                    "row": sp.cell.row, "col": sp.cell.col,
                    "kind": match sp.kind {
                        SparklineKind::Line => "line",
                        SparklineKind::Column => "column",
                        SparklineKind::WinLoss => "winLoss",
                    },
                    "color": hex(color), "markers": sp.markers, "source": sp.source,
                    "values": vals,
                })
            })
            .collect();
        Ok(Json::Array(out))
    }

    /// The comments and notes of `sheet` as `[{row, col, cell, author, text, resolved,
    /// threaded, replies: [{author, text}]}]` in sheet order.
    pub fn comments(&self, sheet: usize) -> Result<Json> {
        let (_, sh) = self.sheet(sheet)?;
        let out = sh
            .comments
            .iter()
            .map(|(at, c)| {
                json!({
                    "row": at.row, "col": at.col, "cell": at.a1(),
                    "author": c.author, "text": c.text, "resolved": c.resolved,
                    "threaded": c.threaded,
                    "replies": c.replies.iter()
                        .map(|(a, t)| json!({"author": a, "text": t}))
                        .collect::<Vec<_>>(),
                })
            })
            .collect();
        Ok(Json::Array(out))
    }

    /// The outline of `sheet`: `{rows: {lines, groups, maxLevel, summaryBefore}, cols: {...}}`.
    /// `lines` is `[[index, level]]` for each line in a group; `groups` is `[{level, start, end,
    /// summary, hasSummary, collapsed}]`, inner groups first.
    pub fn outline(&self, sheet: usize) -> Result<Json> {
        let (_, sh) = self.sheet(sheet)?;
        let describe = |rows: bool| {
            let map = if rows { &sh.rows } else { &sh.cols };
            let before = gridcraft_engine::outline::summary_before(sh, rows);
            let lines: Vec<Json> = map
                .iter()
                .filter(|(_, l)| l.outline > 0)
                .map(|(i, l)| json!([i, l.outline]))
                .collect();
            let groups: Vec<Json> = gridcraft_engine::outline::groups_with(map, before)
                .iter()
                .map(|g| {
                    json!({
                        "level": g.level, "start": g.start, "end": g.end,
                        "summary": g.summary(), "hasSummary": g.has_summary(),
                        "collapsed": g.collapsed,
                    })
                })
                .collect();
            json!({
                "lines": lines, "groups": groups,
                "maxLevel": gridcraft_engine::outline::max_level(map),
                "summaryBefore": before,
            })
        };
        Ok(json!({"rows": describe(true), "cols": describe(false),
                  "show": sh.show_outline_symbols}))
    }

    /// The AutoFilter checklist of column `col` of `sheet`: `[{label, value, identity,
    /// checked}]`; `value` is null for the (Blanks) entry.
    pub fn filter_choices(&self, sheet: usize, col: u32) -> Result<Json> {
        let (wb, _) = self.sheet(sheet)?;
        let out = gridcraft_engine::cmd::data::filter_choices(wb, sheet, col)
            .into_iter()
            .map(|c| {
                json!({"label": c.label, "value": c.value, "identity": c.identity,
                       "checked": c.checked})
            })
            .collect();
        Ok(Json::Array(out))
    }

    /// The `data.filterBy` params that apply CHOICES (the list from [`GridDoc::filter_choices`]
    /// with `checked` edited) to column `col` of `sheet`.
    pub fn filter_params(&self, sheet: usize, col: u32, choices: &Json) -> Result<Json> {
        use gridcraft_engine::cmd::data::{
            FilterChoice, filter_choices_params, filter_choices_selection,
        };
        let (wb, _) = self.sheet(sheet)?;
        let edited: Vec<FilterChoice> = choices
            .as_array()
            .ok_or("filter choices must be an array")?
            .iter()
            .map(|c| FilterChoice {
                label: c["label"].as_str().unwrap_or_default().to_string(),
                value: c["value"].as_str().map(str::to_string),
                identity: c["identity"].as_str().map(str::to_string),
                checked: c["checked"].as_bool().unwrap_or(false),
            })
            .collect();
        let merged = filter_choices_selection(wb, sheet, col, &edited);
        let pairs: Vec<(&FilterChoice, bool)> = merged.iter().map(|c| (c, c.checked)).collect();
        Ok(filter_choices_params(&col_letters(col), &pairs))
    }

    /// Chart `index` of `sheet` in detail: `{id, kind, title, legend, dataLabels, gridlines,
    /// xTitle, yTitle, source, byRows, width, height, row, col, series: [{name, categories,
    /// values, color, secondary}]}`; `kind` and `legend` are the engine's names for them.
    pub fn chart_detail(&self, sheet: usize, index: usize) -> Result<Json> {
        let (wb, sh) = self.sheet(sheet)?;
        let ch = sh.charts.get(index).ok_or_else(|| {
            format!("no chart {index} on sheet {sheet} (it has {})", sh.charts.len())
        })?;
        let series: Vec<Json> = ch
            .series
            .iter()
            .map(|s| {
                json!({
                    "name": s.name, "categories": s.categories, "values": s.values,
                    "color": s.color.and_then(|c| c.resolve(&wb.theme)).map(hex),
                    "secondary": s.secondary,
                })
            })
            .collect();
        Ok(json!({
            "id": ch.id, "kind": format!("{:?}", ch.kind), "title": ch.title,
            "legend": format!("{:?}", ch.legend).to_lowercase(),
            "dataLabels": ch.data_labels, "gridlines": ch.gridlines,
            "xTitle": ch.x_title, "yTitle": ch.y_title,
            "source": ch.source, "byRows": ch.by_rows,
            "width": ch.anchor.width, "height": ch.anchor.height,
            "row": ch.anchor.cell.row, "col": ch.anchor.cell.col,
            "series": series,
        }))
    }

    /// Chart `index` of `sheet` as a standalone SVG document, text included.
    pub fn chart_svg(&self, sheet: usize, index: usize) -> Result<String> {
        let (wb, sh) = self.sheet(sheet)?;
        let chart = sh.charts.get(index).ok_or_else(|| {
            format!(
                "no chart {index} on sheet {sheet} (it has {})",
                sh.charts.len()
            )
        })?;
        svg::chart_svg(wb, sheet, chart)
    }

    /// Writes the workbook to `path` as `format` (by default, the format `path`'s extension
    /// names). The buffer visiting `path` is then up to date, so the document is no longer
    /// modified, whichever format was written.
    pub fn save(&mut self, path: &str, format: Option<SaveFormat>) -> Result<Json> {
        let by_extension = FileKind::from_path(path);
        let result = match format {
            Some(f) if by_extension != Some(f.kind()) => {
                let d = self.doc()?;
                let bytes = gridcraft_engine::io::save_bytes_as(&d.wb, path, f.kind())
                    .map_err(engine_err)?;
                gridcraft_engine::io::write_file(path, &bytes).map_err(engine_err)?;
                json!({"path": path, "bytes": bytes.len()})
            }
            _ => self.execute("file.saveAs", json!({"path": path, "overwrite": true}))?,
        };
        let d = self.session.doc_mut().map_err(engine_err)?;
        d.saved = d.wb.clone();
        Ok(result)
    }

    /// Take what a background save needs, on the calling thread: the workbook is shared, not
    /// copied, so this costs nothing and edits made afterwards never reach the snapshot.  `None`
    /// for a save the engine's own `file.saveAs` must do: a format other than XLSX or CSV, or a
    /// move to another folder (which rewrites the links to other workbooks).
    pub fn begin_save(&self, path: &str, format: Option<SaveFormat>) -> Result<Option<SaveSnapshot>> {
        let d = self.doc()?;
        let kind = match format {
            Some(f) => f.kind(),
            None => match FileKind::from_path(path) {
                Some(kind) => kind,
                None => return Ok(None),
            },
        };
        let same_folder = d.path.as_deref().is_none_or(|own| {
            gridcraft_engine::io::source_dir(own) == gridcraft_engine::io::source_dir(path)
        });
        if !matches!(kind, FileKind::Xlsx | FileKind::Csv) || !same_folder {
            return Ok(None);
        }
        Ok(Some(SaveSnapshot { wb: Arc::clone(&d.wb), path: path.to_string(), kind }))
    }

    /// The save ended: the file holds the snapshot, so the workbook is clean unless it was edited
    /// since [`GridDoc::begin_save`].
    pub fn finish_save(&mut self, snapshot: SaveSnapshot) -> Result<()> {
        let d = self.session.doc_mut().map_err(engine_err)?;
        if Arc::ptr_eq(&d.wb, &snapshot.wb) {
            if snapshot.kind == FileKind::Xlsx {
                let file = gridcraft_engine::io::source_path(&snapshot.path);
                if d.wb.source_path != file {
                    Arc::make_mut(&mut d.wb).source_path = file;
                }
            }
            d.saved = d.wb.clone();
        } else {
            d.saved = snapshot.wb;
        }
        if snapshot.kind == FileKind::Xlsx {
            d.path = Some(snapshot.path);
        }
        Ok(())
    }

    /// Take the workbook for a background copy to `path` as an XLSX file, wherever it lies: the
    /// document keeps its own path and modified state, so there is nothing to commit.
    pub fn begin_copy(&self, path: &str) -> Result<SaveSnapshot> {
        Ok(SaveSnapshot { wb: Arc::clone(&self.doc()?.wb), path: path.to_string(), kind: FileKind::Xlsx })
    }

    /// Take the workbook for a background copy as an OpenDocument spreadsheet.
    pub fn begin_save_ods(&self, path: &str) -> Result<SaveSnapshot> {
        Ok(SaveSnapshot { wb: Arc::clone(&self.doc()?.wb), path: path.to_string(), kind: FileKind::Ods })
    }

    /// Writes a copy of the workbook to `path` as an OpenDocument spreadsheet. The document keeps
    /// its own path and modified state: ODS keeps what the engine reads back from it only in
    /// part, so a document saved there is not the document that stays open.
    pub fn save_ods(&self, path: &str) -> Result<Json> {
        let bytes = crate::ods::write_ods(&self.doc()?.wb)?;
        gridcraft_engine::io::write_file(path, &bytes).map_err(engine_err)?;
        Ok(json!({"path": path, "bytes": bytes.len()}))
    }

    /// Whether the workbook differs from what was last opened or saved.
    pub fn modified(&self) -> bool {
        self.session.doc().is_ok_and(DocState::is_dirty)
    }

    /// See [`Viewport`].
    pub fn viewport(
        &self,
        sheet: usize,
        row0: u32,
        col0: u32,
        nrows: u32,
        ncols: u32,
    ) -> Result<Viewport> {
        if u64::from(nrows) * u64::from(ncols) > MAX_VIEWPORT_CELLS {
            return Err(format!(
                "viewport of {nrows}x{ncols} cells is over {MAX_VIEWPORT_CELLS}"
            ));
        }
        let (wb, sh) = self.sheet(sheet)?;
        let last_row = row0
            .saturating_add(nrows.max(1) - 1)
            .min(gridcraft_engine::core::MAX_ROWS - 1);
        let last_col = col0
            .saturating_add(ncols.max(1) - 1)
            .min(gridcraft_engine::core::MAX_COLS - 1);
        let (nrows, ncols) = if nrows == 0 || ncols == 0 || row0 > last_row || col0 > last_col {
            (0, 0)
        } else {
            (last_row - row0 + 1, last_col - col0 + 1)
        };
        let area = RangeRef::new(CellRef::new(row0, col0), CellRef::new(last_row, last_col));
        let col_widths: Vec<u32> = (col0..col0 + ncols)
            .map(|c| sh.col_width(c).round().max(0.0) as u32)
            .collect();
        let row_heights: Vec<u32> = (row0..row0 + nrows)
            .map(|r| sh.row_height(r).round().max(0.0) as u32)
            .collect();

        let mut looks = Looks::new(wb);
        let mut cf = CfCache::new();
        let mut cells = Vec::with_capacity(nrows as usize * ncols as usize);
        for r in row0..row0 + nrows {
            for (ci, c) in (col0..col0 + ncols).enumerate() {
                cells.push(cell_view(
                    wb,
                    sheet,
                    sh,
                    CellRef::new(r, c),
                    col_widths[ci],
                    &mut cf,
                    &mut looks,
                ));
            }
        }
        Ok(Viewport {
            row0,
            col0,
            nrows,
            ncols,
            cells,
            styles: looks.styles,
            merges: if nrows == 0 {
                vec![]
            } else {
                sh.merges
                    .iter()
                    .filter(|m| m.intersects(&area))
                    .map(|m| [m.start.row, m.start.col, m.end.row, m.end.col])
                    .collect()
            },
            col_widths,
            row_heights,
            frozen: sh.freeze,
            hidden_rows: (row0..row0 + nrows)
                .filter(|r| sh.is_row_hidden(*r))
                .collect(),
            hidden_cols: (col0..col0 + ncols)
                .filter(|c| sh.is_col_hidden(*c))
                .collect(),
            gridlines: sh.show_gridlines,
        })
    }
}

/// Interns the looks of one viewport.
struct Looks<'a> {
    wb: &'a Workbook,
    styles: Vec<StyleView>,
    index: HashMap<StyleView, u32>,
    default: StyleView,
}

impl<'a> Looks<'a> {
    fn new(wb: &'a Workbook) -> Looks<'a> {
        let default = style_view(wb, wb.styles.get(StyleId::default()), None, "left");
        let mut index = HashMap::new();
        index.insert(default.clone(), 0);
        Looks {
            wb,
            styles: vec![default.clone()],
            index,
            default,
        }
    }
    fn intern(&mut self, v: StyleView) -> u32 {
        if let Some(i) = self.index.get(&v) {
            return *i;
        }
        let i = self.styles.len() as u32;
        self.index.insert(v.clone(), i);
        self.styles.push(v);
        i
    }
}

/// Column letters of the zero-based column `col` (0 = A).
fn col_letters(col: u32) -> String {
    let mut n = col + 1;
    let mut out = Vec::new();
    while n > 0 {
        n -= 1;
        out.push(b'A' + (n % 26) as u8);
        n /= 26;
    }
    out.reverse();
    String::from_utf8(out).unwrap_or_default()
}

fn hex(rgb: [u8; 3]) -> String {
    format!("#{:02X}{:02X}{:02X}", rgb[0], rgb[1], rgb[2])
}

fn color_hex(c: Color, wb: &Workbook) -> Option<String> {
    c.resolve(&wb.theme).map(hex)
}

/// The cell style with its table style and conditional format applied, as gridcraft's grid
/// paints it (`ui-egui` `grid::cell_paint::look`).
fn effective_style(
    wb: &Workbook,
    si: usize,
    sh: &Sheet,
    c: CellRef,
    cf: &mut CfCache,
) -> (Style, CfExtras) {
    let mut style = wb.styles.get(sh.style_id(c)).clone();
    if let Some(t) = sh.table_at(c) {
        style =
            gridcraft_engine::tables::table_cell_shown_style(wb, si, t, cf.table_edges(sh, t), c);
    }
    let Some(look) = cf.look(wb, si, c) else {
        return (style, CfExtras::default());
    };
    if let Some(st) = &look.style {
        if st.fill.pattern != PatternType::None {
            style.fill = st.fill;
        }
        if st.font.color != Color::Auto {
            style.font.color = st.font.color;
        }
        style.font.bold |= st.font.bold;
        style.font.italic |= st.font.italic;
        style.font.strike |= st.font.strike;
        if st.font.underline != Underline::None {
            style.font.underline = st.font.underline;
        }
        // In a differential style General means "not set".
        if st.num_fmt.as_str() != "General" {
            style.num_fmt = st.num_fmt.clone();
        }
        for (dst, src) in [
            (&mut style.borders.left, st.borders.left),
            (&mut style.borders.right, st.borders.right),
            (&mut style.borders.top, st.borders.top),
            (&mut style.borders.bottom, st.borders.bottom),
        ] {
            if !src.is_none() {
                *dst = src;
            }
        }
    }
    let extras = CfExtras {
        scale_fill: look.scale_fill,
        hide_value: look.hide_value,
        bar: look.bar.map(|(f, rgb, gradient)| (f, hex(rgb), gradient)),
        icon: look.icon,
    };
    (style, extras)
}

/// What a conditional format adds to a cell besides its style.
#[derive(Default)]
struct CfExtras {
    scale_fill: Option<[u8; 3]>,
    hide_value: bool,
    bar: Option<(f32, String, bool)>,
    icon: Option<(String, usize)>,
}

fn fill_hex(style: &Style, wb: &Workbook) -> Option<String> {
    match style.fill.pattern {
        PatternType::None => None,
        PatternType::Solid => color_hex(style.fill.fg, wb),
        _ => {
            // Patterns are approximated by a blend of foreground and background, as gridcraft does.
            let fg = style.fill.fg.resolve(&wb.theme).unwrap_or([0, 0, 0]);
            let bg = style.fill.bg.resolve(&wb.theme).unwrap_or([255, 255, 255]);
            let mix = |i: usize| ((u16::from(fg[i]) + u16::from(bg[i]) * 3) / 4) as u8;
            Some(hex([mix(0), mix(1), mix(2)]))
        }
    }
}

fn border_view(b: BorderLine, wb: &Workbook) -> Option<BorderView> {
    let style = match b.style {
        BorderStyle::None => return None,
        BorderStyle::Thin => "thin",
        BorderStyle::Medium => "medium",
        BorderStyle::Thick => "thick",
        BorderStyle::Dashed => "dashed",
        BorderStyle::Dotted => "dotted",
        BorderStyle::Double => "double",
        BorderStyle::Hair => "hair",
        BorderStyle::MediumDashed => "medium-dashed",
        BorderStyle::DashDot => "dash-dot",
        BorderStyle::MediumDashDot => "medium-dash-dot",
        BorderStyle::DashDotDot => "dash-dot-dot",
        BorderStyle::MediumDashDotDot => "medium-dash-dot-dot",
        BorderStyle::SlantDashDot => "slant-dash-dot",
    };
    Some(BorderView {
        style,
        color: color_hex(b.color, wb),
    })
}

/// `general` is the horizontal alignment General resolves to for the cell's value.
fn style_view(wb: &Workbook, st: &Style, fill: Option<String>, general: &'static str) -> StyleView {
    StyleView {
        bold: st.font.bold,
        italic: st.font.italic,
        underline: match st.font.underline {
            Underline::None => None,
            Underline::Single => Some("single"),
            Underline::Double => Some("double"),
            Underline::SingleAccounting => Some("single-accounting"),
            Underline::DoubleAccounting => Some("double-accounting"),
        },
        strike: st.font.strike,
        font_color: color_hex(st.font.color, wb),
        fill_color: fill,
        halign: match st.align.h {
            HAlign::General => general,
            HAlign::Left => "left",
            HAlign::Center => "center",
            HAlign::Right => "right",
            HAlign::Fill => "fill",
            HAlign::Justify => "justify",
            HAlign::CenterAcross => "center-across",
            HAlign::Distributed => "distributed",
        },
        valign: match st.align.v {
            VAlign::Top => "top",
            VAlign::Center => "center",
            VAlign::Bottom => "bottom",
            VAlign::Justify => "justify",
            VAlign::Distributed => "distributed",
        },
        wrap: st.align.wrap,
        num_fmt: st.num_fmt.as_str().to_string(),
        borders: [
            border_view(st.borders.left, wb),
            border_view(st.borders.right, wb),
            border_view(st.borders.top, wb),
            border_view(st.borders.bottom, wb),
        ],
        font_name: st.font.name.clone(),
        font_size_centi: (st.font.size * 100.0).round().max(0.0) as u32,
        indent: st.align.indent,
        rotation: st.align.rotation,
    }
}

/// The text shown for `v` in a cell `width_px` wide, and the number format's colour, as
/// gridcraft's grid shows it (`ui-egui` `grid::cell_paint::display_text`).
fn display_text(
    wb: &Workbook,
    sh: &Sheet,
    c: CellRef,
    v: &Value,
    st: &Style,
    width_px: u32,
) -> (String, Option<[u8; 3]>) {
    if sh.show_formulas
        && let Some(f) = sh.cell(c).and_then(|x| x.formula.as_ref())
    {
        return (format!("={}", f.text), None);
    }
    if !sh.show_zeros && v.as_f64() == Some(0.0) {
        return (String::new(), None);
    }
    let code = st.num_fmt.as_str();
    if code == "checkbox" && matches!(v, Value::Bool(_) | Value::Empty) {
        return (String::new(), None);
    }
    if code == "General"
        && let Value::Number(n) = v
    {
        let max_chars = ((width_px as f32 - 4.0) / DIGIT_PX).floor().max(1.0) as usize;
        let text = gridcraft_engine::numfmt::format_general_fit(*n, max_chars.min(11))
            .unwrap_or_else(|| "#".repeat(max_chars));
        return (text, None);
    }
    let f = gridcraft_engine::display::format(v, code, wb);
    (f.text, f.color.and_then(|c| c.rgb()))
}

/// The text a user edits cell `c` from; nothing for a hidden formula.
fn edit_input(wb: &Workbook, sh: &Sheet, c: CellRef) -> String {
    if gridcraft_engine::display::formula_hidden(wb, sh, c) {
        String::new()
    } else {
        gridcraft_engine::display::edit_text(wb, sh, c)
    }
}

fn cell_view(
    wb: &Workbook,
    si: usize,
    sh: &Sheet,
    c: CellRef,
    width_px: u32,
    cf: &mut CfCache,
    looks: &mut Looks<'_>,
) -> Option<CellView> {
    let v = sh.value(c);
    let (mut style, CfExtras { scale_fill, hide_value, bar, icon }) =
        effective_style(wb, si, sh, c, cf);
    let formula = sh.cell(c).is_some_and(|x| x.formula.is_some());
    let mut flags = 0;
    if formula {
        flags |= FLAG_FORMULA;
    }
    if matches!(v, Value::Number(_)) {
        flags |= FLAG_NUMBER;
    }
    if sh.comments.contains_key(&c) {
        flags |= FLAG_COMMENT;
    }
    if sh.hyperlinks.contains_key(&c)
        || (formula && gridcraft_engine::links::cell_link(wb, si, c).is_some())
    {
        flags |= FLAG_LINK;
    }
    if sh.has_filter_button(c) {
        flags |= FLAG_FILTER;
    }
    let (display, fmt_color) = if hide_value || matches!(v, Value::Empty) {
        (String::new(), None)
    } else {
        display_text(wb, sh, c, &v, &style, width_px)
    };
    if let Some(rgb) = fmt_color {
        style.font.color =
            Color::Rgb((u32::from(rgb[0]) << 16) | (u32::from(rgb[1]) << 8) | u32::from(rgb[2]));
    }
    let general = match v {
        Value::Number(_) => "right",
        Value::Bool(_) | Value::Error(_) => "center",
        _ => "left",
    };
    let fill = scale_fill.map(hex).or_else(|| fill_hex(&style, wb));
    let view = style_view(wb, &style, fill, general);
    if display.is_empty()
        && flags == 0
        && bar.is_none()
        && icon.is_none()
        && view == looks.default
        && !sh.cells.get(c).is_some_and(|x| !x.input_text().is_empty())
    {
        return None;
    }
    let style = looks.intern(view);
    let input = edit_input(wb, sh, c);
    Some(CellView {
        display,
        input,
        style,
        flags,
        bar,
        icon,
    })
}
