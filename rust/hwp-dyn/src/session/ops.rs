//! Engine commands that rhwp's `NativeEditor` does not expose.
//!
//! A live editor owns its `DocumentCore` and hands out only `&DocumentCore`,
//! so these commands run on a copy re-parsed from the serialized document
//! (`HwpSession::structural`). The editor that held the previous state stays
//! inside the history step, so undo and redo are swaps, never re-parses.
//! Commands that `NativeEditCommand` already covers (character and paragraph
//! formatting, cell formatting, page setup, find/replace, pictures, ...) use
//! the editor's own history instead.

use rhwp::document_core::native_interaction::{
    NativeCellPathEntry, NativeInteractionBounds, NativeTextPosition, NativeTextSelection,
};
use rhwp::model::control::Control;
use rhwp::model::table::Table;
use rhwp::native_host::table_cell_selection::{
    NativeCellGridRange, NativeTableCellMove, NativeTableCellQuery,
};
use rhwp::native_host::commands::NativeEditCommand;
use rhwp::native_host::NativeDocumentSession;
use rhwp::DocumentCore;
use serde_json::Value;

use std::time::Instant;

use super::{body, build_engine, collapsed, editable, host_err, paragraph_at, Engine, EditResult, HwpSession, Step, StepKind, TYPING_PAUSE};

/// A rectangular block of table cells (F5, Shift+arrows, mouse drag).
#[derive(Debug, Clone)]
pub(super) struct CellBlock {
    pub anchor: NativeTextPosition,
    pub focus: NativeTextPosition,
    pub range: NativeCellGridRange,
    pub pages: Vec<(u32, Vec<NativeInteractionBounds>)>,
    pub cell_count: usize,
}

/// What an operation needs to know about the caret when the document is copied.
#[derive(Debug, Clone)]
pub(super) struct Site {
    pub anchor: NativeTextPosition,
    pub focus: NativeTextPosition,
    pub block: Option<CellBlock>,
}

/// The result of one operation on the copy.
pub(super) struct Done {
    pub value: Value,
    /// Where the caret goes afterwards; the old caret when `None`.
    pub caret: Option<NativeTextPosition>,
}

impl Done {
    pub fn json(raw: &str) -> Result<Self, String> {
        Ok(Self { value: parse_json(raw)?, caret: None })
    }

    pub fn at(mut self, caret: NativeTextPosition) -> Self {
        self.caret = Some(caret);
        self
    }
}

/// Parse the JSON text a `DocumentCore` operation returns; a malformed answer
/// is an error, not an absent result.
pub(super) fn parse_json(raw: &str) -> Result<Value, String> {
    serde_json::from_str(raw).map_err(|err| format!("engine returned malformed JSON ({err}): {raw}"))
}

pub(super) fn legacy_path(position: &NativeTextPosition) -> Vec<(usize, usize, usize)> {
    position
        .cell_path
        .iter()
        .map(|entry| (entry.control as usize, entry.cell as usize, entry.paragraph as usize))
        .collect()
}

/// The paragraph that holds the innermost table of `position`'s cell path.
fn host_paragraph<'a>(core: &'a DocumentCore, position: &NativeTextPosition) -> Option<&'a rhwp::model::paragraph::Paragraph> {
    let mut host = NativeTextPosition { ..position.clone() };
    host.cell_path.pop()?;
    paragraph_at(core, &host)
}

/// The innermost table around `position`, and the cell holding it.
pub(super) fn table_of<'a>(
    core: &'a DocumentCore,
    position: &NativeTextPosition,
) -> Result<(&'a Table, usize), String> {
    let leaf = position.cell_path.last().ok_or("the caret is not in a table cell")?;
    let host = host_paragraph(core, position).ok_or("table host paragraph not found")?;
    match host.controls.get(leaf.control as usize) {
        Some(Control::Table(table)) => Ok((table, leaf.cell as usize)),
        _ => Err("the caret's table control was not found".into()),
    }
}

/// Where a table operation acts: the table, its path, and the cell range.
#[derive(Debug, Clone)]
pub(super) struct TableTarget {
    pub section: usize,
    pub parent: usize,
    pub path: Vec<(usize, usize, usize)>,
    pub control: usize,
    pub cell: usize,
    pub rows: u16,
    pub cols: u16,
    /// `(start_row, start_col, end_row, end_col)`, inclusive.
    pub range: (u16, u16, u16, u16),
    pub nested: bool,
}

