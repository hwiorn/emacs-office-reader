//! A PDF document session over the pdfcraft engine (`pdfcraft_automation::Automation`).
//!
//! Pages are 0-based here; the engine's tools number them from 1, which this adapter converts.
//! Geometry is in points of the displayed page with the origin at its top-left, y down.
//!
//! The modified state follows the engine's undo history rather than a dirty bit: each undo step
//! gets an id, saving records the id on top, and the document is modified when the top id is
//! not the saved one. Undoing back to the saved state clears it.

use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;

use pdfcraft_automation::{Automation, Content};
use pdfcraft_engine::{render_password_for, DocId, Document};
use pdfcraft_render::{PageRenderer, PageText, RenderConfig};
use serde_json::{json, Map, Value};

use crate::fonts;

/// Highest render resolution the engine allows (dots per inch).
const MAX_DPI: f64 = 600.0;

/// The undo history as ids, mirrored from the engine's step count.
#[derive(Clone, Debug, Default)]
struct History {
    undo: Vec<u64>,
    redo: Vec<u64>,
    next: u64,
    /// The id on top when the file was last saved; `None` is the state as opened.
    saved: Option<u64>,
    /// A change the engine keeps no undo step for was made since saving.
    unrecorded: bool,
}

impl History {
    fn fresh(&mut self) -> u64 {
        self.next += 1;
        self.next
    }

    /// Record what an edit did to the engine's undo depth (`before` → `after` steps).
    fn record(&mut self, before: usize, after: usize) {
        self.redo.clear();
        if after > before {
            for _ in before..after {
                let id = self.fresh();
                self.undo.push(id);
            }
        } else if after == before && after > 0 {
            // The engine merged this change into the last step.
            let id = self.fresh();
            if let Some(top) = self.undo.last_mut() {
                *top = id;
            }
        } else if after < before {
            // The engine dropped its oldest steps; the saved state may be among them.
            let drop = self.undo.len().saturating_sub(after);
            self.undo.drain(..drop);
            let id = self.fresh();
            self.undo.push(id);
            self.undo.truncate(after.max(1));
            self.unrecorded = true;
        } else {
            self.unrecorded = true;
        }
    }

    fn undone(&mut self) {
        if let Some(id) = self.undo.pop() {
            self.redo.push(id);
        }
    }

    fn redone(&mut self) {
        if let Some(id) = self.redo.pop() {
            self.undo.push(id);
        }
    }

    fn saved_now(&mut self) {
        self.saved = self.undo.last().copied();
        self.unrecorded = false;
    }

    fn modified(&self) -> bool {
        self.unrecorded || self.undo.last().copied() != self.saved
    }
}

/// The text layer of the displayed pages, rebuilt when the displayed bytes change.
struct TextLayer {
    display: Arc<Vec<u8>>,
    renderer: PageRenderer,
    pages: HashMap<usize, Arc<PageText>>,
}

/// One open PDF.
pub struct PdfSession {
    auto: Automation,
    doc: u64,
    text: Option<TextLayer>,
    history: History,
}

/// The JSON part of a tool's output (the last one), or `null`.
fn json_of(parts: Vec<Content>) -> Value {
    parts
        .into_iter()
        .filter_map(|p| match p {
            Content::Json(v) => Some(v),
            Content::Png { .. } => None,
        })
        .last()
        .unwrap_or(Value::Null)
}

/// Whether point (`x`, `y`) lies in `rect` [x0, y0, x1, y1] (either corner order).
pub fn rect_contains(rect: &Value, x: f64, y: f64) -> bool {
    let Some(r) = rect.as_array().filter(|r| r.len() == 4) else {
        return false;
    };
    let n: Vec<f64> = r.iter().filter_map(Value::as_f64).collect();
    n.len() == 4
        && x >= n[0].min(n[2])
        && x <= n[0].max(n[2])
        && y >= n[1].min(n[3])
        && y <= n[1].max(n[3])
}

