//! The wordcraft session behind one Emacs buffer. Everything the defuns in `lib.rs` do lives
//! here without Emacs types, so cargo tests drive it directly.
//!
//! Positions cross to Lisp as [`CharPos`]: the engine counts UTF-8 bytes into a paragraph's
//! text, Lisp counts characters. Every conversion goes through the paragraph's text, so a
//! position handed to Lisp is never inside a character.

use std::collections::HashMap;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::path::{Path as FsPath, PathBuf};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use office_common::job::JobCtx;
use office_common::text::{byte_to_char, char_to_byte};
use serde_json::{Value, json};
use wordcraft_doc::{Document, InlineObject, Paragraph, Path, PartKind, Pos, StoryRef, para_block};
use wordcraft_doc::props::Rgb;
use wordcraft_engine::cmd::table_mouse::Spot;
use wordcraft_engine::cmd::table_resize::Edge;
use wordcraft_engine::cmd::view::ReadPageColor;
use wordcraft_engine::io::ExportOptions;
use wordcraft_engine::{Registry, Selection, Session};
use wordcraft_layout::{DocLayout, Page, ParaLayout, Placed};
use wordcraft_render::RenderOptions;

/// The page width the composition is measured on, wide enough that its text never wraps.
const SCRATCH_PAGE_WIDTH: f32 = 20_000.0;

/// The grey white paper turns on a dark page: darker than the engine's own editor draws it, so a
/// page of mostly paper reads as dark in the page image.
const DARK_PAPER: u8 = 0x1a;

/// How far either side of a text box's border a press still grabs it, points.
const OBJECT_EDGE: f32 = 4.0;

pub type Result<T> = std::result::Result<T, String>;

/// Typing after a pause this long starts a new undo step.
pub const TYPING_PAUSE: Duration = Duration::from_secs(1);

/// A position as Lisp sees it: paragraph `path` of `story`, `ch` characters into its text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CharPos {
    pub story: StoryRef,
    pub path: Vec<u32>,
    pub ch: usize,
}

/// A rectangle on page `page` (0-based), in page points from the page's top left corner.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PageRect {
    pub page: usize,
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

/// An input method's composition laid out where the caret is: the face and size of the text typed
/// there, the baseline (page points) and the distance from the composition's start to the left
/// of each character and past the last, `advances.len() == chars + 1`.
#[derive(Clone, Debug, PartialEq)]
pub struct Preedit {
    pub page: usize,
    pub x: f32,
    pub baseline: f32,
    pub size: f32,
    pub family: String,
    pub weight: f32,
    pub italic: bool,
    pub advances: Vec<f32>,
}

/// A picture, shape, text box, chart or group laid out on `page`: its frame in page points, what
/// it is, where it sits in the text, and whether it floats.
#[derive(Clone, Debug, PartialEq)]
pub struct ObjectInfo {
    pub page: usize,
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub kind: &'static str,
    pub pos: CharPos,
    pub floating: bool,
}

/// What a press at a page point would take hold of: a table border (`detail` the edge: `column`,
/// `row`, `corner`), a table's selection area or insert button (`detail` the spot) or an object
/// (`detail` its kind).
#[derive(Clone, Debug, PartialEq)]
pub struct Press {
    pub kind: &'static str,
    pub detail: String,
    pub object: Option<ObjectInfo>,
}

/// A run of text that is a hyperlink: its first character, the place after its last, and its target.
#[derive(Clone, Debug, PartialEq)]
pub struct LinkSpan {
    pub start: CharPos,
    pub end: CharPos,
    pub url: String,
}

/// A heading of the body for the outline: `level` 1 is Heading 1.
#[derive(Clone, Debug, PartialEq)]
pub struct Heading {
    pub level: u8,
    pub title: String,
    pub pos: CharPos,
    pub page: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Direction {
    Left,
    Right,
    Up,
    Down,
}

impl Direction {
    pub fn parse(s: &str) -> Result<Direction> {
        match s {
            "left" => Ok(Direction::Left),
            "right" => Ok(Direction::Right),
            "up" => Ok(Direction::Up),
            "down" => Ok(Direction::Down),
            other => Err(format!("unknown direction `{other}` (left, right, up, down)")),
        }
    }

