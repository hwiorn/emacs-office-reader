//! One open HWP/HWPX document: rendering, queries, editing and unified history.
//!
//! Editing goes through rhwp's `NativeEditor`. Table row/column edits exist only
//! on `DocumentCore`, which a live editor does not expose, so they run on a
//! copy rebuilt from the serialized document; the editor that held the
//! previous state is kept inside the history step (an "epoch"), and undoing the
//! step swaps it back. Every undo step therefore stays reachable, whichever
//! editor owns it.
//!
//! The modified state follows history position, not the engine revision:
//! each step records the state ids before and after it, and undoing back to
//! the saved id clears the modified flag.

use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

use rhwp::document_core::native_interaction::{
    NativeCaretRect, NativeSelectionRect, NativeTextPosition,
    NativeTextSelection,
};
use rhwp::model::control::Control;
use rhwp::model::paragraph::Paragraph;
use rhwp::native_host::commands::{
    NativeCharacterFormatting, NativeEditCommand, NativeFormattingValue,
    NativeParagraphAlignment, NativeSimpleShape, NativeTextUnit,
};
use rhwp::native_host::editor::{NativeEditOutcome, NativeEditor};
use rhwp::native_host::save::NativeSaveFormat;
use rhwp::native_host::{NativeDocumentSession, NativeHostError};
use rhwp::DocumentCore;
use serde::Serialize;

use office_common::image::{self, Rgba};
use office_common::json::{param_str, param_u64, parse_params};

use crate::html::{self, OutlineEntry};

mod format;
mod extras;
mod insert;
mod ops;
mod page;
mod props;
mod story;
mod tables;
mod view;

pub use insert::ObjectRef;
use ops::CellBlock;

const HISTORY_CAPACITY: usize = 40;
const MAX_EPOCHS: usize = 16;
const TYPING_PAUSE: Duration = Duration::from_secs(1);
const MAX_FRAME_PIXELS: f64 = 16.0 * 1024.0 * 1024.0;

/// Catalog ids `execute` implements; any other id is reported as unsupported.
const SUPPORTED_COMMANDS: &[&str] = &[
    "edit:undo",
    "edit:redo",
    "edit:select-all",
    "edit:delete",
    "edit:copy",
    "edit:cut",
    "edit:paste",
    "format:bold",
    "format:italic",
    "format:underline",
    "format:strikethrough",
    "format:font-size-increase",
    "format:font-size-decrease",
    "format:align-left",
    "format:align-center",
    "format:align-right",
    "format:align-justify",
    "format:align-distribute",
    "format:align-split",
    "format:apply-style",
    "table:create",
    "table:insert-row-above",
    "table:insert-row-below",
    "table:insert-col-left",
    "table:insert-col-right",
    "table:delete-row",
    "table:delete-col",
    "table:delete",
    "insert:equation",
    "insert:shape",
    "edit:format-copy",
    "edit:format-paste",
    "edit:find-replace",
    "edit:compare-documents",
    "field:edit",
    "field:remove",
    "file:print-to-pdf",
    "file:export-html",
    "format:emboss",
    "format:engrave",
    "format:outline",
    "format:superscript",
    "format:subscript",
    "format:line-spacing",
    "format:line-spacing-decrease",
    "format:line-spacing-increase",
    "format:char-ratio-decrease",
    "format:char-ratio-increase",
    "format:char-spacing-decrease",
    "format:char-spacing-increase",
    "format:char-shape",
    "format:para-shape",
    "format:toggle-numbering",
    "format:toggle-bullet",
    "format:apply-bullet",
    "format:para-num-shape",
    "format:bullet-shape",
    "format:level-increase",
    "format:level-decrease",
    "format:style-dialog",
    "format:object-properties",
    "insert:hyperlink",
    "hyperlink:edit",
    "hyperlink:remove",
    "insert:image",
    "insert:textbox",
    "insert:textbox-edit",
    "edit:replace-all",
    "page:master-list",
    "page:master-create",
    "page:master-edit",
    "page:master-delete",
    "insert:memo-reply",
    "insert:bookmark-list",
    "insert:bookmark-rename",
    "insert:bookmark-delete",
    "format:numbering-restart",
    "table:nested-create",
    "table:fit-page",
    "table:column-widths",
    "insert:ruby",
    "insert:char-overlap",
    "insert:note-edit",
    "insert:note-close",
    "page:header-edit",
    "page:footer-edit",
    "page:headerfooter-close",
    "page:headerfooter-prev",
    "page:headerfooter-next",
    "insert:field",
    "insert:footnote",
    "insert:endnote",
    "insert:endnote-shape",
    "insert:symbols",
    "insert:bookmark",
    "insert:picture-props",
    "insert:chart-data-edit",
    "insert:equation-edit",
    "insert:caption-toggle",
    "insert:arrange-front",
    "insert:arrange-forward",
    "insert:arrange-backward",
    "insert:arrange-back",
    "insert:picture-delete",
    "insert:group-shapes",
    "insert:ungroup-shapes",
    "insert:rotate-cw",
    "insert:rotate-ccw",
    "insert:flip-horz",
    "insert:flip-vert",
    "insert:comment",
    "insert:memo-here",
    "page:setup",
    "page:page-border",
    "page:header-create",
    "page:footer-create",
    "page:headerfooter-delete",
    "page:new-page-num",
    "page:hide-headerfooter",
    "page:hide-current",
    "page:insert-field-pagenum",
    "page:insert-field-totalpage",
    "page:insert-field-filename",
    "page:apply-hf-template",
    "page:break",
    "page:hide",
    "page:column-break",
    "page:col-1",
    "page:col-2",
    "page:col-3",
    "page:col-settings",
    "page:section-settings",
    "table:cell-props",
    "table:border-each",
    "table:border-one",
    "table:insert-row-col",
    "table:delete-row-col",
    "table:cell-split",
    "table:cell-merge",
    "table:transpose-copy",
    "table:transpose-paste",
    "table:split",
    "table:attach",
    "table:caption-toggle",
    "table:cell-height-equal",
    "table:cell-width-equal",
    "table:formula",
    "table:block-formula",
    "table:block-sum",
    "table:block-avg",
    "table:block-product",
    "table:thousand-sep",
    "table:decimal-add",
    "table:decimal-remove",
    "view:ctrl-mark",
    "view:para-mark",
    "view:border-transparent",
    "view:toggle-clip",
    "view:memo-list",
    "view:memo-visibility",
    "view:memo-guides",
    "view:toggle-grid",
    "view:grid-settings",
];

