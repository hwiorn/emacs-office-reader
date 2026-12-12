//! Editing inside a story: a header or footer, a master page, a footnote or
//! endnote body, or a text box.
//!
//! `NativeEditor` addresses body paragraphs and table cells only, so a story
//! is edited through the engine's story APIs on a re-parsed copy of the
//! document (`HwpSession::structural_step`). The editor's own selection stays
//! at the body position the story hangs from; leaving the story returns there.
//! Consecutive typing in one story merges into a single undo step.

use rhwp::document_core::native_interaction::{NativeCaretRect, NativeInteractionBounds, NativeSelectionRect};
use rhwp::model::control::Control;
use rhwp::model::header_footer::HeaderFooterApply;
use rhwp::model::paragraph::Paragraph;
use rhwp::native_host::commands::NativeCharacterFormatting;
use rhwp::DocumentCore;
use serde_json::{Map, Value};

use super::ops::{parse_json, Done};
use super::{body, is_word, EditResult, HwpSession};

fn engine<T>(result: Result<T, rhwp::HwpError>) -> Result<T, String> {
    result.map_err(|err| err.to_string())
}

/// A paragraph index inside a story and a character offset in it.
pub(super) type Pos = (usize, usize);

#[derive(Debug, Clone, PartialEq)]
pub(super) enum StoryKind {
    /// `apply_to`: 0 both, 1 even, 2 odd, 16 and up a master page slot.
    HeaderFooter { section: usize, header: bool, apply_to: u8 },
    Note { section: usize, para: usize, control: usize },
    TextBox { section: usize, para: usize, control: usize },
}

#[derive(Debug, Clone)]
pub(super) struct Story {
    pub kind: StoryKind,
    pub anchor: Pos,
    pub focus: Pos,
    /// The page the story was entered on; header/footer carets are laid out against it.
    pub page: i32,
}

fn apply_code(apply: HeaderFooterApply) -> u8 {
    match apply {
        HeaderFooterApply::Both => 0,
        HeaderFooterApply::Even => 1,
        HeaderFooterApply::Odd => 2,
    }
}

fn parse_rect(raw: &str) -> Result<NativeCaretRect, String> {
    let value = parse_json(raw)?;
    let number = |key: &str| value.get(key).and_then(Value::as_f64);
    let page = value
        .get("pageIndex")
        .or_else(|| value.get("page"))
        .and_then(Value::as_u64)
        .ok_or_else(|| format!("caret rectangle lacks a page: {raw}"))?;
    match (number("x"), number("y"), number("height")) {
        (Some(x), Some(y), Some(height)) => Ok(NativeCaretRect {
            page: page as u32,
            x,
            y,
            height,
            cell_bounds: None,
            cell_overflowed: false,
        }),
        _ => Err(format!("caret rectangle is incomplete: {raw}")),
    }
}

/// The paragraphs of the text box of the shape control at `control`.
fn text_box_paragraphs(paragraph: &Paragraph, control: usize) -> Option<&[Paragraph]> {
    match paragraph.controls.get(control)? {
        Control::Shape(shape) => shape
            .textbox_shape_at(0)
            .and_then(|s| s.drawing())
            .and_then(|drawing| drawing.text_box.as_ref())
            .map(|text_box| text_box.paragraphs.as_slice()),
        _ => None,
    }
}

