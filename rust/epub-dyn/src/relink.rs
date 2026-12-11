//! Rewriting references after files or fragments move.
//!
//! A [`LinkMap`] receives a reference target (archive path, fragment) and
//! returns its new location, or `None` when the target did not move.
//! References are resolved against `base` (where the document's content was
//! written) and rewritten relative to `doc_path` (where it lives now); a
//! reference changes only when its target differs from what it resolves to
//! today, so untouched documents stay byte-identical.

use crate::href;
use crate::xml::Document;

pub type Target = (String, Option<String>);
pub type LinkMap<'a> = &'a dyn Fn(&str, Option<&str>) -> Option<Target>;

const LINK_ATTRS: [&str; 4] = ["href", "src", "xlink:href", "poster"];

fn new_reference(value: &str, doc_path: &str, base: &str, map: LinkMap) -> Option<String> {
    if value.trim().is_empty() {
        return None;
    }
    let (path, fragment) = href::resolve(base, value)?;
    let target = map(&path, fragment.as_deref()).unwrap_or((path, fragment));
    let current = href::resolve(doc_path, value)?;
    (current != target).then(|| href::reference(doc_path, &target.0, target.1.as_deref()))
}

/// Rewrite link attributes and `<style>` sheets; true when anything changed.
pub fn relink_dom(dom: &mut Document, doc_path: &str, base: &str, map: LinkMap) -> bool {
    let mut changed = false;
    for el in dom.elements() {
        for key in LINK_ATTRS {
            let Some(value) = dom.attr(el, key) else { continue };
            if let Some(new) = new_reference(&value, doc_path, base, map) {
                dom.set_attr(el, key, &new);
                changed = true;
            }
        }
        if dom.local(el) == "style" {
            let css = dom.text_content(el);
            if let Some(new) = relink_css(&css, doc_path, base, map) {
                dom.set_text(el, &new);
                changed = true;
            }
        }
    }
    changed
}

/// Value of a CSS reference starting at `at`: (start, end) of the text
/// between the quotes or parentheses.
fn css_value(css: &str, at: usize, in_url: bool) -> Option<(usize, usize)> {
    let rest = &css[at..];
    let skipped = rest.len() - rest.trim_start().len();
    let start = at + skipped;
    let first = css[start..].chars().next()?;
    if first == '"' || first == '\'' {
        let end = css[start + 1..].find(first)? + start + 1;
        Some((start + 1, end))
    } else if in_url {
        let end = css[start..].find(')')? + start;
        Some((start, css[start..end].trim_end().len() + start))
    } else {
        None
    }
}

/// Rewrite `url(...)` and `@import "..."` references; `None` if unchanged.
pub fn relink_css(css: &str, doc_path: &str, base: &str, map: LinkMap) -> Option<String> {
    let lower = css.to_ascii_lowercase();
    let mut spans = Vec::new();
    for (needle, in_url) in [("url(", true), ("@import", false)] {
        let mut from = 0;
        while let Some(rel) = lower[from..].find(needle) {
            let at = from + rel + needle.len();
            if let Some(span) = css_value(css, at, in_url) {
                spans.push(span);
            }
            from = at;
        }
    }
    spans.sort_unstable();
    spans.dedup();
    let mut out = String::with_capacity(css.len());
    let mut last = 0;
    let mut changed = false;
    for (start, end) in spans {
        if start < last {
            continue;
        }
        if let Some(new) = new_reference(&css[start..end], doc_path, base, map) {
            out.push_str(&css[last..start]);
            out.push_str(&new);
            last = end;
            changed = true;
        }
    }
    out.push_str(&css[last..]);
    changed.then_some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn moved(path: &str, fragment: Option<&str>) -> Option<Target> {
        match (path, fragment) {
            ("E/t/a.xhtml", Some("s2")) => Some(("E/t/a-1.xhtml".into(), Some("s2".into()))),
            ("E/img/x.png", f) => Some(("E/img/y z.png".into(), f.map(String::from))),
            _ => None,
        }
    }

    #[test]
    fn untouched_documents_are_not_rewritten() {
        let src = "<html><body><a href=\"a.xhtml#s1\">x</a><img src=\"../img/q.png\"/></body></html>";
        let mut dom = Document::parse(src).unwrap();
        assert!(!relink_dom(&mut dom, "E/t/b.xhtml", "E/t/b.xhtml", &moved));
        assert_eq!(dom.serialize(), src);
    }

    #[test]
    fn moved_fragments_and_files_are_rewritten() {
        let src = "<html><body><a href=\"a.xhtml#s2\">x</a><a href='#s1'>y</a><img src=\"../img/x.png\"/></body></html>";
        let mut dom = Document::parse(src).unwrap();
        assert!(relink_dom(&mut dom, "E/t/b.xhtml", "E/t/b.xhtml", &moved));
        let out = dom.serialize();
        assert!(out.contains("href=\"a-1.xhtml#s2\""), "{out}");
        assert!(out.contains("<a href='#s1'>y</a>"), "{out}");
        assert!(out.contains("src=\"../img/y%20z.png\""), "{out}");
    }

    #[test]
    fn content_written_for_another_file_is_rebased() {
        // The second half of a split chapter: "#s1" stayed in a.xhtml.
        let mut dom = Document::parse("<html><body><a href=\"#s1\">x</a><a href=\"#s2\">y</a></body></html>").unwrap();
        assert!(relink_dom(&mut dom, "E/t/a-1.xhtml", "E/t/a.xhtml", &moved));
        let out = dom.serialize();
        assert!(out.contains("href=\"a.xhtml#s1\"") && out.contains("href=\"#s2\""), "{out}");
    }

    #[test]
    fn css_urls_and_imports() {
        let css = "@import \"base.css\";\nbody { background: URL( ../img/x.png ) }\n.a{src:url('../img/x.png#f')}";
        let out = relink_css(css, "E/css/s.css", "E/css/s.css", &moved).unwrap();
        assert_eq!(out, "@import \"base.css\";\nbody { background: URL( ../img/y%20z.png ) }\n.a{src:url('../img/y%20z.png#f')}");
        assert!(relink_css("p{color:red}", "E/css/s.css", "E/css/s.css", &moved).is_none());
    }
}