#[derive(Debug)]
pub enum OpenError {
    PasswordRequired(String),
    Other(String),
}

impl std::fmt::Display for OpenError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::PasswordRequired(msg) => write!(f, "password required: {msg}"),
            Self::Other(msg) => f.write_str(msg),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SaveFormat {
    Hwp,
    Hwpx,
}

impl SaveFormat {
    pub fn extension(self) -> &'static str {
        match self {
            Self::Hwp => "hwp",
            Self::Hwpx => "hwpx",
        }
    }

    pub fn from_name(name: &str) -> Result<Self, String> {
        match name {
            "hwp" => Ok(Self::Hwp),
            "hwpx" => Ok(Self::Hwpx),
            other => Err(format!("unknown HWP save format `{other}` (expected hwp or hwpx)")),
        }
    }

    /// HWPX is a ZIP container; everything else rhwp opens is binary HWP.
    fn sniff(bytes: &[u8]) -> Self {
        if bytes.starts_with(b"PK") {
            Self::Hwpx
        } else {
            Self::Hwp
        }
    }

    fn native(self) -> NativeSaveFormat {
        match self {
            Self::Hwp => NativeSaveFormat::Hwp,
            Self::Hwpx => NativeSaveFormat::Hwpx,
        }
    }
}

#[derive(Debug, Clone)]
pub struct RenderedPage {
    pub kind: &'static str,
    pub bytes: Vec<u8>,
}

#[derive(Debug, Clone, Serialize)]
pub struct SearchHit {
    pub page: u32,
    pub text: String,
    pub context: String,
}

/// What an editing call reports back to Lisp (serialized as camelCase JSON).
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EditResult {
    pub changed: bool,
    pub changed_pages: Vec<u32>,
    pub page_count: u32,
    pub caret: Option<NativeCaretRect>,
    pub collapsed: bool,
    pub can_undo: bool,
    pub can_redo: bool,
    pub modified: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<serde_json::Value>,
}

enum Engine {
    Edit(Box<NativeEditor>),
    View(Box<NativeDocumentSession>),
}

enum StepKind {
    /// `entries` consecutive history entries of the current epoch's editor.
    Editor { entries: usize },
    /// A table structure edit: `other` is the editor of the other side.
    Structural { other: Box<NativeEditor>, other_epoch: u64 },
}

struct Step {
    label: String,
    kind: StepKind,
    before: u64,
    after: u64,
    epoch: u64,
}

enum Label {
    Typing(String),
    Named(String),
}

pub struct HwpSession {
    engine: Engine,
    format: SaveFormat,
    epoch: u64,
    next_epoch: u64,
    undo: Vec<Step>,
    redo: Vec<Step>,
    state: u64,
    saved_state: u64,
    next_state: u64,
    typing_open: bool,
    last_typing: Option<Instant>,
    preferred_x: Option<f64>,
    /// The active table cell block, if any.
    block: Option<CellBlock>,
    /// Source block of Copy Transposed: section, host paragraph, table control, range.
    transpose_source: Option<(usize, usize, usize, (u16, u16, u16, u16))>,
    /// Character and paragraph properties copied by Format Painter.
    object: Option<ObjectRef>,
    view: view::ViewState,
    marked: std::cell::RefCell<Option<(u64, NativeDocumentSession)>>,
    /// The header, footer, note or text box that holds the caret, if any.
    story: Option<story::Story>,
    /// The last mouse hit: page and coordinates, for double-click to enter a story.
    last_click: Option<(u32, f64, f64)>,
    painter: Option<(serde_json::Map<String, serde_json::Value>, serde_json::Map<String, serde_json::Value>)>,
}

fn host_err(err: NativeHostError) -> String {
    err.to_string()
}

fn collapsed(position: NativeTextPosition) -> NativeTextSelection {
    NativeTextSelection { anchor: position.clone(), focus: position }
}

fn body(section: u32, paragraph: u32, offset: u32) -> NativeTextPosition {
    NativeTextPosition { section, paragraph, scalar_offset: offset, cell_path: Vec::new() }
}

fn editable(core: &DocumentCore, position: &NativeTextPosition) -> bool {
    core.validate_native_text_position(position).is_ok()
        && core.check_native_interaction_support(position).is_ok()
}

fn first_editable_position(core: &DocumentCore) -> Option<NativeTextPosition> {
    core.document().sections.iter().enumerate().find_map(|(s, section)| {
        (0..section.paragraphs.len())
            .map(|p| body(s as u32, p as u32, 0))
            .find(|pos| editable(core, pos))
    })
}

fn last_editable_position(core: &DocumentCore) -> Option<NativeTextPosition> {
    core.document().sections.iter().enumerate().rev().find_map(|(s, section)| {
        section.paragraphs.iter().enumerate().rev().find_map(|(p, para)| {
            let pos = body(s as u32, p as u32, para.text.chars().count() as u32);
            editable(core, &pos).then_some(pos)
        })
    })
}

