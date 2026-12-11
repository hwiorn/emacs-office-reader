//! Splitting and merging chapter XHTML at the source level.
//!
//! Splitting cuts the body at a byte offset of the source: everything
//! before goes to the first file, everything after to the second; elements
//! open across the cut appear in both halves (the second copy loses its
//! `id`). Markup outside the body (prolog, `<head>`) is copied to both.

use crate::cfi::body;
use crate::xml::{Document, Kind, NodeId, is_blank};
use std::collections::HashSet;

fn split_children(doc: &Document, src: &str, el: NodeId, off: usize, left: &mut String, right: &mut String) {
    for &child in &doc.nodes[el].children {
        let node = &doc.nodes[child];
        let (s, e) = node.span;
        let whole = &src[s..e];
        if e <= off {
            left.push_str(whole);
            continue;
        }
        if s >= off {
            right.push_str(whole);
            continue;
        }
        match &node.kind {
            Kind::Element(element) => {
                let (is, ie) = node.inner;
                if off <= is {
                    right.push_str(whole);
                } else if off >= ie {
                    left.push_str(whole);
                } else {
                    left.push_str(&src[s..is]);
                    if element.attrs.iter().any(|a| a.key == "id") {
                        let mut copy = element.clone();
                        copy.attrs.retain(|a| a.key != "id");
                        right.push_str(&Document::start_tag(&copy, false));
                    } else {
                        right.push_str(&src[s..is]);
                    }
                    split_children(doc, src, child, off, left, right);
                    left.push_str(&src[ie..e]);
                    right.push_str(&src[ie..e]);
                }
            }
            Kind::Text => {
                let mut cut = off - s;
                if let Some(amp) = whole[..cut].rfind('&')
                    && whole[amp..].find(';').is_some_and(|semi| amp + semi >= cut)
                {
                    cut = amp;
                }
                left.push_str(&whole[..cut]);
                right.push_str(&whole[cut..]);
            }
            _ => right.push_str(whole),
        }
    }
}

/// True when body content has an element or non-blank text.
fn has_content(fragment: &str) -> Result<bool, String> {
    let doc = Document::parse(&format!("<x>{fragment}</x>")).map_err(|e| e.message)?;
    Ok(doc.nodes[doc.root].children.iter().any(|&c| {
        doc.is_element(c) || (doc.is_text(c) && !is_blank(&doc.text_of(c)))
    }))
}

/// Split chapter source `src` at byte `off` into two documents.
pub fn split(src: &str, off: usize) -> Result<(String, String), String> {
    let doc = Document::parse(src).map_err(|e| format!("chapter is not well-formed: {}", e.describe(src)))?;
    let body = body(&doc).ok_or("chapter has no <body>")?;
    let (bs, be) = doc.nodes[body].inner;
    if off < bs || off > be {
        return Err(format!("split point {off} is outside <body> (bytes {bs}..{be})"));
    }
    if !src.is_char_boundary(off) {
        return Err(format!("split point {off} is inside a character"));
    }
    let (mut left, mut right) = (String::new(), String::new());
    split_children(&doc, src, body, off, &mut left, &mut right);
    if !has_content(&left)? || !has_content(&right)? {
        return Err("split point leaves an empty chapter".into());
    }
    Ok((
        format!("{}{left}{}", &src[..bs], &src[be..]),
        format!("{}{right}{}", &src[..bs], &src[be..]),
    ))
}

/// Every `id` value in the document.
pub fn ids(doc: &Document) -> HashSet<String> {
    doc.elements().into_iter().filter_map(|e| doc.attr(e, "id")).collect()
}

/// Ids under `<body>`.
pub fn body_ids(doc: &Document) -> HashSet<String> {
    let Some(body) = body(doc) else { return HashSet::new() };
    doc.elements()
        .into_iter()
        .filter(|&e| doc.is_ancestor(body, e))
        .filter_map(|e| doc.attr(e, "id"))
        .collect()
}

/// `stem` made into an XML name not in `taken`.
pub fn unique_name(stem: &str, taken: &HashSet<String>) -> String {
    let mut base: String = stem
        .chars()
        .map(|c| if c.is_alphanumeric() || matches!(c, '-' | '_' | '.') { c } else { '_' })
        .collect();
    if !base.chars().next().is_some_and(|c| c.is_alphabetic() || c == '_') {
        base = format!("id-{base}");
    }
    if !taken.contains(&base) {
        return base;
    }
    (2..).map(|n| format!("{base}-{n}")).find(|c| !taken.contains(c)).unwrap_or(base)
}

#[cfg(test)]
mod tests {
    use super::*;

    const CH: &str = "<?xml version=\"1.0\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\">\n<head><title>c</title></head>\n<body>\n<div id=\"ch1\" class=\"s\">\n<h1>One</h1>\n<p>Intro &amp; 한글 text.</p>\n<div id=\"s11\">\n<h2>Sec</h2>\n</div>\n</div>\n</body>\n</html>\n";

    #[test]
    fn split_between_elements_duplicates_open_ancestors() {
        let off = CH.find("<div id=\"s11\"").unwrap();
        let (l, r) = split(CH, off).unwrap();
        assert!(l.contains("<body>\n<div id=\"ch1\" class=\"s\">\n<h1>One</h1>\n<p>Intro &amp; 한글 text.</p>\n</div></body>"), "{l}");
        assert!(r.contains("<body><div class=\"s\"><div id=\"s11\">\n<h2>Sec</h2>\n</div>\n</div>\n</body>"), "{r}");
        assert!(r.starts_with("<?xml version=\"1.0\"?>\n<html") && r.contains("<title>c</title>"));
        let rd = Document::parse(&r).unwrap();
        assert_eq!(body_ids(&rd), HashSet::from(["s11".to_string()]));
    }

    #[test]
    fn split_inside_text_respects_entities_and_characters() {
        let amp = CH.find("&amp;").unwrap() + 2;
        let (l, r) = split(CH, amp).unwrap();
        assert!(l.contains("<p>Intro </p>") && r.contains("<p>&amp; 한글 text.</p>"), "{l}\n{r}");
        let inside = CH.find("한").unwrap() + 1;
        assert!(split(CH, inside).unwrap_err().contains("inside a character"));
    }

    #[test]
    fn split_rejects_points_outside_body_or_empty_halves() {
        assert!(split(CH, 3).unwrap_err().contains("outside <body>"));
        let start = CH.find("<body>").unwrap() + 6;
        assert!(split(CH, start).unwrap_err().contains("empty chapter"));
    }

    #[test]
    fn unique_names_are_xml_names() {
        let taken = HashSet::from(["ch1".to_string(), "ch1-2".to_string()]);
        assert_eq!(unique_name("ch1", &taken), "ch1-3");
        assert_eq!(unique_name("1 a", &taken), "id-1_a");
    }
}
