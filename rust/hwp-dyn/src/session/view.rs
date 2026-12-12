//! View toggles, file-level commands (PDF, HTML, new document) and the
//! read-only queries Lisp prompts use.
//!
//! The editor's own document cannot be told to draw formatting marks, so
//! when a mark toggle is on, pages are drawn from a second copy of the
//! document that carries the flags (rebuilt when the document changes).

use std::fs;
use std::path::Path;

use rhwp::document_core::native_interaction::NativeInteractionError;
use rhwp::native_host::NativeDocumentSession;
use rhwp::wasm_api::HwpDocument;
use rhwp::DocumentCore;
use serde_json::{json, Map, Value};

use super::ops::parse_json;
use super::{host_err, paragraph_at, EditResult, HwpSession, SaveFormat};

/// Which view aids are on.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) struct ViewState {
    pub paragraph_marks: bool,
    pub control_marks: bool,
    pub transparent_borders: bool,
    pub show_overflow: bool,
    pub grid: bool,
    pub grid_mm: (f64, f64),
    /// Memo markers in the page margin.
    pub memos: bool,
    /// Leader lines from each memo marker to the right margin.
    pub memo_guides: bool,
}

impl Default for ViewState {
    fn default() -> Self {
        Self {
            paragraph_marks: false,
            control_marks: false,
            transparent_borders: false,
            show_overflow: false,
            grid: false,
            grid_mm: (5.0, 5.0),
            memos: true,
            memo_guides: false,
        }
    }
}

impl ViewState {
    /// The engine itself must draw differently (the grid is drawn on the image).
    pub fn needs_marked_copy(&self) -> bool {
        self.paragraph_marks || self.control_marks || self.transparent_borders || self.show_overflow
    }
}

pub(super) const PIXELS_PER_MM: f64 = 96.0 / 25.4;

const MEMO_FILL: [u8; 3] = [0xff, 0xd8, 0x4d];
const MEMO_EDGE: [u8; 3] = [0x8a, 0x6d, 0x00];

/// Paint a `w` x `h` rectangle of `color` at (`x`, `y`) (pixels), clipped to the image.
fn fill_rect(rgba: &mut [u8], width: usize, height: usize, x: i64, y: i64, w: i64, h: i64, color: [u8; 3]) {
    for py in y.max(0)..(y + h).min(height as i64) {
        for px in x.max(0)..(x + w).min(width as i64) {
            let at = (py as usize * width + px as usize) * 4;
            rgba[at..at + 3].copy_from_slice(&color);
        }
    }
}

/// Draw a memo marker (a yellow note with a dark edge) at each anchor, a
/// leader line to the right margin when `guides` is on. Anchors are page
/// pixels at scale 1: left edge and top of the memo's first character.
pub(super) fn draw_memos(rgba: &mut [u8], width: usize, height: usize, scale: f64, anchors: &[(f64, f64)], guides: bool) {
    let side = (12.0 * scale).max(6.0) as i64;
    let edge = (scale.round() as i64).max(1);
    for &(x, y) in anchors {
        let left = (x * scale) as i64 - side - 2 * edge;
        let top = (y * scale) as i64;
        if guides {
            let line = (width as i64 - side * 2).max(left + side);
            fill_rect(rgba, width, height, left + side, top + side / 2, line - left - side, edge, MEMO_EDGE);
            fill_rect(rgba, width, height, line, top, side * 2, side, MEMO_EDGE);
            fill_rect(rgba, width, height, line + edge, top + edge, side * 2 - 2 * edge, side - 2 * edge, MEMO_FILL);
        }
        fill_rect(rgba, width, height, left, top, side, side, MEMO_EDGE);
        fill_rect(rgba, width, height, left + edge, top + edge, side - 2 * edge, side - 2 * edge, MEMO_FILL);
    }
}

