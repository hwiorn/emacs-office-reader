//! A DjVu document opened for viewing: page sizes, rendering to PNG, the text
//! layer (page text, words with rectangles, search) and the outline.

use djvu_rs::djvu_render::Resampling;
use djvu_rs::{DjVuBookmark, Document, TextZone, TextZoneKind};
use office_common::image::{encode_png, transform, Rgba};
use serde_json::json;
use std::path::Path;

/// Largest rendering in pixels (width times height); a bigger request is refused
/// instead of exhausting memory.
const MAX_PIXELS: u64 = 80_000_000;

/// Decoded pages kept in the engine's per-page cache after a render.
const CACHE_BUDGET: usize = 192 * 1024 * 1024;

pub struct Djvu {
    doc: Document,
    file_size: u64,
}

/// A word of the text layer with its rectangle `[x0, y0, x1, y1]` in page
/// pixels (top left origin) at scale 1.
#[derive(Debug, Clone, PartialEq)]
pub struct Word {
    pub text: String,
    pub rect: [f64; 4],
    pub line: usize,
}

/// A search match: the matched text as the page spells it, the words around
/// it and the rectangles (one per line) it covers.
#[derive(Debug, Clone, PartialEq)]
pub struct Hit {
    pub page: usize,
    pub text: String,
    pub context: String,
    pub rects: Vec<[f64; 4]>,
}

/// An outline entry; `page` is `None` when its target is not a page of this file.
#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    pub level: usize,
    pub title: String,
    pub page: Option<usize>,
}

impl Djvu {
    pub fn open(path: &Path) -> Result<Djvu, String> {
        let bytes = std::fs::read(path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
        if !bytes.starts_with(b"AT&TFORM") {
            return Err(format!("{} is not a DjVu file", path.display()));
        }
        let file_size = bytes.len() as u64;
        let doc = Document::from_bytes(bytes).map_err(|e| format!("cannot open {}: {e}", path.display()))?;
        Ok(Djvu { doc, file_size })
    }

    pub fn page_count(&self) -> usize {
        self.doc.page_count()
    }

    fn page(&self, page: usize) -> Result<djvu_rs::Page<'_>, String> {
        if page >= self.page_count() {
            return Err(format!("page {page} does not exist (the document has {} pages, 0-based)", self.page_count()));
        }
        self.doc.page(page).map_err(|e| format!("page {page}: {e}"))
    }

    /// Size in pixels of PAGE as displayed (the page's own rotation applied) at scale 1.
    pub fn page_size(&self, page: usize) -> Result<(u32, u32), String> {
        let p = self.page(page)?;
        Ok((p.display_width(), p.display_height()))
    }

    fn pixels(&self, page: usize, width: u32, height: u32) -> Result<Rgba, String> {
        if u64::from(width) * u64::from(height) > MAX_PIXELS {
            return Err(format!("a {width}x{height} rendering is too large; zoom out"));
        }
        let p = self.page(page)?;
        let mut options = p.options_for_size(width, height);
        options.resampling = Resampling::Lanczos3;
        options.permissive = true;
        let pixmap = p.render_with(&options).map_err(|e| format!("page {page}: {e}"))?;
        self.doc.inner().enforce_cache_budget(CACHE_BUDGET, &[page]);
        Rgba::new(pixmap.width, pixmap.height, pixmap.data)
    }

    /// PNG of PAGE at SCALE, turned clockwise by ROTATION degrees, colours inverted when INVERT.
    pub fn render(&self, page: usize, scale: f64, rotation: i64, invert: bool) -> Result<Vec<u8>, String> {
        if !scale.is_finite() || scale <= 0.0 {
            return Err(format!("scale {scale} must be a positive number"));
        }
        let (w, h) = self.page_size(page)?;
        let size = |n: u32| (f64::from(n) * scale).round().clamp(1.0, f64::from(u32::MAX)) as u32;
        let image = self.pixels(page, size(w), size(h))?;
        encode_png(&transform(image, rotation, invert))
    }