    fn backward(self) -> bool {
        matches!(self, Direction::Left | Direction::Up)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Unit {
    Char,
    Word,
    Line,
    Paragraph,
    Page,
    Document,
}

impl Unit {
    pub fn parse(s: &str) -> Result<Unit> {
        match s {
            "char" => Ok(Unit::Char),
            "word" => Ok(Unit::Word),
            "line" => Ok(Unit::Line),
            "paragraph" => Ok(Unit::Paragraph),
            "page" => Ok(Unit::Page),
            "document" => Ok(Unit::Document),
            other => Err(format!("unknown unit `{other}` (char, word, line, paragraph, page, document)")),
        }
    }
}

/// The engine command that moves the caret by `unit` towards `dir`. The engine moves on its
/// layout: up and down keep the goal x and cross table cells and columns as the page shows them.
pub fn caret_command(dir: Direction, unit: Unit) -> Result<&'static str> {
    use Direction::{Down, Left, Right, Up};
    Ok(match (unit, dir) {
        (Unit::Char, Left) => "caret.left",
        (Unit::Char, Right) => "caret.right",
        (Unit::Char | Unit::Line, Up) => "caret.up",
        (Unit::Char | Unit::Line, Down) => "caret.down",
        (Unit::Line, Left) => "caret.home",
        (Unit::Line, Right) => "caret.end",
        (Unit::Word, Left) => "caret.wordLeft",
        (Unit::Word, Right) => "caret.wordRight",
        (Unit::Word, Up | Down) => return Err("a word move goes left or right".into()),
        (Unit::Paragraph, d) => if d.backward() { "caret.paraUp" } else { "caret.paraDown" },
        (Unit::Page, d) => if d.backward() { "caret.pageUp" } else { "caret.pageDown" },
        (Unit::Document, d) => if d.backward() { "caret.docStart" } else { "caret.docEnd" },
    })
}

/// Whether running command `id` with `params` cannot change the document: moving the caret,
/// selecting, view commands and the queries the adapter makes after each edit.
fn leaves_content(id: &str, params: &Value) -> bool {
    const QUERIES: [&str; 12] = [
        "edit.undoHistory", "format.state", "review.comments", "review.changes", "review.issues", "review.wordCount",
        "styles.manage", "styles.list", "styles.inspect", "link.targets", "outline.state", "equation.get",
    ];
    const READS_WITHOUT_PARAMS: [&str; 4] = ["layout.section", "table.properties", "file.properties", "file.info"];
    let empty = params.is_null() || params.as_object().is_some_and(|o| o.is_empty());
    ["caret.", "select.", "view.", "document."].iter().any(|prefix| id.starts_with(prefix))
        || QUERIES.contains(&id)
        || (empty && READS_WITHOUT_PARAMS.contains(&id))
}

/// The equation command that does what command `id` does in the body, with its parameters, for
/// the keys the equation takes over: text, deletion, Enter, Tab and the character and line
/// moves. Word, paragraph, page and document moves stay with the body.
fn equation_route(id: &str, params: &Value) -> Option<(&'static str, Value)> {
    let step = |dir: &str| Some(("equation.move", json!({ "dir": dir })));
    match id {
        "text.insert" => Some(("equation.type", params.clone())),
        "text.backspace" => Some(("equation.backspace", json!({}))),
        "text.delete" => Some(("equation.delete", json!({}))),
        "text.newParagraph" => Some(("equation.enter", json!({}))),
        "text.tab" => step("next"),
        "text.backTab" => step("prev"),
        "caret.left" => step("left"),
        "caret.right" => step("right"),
        "caret.up" => step("up"),
        "caret.down" => step("down"),
        "caret.home" => step("home"),
        "caret.end" => step("end"),
        _ => None,
    }
}

/// Every engine command, shared by all documents.
pub fn registry() -> &'static Registry {
    static REGISTRY: OnceLock<Registry> = OnceLock::new();
    REGISTRY.get_or_init(wordcraft_engine::cmd::registry)
}

/// Formats a background save writes itself; the engine's `file.saveAs` handles the rest.
const BACKGROUND_SAVE_EXTENSIONS: [&str; 7] = ["docx", "docm", "dotx", "dotm", "odt", "ott", "rtf"];

/// What a save changes in the document besides writing it: the zoom, author and dates it records.
fn stamp_of(doc: &Document) -> (Option<wordcraft_doc::Zoom>, String, String, String, u32) {
    (doc.settings.zoom, doc.core.last_modified_by.clone(), doc.core.created.clone(), doc.core.modified.clone(), doc.core.revision)
}

fn apply_stamp(doc: &mut Document, stamp: (Option<wordcraft_doc::Zoom>, String, String, String, u32)) {
    (doc.settings.zoom, doc.core.last_modified_by, doc.core.created, doc.core.modified, doc.core.revision) = stamp;
}

/// A document taken for a background save: owned, so a worker thread can write it while the
/// session goes on.
pub struct SaveSnapshot {
    doc: Document,
    path: PathBuf,
    opts: ExportOptions,
}

impl SaveSnapshot {
    /// Serialise the snapshot and replace its file; runs on a worker thread.
    pub fn write(&self, ctx: &JobCtx) -> Result<()> {
        ctx.progress(0.05, "encode");
        ctx.check()?;
        let name = self.path.to_string_lossy();
        let bytes = wordcraft_engine::io::save_bytes_opts(&name, &self.doc, &self.opts)?;
        ctx.progress(0.7, "encode");
        office_common::atomic::write_atomic(&self.path, &bytes, Some(ctx), 0.7, 1.0)
    }
}

pub struct WordDoc {
    session: Session,
    /// The document as last opened or saved: the buffer is modified while the document differs,
    /// so undoing back to it clears the flag.
    saved: Document,
    /// One key per page of `keyed`, for [`WordDoc::changed_pages`].
    page_keys: Vec<u64>,
    /// What each paragraph layout of `keyed` draws, by its address.
    para_keys: ParaKeys,
    /// The layout `page_keys` were taken from. Holding it keeps its paragraph layouts alive, so
    /// their addresses in `para_keys` cannot be reused by a later layout's.
    keyed: Arc<DocLayout>,
    /// When text was last typed, for the pause boundary.
    last_typed: Option<Instant>,
    /// What the page rasters showed besides the layout (marks, markup, paper colours), as of the
    /// last [`WordDoc::changed_pages`].
    render_key: u64,
    /// Counts every command, selection change and caret move, so panes can tell when to refresh.
    revision: u64,
    /// Counts the commands that may change the document, not those that only move or view.
    content_revision: u64,
}

impl WordDoc {
    pub fn open(path: &FsPath) -> Result<WordDoc> {
        // File Explorer's "New Microsoft Word Document" leaves a zero-byte file; the engine opens
        // it as a blank document that saves back to it (wordcraft #1384).
        let doc = if wordcraft_engine::io::is_empty_file(path) {
            Session::new(Document::new()).normal_document()
        } else {
            wordcraft_engine::io::open_path(path)?
        };
        let mut session = Session::new(doc);
        session.path = Some(path.to_path_buf());
        session.file_name = path.file_name().map(|n| n.to_string_lossy().into_owned());
        // Spelling squiggles would mark every Korean word with the English dictionary; the user
        // turns proofing back on with `review.proofing`.
        session.view.proofing = false;
        let saved = session.doc.clone();
        let keyed = session.layout();
        let mut para_keys = ParaKeys::new();
        let page_keys = page_keys(&keyed, &ParaKeys::new(), &mut para_keys);
        let mut doc = WordDoc { session, saved, page_keys, para_keys, keyed, last_typed: None, render_key: 0, revision: 0, content_revision: 0 };
        doc.render_key = doc.current_render_key();
        Ok(doc)
    }

