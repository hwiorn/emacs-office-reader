//! FictionBook 2 (FB2, FB2.zip) as an EPUB: the top-level sections of the
//! main body are the chapters, the notes body is a chapter of footnotes
//! that note links point at, binaries are the images, and the title-info
//! is the metadata.

use super::pack::{self, Chapter, Image, Package};
use super::toc::Entry;
use crate::xml::{Document, Kind, NodeId, escape_attr, escape_text, unescape};
use std::collections::{HashMap, HashSet};

const STYLE: &str = "body { line-height: 1.4; }\n\
.author, .text-author, .date { text-align: right; font-style: italic; }\n\
.subtitle { text-align: center; font-weight: bold; }\n\
.epigraph { margin-left: 25%; font-style: italic; }\n\
.cite { margin-left: 2em; }\n\
.poem { margin: 1em 2em; }\n\
.stanza { margin-bottom: 1em; }\n\
.verse { margin: 0; }\n\
.empty-line { height: 1em; margin: 0; }\n\
.image, .cover { text-align: center; }\n\
img { max-width: 100%; }\n\
table { border-collapse: collapse; }\n\
td, th { border: 1px solid; padding: 0.2em 0.4em; }\n";

const NOTES_FILE: &str = "notes.xhtml";
const MAX_LABEL: usize = 80;

/// The FB2 text of `bytes`: the XML declaration's encoding (or a byte-order mark) decides.
fn decode(bytes: &[u8]) -> String {
    let head = String::from_utf8_lossy(&bytes[..bytes.len().min(200)]).to_ascii_lowercase();
    let declared = head
        .find("encoding=")
        .and_then(|at| {
            let rest = &head[at + 9..];
            let quote = rest.chars().next().filter(|c| matches!(c, '"' | '\''))?;
            rest[1..].split(quote).next().map(str::to_string)
        })
        .and_then(|label| encoding_rs::Encoding::for_label(label.as_bytes()))
        .unwrap_or(encoding_rs::UTF_8);
    declared.decode(bytes).0.into_owned()
}

struct Book<'a> {
    doc: &'a Document,
    /// Archive name of each binary, by FB2 id.
    images: HashMap<String, String>,
    /// File (relative to `text/`) holding each element id of the main body.
    homes: HashMap<String, String>,
    note_ids: HashSet<String>,
    counter: usize,
}

