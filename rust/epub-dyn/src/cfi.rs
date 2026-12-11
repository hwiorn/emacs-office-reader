//! EPUB Canonical Fragment Identifiers.
//!
//! Own implementation over [`crate::xml::Document`]: parse, spine step
//! through the package document, element / text-chunk walk with `[id]`
//! assertions (an assertion that disagrees with the index wins when the id
//! exists), and documents with any prolog (`<!DOCTYPE html>`, comments).
//!
//! Indexing follows the spec: element children get even steps (2, 4, …),
//! the character data between them odd steps (1, 3, …); comments and
//! processing instructions inside a chunk are skipped. CFI offsets count
//! UTF-16 code units (as reading systems do); the API to Lisp counts
//! characters.
//!
//! Text pieces: every non-blank text or CDATA node under `<body>`, outside
//! `script`, `style`, `svg` and `math`, in document order. The chapter
//! offset of a position is the number of characters of earlier pieces plus
//! the offset inside its piece; `chapter-annotated` exposes the same pieces.

use crate::xml::{Document, Kind, NodeId, is_blank};

#[derive(Clone, Debug, PartialEq)]
pub struct Step {
    pub index: usize,
    pub id: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Cfi {
    pub package: Vec<Step>,
    pub document: Vec<Step>,
    /// Character offset in UTF-16 code units.
    pub offset: Option<usize>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Target {
    Element(NodeId),
    /// Odd step `index` among the children of `parent`.
    Chunk { parent: NodeId, index: usize },
}

#[derive(Clone, Debug)]
pub struct Piece {
    pub node: NodeId,
    /// In-document CFI path of the chunk ("/4/2[ch2]/3").
    pub path: String,
    pub parent: NodeId,
    pub chunk: usize,
    /// Characters of the chunk before this node.
    pub chunk_offset: usize,
    pub text: String,
    /// Characters of earlier pieces in the chapter.
    pub start: usize,
    order: usize,
}

const SKIP: [&str; 4] = ["script", "style", "svg", "math"];
const SPECIAL: [char; 8] = ['^', '[', ']', '(', ')', ',', ';', '='];

fn escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        if SPECIAL.contains(&c) {
            out.push('^');
        }
        out.push(c);
    }
    out
}

/// Split on `sep` outside brackets and escapes.
fn split_top(s: &str, sep: char) -> Vec<&str> {
    let mut parts = Vec::new();
    let (mut depth, mut escaped, mut from) = (0usize, false, 0usize);
    for (i, c) in s.char_indices() {
        if escaped {
            escaped = false;
            continue;
        }
        match c {
            '^' => escaped = true,
            '[' => depth += 1,
            ']' => depth = depth.saturating_sub(1),
            c if c == sep && depth == 0 => {
                parts.push(&s[from..i]);
                from = i + c.len_utf8();
            }
            _ => {}
        }
    }
    parts.push(&s[from..]);
    parts
}

/// Read a bracketed assertion starting at `chars[*i] == '['`.
fn read_assertion(chars: &[char], i: &mut usize) -> Result<String, String> {
    *i += 1;
    let mut out = String::new();
    while *i < chars.len() {
        match chars[*i] {
            '^' if *i + 1 < chars.len() => {
                out.push(chars[*i + 1]);
                *i += 2;
            }
            ']' => {
                *i += 1;
                return Ok(out);
            }
            c => {
                out.push(c);
                *i += 1;
            }
        }
    }
    Err("unterminated [ in CFI".into())
}

fn read_number(chars: &[char], i: &mut usize) -> Result<usize, String> {
    let start = *i;
    while *i < chars.len() && chars[*i].is_ascii_digit() {
        *i += 1;
    }
    chars[start..*i]
        .iter()
        .collect::<String>()
        .parse()
        .map_err(|_| format!("expected a number at position {start} of the CFI path"))
}

/// Parse a run of steps with an optional trailing offset.
fn parse_steps(s: &str) -> Result<(Vec<Step>, Option<usize>), String> {
    let chars: Vec<char> = s.chars().collect();
    let (mut steps, mut offset, mut i) = (Vec::new(), None, 0);
    while i < chars.len() {
        match chars[i] {
            '/' => {
                i += 1;
                let index = read_number(&chars, &mut i)?;
                let mut id = None;
                if chars.get(i) == Some(&'[') {
                    let assertion = read_assertion(&chars, &mut i)?;
                    let value = assertion.split(';').next().unwrap_or("").to_string();
                    id = (!value.is_empty()).then_some(value);
                }
                steps.push(Step { index, id });
            }
            ':' => {
                i += 1;
                offset = Some(read_number(&chars, &mut i)?);
                if chars.get(i) == Some(&'[') {
                    read_assertion(&chars, &mut i)?;
                }
            }
            // Temporal and spatial offsets carry no text position.
            '~' | '@' => break,
            c => return Err(format!("unexpected '{c}' in CFI")),
        }
    }
    Ok((steps, offset))
}

