//! One deckcraft [`Session`] per Emacs buffer, with the conversions the Emacs side needs:
//! pixel coordinates of a slide rendered at a given width <-> slide points, PNG output, and
//! panic-free calls. Everything here is plain Rust so it is tested without Emacs.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Arc;
use std::time::Instant;

use office_common::job::JobCtx;

use deckcraft_engine::cmd::text::caret_line;
use deckcraft_engine::cmd::xfrm_of;
use deckcraft_engine::geom::Point;
use deckcraft_engine::model::ShapeId;
use deckcraft_engine::render::{RenderOpts, dpi_for_scale, render_layout, render_slide};
use deckcraft_engine::{DocState, EngineError, Mods, PointerEvent, PointerKind, Session, page_size};
use serde_json::{Value, json};

pub type R<T> = Result<T, String>;

/// Hit tolerance in screen pixels (deckcraft wants about 4 px, given in points).
const HIT_TOLERANCE_PX: f64 = 4.0;

/// Run `f`, turning a panic into an error so it never unwinds across the module boundary.
pub fn guard<T>(f: impl FnOnce() -> R<T>) -> R<T> {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(r) => r,
        Err(payload) => Err(format!("panic in deck module: {}", deckcraft_engine::guard::panic_message(payload.as_ref()))),
    }
}

/// Modifier symbols as Emacs `event-modifiers` reports them: `shift`; `meta`/`alt` -> Alt;
/// `control`/`super` -> the command modifier (Ctrl on Linux, Cmd on macOS). Others are ignored.
pub fn mods_from_names<S: AsRef<str>>(names: &[S]) -> Mods {
    let mut m = Mods::default();
    for n in names {
        match n.as_ref() {
            "shift" => m.shift = true,
            "meta" | "alt" => m.alt = true,
            "control" | "super" | "cmd" => m.cmd = true,
            _ => {}
        }
    }
    m
}

/// A mouse gesture step, named as the Emacs side passes it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PointerAction {
    Down,
    Drag,
    Up,
    Move,
    DoubleClick,
    TripleClick,
    ContextClick,
}

impl PointerAction {
    pub fn parse(name: &str) -> R<Self> {
        Ok(match name {
            "down" => Self::Down,
            "drag" => Self::Drag,
            "up" => Self::Up,
            "move" => Self::Move,
            "double-click" => Self::DoubleClick,
            "triple-click" => Self::TripleClick,
            "context-click" => Self::ContextClick,
            other => return Err(format!("unknown pointer kind `{other}` (down, drag, up, move, double-click, triple-click, context-click)")),
        })
    }

    fn kind(self) -> PointerKind {
        match self {
            Self::Down => PointerKind::Down,
            Self::Drag => PointerKind::Drag,
            Self::Up => PointerKind::Up,
            Self::Move => PointerKind::Move,
            Self::DoubleClick => PointerKind::DoubleClick,
            Self::TripleClick => PointerKind::TripleClick,
            Self::ContextClick => PointerKind::ContextClick,
        }
    }
}

/// A presentation taken for a background save: shared with the session, so a worker thread can
/// write it while the session goes on.
pub struct SaveSnapshot {
    doc: Arc<deckcraft_engine::model::Presentation>,
    uid: u64,
    path: String,
    format: &'static str,
}

impl SaveSnapshot {
    /// Encode the snapshot and replace its file; runs on a worker thread.
    pub fn write(&self, ctx: &JobCtx) -> R<()> {
        ctx.progress(0.05, "encode");
        ctx.check()?;
        let bytes = engine(deckcraft_engine::cmd::file::save_bytes(&self.doc, self.format))?;
        ctx.progress(0.7, "encode");
        office_common::atomic::write_atomic(std::path::Path::new(&self.path), &bytes, Some(ctx), 0.7, 1.0)
    }
}

pub struct Deck {
    pub(crate) session: Session,
    last_render_ms: f64,
    edit_view: bool,
}

fn engine<T>(r: deckcraft_engine::Result<T>) -> R<T> {
    r.map_err(|e| e.to_string())
}

impl Deck {
    pub(crate) fn from_session(session: Session) -> Self {
        Deck { session, last_render_ms: 0.0, edit_view: false }
    }

    /// Open a presentation file (PPTX, PPT, ODP or deckcraft's own format).
    pub fn open(path: &str) -> R<Self> {
        let mut session = Session::new();
        engine(session.execute("file.open", &json!({ "path": path })))?;
        Ok(Self::from_session(session))
    }

    /// A new presentation with one title slide.
    pub fn new_blank() -> R<Self> {
        let mut session = Session::new();
        engine(session.execute("file.new", &json!({})))?;
        Ok(Self::from_session(session))
    }

