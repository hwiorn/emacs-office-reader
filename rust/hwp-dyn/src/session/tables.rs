//! Table commands: rows and columns, cell blocks, merge/split, properties,
//! borders, transposed copy, formulas and number separators.

use rhwp::native_host::commands::NativeEditCommand;
use rhwp::DocumentCore;
use serde_json::{json, Map, Value};

use office_common::json::param_u64;

use super::ops::{cell_position, parse_json, table_of, Done, Site, TableTarget};
use super::{EditResult, HwpSession};

fn engine<T>(result: Result<T, rhwp::HwpError>) -> Result<T, String> {
    result.map_err(|err| err.to_string())
}

fn u16_param(params: &Map<String, Value>, key: &str, default: u64) -> Result<u16, String> {
    u16::try_from(param_u64(params, key, default)?).map_err(|_| format!("parameter `{key}` is too large"))
}

fn bool_param(params: &Map<String, Value>, key: &str, default: bool) -> bool {
    params.get(key).and_then(Value::as_bool).unwrap_or(default)
}

/// Caret in the cell at (`row`, `col`) of the table `site` is in, if there is one.
fn caret_cell(core: &DocumentCore, site: &Site, row: u16, col: u16) -> Option<rhwp::document_core::native_interaction::NativeTextPosition> {
    cell_position(core, &site.focus, row, col)
}

fn done_at(core: &DocumentCore, site: &Site, raw: &str, row: u16, col: u16) -> Result<Done, String> {
    let done = Done::json(raw)?;
    Ok(match caret_cell(core, site, row, col) {
        Some(caret) => done.at(caret),
        None => done,
    })
}

/// Cell text as a number, if it is one (`1,234.5`, `-7`).
fn number_text(text: &str) -> Option<(bool, String, String)> {
    let trimmed = text.trim();
    let (sign, rest) = match trimmed.strip_prefix('-') {
        Some(rest) => ("-", rest),
        None => ("", trimmed),
    };
    let (integer, fraction) = match rest.split_once('.') {
        Some((integer, fraction)) => (integer, format!(".{fraction}")),
        None => (rest, String::new()),
    };
    let digits: String = integer.chars().filter(|c| *c != ',').collect();
    if digits.is_empty() || !digits.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    if !fraction.is_empty() && !fraction[1..].chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    Some((integer.contains(','), format!("{sign}{digits}"), fraction))
}

fn with_separators(signed_digits: &str) -> String {
    let (sign, digits) = match signed_digits.strip_prefix('-') {
        Some(digits) => ("-", digits),
        None => ("", signed_digits),
    };
    let mut out = String::new();
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i) % 3 == 0 {
            out.push(',');
        }
        out.push(c);
    }
    format!("{sign}{out}")
}

impl HwpSession {
    pub(super) fn insert_row_at_caret(&mut self, label: &str, below: bool) -> Result<EditResult, String> {
        self.insert_rows(label, below, 1)
    }

    fn insert_rows(&mut self, label: &str, below: bool, count: u16) -> Result<EditResult, String> {
        self.structural(label, |core, site| {
            let t = TableTarget::of(core, site)?;
            let at = if below { t.range.2 } else { t.range.0 };
            let mut raw = String::new();
            for _ in 0..count {
                raw = engine(core.insert_table_row_by_path_native(t.section, t.parent, &t.path, at, below))?;
            }
            let shifted = if below { t.range.0 } else { t.range.0 + count };
            done_at(core, site, &raw, shifted, t.range.1)
        })
    }

    pub(super) fn insert_column_at_caret(&mut self, label: &str, right: bool) -> Result<EditResult, String> {
        self.insert_columns(label, right, 1)
    }

    fn insert_columns(&mut self, label: &str, right: bool, count: u16) -> Result<EditResult, String> {
        self.structural(label, |core, site| {
            let t = TableTarget::of(core, site)?;
            let at = if right { t.range.3 } else { t.range.1 };
            let mut raw = String::new();
            for _ in 0..count {
                raw = engine(core.insert_table_column_by_path_native(t.section, t.parent, &t.path, at, right))?;
            }
            let shifted = if right { t.range.1 } else { t.range.1 + count };
            done_at(core, site, &raw, t.range.0, shifted)
        })
    }

