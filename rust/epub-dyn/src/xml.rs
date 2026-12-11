//! Source-preserving XML tree.
//!
//! Every parsed node keeps the exact source text it came from, so a document
//! serialises back byte-identically; only nodes that an edit touches are
//! rebuilt. Spans (byte offsets into the parsed text, BOM excluded) let the
//! chapter splitter cut at a source position.

use quick_xml::Reader;
use quick_xml::escape::{resolve_html5_entity, resolve_xml_entity};
use quick_xml::events::{BytesStart, Event};
use std::collections::HashMap;

pub type NodeId = usize;

/// The document node; its children are the prolog, root element and trailer.
pub const DOCUMENT: NodeId = 0;

#[derive(Clone, Debug)]
pub struct Attr {
    pub key: String,
    /// Value exactly as written between the quotes (still escaped).
    pub raw: String,
}

#[derive(Clone, Debug)]
pub struct Element {
    pub name: String,
    pub attrs: Vec<Attr>,
    /// Source start tag; `None` once the attributes changed.
    pub start_raw: Option<String>,
    /// Source end tag; empty for `<x/>`.
    pub end_raw: String,
    pub self_closing: bool,
}

#[derive(Clone, Debug)]
pub enum Kind {
    Document,
    Element(Element),
    /// Character data with entity references, as written.
    Text,
    CData,
    Comment,
    Pi,
    Decl,
    DocType,
    /// Markup inserted by an edit, written verbatim.
    Raw,
}

#[derive(Clone, Debug)]
pub struct Node {
    pub kind: Kind,
    /// Source text for every kind except `Element` and `Document`.
    pub raw: String,
    pub parent: Option<NodeId>,
    pub children: Vec<NodeId>,
    /// Byte range of the whole node in the parsed text.
    pub span: (usize, usize),
    /// Byte range of an element's content (between its tags).
    pub inner: (usize, usize),
}

#[derive(Clone, Debug)]
pub struct Document {
    pub nodes: Vec<Node>,
    pub root: NodeId,
    bom: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct XmlError {
    /// Byte offset in the parsed text (BOM excluded).
    pub offset: usize,
    pub message: String,
}

impl XmlError {
    fn at(offset: usize, message: impl Into<String>) -> Self {
        XmlError { offset, message: message.into() }
    }

    /// "LINE:COL: message" for `src`.
    pub fn describe(&self, src: &str) -> String {
        let (line, col) = line_col(strip_bom(src), self.offset);
        format!("{line}:{col}: {}", self.message)
    }
}

pub fn strip_bom(src: &str) -> &str {
    src.strip_prefix('\u{feff}').unwrap_or(src)
}

/// 1-based line and column (in characters) of byte `offset` in `src`.
pub fn line_col(src: &str, offset: usize) -> (usize, usize) {
    let mut end = offset.min(src.len());
    while !src.is_char_boundary(end) {
        end -= 1;
    }
    let before = &src[..end];
    let line = before.matches('\n').count() + 1;
    let line_start = before.rfind('\n').map_or(0, |i| i + 1);
    (line, before[line_start..].chars().count() + 1)
}

pub fn local_name(name: &str) -> &str {
    name.rsplit(':').next().unwrap_or(name)
}

pub fn escape_text(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            _ => out.push(c),
        }
    }
    out
}

pub fn escape_attr(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(c),
        }
    }
    out
}

/// Resolve one entity name (without `&` and `;`).
pub fn resolve_entity(name: &str) -> Option<String> {
    if let Some(num) = name.strip_prefix('#') {
        let code = match num.strip_prefix('x').or_else(|| num.strip_prefix('X')) {
            Some(hex) => u32::from_str_radix(hex, 16).ok()?,
            None => num.parse::<u32>().ok()?,
        };
        return char::from_u32(code).map(String::from);
    }
    resolve_xml_entity(name)
        .or_else(|| resolve_html5_entity(name))
        .map(String::from)
}

/// Unescape character data; unknown references stay literal.
pub fn unescape(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut rest = raw;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let tail = &rest[amp + 1..];
        let resolved = tail
            .find(';')
            .filter(|&semi| semi > 0 && semi <= 32)
            .and_then(|semi| resolve_entity(&tail[..semi]).map(|v| (semi, v)));
        match resolved {
            Some((semi, value)) => {
                out.push_str(&value);
                rest = &tail[semi + 1..];
            }
            None => {
                out.push('&');
                rest = tail;
            }
        }
    }
    out.push_str(rest);
    out
}

