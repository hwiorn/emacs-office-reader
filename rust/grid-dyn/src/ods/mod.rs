//! OpenDocument Spreadsheet writer for a gridcraft workbook.
//!
//! Written: sheets (names, order, visibility, tab colour, right-to-left), typed cell values with
//! their cached results, formulas (OpenFormula), number formats, cell styles, merged cells,
//! column widths and row heights, hidden and filtered rows and columns, frozen panes, defined
//! names, comments, hyperlinks, tables and the sheet AutoFilter as database ranges, pictures
//! and charts. Everything else a workbook can hold is dropped; the list is in
//! `docs/save-formats.md`.

mod chart;
mod formula;
mod numfmt;
mod settings;
mod styles;

use std::collections::{BTreeMap, HashMap};

use gridcraft_engine::core::{CellRef, DateSystem, RangeRef, Value, date};
use gridcraft_engine::model::{Cell, Comment, DefinedName, Hyperlink, Sheet, StyleId, Visibility, Workbook};
use gridcraft_engine::numfmt::{NumberFormat, format_value};
use odf_writer::{ImagePool, Meta, NAMESPACES, ODF_VERSION, Package, Xml, units};

use formula::{TableInfo, Translator, plain_range, range_address};
use numfmt::Kind;
use styles::{CellStyles, write_font_faces};

const MIMETYPE: &str = "application/vnd.oasis.opendocument.spreadsheet";
const GENERATOR: &str = "emacs-office-reader";
/// Largest merged range written; a covered cell is stored for every cell of it.
const MAX_MERGE_CELLS: u64 = 1_000_000;

struct Slot<'a> {
    cell: Option<&'a Cell>,
    spilled: Option<&'a Value>,
    covered: bool,
    span: Option<(u32, u32)>,
    matrix: Option<(u32, u32)>,
    style: StyleId,
    comment: Option<&'a Comment>,
    link: Option<&'a Hyperlink>,
}

impl<'a> Slot<'a> {
    fn empty() -> Slot<'a> {
        Slot { cell: None, spilled: None, covered: false, span: None, matrix: None, style: StyleId::DEFAULT, comment: None, link: None }
    }
}

type Rows<'a> = BTreeMap<u32, BTreeMap<u32, Slot<'a>>>;

fn slot_at<'r, 's>(rows: &'r mut Rows<'s>, r: CellRef) -> &'r mut Slot<'s> {
    rows.entry(r.row).or_default().entry(r.col).or_insert_with(Slot::empty)
}

/// Everything shared by the sheets of one document while it is written.
struct Doc<'a> {
    wb: &'a Workbook,
    styles: CellStyles<'a>,
    column_styles: Vec<String>,
    column_names: HashMap<String, String>,
    row_styles: Vec<String>,
    row_names: HashMap<String, String>,
    table_styles: Vec<String>,
    table_names: HashMap<String, String>,
    images: ImagePool,
    tables: Vec<TableInfo>,
    objects: Vec<chart::Object>,
    graphic_style_used: bool,
}

fn sheet_ref(name: &str) -> String {
    let plain = !name.is_empty() && !name.starts_with(|c: char| c.is_ascii_digit()) && name.chars().all(|c| c.is_alphanumeric() || c == '_');
    if plain { name.to_string() } else { format!("'{}'", name.replace('\'', "''")) }
}

fn range_text(sheet: &str, r: RangeRef) -> String {
    let s = sheet_ref(sheet);
    if r.start == r.end { format!("{s}.{}", r.start.a1()) } else { format!("{s}.{}:{s}.{}", r.start.a1(), r.end.a1()) }
}

/// ODF text content of one line: a run of spaces is `text:s`, a tab `text:tab`.
fn write_inline(x: &mut Xml, line: &str) {
    let mut buf = String::new();
    let mut spaces = 0usize;
    let flush = |x: &mut Xml, buf: &mut String| {
        if !buf.is_empty() {
            x.text(buf);
            buf.clear();
        }
    };
    let mut previous_space = true;
    for c in line.chars().chain(std::iter::once('\0')) {
        if c == ' ' {
            if previous_space {
                spaces += 1;
            } else {
                buf.push(' ');
                previous_space = true;
            }
            continue;
        }
        if spaces > 0 {
            flush(x, &mut buf);
            x.open("text:s");
            if spaces > 1 {
                x.attr("text:c", spaces);
            }
            x.close();
            spaces = 0;
        }
        match c {
            '\0' => flush(x, &mut buf),
            '\t' => {
                flush(x, &mut buf);
                x.open("text:tab");
                x.close();
                previous_space = true;
            }
            c => {
                buf.push(c);
                previous_space = false;
            }
        }
    }
}