    pub fn page_count(&mut self) -> usize {
        self.session.layout().pages.len()
    }

    /// Width and height of `page` in points.
    pub fn page_size(&mut self, page: usize) -> Result<(f32, f32)> {
        let l = self.session.layout();
        let p = page_of(&l, page)?;
        Ok((p.w, p.h))
    }

    /// `page` as a PNG `width` pixels wide, on a dark page when `dark` (or in Read Mode with the
    /// inverse page colour).
    pub fn render_page(&mut self, page: usize, width: u32, dark: bool) -> Result<Vec<u8>> {
        if width == 0 {
            return Err("render width must be positive".into());
        }
        let l = self.session.layout();
        let p = page_of(&l, page)?;
        let scale = width as f32 / p.w;
        let img = wordcraft_render::render_page(&self.session.doc, p, scale, &self.render_options(dark));
        Ok(img.to_png())
    }

    /// Screen options as the engine's own editor draws pages: formatting marks, markup and ink
    /// follow the view, so the view commands (`view.marks`, `review.showMarkup` …) show.
    fn render_options(&self, dark: bool) -> RenderOptions {
        let mut opts = RenderOptions { baseline_snap: true, ..Default::default() };
        let (view, prefs) = (&self.session.view, &self.session.prefs);
        opts.dark = if view.read_mode { view.read_page_color == ReadPageColor::Inverse } else { dark };
        opts.dark_paper = DARK_PAPER;
        if !opts.dark {
            opts.paper = prefs.paper_color.color();
        }
        if view.read_mode {
            opts.read_paper = Some(match view.read_page_color {
                ReadPageColor::None => prefs.paper_color.color(),
                ReadPageColor::Sepia => wordcraft_render::SEPIA_PAPER,
                ReadPageColor::Inverse => Rgb::WHITE,
            });
        }
        opts.display.marks = view.marks;
        opts.display.always = prefs.marks;
        opts.display.placeholders = true;
        opts.display.markup = view.show_markup;
        opts.display.hide_ink = view.hide_ink;
        opts.display.revisions = prefs.markup.clone();
        opts
    }

    /// The text of every story: the body, then each header, footer, note, comment and text box
    /// in part order, a line per paragraph.
    pub fn text(&self) -> String {
        let doc = &self.session.doc;
        let mut text = doc.plain_text(StoryRef::Body);
        for id in doc.parts.keys() {
            text.push('\n');
            text.push_str(&doc.plain_text(StoryRef::Part(*id)));
        }
        text
    }