fn is_xml_space(c: char) -> bool {
    matches!(c, ' ' | '\t' | '\n' | '\r')
}

pub fn is_blank(s: &str) -> bool {
    s.chars().all(is_xml_space)
}

fn element_from(e: &BytesStart, raw: &str, offset: usize, self_closing: bool) -> Result<Element, XmlError> {
    let mut attrs = Vec::new();
    for attr in e.attributes() {
        let attr = attr.map_err(|err| XmlError::at(offset, format!("bad attribute: {err}")))?;
        attrs.push(Attr { key: attr.key.as_ref().to_string(), raw: attr.value.to_string() });
    }
    Ok(Element {
        name: e.name().as_ref().to_string(),
        attrs,
        start_raw: Some(raw.to_string()),
        end_raw: String::new(),
        self_closing,
    })
}

impl Document {
    /// Parse `src` (a leading BOM is kept and written back).
    pub fn parse(src: &str) -> Result<Document, XmlError> {
        let bom = src.starts_with('\u{feff}');
        let text = strip_bom(src);
        let mut doc = Document {
            nodes: vec![Node {
                kind: Kind::Document,
                raw: String::new(),
                parent: None,
                children: Vec::new(),
                span: (0, text.len()),
                inner: (0, text.len()),
            }],
            root: DOCUMENT,
            bom,
        };
        let mut reader = Reader::from_str(text);
        let config = reader.config_mut();
        config.trim_text(false);
        config.check_end_names = true;
        config.expand_empty_elements = false;
        let mut stack: Vec<NodeId> = vec![DOCUMENT];
        loop {
            let start = reader.buffer_position() as usize;
            let event = reader
                .read_event()
                .map_err(|e| XmlError::at(reader.error_position() as usize, e.to_string()))?;
            let end = reader.buffer_position() as usize;
            let raw = &text[start..end];
            let parent = *stack.last().unwrap_or(&DOCUMENT);
            match event {
                Event::Eof => break,
                Event::Start(e) => {
                    let el = element_from(&e, raw, start, false)?;
                    let id = doc.push(parent, Kind::Element(el), String::new(), (start, end));
                    doc.nodes[id].inner = (end, end);
                    stack.push(id);
                }
                Event::Empty(e) => {
                    let el = element_from(&e, raw, start, true)?;
                    let id = doc.push(parent, Kind::Element(el), String::new(), (start, end));
                    doc.nodes[id].inner = (end, end);
                }
                Event::End(_) => {
                    if stack.len() <= 1 {
                        return Err(XmlError::at(start, "unexpected end tag"));
                    }
                    let id = stack.pop().unwrap_or(DOCUMENT);
                    let node = &mut doc.nodes[id];
                    node.span.1 = end;
                    node.inner.1 = start;
                    if let Kind::Element(el) = &mut node.kind {
                        el.end_raw = raw.to_string();
                    }
                }
                Event::Text(_) | Event::GeneralRef(_) => {
                    let last = doc.nodes[parent].children.last().copied();
                    match last {
                        Some(prev)
                            if matches!(doc.nodes[prev].kind, Kind::Text) && doc.nodes[prev].span.1 == start =>
                        {
                            doc.nodes[prev].raw.push_str(raw);
                            doc.nodes[prev].span.1 = end;
                        }
                        _ => {
                            doc.push(parent, Kind::Text, raw.to_string(), (start, end));
                        }
                    }
                }
                Event::CData(_) => {
                    doc.push(parent, Kind::CData, raw.to_string(), (start, end));
                }
                Event::Comment(_) => {
                    doc.push(parent, Kind::Comment, raw.to_string(), (start, end));
                }
                Event::PI(_) => {
                    doc.push(parent, Kind::Pi, raw.to_string(), (start, end));
                }
                Event::Decl(_) => {
                    doc.push(parent, Kind::Decl, raw.to_string(), (start, end));
                }
                Event::DocType(_) => {
                    doc.push(parent, Kind::DocType, raw.to_string(), (start, end));
                }
            }
        }
        if let Some(&open) = stack.get(1) {
            return Err(XmlError::at(
                doc.nodes[open].span.0,
                format!("element <{}> is not closed", doc.name(open)),
            ));
        }
        let mut root = None;
        for &child in &doc.nodes[DOCUMENT].children {
            match &doc.nodes[child].kind {
                Kind::Element(_) if root.is_some() => {
                    return Err(XmlError::at(doc.nodes[child].span.0, "more than one root element"));
                }
                Kind::Element(_) => root = Some(child),
                Kind::Text if !is_blank(&doc.nodes[child].raw) => {
                    return Err(XmlError::at(doc.nodes[child].span.0, "text outside the root element"));
                }
                _ => {}
            }
        }
        doc.root = root.ok_or_else(|| XmlError::at(0, "no root element"))?;
        Ok(doc)
    }