impl StoryKind {
    pub fn paragraphs<'a>(&self, core: &'a DocumentCore) -> Option<&'a [Paragraph]> {
        let sections = &core.document().sections;
        match self {
            Self::HeaderFooter { section, header, apply_to } => {
                let section = sections.get(*section)?;
                if *apply_to >= 16 {
                    let master = section.section_def.master_pages.get((*apply_to - 16) as usize)?;
                    return Some(master.paragraphs.as_slice());
                }
                section.paragraphs.iter().flat_map(|p| p.controls.iter()).find_map(|control| match control {
                    Control::Header(h) if *header && apply_code(h.apply_to) == *apply_to => {
                        Some(h.paragraphs.as_slice())
                    }
                    Control::Footer(f) if !*header && apply_code(f.apply_to) == *apply_to => {
                        Some(f.paragraphs.as_slice())
                    }
                    _ => None,
                })
            }
            Self::Note { section, para, control } => {
                match sections.get(*section)?.paragraphs.get(*para)?.controls.get(*control)? {
                    Control::Footnote(note) => Some(note.paragraphs.as_slice()),
                    Control::Endnote(note) => Some(note.paragraphs.as_slice()),
                    _ => None,
                }
            }
            Self::TextBox { section, para, control } => {
                text_box_paragraphs(sections.get(*section)?.paragraphs.get(*para)?, *control)
            }
        }
    }

    fn insert(&self, core: &mut DocumentCore, (para, off): Pos, text: &str) -> Result<(), String> {
        match *self {
            Self::HeaderFooter { section, header, apply_to } => {
                engine(core.insert_text_in_header_footer_native(section, header, apply_to, para, off, text))
            }
            Self::Note { section, para: host, control } => {
                engine(core.insert_text_in_footnote_native(section, host, control, para, off, text))
            }
            Self::TextBox { section, para: host, control } => {
                engine(core.insert_text_in_cell_native(section, host, control, 0, para, off, text))
            }
        }
        .map(|_| ())
    }

    fn delete(&self, core: &mut DocumentCore, (para, off): Pos, count: usize) -> Result<(), String> {
        match *self {
            Self::HeaderFooter { section, header, apply_to } => {
                engine(core.delete_text_in_header_footer_native(section, header, apply_to, para, off, count))
            }
            Self::Note { section, para: host, control } => {
                engine(core.delete_text_in_footnote_native(section, host, control, para, off, count))
            }
            Self::TextBox { section, para: host, control } => {
                engine(core.delete_text_in_cell_native(section, host, control, 0, para, off, count))
            }
        }
        .map(|_| ())
    }

    fn split(&self, core: &mut DocumentCore, (para, off): Pos) -> Result<(), String> {
        match *self {
            Self::HeaderFooter { section, header, apply_to } => {
                engine(core.split_paragraph_in_header_footer_native(section, header, apply_to, para, off, None))
            }
            Self::Note { section, para: host, control } => {
                engine(core.split_paragraph_in_footnote_native(section, host, control, para, off, None))
            }
            Self::TextBox { section, para: host, control } => {
                engine(core.split_paragraph_in_cell_native(section, host, control, 0, para, off, None))
            }
        }
        .map(|_| ())
    }

    /// Merge paragraph `para` into the one before it.
    fn merge(&self, core: &mut DocumentCore, para: usize) -> Result<(), String> {
        match *self {
            Self::HeaderFooter { section, header, apply_to } => {
                engine(core.merge_paragraph_in_header_footer_native(section, header, apply_to, para))
            }
            Self::Note { section, para: host, control } => {
                engine(core.merge_paragraph_in_footnote_native(section, host, control, para))
            }
            Self::TextBox { section, para: host, control } => {
                engine(core.merge_paragraph_in_cell_native(section, host, control, 0, para))
            }
        }
        .map(|_| ())
    }

    fn format(&self, core: &mut DocumentCore, start: Pos, end: Pos, props: &str) -> Result<(), String> {
        match *self {
            Self::HeaderFooter { section, header, apply_to } => engine(core.apply_char_format_in_header_footer_native(
                section, header, apply_to, start.0, start.1, end.0, end.1, props,
            ))
            .map(|_| ()),
            Self::TextBox { section, para: host, control } => {
                if start.0 != end.0 {
                    return Err("character formatting in a text box applies within one paragraph".into());
                }
                engine(core.apply_char_format_in_cell_native(section, host, control, 0, start.0, start.1, end.1, props))
                    .map(|_| ())
            }
            Self::Note { .. } => Err("the engine has no character formatting inside a footnote or endnote".into()),
        }
    }

    pub fn cursor(&self, core: &DocumentCore, (para, off): Pos, page: i32) -> Result<NativeCaretRect, String> {
        let raw = match *self {
            Self::HeaderFooter { section, header, apply_to } => {
                engine(core.get_cursor_rect_in_header_footer_native(section, header, apply_to, para, off, page))
            }
            Self::Note { section, para: host, control } => {
                engine(core.get_cursor_rect_in_note_native(section, host, control, para, off))
            }
            Self::TextBox { section, para: host, control } => {
                engine(core.get_cursor_rect_in_cell_native(section, host, control, 0, para, off))
            }
        }?;
        parse_rect(&raw)
    }
}

impl Story {
    pub fn new(kind: StoryKind, page: i32) -> Self {
        Self { kind, anchor: (0, 0), focus: (0, 0), page }
    }