fn norm(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

impl<'a> Book<'a> {
    fn kids(&self, n: NodeId) -> &'a [NodeId] {
        &self.doc.nodes[n].children
    }

    fn elements(&self, n: NodeId, name: &str) -> Vec<NodeId> {
        self.kids(n).iter().copied().filter(|&c| self.doc.is_element(c) && self.doc.local(c) == name).collect()
    }

    fn first(&self, n: NodeId, name: &str) -> Option<NodeId> {
        self.elements(n, name).into_iter().next()
    }

    /// The text below `n`, entities resolved.
    fn text(&self, n: NodeId) -> String {
        let node = &self.doc.nodes[n];
        match &node.kind {
            Kind::Text => unescape(&node.raw),
            Kind::CData => node.raw.trim_start_matches("<![CDATA[").trim_end_matches("]]>").to_string(),
            Kind::Element(_) => self.kids(n).iter().map(|&c| self.text(c)).collect(),
            _ => String::new(),
        }
    }

    fn plain(&self, n: NodeId) -> String {
        norm(&self.text(n))
    }

    /// Text of a title or annotation: paragraphs joined by a space.
    fn paragraphs_text(&self, n: NodeId) -> String {
        let parts: Vec<String> = self.kids(n).iter().filter(|&&c| self.doc.is_element(c)).map(|&c| self.plain(c)).filter(|t| !t.is_empty()).collect();
        parts.join(" ")
    }

    fn attr(&self, n: NodeId, key: &str) -> Option<String> {
        let el = self.doc.element(n)?;
        el.attrs.iter().find(|a| crate::xml::local_name(&a.key) == key).map(|a| unescape(&a.raw))
    }

    /// The text of child `tag` of `parent`, when there is some.
    fn field(&self, parent: Option<NodeId>, tag: &str) -> Option<String> {
        parent.and_then(|p| self.first(p, tag)).map(|n| self.plain(n)).filter(|t| !t.is_empty())
    }

    fn person(&self, n: NodeId) -> String {
        let parts: Vec<String> = ["first-name", "middle-name", "last-name"]
            .iter()
            .filter_map(|tag| self.first(n, tag))
            .map(|c| self.plain(c))
            .filter(|t| !t.is_empty())
            .collect();
        if parts.is_empty() { self.first(n, "nickname").map(|c| self.plain(c)).unwrap_or_default() } else { parts.join(" ") }
    }

    fn people(&self, info: NodeId, tag: &str) -> Vec<String> {
        self.elements(info, tag).into_iter().map(|a| self.person(a)).filter(|p| !p.is_empty()).collect()
    }

    fn image_path(&self, n: NodeId) -> Option<String> {
        let href = self.attr(n, "href")?;
        self.images.get(href.trim_start_matches('#')).map(|name| format!("../images/{name}"))
    }

    fn next_id(&mut self) -> String {
        self.counter += 1;
        format!("sec-{}", self.counter)
    }

    // ---- inline content

    fn link(&mut self, n: NodeId, file: &str) -> String {
        let inner = self.inline(n, file);
        let Some(href) = self.attr(n, "href") else { return inner };
        let Some(id) = href.strip_prefix('#') else {
            return format!("<a href=\"{}\">{inner}</a>", escape_attr(&href));
        };
        let is_note = self.note_ids.contains(id);
        let target = if is_note {
            format!("{NOTES_FILE}#{id}")
        } else {
            match self.homes.get(id) {
                Some(home) => format!("{home}#{id}"),
                None => return inner,
            }
        };
        let kind = if is_note || self.attr(n, "type").as_deref() == Some("note") {
            " epub:type=\"noteref\" role=\"doc-noteref\""
        } else {
            ""
        };
        format!("<a href=\"{}\"{kind}>{inner}</a>", escape_attr(&target))
    }

    fn inline_image(&self, n: NodeId) -> String {
        match self.image_path(n) {
            Some(src) => {
                let alt = self.attr(n, "title").or_else(|| self.attr(n, "alt")).unwrap_or_default();
                format!("<img src=\"{}\" alt=\"{}\"/>", escape_attr(&src), escape_attr(&alt))
            }
            None => String::new(),
        }
    }

    fn inline(&mut self, n: NodeId, file: &str) -> String {
        let mut out = String::new();
        for &c in self.kids(n) {
            match &self.doc.nodes[c].kind {
                Kind::Text | Kind::CData => out.push_str(&escape_text(&self.text(c))),
                Kind::Element(_) => {
                    let name = self.doc.local(c).to_string();
                    let wrap = |tag: &str, inner: String| format!("<{tag}>{inner}</{tag}>");
                    out.push_str(&match name.as_str() {
                        "emphasis" => wrap("em", self.inline(c, file)),
                        "strong" => wrap("strong", self.inline(c, file)),
                        "strikethrough" => wrap("s", self.inline(c, file)),
                        "sub" => wrap("sub", self.inline(c, file)),
                        "sup" => wrap("sup", self.inline(c, file)),
                        "code" => wrap("code", self.inline(c, file)),
                        "style" => {
                            let class = self.attr(c, "name").unwrap_or_default();
                            format!("<span class=\"{}\">{}</span>", escape_attr(&class), self.inline(c, file))
                        }
                        "a" => self.link(c, file),
                        "image" => self.inline_image(c),
                        _ => self.inline(c, file),
                    });
                }
                _ => {}
            }
        }
        out
    }

    // ---- block content

    fn id_attr(&self, n: NodeId) -> String {
        self.attr(n, "id").map(|id| format!(" id=\"{}\"", escape_attr(&id))).unwrap_or_default()
    }

    /// A `title`: its paragraphs on separate lines.
    fn title_lines(&mut self, n: NodeId, file: &str) -> String {
        let mut lines: Vec<String> = Vec::new();
        for &c in self.kids(n) {
            if !self.doc.is_element(c) {
                continue;
            }
            match self.doc.local(c) {
                "empty-line" => {}
                _ => lines.push(self.inline(c, file)),
            }
        }
        lines.join("<br/>")
    }

    fn table(&mut self, n: NodeId, file: &str) -> String {
        let mut out = String::from("<table>");
        for tr in self.elements(n, "tr") {
            out.push_str("<tr>");
            for &cell in self.kids(tr) {
                if !self.doc.is_element(cell) || !matches!(self.doc.local(cell), "td" | "th") {
                    continue;
                }
                let tag = self.doc.local(cell).to_string();
                let mut attrs = String::new();
                for key in ["align", "colspan", "rowspan"] {
                    if let Some(v) = self.attr(cell, key) {
                        attrs.push_str(&format!(" {key}=\"{}\"", escape_attr(&v)));
                    }
                }
                out.push_str(&format!("<{tag}{attrs}>{}</{tag}>", self.inline(cell, file)));
            }
            out.push_str("</tr>");
        }
        out.push_str("</table>");
        out
    }

    fn poem(&mut self, n: NodeId, file: &str) -> String {
        let mut out = String::from("<div class=\"poem\">");
        for &c in self.kids(n) {
            if !self.doc.is_element(c) {
                continue;
            }
            match self.doc.local(c) {
                "title" => out.push_str(&format!("<p class=\"poem-title\">{}</p>", self.title_lines(c, file))),
                "stanza" => {
                    out.push_str("<div class=\"stanza\">");
                    for &v in self.kids(c) {
                        if !self.doc.is_element(v) {
                            continue;
                        }
                        match self.doc.local(v) {
                            "v" => out.push_str(&format!("<p class=\"verse\"{}>{}</p>", self.id_attr(v), self.inline(v, file))),
                            "title" => out.push_str(&format!("<p class=\"poem-title\">{}</p>", self.title_lines(v, file))),
                            _ => out.push_str(&self.block(v, file, 1)),
                        }
                    }
                    out.push_str("</div>");
                }
                _ => out.push_str(&self.block(c, file, 1)),
            }
        }
        out.push_str("</div>");
        out
    }

    fn quote(&mut self, n: NodeId, file: &str, class: &str) -> String {
        let mut out = format!("<blockquote class=\"{class}\">");
        for &c in self.kids(n) {
            if self.doc.is_element(c) {
                out.push_str(&self.block(c, file, 1));
            }
        }
        out.push_str("</blockquote>");
        out
    }

    /// One block element. `depth` is the nesting of sections around it (0 for the chapter itself).
    fn block(&mut self, n: NodeId, file: &str, depth: usize) -> String {
        let name = self.doc.local(n).to_string();
        match name.as_str() {
            "p" => format!("<p{}>{}</p>", self.id_attr(n), self.inline(n, file)),
            "empty-line" => "<p class=\"empty-line\"><br/></p>".to_string(),
            "subtitle" => format!("<p class=\"subtitle\"{}>{}</p>", self.id_attr(n), self.inline(n, file)),
            "text-author" => format!("<p class=\"text-author\">{}</p>", self.inline(n, file)),
            "date" => format!("<p class=\"date\">{}</p>", self.inline(n, file)),
            "cite" => self.quote(n, file, "cite"),
            "epigraph" => self.quote(n, file, "epigraph"),
            "annotation" => {
                let inner: String = self.kids(n).iter().filter(|&&c| self.doc.is_element(c)).map(|&c| c).collect::<Vec<_>>().into_iter().map(|c| self.block(c, file, depth)).collect();
                format!("<div class=\"annotation\">{inner}</div>")
            }
            "poem" => self.poem(n, file),
            "table" => self.table(n, file),
            "image" => match self.image_path(n) {
                Some(_) => format!("<div class=\"image\"{}>{}</div>", self.id_attr(n), self.inline_image(n)),
                None => String::new(),
            },
            "section" => self.section(n, file, depth, &mut Vec::new()),
            _ => self.inline(n, file),
        }
    }

    /// A section: its heading, its blocks and its sub-sections; titled sub-sections add
    /// entries to `toc`.
    fn section(&mut self, n: NodeId, file: &str, depth: usize, toc: &mut Vec<Entry>) -> String {
        let id = self.attr(n, "id").unwrap_or_else(|| self.next_id());
        let mut out = format!("<section id=\"{}\">", escape_attr(&id));
        let mut children_toc = Vec::new();
        for &c in self.kids(n) {
            if !self.doc.is_element(c) {
                continue;
            }
            if self.doc.local(c) == "title" {
                let level = (depth + 1).min(6);
                out.push_str(&format!("<h{level}>{}</h{level}>", self.title_lines(c, file)));
            } else if self.doc.local(c) == "section" {
                out.push_str(&self.section(c, file, depth + 1, &mut children_toc));
            } else {
                out.push_str(&self.block(c, file, depth));
            }
        }
        out.push_str("</section>");
        let label = self.label(n);
        match (depth > 0 && self.first(n, "title").is_some(), label) {
            (true, Some(label)) => toc.push(Entry { label, href: format!("text/{file}#{id}"), children: children_toc }),
            _ => toc.append(&mut children_toc),
        }
        out
    }

    /// The label of a section: its title, or else the start of its first paragraph.
    fn label(&self, n: NodeId) -> Option<String> {
        if let Some(t) = self.first(n, "title") {
            let text = self.paragraphs_text(t);
            if !text.is_empty() {
                return Some(text);
            }
        }
        let first = self.kids(n).iter().copied().find(|&c| self.doc.is_element(c) && self.doc.local(c) == "p" && !self.plain(c).is_empty())?;
        let text = self.plain(first);
        if text.chars().count() <= MAX_LABEL {
            return Some(text);
        }
        let cut: String = text.chars().take(MAX_LABEL).collect();
        let head = cut.rsplit_once(' ').map_or(cut.as_str(), |(head, _)| head);
        Some(format!("{head}…"))
    }
}