impl TableTarget {
    pub fn of(core: &DocumentCore, site: &Site) -> Result<Self, String> {
        let focus = &site.focus;
        let (table, cell_index) = table_of(core, focus)?;
        let cell = table.cells.get(cell_index).ok_or("table cell not found")?;
        let range = match &site.block {
            Some(block) => (
                block.range.start_row,
                block.range.start_column,
                block.range.end_row,
                block.range.end_column,
            ),
            None => (
                cell.row,
                cell.col,
                cell.row + cell.row_span.max(1) - 1,
                cell.col + cell.col_span.max(1) - 1,
            ),
        };
        let leaf = focus.cell_path.last().ok_or("the caret is not in a table cell")?;
        Ok(Self {
            section: focus.section as usize,
            parent: focus.paragraph as usize,
            path: legacy_path(focus),
            control: leaf.control as usize,
            cell: cell_index,
            rows: table.row_count,
            cols: table.col_count,
            range,
            nested: focus.cell_path.len() > 1,
        })
    }

    pub fn require_top_level(&self, what: &str) -> Result<(), String> {
        if self.nested {
            return Err(format!("{what} is not supported on a table nested inside a cell"));
        }
        Ok(())
    }

    pub fn single_cell(&self) -> bool {
        self.range.0 == self.range.2 && self.range.1 == self.range.3
    }
}

/// A position in the first paragraph of the cell at (`row`, `col`) of the
/// innermost table of `like`'s path.
pub(super) fn cell_position(
    core: &DocumentCore,
    like: &NativeTextPosition,
    row: u16,
    col: u16,
) -> Option<NativeTextPosition> {
    let (table, _) = table_of(core, like).ok()?;
    let index = table.cell_index_at(row, col)?;
    let mut position = like.clone();
    let leaf = position.cell_path.last_mut()?;
    *leaf = NativeCellPathEntry { control: leaf.control, cell: index as u32, paragraph: 0 };
    position.scalar_offset = 0;
    Some(position)
}

impl HwpSession {
    pub(super) fn site(&self) -> Result<Site, String> {
        match &self.engine {
            Engine::Edit(editor) => {
                let selection = editor.selection();
                Ok(Site {
                    anchor: selection.anchor.clone(),
                    focus: selection.focus.clone(),
                    block: self.block.clone(),
                })
            }
            Engine::View(_) => Err("this document has no editable text position".into()),
        }
    }

    /// A re-parsed copy of the document for read-only questions that the
    /// engine only answers through `&mut DocumentCore`.
    pub(super) fn scratch_core(&self) -> Result<DocumentCore, String> {
        let bytes = match self.format {
            super::SaveFormat::Hwp => self.core().export_hwp_native(),
            super::SaveFormat::Hwpx => self.core().export_hwpx_native(),
        }
        .map_err(|err| err.to_string())?;
        let mut core = DocumentCore::new_empty();
        core.load_bytes(&bytes, None).map_err(|err| err.to_string())?;
        Ok(core)
    }

    /// Run `op` on a re-parsed copy of the document and make the copy the
    /// current state as one undo step.
    pub(super) fn structural<F>(&mut self, label: &str, op: F) -> Result<EditResult, String>
    where
        F: FnOnce(&mut DocumentCore, &Site) -> Result<Done, String>,
    {
        let done = self.structural_step(label, false, op)?;
        let mut result = self.result(true, self.all_pages())?;
        if !done.value.is_null() {
            result.result = Some(done.value);
        }
        Ok(result)
    }

    /// `structural` without the answer: the caller finishes the session state
    /// before reading the caret. A `typing` step merges into a directly
    /// preceding typing step of the same kind, so a typed run is one undo step.
    pub(super) fn structural_step<F>(&mut self, label: &str, typing: bool, op: F) -> Result<Done, String>
    where
        F: FnOnce(&mut DocumentCore, &Site) -> Result<Done, String>,
    {
        let site = self.site()?;
        let format = self.format.native();
        let editor = self.editor_slot()?;
        let prepared = editor.prepare_save(format).map_err(host_err)?;
        let bytes = prepared.bytes().to_vec();
        editor.cancel_save(prepared.token()).map_err(host_err)?;

        let mut core = DocumentCore::new_empty();
        core.load_bytes(&bytes, None).map_err(|err| err.to_string())?;
        let done = op(&mut core, &site)?;

        let mut candidates = Vec::new();
        candidates.extend(done.caret.clone());
        candidates.push(site.focus.clone());
        candidates.push(site.anchor.clone());
        let engine = build_engine(NativeDocumentSession::from_core(core), candidates)?;
        let Engine::Edit(mut new_editor) = engine else {
            return Err(format!("{label} left no editable text position"));
        };
        if done.caret.is_none() && site.anchor != site.focus {
            let revision = new_editor.session().revision();
            // The selection may no longer exist after the edit; the caret then
            // stays where the engine placed it.
            let _ = new_editor.set_selection(
                revision,
                NativeTextSelection { anchor: site.anchor.clone(), focus: site.focus.clone() },
            );
        }
        let old = std::mem::replace(self.editor_slot()?, new_editor);

        self.redo.clear();
        let after = self.fresh_state();
        let new_epoch = self.next_epoch;
        self.next_epoch += 1;
        let now = Instant::now();
        let merge = typing
            && self.typing_open
            && self.last_typing.is_some_and(|t| now.duration_since(t) < TYPING_PAUSE)
            && self.undo.last().is_some_and(|step| {
                step.epoch == self.epoch
                    && step.after == self.state
                    && step.label.starts_with("Typing")
                    && matches!(step.kind, StepKind::Structural { .. })
            });
        if merge {
            if let Some(step) = self.undo.last_mut() {
                let typed = step.label.strip_prefix("Typing '").and_then(|r| r.strip_suffix('\'')).unwrap_or_default();
                let added = label.strip_prefix("Typing '").and_then(|r| r.strip_suffix('\'')).unwrap_or_default();
                step.label = format!("Typing '{typed}{added}'");
                step.after = after;
                step.epoch = new_epoch;
            }
        } else {
            self.undo.push(Step {
                label: label.to_string(),
                kind: StepKind::Structural { other: old, other_epoch: self.epoch },
                before: self.state,
                after,
                epoch: new_epoch,
            });
        }
        self.epoch = new_epoch;
        self.state = after;
        self.typing_open = typing;
        self.last_typing = typing.then_some(now);
        self.preferred_x = None;
        self.block = None;
        self.trim_history();
        Ok(done)
    }