    fn paragraphs<'a>(&self, core: &'a DocumentCore) -> Result<&'a [Paragraph], String> {
        self.kind.paragraphs(core).ok_or_else(|| "the story no longer exists".to_string())
    }

    fn length(&self, core: &DocumentCore, para: usize) -> usize {
        self.kind
            .paragraphs(core)
            .and_then(|paragraphs| paragraphs.get(para))
            .map_or(0, |p| p.text.chars().count())
    }

    /// Keep the caret inside the story after an undo or redo changed it.
    pub fn clamp(&mut self, core: &DocumentCore) -> bool {
        let Some(paragraphs) = self.kind.paragraphs(core) else {
            return false;
        };
        for pos in [&mut self.anchor, &mut self.focus] {
            pos.0 = pos.0.min(paragraphs.len().saturating_sub(1));
            pos.1 = pos.1.min(paragraphs.get(pos.0).map_or(0, |p| p.text.chars().count()));
        }
        true
    }

    fn ordered(&self) -> (Pos, Pos) {
        if self.anchor <= self.focus { (self.anchor, self.focus) } else { (self.focus, self.anchor) }
    }

    pub fn collapsed(&self) -> bool {
        self.anchor == self.focus
    }

    /// Every caret position of the story with its rectangle, in reading order.
    fn layout(&self, core: &DocumentCore) -> Vec<(Pos, NativeCaretRect)> {
        let Some(paragraphs) = self.kind.paragraphs(core) else {
            return Vec::new();
        };
        let mut out = Vec::new();
        for (para, paragraph) in paragraphs.iter().enumerate() {
            for off in 0..=paragraph.text.chars().count() {
                if let Ok(rect) = self.kind.cursor(core, (para, off), self.page) {
                    out.push(((para, off), rect));
                }
            }
        }
        out
    }

    pub fn caret_rect(&self, core: &DocumentCore) -> Result<NativeCaretRect, String> {
        self.kind.cursor(core, self.focus, self.page)
    }

    /// One rectangle per visual line of the selection, built from the carets.
    pub fn selection_rects(&self, core: &DocumentCore) -> Vec<NativeSelectionRect> {
        if self.collapsed() {
            return Vec::new();
        }
        let (start, end) = self.ordered();
        let mut lines: Vec<(u32, f64, f64, f64, f64)> = Vec::new();
        for (pos, rect) in self.layout(core) {
            if pos < start || pos > end {
                continue;
            }
            match lines.last_mut() {
                Some(line) if line.0 == rect.page && (line.2 - rect.y).abs() < 0.5 => {
                    line.1 = line.1.min(rect.x);
                    line.4 = line.4.max(rect.x);
                }
                _ => lines.push((rect.page, rect.x, rect.y, rect.height, rect.x)),
            }
        }
        lines
            .into_iter()
            .filter(|line| line.4 > line.1)
            .map(|(page, x, y, height, right)| NativeSelectionRect {
                page,
                bounds: NativeInteractionBounds { x, y, width: right - x, height },
            })
            .collect()
    }

    fn line_of(&self, core: &DocumentCore, pos: Pos) -> Vec<(Pos, NativeCaretRect)> {
        let layout = self.layout(core);
        let Some(here) = layout.iter().find(|(p, _)| *p == pos).map(|(_, r)| *r) else {
            return Vec::new();
        };
        layout
            .into_iter()
            .filter(|(_, r)| r.page == here.page && (r.y - here.y).abs() < 0.5)
            .collect()
    }

    /// The position a motion leads to, or the unchanged focus.
    pub fn target(&self, core: &DocumentCore, motion: &str, preferred_x: Option<f64>) -> Result<Pos, String> {
        let paragraphs = self.paragraphs(core)?;
        let (para, off) = self.focus;
        let last = paragraphs.len().saturating_sub(1);
        let chars = |p: usize| -> Vec<char> { paragraphs.get(p).map(|q| q.text.chars().collect()).unwrap_or_default() };
        Ok(match motion {
            "moveLeft" => {
                if off > 0 {
                    (para, off - 1)
                } else if para > 0 {
                    (para - 1, chars(para - 1).len())
                } else {
                    (para, off)
                }
            }
            "moveRight" => {
                if off < chars(para).len() {
                    (para, off + 1)
                } else if para < last {
                    (para + 1, 0)
                } else {
                    (para, off)
                }
            }
            "home" | "lineStart" => {
                self.line_of(core, self.focus).first().map_or(self.focus, |(pos, _)| *pos)
            }
            "end" | "lineEnd" => self.line_of(core, self.focus).last().map_or(self.focus, |(pos, _)| *pos),
            "documentStart" | "pageUp" => (0, 0),
            "documentEnd" | "pageDown" => (last, chars(last).len()),
            "moveUp" | "moveDown" => {
                let layout = self.layout(core);
                let here = layout
                    .iter()
                    .find(|(p, _)| *p == self.focus)
                    .map(|(_, r)| *r)
                    .ok_or("the story caret has no position on the page")?;
                let want = preferred_x.unwrap_or(here.x);
                let down = motion == "moveDown";
                let mut rows: Vec<f64> = Vec::new();
                for (_, r) in &layout {
                    if r.page == here.page && !rows.iter().any(|y| (y - r.y).abs() < 0.5) {
                        rows.push(r.y);
                    }
                }
                rows.sort_by(f64::total_cmp);
                let wanted_row = if down {
                    rows.iter().copied().find(|y| *y > here.y + 0.5)
                } else {
                    rows.iter().copied().rev().find(|y| *y < here.y - 0.5)
                };
                match wanted_row {
                    Some(row) => layout
                        .iter()
                        .filter(|(_, r)| r.page == here.page && (r.y - row).abs() < 0.5)
                        .min_by(|a, b| (a.1.x - want).abs().total_cmp(&(b.1.x - want).abs()))
                        .map_or(self.focus, |(pos, _)| *pos),
                    None => self.focus,
                }
            }
            "wordForward" | "wordEnd" => {
                let text = chars(para);
                if off >= text.len() {
                    return self.target(core, "moveRight", preferred_x);
                }
                let mut i = off;
                while i < text.len() && is_word(text[i]) {
                    i += 1;
                }
                if motion == "wordForward" {
                    while i < text.len() && !is_word(text[i]) {
                        i += 1;
                    }
                }
                (para, i)
            }
            "wordBackward" => {
                if off == 0 {
                    return self.target(core, "moveLeft", preferred_x);
                }
                let text = chars(para);
                let mut i = off;
                while i > 0 && !is_word(text[i - 1]) {
                    i -= 1;
                }
                while i > 0 && is_word(text[i - 1]) {
                    i -= 1;
                }
                (para, i)
            }
            "paragraphForward" => {
                if off >= chars(para).len() && para < last { (para + 1, chars(para + 1).len()) } else { (para, chars(para).len()) }
            }
            "paragraphBackward" => {
                if off == 0 && para > 0 { (para - 1, 0) } else { (para, 0) }
            }
            other => return Err(format!("`{other}` is not a motion inside a header, note or text box")),
        })
    }

    pub fn word_at(&self, core: &DocumentCore) -> Result<(Pos, Pos), String> {
        let paragraphs = self.paragraphs(core)?;
        let (para, off) = self.focus;
        let text: Vec<char> = paragraphs.get(para).map(|p| p.text.chars().collect()).unwrap_or_default();
        let off = off.min(text.len());
        let class = |c: char| is_word(c);
        let probe = if off < text.len() { off } else { off.saturating_sub(1) };
        let Some(&seed) = text.get(probe) else {
            return Ok(((para, 0), (para, 0)));
        };
        let (mut start, mut end) = (probe, probe + 1);
        while start > 0 && class(text[start - 1]) == class(seed) {
            start -= 1;
        }
        while end < text.len() && class(text[end]) == class(seed) {
            end += 1;
        }
        Ok(((para, start), (para, end)))
    }

    /// The text of the selection, paragraphs joined by newlines.
    pub fn selected_text(&self, core: &DocumentCore) -> String {
        let Some(paragraphs) = self.kind.paragraphs(core) else {
            return String::new();
        };
        let (start, end) = self.ordered();
        let mut out = String::new();
        for para in start.0..=end.0 {
            let text: Vec<char> = paragraphs.get(para).map(|p| p.text.chars().collect()).unwrap_or_default();
            let from = if para == start.0 { start.1.min(text.len()) } else { 0 };
            let to = if para == end.0 { end.1.min(text.len()) } else { text.len() };
            out.extend(&text[from..to.max(from)]);
            if para < end.0 {
                out.push('\n');
            }
        }
        out
    }

    /// Delete the selection; returns where the caret ends up.
    fn delete_selection(&self, core: &mut DocumentCore) -> Result<Pos, String> {
        let (start, end) = self.ordered();
        if start == end {
            return Ok(start);
        }
        if start.0 == end.0 {
            self.kind.delete(core, start, end.1 - start.1)?;
            return Ok(start);
        }
        let tail = self.length(core, start.0).saturating_sub(start.1);
        if tail > 0 {
            self.kind.delete(core, start, tail)?;
        }
        for para in start.0 + 1..=end.0 {
            let count = if para == end.0 { end.1 } else { self.length(core, para) };
            if count > 0 {
                self.kind.delete(core, (para, 0), count)?;
            }
        }
        for para in (start.0 + 1..=end.0).rev() {
            self.kind.merge(core, para)?;
        }
        Ok(start)
    }
}