    fn push(&mut self, parent: NodeId, kind: Kind, raw: String, span: (usize, usize)) -> NodeId {
        let id = self.nodes.len();
        self.nodes.push(Node { kind, raw, parent: Some(parent), children: Vec::new(), span, inner: span });
        self.nodes[parent].children.push(id);
        id
    }

    pub fn element(&self, id: NodeId) -> Option<&Element> {
        match &self.nodes[id].kind {
            Kind::Element(el) => Some(el),
            _ => None,
        }
    }

    pub fn is_element(&self, id: NodeId) -> bool {
        self.element(id).is_some()
    }

    /// Qualified name of an element, "" for other nodes.
    pub fn name(&self, id: NodeId) -> &str {
        self.element(id).map_or("", |el| el.name.as_str())
    }

    pub fn local(&self, id: NodeId) -> &str {
        local_name(self.name(id))
    }

    /// Unescaped attribute value.
    pub fn attr(&self, id: NodeId, key: &str) -> Option<String> {
        self.element(id)?.attrs.iter().find(|a| a.key == key).map(|a| unescape(&a.raw))
    }

    pub fn set_attr(&mut self, id: NodeId, key: &str, value: &str) {
        if let Kind::Element(el) = &mut self.nodes[id].kind {
            let raw = escape_attr(value);
            match el.attrs.iter_mut().find(|a| a.key == key) {
                Some(a) if a.raw == raw => return,
                Some(a) => a.raw = raw,
                None => el.attrs.push(Attr { key: key.to_string(), raw }),
            }
            el.start_raw = None;
        }
    }

    pub fn remove_attr(&mut self, id: NodeId, key: &str) {
        if let Kind::Element(el) = &mut self.nodes[id].kind {
            let before = el.attrs.len();
            el.attrs.retain(|a| a.key != key);
            if el.attrs.len() != before {
                el.start_raw = None;
            }
        }
    }

    pub fn element_children(&self, id: NodeId) -> Vec<NodeId> {
        self.nodes[id].children.iter().copied().filter(|&c| self.is_element(c)).collect()
    }

    pub fn child_by_local(&self, id: NodeId, local: &str) -> Option<NodeId> {
        self.nodes[id].children.iter().copied().find(|&c| self.local(c) == local)
    }

    /// All elements in document order.
    pub fn elements(&self) -> Vec<NodeId> {
        let mut out = Vec::new();
        let mut stack = vec![DOCUMENT];
        while let Some(id) = stack.pop() {
            if self.is_element(id) {
                out.push(id);
            }
            stack.extend(self.nodes[id].children.iter().rev());
        }
        out
    }

    pub fn find_by_id(&self, value: &str) -> Option<NodeId> {
        self.elements().into_iter().find(|&e| self.attr(e, "id").as_deref() == Some(value))
    }

    /// Text of a text or CDATA node, unescaped.
    pub fn text_of(&self, id: NodeId) -> String {
        let node = &self.nodes[id];
        match node.kind {
            Kind::Text => unescape(&node.raw),
            Kind::CData => node
                .raw
                .strip_prefix("<![CDATA[")
                .and_then(|s| s.strip_suffix("]]>"))
                .unwrap_or("")
                .to_string(),
            _ => String::new(),
        }
    }

    pub fn is_text(&self, id: NodeId) -> bool {
        matches!(self.nodes[id].kind, Kind::Text | Kind::CData)
    }

    /// Concatenated text of a subtree.
    pub fn text_content(&self, id: NodeId) -> String {
        let mut out = String::new();
        let mut stack = vec![id];
        while let Some(n) = stack.pop() {
            if self.is_text(n) {
                out.push_str(&self.text_of(n));
            }
            stack.extend(self.nodes[n].children.iter().rev());
        }
        out
    }