    fn st(&self) -> R<&DocState> {
        engine(self.session.doc())
    }

    fn exec(&mut self, id: &str, params: Value) -> R<Value> {
        self.session.ui_requests.clear();
        engine(self.session.execute(id, &params))
    }

    /// Pixels per point for a slide rendered `width` pixels wide.
    fn scale(&self, width: f64) -> R<f64> {
        let page = page_size(self.st()?);
        if !(width.is_finite() && width > 0.0) || page.width <= 0.0 {
            return Err(format!("invalid render width {width}"));
        }
        Ok(width / page.width)
    }

    pub fn slide_count(&self) -> R<usize> {
        Ok(self.st()?.doc.slides.len())
    }

    /// The presentation as it is now.
    pub fn presentation(&self) -> R<&deckcraft_engine::model::Presentation> {
        Ok(&self.st()?.doc)
    }

    /// Write a copy of the deck to `path` as an OpenDocument presentation; the deck keeps its
    /// path and modified state. Returns the size of the file.
    pub fn save_odp(&self, path: &str) -> R<usize> {
        let bytes = crate::odp::write_odp(self.presentation()?)?;
        std::fs::write(path, &bytes).map_err(|e| format!("{path}: {e}"))?;
        Ok(bytes.len())
    }

    /// Slide width and height in points.
    pub fn slide_size(&self) -> R<(f64, f64)> {
        let s = self.st()?.doc.slide_size;
        Ok((s.width, s.height))
    }

    /// `[{name, slides: [index…]}]` in deck order.
    pub fn sections(&self) -> R<Value> {
        let doc = &self.st()?.doc;
        let secs = doc
            .sections
            .iter()
            .map(|sec| {
                let slides: Vec<usize> = sec.slides.iter().filter_map(|id| doc.slides.iter().position(|s| s.id == *id)).collect();
                json!({ "name": sec.name, "slides": slides })
            })
            .collect();
        Ok(Value::Array(secs))
    }

    fn check_slide(&self, i: usize) -> R<()> {
        let n = self.slide_count()?;
        if i < n { Ok(()) } else { Err(format!("slide index {i} out of range (deck has {n} slides)")) }
    }

    pub fn notes(&self, i: usize) -> R<String> {
        self.check_slide(i)?;
        Ok(self.st()?.doc.slides[i].notes.text())
    }

    pub fn set_notes(&mut self, i: usize, text: &str) -> R<()> {
        self.check_slide(i)?;
        self.exec("slide.notes", json!({ "index": i, "text": text })).map(|_| ())
    }

    /// Text of every text-bearing shape on slide `i`, one shape per line, in z-order.
    pub fn slide_text(&self, i: usize) -> R<String> {
        self.check_slide(i)?;
        let slide = &self.st()?.doc.slides[i];
        Ok(slide.shapes.iter().filter_map(|s| s.text.as_ref()).map(|t| t.text()).filter(|t| !t.is_empty()).collect::<Vec<_>>().join("\n"))
    }

    pub fn current_slide(&self) -> R<usize> {
        Ok(self.st()?.selection.slide)
    }

    /// Make slide `i` current: hit tests, pointer gestures and keys act on it.
    pub fn goto_slide(&mut self, i: usize) -> R<()> {
        self.check_slide(i)?;
        self.exec("slide.go", json!({ "index": i })).map(|_| ())
    }

    /// Editor rendering (placeholder prompts and outlines) instead of the show look.
    pub fn set_edit_view(&mut self, on: bool) {
        self.edit_view = on;
    }

    fn render(&mut self, i: usize, width: u32, edit: bool) -> R<Vec<u8>> {
        self.check_slide(i)?;
        let scale = self.scale(f64::from(width))?;
        let start = Instant::now();
        let img = render_slide(&self.st()?.doc, i, &RenderOpts { scale, edit, ..Default::default() });
        if img.width == 0 || img.height == 0 {
            return Err(format!("slide {i} rendered empty"));
        }
        let png = img.to_png_at(dpi_for_scale(scale));
        self.last_render_ms = start.elapsed().as_secs_f64() * 1000.0;
        Ok(png)
    }

    /// Slide `i` as PNG bytes, `width` pixels wide.
    pub fn render_slide(&mut self, i: usize, width: u32) -> R<Vec<u8>> {
        let edit = self.edit_view;
        self.render(i, width, edit)
    }