fn write_paragraphs(x: &mut Xml, text: &str, link: Option<&str>) {
    let lines: Vec<&str> = text.split('\n').map(|l| l.trim_end_matches('\r')).collect();
    for line in lines {
        x.open("text:p");
        match link {
            Some(href) => {
                x.open("text:a").attr("xlink:type", "simple").attr("xlink:href", href);
                write_inline(x, line);
                x.close();
            }
            None => write_inline(x, line),
        }
        x.close();
    }
}

/// The `xlink:href` of a hyperlink: web and mail addresses and files as written, a location in
/// the workbook (`Sheet2!A1`) as `#Sheet2.A1`.
fn href(link: &Hyperlink) -> String {
    let t = link.target.trim();
    if link.external || t.contains("://") || t.starts_with("mailto:") || t.starts_with('#') {
        return t.to_string();
    }
    match t.rsplit_once('!') {
        Some((sheet, cell)) => format!("#{}.{}", sheet_ref(sheet.trim_matches('\'')), cell),
        None => t.to_string(),
    }
}

fn iso_date(value: f64, sys: DateSystem) -> Option<String> {
    let dt = date::datetime_from_serial(sys, value)?;
    if dt.day == 0 {
        return None;
    }
    let day = format!("{:04}-{:02}-{:02}", dt.year, dt.month, dt.day);
    if value.fract() == 0.0 {
        return Some(day);
    }
    let time = format!("{day}T{:02}:{:02}:{:02}", dt.hour, dt.minute, dt.second);
    Some(if dt.milli > 0 { format!("{time}.{:03}", dt.milli) } else { time })
}

fn iso_duration(value: f64) -> Option<String> {
    if !(0.0..1e9).contains(&value) {
        return None;
    }
    let millis = (value * 86_400_000.0).round() as u64;
    let (secs, milli) = (millis / 1000, millis % 1000);
    let (h, m, s) = (secs / 3600, (secs / 60) % 60, secs % 60);
    Some(if milli > 0 { format!("PT{h:02}H{m:02}M{s:02}.{milli:03}S") } else { format!("PT{h:02}H{m:02}M{s:02}S") })
}