/// Blend a light grid over `rgba` (RGBA, `width` x `height`), one line every
/// `step_x` / `step_y` pixels.
pub(super) fn draw_grid(rgba: &mut [u8], width: usize, height: usize, step_x: f64, step_y: f64) {
    const GRID: [u8; 3] = [0x7a, 0x9c, 0xd0];
    let mut blend = |x: usize, y: usize| {
        let at = (y * width + x) * 4;
        for (channel, grid) in GRID.iter().enumerate() {
            rgba[at + channel] = ((u16::from(rgba[at + channel]) + u16::from(*grid)) / 2) as u8;
        }
    };
    if step_x >= 2.0 {
        let mut x = 0.0;
        while (x as usize) < width {
            for y in 0..height {
                blend(x as usize, y);
            }
            x += step_x;
        }
    }
    if step_y >= 2.0 {
        let mut y = 0.0;
        while (y as usize) < height {
            for x in 0..width {
                blend(x, y as usize);
            }
            y += step_y;
        }
    }
}

impl HwpSession {
    fn marked_copy(&self) -> Result<NativeDocumentSession, String> {
        let scratch = self.scratch_core()?;
        let mut doc = HwpDocument::from(scratch);
        doc.set_show_paragraph_marks(self.view.paragraph_marks);
        doc.set_show_control_codes(self.view.control_marks);
        doc.set_show_transparent_borders(self.view.transparent_borders);
        doc.set_clip_enabled(!self.view.show_overflow);
        let core = std::mem::replace(&mut *doc, DocumentCore::new_empty());
        Ok(NativeDocumentSession::from_core(core))
    }

    /// Run `draw` on the session pages are drawn from.
    pub(super) fn with_render_session<T>(
        &self,
        draw: impl FnOnce(&NativeDocumentSession) -> Result<T, String>,
    ) -> Result<T, String> {
        if !self.view.needs_marked_copy() {
            return draw(self.session());
        }
        let mut cache = self.marked.borrow_mut();
        if cache.as_ref().is_none_or(|(state, _)| *state != self.state) {
            *cache = Some((self.state, self.marked_copy()?));
        }
        match cache.as_ref() {
            Some((_, session)) => draw(session),
            None => Err("the marked copy of the document is missing".into()),
        }
    }

    fn toggle_view(&mut self, change: impl FnOnce(&mut ViewState)) -> Result<EditResult, String> {
        change(&mut self.view);
        *self.marked.borrow_mut() = None;
        self.result(false, self.all_pages())
    }

    fn write_atomically(path: &str, bytes: &[u8]) -> Result<(), String> {
        let target = Path::new(path);
        let tmp = target.with_extension("office-reader-tmp");
        fs::write(&tmp, bytes)
            .and_then(|()| fs::rename(&tmp, target))
            .map_err(|err| format!("{path}: {err}"))
    }

    /// Differences between this document and the file at `path`.
    fn compare_with(&self, path: &str) -> Result<EditResult, String> {
        let bytes = fs::read(path).map_err(|err| format!("{path}: {err}"))?;
        let mut other = DocumentCore::new_empty();
        other.load_bytes(&bytes, None).map_err(|err| format!("{path}: {err}"))?;
        let diff = rhwp::docdiff::diff_documents(
            self.core().document(),
            other.document(),
            &rhwp::docdiff::DiffOptions::default().max_findings(500),
        );
        let mut result = self.result(false, Vec::new())?;
        result.result = Some(diff.to_json());
        Ok(result)
    }

    fn export_pdf(&self, path: &str) -> Result<EditResult, String> {
        let mut pages = Vec::new();
        for page in 0..self.page_count() {
            pages.push(self.core().render_page_svg_native(page).map_err(|err| err.to_string())?);
        }
        let bytes = rhwp::renderer::pdf::svgs_to_pdf(&pages)?;
        Self::write_atomically(path, &bytes)?;
        let mut result = self.result(false, Vec::new())?;
        result.result = Some(json!({ "path": path, "pages": pages.len() }));
        Ok(result)
    }

