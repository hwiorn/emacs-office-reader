//! Mobipocket and KF8 chapters are HTML, not XML: stray end tags, `mbp:`
//! page-break elements, unquoted attributes, unclosed paragraphs and named
//! entities all occur. [`well_formed`] turns such a chapter into XHTML the
//! rest of the module can parse; a chapter that already parses is returned
//! as it is.

use crate::xml::{Document, escape_attr, escape_text, unescape};

const XHTML_NS: &str = "http://www.w3.org/1999/xhtml";
const VOID: [&str; 14] =
    ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"];
const BLOCKS: [&str; 26] = [
    "address", "article", "aside", "blockquote", "div", "dl", "fieldset", "figure", "footer", "form", "h1", "h2", "h3",
    "h4", "h5", "h6", "header", "hr", "main", "nav", "ol", "p", "pre", "section", "table", "ul",
];
const RAW_TEXT: [&str; 2] = ["script", "style"];

/// `src` as well-formed XHTML: unchanged when it already parses, repaired otherwise.
pub fn well_formed(src: &str) -> String {
    if !src.contains("mbp:") && Document::parse(src).is_ok() {
        return src.to_string();
    }
    let repaired = repair(src);
    if Document::parse(&repaired).is_ok() {
        return repaired;
    }
    let (prolog, body) = split_prolog(&repaired);
    format!("{prolog}<html xmlns=\"{XHTML_NS}\"><body>{body}</body></html>")
}

/// The XML declaration and doctype at the start of `s`, and the rest.
fn split_prolog(s: &str) -> (&str, &str) {
    let mut end = 0;
    loop {
        let rest = s[end..].trim_start();
        let skipped = s.len() - end - rest.len();
        if rest.starts_with("<?xml") || rest.starts_with("<!DOCTYPE") {
            match rest.find('>') {
                Some(close) => end += skipped + close + 1,
                None => break,
            }
        } else {
            break;
        }
    }
    s.split_at(end)
}

fn lower_if_capitalised(name: &str) -> String {
    if name.chars().next().is_some_and(|c| c.is_ascii_uppercase()) { name.to_ascii_lowercase() } else { name.to_string() }
}

struct Out {
    text: String,
    stack: Vec<String>,
}

impl Out {
    fn close_top(&mut self) {
        if let Some(name) = self.stack.pop() {
            self.text.push_str("</");
            self.text.push_str(&name);
            self.text.push('>');
        }
    }

    fn top_is(&self, names: &[&str]) -> bool {
        self.stack.last().is_some_and(|t| names.contains(&t.as_str()))
    }

    /// End the elements HTML would end implicitly before `<name>` starts.
    fn imply_ends(&mut self, name: &str) {
        match name {
            "li" if self.top_is(&["li"]) => self.close_top(),
            "dt" | "dd" if self.top_is(&["dt", "dd"]) => self.close_top(),
            "td" | "th" if self.top_is(&["td", "th"]) => self.close_top(),
            "tr" => {
                if self.top_is(&["td", "th"]) {
                    self.close_top();
                }
                if self.top_is(&["tr"]) {
                    self.close_top();
                }
            }
            _ if BLOCKS.contains(&name) && self.top_is(&["p"]) => self.close_top(),
            _ => {}
        }
    }

    fn end(&mut self, name: &str) {
        if let Some(depth) = self.stack.iter().rposition(|open| open == name) {
            while self.stack.len() > depth {
                self.close_top();
            }
        }
    }
}