impl PdfSession {
    /// Open the PDF at `path` (with `password` for an encrypted one).
    pub fn open(path: &Path, password: Option<&str>) -> Result<Self, String> {
        // Korean text the document does not embed draws with an installed face.
        fonts::activate_renderer()?;
        let mut auto = Automation::new();
        let mut args = json!({ "path": path.to_string_lossy() });
        if let Some(p) = password {
            args["password"] = json!(p);
        }
        let opened = json_of(auto.call("doc_open", &args).map_err(|e| e.to_string())?);
        let doc = opened["doc"]
            .as_u64()
            .or_else(|| opened["id"].as_u64())
            .ok_or("the engine returned no document id")?;
        Ok(Self {
            auto,
            doc,
            text: None,
            history: History::default(),
        })
    }

    fn document(&self) -> Result<&Document, String> {
        self.auto
            .session()
            .get(DocId(self.doc))
            .ok_or_else(|| "the document is closed".to_string())
    }

    /// Call engine tool `name` with `args`; the document id is added when the tool takes one.
    fn call(&mut self, name: &str, mut args: Value) -> Result<Value, String> {
        if let Some(map) = args.as_object_mut() {
            if !map.contains_key("doc") && takes_doc(name) {
                map.insert("doc".into(), json!(self.doc));
            }
        }
        self.auto
            .call(name, &args)
            .map(json_of)
            .map_err(|e| e.to_string())
    }

    pub fn page_count(&self) -> Result<usize, String> {
        Ok(self.document()?.info.pages.len())
    }

    fn check_page(&self, page: usize) -> Result<(), String> {
        let n = self.page_count()?;
        if page >= n {
            return Err(format!(
                "page {page} is out of range: the document has {n} pages (0-based)"
            ));
        }
        Ok(())
    }

    /// Displayed size of `page` in points (after its rotation).
    pub fn page_size(&self, page: usize) -> Result<(f64, f64), String> {
        self.check_page(page)?;
        let info = &self.document()?.info.pages[page];
        Ok((f64::from(info.width), f64::from(info.height)))
    }

    /// `page` as a PNG `width` pixels wide (the height follows the page's proportions).
    pub fn render_png(&mut self, page: usize, width: u32) -> Result<Vec<u8>, String> {
        let (w, _) = self.page_size(page)?;
        if width == 0 {
            return Err("width must be positive".into());
        }
        let dpi = (f64::from(width) * 72.0 / w).clamp(1.0, MAX_DPI);
        let args = json!({ "doc": self.doc, "page": page + 1, "dpi": dpi });
        let parts = self
            .auto
            .call("page_render", &args)
            .map_err(|e| e.to_string())?;
        parts
            .into_iter()
            .find_map(|p| match p {
                Content::Png { data, .. } => Some(data),
                Content::Json(_) => None,
            })
            .ok_or_else(|| "the engine returned no image".to_string())
    }

    /// The text layer of `page`: glyphs with their boxes, lines and word breaks.
    fn page_text(&mut self, page: usize) -> Result<Arc<PageText>, String> {
        self.check_page(page)?;
        let (display, password) = {
            let doc = self.document()?;
            (doc.display.clone(), doc.password.clone())
        };
        let stale = self
            .text
            .as_ref()
            .is_none_or(|t| !Arc::ptr_eq(&t.display, &display));
        if stale {
            let password = render_password_for(display.clone(), password.as_deref());
            let config = RenderConfig { password: password.as_deref().map(Arc::from), ..Default::default() };
            let renderer = PageRenderer::new(display.clone(), config);
            self.text = Some(TextLayer {
                display,
                renderer,
                pages: HashMap::new(),
            });
        }
        let layer = self.text.as_mut().ok_or("no text layer")?;
        if let Some(t) = layer.pages.get(&page) {
            return Ok(t.clone());
        }
        let text = Arc::new(
            layer
                .renderer
                .filtered_text(page, pdfcraft_render::text::TextFilter::default())?,
        );
        layer.pages.insert(page, text.clone());
        Ok(text)
    }

    /// The text of `page` in reading order, lines separated by newlines.
    pub fn text(&mut self, page: usize) -> Result<String, String> {
        Ok(self.page_text(page)?.plain_text())
    }