impl Cfi {
    /// Parse `epubcfi(...)`; a range resolves to its start.
    pub fn parse(cfi: &str) -> Result<Cfi, String> {
        let inner = cfi
            .trim()
            .strip_prefix("epubcfi(")
            .and_then(|s| s.strip_suffix(')'))
            .ok_or_else(|| format!("not an epubcfi(...) string: {cfi}"))?;
        let parts = split_top(inner, ',');
        let path = match parts.as_slice() {
            [p] => p.to_string(),
            [parent, start, _end] => format!("{parent}{start}"),
            _ => return Err(format!("malformed CFI range: {cfi}")),
        };
        let halves = split_top(&path, '!');
        let (package, document, offset) = match halves.as_slice() {
            [pkg] => {
                let (steps, offset) = parse_steps(pkg)?;
                (steps, Vec::new(), offset)
            }
            [pkg, doc] => {
                let (pkg_steps, _) = parse_steps(pkg)?;
                let (doc_steps, offset) = parse_steps(doc)?;
                (pkg_steps, doc_steps, offset)
            }
            _ => return Err(format!("nested indirection is not supported: {cfi}")),
        };
        if package.len() < 2 {
            return Err(format!("CFI lacks a spine step: {cfi}"));
        }
        Ok(Cfi { package, document, offset })
    }
}

/// Parse an in-document path ("/4/2[ch2]/1") as produced in [`Piece::path`].
pub fn parse_path(path: &str) -> Result<Vec<Step>, String> {
    let (steps, offset) = parse_steps(path)?;
    if offset.is_some() {
        return Err("a node path carries no offset".into());
    }
    if steps.is_empty() {
        return Err(format!("empty CFI node path: {path:?}"));
    }
    Ok(steps)
}

/// Walk `steps` from element `start`.
pub fn walk(doc: &Document, start: NodeId, steps: &[Step]) -> Result<Target, String> {
    let mut cur = start;
    for (k, step) in steps.iter().enumerate() {
        let last = k + 1 == steps.len();
        let elems = doc.element_children(cur);
        if step.index % 2 == 1 {
            if !last {
                return Err(format!("CFI step /{} names character data but is not the last step", step.index));
            }
            return Ok(Target::Chunk { parent: cur, index: step.index.min(2 * elems.len() + 1) });
        }
        let pos = step.index / 2;
        let mut next = (pos >= 1).then(|| elems.get(pos - 1).copied()).flatten();
        if let Some(id) = &step.id {
            let agrees = next.is_some_and(|n| doc.attr(n, "id").as_deref() == Some(id.as_str()));
            if !agrees && let Some(found) = doc.find_by_id(id) {
                next = Some(found);
            }
        }
        match next {
            Some(n) => cur = n,
            None if last => {
                let index = if pos == 0 { 1 } else { 2 * elems.len() + 1 };
                return Ok(Target::Chunk { parent: cur, index });
            }
            None => return Err(format!("CFI step /{} is out of range", step.index)),
        }
    }
    Ok(Target::Element(cur))
}

/// Text and CDATA nodes forming chunk `index` of `parent`.
pub fn chunk_nodes(doc: &Document, parent: NodeId, index: usize) -> Vec<NodeId> {
    let mut elems = 0;
    let mut out = Vec::new();
    for &child in &doc.nodes[parent].children {
        if doc.is_element(child) {
            elems += 1;
        } else if doc.is_text(child) && 2 * elems + 1 == index {
            out.push(child);
        }
    }
    out
}

pub fn chunk_text(doc: &Document, parent: NodeId, index: usize) -> String {
    chunk_nodes(doc, parent, index).into_iter().map(|n| doc.text_of(n)).collect()
}

/// Step of element `id` among its parent's children, with id assertion.
fn element_step(doc: &Document, id: NodeId) -> Option<String> {
    let parent = doc.nodes[id].parent?;
    let pos = doc.element_children(parent).iter().position(|&c| c == id)?;
    let assertion = doc.attr(id, "id").map_or_else(String::new, |v| format!("[{}]", escape(&v)));
    Some(format!("/{}{}", 2 * (pos + 1), assertion))
}

