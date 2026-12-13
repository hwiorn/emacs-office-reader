//! The table of contents of a converted book. Mobipocket indexes are often
//! flat: every numbered section of every part is a top-level entry ("I",
//! "II", ... repeated for each part), some entries point at anchors the
//! converted chapters do not have, and some repeat. [`clean`] fixes those
//! and [`render_nav`] / [`render_ncx`] write the result back.

use crate::xml::{Document, escape_attr, escape_text};

/// One table-of-contents entry; `href` is relative to the navigation document.
#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub label: String,
    pub href: String,
    pub children: Vec<Entry>,
}

fn is_numeral(label: &str) -> bool {
    let core = label.trim_end_matches(['.', ')']);
    !core.is_empty()
        && (core.chars().all(|c| matches!(c, 'I' | 'V' | 'X' | 'L' | 'C' | 'D' | 'M')) || core.chars().all(|c| c.is_ascii_digit()))
}

fn file_of(href: &str) -> &str {
    href.split('#').next().unwrap_or(href)
}

fn normalise(entries: Vec<Entry>, exists: &dyn Fn(&str) -> bool) -> Vec<Entry> {
    let mut out: Vec<Entry> = Vec::new();
    for entry in entries {
        let label = entry.label.split_whitespace().collect::<Vec<_>>().join(" ");
        let children = normalise(entry.children, exists);
        if label.is_empty() {
            out.extend(children);
            continue;
        }
        let mut href = entry.href;
        if href.contains('#') && !exists(&href) {
            href = file_of(&href).to_string();
        }
        if !exists(file_of(&href)) {
            out.extend(children);
            continue;
        }
        match out.iter_mut().find(|e| e.label == label && e.href == href) {
            Some(first) => first.children.extend(children),
            None => out.push(Entry { label, href, children }),
        }
    }
    out
}

/// When numerals restart ("I", "II" under each part), nest every numeral under the named entry
/// before it; a flat list whose numerals never repeat is just a list of numbered chapters.
fn nest_numerals(entries: Vec<Entry>) -> Vec<Entry> {
    let numerals: Vec<&str> = entries.iter().map(|e| e.label.as_str()).filter(|l| is_numeral(l)).collect();
    let restarts = numerals.iter().enumerate().any(|(i, l)| numerals[..i].contains(l));
    if !restarts || entries.iter().any(|e| !e.children.is_empty()) {
        return entries;
    }
    let mut out: Vec<Entry> = Vec::new();
    let mut parent: Option<usize> = None;
    for entry in entries {
        if is_numeral(&entry.label) {
            match parent {
                Some(p) => out[p].children.push(entry),
                None => out.push(entry),
            }
        } else {
            out.push(entry);
            parent = Some(out.len() - 1);
        }
    }
    out
}

/// The cleaned entries: labels tidied, anchors that do not exist replaced by their chapter,
/// duplicates merged, restarting numerals nested. `exists` tells whether a `file` or `file#anchor`
/// target is in the book.
pub fn clean(entries: Vec<Entry>, exists: &dyn Fn(&str) -> bool) -> Vec<Entry> {
    nest_numerals(normalise(entries, exists))
}

fn read_list(doc: &Document, ol: usize) -> Vec<Entry> {
    let mut out = Vec::new();
    for li in doc.element_children(ol).into_iter().filter(|&n| doc.local(n) == "li") {
        let parts = doc.element_children(li);
        let link = parts.iter().copied().find(|&n| matches!(doc.local(n), "a" | "span"));
        let children = parts.iter().copied().find(|&n| doc.local(n) == "ol").map(|ol| read_list(doc, ol)).unwrap_or_default();
        if let Some(link) = link {
            out.push(Entry {
                label: doc.text_content(link).split_whitespace().collect::<Vec<_>>().join(" "),
                href: doc.attr(link, "href").unwrap_or_default(),
                children,
            });
        }
    }
    out
}