impl<'a> Doc<'a> {
    fn new(wb: &'a Workbook) -> Doc<'a> {
        let mut tables = Vec::new();
        for sheet in &wb.sheets {
            for t in &sheet.tables {
                tables.push(TableInfo {
                    name: t.name.clone(),
                    sheet: sheet.name.clone(),
                    columns: t.columns.iter().map(|c| c.name.clone()).collect(),
                    top: t.range.start.row,
                    left: t.range.start.col,
                    bottom: t.range.end.row,
                    header: t.header_row,
                    totals: t.totals_row,
                });
            }
        }
        Doc {
            wb,
            styles: CellStyles::new(wb),
            column_styles: Vec::new(),
            column_names: HashMap::new(),
            row_styles: Vec::new(),
            row_names: HashMap::new(),
            table_styles: Vec::new(),
            table_names: HashMap::new(),
            images: ImagePool::new(),
            tables,
            objects: Vec::new(),
            graphic_style_used: false,
        }
    }

    fn column_style(&mut self, width_px: f64, optimal: bool) -> String {
        let width = units::cm_from_px(width_px);
        let key = format!("{width}|{optimal}");
        if let Some(n) = self.column_names.get(&key) {
            return n.clone();
        }
        let name = format!("co{}", self.column_styles.len() + 1);
        let mut x = Xml::fragment();
        x.open("style:style").attr("style:name", &name).attr("style:family", "table-column");
        x.open("style:table-column-properties").attr("fo:break-before", "auto").attr("style:column-width", &width);
        x.attr("style:use-optimal-column-width", optimal);
        x.close();
        x.close();
        self.column_styles.push(x.finish().unwrap_or_default());
        self.column_names.insert(key, name.clone());
        name
    }

    fn row_style(&mut self, height_px: f64, optimal: bool) -> String {
        let height = units::cm_from_px(height_px);
        let key = format!("{height}|{optimal}");
        if let Some(n) = self.row_names.get(&key) {
            return n.clone();
        }
        let name = format!("ro{}", self.row_styles.len() + 1);
        let mut x = Xml::fragment();
        x.open("style:style").attr("style:name", &name).attr("style:family", "table-row");
        x.open("style:table-row-properties").attr("style:row-height", &height).attr("fo:break-before", "auto");
        x.attr("style:use-optimal-row-height", optimal);
        x.close();
        x.close();
        self.row_styles.push(x.finish().unwrap_or_default());
        self.row_names.insert(key, name.clone());
        name
    }

    fn table_style(&mut self, sheet: &Sheet) -> String {
        let display = sheet.visibility == Visibility::Visible;
        let tab = sheet.tab_color.as_ref().and_then(|c| c.resolve(&self.wb.theme)).map(units::hex_color);
        let key = format!("{display}|{}|{}", sheet.right_to_left, tab.as_deref().unwrap_or(""));
        if let Some(n) = self.table_names.get(&key) {
            return n.clone();
        }
        let name = format!("ta{}", self.table_styles.len() + 1);
        let mut x = Xml::fragment();
        x.open("style:style").attr("style:name", &name).attr("style:family", "table").attr("style:master-page-name", "Default");
        x.open("style:table-properties").attr("table:display", display);
        x.attr("style:writing-mode", if sheet.right_to_left { "rl-tb" } else { "lr-tb" });
        if let Some(t) = &tab {
            x.attr("tableooo:tab-color", t);
        }
        x.close();
        x.close();
        self.table_styles.push(x.finish().unwrap_or_default());
        self.table_names.insert(key, name.clone());
        name
    }

    fn slots<'s>(&self, sheet: &'s Sheet) -> Result<Rows<'s>, String> {
        let mut rows: Rows<'s> = BTreeMap::new();
        for (r, cell) in sheet.cells.iter() {
            let s = slot_at(&mut rows, r);
            s.cell = Some(cell);
            s.style = cell.style;
            if let Some(f) = &cell.formula
                && let Some(a) = f.array
                && a.start == r
            {
                s.matrix = Some((a.end.col - a.start.col + 1, a.end.row - a.start.row + 1));
            }
        }
        let cover = |range: RangeRef, origin: CellRef, rows_out: &mut Vec<CellRef>| {
            for row in range.start.row..=range.end.row {
                for col in range.start.col..=range.end.col {
                    if (CellRef::new(row, col)) != origin {
                        rows_out.push(CellRef::new(row, col));
                    }
                }
            }
        };
        let mut covered = Vec::new();
        for (anchor, range) in &sheet.spill_ranges {
            cover(*range, *anchor, &mut covered);
            if range.start != range.end {
                slot_at(&mut rows, *anchor).matrix = Some((range.end.col - range.start.col + 1, range.end.row - range.start.row + 1));
            }
        }
        for (r, cell) in sheet.cells.iter() {
            if let Some(f) = &cell.formula
                && let Some(a) = f.array
            {
                cover(a, a.start, &mut covered);
                if a.start != r {
                    covered.push(r);
                }
            }
        }
        for m in &sheet.merges {
            let area = u64::from(m.end.row - m.start.row + 1) * u64::from(m.end.col - m.start.col + 1);
            if area > MAX_MERGE_CELLS {
                return Err(format!("sheet {}: the merged range {} is too large to save as ODS", sheet.name, m.start.a1() + ":" + &m.end.a1()));
            }
            if area > 1 {
                slot_at(&mut rows, m.start).span = Some((m.end.col - m.start.col + 1, m.end.row - m.start.row + 1));
                let mut cells = Vec::new();
                cover(*m, m.start, &mut cells);
                covered.extend(cells);
            }
        }
        for r in covered {
            slot_at(&mut rows, r).covered = true;
        }
        for (r, v) in &sheet.spill {
            let s = slot_at(&mut rows, *r);
            if s.cell.is_none() {
                s.spilled = Some(v);
            }
        }
        for (r, c) in &sheet.comments {
            slot_at(&mut rows, *r).comment = Some(c);
        }
        for (r, l) in &sheet.hyperlinks {
            slot_at(&mut rows, *r).link = Some(l);
        }
        Ok(rows)
    }

    /// Writes one value cell or covered cell.
    fn write_cell(&mut self, x: &mut Xml, at: CellRef, slot: &Slot<'_>, tables: &[TableInfo]) -> Result<(), String> {
        let (style_name, data) = self.styles.name_of(slot.style)?;
        x.open(if slot.covered { "table:covered-table-cell" } else { "table:table-cell" });
        x.attr_opt("table:style-name", style_name.as_deref());
        if let Some((cols, rows)) = slot.span {
            if cols > 1 {
                x.attr("table:number-columns-spanned", cols);
            }
            if rows > 1 {
                x.attr("table:number-rows-spanned", rows);
            }
        }
        if let Some((cols, rows)) = slot.matrix {
            x.attr("table:number-matrix-columns-spanned", cols).attr("table:number-matrix-rows-spanned", rows);
        }
        let value = slot.cell.map(|c| &c.value).or(slot.spilled);
        let formula = slot.cell.and_then(|c| c.formula.as_ref()).filter(|f| f.array.is_none_or(|a| a.start == at));
        if let Some(f) = formula {
            let translated = Translator { tables, row: at.row }.translate(&f.text);
            x.attr("table:formula", format!("of:={translated}"));
        }
        let style = self.wb.styles.get(slot.style);
        let kind = data.as_ref().map(|d| d.kind.clone());
        let display = match value {
            Some(v) => {
                let fmt = NumberFormat::parse_cached(style.num_fmt.as_str());
                format_value(v, &fmt, self.wb.date_system).text
            }
            None => String::new(),
        };
        let mut paragraph = true;
        match value {
            Some(Value::Number(n)) if n.is_finite() => {
                let sys = self.wb.date_system;
                let typed = match &kind {
                    Some(Kind::Date) => iso_date(*n, sys).map(|d| ("date", "office:date-value", d)),
                    Some(Kind::Time) => iso_duration(*n).map(|d| ("time", "office:time-value", d)),
                    Some(Kind::Percentage) => Some(("percentage", "office:value", units::number(*n))),
                    Some(Kind::Currency(_)) => Some(("currency", "office:value", units::number(*n))),
                    _ => None,
                };
                let (vtype, attr, text) = typed.unwrap_or(("float", "office:value", units::number(*n)));
                x.attr("office:value-type", vtype).attr(attr, text);
                if let Some(Kind::Currency(code)) = &kind
                    && vtype == "currency"
                {
                    x.attr("office:currency", code);
                }
            }
            Some(Value::Text(t)) => {
                x.attr("office:value-type", "string");
                if formula.is_some() {
                    x.attr("office:string-value", t.as_ref());
                }
            }
            Some(Value::Bool(b)) => {
                x.attr("office:value-type", "boolean").attr("office:boolean-value", b);
            }
            Some(Value::Error(_)) => {
                x.attr("office:value-type", "string").attr("office:string-value", "").attr("calcext:value-type", "error");
            }
            Some(Value::Array(a)) => {
                let first = a.data.first();
                match first {
                    Some(Value::Number(n)) if n.is_finite() => {
                        x.attr("office:value-type", "float").attr("office:value", units::number(*n));
                    }
                    Some(Value::Text(_)) => {
                        x.attr("office:value-type", "string");
                    }
                    Some(Value::Bool(b)) => {
                        x.attr("office:value-type", "boolean").attr("office:boolean-value", b);
                    }
                    _ => paragraph = false,
                }
            }
            Some(Value::Number(_)) | Some(Value::Empty) | None => {
                if formula.is_some() {
                    x.attr("office:value-type", "string").attr("office:string-value", "");
                }
                paragraph = false;
            }
        }
        if let Some(c) = slot.comment {
            write_annotation(x, c);
        }
        let link = slot.link.map(href);
        let shown = match value {
            Some(Value::Error(e)) => e.to_string(),
            Some(Value::Array(a)) => a.data.first().map(|v| format_value(v, &NumberFormat::parse_cached(style.num_fmt.as_str()), self.wb.date_system).text).unwrap_or_default(),
            _ => display,
        };
        if paragraph || link.is_some() {
            let text = if shown.is_empty() { slot.link.map(|l| l.target.clone()).unwrap_or_default() } else { shown };
            write_paragraphs(x, &text, link.as_deref());
        }
        x.close();
        Ok(())
    }
}