/// Path of element `id` relative to element `top` (exclusive).
pub fn element_path(doc: &Document, top: NodeId, id: NodeId) -> Result<String, String> {
    let mut steps = Vec::new();
    let mut cur = id;
    while cur != top {
        steps.push(element_step(doc, cur).ok_or("node is not below the CFI start element")?);
        cur = doc.nodes[cur].parent.ok_or("node is not below the CFI start element")?;
    }
    steps.reverse();
    Ok(steps.concat())
}

pub fn target_path(doc: &Document, top: NodeId, target: Target) -> Result<String, String> {
    match target {
        Target::Element(id) => element_path(doc, top, id),
        Target::Chunk { parent, index } => Ok(format!("{}/{index}", element_path(doc, top, parent)?)),
    }
}

pub fn utf16_to_chars(text: &str, units: usize) -> usize {
    let mut seen = 0;
    for (i, c) in text.chars().enumerate() {
        if seen >= units {
            return i;
        }
        seen += c.len_utf16();
    }
    text.chars().count()
}

pub fn chars_to_utf16(text: &str, chars: usize) -> usize {
    text.chars().take(chars).map(char::len_utf16).sum()
}

pub fn body(doc: &Document) -> Option<NodeId> {
    doc.element_children(doc.root).into_iter().find(|&c| doc.local(c) == "body")
}

/// Pre-order rank of every node (detached nodes rank `usize::MAX`) and the
/// rank just past each node's subtree.
fn ranks(doc: &Document) -> (Vec<usize>, Vec<usize>) {
    let mut order = vec![usize::MAX; doc.nodes.len()];
    let mut end = vec![usize::MAX; doc.nodes.len()];
    fn visit(doc: &Document, id: NodeId, next: &mut usize, order: &mut [usize], end: &mut [usize]) {
        order[id] = *next;
        *next += 1;
        for &c in &doc.nodes[id].children {
            visit(doc, c, next, order, end);
        }
        end[id] = *next;
    }
    let mut next = 0;
    visit(doc, crate::xml::DOCUMENT, &mut next, &mut order, &mut end);
    (order, end)
}

/// Text pieces of a chapter in document order (see module docs).
pub fn pieces(doc: &Document) -> Vec<Piece> {
    let (order, _) = ranks(doc);
    let mut out = Vec::new();
    let Some(body) = body(doc) else { return out };
    let Ok(body_path) = element_path(doc, doc.root, body) else { return out };
    fn visit(doc: &Document, el: NodeId, path: &str, order: &[usize], out: &mut Vec<Piece>) {
        let (mut elems, mut chunk_offset) = (0usize, 0usize);
        for &child in &doc.nodes[el].children {
            match doc.nodes[child].kind {
                Kind::Element(_) => {
                    elems += 1;
                    chunk_offset = 0;
                    if SKIP.contains(&doc.local(child)) {
                        continue;
                    }
                    let assertion = doc.attr(child, "id").map_or_else(String::new, |v| format!("[{}]", escape(&v)));
                    let child_path = format!("{path}/{}{assertion}", 2 * elems);
                    visit(doc, child, &child_path, order, out);
                }
                Kind::Text | Kind::CData => {
                    let text = doc.text_of(child);
                    let len = text.chars().count();
                    if !is_blank(&text) {
                        let chunk = 2 * elems + 1;
                        out.push(Piece {
                            node: child,
                            path: format!("{path}/{chunk}"),
                            parent: el,
                            chunk,
                            chunk_offset,
                            text,
                            start: 0,
                            order: order[child],
                        });
                    }
                    chunk_offset += len;
                }
                _ => {}
            }
        }
    }
    visit(doc, body, &body_path, &order, &mut out);
    let mut start = 0;
    for p in &mut out {
        p.start = start;
        start += p.text.chars().count();
    }
    out
}