    pub(super) fn delete_rows_at_caret(&mut self, label: &str) -> Result<EditResult, String> {
        self.structural(label, |core, site| {
            let t = TableTarget::of(core, site)?;
            let mut raw = String::new();
            for row in (t.range.0..=t.range.2).rev() {
                raw = engine(core.delete_table_row_by_path_native(t.section, t.parent, &t.path, row))?;
            }
            let (table, _) = table_of(core, &site.focus)?;
            let row = t.range.0.min(table.row_count.saturating_sub(1));
            done_at(core, site, &raw, row, t.range.1.min(table.col_count.saturating_sub(1)))
        })
    }

    pub(super) fn delete_columns_at_caret(&mut self, label: &str) -> Result<EditResult, String> {
        self.structural(label, |core, site| {
            let t = TableTarget::of(core, site)?;
            let mut raw = String::new();
            for col in (t.range.1..=t.range.3).rev() {
                raw = engine(core.delete_table_column_by_path_native(t.section, t.parent, &t.path, col))?;
            }
            let (table, _) = table_of(core, &site.focus)?;
            let col = t.range.1.min(table.col_count.saturating_sub(1));
            done_at(core, site, &raw, t.range.0.min(table.row_count.saturating_sub(1)), col)
        })
    }

    /// Tab in the last cell: append a row and move into its first cell.
    pub(super) fn append_row_after_last_cell(&mut self) -> Result<EditResult, String> {
        self.structural("Insert Row Below", |core, site| {
            let t = TableTarget::of(core, site)?;
            let last = t.rows - 1;
            let raw = engine(core.insert_table_row_by_path_native(t.section, t.parent, &t.path, last, true))?;
            done_at(core, site, &raw, last + 1, 0)
        })
    }

    fn format_cells(&mut self, label: &str, scope: &str, properties: Map<String, Value>) -> Result<EditResult, String> {
        let selection = self.cell_selection()?;
        let command: NativeEditCommand = serde_json::from_value(json!({
            "command": "formatTableCells",
            "selection": selection,
            "borderScope": scope,
            "properties": properties,
        }))
        .map_err(|err| format!("cell formatting request: {err}"))?;
        self.native(label, command)
    }

    fn table_properties_toggle_caption(&mut self) -> Result<EditResult, String> {
        self.structural("Table Caption", |core, site| {
            let t = TableTarget::of(core, site)?;
            let current = parse_json(&engine(core.get_table_properties_by_path_native(t.section, t.parent, &t.path))?)?;
            let has = current.get("hasCaption").and_then(Value::as_bool).unwrap_or(false);
            let raw = engine(core.set_table_properties_by_path_native(
                t.section,
                t.parent,
                &t.path,
                &json!({ "hasCaption": !has }).to_string(),
            ))?;
            Done::json(&raw)
        })
    }

    /// Where a block calculation writes its result: below the block at its
    /// last column, else right of the block on its last row.
    fn calculation_cell(core: &DocumentCore, t: &TableTarget, site: &Site) -> Result<usize, String> {
        let (table, _) = table_of(core, &site.focus)?;
        let (_, _, end_row, end_col) = t.range;
        let below = (end_row + 1 < table.row_count).then(|| table.cell_index_at(end_row + 1, end_col)).flatten();
        let right = (end_col + 1 < table.col_count).then(|| table.cell_index_at(end_row, end_col + 1)).flatten();
        below
            .or(right)
            .ok_or_else(|| "there is no cell below or beside the block to hold the result".to_string())
    }

    fn block_calculation(&mut self, label: &str, formula: impl FnOnce(&str) -> String, format: &str) -> Result<EditResult, String> {
        let format = format.to_string();
        self.structural(label, move |core, site| {
            let t = TableTarget::of(core, site)?;
            t.require_top_level("a table calculation")?;
            let (sr, sc, er, ec) = t.range;
            let reference = format!("{}{}:{}{}", column_name(sc), sr + 1, column_name(ec), er + 1);
            let destination = Self::calculation_cell(core, &t, site)?;
            let raw = engine(core.set_table_cell_formula(
                t.section,
                t.parent,
                t.control,
                destination,
                &formula(&reference),
                &format,
            ))?;
            Done::json(&raw)
        })
    }

    /// Remember the block to copy transposed; the copy itself runs at paste time.
    fn transpose_copy(&mut self) -> Result<EditResult, String> {
        let site = self.site()?;
        let t = TableTarget::of(self.core(), &site)?;
        t.require_top_level("a transposed copy")?;
        self.transpose_source = Some((t.section, t.parent, t.control, t.range));
        self.result(false, Vec::new())
    }