/// Consecutive rows with no cells and the same look, written as one repeated row.
struct EmptyRun {
    last_row: u32,
    style: String,
    default_cell: Option<String>,
    visibility: Option<&'static str>,
    count: u32,
}

fn flush_empty_rows(x: &mut Xml, run: Option<EmptyRun>, used_cols: u32) {
    let Some(run) = run else { return };
    x.open("table:table-row").attr("table:style-name", run.style);
    x.attr_opt("table:visibility", run.visibility);
    x.attr_opt("table:default-cell-style-name", run.default_cell.as_deref());
    if run.count > 1 {
        x.attr("table:number-rows-repeated", run.count);
    }
    x.open("table:table-cell");
    if used_cols > 1 {
        x.attr("table:number-columns-repeated", used_cols);
    }
    x.close();
    x.close();
}

fn write_annotation(x: &mut Xml, c: &Comment) {
    x.open("office:annotation").attr("office:display", c.visible);
    if !c.author.is_empty() {
        x.leaf("dc:creator", &c.author);
    }
    if let Some(d) = c.dates.first().filter(|d| d.len() >= 10 && d.as_bytes()[4] == b'-' && d.as_bytes()[7] == b'-') {
        x.leaf("dc:date", d.trim_end_matches('Z'));
    }
    let mut body = c.text.clone();
    for (author, reply) in &c.replies {
        body.push('\n');
        body.push_str(&format!("{author}: {reply}"));
    }
    write_paragraphs(x, &body, None);
    x.close();
}