/// What a story edit does to the copy of the document.
pub(super) enum StoryEdit<'a> {
    Insert(&'a str),
    Backspace,
    Delete,
    Split,
    DeleteSelection,
    Format(&'a NativeCharacterFormatting),
}

impl StoryEdit<'_> {
    fn apply(&self, core: &mut DocumentCore, story: &Story) -> Result<Pos, String> {
        let kind = &story.kind;
        match self {
            Self::Insert(text) => {
                let at = story.delete_selection(core)?;
                kind.insert(core, at, text)?;
                Ok((at.0, at.1 + text.chars().count()))
            }
            Self::DeleteSelection => story.delete_selection(core),
            Self::Backspace => {
                if !story.collapsed() {
                    return story.delete_selection(core);
                }
                let (para, off) = story.focus;
                if off > 0 {
                    kind.delete(core, (para, off - 1), 1)?;
                    Ok((para, off - 1))
                } else if para > 0 {
                    let joined = story.length(core, para - 1);
                    kind.merge(core, para)?;
                    Ok((para - 1, joined))
                } else {
                    Ok(story.focus)
                }
            }
            Self::Delete => {
                if !story.collapsed() {
                    return story.delete_selection(core);
                }
                let (para, off) = story.focus;
                if off < story.length(core, para) {
                    kind.delete(core, (para, off), 1)?;
                } else if story.paragraphs(core)?.len() > para + 1 {
                    kind.merge(core, para + 1)?;
                }
                Ok(story.focus)
            }
            Self::Split => {
                let at = story.delete_selection(core)?;
                kind.split(core, at)?;
                Ok((at.0 + 1, 0))
            }
            Self::Format(change) => {
                let (start, end) = story.ordered();
                if start == end {
                    return Err("select text to format inside this story".into());
                }
                let mut props = serde_json::to_value(change).map_err(|err| err.to_string())?;
                if let Some(map) = props.as_object_mut() {
                    map.retain(|_, v| !v.is_null());
                }
                kind.format(core, start, end, &props.to_string())?;
                Ok(story.focus)
            }
        }
    }
}

impl HwpSession {
    fn story_ref(&self) -> Result<&Story, String> {
        self.story.as_ref().ok_or_else(|| "the caret is not in a header, note or text box".to_string())
    }

    pub(super) fn story_caret(&self) -> Result<Option<NativeCaretRect>, String> {
        match &self.story {
            Some(story) => story.caret_rect(self.core()).map(Some),
            None => Ok(None),
        }
    }