/// Chapter character offset of `target` + `offset` (UTF-16 units).
pub fn chapter_offset(doc: &Document, target: Target, offset: Option<usize>) -> usize {
    let (order, end) = ranks(doc);
    let pieces = pieces(doc);
    let total = pieces.last().map_or(0, |p| p.start + p.text.chars().count());
    let first_from = |rank: usize| pieces.iter().find(|p| p.order >= rank).map_or(total, |p| p.start);
    match target {
        Target::Element(id) => first_from(order[id]),
        Target::Chunk { parent, index } => {
            let text = chunk_text(doc, parent, index);
            let c = utf16_to_chars(&text, offset.unwrap_or(0));
            let in_chunk: Vec<&Piece> = pieces.iter().filter(|p| p.parent == parent && p.chunk == index).collect();
            if let Some(p) = in_chunk
                .iter()
                .find(|p| c >= p.chunk_offset && c <= p.chunk_offset + p.text.chars().count())
            {
                return p.start + (c - p.chunk_offset);
            }
            if let Some(p) = in_chunk.iter().find(|p| p.chunk_offset >= c) {
                return p.start;
            }
            let nodes = chunk_nodes(doc, parent, index);
            let rank = match nodes.last() {
                Some(&last) => order[last] + 1,
                None => {
                    let elems = doc.element_children(parent);
                    elems.get(index / 2).map_or(end[parent], |&e| order[e])
                }
            };
            first_from(rank)
        }
    }
}

/// Package-document steps for spine item `spine_index`.
pub fn spine_steps(opf: &Document, spine_index: usize) -> Result<String, String> {
    let spine = opf.child_by_local(opf.root, "spine").ok_or("package document has no <spine>")?;
    let itemref = opf
        .element_children(spine)
        .into_iter()
        .filter(|&c| opf.local(c) == "itemref")
        .nth(spine_index)
        .ok_or_else(|| format!("spine index {spine_index} is out of range"))?;
    element_path(opf, opf.root, itemref)
}

/// Spine index named by the package steps of `cfi`.
pub fn spine_index(opf: &Document, cfi: &Cfi) -> Result<usize, String> {
    let spine = opf.child_by_local(opf.root, "spine").ok_or("package document has no <spine>")?;
    let itemrefs: Vec<NodeId> =
        opf.element_children(spine).into_iter().filter(|&c| opf.local(c) == "itemref").collect();
    let target = walk(opf, opf.root, &cfi.package[..2]);
    let by_id = |id: &str| {
        itemrefs
            .iter()
            .position(|&r| opf.attr(r, "id").as_deref() == Some(id))
            .or_else(|| itemrefs.iter().position(|&r| opf.attr(r, "idref").as_deref() == Some(id)))
    };
    let assertion = cfi.package[1].id.as_deref();
    match target {
        Ok(Target::Element(el)) if itemrefs.contains(&el) => {
            let pos = itemrefs.iter().position(|&r| r == el).unwrap_or(0);
            match assertion {
                Some(id) if opf.attr(el, "id").as_deref() != Some(id) => Ok(by_id(id).unwrap_or(pos)),
                _ => Ok(pos),
            }
        }
        _ => assertion
            .and_then(by_id)
            .ok_or_else(|| "CFI spine step does not name a spine item".to_string()),
    }
}

/// Build `epubcfi(...)` for spine item `spine_index` and a node path in
/// `doc` with a character offset.
pub fn make(opf: &Document, spine_index: usize, doc: &Document, path: &str, char_offset: usize) -> Result<String, String> {
    let package = spine_steps(opf, spine_index)?;
    let target = walk(doc, doc.root, &parse_path(path)?)?;
    let canonical = target_path(doc, doc.root, target)?;
    let offset = match target {
        Target::Chunk { parent, index } => {
            let text = chunk_text(doc, parent, index);
            let len = text.chars().count();
            if char_offset > len {
                return Err(format!("offset {char_offset} is past the end of the text ({len} characters)"));
            }
            format!(":{}", chars_to_utf16(&text, char_offset))
        }
        Target::Element(_) if char_offset == 0 => String::new(),
        Target::Element(_) => return Err("a character offset needs a text node path (odd last step)".into()),
    };
    Ok(format!("epubcfi({package}!{canonical}{offset})"))
}

#[cfg(test)]
mod tests {
    use super::*;

    const OPF: &str = r#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata/><manifest/><spine><itemref idref="a"/><itemref id="r2" idref="b"/><itemref idref="c"/></spine></package>"#;

    const CH: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\">\n<head><title>t</title><style>p{}</style></head>\n<body>\n<section id=\"ch2\">\n<h1>제2장 한국어</h1>\n<p>안녕하세요. <b>굵게</b> 끝<!-- c -->이어짐 😀 다음</p>\n</section>\n</body>\n</html>\n";