    /// PNG of PAGE fitting EDGE by EDGE pixels.
    pub fn thumbnail(&self, page: usize, edge: u32) -> Result<Vec<u8>, String> {
        if edge == 0 {
            return Err("thumbnail size must be positive".to_string());
        }
        let (w, h) = self.page_size(page)?;
        self.render(page, f64::from(edge) / f64::from(w.max(h)), 0, false)
    }

    /// The words of PAGE's text layer in reading order; empty when the page has none.
    pub fn words(&self, page: usize) -> Result<Vec<Word>, String> {
        let p = self.page(page)?;
        let (w, h) = (p.display_width(), p.display_height());
        let layer = p
            .text_layer()
            .map_err(|e| format!("page {page}: text layer: {e}"))?
            .map(|layer| layer.transform(p.width(), p.height(), p.rotation(), w, h));
        let mut words = Vec::new();
        if let Some(layer) = layer {
            let mut line = 0;
            for zone in &layer.zones {
                collect_words(zone, &mut line, &mut words);
            }
        }
        Ok(words)
    }

    /// The text of PAGE, one line per text line, without the layer's separator codes.
    pub fn page_text(&self, page: usize) -> Result<String, String> {
        let words = self.words(page)?;
        let mut out = String::new();
        let mut line = None;
        for word in &words {
            match line {
                Some(l) if l == word.line => out.push(' '),
                Some(_) => out.push('\n'),
                None => {}
            }
            line = Some(word.line);
            out.push_str(&word.text);
        }
        Ok(out)
    }

    /// Matches of QUERY on every page, at most LIMIT.
    pub fn search(&self, query: &str, case_sensitive: bool, limit: usize) -> Result<Vec<Hit>, String> {
        if query.trim().is_empty() {
            return Err("empty search query".to_string());
        }
        let fold = |c: char| if case_sensitive { c } else { c.to_lowercase().next().unwrap_or(c) };
        let needle: Vec<char> = query.split_whitespace().collect::<Vec<_>>().join(" ").chars().map(fold).collect();
        let mut hits = Vec::new();
        for page in 0..self.page_count() {
            if hits.len() >= limit {
                break;
            }
            let words = self.words(page)?;
            search_page(page, &words, &needle, &fold, limit - hits.len(), &mut hits);
        }
        Ok(hits)
    }

    /// The outline as a flat list in reading order.
    pub fn outline(&self) -> Vec<Entry> {
        let marks = self.doc.bookmarks().unwrap_or_default();
        let titles = self.page_titles();
        let mut out = Vec::new();
        for mark in &marks {
            self.flatten(mark, 1, &titles, &mut out);
        }
        out
    }

    /// Page names (printed numbers) and directory ids, in page order.
    fn page_titles(&self) -> Vec<(String, String)> {
        self.doc
            .inner()
            .component_directory()
            .unwrap_or_default()
            .into_iter()
            .filter(|c| c.kind == 'P')
            .map(|c| (c.id, c.title))
            .collect()
    }

    fn flatten(&self, mark: &DjVuBookmark, level: usize, titles: &[(String, String)], out: &mut Vec<Entry>) {
        out.push(Entry { level, title: mark.title.clone(), page: self.target_page(&mark.url, titles) });
        for child in &mark.children {
            self.flatten(child, level + 1, titles, out);
        }
    }

    /// The 0-based page a bookmark URL points at: `#N` (1-based), `#NAME` (a page's id or title).
    fn target_page(&self, url: &str, titles: &[(String, String)]) -> Option<usize> {
        let target = url.strip_prefix('#')?;
        if let Ok(n) = target.parse::<usize>() {
            return (1..=self.page_count()).contains(&n).then(|| n - 1);
        }
        titles.iter().position(|(id, title)| id == target || title == target)
    }