    pub(super) fn story_selection_rects(&self) -> Vec<NativeSelectionRect> {
        self.story.as_ref().map_or_else(Vec::new, |story| story.selection_rects(self.core()))
    }

    /// Run one edit on the story as an undo step; consecutive typing merges.
    pub(super) fn story_edit(&mut self, label: &str, typing: bool, edit: StoryEdit<'_>) -> Result<EditResult, String> {
        let story = self.story_ref()?.clone();
        let mut landed = story.focus;
        let done = self.structural_step(label, typing, |core, _site| {
            landed = edit.apply(core, &story)?;
            Ok(Done { value: Value::Null, caret: None })
        })?;
        let core = self.core();
        let mut moved = story;
        moved.focus = landed;
        moved.anchor = landed;
        moved.clamp(core);
        self.story = Some(moved);
        self.preferred_x = None;
        let mut result = self.result(true, self.all_pages())?;
        if !done.value.is_null() {
            result.result = Some(done.value);
        }
        Ok(result)
    }

    pub(super) fn story_insert(&mut self, text: &str) -> Result<EditResult, String> {
        let story = self.story_ref()?;
        let label = if story.collapsed() { format!("Typing '{text}'") } else { "Replace".to_string() };
        self.story_edit(&label, true, StoryEdit::Insert(text))
    }

    /// Keep the story only if it still exists after an undo or redo.
    pub(super) fn story_revalidate(&mut self) {
        let Some(mut story) = self.story.take() else {
            return;
        };
        if story.clamp(self.core()) {
            self.story = Some(story);
        }
    }

    pub(super) fn story_set(&mut self, mut story: Story, at: Pos) -> Result<EditResult, String> {
        story.focus = at;
        story.anchor = at;
        story.clamp(self.core());
        self.story = Some(story);
        self.preferred_x = None;
        self.result(false, Vec::new())
    }

    pub(super) fn story_leave(&mut self) -> Result<EditResult, String> {
        self.story = None;
        self.preferred_x = None;
        self.result(false, Vec::new())
    }

    /// Edit commands while a story holds the caret; `None` when the command
    /// is not one a story handles and the body should run it.
    pub(super) fn story_command(
        &mut self,
        name: &str,
        extend: bool,
        value: &Value,
    ) -> Result<Option<EditResult>, String> {
        let result = match name {
            "moveLeft" | "moveRight" | "moveUp" | "moveDown" | "home" | "end" | "lineStart" | "lineEnd"
            | "wordForward" | "wordBackward" | "wordEnd" | "pageUp" | "pageDown" | "documentStart"
            | "documentEnd" | "paragraphForward" | "paragraphBackward" => {
                let story = self.story_ref()?;
                let target = story.target(self.core(), name, self.preferred_x)?;
                let vertical = matches!(name, "moveUp" | "moveDown");
                let keep_x = if vertical {
                    match self.preferred_x {
                        Some(x) => Some(x),
                        None => story.caret_rect(self.core()).ok().map(|r| r.x),
                    }
                } else {
                    None
                };
                self.story_focus(target, extend)?;
                self.preferred_x = keep_x;
                self.result(false, Vec::new())?
            }
            "collapse" => {
                let focus = self.story_ref()?.focus;
                self.story_focus(focus, false)?;
                self.result(false, Vec::new())?
            }
            "selectWord" => {
                let (start, end) = self.story_ref()?.word_at(self.core())?;
                if let Some(story) = self.story.as_mut() {
                    story.anchor = start;
                    story.focus = end;
                }
                self.result(false, Vec::new())?
            }
            "selectParagraph" | "selectAll" => {
                let story = self.story_ref()?;
                let paragraphs = story.paragraphs(self.core())?;
                let (first, last) = if name == "selectAll" {
                    (0, paragraphs.len().saturating_sub(1))
                } else {
                    (story.focus.0, story.focus.0)
                };
                let end = paragraphs.get(last).map_or(0, |p| p.text.chars().count());
                if let Some(story) = self.story.as_mut() {
                    story.anchor = (first, 0);
                    story.focus = (last, end);
                }
                self.result(false, Vec::new())?
            }
            "deleteBackward" => self.story_edit("Delete", false, StoryEdit::Backspace)?,
            "deleteForward" => self.story_edit("Delete", false, StoryEdit::Delete)?,
            "splitParagraph" => self.story_edit("New Paragraph", false, StoryEdit::Split)?,
            "formatCharacters" => {
                let change: NativeCharacterFormatting = serde_json::from_value(
                    value.get("formatting").cloned().ok_or("formatCharacters needs `formatting`")?,
                )
                .map_err(|err| format!("formatCharacters: {err}"))?;
                self.story_edit("Format", false, StoryEdit::Format(&change))?
            }
            "setCaret" => {
                self.story = None;
                return Ok(None);
            }
            _ => {
                self.story = None;
                return Ok(None);
            }
        };
        Ok(Some(result))
    }

    fn story_focus(&mut self, target: Pos, extend: bool) -> Result<(), String> {
        let story = self.story.as_mut().ok_or("the caret is not in a header, note or text box")?;
        story.focus = target;
        if !extend {
            story.anchor = target;
        }
        Ok(())
    }