    // ------------------------------------------------------------ cell blocks

    fn block_query(&self, anchor: NativeTextPosition, focus: NativeTextPosition) -> NativeTableCellQuery {
        NativeTableCellQuery {
            grid_range: None,
            summary_only: false,
            page: 0,
            font_generation: self.session().font_generation(),
            anchor: Some(anchor),
            focus: Some(focus),
            point: None,
            outer_border_tolerance: None,
            movement: None,
            extend: false,
            all: false,
            cells: Vec::new(),
        }
    }

    /// Resolve a cell block from `query`, with bounds on the pages that show it.
    fn resolve_block(&self, mut query: NativeTableCellQuery) -> Result<Option<CellBlock>, String> {
        let revision = self.session().revision();
        let first_page = self.caret_page()?;
        let mut pages = Vec::new();
        let mut summary = None;
        for page in first_page..self.page_count() {
            query.page = page;
            let selection = self
                .session()
                .table_cell_selection(revision, clone_query(&query))
                .map_err(host_err)?;
            let Some(selection) = selection else {
                return Ok(None);
            };
            if !selection.bounds.is_empty() {
                pages.push((page, selection.bounds.clone()));
            } else if page > first_page + 1 {
                summary = Some(selection);
                break;
            }
            summary = Some(selection);
            if pages.len() >= 2 {
                break;
            }
        }
        Ok(summary.map(|selection| CellBlock {
            anchor: selection.anchor,
            focus: selection.focus,
            range: selection.grid_range,
            pages,
            cell_count: selection.selected_cell_count,
        }))
    }

    /// Make a block from the caret's own cell (F5).
    pub(super) fn block_from_cell(&mut self, all: bool) -> Result<EditResult, String> {
        let site = self.site()?;
        if site.focus.cell_path.is_empty() {
            return Err("the caret is not in a table cell".into());
        }
        let mut query = self.block_query(site.focus.clone(), site.focus.clone());
        query.all = all;
        self.block = self.resolve_block(query)?;
        self.result(false, Vec::new())
    }

    /// Grow the block by one cell in `direction` (Shift+arrow while a block is active).
    pub(super) fn block_extend(&mut self, direction: NativeTableCellMove) -> Result<EditResult, String> {
        let Some(block) = self.block.clone() else {
            return Err("no cell block is active".into());
        };
        let mut query = self.block_query(block.anchor.clone(), block.focus.clone());
        query.movement = Some(direction);
        query.extend = true;
        self.block = self.resolve_block(query)?;
        self.result(false, Vec::new())
    }

    /// Block between two cells of one table (mouse drag with the button down).
    pub(super) fn block_between(
        &mut self,
        anchor: NativeTextPosition,
        focus: NativeTextPosition,
    ) -> Result<bool, String> {
        let query = self.block_query(anchor, focus);
        self.block = self.resolve_block(query)?;
        Ok(self.block.is_some())
    }

    pub(super) fn block_rects(&self) -> Vec<rhwp::document_core::native_interaction::NativeSelectionRect> {
        let Some(block) = &self.block else {
            return Vec::new();
        };
        block
            .pages
            .iter()
            .flat_map(|(page, bounds)| {
                bounds.iter().map(|bounds| rhwp::document_core::native_interaction::NativeSelectionRect {
                    page: *page,
                    bounds: *bounds,
                })
            })
            .collect()
    }