    pub fn is_ancestor(&self, ancestor: NodeId, mut id: NodeId) -> bool {
        while let Some(p) = self.nodes[id].parent {
            if p == ancestor {
                return true;
            }
            id = p;
        }
        false
    }

    fn new_node(&mut self, kind: Kind, raw: String) -> NodeId {
        let id = self.nodes.len();
        self.nodes.push(Node { kind, raw, parent: None, children: Vec::new(), span: (0, 0), inner: (0, 0) });
        id
    }

    /// New detached element; attribute values are given unescaped.
    pub fn new_element(&mut self, name: &str, attrs: &[(&str, &str)]) -> NodeId {
        let el = Element {
            name: name.to_string(),
            attrs: attrs.iter().map(|(k, v)| Attr { key: (*k).to_string(), raw: escape_attr(v) }).collect(),
            start_raw: None,
            end_raw: String::new(),
            self_closing: true,
        };
        self.new_node(Kind::Element(el), String::new())
    }

    /// New detached text node holding `text` (escaped on output).
    pub fn new_text(&mut self, text: &str) -> NodeId {
        self.new_node(Kind::Text, escape_text(text))
    }

    pub fn new_raw(&mut self, markup: &str) -> NodeId {
        self.new_node(Kind::Raw, markup.to_string())
    }

    pub fn insert(&mut self, parent: NodeId, index: usize, node: NodeId) {
        let index = index.min(self.nodes[parent].children.len());
        self.nodes[parent].children.insert(index, node);
        self.nodes[node].parent = Some(parent);
    }

    pub fn append(&mut self, parent: NodeId, node: NodeId) {
        let len = self.nodes[parent].children.len();
        self.insert(parent, len, node);
    }

    pub fn index_in_parent(&self, id: NodeId) -> Option<(NodeId, usize)> {
        let parent = self.nodes[id].parent?;
        let pos = self.nodes[parent].children.iter().position(|&c| c == id)?;
        Some((parent, pos))
    }

    pub fn detach(&mut self, id: NodeId) {
        if let Some((parent, pos)) = self.index_in_parent(id) {
            self.nodes[parent].children.remove(pos);
            self.nodes[id].parent = None;
        }
    }

    /// Whitespace text node directly before `id`, if any.
    fn indent_before(&self, id: NodeId) -> Option<NodeId> {
        let (parent, pos) = self.index_in_parent(id)?;
        let prev = *self.nodes[parent].children.get(pos.checked_sub(1)?)?;
        (matches!(self.nodes[prev].kind, Kind::Text) && is_blank(&self.nodes[prev].raw)).then_some(prev)
    }

    /// Remove an element together with the indentation in front of it.
    pub fn remove_with_indent(&mut self, id: NodeId) {
        if let Some(ws) = self.indent_before(id) {
            self.detach(ws);
        }
        self.detach(id);
    }

    /// Insert `node` before `sibling`, repeating the sibling's indentation.
    pub fn insert_before_indented(&mut self, sibling: NodeId, node: NodeId) {
        let Some((parent, pos)) = self.index_in_parent(sibling) else { return };
        self.insert(parent, pos, node);
        if let Some(indent) = self.indent_before(node).map(|ws| self.nodes[ws].raw.clone()) {
            let ws = self.new_node(Kind::Text, indent);
            self.insert(parent, pos + 1, ws);
        }
    }

    /// Insert `node` after `sibling`, repeating the sibling's indentation.
    pub fn insert_after_indented(&mut self, sibling: NodeId, node: NodeId) {
        let Some((parent, pos)) = self.index_in_parent(sibling) else { return };
        let indent = self.indent_before(sibling).map(|ws| self.nodes[ws].raw.clone());
        let mut at = pos + 1;
        if let Some(indent) = indent {
            let ws = self.new_node(Kind::Text, indent);
            self.insert(parent, at, ws);
            at += 1;
        }
        self.insert(parent, at, node);
    }

    /// Append `node` as the last element child of `parent`, indented like
    /// the existing element children.
    pub fn append_indented(&mut self, parent: NodeId, node: NodeId) {
        match self.element_children(parent).last() {
            Some(&last) => self.insert_after_indented(last, node),
            None => self.append(parent, node),
        }
    }