    pub fn outline(&mut self) -> Vec<Heading> {
        let l = self.session.layout();
        let doc = &self.session.doc;
        doc.para_paths(StoryRef::Body)
            .into_iter()
            .filter_map(|path| {
                let p = doc.para(StoryRef::Body, &path)?;
                let level = doc.styles.resolve_para(&p.props).outline_level?;
                let title = p.plain_text().trim().to_string();
                if title.is_empty() {
                    return None;
                }
                let pos = Pos::new(StoryRef::Body, path.clone(), 0);
                let page = l.caret_on(&pos, 0).map_or(0, |c| c.page);
                Some(Heading { level: level + 1, title, pos: CharPos { story: StoryRef::Body, path: path.0, ch: 0 }, page })
            })
            .collect()
    }

    /// The position under pixel (`x`, `y`) of `page` rendered `width` pixels wide, in the story
    /// being edited.
    pub fn hit(&mut self, page: usize, x: f32, y: f32, width: u32) -> Result<Option<CharPos>> {
        let l = self.session.layout();
        let scale = width as f32 / page_of(&l, page)?.w;
        let story = self.session.sel.focus.story;
        match l.hit(page, x / scale, y / scale, story) {
            Some(pos) => self.to_char(&pos).map(Some),
            None => Ok(None),
        }
    }

    pub fn caret_rect(&mut self, pos: &CharPos) -> Result<Option<PageRect>> {
        let pos = self.to_byte(pos)?;
        let l = self.session.layout();
        Ok(l.caret_on(&pos, self.session.page_hint).map(|c| PageRect { page: c.page, x: c.x, y: c.top, w: c.width, h: c.height }))
    }

    /// Lay `text` out as the composition at the caret. `None` when there is none to draw: no text,
    /// an equation being edited, turned text, or no caret in view.
    pub fn preedit(&mut self, text: &str) -> Result<Option<Preedit>> {
        if text.is_empty() || self.session.math.is_some() {
            return Ok(None);
        }
        let focus = self.session.sel.focus.clone();
        let hint = self.session.page_hint;
        let l = self.session.layout();
        let (Some(caret), Some((run, baseline))) = (l.caret_on(&focus, hint), l.typing_style(&focus, hint)) else {
            return Ok(None);
        };
        let mut scratch = self.session.doc.clone();
        let mut para = Paragraph::with_text(text, self.session.typing_props());
        if let Some(style) = self.session.doc.para_at(&focus).and_then(|p| p.props.style.clone()) {
            para.props.style = Some(style);
        }
        scratch.body = vec![para_block(para)];
        scratch.parts.clear();
        scratch.last_section.page_w = SCRATCH_PAGE_WIDTH;
        scratch.last_section.margin_left = 0.0;
        scratch.last_section.margin_right = 0.0;
        let placed = wordcraft_layout::layout(&scratch, &mut wordcraft_layout::LayoutCache::default(), &wordcraft_layout::LayoutOptions::default());
        let mut advances = Vec::new();
        let mut off = 0;
        for c in text.chars().map(Some).chain([None]) {
            let at = placed.caret_on(&Pos::body(0, off), 0).ok_or("the composition has no caret")?;
            advances.push(at.x - placed.caret_on(&Pos::body(0, 0), 0).map_or(0.0, |c| c.x));
            off += c.map_or(0, char::len_utf8);
        }
        let face = run.requested_face.get();
        Ok(Some(Preedit {
            page: caret.page,
            x: caret.x,
            baseline,
            size: run.size,
            family: face.family.clone(),
            weight: face.weight,
            italic: face.italic,
            advances,
        }))
    }

    /// The picture, shape or text box a press at (`x`, `y`) of `page` grabs: anywhere on a picture
    /// or shape, only on the border of a text box (inside is its text).
    pub fn object_at(&mut self, page: usize, x: f32, y: f32) -> Result<Option<ObjectInfo>> {
        let l = self.session.layout();
        l.object_at(page, x, y, OBJECT_EDGE).map(|hit| self.object_info(&hit)).transpose()
    }

    /// The picture, shape or text box the object commands act on: the selected one, or the one
    /// just before a collapsed caret.
    pub fn selected_object(&mut self) -> Result<Option<ObjectInfo>> {
        let Some((pos, _)) = wordcraft_engine::cmd::objects::selected(&self.session) else { return Ok(None) };
        let l = self.session.layout();
        l.object(&pos, self.session.page_hint).map(|hit| self.object_info(&hit)).transpose()
    }

    fn object_info(&self, hit: &wordcraft_layout::hit::ObjectHit) -> Result<ObjectInfo> {
        let pos = self.to_char(&Pos { story: hit.story, path: hit.path.clone(), off: hit.off })?;
        let object = self.session.doc.para(hit.story, &hit.path).and_then(|p| p.object_at(hit.off));
        let kind = match object {
            Some(InlineObject::Image { .. }) => "picture",
            Some(InlineObject::Graphic { .. }) => "chart",
            Some(InlineObject::Shape { story: Some(_), .. }) => "textBox",
            Some(InlineObject::Shape { .. }) => "shape",
            Some(InlineObject::Group { canvas: Some(_), .. }) => "canvas",
            Some(InlineObject::Group { .. }) => "group",
            _ => "object",
        };
        Ok(ObjectInfo {
            page: hit.page,
            x: hit.rect.x,
            y: hit.rect.y,
            w: hit.rect.w,
            h: hit.rect.h,
            kind,
            pos,
            floating: object.is_some_and(InlineObject::is_floating),
        })
    }