/// Parse the attributes of the start tag whose name ended at `at`; return them, the index after
/// the closing `>` and whether the tag ended with `/>`.
fn attributes(s: &str, mut at: usize) -> (Vec<(String, String)>, usize, bool) {
    let b = s.as_bytes();
    let mut attrs: Vec<(String, String)> = Vec::new();
    loop {
        while at < b.len() && b[at].is_ascii_whitespace() {
            at += 1;
        }
        match b.get(at) {
            None => return (attrs, b.len(), false),
            Some(b'>') => return (attrs, at + 1, false),
            Some(b'/') => {
                at += 1;
                if b.get(at) == Some(&b'>') {
                    return (attrs, at + 1, true);
                }
            }
            Some(_) => {
                let start = at;
                while at < b.len() && !b[at].is_ascii_whitespace() && !matches!(b[at], b'=' | b'>' | b'/') {
                    at += 1;
                }
                if at == start {
                    at += 1;
                    continue;
                }
                let name = lower_if_capitalised(&s[start..at]);
                while at < b.len() && b[at].is_ascii_whitespace() {
                    at += 1;
                }
                let value = if b.get(at) == Some(&b'=') {
                    at += 1;
                    while at < b.len() && b[at].is_ascii_whitespace() {
                        at += 1;
                    }
                    match b.get(at) {
                        Some(&q) if q == b'"' || q == b'\'' => {
                            let from = at + 1;
                            let to = s[from..].find(q as char).map_or(b.len(), |i| from + i);
                            at = (to + 1).min(b.len());
                            s[from..to].to_string()
                        }
                        _ => {
                            let from = at;
                            while at < b.len() && !b[at].is_ascii_whitespace() && b[at] != b'>' {
                                at += 1;
                            }
                            s[from..at].to_string()
                        }
                    }
                } else {
                    name.clone()
                };
                if !name.is_empty() && !attrs.iter().any(|(n, _)| *n == name) {
                    attrs.push((name, value));
                }
            }
        }
    }
}