    fn transpose_paste(&mut self) -> Result<EditResult, String> {
        let (section, parent, control, (sr, sc, er, ec)) = self
            .transpose_source
            .ok_or("copy a block with Copy Transposed first")?;
        self.structural("Paste Transposed", move |core, site| {
            let t = TableTarget::of(core, site)?;
            t.require_top_level("pasting transposed cells")?;
            engine(core.copy_table_cells_transposed_native(section, parent, control, sr, sc, er, ec))?;
            let (table, cell) = table_of(core, &site.focus)?;
            let (row, col) = (table.cells[cell].row, table.cells[cell].col);
            Done::json(&engine(core.paste_table_cells_transposed_native(t.section, t.parent, t.control, row, col))?)
        })
    }

    fn separators(&mut self, label: &str, mode: &'static str) -> Result<EditResult, String> {
        self.structural(label, move |core, site| {
            let t = TableTarget::of(core, site)?;
            let (table, _) = table_of(core, &site.focus)?;
            let mut edits = Vec::new();
            for row in t.range.0..=t.range.2 {
                for col in t.range.1..=t.range.3 {
                    let Some(index) = table.cell_index_at(row, col) else { continue };
                    let Some(paragraph) = table.cells[index].paragraphs.first() else { continue };
                    if let Some((has, digits, fraction)) = number_text(&paragraph.text) {
                        edits.push((index, paragraph.text.chars().count(), has, digits, fraction));
                    }
                }
            }
            if edits.is_empty() {
                return Err("the selected cells hold no numbers".into());
            }
            let add = match mode {
                "add" => true,
                "remove" => false,
                _ => edits.iter().any(|(_, _, has, _, _)| !has),
            };
            let mut changed = 0;
            for (index, length, has, digits, fraction) in edits {
                if has == add {
                    continue;
                }
                let text = if add { format!("{}{fraction}", with_separators(&digits)) } else { format!("{digits}{fraction}") };
                let mut path = t.path.clone();
                if let Some(leaf) = path.last_mut() {
                    *leaf = (leaf.0, index, 0);
                }
                engine(core.delete_text_in_cell_by_path(t.section, t.parent, &path, 0, length))?;
                engine(core.insert_text_in_cell_by_path(t.section, t.parent, &path, 0, &text))?;
                changed += 1;
            }
            Ok(Done { value: json!({ "cellsChanged": changed }), caret: None })
        })
    }