fn page(title: &str, lang: &str, body: &str) -> String {
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" lang=\"{lang}\" xml:lang=\"{lang}\">\n<head><meta charset=\"utf-8\"/><title>{title}</title><link rel=\"stylesheet\" type=\"text/css\" href=\"../style.css\"/></head>\n<body>\n{body}\n</body>\n</html>\n",
        title = escape_text(title),
        lang = escape_attr(lang),
    )
}

fn media_extension(content_type: &str, id: &str) -> &'static str {
    match content_type.to_ascii_lowercase().as_str() {
        "image/jpeg" | "image/jpg" => "jpg",
        "image/png" => "png",
        "image/gif" => "gif",
        "image/svg+xml" => "svg",
        "image/webp" => "webp",
        _ => match id.rsplit('.').next().map(str::to_ascii_lowercase).as_deref() {
            Some("jpg" | "jpeg") => "jpg",
            Some("png") => "png",
            Some("gif") => "gif",
            _ => "bin",
        },
    }
}

fn media_type(extension: &str) -> &'static str {
    match extension {
        "jpg" => "image/jpeg",
        "png" => "image/png",
        "gif" => "image/gif",
        "svg" => "image/svg+xml",
        "webp" => "image/webp",
        _ => "application/octet-stream",
    }
}