    /// What a press at (`x`, `y`) of `page` takes hold of, `reach` points either side of a border:
    /// an object, else a table border, else a table's selection area or move handle.
    pub fn press_target(&mut self, page: usize, x: f32, y: f32, reach: f32) -> Result<Option<Press>> {
        if let Some(object) = self.object_at(page, x, y)? {
            return Ok(Some(Press { kind: "object", detail: object.kind.to_string(), object: Some(object) }));
        }
        let story = self.session.sel.focus.story;
        let l = self.session.layout();
        let doc = &self.session.doc;
        if let Some(target) = wordcraft_engine::cmd::table_resize::resize_target(&l, doc, page, x, y, reach) {
            let detail = match target.edge {
                Edge::Column(_) => "column",
                Edge::Row(_) => "row",
                Edge::Corner => "corner",
            };
            return Ok(Some(Press { kind: "border", detail: detail.to_string(), object: None }));
        }
        Ok(wordcraft_engine::cmd::table_mouse::target_at(&l, doc, story, page, x, y, reach).map(|t| {
            let detail = match t.spot {
                Spot::Handle => "handle",
                Spot::InsertRow(_) => "insertRow",
                Spot::InsertColumn(_) => "insertColumn",
                Spot::Column(_) => "column",
                Spot::Row(_) => "row",
                Spot::Cell(..) => "cell",
            };
            Press { kind: "spot", detail: detail.to_string(), object: None }
        }))
    }

    /// Every hyperlink of the body (table cells included), in document order. A link that runs on
    /// across several runs is one span.
    pub fn links(&self) -> Vec<LinkSpan> {
        let doc = &self.session.doc;
        let mut spans = Vec::new();
        for path in doc.para_paths(StoryRef::Body) {
            let Some(para) = doc.para(StoryRef::Body, &path) else { continue };
            let mut at = 0;
            let mut open: Option<(usize, String)> = None;
            let mut close = |open: &mut Option<(usize, String)>, end: usize, spans: &mut Vec<LinkSpan>| {
                if let Some((from, url)) = open.take() {
                    let pos = |off| self.to_char(&Pos { story: StoryRef::Body, path: path.clone(), off });
                    if let (Ok(start), Ok(end)) = (pos(from), pos(end)) {
                        spans.push(LinkSpan { start, end, url });
                    }
                }
            };
            for run in &para.runs {
                match (&run.props.link, &open) {
                    (Some(url), Some((_, current))) if url == current => {}
                    (Some(url), _) => {
                        close(&mut open, at, &mut spans);
                        open = Some((at, url.clone()));
                    }
                    (None, _) => close(&mut open, at, &mut spans),
                }
                at += run.len;
            }
            close(&mut open, at, &mut spans);
        }
        spans
    }

    /// What a selection from `a` to `b` shades, table rows and cells included.
    pub fn selection_rects(&mut self, a: &CharPos, b: &CharPos) -> Result<Vec<PageRect>> {
        let (a, b) = (self.to_byte(a)?, self.to_byte(b)?);
        let l = self.session.layout();
        let rects = wordcraft_engine::cmd::table_mouse::selection_rects(&l, &self.session.doc, &a, &b, self.session.page_hint);
        Ok(rects.into_iter().map(|(page, r)| PageRect { page, x: r.x, y: r.y, w: r.w, h: r.h }).collect())
    }

    /// Select from `anchor` to `focus` (a caret when they are equal), as a click does: the move
    /// ends the typing undo step and forgets the goal x.
    pub fn set_selection(&mut self, anchor: &CharPos, focus: &CharPos) -> Result<()> {
        self.revision += 1;
        let sel = Selection { anchor: self.to_byte(anchor)?, focus: self.to_byte(focus)? };
        self.session.set_selection(sel);
        self.session.goal_x = None;
        self.undo_boundary();
        Ok(())
    }

    /// The selection's anchor and focus (the caret).
    pub fn selection(&self) -> Result<(CharPos, CharPos)> {
        let sel = &self.session.sel;
        Ok((self.to_char(&sel.anchor)?, self.to_char(&sel.focus)?))
    }