    /// A character toggle (bold, italic, underline, strike) inside the story.
    pub(super) fn story_toggle(&mut self, which: &str) -> Result<EditResult, String> {
        let story = self.story_ref()?.clone();
        let (start, _) = story.ordered();
        let on = self.story_char_on(&story, start, which)?;
        let mut change = NativeCharacterFormatting::default();
        match which {
            "bold" => change.bold = Some(!on),
            "italic" => change.italic = Some(!on),
            "underline" => change.underline = Some(!on),
            _ => change.strikethrough = Some(!on),
        }
        self.story_edit("Format", false, StoryEdit::Format(&change))
    }

    fn story_char_on(&self, story: &Story, at: Pos, which: &str) -> Result<bool, String> {
        let paragraph = story
            .paragraphs(self.core())?
            .get(at.0)
            .ok_or("the story paragraph was not found")?;
        let shape_id = paragraph
            .char_shapes
            .iter()
            .rev()
            .find(|r| r.start_pos as usize <= at.1)
            .or_else(|| paragraph.char_shapes.first())
            .map_or(0, |r| r.char_shape_id as usize);
        let shape = self
            .core()
            .document()
            .doc_info
            .char_shapes
            .get(shape_id)
            .ok_or("the character shape was not found")?;
        use rhwp::model::style::UnderlineType;
        Ok(match which {
            "bold" => shape.bold,
            "italic" => shape.italic,
            "underline" => !matches!(shape.underline_type, UnderlineType::None),
            _ => shape.strikethrough,
        })
    }

    pub(super) fn story_text_of_selection(&self) -> Result<String, String> {
        Ok(self.story_ref()?.selected_text(self.core()))
    }

    /// Enter the header or footer of `page` for editing.
    pub(super) fn enter_header_footer(&mut self, header: bool, page: Option<u32>) -> Result<EditResult, String> {
        let page = match page {
            Some(page) => page,
            None => self.caret_page()?,
        };
        let raw = engine(self.core().get_header_footer_edit_target_native(page, header))?;
        let target = parse_json(&raw)?;
        let field = |key: &str| {
            target
                .get(key)
                .and_then(Value::as_u64)
                .ok_or_else(|| format!("the page has no {} to edit: {raw}", if header { "header" } else { "footer" }))
        };
        let kind = StoryKind::HeaderFooter {
            section: field("sectionIndex")? as usize,
            header,
            apply_to: field("applyTo")? as u8,
        };
        if kind.paragraphs(self.core()).is_none() {
            return Err(format!("the page has no {} to edit", if header { "header" } else { "footer" }));
        }
        let last = kind.paragraphs(self.core()).map_or(0, |p| p.len().saturating_sub(1));
        let end = Story::new(kind.clone(), page as i32).length(self.core(), last);
        self.story_set(Story::new(kind, page as i32), (last, end))
    }

    /// Move to the previous or next page that has a header or footer.
    pub(super) fn step_header_footer(&mut self, direction: i32) -> Result<EditResult, String> {
        let story = self.story_ref()?.clone();
        let StoryKind::HeaderFooter { header, .. } = story.kind else {
            return Err("previous and next apply to headers and footers".into());
        };
        let page = story.caret_rect(self.core())?.page;
        let raw = engine(self.core().navigate_header_footer_by_page_native(page, header, direction))?;
        let target = parse_json(&raw)?;
        if target.get("ok").and_then(Value::as_bool) != Some(true) {
            return self.result(false, Vec::new());
        }
        self.enter_header_footer(header, target.get("pageIndex").and_then(Value::as_u64).map(|p| p as u32))
    }

    /// The control nearest at or before the body caret that `wanted` accepts:
    /// in the caret's paragraph up to the caret, else in the closest paragraph
    /// before it. The caret may sit in a spare paragraph after the host.
    fn control_before_caret(&self, wanted: impl Fn(&Paragraph, usize) -> bool) -> Option<(usize, usize, usize)> {
        let focus = self.selection().focus;
        let section = self.core().document().sections.get(focus.section as usize)?;
        for para in (0..=(focus.paragraph as usize).min(section.paragraphs.len().saturating_sub(1))).rev() {
            let paragraph = &section.paragraphs[para];
            let positions = paragraph.control_text_positions();
            let limit = if para == focus.paragraph as usize { focus.scalar_offset as usize } else { usize::MAX };
            let found = (0..paragraph.controls.len())
                .rev()
                .find(|i| wanted(paragraph, *i) && positions.get(*i).is_none_or(|p| *p <= limit));
            if let Some(control) = found {
                return Some((focus.section as usize, para, control));
            }
        }
        None
    }

    /// Enter the footnote or endnote nearest at or before the body caret.
    pub(super) fn enter_note_at_caret(&mut self) -> Result<EditResult, String> {
        let (section, para, control) = self
            .control_before_caret(|p, i| matches!(p.controls[i], Control::Footnote(_) | Control::Endnote(_)))
            .ok_or("there is no footnote or endnote before the caret")?;
        self.enter_note(section, para, control)
    }