    /// Every glyph of `page`: `[{text, rect, line, space_before}]`.
    pub fn glyphs(&mut self, page: usize) -> Result<Value, String> {
        let t = self.page_text(page)?;
        Ok(Value::Array(
            t.glyphs
                .iter()
                .enumerate()
                .map(|(i, g)| {
                    json!({ "text": g.text, "rect": g.rect, "line": t.line_of.get(i), "space_before": t.space_before.get(i) })
                })
                .collect(),
        ))
    }

    /// The word under (`x`, `y`) on `page`, or nearest it: `{start, end, text, rects}` with
    /// glyph indexes `start..end`; `null` when the page has no text.
    pub fn word_at(&mut self, page: usize, x: f64, y: f64) -> Result<Value, String> {
        let t = self.page_text(page)?;
        let Some(i) = t
            .glyph_at(x as f32, y as f32)
            .or_else(|| t.nearest(x as f32, y as f32))
        else {
            return Ok(Value::Null);
        };
        // `word_at` gives the first and last glyph; `end` here is exclusive.
        let (start, end) = t
            .word_at(i)
            .map_or((i, i + 1), |(first, last)| (first, last + 1));
        Ok(
            json!({ "start": start, "end": end, "text": t.text_of(start..end), "rects": t.line_rects(start..end) }),
        )
    }

    /// The glyph index under (`x`, `y`), or nearest it; `None` when the page has no text.
    pub fn glyph_at(&mut self, page: usize, x: f64, y: f64) -> Result<Option<usize>, String> {
        let t = self.page_text(page)?;
        Ok(t.glyph_at(x as f32, y as f32)
            .or_else(|| t.nearest(x as f32, y as f32)))
    }

    /// One rectangle per line for glyphs `start..end` of `page`, and their text.
    pub fn line_rects(&mut self, page: usize, start: usize, end: usize) -> Result<Value, String> {
        let t = self.page_text(page)?;
        let end = end.min(t.glyphs.len());
        let start = start.min(end);
        Ok(json!({ "text": t.text_of(start..end), "rects": t.line_rects(start..end) }))
    }

    /// Every match of `query` (case-insensitive): `[{page, text, rects}]`, pages 0-based.
    pub fn find(&mut self, query: &str) -> Result<Value, String> {
        let out = self.call("text_find", json!({ "query": query, "limit": 10_000 }))?;
        let matches = out["matches"].as_array().cloned().unwrap_or_default();
        Ok(Value::Array(
            matches
                .into_iter()
                .map(|mut m| {
                    let page = m["page"].as_u64().unwrap_or(1).saturating_sub(1);
                    m["page"] = json!(page);
                    m
                })
                .collect(),
        ))
    }

    /// The bookmarks: `[{title, page, children}]`, pages 0-based (`null` for no page).
    pub fn outline(&self) -> Result<Value, String> {
        fn item(i: &pdfcraft_render::OutlineItem) -> Value {
            json!({ "title": i.title, "page": i.page, "children": i.children.iter().map(item).collect::<Vec<_>>() })
        }
        Ok(Value::Array(
            self.document()?.info.outline.iter().map(item).collect(),
        ))
    }

    /// Document metadata and page count.
    pub fn info(&self) -> Result<Value, String> {
        let d = self.document()?;
        let i = &d.info;
        Ok(json!({
            "title": i.title, "author": i.author, "subject": i.subject, "keywords": i.keywords,
            "creator": i.creator, "producer": i.producer, "pdf_version": i.pdf_version,
            "file_size": i.file_size, "encrypted": i.encrypted, "tagged": i.tagged,
            "pages": i.pages.len(), "editable": d.editable(), "path": d.path,
            "custom": i.custom.iter().map(|(k, v)| json!([k, v])).collect::<Vec<_>>(),
        }))
    }