/// A file name for binary `id` that is unique among `taken`.
fn file_name(id: &str, extension: &str, taken: &HashSet<String>) -> String {
    let safe: String = id.chars().map(|c| if c.is_alphanumeric() || matches!(c, '.' | '-' | '_') { c } else { '_' }).collect();
    let safe = if safe.is_empty() { "image".to_string() } else { safe };
    let stem = safe.strip_suffix(&format!(".{extension}")).unwrap_or(&safe);
    let mut name = format!("{stem}.{extension}");
    let mut n = 1;
    while taken.contains(&name) {
        n += 1;
        name = format!("{stem}-{n}.{extension}");
    }
    name
}

fn identifier(info: Option<&str>, bytes: &[u8]) -> String {
    match info.map(str::trim).filter(|s| !s.is_empty()) {
        Some(id) => id.to_string(),
        None => {
            let hash = bytes.iter().fold(0xcbf29ce484222325u64, |h, &b| (h ^ u64::from(b)).wrapping_mul(0x100000001b3));
            format!("urn:fb2:{hash:016x}")
        }
    }
}

fn chapter_file(index: usize) -> String {
    format!("chapter-{index:03}.xhtml")
}

/// The EPUB made from the FB2 text `bytes`.
pub fn to_epub(bytes: &[u8]) -> Result<Vec<u8>, String> {
    let text = decode(bytes);
    let doc = Document::parse(&text).map_err(|e| format!("not a valid FB2 file: {}", e.describe(&text)))?;
    if doc.local(doc.root) != "FictionBook" {
        return Err("not a valid FB2 file: the root element is not FictionBook".to_string());
    }
    let mut book = Book { doc: &doc, images: HashMap::new(), homes: HashMap::new(), note_ids: HashSet::new(), counter: 0 };
    let root = doc.root;
    let bodies = book.elements(root, "body");
    if bodies.is_empty() {
        return Err("not a valid FB2 file: it has no body".to_string());
    }

    // Binaries
    let mut images = Vec::new();
    let mut taken = HashSet::new();
    for b in book.elements(root, "binary") {
        let (Some(id), data) = (book.attr(b, "id"), book.text(b)) else { continue };
        let Ok(data) = crate::base64_decode(&data) else { continue };
        let ext = media_extension(&book.attr(b, "content-type").unwrap_or_default(), &id);
        let name = file_name(&id, ext, &taken);
        taken.insert(name.clone());
        book.images.insert(id, name.clone());
        images.push(Image { name, media_type: media_type(ext).to_string(), data });
    }

    // Metadata
    let description = book.first(root, "description");
    let info = description.and_then(|d| book.first(d, "title-info"));
    let doc_info = description.and_then(|d| book.first(d, "document-info"));
    let publish = description.and_then(|d| book.first(d, "publish-info"));
    let title = book.field(info, "book-title").unwrap_or_else(|| "Untitled".to_string());
    let language = book.field(info, "lang").unwrap_or_else(|| "und".to_string());
    let creators = info.map(|i| book.people(i, "author")).unwrap_or_default();
    let mut subjects: Vec<String> = info.map(|i| book.elements(i, "genre").into_iter().map(|g| book.plain(g)).collect()).unwrap_or_default();
    if let Some(k) = book.field(info, "keywords") {
        subjects.extend(k.split(',').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()));
    }
    let annotation = info.and_then(|i| book.first(i, "annotation"));
    let date = info.and_then(|i| book.first(i, "date")).map(|d| book.attr(d, "value").unwrap_or_else(|| book.plain(d))).filter(|d| !d.is_empty());
    let series = info.and_then(|i| book.first(i, "sequence")).and_then(|s| Some((book.attr(s, "name")?, book.attr(s, "number"))));
    let cover_href = info.and_then(|i| book.first(i, "coverpage")).and_then(|c| book.first(c, "image")).and_then(|i| book.attr(i, "href"));
    let cover = cover_href.and_then(|h| book.images.get(h.trim_start_matches('#')).cloned());

    // Bodies: the notes bodies, then the main ones
    let is_notes = |b: NodeId| matches!(book.attr(b, "name").as_deref(), Some("notes" | "comments"));
    let (notes_bodies, main_bodies): (Vec<NodeId>, Vec<NodeId>) = bodies.iter().partition(|&&b| is_notes(b));
    let main_bodies = if main_bodies.is_empty() { notes_bodies.clone() } else { main_bodies };
    let notes_bodies: Vec<NodeId> = notes_bodies.into_iter().filter(|b| !main_bodies.contains(b)).collect();
    let note_sections: Vec<NodeId> = notes_bodies.iter().flat_map(|&b| book.elements(b, "section")).collect();
    for &s in &note_sections {
        if let Some(id) = book.attr(s, "id") {
            book.note_ids.insert(id);
        }
    }

    // Chapters: front matter first, then the top-level sections of the main bodies
    let mut front_blocks: Vec<NodeId> = Vec::new();
    let mut chapter_sections: Vec<NodeId> = Vec::new();
    for &body in &main_bodies {
        let mut sections = book.elements(body, "section");
        let others: Vec<NodeId> = book.kids(body).iter().copied().filter(|&c| book.doc.is_element(c) && book.doc.local(c) != "section").collect();
        front_blocks.extend(others);
        if sections.len() == 1 && !book.elements(sections[0], "section").is_empty() {
            let wrapper = sections.remove(0);
            front_blocks.extend(book.kids(wrapper).iter().copied().filter(|&c| book.doc.is_element(c) && book.doc.local(c) != "section"));
            sections = book.elements(wrapper, "section");
        }
        chapter_sections.extend(sections);
    }
    let first_chapter = 1;
    for (i, &s) in chapter_sections.iter().enumerate() {
        let file = chapter_file(first_chapter + i);
        for e in book.doc.elements().into_iter().filter(|&e| book.doc.is_ancestor(s, e)) {
            if let Some(id) = book.attr(e, "id") {
                book.homes.insert(id, file.clone());
            }
        }
    }
    for e in note_sections.iter().flat_map(|&s| book.doc.elements().into_iter().filter(move |&e| book.doc.is_ancestor(s, e))).collect::<Vec<_>>() {
        if let Some(id) = book.attr(e, "id") {
            book.homes.entry(id).or_insert_with(|| NOTES_FILE.to_string());
        }
    }

    let title_file = "title.xhtml".to_string();
    let mut front = String::from("<section class=\"title-page\" epub:type=\"titlepage\">");
    if let Some(name) = &cover {
        front.push_str(&format!("<div class=\"cover\"><img src=\"../images/{}\" alt=\"Cover\"/></div>", escape_attr(name)));
    }
    front.push_str(&format!("<h1 class=\"book-title\">{}</h1>", escape_text(&title)));
    for a in &creators {
        front.push_str(&format!("<p class=\"author\">{}</p>", escape_text(a)));
    }
    if let Some(a) = annotation {
        front.push_str(&book.block(a, &title_file, 0));
    }
    for &b in &front_blocks {
        let name = book.doc.local(b).to_string();
        if name == "title" {
            front.push_str(&format!("<h2 class=\"body-title\">{}</h2>", book.title_lines(b, &title_file)));
        } else {
            front.push_str(&book.block(b, &title_file, 1));
        }
    }
    front.push_str("</section>");

    let mut chapters = vec![Chapter { name: title_file.clone(), xhtml: page(&title, &language, &front) }];
    let mut toc = vec![Entry { label: title.clone(), href: format!("text/{title_file}"), children: Vec::new() }];
    for (i, &s) in chapter_sections.iter().enumerate() {
        let file = chapter_file(first_chapter + i);
        let mut children = Vec::new();
        let html = book.section(s, &file, 0, &mut children);
        let label = book.label(s).unwrap_or_else(|| format!("Section {}", i + 1));
        toc.push(Entry { label: label.clone(), href: format!("text/{file}"), children });
        chapters.push(Chapter { name: file, xhtml: page(&label, &language, &html) });
    }
    if !note_sections.is_empty() {
        let mut notes = String::from("<section class=\"notes\" epub:type=\"footnotes\"><h1>Notes</h1>");
        for &s in &note_sections {
            let id = book.attr(s, "id").unwrap_or_else(|| book.next_id());
            let mut inner = String::new();
            for &c in book.kids(s) {
                if !book.doc.is_element(c) {
                    continue;
                }
                match book.doc.local(c) {
                    "title" => inner.push_str(&format!("<p class=\"note-label\"><strong>{}</strong></p>", book.title_lines(c, NOTES_FILE))),
                    _ => inner.push_str(&book.block(c, NOTES_FILE, 1)),
                }
            }
            notes.push_str(&format!("<aside epub:type=\"footnote\" role=\"doc-footnote\" id=\"{}\">{inner}</aside>", escape_attr(&id)));
        }
        notes.push_str("</section>");
        chapters.push(Chapter { name: NOTES_FILE.to_string(), xhtml: page("Notes", &language, &notes) });
        toc.push(Entry { label: "Notes".to_string(), href: format!("text/{NOTES_FILE}"), children: Vec::new() });
    }

    let package = Package {
        title,
        language,
        identifier: identifier(book.field(doc_info, "id").as_deref(), bytes),
        creators,
        contributors: info.map(|i| book.people(i, "translator")).unwrap_or_default(),
        subjects,
        description: annotation.map(|a| book.paragraphs_text(a)).filter(|d| !d.is_empty()),
        publisher: book.field(publish, "publisher"),
        date,
        series,
        cover,
        chapters,
        toc,
        images,
        stylesheet: STYLE.to_string(),
    };
    pack::write(&package)
}