fn defined_name(x: &mut Xml, n: &DefinedName, wb: &Workbook, tables: &[TableInfo]) {
    let base = wb.sheets.first().map_or("Sheet1", |s| s.name.as_str());
    match plain_range(&n.formula) {
        Some((sheet, from, to)) => {
            let address = range_address(&sheet, &from, to.as_deref());
            let base_cell = range_address(&sheet, &from, None);
            x.open("table:named-range").attr("table:name", &n.name).attr("table:base-cell-address", base_cell);
            x.attr("table:cell-range-address", address);
            x.close();
        }
        None => {
            let scope_sheet = n.scope.and_then(|i| wb.sheets.get(i)).map_or(base, |s| s.name.as_str());
            let expression = Translator { tables, row: 0 }.translate(&n.formula);
            x.open("table:named-expression").attr("table:name", &n.name).attr("table:expression", format!("of:={expression}"));
            x.attr("table:base-cell-address", range_address(scope_sheet, "$A$1", None));
            x.close();
        }
    }
}

fn is_internal_name(n: &DefinedName) -> bool {
    n.name.starts_with("_xlnm.") || n.name.starts_with("_xlfn.") || n.name.starts_with("_xlpm.")
}

impl<'a> Doc<'a> {
    fn write_columns(&mut self, x: &mut Xml, sheet: &Sheet, used_cols: u32) -> Result<(), String> {
        let mut run: Option<(String, bool, Option<String>, u32)> = None;
        let emit = |x: &mut Xml, run: &(String, bool, Option<String>, u32)| {
            x.open("table:table-column").attr("table:style-name", &run.0);
            if run.1 {
                x.attr("table:visibility", "collapse");
            }
            x.attr_opt("table:default-cell-style-name", run.2.as_deref());
            if run.3 > 1 {
                x.attr("table:number-columns-repeated", run.3);
            }
            x.close();
        };
        for col in 0..used_cols {
            let info = sheet.cols.get(&col);
            let hidden = info.is_some_and(|i| i.hidden);
            let width = info.and_then(|i| i.size).unwrap_or(sheet.default_col_width);
            let style = self.column_style(f64::from(width), info.is_none_or(|i| i.size.is_none()));
            let default_style = match info.and_then(|i| i.style) {
                Some(id) => self.styles.name_of(id)?.0,
                None => None,
            };
            match &mut run {
                Some(r) if r.0 == style && r.1 == hidden && r.2 == default_style => r.3 += 1,
                _ => {
                    if let Some(r) = run.take() {
                        emit(x, &r);
                    }
                    run = Some((style, hidden, default_style, 1));
                }
            }
        }
        if let Some(r) = run {
            emit(x, &r);
        }
        Ok(())
    }

