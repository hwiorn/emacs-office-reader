//! ODF character data: runs of spaces become `text:s`, tabs `text:tab`, newlines paragraphs.

use crate::xml::Xml;

/// Writes `line` as inline content of the current element: the first space after a visible
/// character is literal, every further space of the run (and a leading one) is `text:s`.
pub fn write_inline(x: &mut Xml, line: &str) {
    let mut buf = String::new();
    let mut spaces = 0usize;
    let flush = |x: &mut Xml, buf: &mut String| {
        if !buf.is_empty() {
            x.text(buf);
            buf.clear();
        }
    };
    let mut previous_space = true;
    for c in line.chars().chain(std::iter::once('\0')) {
        if c == ' ' {
            if previous_space {
                spaces += 1;
            } else {
                buf.push(' ');
                previous_space = true;
            }
            continue;
        }
        if spaces > 0 {
            flush(x, &mut buf);
            x.open("text:s");
            if spaces > 1 {
                x.attr("text:c", spaces);
            }
            x.close();
            spaces = 0;
        }
        match c {
            '\0' => flush(x, &mut buf),
            '\t' => {
                flush(x, &mut buf);
                x.open("text:tab");
                x.close();
                previous_space = true;
            }
            c => {
                buf.push(c);
                previous_space = false;
            }
        }
    }
}

/// One `text:p` per line of `text`, each wrapped in a link to `link` when given.
pub fn write_paragraphs(x: &mut Xml, text: &str, link: Option<&str>) {
    for line in text.split('\n').map(|l| l.trim_end_matches('\r')) {
        x.open("text:p");
        match link {
            Some(href) => {
                x.open("text:a").attr("xlink:type", "simple").attr("xlink:href", href);
                write_inline(x, line);
                x.close();
            }
            None => write_inline(x, line),
        }
        x.close();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn inline(s: &str) -> String {
        let mut x = Xml::fragment();
        x.open("p");
        write_inline(&mut x, s);
        x.close();
        x.finish().unwrap()
    }

    #[test]
    fn spaces_tabs_and_edges() {
        assert_eq!(inline("a b"), "<p>a b</p>");
        assert_eq!(inline("a  b"), "<p>a <text:s/>b</p>");
        assert_eq!(inline("a    b"), "<p>a <text:s text:c=\"3\"/>b</p>");
        assert_eq!(inline(" a"), "<p><text:s/>a</p>");
        assert_eq!(inline("a\tb"), "<p>a<text:tab/>b</p>");
        assert_eq!(inline("a "), "<p>a </p>");
    }

    #[test]
    fn paragraphs_split_lines_and_link() {
        let mut x = Xml::fragment();
        x.open("r");
        write_paragraphs(&mut x, "one\r\ntwo", Some("http://x"));
        x.close();
        let s = x.finish().unwrap();
        assert!(s.contains("<text:p><text:a xlink:type=\"simple\" xlink:href=\"http://x\">one</text:a></text:p><text:p>"), "{s}");
    }
}