    /// Slide `i` as PNG bytes turned clockwise by `rotation` degrees and, with `invert`, with
    /// its colours inverted (the dark view).
    pub fn render_slide_as(&mut self, i: usize, width: u32, rotation: i64, invert: bool) -> R<Vec<u8>> {
        let png = self.render_slide(i, width)?;
        office_common::image::transform_png(png, rotation, invert)
    }

    /// Slide `i` as a PNG thumbnail (always the show look).
    pub fn thumbnail(&mut self, i: usize, width: u32) -> R<Vec<u8>> {
        self.render(i, width, false)
    }

    /// The thumbnail of slide `i` turned by `rotation` degrees and inverted when `invert`.
    pub fn thumbnail_as(&mut self, i: usize, width: u32, rotation: i64, invert: bool) -> R<Vec<u8>> {
        let png = self.thumbnail(i, width)?;
        office_common::image::transform_png(png, rotation, invert)
    }

    /// `[{name, layouts: [name…]}]`: the slide masters and their layouts.
    pub fn masters(&self) -> R<Value> {
        let masters = self
            .st()?
            .doc
            .masters
            .iter()
            .map(|m| json!({ "name": m.name, "layouts": m.layouts.iter().map(|l| l.name.clone()).collect::<Vec<_>>() }))
            .collect();
        Ok(Value::Array(masters))
    }

    /// Layout `layout` of master `master` (the master itself when `layout` is `None`) as PNG
    /// bytes `width` pixels wide, turned and inverted as [`Deck::render_slide_as`] does.
    pub fn render_layout_as(&mut self, master: usize, layout: Option<usize>, width: u32, rotation: i64, invert: bool) -> R<Vec<u8>> {
        {
            let doc = &self.st()?.doc;
            let m = doc.masters.get(master).ok_or_else(|| format!("master {master} out of range (deck has {})", doc.masters.len()))?;
            if layout.is_some_and(|l| l >= m.layouts.len()) {
                return Err(format!("layout {} out of range (master has {})", layout.unwrap_or_default(), m.layouts.len()));
            }
        }
        let scale = self.scale(f64::from(width))?;
        let img = render_layout(&self.st()?.doc, master, layout, &RenderOpts { scale, edit: self.edit_view, ..Default::default() });
        if img.width == 0 || img.height == 0 {
            return Err("layout rendered empty".to_string());
        }
        office_common::image::transform_png(img.to_png_at(dpi_for_scale(scale)), rotation, invert)
    }

    /// Milliseconds the last render (rasterize + PNG encode) took.
    pub fn last_render_ms(&self) -> f64 {
        self.last_render_ms
    }

    /// What pixel (`x`, `y`) of the current slide rendered `width` wide hits: `{kind, id, …}`
    /// (`shape`, `resize` with `handle` 0..8 = NW N NE E SE S SW W, `rotate`, `adjust`, …).
    pub fn hit_test(&self, x: f64, y: f64, width: f64) -> R<Option<Value>> {
        let scale = self.scale(width)?;
        let hit = self.session.hit_test(Point::new(x / scale, y / scale), HIT_TOLERANCE_PX / scale);
        hit.map(|h| serde_json::to_value(h).map_err(|e| e.to_string())).transpose()
    }

    /// Bounding box `[x, y, w, h]` in pixels of shape `id` on the current slide.
    pub fn shape_rect(&self, id: u32, width: f64) -> R<Option<[f64; 4]>> {
        let scale = self.scale(width)?;
        let st = self.st()?;
        Ok(st.shape(ShapeId(id)).map(|sh| {
            let x = xfrm_of(&st.doc, &st.selection, sh);
            [x.x * scale, x.y * scale, x.w * scale, x.h * scale]
        }))
    }

    pub fn selection(&self) -> R<Value> {
        serde_json::to_value(&self.st()?.selection).map_err(|e| e.to_string())
    }

    /// Select shapes `ids` on the current slide (empty: select nothing).
    pub fn set_selection(&mut self, ids: &[u32]) -> R<()> {
        self.exec("edit.select", json!({ "ids": ids })).map(|_| ())
    }

    /// One mouse gesture step at pixel (`x`, `y`): selecting, moving and resizing shapes, or
    /// placing the text caret; a finished drag is one undo step.
    pub fn pointer(&mut self, action: PointerAction, x: f64, y: f64, mods: Mods, width: f64) -> R<Value> {
        let scale = self.scale(width)?;
        let ev = PointerEvent { kind: action.kind(), x: x / scale, y: y / scale, mods, tol: HIT_TOLERANCE_PX / scale, pressure: None };
        engine(self.session.pointer(ev))
    }

    /// A key press (`Enter`, `Escape`, `Backspace`, `ArrowLeft`, `Home`, a character…).
    pub fn key(&mut self, name: &str, mods: Mods) -> R<Value> {
        engine(self.session.key(name, mods))
    }

