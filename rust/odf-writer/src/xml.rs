//! A streaming XML writer that escapes text and attributes and closes empty elements itself.

use std::fmt::{Display, Write};

/// XML under construction. `open` starts an element; its attributes follow with `attr`; the first
/// child, text or `close` ends the start tag. An element closed without content is written as
/// `<x/>`. Misuse (an attribute after content, `close` with nothing open) is remembered and
/// reported by `finish`.
pub struct Xml {
    out: String,
    stack: Vec<String>,
    tag_open: bool,
    error: Option<String>,
}

fn is_xml_char(c: char) -> bool {
    matches!(c, '\t' | '\n' | '\r') || (c >= ' ' && c != '\u{FFFE}' && c != '\u{FFFF}')
}

/// `s` with the markup characters escaped for element content and characters XML 1.0 forbids dropped.
pub fn escape_text(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars().filter(|c| is_xml_char(*c)) {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '\r' => out.push_str("&#13;"),
            c => out.push(c),
        }
    }
    out
}

/// `s` escaped for a double-quoted attribute value.
pub fn escape_attr(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars().filter(|c| is_xml_char(*c)) {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\n' => out.push_str("&#10;"),
            '\r' => out.push_str("&#13;"),
            '\t' => out.push_str("&#9;"),
            c => out.push(c),
        }
    }
    out
}

impl Default for Xml {
    fn default() -> Self {
        Xml::new()
    }
}

impl Xml {
    /// An empty document with the XML declaration written.
    pub fn new() -> Xml {
        Xml { out: String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"), stack: Vec::new(), tag_open: false, error: None }
    }

    /// An empty fragment without the XML declaration, for markup spliced into another part.
    pub fn fragment() -> Xml {
        Xml { out: String::new(), stack: Vec::new(), tag_open: false, error: None }
    }

    fn fail(&mut self, message: String) {
        self.error.get_or_insert(message);
    }

    fn end_start_tag(&mut self) {
        if self.tag_open {
            self.out.push('>');
            self.tag_open = false;
        }
    }

    /// Starts element `name`.
    pub fn open(&mut self, name: &str) -> &mut Self {
        self.end_start_tag();
        self.out.push('<');
        self.out.push_str(name);
        self.stack.push(name.to_string());
        self.tag_open = true;
        self
    }

    /// Adds attribute `name` to the element just opened.
    pub fn attr(&mut self, name: &str, value: impl Display) -> &mut Self {
        if !self.tag_open {
            self.fail(format!("attribute {name} written outside a start tag"));
            return self;
        }
        let mut raw = String::new();
        let _ = write!(raw, "{value}");
        let _ = write!(self.out, " {name}=\"{}\"", escape_attr(&raw));
        self
    }

    /// Adds every `(name, value)` pair as an attribute.
    pub fn attrs(&mut self, pairs: &[(&str, &str)]) -> &mut Self {
        for (k, v) in pairs {
            self.attr(k, v);
        }
        self
    }

    /// Adds `name` only when `value` is `Some`.
    pub fn attr_opt(&mut self, name: &str, value: Option<impl Display>) -> &mut Self {
        if let Some(v) = value {
            self.attr(name, v);
        }
        self
    }

    /// Writes escaped character data inside the current element.
    pub fn text(&mut self, s: &str) -> &mut Self {
        if self.stack.is_empty() {
            self.fail("text written outside any element".into());
            return self;
        }
        self.end_start_tag();
        self.out.push_str(&escape_text(s));
        self
    }

    /// Writes already well-formed markup inside the current element.
    pub fn raw(&mut self, markup: &str) -> &mut Self {
        self.end_start_tag();
        self.out.push_str(markup);
        self
    }

    /// Ends the current element.
    pub fn close(&mut self) -> &mut Self {
        match self.stack.pop() {
            None => self.fail("close with no open element".into()),
            Some(name) => {
                if self.tag_open {
                    self.out.push_str("/>");
                    self.tag_open = false;
                } else {
                    let _ = write!(self.out, "</{name}>");
                }
            }
        }
        self
    }

    /// `<name>text</name>`.
    pub fn leaf(&mut self, name: &str, text: &str) -> &mut Self {
        self.open(name).text(text).close()
    }

    /// The finished document, or why it is malformed.
    pub fn finish(self) -> Result<String, String> {
        if let Some(e) = self.error {
            return Err(e);
        }
        match self.stack.last() {
            Some(name) => Err(format!("element {name} is never closed")),
            None => Ok(self.out),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escapes_text_and_attributes() {
        let mut x = Xml::new();
        x.open("a").attr("t", "x\"<&>\n").text("1 < 2 & 3 > 2\u{1}");
        x.close();
        let doc = x.finish().unwrap();
        assert!(doc.ends_with("<a t=\"x&quot;&lt;&amp;&gt;&#10;\">1 &lt; 2 &amp; 3 &gt; 2</a>"), "{doc}");
    }

    #[test]
    fn empty_elements_self_close() {
        let mut x = Xml::new();
        x.open("r");
        x.open("e").attr("k", 1);
        x.close();
        x.open("t").text("");
        x.close();
        x.close();
        let doc = x.finish().unwrap();
        assert!(doc.ends_with("<r><e k=\"1\"/><t></t></r>"), "{doc}");
    }

    #[test]
    fn misuse_is_reported() {
        let mut x = Xml::new();
        x.open("a").text("t").attr("late", 1);
        x.close();
        assert!(x.finish().unwrap_err().contains("late"));
        let mut y = Xml::new();
        y.open("a");
        assert!(y.finish().unwrap_err().contains("never closed"));
        let mut z = Xml::new();
        z.close();
        assert!(z.finish().unwrap_err().contains("no open element"));
    }

    #[test]
    fn output_is_well_formed_with_unicode() {
        let mut x = Xml::new();
        x.open("a").attr("n", "한글 ©").text("日本 \u{1F600}");
        x.close();
        assert!(x.finish().unwrap().contains("한글 ©"));
    }
}

#[cfg(test)]
mod fragment_tests {
    use super::*;

    #[test]
    fn fragments_have_no_declaration() {
        let mut x = Xml::fragment();
        x.open("a");
        x.close();
        assert_eq!(x.finish().unwrap(), "<a/>");
    }
}
