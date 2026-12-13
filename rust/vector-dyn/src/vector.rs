//! One vectorcraft [`Session`] per Emacs buffer, with the conversions the Emacs side needs:
//! a view (zoom and centre in document points) rendered to PNG, JSON commands, and panic-free
//! calls. Everything here is plain Rust so it is tested without Emacs.

use craft_geom::Affine;
use serde_json::{Value, json};
use vectorcraft_engine::{Session, UiRequest, ViewInfo};
use vectorcraft_tools::catalog::all_tools;
pub use vectorcraft_tools::Mods;
use vectorcraft_tools::{PointerEvent, PointerKind};
use craft_geom::Point;
use vectorcraft_render::{RenderOptions, Renderer};

pub type R<T> = Result<T, String>;

fn engine<T, E: std::fmt::Display>(r: Result<T, E>) -> R<T> {
    r.map_err(|e| e.to_string())
}

pub struct Vector {
    pub(crate) session: Session,
    renderer: Renderer,
}

impl Vector {
    /// Open a drawing; DWG stays refused because no conversion worker is ever configured.
    pub fn open(path: &str) -> R<Self> {
        let mut v = Vector { session: Session::new(), renderer: Renderer::new() };
        let opened = v.exec("document.open", json!({ "path": path }))?;
        if opened.is_null() {
            return Err(format!("{path}: opening needs a dialog answer the module cannot give"));
        }
        Ok(v)
    }

    pub fn exec(&mut self, id: &str, params: Value) -> R<Value> {
        engine(self.session.execute(id, &params))
    }

    pub fn execute(&mut self, id: &str, params: &str) -> R<String> {
        let params: Value = if params.trim().is_empty() { json!({}) } else { engine(serde_json::from_str(params))? };
        let r = self.exec(id, params)?;
        engine(serde_json::to_string(&r))
    }

    pub fn commands(&self) -> R<String> {
        engine(serde_json::to_string(&self.session.commands()))
    }

    /// The first artboard's rectangle as (x0, y0, x1, y1) in points.
    pub fn bounds(&self) -> R<[f64; 4]> {
        let doc = &engine(self.session.doc())?.doc;
        let r = doc.artboards.first().ok_or("document has no artboard")?.rect;
        Ok([r.x0, r.y0, r.x1, r.y1])
    }

    /// The view that fits the first artboard into WIDTH x HEIGHT pixels: (scale, centre x, centre y).
    pub fn fit_view(&self, width: u32, height: u32) -> R<(f64, f64, f64)> {
        let [x0, y0, x1, y1] = self.bounds()?;
        let z = (f64::from(width) / (x1 - x0)).min(f64::from(height) / (y1 - y0)) * 0.95;
        Ok((z, (x0 + x1) / 2.0, (y0 + y1) / 2.0))
    }

    /// The document as PNG, WIDTH x HEIGHT pixels, ZOOM pixels per point, centred on (CX, CY).
    pub fn render(&mut self, width: u32, height: u32, zoom: f64, cx: f64, cy: f64) -> R<Vec<u8>> {
        if !(zoom.is_finite() && zoom > 0.0) || width == 0 || height == 0 {
            return Err(format!("invalid view {width}x{height} at zoom {zoom}"));
        }
        let doc = engine(self.session.doc())?.doc.clone();
        let view = Affine::translate((f64::from(width) / 2.0, f64::from(height) / 2.0)) * Affine::scale(zoom) * Affine::translate((-cx, -cy));
        let opts = RenderOptions { background: Some([255, 255, 255, 255]), ..RenderOptions::default() };
        self.renderer.render(&doc, width, height, view, &opts).to_png()
    }

    /// Every engine tool as JSON: [{id, label, shortcut, icon}].
    pub fn tools(&self) -> R<String> {
        let all: Vec<_> = all_tools().collect();
        engine(serde_json::to_string(&all))
    }

    pub fn tool(&self) -> String {
        self.session.tool_id().to_string()
    }

    pub fn select_tool(&mut self, id: &str, zoom: f64) -> R<()> {
        if !all_tools().any(|t| t.id == id) {
            return Err(format!("unknown tool `{id}`"));
        }
        engine(self.session.select_tool(id, view(zoom)))
    }

    /// One mouse step (down, drag, up, move, double-click, triple-click) at document point (X, Y).
    /// Returns what the engine asks of the host as JSON: [{kind, ...}].
    pub fn pointer(&mut self, kind: &str, x: f64, y: f64, mods: Mods, zoom: f64) -> R<String> {
        let kind = match kind {
            "down" => PointerKind::Down,
            "drag" => PointerKind::Drag,
            "up" => PointerKind::Up,
            "move" => PointerKind::Move,
            "double-click" => PointerKind::DoubleClick,
            "triple-click" => PointerKind::TripleClick,
            other => return Err(format!("unknown pointer step `{other}`")),
        };
        let ev = PointerEvent { kind, pos: Point::new(x, y), mods, backquote: false, pressure: 1.0, pen: None };
        let requests = engine(self.session.pointer(&ev, view(zoom)))?;
        let out: Vec<Value> = requests.iter().map(ui_request).collect();
        engine(serde_json::to_string(&out))
    }

    pub fn undo(&mut self) -> R<bool> {
        self.history_step("edit.undo")
    }

    pub fn redo(&mut self) -> R<bool> {
        self.history_step("edit.redo")
    }

    fn history_step(&mut self, id: &str) -> R<bool> {
        match self.session.execute(id, &json!({})) {
            Ok(_) => Ok(true),
            Err(_) => Ok(false),
        }
    }

    pub fn modified_p(&self) -> R<bool> {
        Ok(engine(self.session.doc())?.is_dirty())
    }

    /// Write the drawing to PATH in FORMAT (`vectorcraft`, `svg`, `svgz`, `pdf`, `ai`, `eps`, `dxf`).
    pub fn save(&mut self, path: &str, format: &str) -> R<()> {
        if format == "dxf" {
            return self.exec("document.exportDxf", json!({ "path": path })).map(|_| ());
        }
        let mut params = json!({ "path": path, "format": format });
        if format == "svg" || format == "svgz" {
            params["svg"] = json!({});
        }
        self.exec("file.saveCopy", params).map(|_| ())
    }
}

fn view(zoom: f64) -> ViewInfo {
    ViewInfo { zoom, ..ViewInfo::default() }
}

fn ui_request(r: &UiRequest) -> Value {
    match r {
        UiRequest::Dialog(id, params) => json!({"kind": "dialog", "id": id, "params": params}),
        UiRequest::Panel(id) => json!({"kind": "panel", "id": id}),
        UiRequest::SwitchTool(id) => json!({"kind": "tool", "id": id}),
        UiRequest::Status(text) => json!({"kind": "status", "text": text}),
        UiRequest::Place(params) => json!({"kind": "place", "params": params}),
        UiRequest::HeldPress { .. } => json!({"kind": "held"}),
    }
}

/// Modifier flags from the names `event-modifiers` gives.
pub fn mods_from_names(names: &[String]) -> Mods {
    let has = |n: &str| names.iter().any(|m| m == n);
    Mods { shift: has("shift"), alt: has("meta") || has("alt"), cmd: has("super") || has("control"), ctrl: false, space: false }
}