    pub(super) fn enter_note(&mut self, section: usize, para: usize, control: usize) -> Result<EditResult, String> {
        let kind = StoryKind::Note { section, para, control };
        let paragraphs = kind.paragraphs(self.core()).ok_or("the note was not found")?;
        let last = paragraphs.len().saturating_sub(1);
        let page = self.note_page(section, para, control)?;
        let story = Story::new(kind, page as i32);
        let end = story.length(self.core(), last);
        self.story_set(story, (last, end))
    }

    fn note_page(&self, section: usize, para: usize, control: usize) -> Result<u32, String> {
        let info = parse_json(&engine(self.core().get_note_edit_info_native(section, para, control))?)?;
        info.get("pageNum")
            .and_then(Value::as_u64)
            .map(|p| p as u32)
            .ok_or_else(|| format!("the note has no page: {info}"))
    }

    /// Enter the text box of the shape control at `control` of a body paragraph.
    pub(super) fn enter_text_box(&mut self, section: usize, para: usize, control: usize) -> Result<EditResult, String> {
        let kind = StoryKind::TextBox { section, para, control };
        let paragraphs = kind.paragraphs(self.core()).ok_or("the shape has no text box")?;
        let last = paragraphs.len().saturating_sub(1);
        let story = Story::new(kind, -1);
        let end = story.length(self.core(), last);
        self.story_set(story, (last, end))
    }

    /// A click on a story's page area: the story and caret under it, if any.
    pub(super) fn story_hit(&self, page: u32, x: f64, y: f64) -> Result<Option<(Story, Pos)>, String> {
        let core = self.core();
        let hf = parse_json(&engine(core.hit_test_header_footer_native(page, x, y))?)?;
        if hf.get("hit").and_then(Value::as_bool) == Some(true) {
            let header = hf.get("isHeader").and_then(Value::as_bool).unwrap_or(true);
            let section = hf.get("sectionIndex").and_then(Value::as_u64).unwrap_or(0) as usize;
            let apply_to = hf.get("applyTo").and_then(Value::as_u64).unwrap_or(0) as u8;
            let inner = parse_json(&engine(core.hit_test_in_header_footer_native(page, header, x, y))?)?;
            let at = (
                inner.get("paraIndex").and_then(Value::as_u64).unwrap_or(0) as usize,
                inner.get("charOffset").and_then(Value::as_u64).unwrap_or(0) as usize,
            );
            let kind = StoryKind::HeaderFooter { section, header, apply_to };
            return Ok(Some((Story::new(kind, page as i32), at)));
        }
        let note = parse_json(&engine(core.hit_test_footnote_native(page, x, y))?)?;
        if note.get("hit").and_then(Value::as_bool) == Some(true) {
            let index = note.get("footnoteIndex").and_then(Value::as_u64).unwrap_or(0);
            let inner = parse_json(&engine(core.hit_test_in_footnote_native(page, x, y))?)?;
            let at = (
                inner.get("fnParaIndex").and_then(Value::as_u64).unwrap_or(0) as usize,
                inner.get("charOffset").and_then(Value::as_u64).unwrap_or(0) as usize,
            );
            if let Some(kind) = self.footnote_at(page, index as usize) {
                return Ok(Some((Story::new(kind, page as i32), at)));
            }
        }
        Ok(None)
    }

    /// The note control that renders as footnote `index` of `page`.
    fn footnote_at(&self, page: u32, index: usize) -> Option<StoryKind> {
        let core = self.core();
        for (section, sec) in core.document().sections.iter().enumerate() {
            for (para, paragraph) in sec.paragraphs.iter().enumerate() {
                for (control, c) in paragraph.controls.iter().enumerate() {
                    if !matches!(c, Control::Footnote(_)) {
                        continue;
                    }
                    let info = core.get_note_edit_info_native(section, para, control).ok()?;
                    let info: Value = serde_json::from_str(&info).ok()?;
                    if info.get("pageNum").and_then(Value::as_u64) == Some(u64::from(page))
                        && info.get("footnoteIndex").and_then(Value::as_u64) == Some(index as u64)
                    {
                        return Some(StoryKind::Note { section, para, control });
                    }
                }
            }
        }
        None
    }