    /// Run engine tool `tool` with the JSON object `params` and return its JSON result. Every
    /// tool of the engine is reachable. `edit_undo`, `edit_redo` and `doc_save` go through this
    /// session's own history. A `text_edit` of text the line's font and pdfcraft's fallback
    /// faces cannot show (any script) is retried in an installed face that has all of it.
    pub fn execute(&mut self, tool: &str, params: &str) -> Result<String, String> {
        let mut args = office_common::json::parse_params(params)?;
        let out = match tool {
            "edit_undo" => json!({ "undone": self.undo()? }),
            "edit_redo" => json!({ "redone": self.redo()? }),
            "doc_save" => {
                let path = args.get("path").and_then(Value::as_str).map(str::to_owned);
                let full = args.get("full").and_then(Value::as_bool);
                self.save(path.as_deref(), full.map(|f| !f))?;
                json!({ "saved": true })
            }
            "doc_close" | "doc_open" | "doc_open_revision" => {
                return Err(format!(
                    "{tool} is not available through a document session"
                ));
            }
            "text_edit" => self.text_edit(&mut args)?,
            _ => self.recorded(tool, Value::Object(args))?,
        };
        office_common::json::to_json(&out)
    }

    /// Like `execute`, for a document that may not be edited. A tool the engine declares
    /// read-only runs as is. Any other runs, and when it changed the document (its edit
    /// generation moved) the step is taken back and the call fails, so the document is exactly
    /// as it was; a tool that only writes files elsewhere (export, print) goes through.
    pub fn execute_view(&mut self, tool: &str, params: &str) -> Result<String, String> {
        let refusal = |tool: &str| format!("{tool} edits the document; press C-x C-q to edit");
        match tool {
            "edit_undo" | "edit_redo" | "text_edit" => return Err(refusal(tool)),
            _ => {}
        }
        let (depth, generation) = self
            .document()
            .map(|d| (d.undo_depth(), d.edit_generation()))?;
        let history = self.history.clone();
        let out = self.execute(tool, params)?;
        let (after, now) = self
            .document()
            .map(|d| (d.undo_depth(), d.edit_generation()))?;
        if now == generation {
            return Ok(out);
        }
        for _ in depth..after {
            self.call("edit_undo", json!({}))?;
        }
        self.history = history;
        Err(refusal(tool))
    }

    /// Write the bytes of the document attachment `name` (as `doc_info` lists it) to `path`.
    pub fn save_attachment(&self, name: &str, path: &Path) -> Result<(), String> {
        let doc = self.document()?;
        let attachment = doc
            .info
            .attachments
            .iter()
            .find(|a| a.name == name)
            .ok_or_else(|| format!("no attachment named {name}"))?;
        let data = pdfcraft_render::attachment_data(&doc.bytes, doc.password.as_deref(), attachment)?;
        std::fs::write(path, data).map_err(|e| format!("cannot write {}: {e}", path.display()))
    }

    /// Write saved revision `revision` (1 is the oldest) of the document to `path`, to open
    /// the file as it was then. The revision is opened and closed inside the engine.
    pub fn save_revision(&mut self, revision: u64, path: &Path) -> Result<(), String> {
        let opened = self.call("doc_open_revision", json!({ "revision": revision }))?;
        let id = opened["doc"].as_u64().ok_or("the revision did not open")?;
        let saved = self
            .auto
            .call("doc_save", &json!({ "doc": id, "path": path.to_string_lossy(), "full": false }))
            .map_err(|e| e.to_string());
        let closed = self.auto.call("doc_close", &json!({ "doc": id })).map_err(|e| e.to_string());
        saved.and(closed).map(|_| ())
    }

    /// Call a tool and record what it did to the undo history.
    fn recorded(&mut self, tool: &str, args: Value) -> Result<Value, String> {
        let (depth, generation) = self
            .document()
            .map(|d| (d.undo_depth(), d.edit_generation()))?;
        let out = self.call(tool, args);
        let (after, now) = self
            .document()
            .map(|d| (d.undo_depth(), d.edit_generation()))?;
        if now != generation {
            self.history.record(depth, after);
        }
        out
    }