    /// The selection a cell-formatting command acts on: the block, else the caret cell.
    pub(super) fn cell_selection(&self) -> Result<NativeTextSelection, String> {
        match &self.block {
            Some(block) => Ok(NativeTextSelection { anchor: block.anchor.clone(), focus: block.focus.clone() }),
            None => {
                let site = self.site()?;
                if site.focus.cell_path.is_empty() {
                    return Err("the caret is not in a table cell".into());
                }
                Ok(collapsed(site.focus))
            }
        }
    }
}

fn clone_query(query: &NativeTableCellQuery) -> NativeTableCellQuery {
    NativeTableCellQuery {
        grid_range: query.grid_range,
        summary_only: query.summary_only,
        page: query.page,
        font_generation: query.font_generation,
        anchor: query.anchor.clone(),
        focus: query.focus.clone(),
        point: query.point,
        outer_border_tolerance: query.outer_border_tolerance,
        movement: query.movement,
        extend: query.extend,
        all: query.all,
        cells: query.cells.clone(),
    }
}

/// Two positions in different cells of the same table.
pub(super) fn different_cells_of_one_table(a: &NativeTextPosition, b: &NativeTextPosition) -> bool {
    let (Some((a_leaf, a_parents)), Some((b_leaf, b_parents))) = (a.cell_path.split_last(), b.cell_path.split_last())
    else {
        return false;
    };
    a.section == b.section
        && a.paragraph == b.paragraph
        && a_parents == b_parents
        && a_leaf.control == b_leaf.control
        && a_leaf.cell != b_leaf.cell
}

impl HwpSession {
    /// Whether `position` is in the last row (and for `rightward` the last
    /// column) of a table that sits directly in the body.
    fn at_table_end(&self, position: &NativeTextPosition, rightward: bool) -> bool {
        if position.cell_path.len() != 1 {
            return false;
        }
        let Ok((table, index)) = table_of(self.core(), position) else {
            return false;
        };
        table.cells.get(index).is_some_and(|cell| {
            cell.row + cell.row_span.max(1) >= table.row_count
                && (!rightward || cell.col + cell.col_span.max(1) >= table.col_count)
        })
    }

    /// Down or Right from the end of a table the engine will not leave: move
    /// into the paragraph after it, adding an empty one first when the table
    /// ends the document, as Hancom does.
    fn leave_table(&mut self, from: &NativeTextPosition) -> Result<EditResult, String> {
        let (section, host) = (from.section, from.paragraph);
        let next = body(section, host + 1, 0);
        if editable(self.core(), &next) {
            return self.set_focus(next, false);
        }
        self.structural("Exit Table", move |core, _| {
            let length = core.document().sections[section as usize].paragraphs[host as usize].text.chars().count();
            let raw = core
                .split_paragraph_native(section as usize, host as usize, length, None)
                .map_err(|err| err.to_string())?;
            Ok(Done::json(&raw)?.at(body(section, host + 1, 0)))
        })
    }

    /// Table-aware caret motion: F5 cell block, Shift+arrows growing it,
    /// and Tab in the last cell appending a row. `None` leaves the command
    /// to the ordinary handling.
    pub(super) fn table_motion(
        &mut self,
        name: &str,
        extend: bool,
        value: &Value,
    ) -> Result<Option<EditResult>, String> {
        let in_cell = !self.selection().focus.cell_path.is_empty();
        match name {
            "selectAll" if in_cell => {
                // F5 selects the cell; F5 again selects the whole table.
                let whole = self.block.is_some();
                self.block_from_cell(whole).map(Some)
            }
            "moveLeft" | "moveRight" | "moveUp" | "moveDown" if extend && self.block.is_some() => {
                let direction = match name {
                    "moveLeft" => NativeTableCellMove::Left,
                    "moveRight" => NativeTableCellMove::Right,
                    "moveUp" => NativeTableCellMove::Up,
                    _ => NativeTableCellMove::Down,
                };
                self.block_extend(direction).map(Some)
            }
            "moveDown" | "moveRight" if in_cell && !extend && self.block.is_none() => {
                let before = self.selection();
                let command = if name == "moveDown" {
                    NativeEditCommand::MoveDown { extend_selection: false, preferred_x: None }
                } else {
                    NativeEditCommand::MoveRight { extend_selection: false }
                };
                let moved = self.native("Move", command)?;
                if self.selection() == before && self.at_table_end(&before.focus, name == "moveRight") {
                    return self.leave_table(&before.focus).map(Some);
                }
                Ok(Some(moved))
            }
            "navigateTableCell" if in_cell => {
                let before = self.selection();
                let moved = self.native("Move", serde_json::from_value(value.clone()).map_err(|err| err.to_string())?)?;
                let forward = value.get("direction").and_then(Value::as_str) == Some("next");
                if forward && self.selection() == before {
                    return self.append_row_after_last_cell().map(Some);
                }
                Ok(Some(moved))
            }
            _ => Ok(None),
        }
    }
}