    fn write_rows(&mut self, x: &mut Xml, sheet: &Sheet, rows: &Rows<'_>, used_cols: u32, tables: &[TableInfo]) -> Result<(), String> {
        let mut interesting: Vec<u32> = rows.keys().copied().collect();
        interesting.extend(sheet.rows.keys().copied());
        interesting.sort_unstable();
        interesting.dedup();
        let mut next_row = 0u32;
        let mut pending: Option<EmptyRun> = None;
        for row in interesting {
            if row > next_row {
                flush_empty_rows(x, pending.take(), used_cols);
                let style = self.row_style(f64::from(sheet.default_row_height), true);
                let gap = EmptyRun { last_row: row - 1, style, default_cell: None, visibility: None, count: row - next_row };
                flush_empty_rows(x, Some(gap), used_cols);
            }
            let info = sheet.rows.get(&row);
            let height = info.and_then(|i| i.size).unwrap_or(sheet.default_row_height);
            let style = self.row_style(f64::from(height), info.is_none_or(|i| i.size.is_none()));
            let hidden = info.is_some_and(|i| i.hidden);
            let visibility = hidden.then(|| if sheet.is_row_filtered(row) { "filter" } else { "collapse" });
            let default_cell = match info.and_then(|i| i.style) {
                Some(id) => self.styles.name_of(id)?.0,
                None => None,
            };
            match rows.get(&row) {
                None => match &mut pending {
                    Some(run) if run.last_row + 1 == row && run.style == style && run.default_cell == default_cell && run.visibility == visibility => {
                        run.last_row = row;
                        run.count += 1;
                    }
                    _ => {
                        flush_empty_rows(x, pending.take(), used_cols);
                        pending = Some(EmptyRun { last_row: row, style, default_cell, visibility, count: 1 });
                    }
                },
                Some(slots) => {
                    flush_empty_rows(x, pending.take(), used_cols);
                    x.open("table:table-row").attr("table:style-name", style);
                    x.attr_opt("table:visibility", visibility);
                    x.attr_opt("table:default-cell-style-name", default_cell.as_deref());
                    self.write_row_cells(x, row, slots, tables)?;
                    x.close();
                }
            }
            next_row = row + 1;
        }
        flush_empty_rows(x, pending.take(), used_cols);
        Ok(())
    }

    fn write_row_cells(&mut self, x: &mut Xml, row: u32, slots: &BTreeMap<u32, Slot<'_>>, tables: &[TableInfo]) -> Result<(), String> {
        let mut next_col = 0u32;
        let mut empty_run: Option<(Option<String>, u32)> = None;
        let flush_empty = |x: &mut Xml, run: &mut Option<(Option<String>, u32)>| {
            if let Some((style, count)) = run.take() {
                x.open("table:table-cell");
                x.attr_opt("table:style-name", style.as_deref());
                if count > 1 {
                    x.attr("table:number-columns-repeated", count);
                }
                x.close();
            }
        };
        for (col, slot) in slots {
            if *col > next_col {
                flush_empty(x, &mut empty_run);
                x.open("table:table-cell");
                if col - next_col > 1 {
                    x.attr("table:number-columns-repeated", col - next_col);
                }
                x.close();
            }
            let plain_empty = !slot.covered
                && slot.span.is_none()
                && slot.matrix.is_none()
                && slot.comment.is_none()
                && slot.link.is_none()
                && slot.spilled.is_none()
                && slot.cell.is_none_or(|c| c.formula.is_none() && matches!(c.value, Value::Empty));
            if plain_empty {
                let name = self.styles.name_of(slot.style)?.0;
                match &mut empty_run {
                    Some((s, count)) if *s == name && next_col == *col => *count += 1,
                    _ => {
                        flush_empty(x, &mut empty_run);
                        empty_run = Some((name, 1));
                    }
                }
            } else {
                flush_empty(x, &mut empty_run);
                self.write_cell(x, CellRef::new(row, *col), slot, tables)?;
            }
            next_col = col + 1;
        }
        flush_empty(x, &mut empty_run);
        Ok(())
    }

    fn write_sheet(&mut self, x: &mut Xml, index: usize, sheet: &Sheet) -> Result<(), String> {
        let rows = self.slots(sheet)?;
        let mut used_cols = rows.values().filter_map(|r| r.keys().next_back()).max().map_or(1, |c| c + 1);
        if let Some(c) = sheet.cols.keys().next_back() {
            used_cols = used_cols.max(c + 1);
        }
        let style = self.table_style(sheet);
        x.open("table:table").attr("table:name", &sheet.name).attr("table:style-name", style);
        let tables = self.tables.clone();
        self.write_shapes(x, index, sheet)?;
        self.write_columns(x, sheet, used_cols)?;
        self.write_rows(x, sheet, &rows, used_cols, &tables)?;
        let scoped: Vec<&DefinedName> = self.wb.names.iter().filter(|n| n.scope == Some(index) && !is_internal_name(n)).collect();
        if !scoped.is_empty() {
            x.open("table:named-expressions");
            for n in scoped {
                defined_name(x, n, self.wb, &tables);
            }
            x.close();
        }
        x.close();
        Ok(())
    }