    /// Replace the children of `id` with one text node.
    pub fn set_text(&mut self, id: NodeId, text: &str) {
        for child in std::mem::take(&mut self.nodes[id].children) {
            self.nodes[child].parent = None;
        }
        let t = self.new_text(text);
        self.append(id, t);
    }

    pub fn serialize(&self) -> String {
        self.serialize_with(&HashMap::new())
    }

    /// Serialise, wrapping each text node in `wrap` with the given open tag
    /// and `</span>`.
    pub fn serialize_with(&self, wrap: &HashMap<NodeId, String>) -> String {
        let mut out = String::new();
        if self.bom {
            out.push('\u{feff}');
        }
        for &child in &self.nodes[DOCUMENT].children {
            self.write(child, wrap, &mut out);
        }
        out
    }

    /// Serialise the children of `id` only.
    pub fn serialize_children(&self, id: NodeId) -> String {
        let mut out = String::new();
        for &child in &self.nodes[id].children {
            self.write(child, &HashMap::new(), &mut out);
        }
        out
    }

    pub fn start_tag(el: &Element, self_closing: bool) -> String {
        let mut tag = format!("<{}", el.name);
        for a in &el.attrs {
            tag.push_str(&format!(" {}=\"{}\"", a.key, a.raw.replace('"', "&quot;")));
        }
        tag.push_str(if self_closing { "/>" } else { ">" });
        tag
    }

    fn write(&self, id: NodeId, wrap: &HashMap<NodeId, String>, out: &mut String) {
        let node = &self.nodes[id];
        match &node.kind {
            Kind::Document => {
                for &child in &node.children {
                    self.write(child, wrap, out);
                }
            }
            Kind::Element(el) => {
                let empty = node.children.is_empty();
                if el.self_closing && empty {
                    match &el.start_raw {
                        Some(raw) => out.push_str(raw),
                        None => out.push_str(&Self::start_tag(el, true)),
                    }
                    return;
                }
                match &el.start_raw {
                    Some(raw) if !el.self_closing => out.push_str(raw),
                    _ => out.push_str(&Self::start_tag(el, false)),
                }
                for &child in &node.children {
                    self.write(child, wrap, out);
                }
                if el.self_closing {
                    out.push_str(&format!("</{}>", el.name));
                } else {
                    out.push_str(&el.end_raw);
                }
            }
            _ => match wrap.get(&id) {
                Some(open) => {
                    out.push_str(open);
                    out.push_str(&node.raw);
                    out.push_str("</span>");
                }
                None => out.push_str(&node.raw),
            },
        }
    }
}

/// Well-formedness findings beyond what the parser rejects: undefined
/// entity references. Named HTML entities are accepted only when the
/// document declares an external DTD that defines them.
pub fn check_entities(doc: &Document) -> Vec<XmlError> {
    let external_dtd = doc.nodes[DOCUMENT].children.iter().any(|&c| {
        matches!(doc.nodes[c].kind, Kind::DocType)
            && (doc.nodes[c].raw.contains("PUBLIC") || doc.nodes[c].raw.contains("SYSTEM"))
    });
    let mut errors = Vec::new();
    let mut check = |raw: &str, base: usize| {
        let mut from = 0;
        while let Some(rel) = raw[from..].find('&') {
            let at = from + rel;
            let tail = &raw[at + 1..];
            let name = tail.find(';').map(|semi| &tail[..semi]);
            let ok = match name {
                Some(n) if n.starts_with('#') => resolve_entity(n).is_some(),
                Some(n) => resolve_xml_entity(n).is_some() || (external_dtd && resolve_html5_entity(n).is_some()),
                None => false,
            };
            if !ok {
                let shown = name.map_or_else(|| "&".to_string(), |n| format!("&{n};"));
                errors.push(XmlError::at(base + at, format!("undefined entity reference {shown}")));
            }
            from = at + 1;
        }
    };
    for (id, node) in doc.nodes.iter().enumerate() {
        match &node.kind {
            Kind::Text => check(&node.raw, node.span.0),
            Kind::Element(el) if node.parent.is_some() || id == doc.root => {
                if let Some(raw) = &el.start_raw {
                    check(raw, node.span.0);
                }
            }
            _ => {}
        }
    }
    errors
}

#[cfg(test)]
mod tests {
    use super::*;