    /// Run a `table:` engine command, or `None` when `id` is not one.
    pub(super) fn execute_table(&mut self, id: &str, params: &Map<String, Value>) -> Option<Result<EditResult, String>> {
        let result = match id {
            "table:insert-row-col" => (|| {
                let count = u16_param(params, "count", 1)?.max(1);
                let after = bool_param(params, "after", true);
                match params.get("kind").and_then(Value::as_str).unwrap_or("row") {
                    "row" => self.insert_rows(if after { "Insert Rows Below" } else { "Insert Rows Above" }, after, count),
                    "column" => self.insert_columns(if after { "Insert Columns Right" } else { "Insert Columns Left" }, after, count),
                    other => Err(format!("parameter `kind` must be row or column, not `{other}`")),
                }
            })(),
            "table:delete-row-col" => match params.get("kind").and_then(Value::as_str).unwrap_or("row") {
                "row" => self.delete_rows_at_caret("Delete Rows"),
                "column" => self.delete_columns_at_caret("Delete Columns"),
                other => Err(format!("parameter `kind` must be row or column, not `{other}`")),
            },
            "table:cell-merge" => self.structural("Merge Cells", |core, site| {
                let t = TableTarget::of(core, site)?;
                if t.single_cell() {
                    return Err("select two or more cells (F5, then Shift+arrows) to merge".into());
                }
                let (sr, sc, er, ec) = t.range;
                let raw = engine(core.merge_table_cells_by_path_native(t.section, t.parent, &t.path, sr, sc, er, ec))?;
                done_at(core, site, &raw, sr, sc)
            }),
            "table:cell-split" => (|| {
                let rows = u16_param(params, "rows", 1)?.max(1);
                let cols = u16_param(params, "columns", 2)?.max(1);
                let equal = bool_param(params, "equal_row_height", true);
                let merge_first = bool_param(params, "merge_first", false);
                self.structural("Split Cells", move |core, site| {
                    let t = TableTarget::of(core, site)?;
                    let (sr, sc, er, ec) = t.range;
                    let raw = if t.single_cell() {
                        engine(core.split_table_cell_into_by_path_native(
                            t.section, t.parent, &t.path, sr, sc, rows, cols, equal, merge_first,
                        ))?
                    } else {
                        engine(core.split_table_cells_in_range_by_path_native(
                            t.section, t.parent, &t.path, sr, sc, er, ec, rows, cols, equal,
                        ))?
                    };
                    done_at(core, site, &raw, sr, sc)
                })
            })(),
            "table:cell-props" => match params.get("properties").and_then(Value::as_object) {
                Some(properties) => self.format_cells("Cell Properties", "each", properties.clone()),
                None => Err("parameter `properties` (an object of cell properties) is required".into()),
            },
            "table:border-each" | "table:border-one" => match params.get("properties").and_then(Value::as_object) {
                Some(properties) => {
                    let (label, scope) = if id == "table:border-each" {
                        ("Borders (each cell)", "each")
                    } else {
                        ("Borders (as one cell)", "asOne")
                    };
                    self.format_cells(label, scope, properties.clone())
                }
                None => Err("parameter `properties` (border and fill settings) is required".into()),
            },
            "table:transpose-copy" => self.transpose_copy(),
            "table:transpose-paste" => self.transpose_paste(),
            "table:split" => self.structural("Split Table", |core, site| {
                let t = TableTarget::of(core, site)?;
                t.require_top_level("splitting a table")?;
                let (table, cell) = table_of(core, &site.focus)?;
                let row = table.cells[cell].row;
                Done::json(&engine(core.split_table_native(t.section, t.parent, t.control, row))?)
            }),
            "table:attach" => self.structural("Attach Tables", |core, site| {
                let t = TableTarget::of(core, site)?;
                t.require_top_level("attaching tables")?;
                Done::json(&engine(core.merge_table_with_next_native(t.section, t.parent, t.control))?)
            }),
            "table:caption-toggle" => self.table_properties_toggle_caption(),
            "table:cell-height-equal" | "table:cell-width-equal" => {
                let height = id == "table:cell-height-equal";
                self.structural(if height { "Distribute Rows" } else { "Distribute Columns" }, move |core, site| {
                    let t = TableTarget::of(core, site)?;
                    t.require_top_level("distributing cell sizes")?;
                    let axis = if height { rhwp::model::table::CellSizeAxis::Height } else { rhwp::model::table::CellSizeAxis::Width };
                    let block = if t.single_cell() { (0, 0, t.rows - 1, t.cols - 1) } else { t.range };
                    Done::json(&engine(core.equalize_table_cell_sizes_native(t.section, t.parent, t.control, block, axis))?)
                })
            }
            "table:formula" => (|| {
                let formula = params.get("formula").and_then(Value::as_str).ok_or("parameter `formula` is required")?.to_string();
                let format = params.get("format").and_then(Value::as_str).unwrap_or("%g").to_string();
                self.structural("Cell Formula", move |core, site| {
                    let t = TableTarget::of(core, site)?;
                    t.require_top_level("a cell formula")?;
                    Done::json(&engine(core.set_table_cell_formula(t.section, t.parent, t.control, t.cell, &formula, &format))?)
                })
            })(),
            "table:block-formula" => (|| {
                let formula = params.get("formula").and_then(Value::as_str).ok_or("parameter `formula` is required")?.to_string();
                let format = params.get("format").and_then(Value::as_str).unwrap_or("%g").to_string();
                self.block_calculation("Block Formula", move |_| formula, &format)
            })(),
            "table:block-sum" => self.block_calculation("Block Sum", |r| format!("=SUM({r})"), "%g"),
            "table:block-avg" => self.block_calculation("Block Average", |r| format!("=AVG({r})"), "%g"),
            "table:block-product" => self.block_calculation("Block Product", |r| format!("=PRODUCT({r})"), "%g"),
            "table:thousand-sep" => self.separators("Thousands Separator", "toggle"),
            "table:decimal-add" => self.separators("Add Thousands Separators", "add"),
            "table:decimal-remove" => self.separators("Remove Thousands Separators", "remove"),
            _ => return None,
        };
        Some(result)
    }
}

/// Spreadsheet-style column letters: 0 is A, 25 is Z, 26 is AA.
fn column_name(mut col: u16) -> String {
    let mut name = String::new();
    loop {
        name.insert(0, (b'A' + (col % 26) as u8) as char);
        if col < 26 {
            break;
        }
        col = col / 26 - 1;
    }
    name
}