    /// Run a view toggle or file command, or `None` when `id` is not one.
    pub(super) fn execute_view(&mut self, id: &str, params: &Map<String, Value>) -> Option<Result<EditResult, String>> {
        let result = match id {
            "view:para-mark" => self.toggle_view(|v| v.paragraph_marks = !v.paragraph_marks),
            "view:ctrl-mark" => self.toggle_view(|v| v.control_marks = !v.control_marks),
            "view:border-transparent" => self.toggle_view(|v| v.transparent_borders = !v.transparent_borders),
            "view:toggle-clip" => self.toggle_view(|v| v.show_overflow = !v.show_overflow),
            "view:toggle-grid" => self.toggle_view(|v| v.grid = !v.grid),
            "view:memo-visibility" => self.toggle_view(|v| v.memos = !v.memos),
            "view:memo-guides" => self.toggle_view(|v| {
                v.memo_guides = !v.memo_guides;
                v.memos |= v.memo_guides;
            }),
            "view:grid-settings" => {
                let width = params.get("width_mm").and_then(Value::as_f64);
                let height = params.get("height_mm").and_then(Value::as_f64);
                match (width, height) {
                    (Some(w), Some(h)) if w >= 1.0 && h >= 1.0 => self.toggle_view(|v| {
                        v.grid_mm = (w, h);
                        v.grid = true;
                    }),
                    _ => Err("parameters `width_mm` and `height_mm` (at least 1) are required".into()),
                }
            }
            "view:memo-list" => (|| {
                let memos = parse_json(&self.core().get_memo_list_json())?;
                let mut result = self.result(false, Vec::new())?;
                result.result = Some(memos);
                Ok(result)
            })(),
            "edit:compare-documents" => match params.get("path").and_then(Value::as_str).filter(|p| !p.is_empty()) {
                Some(path) => self.compare_with(path),
                None => Err("parameter `path` (the document to compare with) is required".into()),
            },
            "file:print-to-pdf" => match params.get("path").and_then(Value::as_str).filter(|p| !p.is_empty()) {
                Some(path) => self.export_pdf(path),
                None => Err("parameter `path` is required".into()),
            },
            "file:export-html" => match params.get("path").and_then(Value::as_str).filter(|p| !p.is_empty()) {
                Some(path) => self.document_html().and_then(|html| {
                    Self::write_atomically(path, html.as_bytes())?;
                    let mut result = self.result(false, Vec::new())?;
                    result.result = Some(json!({ "path": path }));
                    Ok(result)
                }),
                None => Err("parameter `path` is required".into()),
            },
            _ => return None,
        };
        Some(result)
    }

    /// Where the memos of `page` start, in page pixels: the left edge and top of
    /// the first character each memo covers. Memos whose place the engine
    /// cannot address (text boxes, notes) have no marker.
    pub(super) fn memo_anchors(&self, page: u32) -> Vec<(f64, f64)> {
        let Ok(Value::Array(memos)) = parse_json(&self.core().get_memo_list_json()) else {
            return Vec::new();
        };
        memos
            .iter()
            .filter_map(|memo| {
                let number = |key: &str| memo.get(key).and_then(Value::as_u64).map(|v| v as u32);
                let mut position = super::body(number("sectionIndex")?, number("paraIndex")?, number("startCharIdx")?);
                for entry in memo.get("path").and_then(Value::as_array).into_iter().flatten() {
                    if entry.get("type").and_then(Value::as_str) != Some("cell") {
                        return None;
                    }
                    let at = |key: &str| entry.get(key).and_then(Value::as_u64).map(|v| v as u32);
                    position.cell_path.push(rhwp::document_core::native_interaction::NativeCellPathEntry {
                        control: at("controlIndex")?,
                        cell: at("cellIndex")?,
                        paragraph: at("paraIndex")?,
                    });
                }
                self.core().native_caret_rect(&position).ok().filter(|rect| rect.page == page).map(|rect| (rect.x, rect.y))
            })
            .collect()
    }

    /// Read-only answers Lisp needs to fill its prompts.
    pub fn query(&self, name: &str) -> Result<Value, String> {
        match name {
            "objects" => self.objects().map(Value::Array),
            "styles" => self.styles(),
            "hyperlink" => self.hyperlink_info(),
            "page-setup" => self.page_setup_info(),
            "properties" => self.properties_info(),
            "language" => self.caret_language(),
            "caret" => serde_json::to_value(self.selection().focus).map_err(|err| format!("caret: {err}")),
            "selected-object" => Ok(self.object.map_or(Value::Null, |o| json!(o))),
            "view" => Ok(json!({
                "paragraphMarks": self.view.paragraph_marks,
                "controlMarks": self.view.control_marks,
                "transparentBorders": self.view.transparent_borders,
                "showOverflow": self.view.show_overflow,
                "grid": self.view.grid,
                "gridMm": [self.view.grid_mm.0, self.view.grid_mm.1],
                "memos": self.view.memos,
                "memoGuides": self.view.memo_guides,
            })),
            other => Err(format!("unknown HWP query `{other}`")),
        }
    }