/// The entries of the `toc` navigation of the navigation document `src`.
pub fn parse_nav(src: &str) -> Result<Vec<Entry>, String> {
    let doc = Document::parse(src).map_err(|e| format!("navigation document: {}", e.describe(src)))?;
    let navs: Vec<usize> = doc.elements().into_iter().filter(|&n| doc.local(n) == "nav").collect();
    let toc = navs
        .iter()
        .copied()
        .find(|&n| doc.attr(n, "epub:type").is_some_and(|t| t.split_whitespace().any(|w| w == "toc")))
        .or_else(|| navs.first().copied())
        .ok_or("the navigation document has no nav element")?;
    let ol = doc.child_by_local(toc, "ol").ok_or("the navigation document has no list")?;
    Ok(read_list(&doc, ol))
}

fn nav_list(entries: &[Entry], indent: usize, out: &mut String) {
    let pad = "  ".repeat(indent);
    out.push_str(&format!("{pad}<ol>\n"));
    for e in entries {
        out.push_str(&format!("{pad}  <li><a href=\"{}\">{}</a>", escape_attr(&e.href), escape_text(&e.label)));
        if e.children.is_empty() {
            out.push_str("</li>\n");
        } else {
            out.push('\n');
            nav_list(&e.children, indent + 2, out);
            out.push_str(&format!("{pad}  </li>\n"));
        }
    }
    out.push_str(&format!("{pad}</ol>\n"));
}

/// A navigation document holding `entries`.
pub fn render_nav(title: &str, entries: &[Entry]) -> String {
    let mut out = String::from(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">\n<head>\n  <meta charset=\"utf-8\"/>\n",
    );
    out.push_str(&format!("  <title>{}</title>\n</head>\n<body>\n  <nav epub:type=\"toc\" id=\"toc\">\n", escape_text(title)));
    nav_list(entries, 2, &mut out);
    out.push_str("  </nav>\n</body>\n</html>\n");
    out
}

fn depth(entries: &[Entry]) -> usize {
    entries.iter().map(|e| 1 + depth(&e.children)).max().unwrap_or(0)
}

fn nav_points(entries: &[Entry], order: &mut usize, indent: usize, out: &mut String) {
    let pad = "  ".repeat(indent);
    for e in entries {
        *order += 1;
        out.push_str(&format!(
            "{pad}<navPoint id=\"navPoint-{order}\" playOrder=\"{order}\">\n{pad}  <navLabel><text>{}</text></navLabel>\n{pad}  <content src=\"{}\"/>\n",
            escape_text(&e.label),
            escape_attr(&e.href)
        ));
        nav_points(&e.children, order, indent + 1, out);
        out.push_str(&format!("{pad}</navPoint>\n"));
    }
}