    /// Move the caret (or the selection's focus with `extend`) and return where it went.
    pub fn move_caret(&mut self, dir: Direction, unit: Unit, extend: bool) -> Result<CharPos> {
        self.revision += 1;
        if self.session.math.is_none() && matches!(unit, Unit::Char | Unit::Line) && matches!(dir, Direction::Up | Direction::Down) {
            let l = self.session.layout();
            let focus = self.session.sel.focus.clone();
            if let Some((to, gx, page)) = column_flow(&l, &focus, self.session.goal_x, self.session.page_hint, dir == Direction::Down) {
                let anchor = if extend { self.session.sel.anchor.clone() } else { to.clone() };
                self.session.set_selection(Selection { anchor, focus: to.clone() });
                self.session.set_page_hint(page);
                self.session.goal_x = Some(gx);
                self.undo_boundary();
                return self.to_char(&to);
            }
        }
        let id = caret_command(dir, unit)?;
        self.execute(id, &json!({ "extend": extend }))?;
        self.to_char(&self.session.sel.focus)
    }

    /// The UI requests commands queued (`{"windows": ...}` arrangements), oldest first; empties
    /// the queue.
    pub fn take_ui_requests(&mut self) -> Vec<Value> {
        std::mem::take(&mut self.session.ui_requests)
    }

    /// Run engine command `id` with `params`. Positions in `params` and in the result are
    /// `{"story", "path", "off"}` objects whose `off` counts characters.
    ///
    /// Undo steps follow Office: typed text (`text.insert`) joins the open typing step unless
    /// the pause since the last typing exceeds [`TYPING_PAUSE`]; text ending in whitespace
    /// closes the step after it (a word boundary); any other command that moves the selection
    /// closes it too. The engine itself starts a new step for every other edit (Enter, paste,
    /// formatting) and on its caret commands.
    pub fn execute(&mut self, id: &str, params: &Value) -> Result<Value> {
        self.revision += 1;
        if !leaves_content(id, params) {
            self.content_revision += 1;
        }
        if let Some(refusal) = self.refuse_note(id) {
            return Err(refusal);
        }
        if self.session.math.is_some()
            && let Some((id, params)) = equation_route(id, params)
        {
            return self.session.run(id, &params).map_err(|e| e.to_string());
        }
        if id == "text.newParagraph" && self.enter_text_box() {
            return Ok(json!({}));
        }
        let mut params = params.clone();
        self.convert_positions(&mut params, Units::CharToByte);
        let typing = id == "text.insert";
        let now = Instant::now();
        if typing && self.last_typed.is_some_and(|t| now.duration_since(t) > TYPING_PAUSE) {
            self.session.close_typing();
        }
        let sel_before = self.session.sel.clone();
        let result = self.session.run(id, &params).map_err(|e| e.to_string());
        if typing {
            self.last_typed = Some(now);
            let ends_word = params.get("text").and_then(Value::as_str).and_then(|t| t.chars().last()).is_some_and(char::is_whitespace);
            if ends_word {
                self.undo_boundary();
            }
        } else if self.session.sel != sel_before {
            self.undo_boundary();
        }
        let mut value = result?;
        self.convert_positions(&mut value, Units::ByteToChar);
        Ok(value)
    }

    /// Type `text` at the caret, replacing the selection.
    ///
    /// Typing inside an equation goes to the equation; typing with a text box or shape selected
    /// goes to the end of its text. Typing into a story nothing lays out is refused: it would
    /// change the document where no caret shows.
    pub fn insert_text(&mut self, text: &str) -> Result<CharPos> {
        if self.session.math.is_none() {
            self.enter_text_box();
            let focus = self.session.sel.focus.clone();
            if focus.story != StoryRef::Body && self.session.layout().caret_on(&focus, self.session.page_hint).is_none() {
                return Err("nothing shows the caret in this story; click into the body to continue".into());
            }
        }
        self.execute("text.insert", &json!({ "text": text }))?;
        self.to_char(&self.session.sel.focus)
    }

    /// With a text box or a shape that holds text selected, put the caret at the end of its text,
    /// where typing goes (a box linked from another shows the first box's story). True when the
    /// caret moved there.
    fn enter_text_box(&mut self) -> bool {
        let session = &self.session;
        let story = match wordcraft_engine::cmd::canvas::selected_member(session) {
            Some((_, _, InlineObject::Shape { story: Some(id), .. })) => Some(*id),
            _ => match wordcraft_engine::cmd::objects::object_selection(session) {
                Some((_, InlineObject::Shape { story: Some(id), .. })) => Some(*id),
                _ => None,
            },
        };
        let Some(id) = story.filter(|id| session.doc.parts.get(id).is_some_and(|p| p.kind == PartKind::TextBox)) else {
            return false;
        };
        let id = session.doc.text_box_chain(id).and_then(|c| c.first().copied()).unwrap_or(id);
        let end = session.doc.end_of(StoryRef::Part(id));
        self.session.run("caret.set", &json!({ "pos": end })).is_ok()
    }

    /// Why a footnote or endnote cannot be inserted at the caret, if it cannot: notes belong to
    /// the body (and text boxes); the engine would put one where nothing lays it out.
    fn refuse_note(&self, id: &str) -> Option<String> {
        if !matches!(id, "references.footnote" | "references.endnote") {
            return None;
        }
        let StoryRef::Part(part) = self.session.sel.focus.story else { return None };
        let kind = self.session.doc.parts.get(&part)?.kind;
        (kind != PartKind::TextBox).then(|| "a footnote or endnote cannot be inserted in a header, footer, note or comment".to_string())
    }