fn paragraph_at<'a>(core: &'a DocumentCore, pos: &NativeTextPosition) -> Option<&'a Paragraph> {
    let mut para = core
        .document()
        .sections
        .get(pos.section as usize)?
        .paragraphs
        .get(pos.paragraph as usize)?;
    for entry in &pos.cell_path {
        let Control::Table(table) = para.controls.get(entry.control as usize)? else {
            return None;
        };
        para = table.cells.get(entry.cell as usize)?.paragraphs.get(entry.paragraph as usize)?;
    }
    Some(para)
}

fn is_word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// Build the engine for `session`, placing the caret at the first candidate
/// rhwp accepts, else at the first editable body position. A document without
/// any editable position stays view-only.
fn build_engine(
    session: NativeDocumentSession,
    candidates: Vec<NativeTextPosition>,
) -> Result<Engine, String> {
    let fallback = first_editable_position(session.document());
    let mut session = session;
    for position in candidates.into_iter().chain(fallback) {
        let selection = collapsed(position);
        match NativeEditor::try_new(session, selection.clone()) {
            Ok(editor) => {
                let session = editor
                    .into_session()
                    .map_err(|_| "editor holds an active composition".to_string())?;
                return NativeEditor::with_history_capacity(session, selection, HISTORY_CAPACITY)
                    .map(|editor| Engine::Edit(Box::new(editor)))
                    .map_err(host_err);
            }
            Err(failed) => session = failed.0,
        }
    }
    Ok(Engine::View(Box::new(session)))
}