    const XHTML: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\">\n<head><title>t</title></head>\n<body>\n<p id='a' class=\"x\">한글 &amp; text<br/>tail</p>\n<!-- note -->\n<p><![CDATA[raw <b>]]></p>\n</body>\n</html>\n";

    #[test]
    fn round_trip_is_byte_identical() {
        let doc = Document::parse(XHTML).unwrap();
        assert_eq!(doc.serialize(), XHTML);
        let with_bom = format!("\u{feff}{XHTML}");
        assert_eq!(Document::parse(&with_bom).unwrap().serialize(), with_bom);
    }

    #[test]
    fn attributes_and_text_are_unescaped() {
        let doc = Document::parse(XHTML).unwrap();
        let p = doc.find_by_id("a").unwrap();
        assert_eq!(doc.attr(p, "class").as_deref(), Some("x"));
        assert_eq!(doc.text_content(p), "한글 & texttail");
        assert_eq!(doc.local(doc.root), "html");
    }

    #[test]
    fn attribute_edit_rebuilds_only_that_tag() {
        let mut doc = Document::parse(XHTML).unwrap();
        let p = doc.find_by_id("a").unwrap();
        doc.set_attr(p, "class", "y\"z");
        let out = doc.serialize();
        assert!(out.contains("<p id=\"a\" class=\"y&quot;z\">한글 &amp; text<br/>tail</p>"));
        assert!(out.contains("<head><title>t</title></head>"));
    }

    #[test]
    fn spans_cover_source() {
        let doc = Document::parse(XHTML).unwrap();
        let p = doc.find_by_id("a").unwrap();
        let (s, e) = doc.nodes[p].span;
        assert!(XHTML[s..e].starts_with("<p id='a'"));
        assert!(XHTML[s..e].ends_with("</p>"));
        let (is, ie) = doc.nodes[p].inner;
        assert_eq!(&XHTML[is..ie], "한글 &amp; text<br/>tail");
    }

    #[test]
    fn malformed_documents_are_rejected_with_positions() {
        let err = Document::parse("<a>\n<b></a>").unwrap_err();
        assert_eq!(line_col("<a>\n<b></a>", err.offset).0, 2);
        let err = Document::parse("<a><b></b>").unwrap_err();
        assert!(err.message.contains("not closed"), "{err:?}");
        assert!(Document::parse("<a/><b/>").unwrap_err().message.contains("more than one root"));
        assert!(Document::parse("").unwrap_err().message.contains("no root"));
    }

    #[test]
    fn indentation_is_repeated_on_insert_and_removed_on_delete() {
        let src = "<m>\n  <i id=\"1\"/>\n  <i id=\"2\"/>\n</m>";
        let mut doc = Document::parse(src).unwrap();
        let second = doc.find_by_id("2").unwrap();
        let new = doc.new_element("i", &[("id", "3")]);
        doc.insert_after_indented(second, new);
        assert_eq!(doc.serialize(), "<m>\n  <i id=\"1\"/>\n  <i id=\"2\"/>\n  <i id=\"3\"/>\n</m>");
        let first = doc.find_by_id("1").unwrap();
        doc.remove_with_indent(first);
        assert_eq!(doc.serialize(), "<m>\n  <i id=\"2\"/>\n  <i id=\"3\"/>\n</m>");
    }

    #[test]
    fn self_closing_element_gains_children() {
        let mut doc = Document::parse("<r><t/></r>").unwrap();
        let t = doc.child_by_local(doc.root, "t").unwrap();
        doc.set_text(t, "a<b");
        assert_eq!(doc.serialize(), "<r><t>a&lt;b</t></r>");
    }

    #[test]
    fn entity_check_respects_doctype() {
        let html5 = "<!DOCTYPE html><html><body>a&nbsp;b &amp; &#xAC00;</body></html>";
        let doc = Document::parse(html5).unwrap();
        let errs = check_entities(&doc);
        assert_eq!(errs.len(), 1);
        assert!(errs[0].message.contains("&nbsp;"));
        let xhtml11 = "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.1//EN\" \"x.dtd\"><html><body>a&nbsp;b</body></html>";
        let doc = Document::parse(xhtml11).unwrap();
        assert!(check_entities(&doc).is_empty());
        assert_eq!(unescape("a&nbsp;&#44032;&bogus;"), "a\u{a0}가&bogus;");
    }
}