    /// End the open typing undo step: the next typed text starts a new one.
    pub fn undo_boundary(&mut self) {
        self.session.close_typing();
        self.last_typed = None;
    }

    pub fn undo(&mut self) -> Result<bool> {
        if !self.session.can_undo() {
            return Ok(false);
        }
        self.execute("edit.undo", &json!({}))?;
        Ok(true)
    }

    pub fn redo(&mut self) -> Result<bool> {
        if !self.session.can_redo() {
            return Ok(false);
        }
        self.execute("edit.redo", &json!({}))?;
        Ok(true)
    }

    /// Undo step labels, newest first (the Undo button's list).
    pub fn undo_history(&self) -> Vec<String> {
        self.session.undo_history().into_iter().map(str::to_string).collect()
    }

    /// The pages (0-based) whose drawing changed since the document was opened or this was last
    /// asked, including pages added or removed at the end.
    pub fn changed_pages(&mut self) -> Vec<usize> {
        let l = self.session.layout();
        let mut para_keys = ParaKeys::new();
        let keys = page_keys(&l, &self.para_keys, &mut para_keys);
        let render_key = self.current_render_key();
        let repaint_all = render_key != self.render_key;
        let changed = (0..keys.len().max(self.page_keys.len())).filter(|i| repaint_all || keys.get(*i) != self.page_keys.get(*i)).collect();
        self.render_key = render_key;
        self.page_keys = keys;
        self.para_keys = para_keys;
        self.keyed = l;
        changed
    }

    /// A number that differs after any command, selection change or caret move.
    pub fn revision(&self) -> u64 {
        self.revision
    }

    /// A number that differs after any command that may have changed the document: caret moves,
    /// selections and view commands leave it.
    pub fn content_revision(&self) -> u64 {
        self.content_revision
    }

    fn current_render_key(&self) -> u64 {
        hash_debug(&self.render_options(false))
    }

    pub fn modified(&self) -> bool {
        self.session.doc != self.saved
    }

    /// Write the document to `path` (its extension picks the format: `.docx` for Word) and make
    /// it the document's file.
    pub fn save(&mut self, path: &FsPath) -> Result<()> {
        let path = path.to_str().ok_or_else(|| format!("{}: path is not UTF-8", path.display()))?;
        let result = self.session.run("file.saveAs", &json!({ "path": path })).map_err(|e| e.to_string())?;
        if result.get("saved").and_then(Value::as_bool) == Some(false) {
            return Err(format!("{path}: not saved: {result}"));
        }
        self.saved = self.session.doc.clone();
        Ok(())
    }

    /// Take what a background save needs, on the calling thread: the document stamped as a save
    /// stamps it, and how to write it.  The live document keeps its own stamps until
    /// [`WordDoc::finish_save`], so a save that fails changes nothing.  `None` for a save the
    /// engine's own `file.saveAs` must do (another format, a password).
    pub fn begin_save(&mut self, path: &FsPath) -> Result<Option<SaveSnapshot>> {
        let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
        if self.session.password.is_some() || !BACKGROUND_SAVE_EXTENSIONS.contains(&ext.as_str()) {
            return Ok(None);
        }
        let live = stamp_of(&self.session.doc);
        self.session.stamp_save();
        let doc = self.session.doc.clone();
        apply_stamp(&mut self.session.doc, live);
        let opts = wordcraft_engine::cmd::file::export_options(&self.session, &json!({}));
        Ok(Some(SaveSnapshot { doc, path: path.to_path_buf(), opts }))
    }

    /// The save ended: the file holds the snapshot.  The document is clean again unless it was
    /// edited since [`WordDoc::begin_save`].
    pub fn finish_save(&mut self, snapshot: SaveSnapshot) {
        apply_stamp(&mut self.session.doc, stamp_of(&snapshot.doc));
        self.session.path = Some(snapshot.path);
        self.saved = snapshot.doc;
        self.session.dirty = self.session.doc != self.saved;
    }

    fn para_text(&self, story: StoryRef, path: &Path) -> Option<&str> {
        self.session.doc.para(story, path).map(|p| p.text.as_str())
    }

    fn to_char(&self, pos: &Pos) -> Result<CharPos> {
        let text = self.para_text(pos.story, &pos.path).ok_or_else(|| format!("no paragraph at {:?} {}", pos.story, pos.path))?;
        Ok(CharPos { story: pos.story, path: pos.path.0.clone(), ch: byte_to_char(text, pos.off) })
    }

    fn to_byte(&self, pos: &CharPos) -> Result<Pos> {
        let path = Path(pos.path.clone());
        let text = self.para_text(pos.story, &path).ok_or_else(|| format!("no paragraph at {:?} {}", pos.story, path))?;
        Ok(Pos::new(pos.story, path, char_to_byte(text, pos.ch)))
    }