fn repair(src: &str) -> String {
    let src = src.strip_prefix('\u{feff}').unwrap_or(src);
    let mut out = Out { text: String::with_capacity(src.len()), stack: Vec::new() };
    let mut i = 0;
    while i < src.len() {
        let rest = &src[i..];
        if let Some(body) = rest.strip_prefix("<!--") {
            let end = body.find("-->").map_or(body.len(), |e| e + 3);
            out.text.push_str(&rest[..4 + end.min(body.len())]);
            if !body.contains("-->") {
                out.text.push_str("-->");
            }
            i += 4 + end;
        } else if let Some(body) = rest.strip_prefix("<![CDATA[") {
            let end = body.find("]]>").unwrap_or(body.len());
            out.text.push_str(&escape_text(&body[..end]));
            i += 9 + end + 3.min(body.len() - end);
        } else if rest.starts_with("<?") {
            let end = rest.find("?>").map_or(rest.len(), |e| e + 2);
            if rest.starts_with("<?xml") && out.text.is_empty() {
                out.text.push_str(&rest[..end]);
            }
            i += end;
        } else if rest.starts_with("<!") {
            let end = rest.find('>').map_or(rest.len(), |e| e + 1);
            if rest[..end].to_ascii_lowercase().starts_with("<!doctype") && rest[..end].ends_with('>') {
                out.text.push_str(&rest[..end]);
            }
            i += end;
        } else if let Some(tag) = rest.strip_prefix("</") {
            let end = tag.find('>').map_or(tag.len(), |e| e + 1);
            let name = lower_if_capitalised(tag[..end].trim_end_matches('>').trim());
            if !VOID.contains(&name.as_str()) && !name.starts_with("mbp:") && !name.is_empty() {
                out.end(&name);
            }
            i += 2 + end;
        } else if rest.starts_with('<') && rest[1..].starts_with(|c: char| c.is_ascii_alphabetic()) {
            let name_end = rest[1..].find(|c: char| c.is_ascii_whitespace() || c == '/' || c == '>').map_or(rest.len(), |e| e + 1);
            let name = lower_if_capitalised(&rest[1..name_end]);
            let (attrs, consumed, self_closing) = attributes(rest, name_end);
            i += consumed;
            if name.starts_with("mbp:") {
                continue;
            }
            out.imply_ends(&name);
            out.text.push('<');
            out.text.push_str(&name);
            let has_ns = attrs.iter().any(|(n, _)| n == "xmlns");
            for (n, v) in &attrs {
                out.text.push_str(&format!(" {n}=\"{}\"", escape_attr(&unescape(v))));
            }
            if name == "html" && !has_ns {
                out.text.push_str(&format!(" xmlns=\"{XHTML_NS}\""));
            }
            if self_closing || VOID.contains(&name.as_str()) {
                out.text.push_str("/>");
            } else {
                out.text.push('>');
                if RAW_TEXT.contains(&name.as_str()) {
                    let close = format!("</{name}");
                    let end = src[i..].to_ascii_lowercase().find(&close).map_or(src.len() - i, |e| e);
                    out.text.push_str(&src[i..i + end].replace('&', "&amp;").replace('<', "&lt;"));
                    out.text.push_str(&format!("</{name}>"));
                    i += end;
                    i += src[i..].find('>').map_or(src.len() - i, |e| e + 1);
                } else {
                    out.stack.push(name);
                }
            }
        } else {
            let end = if rest.starts_with('<') { 1 } else { rest.find('<').unwrap_or(rest.len()) };
            out.text.push_str(&escape_text(&unescape(&rest[..end])));
            i += end;
        }
    }
    while !out.stack.is_empty() {
        out.close_top();
    }
    out.text
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixed(src: &str) -> String {
        repair(src)
    }

    #[test]
    fn stray_end_tags_and_mobipocket_elements_are_dropped() {
        assert_eq!(fixed("<body></mbp:pagebreak><p>a</p></body>"), "<body><p>a</p></body>");
        assert_eq!(fixed("<body><mbp:pagebreak/><p>a<mbp:pagebreak></mbp:pagebreak>b</p></body>"), "<body><p>ab</p></body>");
    }

    #[test]
    fn void_elements_are_self_closed_once() {
        assert_eq!(fixed("<p>a<br>b<br></br>c<img src=\"x.jpg\"></p>"), "<p>a<br/>b<br/>c<img src=\"x.jpg\"/></p>");
    }

    #[test]
    fn unclosed_blocks_close_where_html_would_close_them() {
        assert_eq!(fixed("<p>a<p>b"), "<p>a</p><p>b</p>");
        assert_eq!(fixed("<ul><li>a<li>b</ul>"), "<ul><li>a</li><li>b</li></ul>");
        assert_eq!(fixed("<table><tr><td>a<td>b<tr><td>c</table>"), "<table><tr><td>a</td><td>b</td></tr><tr><td>c</td></tr></table>");
        assert_eq!(fixed("<div><span>a</div>b"), "<div><span>a</span></div>b");
    }

    #[test]
    fn entities_become_characters_and_bare_ampersands_are_escaped() {
        assert_eq!(fixed("<p>AT&T &nbsp;x &copy; &#169; &lt;</p>"), "<p>AT&amp;T \u{a0}x \u{a9} \u{a9} &lt;</p>");
    }

    #[test]
    fn attributes_are_quoted_deduplicated_and_cased() {
        assert_eq!(
            fixed("<P Align=center height=1em class='a\"b' class=again disabled>x</P>"),
            "<p align=\"center\" height=\"1em\" class=\"a&quot;b\" disabled=\"disabled\">x</p>"
        );
        assert_eq!(fixed("<a HREF=\"x.html#a&amp;b\">t</a>"), "<a href=\"x.html#a&amp;b\">t</a>");
    }

    #[test]
    fn the_prolog_comments_and_script_text_survive() {
        let src = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><!-- c --><style>p > a { x: 1 }</style></head><body></html";
        let out = well_formed(src);
        assert!(out.starts_with("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<!DOCTYPE html>\n<html"), "{out}");
        assert!(out.contains("<!-- c -->") && out.contains("<style>p > a { x: 1 }</style>"), "{out}");
        assert!(Document::parse(&out).is_ok(), "{out}");
    }

    #[test]
    fn a_missing_xhtml_namespace_is_added_to_the_root() {
        assert_eq!(fixed("<html><body>a</body></html>"), "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body>a</body></html>");
    }

    #[test]
    fn mobipocket_elements_are_removed_from_a_chapter_that_otherwise_parses() {
        let src = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><mbp:pagebreak/><p>a</p></body></html>";
        assert_eq!(well_formed(src), "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>a</p></body></html>");
    }

    #[test]
    fn a_fragment_without_a_single_root_is_wrapped() {
        let out = well_formed("<p>a<p>b");
        assert_eq!(out, "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>a</p><p>b</p></body></html>");
    }

    #[test]
    fn a_well_formed_chapter_is_returned_untouched() {
        let src = "<?xml version=\"1.0\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\">\n  <body><p  class = \"x\">a &amp; b</p></body>\n</html>\n";
        assert_eq!(well_formed(src), src);
    }

    #[test]
    fn broken_input_never_panics_and_always_parses() {
        for src in ["<", "<p", "<p a=", "<p a='x", "</", "<!--", "<![CDATA[x", "<!DOCTYPE", "&", "&#xZZ;", "<p>\u{0}</p>", "a<b", "<<<>>>"] {
            let out = well_formed(src);
            assert!(Document::parse(&out).is_ok(), "{src:?} -> {out:?}");
        }
    }
}