    fn write_shapes(&mut self, x: &mut Xml, index: usize, sheet: &Sheet) -> Result<(), String> {
        if sheet.images.is_empty() && sheet.charts.is_empty() {
            return Ok(());
        }
        x.open("table:shapes");
        let mut z = 0;
        for image in &sheet.images {
            let Some(path) = self.images.add(&image.data) else { continue };
            self.graphic_style_used = true;
            let (left, top) = (sheet.col_left(image.anchor.cell.col) + f64::from(image.anchor.dx), sheet.row_top(image.anchor.cell.row) + f64::from(image.anchor.dy));
            x.open("draw:frame").attr("draw:style-name", "gr1").attr("draw:z-index", z).attr("draw:layer", "layout");
            x.attr("svg:width", units::cm_from_px(f64::from(image.anchor.width))).attr("svg:height", units::cm_from_px(f64::from(image.anchor.height)));
            x.attr("svg:x", units::cm_from_px(left)).attr("svg:y", units::cm_from_px(top));
            x.open("draw:image").attr("xlink:href", path).attr("xlink:type", "simple").attr("xlink:show", "embed").attr("xlink:actuate", "onLoad");
            x.close();
            if !image.alt.is_empty() {
                x.leaf("svg:desc", &image.alt);
            }
            x.close();
            z += 1;
        }
        for c in &sheet.charts {
            let Some(object) = chart::build(self.wb, index, sheet, c, self.objects.len() + 1)? else { continue };
            self.graphic_style_used = true;
            let (left, top) = (sheet.col_left(c.anchor.cell.col) + f64::from(c.anchor.dx), sheet.row_top(c.anchor.cell.row) + f64::from(c.anchor.dy));
            x.open("draw:frame").attr("draw:style-name", "gr1").attr("draw:z-index", z).attr("draw:layer", "layout");
            x.attr("svg:width", units::cm_from_px(f64::from(c.anchor.width))).attr("svg:height", units::cm_from_px(f64::from(c.anchor.height)));
            x.attr("svg:x", units::cm_from_px(left)).attr("svg:y", units::cm_from_px(top));
            x.open("draw:object").attr("xlink:href", format!("./{}", object.dir)).attr("xlink:type", "simple").attr("xlink:show", "embed").attr("xlink:actuate", "onLoad");
            x.close();
            x.close();
            self.objects.push(object);
            z += 1;
        }
        x.close();
        Ok(())
    }

    fn write_database_ranges(&self, x: &mut Xml) {
        let mut any = false;
        let mut n = 0;
        for sheet in &self.wb.sheets {
            let named = sheet.tables.iter().map(|t| (t.name.clone(), t.range, t.header_row, true));
            let anon = sheet.autofilter.iter().map(|a| {
                n += 1;
                (format!("__Anonymous_Sheet_DB__{n}"), a.range, true, true)
            });
            for (name, range, header, buttons) in named.chain(anon) {
                if !any {
                    x.open("table:database-ranges");
                    any = true;
                }
                x.open("table:database-range").attr("table:name", name).attr("table:target-range-address", range_text(&sheet.name, range));
                x.attr("table:display-filter-buttons", buttons).attr("table:contains-header", header);
                x.close();
            }
        }
        if any {
            x.close();
        }
    }
}

fn root(x: &mut Xml, name: &str) {
    x.open(name);
    for (k, v) in NAMESPACES {
        x.attr(k, v);
    }
    x.attr("xmlns:tableooo", "http://openoffice.org/2009/table");
    x.attr("office:version", ODF_VERSION);
}