impl HwpSession {
    pub fn supported_commands() -> &'static [&'static str] {
        SUPPORTED_COMMANDS
    }

    pub fn open(path: &Path, password: Option<&str>) -> Result<Self, OpenError> {
        let bytes =
            fs::read(path).map_err(|err| OpenError::Other(format!("{}: {err}", path.display())))?;
        let session = NativeDocumentSession::open_bytes(&bytes, password.map(str::as_bytes))
            .map_err(|err| {
                let msg = err.to_string();
                let lower = msg.to_lowercase();
                if lower.contains("password") || lower.contains("encrypt") || msg.contains("암호")
                {
                    OpenError::PasswordRequired(msg)
                } else {
                    OpenError::Other(msg)
                }
            })?;
        let engine = build_engine(session, Vec::new()).map_err(OpenError::Other)?;
        Ok(Self {
            engine,
            format: SaveFormat::sniff(&bytes),
            epoch: 0,
            next_epoch: 1,
            undo: Vec::new(),
            redo: Vec::new(),
            state: 0,
            saved_state: 0,
            next_state: 1,
            typing_open: false,
            last_typing: None,
            preferred_x: None,
            block: None,
            transpose_source: None,
            painter: None,
            story: None,
            last_click: None,
            object: None,
            view: view::ViewState::default(),
            marked: std::cell::RefCell::new(None),
        })
    }

    fn session(&self) -> &NativeDocumentSession {
        match &self.engine {
            Engine::Edit(editor) => editor.session(),
            Engine::View(session) => session,
        }
    }

    fn core(&self) -> &DocumentCore {
        self.session().document()
    }

    fn editor_slot(&mut self) -> Result<&mut Box<NativeEditor>, String> {
        match &mut self.engine {
            Engine::Edit(editor) => Ok(editor),
            Engine::View(_) => Err("this document has no editable text position".into()),
        }
    }

    pub fn source_format(&self) -> SaveFormat {
        self.format
    }

    pub fn editable(&self) -> bool {
        matches!(self.engine, Engine::Edit(_))
    }

    // ------------------------------------------------------------------ view

    pub fn backend() -> &'static str {
        if cfg!(feature = "native-skia") {
            "png"
        } else {
            "svg"
        }
    }

    pub fn page_count(&self) -> u32 {
        self.core().page_count()
    }

    fn check_page(&self, page: u32) -> Result<(), String> {
        let total = self.page_count();
        if page >= total {
            return Err(format!("page {page} out of range (document has {total} pages)"));
        }
        Ok(())
    }

    pub fn page_size(&self, page: u32) -> Result<(f64, f64), String> {
        self.check_page(page)?;
        let size = self.session().page_size(page).map_err(host_err)?;
        Ok((size.width, size.height))
    }

    pub fn render_page(
        &self,
        page: u32,
        scale: f64,
        rotation: i64,
        invert: bool,
    ) -> Result<RenderedPage, String> {
        let (w, h) = self.page_size(page)?;
        let requested = if scale.is_finite() && scale > 0.05 { scale } else { 1.0 };
        let limit = (MAX_FRAME_PIXELS / (w * h).max(1.0)).sqrt() * 0.99;
        let scale = requested.min(limit).min(8.0);
        self.render_scaled(page, scale, rotation, invert)
    }

    #[cfg(feature = "native-skia")]
    fn render_scaled(
        &self,
        page: u32,
        scale: f64,
        rotation: i64,
        invert: bool,
    ) -> Result<RenderedPage, String> {
        let frame = self.with_render_session(|session| session.render_page(page, scale).map_err(host_err))?;
        let mut rgba = frame.pixels.opaque_rgba_on_white().map_err(|err| err.to_string())?;
        if self.view.grid {
            let (mm_x, mm_y) = self.view.grid_mm;
            view::draw_grid(
                &mut rgba,
                frame.pixels.width as usize,
                frame.pixels.height as usize,
                mm_x * view::PIXELS_PER_MM * scale,
                mm_y * view::PIXELS_PER_MM * scale,
            );
        }
        if self.view.memos {
            view::draw_memos(
                &mut rgba,
                frame.pixels.width as usize,
                frame.pixels.height as usize,
                scale,
                &self.memo_anchors(page),
                self.view.memo_guides,
            );
        }
        let raster = Rgba::new(frame.pixels.width as u32, frame.pixels.height as u32, rgba)?;
        let bytes = image::encode_png(&image::transform(raster, rotation, invert))?;
        Ok(RenderedPage { kind: "png", bytes })
    }

    #[cfg(not(feature = "native-skia"))]
    fn render_scaled(
        &self,
        page: u32,
        _scale: f64,
        rotation: i64,
        invert: bool,
    ) -> Result<RenderedPage, String> {
        let svg = self.core().render_page_svg_native(page).map_err(|err| err.to_string())?;
        let bytes = image::transform_svg(&svg, rotation, invert).into_bytes();
        Ok(RenderedPage { kind: "svg", bytes })
    }

    pub fn text(&self) -> String {
        html::plain_text(self.core())
    }

    pub fn page_html(&self, page: u32) -> Result<String, String> {
        self.check_page(page)?;
        html::page_html(self.core(), page)
    }

    pub fn document_html(&self) -> Result<String, String> {
        html::document_html(self.core())
    }

    pub fn outline(&self) -> Result<Vec<OutlineEntry>, String> {
        html::outline(self.core())
    }

    pub fn search(&self, query: &str, case_sensitive: bool, limit: usize) -> Vec<SearchHit> {
        if query.is_empty() {
            return Vec::new();
        }
        let max = if limit == 0 { 100 } else { limit.min(500) };
        let mut hits: Vec<SearchHit> = self
            .core()
            .grep(query, case_sensitive, Some(max))
            .into_iter()
            .map(|m| SearchHit { page: m.page.unwrap_or(0), text: m.text, context: m.context })
            .collect();
        let needle = if case_sensitive { query.to_string() } else { query.to_lowercase() };
        for story in html::story_paragraphs(self.core()) {
            if hits.len() >= max {
                break;
            }
            let haystack = if case_sensitive { story.text.clone() } else { story.text.to_lowercase() };
            for _ in haystack.matches(needle.as_str()) {
                let page = story
                    .host
                    .and_then(|(section, paragraph)| {
                        self.core().native_caret_rect(&body(section as u32, paragraph as u32, 0)).ok()
                    })
                    .map_or(0, |rect| rect.page);
                hits.push(SearchHit { page, text: query.to_string(), context: story.text.clone() });
            }
        }
        hits.truncate(max);
        hits
    }

    pub fn info(&self) -> String {
        self.core().get_document_info()
    }

    // ------------------------------------------------------------------ caret

    pub fn selection(&self) -> NativeTextSelection {
        match &self.engine {
            Engine::Edit(editor) => editor.selection().clone(),
            Engine::View(_) => collapsed(body(0, 0, 0)),
        }
    }

    pub fn caret_rect(&self) -> Result<Option<NativeCaretRect>, String> {
        if self.story.is_some() {
            return self.story_caret();
        }
        match &self.engine {
            Engine::Edit(editor) => self
                .core()
                .native_caret_rect(&editor.selection().focus)
                .map(Some)
                .map_err(|err| format!("caret position: {err}")),
            Engine::View(_) => Ok(None),
        }
    }

    pub fn selection_rects(&self) -> Result<Vec<NativeSelectionRect>, String> {
        if self.story.is_some() {
            return Ok(self.story_selection_rects());
        }
        if self.block.is_some() {
            return Ok(self.block_rects());
        }
        match &self.engine {
            Engine::Edit(editor) => self
                .core()
                .native_selection_rects(editor.selection())
                .map_err(|err| err.to_string()),
            Engine::View(_) => Ok(Vec::new()),
        }
    }

    /// Rows of the table whose cell holds the caret.
    pub fn table_rows_at_caret(&self) -> Option<u16> {
        let focus = self.selection().focus;
        let entry = focus.cell_path.first()?;
        let host = paragraph_at(self.core(), &body(focus.section, focus.paragraph, 0))?;
        match host.controls.get(entry.control as usize)? {
            Control::Table(table) => Some(table.row_count),
            _ => None,
        }
    }

    fn result(&self, changed: bool, changed_pages: Vec<u32>) -> Result<EditResult, String> {
        let selection = self.selection();
        Ok(EditResult {
            changed,
            changed_pages,
            page_count: self.page_count(),
            caret: self.caret_rect()?,
            collapsed: match &self.story {
                Some(story) => story.collapsed(),
                None => selection.anchor == selection.focus && self.block.is_none(),
            },
            can_undo: self.can_undo(),
            can_redo: self.can_redo(),
            modified: self.modified(),
            text: None,
            result: None,
        })
    }

    pub fn state(&self) -> Result<EditResult, String> {
        self.result(false, Vec::new())
    }

    fn all_pages(&self) -> Vec<u32> {
        (0..self.page_count()).collect()
    }

    // ------------------------------------------------------------------ history

    pub fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }

    pub fn modified(&self) -> bool {
        self.state != self.saved_state
    }

    /// Undo step labels, most recent first.
    pub fn undo_history(&self) -> Vec<String> {
        self.undo.iter().rev().map(|step| step.label.clone()).collect()
    }

    fn fresh_state(&mut self) -> u64 {
        let id = self.next_state;
        self.next_state += 1;
        id
    }

    fn record(&mut self, label: Label) {
        self.redo.clear();
        let after = self.fresh_state();
        let now = Instant::now();
        match label {
            Label::Typing(text) => {
                let merge = self.typing_open
                    && self.last_typing.is_some_and(|t| now.duration_since(t) < TYPING_PAUSE)
                    && self.undo.last().is_some_and(|step| {
                        step.epoch == self.epoch
                            && step.after == self.state
                            && matches!(step.kind, StepKind::Editor { .. })
                    });
                let step = if merge {
                    self.undo.last_mut()
                } else {
                    self.undo.push(Step {
                        label: String::from("Typing ''"),
                        kind: StepKind::Editor { entries: 0 },
                        before: self.state,
                        after,
                        epoch: self.epoch,
                    });
                    self.undo.last_mut()
                };
                if let Some(step) = step {
                    if let StepKind::Editor { entries } = &mut step.kind {
                        *entries += 1;
                    }
                    let typed = step
                        .label
                        .strip_prefix("Typing '")
                        .and_then(|rest| rest.strip_suffix('\''))
                        .unwrap_or_default()
                        .to_string();
                    step.label = format!("Typing '{typed}{text}'");
                    step.after = after;
                }
                self.typing_open = !text.ends_with(char::is_whitespace);
                self.last_typing = Some(now);
            }
            Label::Named(name) => {
                self.undo.push(Step {
                    label: name,
                    kind: StepKind::Editor { entries: 1 },
                    before: self.state,
                    after,
                    epoch: self.epoch,
                });
                self.typing_open = false;
            }
        }
        self.state = after;
        self.trim_history();
    }

    /// Keep the step list within what the editors still remember.
    fn trim_history(&mut self) {
        let capacity = match &self.engine {
            Engine::Edit(editor) => editor.history_capacity(),
            Engine::View(_) => return,
        };
        loop {
            let held: usize = self
                .undo
                .iter()
                .filter(|step| step.epoch == self.epoch)
                .map(|step| match step.kind {
                    StepKind::Editor { entries } => entries,
                    StepKind::Structural { .. } => 0,
                })
                .sum();
            if held <= capacity {
                break;
            }
            let lost = self.fresh_state();
            let Some(index) = self.undo.iter().position(|step| {
                step.epoch == self.epoch && matches!(step.kind, StepKind::Editor { .. })
            }) else {
                break;
            };
            let step = &mut self.undo[index];
            step.before = lost;
            if let StepKind::Editor { entries } = &mut step.kind {
                *entries -= 1;
                if *entries == 0 {
                    self.undo.remove(index);
                }
            }
        }
        let structural = |step: &Step| matches!(step.kind, StepKind::Structural { .. });
        while self.undo.iter().filter(|step| structural(step)).count() > MAX_EPOCHS {
            if let Some(oldest) = self.undo.iter().position(structural) {
                self.undo.drain(..=oldest);
            }
        }
    }

    pub fn undo(&mut self) -> Result<EditResult, String> {
        self.typing_open = false;
        let Some(mut step) = self.undo.pop() else {
            return self.result(false, Vec::new());
        };
        if let Err(err) = self.apply_step(&mut step, true) {
            self.undo.push(step);
            return Err(err);
        }
        self.state = step.before;
        self.redo.push(step);
        self.story_revalidate();
        self.result(true, self.all_pages())
    }

    pub fn redo(&mut self) -> Result<EditResult, String> {
        self.typing_open = false;
        let Some(mut step) = self.redo.pop() else {
            return self.result(false, Vec::new());
        };
        if let Err(err) = self.apply_step(&mut step, false) {
            self.redo.push(step);
            return Err(err);
        }
        self.state = step.after;
        self.undo.push(step);
        self.story_revalidate();
        self.result(true, self.all_pages())
    }

    fn apply_step(&mut self, step: &mut Step, undo: bool) -> Result<(), String> {
        match &mut step.kind {
            StepKind::Editor { entries } => {
                let editor = self.editor_slot()?;
                for _ in 0..*entries {
                    let revision = editor.session().revision();
                    let outcome = if undo {
                        editor.undo(revision)
                    } else {
                        editor.redo(revision)
                    }
                    .map_err(host_err)?;
                    if !outcome.document_changed {
                        break;
                    }
                }
            }
            StepKind::Structural { other, other_epoch } => {
                let current = self.editor_slot()?;
                std::mem::swap(current, other);
                std::mem::swap(&mut self.epoch, other_epoch);
            }
        }
        Ok(())
    }

    // ------------------------------------------------------------------ editing

    fn caret_page(&self) -> Result<u32, String> {
        Ok(self.caret_rect()?.map_or(0, |caret| caret.page))
    }

    /// Run one editor operation and record it. Changed pages are a superset:
    /// from the earlier caret page to the end, since text reflows forward.
    fn run_edit<X>(
        &mut self,
        label: Label,
        op: impl FnOnce(&mut NativeEditor, u64) -> Result<(NativeEditOutcome, X), NativeHostError>,
    ) -> Result<(EditResult, X), String> {
        let page_before = self.caret_page()?;
        let editor = self.editor_slot()?;
        let revision = editor.session().revision();
        let (outcome, extra) = op(editor, revision).map_err(host_err)?;
        let changed = outcome.document_changed;
        if changed && outcome.history_changed {
            self.record(label);
        } else if matches!(label, Label::Named(_)) {
            self.typing_open = false;
        }
        let pages = if changed {
            let from = page_before.min(self.caret_page()?);
            (from..self.page_count()).collect()
        } else {
            Vec::new()
        };
        Ok((self.result(changed, pages)?, extra))
    }

    pub fn insert_text(&mut self, text: &str) -> Result<EditResult, String> {
        if self.story.is_some() {
            return self.story_insert(text);
        }
        self.preferred_x = None;
        self.block = None;
        self.run_edit(Label::Typing(text.to_string()), |editor, revision| {
            editor.replace_selection(revision, text).map(|o| (o, ()))
        })
        .map(|(result, ())| result)
    }

    fn native(&mut self, label: &str, command: NativeEditCommand) -> Result<EditResult, String> {
        if !matches!(command, NativeEditCommand::FormatTableCells { .. }) {
            self.block = None;
        }
        let command = match command {
            NativeEditCommand::MoveUp { extend_selection, preferred_x: None } => {
                NativeEditCommand::MoveUp { extend_selection, preferred_x: self.preferred_x }
            }
            NativeEditCommand::MoveDown { extend_selection, preferred_x: None } => {
                NativeEditCommand::MoveDown { extend_selection, preferred_x: self.preferred_x }
            }
            other => other,
        };
        let (result, preferred_x) =
            self.run_edit(Label::Named(label.to_string()), |editor, revision| {
                editor.execute_command(revision, command).map(|o| (o.outcome, o.preferred_x))
            })?;
        self.preferred_x = preferred_x;
        Ok(result)
    }

    fn set_focus(&mut self, target: NativeTextPosition, extend: bool) -> Result<EditResult, String> {
        self.preferred_x = None;
        self.block = None;
        let anchor = if extend { self.selection().anchor } else { target.clone() };
        self.run_edit(Label::Named("Move".into()), |editor, revision| {
            editor
                .set_selection(revision, NativeTextSelection { anchor, focus: target })
                .map(|o| (o, ()))
        })
        .map(|(result, ())| result)
    }

    /// Place the caret at page coordinates (page pixels at scale 1).
    pub fn hit_test(&mut self, page: u32, x: f64, y: f64, extend: bool) -> Result<EditResult, String> {
        self.check_page(page)?;
        self.editor_slot()?;
        self.last_click = Some((page, x, y));
        if let Some(result) = self.story_click(page, x, y, extend)? {
            return Ok(result);
        }
        let hit = self.core().native_hit_test(page, x, y).map_err(|err| err.to_string())?;
        if extend {
            let anchor = self.selection().anchor;
            if ops::different_cells_of_one_table(&anchor, &hit.position) {
                self.block_between(anchor, hit.position)?;
                return self.result(false, Vec::new());
            }
        }
        self.set_focus(hit.position, extend)
    }

    fn focus_caret(&self) -> Result<(NativeTextPosition, NativeCaretRect), String> {
        let focus = self.selection().focus;
        let caret = self.core().native_caret_rect(&focus).map_err(|err| err.to_string())?;
        Ok((focus, caret))
    }

    /// Home/End: the first/last caret position on the caret's visual line.
    /// The line is found by walking the paragraph's offsets while the caret
    /// rectangle stays on the same page and line, so a multi-column page
    /// keeps the caret in its own column.
    fn line_edge(&mut self, end: bool, extend: bool) -> Result<EditResult, String> {
        let (focus, caret) = self.focus_caret()?;
        let length = paragraph_at(self.core(), &focus)
            .map(|paragraph| paragraph.text.chars().count())
            .ok_or("the caret's paragraph was not found")?;
        let on_line = |this: &Self, offset: usize| -> bool {
            let probe = NativeTextPosition { scalar_offset: offset as u32, ..focus.clone() };
            // An offset the engine cannot place a caret at is not on the line.
            this.core()
                .native_caret_rect(&probe)
                .is_ok_and(|rect| rect.page == caret.page && (rect.y - caret.y).abs() < 0.5)
        };
        let mut edge = focus.scalar_offset as usize;
        if end {
            while edge < length && on_line(self, edge + 1) {
                edge += 1;
            }
        } else {
            while edge > 0 && on_line(self, edge - 1) {
                edge -= 1;
            }
        }
        self.set_focus(NativeTextPosition { scalar_offset: edge as u32, ..focus }, extend)
    }

    fn word_motion(&mut self, kind: &str, extend: bool) -> Result<EditResult, String> {
        let focus = self.selection().focus;
        let chars: Vec<char> = paragraph_at(self.core(), &focus)
            .map(|p| p.text.chars().collect())
            .unwrap_or_default();
        let n = chars.len();
        let off = (focus.scalar_offset as usize).min(n);
        let target = match kind {
            "wordBackward" => {
                if off == 0 {
                    return self.native("Move", NativeEditCommand::MoveLeft { extend_selection: extend });
                }
                let mut i = off;
                while i > 0 && !is_word(chars[i - 1]) {
                    i -= 1;
                }
                while i > 0 && is_word(chars[i - 1]) {
                    i -= 1;
                }
                i
            }
            _ => {
                if off == n {
                    return self.native("Move", NativeEditCommand::MoveRight { extend_selection: extend });
                }
                let mut i = off;
                if kind == "wordEnd" {
                    while i < n && !is_word(chars[i]) {
                        i += 1;
                    }
                    while i < n && is_word(chars[i]) {
                        i += 1;
                    }
                } else {
                    while i < n && is_word(chars[i]) {
                        i += 1;
                    }
                    while i < n && !is_word(chars[i]) {
                        i += 1;
                    }
                }
                i
            }
        };
        self.set_focus(NativeTextPosition { scalar_offset: target as u32, ..focus }, extend)
    }

    fn page_motion(&mut self, down: bool, extend: bool) -> Result<EditResult, String> {
        let (_, caret) = self.focus_caret()?;
        let target = if down { caret.page.checked_add(1) } else { caret.page.checked_sub(1) };
        match target.filter(|page| *page < self.page_count()) {
            Some(page) => {
                let hit = self
                    .core()
                    .native_hit_test(page, caret.x, caret.y + caret.height / 2.0)
                    .map_err(|err| err.to_string())?;
                self.set_focus(hit.position, extend)
            }
            None => self.document_edge(down, extend),
        }
    }

    fn document_edge(&mut self, end: bool, extend: bool) -> Result<EditResult, String> {
        let target = if end {
            last_editable_position(self.core())
        } else {
            first_editable_position(self.core())
        };
        let target = target.ok_or("this document has no editable text position")?;
        self.set_focus(target, extend)
    }

    /// Run a caret/edit command given as JSON. rhwp's `NativeEditCommand`
    /// (`{"command":"moveLeft","extendSelection":true}`, …) plus adapter
    /// motions: lineStart lineEnd wordForward wordBackward wordEnd
    /// paragraphForward paragraphBackward pageDown pageUp documentStart
    /// documentEnd collapse selectWord selectParagraph.
    pub fn edit_command(&mut self, json: &str) -> Result<EditResult, String> {
        let value: serde_json::Value = office_common::json::from_json(json)?;
        let name = value
            .get("command")
            .and_then(serde_json::Value::as_str)
            .ok_or("an edit command needs a string `command` field")?
            .to_string();
        let extend = value.get("extendSelection").and_then(serde_json::Value::as_bool).unwrap_or(false);
        self.editor_slot()?;
        if self.story.is_some() {
            if let Some(result) = self.story_command(&name, extend, &value)? {
                return Ok(result);
            }
        } else if name == "selectWord" {
            if let Some(result) = self.enter_story_at_click()? {
                return Ok(result);
            }
        }
        if let Some(result) = self.table_motion(&name, extend, &value)? {
            return Ok(result);
        }
        match name.as_str() {
            "lineStart" => self.line_edge(false, extend),
            "lineEnd" => self.line_edge(true, extend),
            "wordForward" | "wordBackward" | "wordEnd" => self.word_motion(&name, extend),
            "pageDown" => self.page_motion(true, extend),
            "pageUp" => self.page_motion(false, extend),
            "documentStart" => self.document_edge(false, extend),
            "documentEnd" => self.document_edge(true, extend),
            "paragraphForward" => {
                let focus = self.selection().focus;
                let len = paragraph_at(self.core(), &focus).map_or(0, |p| p.text.chars().count());
                if focus.scalar_offset as usize >= len {
                    self.native("Move", NativeEditCommand::MoveRight { extend_selection: extend })?;
                }
                self.native("Move", NativeEditCommand::End { extend_selection: extend })
            }
            "paragraphBackward" => {
                if self.selection().focus.scalar_offset == 0 {
                    self.native("Move", NativeEditCommand::MoveLeft { extend_selection: extend })?;
                }
                self.native("Move", NativeEditCommand::Home { extend_selection: extend })
            }
            "setCaret" => {
                let position = value.get("position").cloned().ok_or("setCaret needs a `position`")?;
                let position: NativeTextPosition =
                    serde_json::from_value(position).map_err(|err| format!("setCaret position: {err}"))?;
                self.set_focus(position, false)
            }
            "collapse" => {
                let focus = self.selection().focus;
                self.set_focus(focus, false)
            }
            "selectWord" => {
                let position = self.selection().focus;
                self.native(
                    "Select",
                    NativeEditCommand::SelectTextUnit { unit: NativeTextUnit::Word, position },
                )
            }
            "selectParagraph" => {
                self.native("Select", NativeEditCommand::Home { extend_selection: false })?;
                self.native("Select", NativeEditCommand::End { extend_selection: true })
            }
            _ => {
                let command: NativeEditCommand = serde_json::from_value(value)
                    .map_err(|err| format!("unknown edit command `{name}`: {err}"))?;
                let label = match &command {
                    NativeEditCommand::DeleteBackward {} | NativeEditCommand::DeleteForward {} => {
                        "Delete"
                    }
                    NativeEditCommand::SplitParagraph {} => "New Paragraph",
                    NativeEditCommand::JoinPreviousParagraph {} => "Join Paragraphs",
                    NativeEditCommand::FormatCharacters(_) => "Format",
                    NativeEditCommand::SetParagraphAlignment { .. } => "Align",
                    NativeEditCommand::CreateTable { .. } => "Insert Table",
                    _ => name.as_str(),
                }
                .to_string();
                self.native(&label, command)
            }
        }
    }

    fn toggle_format(&mut self, label: &str, which: &str) -> Result<EditResult, String> {
        let editor = self.editor_slot()?;
        let selection = editor.selection().clone();
        let session = editor.session();
        let formatting = editor
            .selection_formatting(session.revision(), session.font_generation(), &selection)
            .map_err(host_err)?;
        let on = |value: NativeFormattingValue<bool>| matches!(value, NativeFormattingValue::Uniform(true));
        let mut change = NativeCharacterFormatting::default();
        match which {
            "bold" => change.bold = Some(!on(formatting.bold)),
            "italic" => change.italic = Some(!on(formatting.italic)),
            "underline" => change.underline = Some(!on(formatting.underline)),
            _ => change.strikethrough = Some(!on(formatting.strikethrough)),
        }
        self.native(label, NativeEditCommand::FormatCharacters(change))
    }

    fn step_font_size(&mut self, delta: i32) -> Result<EditResult, String> {
        let editor = self.editor_slot()?;
        let selection = editor.selection().clone();
        let session = editor.session();
        let formatting = editor
            .selection_formatting(session.revision(), session.font_generation(), &selection)
            .map_err(host_err)?;
        let NativeFormattingValue::Uniform(size) = formatting.font_size else {
            return Err("the selection mixes font sizes; select text of one size".into());
        };
        let change = NativeCharacterFormatting {
            font_size: Some((size + delta).max(100)),
            ..Default::default()
        };
        self.native("Font Size", NativeEditCommand::FormatCharacters(change))
    }

    /// Run an engine catalog command (`command-map/engines/hwp.json` id).
    pub fn execute(&mut self, id: &str, params: &str) -> Result<EditResult, String> {
        let params = parse_params(params)?;
        let align = |alignment| NativeEditCommand::SetParagraphAlignment { alignment };
        if let Some(result) = self.execute_story(id, &params) {
            return result;
        }
        match id {
            "edit:undo" => self.undo(),
            "edit:redo" => self.redo(),
            "edit:select-all" => self.native("Select All", NativeEditCommand::SelectAll {}),
            "edit:delete" => self.native("Delete", NativeEditCommand::DeleteForward {}),
            "edit:copy" => {
                let editor = self.editor_slot()?;
                let payload = editor.copy_selection(editor.session().revision()).map_err(host_err)?;
                let mut result = self.result(false, Vec::new())?;
                result.text = Some(payload.plain_text);
                Ok(result)
            }
            "edit:cut" => {
                let (mut result, text) = self.run_edit(Label::Named("Cut".into()), |editor, revision| {
                    editor.cut_selection(revision).map(|(payload, o)| (o, payload.plain_text))
                })?;
                result.text = Some(text);
                Ok(result)
            }
            "edit:paste" => {
                let text = param_str(&params, "text")?.to_string();
                self.run_edit(Label::Named("Paste".into()), |editor, revision| {
                    editor.paste_text(revision, &text).map(|o| (o, ()))
                })
                .map(|(result, ())| result)
            }
            "format:bold" => self.toggle_format("Bold", "bold"),
            "format:italic" => self.toggle_format("Italic", "italic"),
            "format:underline" => self.toggle_format("Underline", "underline"),
            "format:strikethrough" => self.toggle_format("Strikethrough", "strikethrough"),
            "format:font-size-increase" => self.step_font_size(100),
            "format:font-size-decrease" => self.step_font_size(-100),
            "format:align-left" => self.native("Align Left", align(NativeParagraphAlignment::Left)),
            "format:align-center" => {
                self.native("Align Center", align(NativeParagraphAlignment::Center))
            }
            "format:align-right" => self.native("Align Right", align(NativeParagraphAlignment::Right)),
            "format:align-justify" => {
                self.native("Justify", align(NativeParagraphAlignment::Justify))
            }
            "format:align-distribute" => {
                self.native("Distribute", align(NativeParagraphAlignment::Distribute))
            }
            "format:align-split" => self.native("Split Align", align(NativeParagraphAlignment::Split)),
            "format:apply-style" => {
                let style_id = u8::try_from(param_u64(&params, "style_id", 0)?)
                    .map_err(|_| "parameter `style_id` must be below 256".to_string())?;
                self.native("Apply Style", NativeEditCommand::ApplyParagraphStyle { style_id })
            }
            "table:create" => {
                let rows = u16::try_from(param_u64(&params, "rows", 2)?)
                    .map_err(|_| "parameter `rows` is too large".to_string())?;
                let columns = u16::try_from(param_u64(&params, "columns", 2)?)
                    .map_err(|_| "parameter `columns` is too large".to_string())?;
                self.native("Insert Table", NativeEditCommand::CreateTable { rows, columns })
            }
            "table:insert-row-above" => {
                self.insert_row_at_caret("Insert Row Above", false)
            }
            "table:insert-row-below" => {
                self.insert_row_at_caret("Insert Row Below", true)
            }
            "table:insert-col-left" => {
                self.insert_column_at_caret("Insert Column Left", false)
            }
            "table:insert-col-right" => {
                self.insert_column_at_caret("Insert Column Right", true)
            }
            "table:delete-row" => self.delete_rows_at_caret("Delete Row"),
            "table:delete-col" => self.delete_columns_at_caret("Delete Column"),
            "table:delete" => {
                let position = self.selection().focus;
                self.native("Delete Table", NativeEditCommand::DeleteTableObject { position })
            }
            "insert:equation" => {
                let script = param_str(&params, "script")?.to_string();
                let font_size = params.get("font_size").and_then(serde_json::Value::as_u64);
                self.native(
                    "Insert Equation",
                    NativeEditCommand::InsertEquation {
                        script,
                        font_size: font_size.map(|v| v as u32),
                    },
                )
            }
            "insert:shape" => {
                let shape = match params.get("shape").and_then(serde_json::Value::as_str) {
                    None | Some("rectangle") => NativeSimpleShape::Rectangle,
                    Some("ellipse") => NativeSimpleShape::Ellipse,
                    Some("line") => NativeSimpleShape::Line,
                    Some(other) => return Err(format!("unknown shape `{other}`")),
                };
                let width = param_u64(&params, "width", 14_173)? as u32;
                let height = param_u64(&params, "height", 8_504)? as u32;
                self.native("Insert Shape", NativeEditCommand::InsertShape { shape, width, height })
            }
            _ => {
                if let Some(result) = self.execute_table(id, &params) {
                    return result;
                }
                if let Some(result) = self.execute_format(id, &params) {
                    return result;
                }
                if let Some(result) = self.execute_insert(id, &params) {
                    return result;
                }
                if let Some(result) = self.execute_page(id, &params) {
                    return result;
                }
                if let Some(result) = self.execute_view(id, &params) {
                    return result;
                }
                if let Some(result) = self.execute_extra(id, &params) {
                    return result;
                }
                Err(format!("`{id}` is not an engine command of the hwp catalog"))
            }
        }
    }

    // ------------------------------------------------------------------ save

    /// Write the document to `path` (temp file + rename) in `format`, or in the
    /// format it was opened or last saved in.
    pub fn save(&mut self, path: &Path, format: Option<SaveFormat>) -> Result<(), String> {
        let format = format.unwrap_or(self.format);
        let prepared = match &mut self.engine {
            Engine::Edit(editor) => editor.prepare_save(format.native()),
            Engine::View(session) => session.prepare_save(format.native()),
        }
        .map_err(host_err)?;
        let token = prepared.token();
        let tmp = path.with_extension(format!("{}.office-reader-tmp", format.extension()));
        let written = fs::write(&tmp, prepared.bytes()).and_then(|()| fs::rename(&tmp, path));
        if let Err(err) = written {
            let cleanup_err = if tmp.exists() { fs::remove_file(&tmp).err() } else { None };
            match &mut self.engine {
                Engine::Edit(editor) => editor.cancel_save(token),
                Engine::View(session) => session.cancel_save(token),
            }
            .map_err(host_err)?;
            return match cleanup_err {
                Some(rm) => Err(format!("{}: {err}; cleanup failed: {rm}", path.display())),
                None => Err(format!("{}: {err}", path.display())),
            };
        }
        match &mut self.engine {
            Engine::Edit(editor) => editor.acknowledge_save(token),
            Engine::View(session) => session.acknowledge_save(token),
        }
        .map_err(host_err)?;
        self.format = format;
        self.saved_state = self.state;
        self.typing_open = false;
        Ok(())
    }
}