    fn text_edit(&mut self, args: &mut Map<String, Value>) -> Result<Value, String> {
        let first = self.recorded("text_edit", Value::Object(args.clone()));
        let text = args
            .get("text")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned();
        let retry =
            first.is_err() && !args.contains_key("font_resource") && fonts::needs_installed(&text);
        if !retry {
            return first;
        }
        let page = args
            .get("page")
            .and_then(Value::as_u64)
            .ok_or("text_edit needs page")?;
        let source = self.source_font(args, page)?;
        let font = match fonts::for_text(&text, &source) {
            Ok(font) => font,
            Err(why) => {
                let first = first.err().unwrap_or_default();
                return Err(format!("{first} ({why})"));
            }
        };
        let import = json!({ "page": page, "path": font.path.to_string_lossy(), "installed": true, "face": font.face });
        let imported = self.recorded("text_font_import", import)?;
        let resource = imported["resource"].as_str().map(str::to_owned);
        let Some(resource) = resource else {
            return first;
        };
        args.insert("font_resource".into(), json!(resource));
        match self.recorded("text_edit", Value::Object(args.clone())) {
            Ok(mut out) => {
                out["installed_font"] = json!({ "name": font.name, "path": font.path, "face": font.face, "resource": resource });
                Ok(out)
            }
            Err(e) => {
                // Take the font back out, so a refused edit leaves the document as it was.
                self.undo()?;
                Err(format!("{e} (also refused in {})", font.name))
            }
        }
    }

    /// The font name of the line or paragraph a `text_edit` names (1-based numbers).
    fn source_font(&mut self, args: &Map<String, Value>, page: u64) -> Result<String, String> {
        let (tool, key, list) = if args.contains_key("paragraph") {
            ("text_paragraphs", "paragraph", "paragraphs")
        } else {
            ("text_lines", "line", "lines")
        };
        let n = args.get(key).and_then(Value::as_u64).unwrap_or(0);
        let listing = self.call(tool, json!({ "page": page }))?;
        Ok(listing[list]
            .as_array()
            .and_then(|items| items.iter().find(|i| i[key].as_u64() == Some(n)))
            .and_then(|i| i["font"].as_str())
            .unwrap_or_default()
            .to_owned())
    }

    /// Make the text inside Form XObjects on `page` editable by drawing those groups into the
    /// page itself (only on this page; an undoable step). Returns how many groups were opened.
    pub fn prepare_page(&mut self, page: usize) -> Result<u64, String> {
        self.check_page(page)?;
        let out = self.recorded("text_prepare", json!({ "page": page + 1 }))?;
        Ok(out["prepared_groups"].as_u64().unwrap_or(0))
    }

    /// The engine's commands with menus, shortcuts and enabled state, as JSON.
    pub fn commands(&mut self) -> Result<String, String> {
        let out = self.call("command_list", json!({}))?;
        office_common::json::to_json(&out)
    }

    /// Undo the last step; returns its label.
    pub fn undo(&mut self) -> Result<String, String> {
        let out = self.call("edit_undo", json!({}))?;
        self.history.undone();
        Ok(out["undone"].as_str().unwrap_or_default().to_owned())
    }

    /// Redo the last undone step; returns its label.
    pub fn redo(&mut self) -> Result<String, String> {
        if self.history.redo.is_empty() {
            return Err("nothing to redo".into());
        }
        let out = self.call("edit_redo", json!({}))?;
        self.history.redone();
        Ok(out["redone"].as_str().unwrap_or_default().to_owned())
    }

    /// What Undo would undo.
    pub fn undo_label(&self) -> Result<Option<String>, String> {
        Ok(self.document()?.can_undo().map(str::to_owned))
    }

    /// What Redo would redo.
    pub fn redo_label(&self) -> Result<Option<String>, String> {
        let label = self.document()?.can_redo().map(str::to_owned);
        Ok(label.filter(|_| !self.history.redo.is_empty()))
    }

    /// Whether the document differs from the file last saved (or opened).
    pub fn modified(&self) -> bool {
        self.history.modified()
    }