    pub fn to_json(&self) -> serde_json::Value {
        let pages: Vec<_> = (0..self.page_count())
            .filter_map(|i| self.doc.page(i).ok())
            .map(|p| json!({"width": p.display_width(), "height": p.display_height(), "dpi": p.dpi()}))
            .collect();
        let meta = self.doc.inner().metadata().ok().flatten();
        json!({
            "pages": self.page_count(),
            "pageInfo": pages,
            "hasOutline": !self.doc.bookmarks().unwrap_or_default().is_empty(),
            "fileSize": self.file_size,
            "title": meta.as_ref().and_then(|m| m.title.clone()),
            "author": meta.as_ref().and_then(|m| m.author.clone()),
        })
    }
}

fn collect_words(zone: &TextZone, line: &mut usize, words: &mut Vec<Word>) {
    let has_words = |z: &TextZone| -> bool {
        fn any(z: &TextZone) -> bool {
            z.kind == TextZoneKind::Word || z.children.iter().any(any)
        }
        z.children.iter().any(any)
    };
    match zone.kind {
        TextZoneKind::Word => push_word(zone, *line, words),
        TextZoneKind::Line => {
            *line += 1;
            if has_words(zone) {
                zone.children.iter().for_each(|c| collect_words(c, line, words));
            } else {
                push_word(zone, *line, words);
            }
        }
        _ => {
            if zone.children.is_empty() {
                push_word(zone, *line, words);
            } else {
                zone.children.iter().for_each(|c| collect_words(c, line, words));
            }
        }
    }
}

fn push_word(zone: &TextZone, line: usize, words: &mut Vec<Word>) {
    let text: String = zone.text.chars().filter(|c| !c.is_control()).collect::<String>().trim().to_string();
    if text.is_empty() {
        return;
    }
    let r = &zone.rect;
    let (x, y) = (f64::from(r.x), f64::from(r.y));
    words.push(Word { text, rect: [x, y, x + f64::from(r.width), y + f64::from(r.height)], line });
}

/// Append the matches of NEEDLE in the words of PAGE, at most ROOM of them.
fn search_page(page: usize, words: &[Word], needle: &[char], fold: &dyn Fn(char) -> char, room: usize, hits: &mut Vec<Hit>) {
    let mut chars: Vec<char> = Vec::new();
    let mut owner: Vec<Option<usize>> = Vec::new();
    for (i, word) in words.iter().enumerate() {
        if i > 0 {
            chars.push(' ');
            owner.push(None);
        }
        for c in word.text.chars() {
            chars.push(c);
            owner.push(Some(i));
        }
    }
    let folded: Vec<char> = chars.iter().map(|&c| fold(c)).collect();
    let mut found = 0;
    let mut at = 0;
    while found < room && at + needle.len() <= folded.len() {
        if folded[at..at + needle.len()] != *needle {
            at += 1;
            continue;
        }
        let end = at + needle.len();
        let covered: Vec<usize> = owner[at..end].iter().flatten().copied().collect();
        let mut rects: Vec<[f64; 4]> = Vec::new();
        let mut line = None;
        for &w in &covered {
            let word = &words[w];
            match rects.last_mut() {
                Some(last) if line == Some(word.line) => {
                    last[0] = last[0].min(word.rect[0]);
                    last[1] = last[1].min(word.rect[1]);
                    last[2] = last[2].max(word.rect[2]);
                    last[3] = last[3].max(word.rect[3]);
                }
                _ => rects.push(word.rect),
            }
            line = Some(word.line);
        }
        let from = at.saturating_sub(30);
        let to = (end + 30).min(chars.len());
        hits.push(Hit {
            page,
            text: chars[at..end].iter().collect(),
            context: chars[from..to].iter().collect::<String>().split_whitespace().collect::<Vec<_>>().join(" "),
            rects,
        });
        found += 1;
        at = end;
    }
}