    #[test]
    fn parses_steps_assertions_ranges_and_escapes() {
        let c = Cfi::parse("epubcfi(/6/4[chap^[1^]]!/4[body01]/10[para05]/3:10[yyy])").unwrap();
        assert_eq!(c.package, vec![Step { index: 6, id: None }, Step { index: 4, id: Some("chap[1]".into()) }]);
        assert_eq!(c.document.len(), 3);
        assert_eq!(c.offset, Some(10));
        let r = Cfi::parse("epubcfi(/6/4!/4/10,/2/1:1,/3:4)").unwrap();
        assert_eq!(r.document.iter().map(|s| s.index).collect::<Vec<_>>(), [4, 10, 2, 1]);
        assert_eq!(r.offset, Some(1));
        let s = Cfi::parse("epubcfi(/6/4[x;s=b]!/4/2:3[;s=a])").unwrap();
        assert_eq!(s.package[1].id.as_deref(), Some("x"));
        assert!(Cfi::parse("/6/4!/4").is_err());
        assert!(Cfi::parse("epubcfi(/6/4!/4/a)").is_err());
        assert!(Cfi::parse("epubcfi(/6)").is_err());
    }

    #[test]
    fn spine_steps_and_assertions() {
        let opf = Document::parse(OPF).unwrap();
        assert_eq!(spine_steps(&opf, 1).unwrap(), "/6/4[r2]");
        assert_eq!(spine_index(&opf, &Cfi::parse("epubcfi(/6/6!/4)").unwrap()).unwrap(), 2);
        // The id assertion wins over a stale index.
        assert_eq!(spine_index(&opf, &Cfi::parse("epubcfi(/6/2[r2]!/4)").unwrap()).unwrap(), 1);
        assert!(spine_index(&opf, &Cfi::parse("epubcfi(/6/20!/4)").unwrap()).is_err());
    }

    #[test]
    fn pieces_follow_cfi_indexing_with_doctype() {
        let doc = Document::parse(CH).unwrap();
        let ps = pieces(&doc);
        let got: Vec<(&str, usize, &str)> = ps.iter().map(|p| (p.path.as_str(), p.chunk_offset, p.text.as_str())).collect();
        assert_eq!(
            got,
            [
                ("/4/2[ch2]/2/1", 0, "제2장 한국어"),
                ("/4/2[ch2]/4/1", 0, "안녕하세요. "),
                ("/4/2[ch2]/4/2/1", 0, "굵게"),
                ("/4/2[ch2]/4/3", 0, " 끝"),
                ("/4/2[ch2]/4/3", 2, "이어짐 😀 다음"),
            ]
        );
        assert_eq!(ps[1].start, 7);
    }

    #[test]
    fn korean_round_trip_through_cfi_strings() {
        let opf = Document::parse(OPF).unwrap();
        let doc = Document::parse(CH).unwrap();
        let ps = pieces(&doc);
        for p in &ps {
            for local in 0..=p.text.chars().count() {
                let cfi = make(&opf, 1, &doc, &p.path, p.chunk_offset + local).unwrap();
                let parsed = Cfi::parse(&cfi).unwrap();
                assert_eq!(spine_index(&opf, &parsed).unwrap(), 1);
                let target = walk(&doc, doc.root, &parsed.document).unwrap();
                assert_eq!(chapter_offset(&doc, target, parsed.offset), p.start + local, "{cfi}");
            }
        }
        let emoji = make(&opf, 1, &doc, "/4/2[ch2]/4/3", 2 + 6).unwrap();
        assert_eq!(emoji, "epubcfi(/6/4[r2]!/4/2[ch2]/4/3:9)");
    }

    #[test]
    fn stale_indices_are_corrected_by_id_and_elements_resolve_to_next_text() {
        let doc = Document::parse(CH).unwrap();
        let t = walk(&doc, doc.root, &parse_path("/4/8[ch2]/2/1").unwrap()).unwrap();
        assert_eq!(chapter_offset(&doc, t, Some(2)), 2);
        let p = walk(&doc, doc.root, &parse_path("/4/2[ch2]/4").unwrap()).unwrap();
        assert_eq!(chapter_offset(&doc, p, None), 7);
        let blank = walk(&doc, doc.root, &parse_path("/4/2[ch2]/1").unwrap()).unwrap();
        assert_eq!(chapter_offset(&doc, blank, Some(0)), 0);
        assert!(walk(&doc, doc.root, &parse_path("/4/40/2").unwrap()).is_err());
    }
}