    /// Commands that enter, leave or act inside a story. `None` when the id
    /// is not one of them and the caller dispatches it as usual.
    pub(super) fn execute_story(&mut self, id: &str, params: &Map<String, Value>) -> Option<Result<EditResult, String>> {
        let text_given = params.get("text").and_then(Value::as_str).is_some_and(|t| !t.is_empty());
        match id {
            "page:header-create" | "page:footer-create" => Some((|| {
                let header = id == "page:header-create";
                let apply_to = params.get("apply_to").and_then(Value::as_u64).unwrap_or(0) as u8;
                let page = self.caret_page()?;
                let created = self.execute_page(id, params).ok_or("header creation is not available")??;
                if text_given {
                    return Ok(created);
                }
                self.enter_header_footer_applied(header, apply_to, page)
            })()),
            "insert:footnote" | "insert:endnote" => Some((|| {
                let created = self.execute_insert(id, params).ok_or("note insertion is not available")??;
                if text_given {
                    return Ok(created);
                }
                let made = created.result.as_ref().ok_or("the engine returned no note position")?;
                let at = |key: &str| made.get(key).and_then(Value::as_u64).ok_or_else(|| format!("engine answer lacks `{key}`: {made}"));
                let section = self.selection().focus.section as usize;
                self.enter_note(section, at("paraIdx")? as usize, at("controlIdx")? as usize)
            })()),
            "insert:textbox" => Some((|| {
                let created = self.execute_insert(id, params).ok_or("text box insertion is not available")??;
                let made = created.result.as_ref().ok_or("the engine returned no text box position")?;
                let at = |key: &str| made.get(key).and_then(Value::as_u64).ok_or_else(|| format!("engine answer lacks `{key}`: {made}"));
                let section = self.selection().focus.section as usize;
                self.enter_text_box(section, at("paraIdx")? as usize, at("controlIdx")? as usize)
            })()),
            "page:header-edit" => Some(self.enter_header_footer(true, None)),
            "page:footer-edit" => Some(self.enter_header_footer(false, None)),
            "insert:note-edit" => Some(self.enter_note_at_caret()),
            "insert:textbox-edit" => Some(self.enter_text_box_at_caret()),
            "insert:note-close" | "page:headerfooter-close" | "insert:textbox-close" => Some(match self.story {
                Some(_) => self.story_leave(),
                None => Err("the caret is not in a header, note or text box".into()),
            }),
            "page:headerfooter-prev" => Some(self.step_header_footer(-1)),
            "page:headerfooter-next" => Some(self.step_header_footer(1)),
            _ if self.story.is_none() => None,
            "edit:select-all" => Some(self.story_command("selectAll", false, &Value::Null).and_then(|r| r.ok_or_else(|| "select all failed".into()))),
            "edit:delete" => Some(self.story_edit("Delete", false, StoryEdit::Delete)),
            "edit:copy" => Some((|| {
                let text = self.story_text_of_selection()?;
                let mut result = self.result(false, Vec::new())?;
                result.text = Some(text);
                Ok(result)
            })()),
            "edit:cut" => Some((|| {
                let text = self.story_text_of_selection()?;
                let mut result = self.story_edit("Cut", false, StoryEdit::DeleteSelection)?;
                result.text = Some(text);
                Ok(result)
            })()),
            "edit:paste" => Some(match params.get("text").and_then(Value::as_str) {
                Some(text) => self.story_edit("Paste", false, StoryEdit::Insert(text)),
                None => Err("parameter `text` is required".into()),
            }),
            "format:bold" => Some(self.story_toggle("bold")),
            "format:italic" => Some(self.story_toggle("italic")),
            "format:underline" => Some(self.story_toggle("underline")),
            "format:strikethrough" => Some(self.story_toggle("strikethrough")),
            _ => {
                if !(id.starts_with("view:") || id.starts_with("file:") || id.starts_with("edit:undo") || id.starts_with("edit:redo")) {
                    self.story = None;
                }
                None
            }
        }
    }

    fn enter_header_footer_applied(&mut self, header: bool, apply_to: u8, page: u32) -> Result<EditResult, String> {
        let section = self.selection().focus.section as usize;
        let kind = StoryKind::HeaderFooter { section, header, apply_to };
        let paragraphs = kind.paragraphs(self.core()).ok_or("the created header or footer was not found")?;
        let last = paragraphs.len().saturating_sub(1);
        let story = Story::new(kind, page as i32);
        let end = story.length(self.core(), last);
        self.story_set(story, (last, end))
    }

    /// Enter the text box nearest at or before the body caret.
    fn enter_text_box_at_caret(&mut self) -> Result<EditResult, String> {
        let (section, para, control) = self
            .control_before_caret(|p, i| text_box_paragraphs(p, i).is_some())
            .ok_or("there is no text box before the caret")?;
        self.enter_text_box(section, para, control)
    }

    /// A mouse click while a story holds the caret, or on a note: place the
    /// caret in the story under it, or leave the story when it hit the body.
    pub(super) fn story_click(&mut self, page: u32, x: f64, y: f64, extend: bool) -> Result<Option<EditResult>, String> {
        let hit = self.story_hit(page, x, y)?;
        match (hit, self.story.is_some()) {
            (Some((found, at)), true) => {
                let same = self.story.as_ref().is_some_and(|story| story.kind == found.kind);
                if same {
                    self.story_focus(at, extend)?;
                    self.preferred_x = None;
                    return self.result(false, Vec::new()).map(Some);
                }
                self.story_set(found, at).map(Some)
            }
            (Some((found, at)), false) if matches!(found.kind, StoryKind::Note { .. }) => {
                self.story_set(found, at).map(Some)
            }
            (None, true) => {
                self.story = None;
                Ok(None)
            }
            _ => Ok(None),
        }
    }

    /// Double-click on a header or footer area: enter it for editing.
    pub(super) fn enter_story_at_click(&mut self) -> Result<Option<EditResult>, String> {
        let Some((page, x, y)) = self.last_click else {
            return Ok(None);
        };
        match self.story_hit(page, x, y)? {
            Some((found, at)) => self.story_set(found, at).map(Some),
            None => Ok(None),
        }
    }
}