fn write_graphic_styles(x: &mut Xml) {
    x.open("style:style").attr("style:name", "gr1").attr("style:family", "graphic").attr("style:parent-style-name", "Default");
    x.open("style:graphic-properties").attr("draw:stroke", "none").attr("draw:fill", "none").attr("draw:fill-color", "#ffffff");
    x.attr("style:run-through", "foreground").attr("style:wrap", "run-through").attr("style:vertical-pos", "top").attr("style:horizontal-pos", "left");
    x.attr("style:vertical-rel", "paragraph").attr("style:horizontal-rel", "paragraph").attr("draw:ole-draw-aspect", "1");
    x.close();
    x.close();
}

fn content_xml(doc: &mut Doc<'_>) -> Result<String, String> {
    let mut body = Xml::fragment();
    body.open("office:body").open("office:spreadsheet");
    for (i, sheet) in doc.wb.sheets.iter().enumerate() {
        doc.write_sheet(&mut body, i, sheet)?;
    }
    let tables = doc.tables.clone();
    let global: Vec<&DefinedName> = doc.wb.names.iter().filter(|n| n.scope.is_none() && !is_internal_name(n)).collect();
    if !global.is_empty() {
        body.open("table:named-expressions");
        for n in global {
            defined_name(&mut body, n, doc.wb, &tables);
        }
        body.close();
    }
    doc.write_database_ranges(&mut body);
    body.close();
    body.close();
    let body = body.finish()?;

    let mut x = Xml::new();
    root(&mut x, "office:document-content");
    x.open("office:scripts");
    x.close();
    write_font_faces(&mut x, &doc.styles.fonts);
    x.open("office:automatic-styles");
    for m in doc.column_styles.iter().chain(&doc.row_styles).chain(&doc.table_styles) {
        x.raw(m);
    }
    doc.styles.data.write(&mut x);
    doc.styles.write(&mut x);
    if doc.graphic_style_used {
        write_graphic_styles(&mut x);
    }
    x.close();
    x.raw(&body);
    x.close();
    x.finish()
}

fn styles_xml(doc: &mut Doc<'_>) -> Result<String, String> {
    let default = doc.styles.default_style()?;
    let mut x = Xml::new();
    root(&mut x, "office:document-styles");
    write_font_faces(&mut x, &doc.styles.fonts);
    x.open("office:styles");
    x.open("style:default-style").attr("style:family", "table-cell");
    x.close();
    x.raw(&default);
    x.open("style:style").attr("style:name", "Default").attr("style:family", "graphic");
    x.close();
    x.close();
    x.open("office:automatic-styles");
    x.open("style:page-layout").attr("style:name", "Mpm1");
    x.open("style:page-layout-properties").attr("fo:page-width", "21cm").attr("fo:page-height", "29.7cm").attr("style:print-orientation", "portrait");
    x.attr("fo:margin-top", "2cm").attr("fo:margin-bottom", "2cm").attr("fo:margin-left", "2cm").attr("fo:margin-right", "2cm");
    x.close();
    x.close();
    x.close();
    x.open("office:master-styles");
    x.open("style:master-page").attr("style:name", "Default").attr("style:page-layout-name", "Mpm1");
    x.close();
    x.close();
    x.close();
    x.finish()
}

/// The workbook as the bytes of an `.ods` package.
pub fn write_ods(wb: &Workbook) -> Result<Vec<u8>, String> {
    if wb.sheets.is_empty() {
        return Err("the workbook has no sheets".into());
    }
    let mut doc = Doc::new(wb);
    let content = content_xml(&mut doc)?;
    let styles = styles_xml(&mut doc)?;
    let meta = Meta {
        title: wb.props.title.clone(),
        subject: wb.props.subject.clone(),
        author: wb.props.author.clone(),
        keywords: wb.props.keywords.clone(),
        description: wb.props.description.clone(),
        generator: GENERATOR.into(),
    }
    .to_xml()?;
    let mut pkg = Package::new(MIMETYPE);
    pkg.add("content.xml", "text/xml", content.into_bytes());
    pkg.add("styles.xml", "text/xml", styles.into_bytes());
    pkg.add("meta.xml", "text/xml", meta.into_bytes());
    pkg.add("settings.xml", "text/xml", settings::settings_xml(wb)?.into_bytes());
    pkg.add_pictures(&doc.images);
    for object in &doc.objects {
        pkg.add_directory(&format!("{}/", object.dir), "application/vnd.oasis.opendocument.chart");
        pkg.add(&format!("{}/content.xml", object.dir), "text/xml", object.content.clone().into_bytes());
    }
    pkg.finish()
}