    /// Write an empty document to `path` in the format of its extension.
    pub fn write_blank(path: &Path) -> Result<(), String> {
        let format = match path.extension().and_then(|e| e.to_str()) {
            Some("hwp") => SaveFormat::Hwp,
            Some("hwpx") => SaveFormat::Hwpx,
            _ => return Err(format!("{}: a new document must be named *.hwp or *.hwpx", path.display())),
        };
        let mut session = NativeDocumentSession::new_blank().map_err(host_err)?;
        let prepared = session.prepare_save(format.native()).map_err(host_err)?;
        let bytes = prepared.bytes().to_vec();
        let token = prepared.token();
        session.cancel_save(token).map_err(host_err)?;
        Self::write_atomically(&path.to_string_lossy(), &bytes)
    }
}

impl HwpSession {
    /// What is under page point (`x`, `y`): `picture`, `shape`, `equation`,
    /// `chart`, `table`, `table-cell`, `field` or `text`, with the object
    /// address for pictures and drawing objects. A picture or drawing
    /// object under the point becomes the selected object.
    ///
    /// Drawing objects and equations carry no page geometry in rhwp's public
    /// API, so they are recognised when the point lands in a body paragraph
    /// that holds one and has no text of its own.
    pub fn object_at(&mut self, page: u32, x: f64, y: f64) -> Result<Value, String> {
        self.check_page(page)?;
        if let Some(picture) = self
            .session()
            .picture_object_at(self.session().revision(), page, x, y)
            .map_err(host_err)?
        {
            let object = super::insert::ObjectRef {
                section: picture.address.section as usize,
                paragraph: picture.address.paragraph as usize,
                control: picture.address.control as usize,
            };
            self.object = Some(object);
            return Ok(json!({ "kind": "picture", "object": object }));
        }
        // A point outside every text area (the margin, blank page space) is the page.
        let hit = match self.core().native_hit_test(page, x, y) {
            Ok(hit) => hit,
            Err(NativeInteractionError::InvalidPosition(_)) => return Ok(json!({ "kind": "page" })),
            Err(err) => return Err(err.to_string()),
        };
        let position = hit.position;
        if position.cell_path.is_empty() {
            let paragraph = paragraph_at(self.core(), &position);
            if let Some(paragraph) = paragraph.filter(|p| p.text.trim().is_empty()) {
                for (control, c) in paragraph.controls.iter().enumerate() {
                    let kind = match c {
                        rhwp::model::control::Control::Equation(_) => "equation",
                        rhwp::model::control::Control::Shape(shape) if matches!(**shape, rhwp::model::shape::ShapeObject::Chart(_)) => "chart",
                        rhwp::model::control::Control::Shape(_) => "shape",
                        _ => continue,
                    };
                    let object = super::insert::ObjectRef {
                        section: position.section as usize,
                        paragraph: position.paragraph as usize,
                        control,
                    };
                    self.object = Some(object);
                    return Ok(json!({ "kind": kind, "object": object }));
                }
            }
            let link = self.core().hyperlinks_native(&super::insert::hyperlink_target(&position)).map_err(|err| err.to_string())?;
            let offset = position.scalar_offset as usize;
            if link.iter().any(|l| l.start <= offset && offset <= l.end) {
                return Ok(json!({ "kind": "hyperlink" }));
            }
            let field = parse_json(&self.core().get_field_info_at(position.section as usize, position.paragraph as usize, offset))?;
            if field.get("inField").and_then(Value::as_bool).unwrap_or(false) {
                return Ok(json!({ "kind": "field" }));
            }
            return Ok(json!({ "kind": "text" }));
        }
        let whole_table = self.block.as_ref().is_some_and(|block| {
            super::ops::table_of(self.core(), &block.focus)
                .is_ok_and(|(table, _)| block.cell_count == table.cells.len())
        });
        let kind = match (&self.block, whole_table) {
            (Some(_), true) => "table",
            (Some(_), false) => "cell-block",
            (None, _) => "table-cell",
        };
        Ok(json!({ "kind": kind }))
    }
}