/// The NCX `old` with its navigation map and depth replaced by `entries`.
pub fn render_ncx(old: &str, entries: &[Entry]) -> String {
    let mut points = String::new();
    nav_points(entries, &mut 0, 2, &mut points);
    let (open, close) = (old.find("<navMap>"), old.find("</navMap>"));
    let mut out = match (open, close) {
        (Some(open), Some(close)) if open < close => {
            format!("{}<navMap>\n{points}  {}", &old[..open], &old[close..])
        }
        _ => old.to_string(),
    };
    let key = "name=\"dtb:depth\" content=\"";
    if let Some(at) = out.find(key) {
        let from = at + key.len();
        if let Some(len) = out[from..].find('"') {
            out.replace_range(from..from + len, &depth(entries).to_string());
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn e(label: &str, href: &str) -> Entry {
        Entry { label: label.into(), href: href.into(), children: Vec::new() }
    }

    fn tree(entries: &[Entry]) -> Vec<(String, Vec<String>)> {
        entries.iter().map(|x| (x.label.clone(), x.children.iter().map(|c| c.label.clone()).collect())).collect()
    }

    fn everywhere(_: &str) -> bool {
        true
    }

    #[test]
    fn restarting_numerals_nest_under_the_named_entry_before_them() {
        let flat = vec![
            e("Titlepage", "c0.xhtml"),
            e("Part One", "c1.xhtml#a"),
            e("I", "c1.xhtml#b"),
            e("II", "c1.xhtml#c"),
            e("Part Two", "c2.xhtml#a"),
            e("I", "c2.xhtml#b"),
            e("II", "c2.xhtml#c"),
            e("Endnotes", "c3.xhtml"),
        ];
        let out = clean(flat, &everywhere);
        assert_eq!(
            tree(&out),
            [
                ("Titlepage".into(), vec![]),
                ("Part One".into(), vec!["I".into(), "II".into()]),
                ("Part Two".into(), vec!["I".into(), "II".into()]),
                ("Endnotes".into(), vec![]),
            ]
        );
    }

    #[test]
    fn numerals_that_do_not_repeat_stay_where_they_are() {
        let flat = vec![e("Contents", "c0.xhtml"), e("I", "c1.xhtml"), e("II", "c2.xhtml"), e("III", "c3.xhtml")];
        assert_eq!(tree(&clean(flat.clone(), &everywhere)).len(), 4);
    }

    #[test]
    fn a_toc_that_already_has_levels_is_left_alone() {
        let mut part = e("Part", "c1.xhtml");
        part.children = vec![e("I", "c1.xhtml#a")];
        let flat = vec![part.clone(), e("I", "c2.xhtml"), e("I", "c3.xhtml")];
        assert_eq!(clean(flat.clone(), &everywhere), flat);
    }

    #[test]
    fn empty_labels_are_dropped_and_whitespace_is_collapsed() {
        let out = clean(vec![e("  ", "c0.xhtml"), e(" A\n  b \u{a0}c ", "c1.xhtml")], &everywhere);
        assert_eq!(out, vec![e("A b c", "c1.xhtml")]);
    }

    #[test]
    fn duplicate_targets_with_the_same_label_are_merged() {
        let out = clean(vec![e("Intro", "c0.xhtml#a"), e("Intro", "c0.xhtml#a"), e("Intro", "c0.xhtml#b")], &everywhere);
        assert_eq!(out, vec![e("Intro", "c0.xhtml#a"), e("Intro", "c0.xhtml#b")]);
    }

    #[test]
    fn a_missing_anchor_falls_back_to_the_chapter() {
        let has = |target: &str| target != "c1.xhtml#gone";
        let out = clean(vec![e("A", "c1.xhtml#gone"), e("B", "c1.xhtml#here"), e("C", "c1.xhtml")], &has);
        assert_eq!(out, vec![e("A", "c1.xhtml"), e("B", "c1.xhtml#here"), e("C", "c1.xhtml")]);
    }

    const NAV: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>T</title></head><body>
<nav epub:type="toc" id="toc"><ol>
<li><a href="c0.xhtml">One &amp; two</a></li>
<li><a href="c1.xhtml#p">Part</a><ol><li><a href="c1.xhtml#a">I</a></li></ol></li>
</ol></nav></body></html>"#;

    #[test]
    fn a_navigation_document_is_read_with_its_levels() {
        let entries = parse_nav(NAV).unwrap();
        assert_eq!(entries[0], e("One & two", "c0.xhtml"));
        assert_eq!(entries[1].children, vec![e("I", "c1.xhtml#a")]);
    }

    #[test]
    fn nav_and_ncx_render_the_tree_and_read_back() {
        let entries = parse_nav(NAV).unwrap();
        let nav = render_nav("A <title>", &entries);
        assert!(Document::parse(&nav).is_ok(), "{nav}");
        assert_eq!(parse_nav(&nav).unwrap(), entries);
        assert!(nav.contains("<title>A &lt;title&gt;</title>"));

        let ncx = render_ncx(
            "<ncx xmlns=\"x\"><head><meta name=\"dtb:depth\" content=\"1\"/></head><navMap>\n<navPoint/></navMap></ncx>",
            &entries,
        );
        assert!(Document::parse(&ncx).is_ok(), "{ncx}");
        assert!(ncx.contains("<meta name=\"dtb:depth\" content=\"2\"/>"), "{ncx}");
        assert_eq!(ncx.matches("<navPoint ").count(), 3);
        assert!(ncx.contains("playOrder=\"3\"") && ncx.contains("<text>One &amp; two</text>"), "{ncx}");
        assert!(ncx.contains("<content src=\"c1.xhtml#a\"/>"));
    }
}