    /// Convert the `off` of every position object in `v`. A position whose paragraph does not
    /// exist has no text to count in and is left as it is.
    fn convert_positions(&self, v: &mut Value, units: Units) {
        match v {
            Value::Array(items) => items.iter_mut().for_each(|i| self.convert_positions(i, units)),
            Value::Object(map) => {
                if map.contains_key("story") && map.contains_key("path") && map.contains_key("off") {
                    if let Ok(pos) = serde_json::from_value::<Pos>(Value::Object(map.clone()))
                        && let Some(text) = self.para_text(pos.story, &pos.path)
                    {
                        let off = match units {
                            Units::CharToByte => char_to_byte(text, pos.off),
                            Units::ByteToChar => byte_to_char(text, pos.off),
                        };
                        map.insert("off".into(), json!(off));
                    }
                } else {
                    map.values_mut().for_each(|i| self.convert_positions(i, units));
                }
            }
            _ => {}
        }
    }
}

#[derive(Clone, Copy)]
enum Units {
    CharToByte,
    ByteToChar,
}

/// Up and Down across columns, as Word moves: below the last line of a column is the first line
/// of the next column on the page, above the first line the last line of the column before. The
/// engine's vertical move only looks further down (or up) the page, which from the foot of a
/// column finds nothing or a line low in the next column. Returns the target, the goal x
/// carried over to the same place in the new column, and the page; `None` where the engine's
/// move is the right one (inside a column, in tables, across pages).
fn column_flow(l: &DocLayout, pos: &Pos, goal_x: Option<f32>, page_hint: usize, down: bool) -> Option<(Pos, f32, usize)> {
    let c = l.caret_on(pos, page_hint)?;
    let page = l.pages.get(c.page)?;
    let pieces: Vec<(&Path, &Arc<ParaLayout>, usize, usize, f32)> = page
        .items
        .iter()
        .filter_map(|it| match it {
            Placed::Lines { story, path, para, l0, l1, x, .. } if *story == pos.story && path.0.len() == 1 => Some((path, para, *l0, *l1, *x)),
            _ => None,
        })
        .collect();
    let i = pieces.iter().position(|(path, para, l0, l1, _)| **path == pos.path && (*l0..*l1).contains(&para.line_of(pos.off)))?;
    let (_, para, l0, l1, x0) = pieces[i];
    let li = para.line_of(pos.off);
    let next = if down {
        (li + 1 == l1).then_some(i + 1)?
    } else {
        (li == l0).then(|| i.checked_sub(1)).flatten()?
    };
    let &(path, npara, nl0, nl1, x1) = pieces.get(next)?;
    if (x1 - x0).abs() < 1.0 || nl1 == 0 {
        return None;
    }
    let nli = if down { nl0 } else { nl1 - 1 };
    let gx = goal_x.unwrap_or(c.x) - x0 + x1;
    Some((Pos::new(pos.story, path.clone(), npara.off_at_x(nli, gx - x1)), gx, c.page))
}

fn page_of(l: &DocLayout, page: usize) -> Result<&Page> {
    l.pages.get(page).ok_or_else(|| format!("page {page} out of range (0..{})", l.pages.len()))
}

/// Content keys of paragraph layouts by address.
type ParaKeys = HashMap<usize, u64>;

/// A key per page that changes when what the page draws changes. The engine's layout cache
/// shares an unchanged paragraph's layout between layouts, so a paragraph layout seen in `old`
/// (by its address, kept alive by the previous layout) keeps its key and only new ones are
/// hashed by content: a paragraph laid out again with the same result keys the same.
fn page_keys(l: &DocLayout, old: &ParaKeys, new: &mut ParaKeys) -> Vec<u64> {
    l.pages
        .iter()
        .map(|p| {
            let mut h = DefaultHasher::new();
            (p.w.to_bits(), p.h.to_bits(), p.number).hash(&mut h);
            for item in p.header.iter().chain(&p.items).chain(&p.footer) {
                hash_item(item, old, new, &mut h);
            }
            h.finish()
        })
        .collect()
}

fn hash_item(item: &Placed, old: &ParaKeys, new: &mut ParaKeys, h: &mut DefaultHasher) {
    match item {
        Placed::Lines { story, path, para, l0, l1, x, y, turn } => {
            let addr = Arc::as_ptr(para) as usize;
            let key = *new.entry(addr).or_insert_with(|| old.get(&addr).copied().unwrap_or_else(|| hash_debug(&**para)));
            (story, path, key, l0, l1, x.to_bits(), y.to_bits()).hash(h);
            format!("{turn:?}").hash(h);
        }
        other => hash_debug(other).hash(h),
    }
}

fn hash_debug(v: &impl std::fmt::Debug) -> u64 {
    let mut h = DefaultHasher::new();
    format!("{v:?}").hash(&mut h);
    h.finish()
}