    /// Type `text` into the text being edited (or replace the selected shape's text).
    pub fn type_text(&mut self, text: &str) -> R<Value> {
        engine(self.session.type_text(text))
    }

    /// The caret line `[x1, y1, x2, y2]` in pixels while editing slide text.
    pub fn caret_rect(&self, width: f64) -> R<Option<[f64; 4]>> {
        let scale = self.scale(width)?;
        let st = self.st()?;
        Ok(st
            .selection
            .text
            .as_ref()
            .and_then(|t| caret_line(st, t))
            .map(|(a, b)| [a.x * scale, a.y * scale, b.x * scale, b.y * scale]))
    }

    /// Run engine command `id` with JSON `params`; the result as JSON.
    pub fn execute(&mut self, id: &str, params: &str) -> R<String> {
        let params: Value = if params.trim().is_empty() {
            json!({})
        } else {
            serde_json::from_str(params).map_err(|e| format!("invalid JSON parameters for `{id}`: {e}"))?
        };
        let r = self.exec(id, params)?;
        serde_json::to_string(&r).map_err(|e| e.to_string())
    }

    /// Run engine command `id` for the host's own bookkeeping (comments, guides, inspections to
    /// draw panes): the UI requests the previous command queued stay queued for the host to read.
    pub fn query(&mut self, id: &str, params: &str) -> R<String> {
        let pending = std::mem::take(&mut self.session.ui_requests);
        let out = self.execute(id, params);
        self.session.ui_requests = pending;
        out
    }

    /// Where `file.recovery.save`, `file.recovery.open` and `file.recovery.discard` keep the
    /// AutoRecover files; without it they fail with "no recovery folder is set".
    pub fn set_recovery_dir(&mut self, dir: &str) {
        self.session.recovery_dir = Some(std::path::PathBuf::from(dir));
    }

    /// The UI requests the last command queued as a JSON array (`{kind: "dialog", id, params}`,
    /// `pane`, `startShow`, `message`, `pickFile`, `media`); empties the queue.
    pub fn take_ui_requests(&mut self) -> R<String> {
        serde_json::to_string(&std::mem::take(&mut self.session.ui_requests)).map_err(|e| e.to_string())
    }

    /// Every engine command `[{id, label, menu, shortcut, params, enabled}]` as JSON.
    pub fn commands(&self) -> R<String> {
        serde_json::to_string(&self.session.commands()).map_err(|e| e.to_string())
    }

    fn history_step(&mut self, id: &str) -> R<bool> {
        match self.session.execute(id, &json!({})) {
            Ok(_) => Ok(true),
            Err(EngineError::Disabled(..)) => Ok(false),
            Err(e) => Err(e.to_string()),
        }
    }

    /// Undo one step; `false` when there is nothing to undo.
    pub fn undo(&mut self) -> R<bool> {
        self.history_step("edit.undo")
    }

    /// Redo one step; `false` when there is nothing to redo.
    pub fn redo(&mut self) -> R<bool> {
        self.history_step("edit.redo")
    }

    /// Differs from the last saved state (undoing back to it clears the flag).
    pub fn modified_p(&self) -> R<bool> {
        Ok(self.st()?.is_dirty())
    }

    /// Take what a background save needs, on the calling thread: the presentation is shared, not
    /// copied, so this costs nothing and edits made afterwards never reach the snapshot.  `None`
    /// for a format the engine's own `file.saveAs` must write.
    pub fn begin_save(&self, path: &str) -> R<Option<SaveSnapshot>> {
        let state = self.st()?;
        let format = match deckcraft_engine::cmd::file::writable_format_for_path(path) {
            Some(format @ ("pptx" | "potx" | "ppsx")) => format,
            _ => return Ok(None),
        };
        Ok(Some(SaveSnapshot { doc: Arc::clone(&state.doc), uid: state.uid, path: path.to_string(), format }))
    }

    /// The save ended: the file holds the snapshot, so the deck is clean unless it was edited
    /// since [`Deck::begin_save`].
    pub fn finish_save(&mut self, snapshot: SaveSnapshot) -> R<()> {
        engine(deckcraft_engine::cmd::file::mark_saved_snapshot(&mut self.session, snapshot.uid, snapshot.doc, Some(snapshot.path)))
    }

    /// Write the presentation to `path` as PPTX; the undo history is kept.
    pub fn save(&mut self, path: &str) -> R<()> {
        self.exec("file.saveAs", json!({ "path": path, "format": "pptx" })).map(|_| ())
    }
}