    /// Save to `path` (`None`: the file it was opened from). `incremental`: `Some(true)` appends
    /// an update, `Some(false)` rewrites the file, `None` lets the engine choose (an update in
    /// place, a rewrite to a new path). The undo history is kept.
    pub fn save(&mut self, path: Option<&str>, incremental: Option<bool>) -> Result<(), String> {
        let mut args = json!({});
        if let Some(p) = path {
            args["path"] = json!(p);
        }
        if let Some(inc) = incremental {
            args["full"] = json!(!inc);
        }
        self.call("doc_save", args)?;
        self.history.saved_now();
        Ok(())
    }

    /// The comments and form fields at (`x`, `y`) on `page`: `{annotations: [...], fields: [...]}`
    /// as `comment_list` and `form_fields` describe them, with 0-based pages.
    pub fn hit_test(&mut self, page: usize, x: f64, y: f64) -> Result<Value, String> {
        self.check_page(page)?;
        let comments = self.call("comment_list", json!({ "page": page + 1 }))?;
        let hit = |items: &Value, key: &str| -> Vec<Value> {
            items[key]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|c| {
                    c["page"].as_u64() == Some(page as u64 + 1) && rect_contains(&c["rect"], x, y)
                })
                .map(|c| {
                    let mut c = c.clone();
                    c["page"] = json!(page);
                    c
                })
                .collect()
        };
        let annotations = hit(&comments, "comments");
        let fields = self.call("form_fields", json!({}))?;
        let fields = hit(&fields, "fields");
        Ok(json!({ "annotations": annotations, "fields": fields }))
    }
}

/// Every engine tool: `[{name, title, description, input_schema, command, read_only,
/// destructive}]`, `command` being the registry command id the tool automates (or `null`).
pub fn tool_schemas() -> Value {
    Value::Array(
        pdfcraft_automation::tools()
            .into_iter()
            .map(|t| {
                json!({
                    "name": t.name, "title": t.title, "description": t.description,
                    "input_schema": t.input_schema, "command": t.command,
                    "read_only": t.read_only, "destructive": t.destructive,
                })
            })
            .collect(),
    )
}

/// Whether engine tool `name` takes a `doc` argument.
fn takes_doc(name: &str) -> bool {
    pdfcraft_automation::tools()
        .iter()
        .find(|t| t.name == name)
        .is_some_and(|t| t.input_schema["properties"].get("doc").is_some())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn history_tracks_the_saved_step() {
        let mut h = History::default();
        assert!(!h.modified());
        h.record(0, 1);
        assert!(h.modified());
        h.saved_now();
        assert!(!h.modified());
        h.record(1, 2);
        assert!(h.modified());
        h.undone();
        assert!(!h.modified(), "undo back to the saved state");
        h.redone();
        assert!(h.modified());
        h.undone();
        h.undone();
        assert!(h.modified(), "before the saved state");
        h.redone();
        assert!(!h.modified());
        h.record(1, 1);
        assert!(h.modified(), "a merged step is a new state");
    }

    #[test]
    fn a_new_edit_after_undo_drops_the_redo_steps() {
        let mut h = History::default();
        h.record(0, 1);
        h.saved_now();
        h.undone();
        h.record(0, 1);
        assert!(h.modified(), "a different step at the same depth");
        h.redone();
        assert_eq!(h.undo.len(), 1, "nothing to redo");
    }

    #[test]
    fn unrecorded_changes_stay_modified_until_saved() {
        let mut h = History::default();
        h.record(0, 0);
        assert!(h.modified());
        h.saved_now();
        assert!(!h.modified());
    }

    #[test]
    fn rect_containment_accepts_either_corner_order() {
        assert!(rect_contains(&json!([0, 0, 10, 10]), 5.0, 5.0));
        assert!(rect_contains(&json!([10, 10, 0, 0]), 0.0, 10.0));
        assert!(!rect_contains(&json!([0, 0, 10, 10]), 11.0, 5.0));
        assert!(!rect_contains(&json!(null), 0.0, 0.0));
        assert!(!rect_contains(&json!([0, 0, 1]), 0.0, 0.0));
    }
}
