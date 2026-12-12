//! Read-only document queries: shr-friendly HTML, plain text and outline.
//! Ported from emacs-hwp-reader (rust/src/doc.rs).

use std::collections::BTreeMap;

use rhwp::model::control::Control;
use rhwp::model::paragraph::Paragraph;
use rhwp::model::shape::ShapeObject;
use rhwp::renderer::render_tree::{RenderNode, RenderNodeType};
use rhwp::DocumentCore;
use serde::Serialize;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct OutlineEntry {
    pub level: u8,
    pub title: String,
    pub page: u32,
}

fn escape_html(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(ch),
        }
    }
    out
}

fn render_text_line(node: &RenderNode, out: &mut String) {
    let mut line = String::new();
    let mut prev_right: Option<f64> = None;
    for child in &node.children {
        let RenderNodeType::TextRun(run) = &child.node_type else {
            continue;
        };
        if run.text.is_empty() {
            continue;
        }
        if let Some(right) = prev_right {
            let gap = child.bbox.x - right;
            let starts_punct = run
                .text
                .chars()
                .next()
                .is_some_and(|c| matches!(c, '.' | ',' | ':' | ';' | '!' | '?' | ')' | ']' | '}'));
            if gap > 1.5 && !starts_punct && !line.ends_with(' ') && !run.text.starts_with(' ') {
                line.push(' ');
            }
        }
        let escaped = escape_html(&run.text);
        match (run.style.bold, run.style.italic) {
            (true, true) => line.push_str(&format!("<b><i>{escaped}</i></b>")),
            (true, false) => line.push_str(&format!("<b>{escaped}</b>")),
            (false, true) => line.push_str(&format!("<i>{escaped}</i>")),
            (false, false) => line.push_str(&escaped),
        }
        prev_right = Some(child.bbox.x + child.bbox.width);
    }
    if !line.trim().is_empty() {
        out.push_str("<p>");
        out.push_str(line.trim());
        out.push_str("</p>\n");
    }
}

fn render_node(node: &RenderNode, out: &mut String) {
    match &node.node_type {
        RenderNodeType::PageBackground(_)
        | RenderNodeType::MasterPage
        | RenderNodeType::Line(_)
        | RenderNodeType::Rectangle(_)
        | RenderNodeType::Ellipse(_)
        | RenderNodeType::Path(_) => {}
        RenderNodeType::TextLine(_) => render_text_line(node, out),
        RenderNodeType::Table(_) => {
            let mut rows: BTreeMap<u16, Vec<&RenderNode>> = BTreeMap::new();
            for child in &node.children {
                if let RenderNodeType::TableCell(cell) = &child.node_type {
                    rows.entry(cell.row).or_default().push(child);
                }
            }
            if rows.is_empty() {
                return;
            }
            out.push_str("<table>\n");
            for (_, mut cells) in rows {
                cells.sort_by_key(|c| match &c.node_type {
                    RenderNodeType::TableCell(tc) => tc.col,
                    _ => 0,
                });
                out.push_str("<tr>");
                for cell in cells {
                    if let RenderNodeType::TableCell(tc) = &cell.node_type {
                        out.push_str("<td");
                        if tc.col_span > 1 {
                            out.push_str(&format!(" colspan=\"{}\"", tc.col_span));
                        }
                        if tc.row_span > 1 {
                            out.push_str(&format!(" rowspan=\"{}\"", tc.row_span));
                        }
                        out.push('>');
                        for inner in &cell.children {
                            render_node(inner, out);
                        }
                        out.push_str("</td>");
                    }
                }
                out.push_str("</tr>\n");
            }
            out.push_str("</table>\n");
        }
        RenderNodeType::TextBox => {
            out.push_str("<blockquote>\n");
            for child in &node.children {
                render_node(child, out);
            }
            out.push_str("</blockquote>\n");
        }
        RenderNodeType::FootnoteArea => {
            out.push_str("<hr/><aside>\n");
            for child in &node.children {
                render_node(child, out);
            }
            out.push_str("</aside>\n");
        }
        _ => {
            for child in &node.children {
                render_node(child, out);
            }
        }
    }
}

/// The body of one page as HTML for `shr`.
pub fn page_html(core: &DocumentCore, page: u32) -> Result<String, String> {
    let tree = core
        .build_page_render_tree(page)
        .map_err(|err| format!("render error: {err}"))?;
    let mut out = String::new();
    render_node(&tree.root, &mut out);
    Ok(out)
}

/// The whole document as one HTML page; pages are `<section>`s with a
/// "Page N / M" heading that the text view uses to locate pages.
pub fn document_html(core: &DocumentCore) -> Result<String, String> {
    let total = core.page_count();
    let mut html =
        String::from("<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>");
    for page in 0..total {
        html.push_str(&format!("<section class=\"office-page\" data-page=\"{page}\">"));
        if total > 1 {
            html.push_str(&format!("<h3>Page {} / {}</h3>", page + 1, total));
        }
        html.push_str(&page_html(core, page)?);
        html.push_str("</section>");
        if page + 1 < total {
            html.push_str("<hr/>");
        }
    }
    html.push_str("</body></html>");
    Ok(html)
}

fn collect_shape_text(shape: &ShapeObject, out: &mut String) {
    for index in 0..shape.textbox_shape_count() {
        let text_box = shape
            .textbox_shape_at(index)
            .and_then(ShapeObject::drawing)
            .and_then(|drawing| drawing.text_box.as_ref());
        if let Some(text_box) = text_box {
            collect_text(&text_box.paragraphs, out);
        }
    }
}

fn collect_text(paragraphs: &[Paragraph], out: &mut String) {
    for paragraph in paragraphs {
        out.push_str(&paragraph.text);
        out.push('\n');
        for control in &paragraph.controls {
            match control {
                Control::Table(table) => {
                    for cell in &table.cells {
                        collect_text(&cell.paragraphs, out);
                    }
                }
                Control::Header(header) => collect_text(&header.paragraphs, out),
                Control::Footer(footer) => collect_text(&footer.paragraphs, out),
                Control::Footnote(note) => collect_text(&note.paragraphs, out),
                Control::Endnote(note) => collect_text(&note.paragraphs, out),
                Control::Shape(shape) => collect_shape_text(shape, out),
                _ => {}
            }
        }
    }
}

/// Plain text of every paragraph, one line each: table cells, headers and
/// footers, footnotes and endnotes, text boxes and master pages included.
pub fn plain_text(core: &DocumentCore) -> String {
    let mut out = String::new();
    for section in &core.document().sections {
        collect_text(&section.paragraphs, &mut out);
        for master in &section.section_def.master_pages {
            collect_text(&master.paragraphs, &mut out);
        }
    }
    out
}

/// A paragraph of a story that body search does not reach: where it hangs
/// (section, top-level paragraph; `None` for a master page) and its text.
pub struct StoryParagraph {
    pub host: Option<(usize, usize)>,
    pub text: String,
}

fn collect_story_paragraphs(
    paragraphs: &[Paragraph],
    host: Option<(usize, usize)>,
    in_story: bool,
    out: &mut Vec<StoryParagraph>,
) {
    for paragraph in paragraphs {
        if in_story && !paragraph.text.is_empty() {
            out.push(StoryParagraph { host, text: paragraph.text.clone() });
        }
        for control in &paragraph.controls {
            match control {
                Control::Table(table) => {
                    for cell in &table.cells {
                        collect_story_paragraphs(&cell.paragraphs, host, in_story, out);
                    }
                }
                Control::Header(header) => collect_story_paragraphs(&header.paragraphs, host, true, out),
                Control::Footer(footer) => collect_story_paragraphs(&footer.paragraphs, host, true, out),
                Control::Footnote(note) => collect_story_paragraphs(&note.paragraphs, host, true, out),
                Control::Endnote(note) => collect_story_paragraphs(&note.paragraphs, host, true, out),
                _ => {}
            }
        }
    }
}

/// Header, footer, footnote, endnote and master page paragraphs with text.
pub fn story_paragraphs(core: &DocumentCore) -> Vec<StoryParagraph> {
    let mut out = Vec::new();
    for (section_index, section) in core.document().sections.iter().enumerate() {
        for (index, paragraph) in section.paragraphs.iter().enumerate() {
            collect_story_paragraphs(std::slice::from_ref(paragraph), Some((section_index, index)), false, &mut out);
        }
        for master in &section.section_def.master_pages {
            collect_story_paragraphs(&master.paragraphs, None, true, &mut out);
        }
    }
    out
}

fn collect_outline(val: &serde_json::Value, core: &DocumentCore, out: &mut Vec<OutlineEntry>) {
    match val {
        serde_json::Value::Object(map) => {
            if let Some(title) = map
                .get("heading")
                .or_else(|| map.get("title"))
                .or_else(|| map.get("text"))
                .and_then(|v| v.as_str())
            {
                let trimmed = title.trim();
                if !trimmed.is_empty() {
                    let level = map
                        .get("level")
                        .and_then(|v| v.as_u64())
                        .map_or(1, |l| l.clamp(1, 9) as u8);
                    let page = map
                        .get("page")
                        .and_then(|v| v.as_u64())
                        .map(|p| p as u32)
                        .or_else(|| core.grep(trimmed, true, Some(1)).first().and_then(|m| m.page))
                        .unwrap_or(0);
                    out.push(OutlineEntry { level, title: trimmed.to_string(), page });
                }
            }
            for key in ["roots", "headings", "outline", "sections", "children", "items", "nodes"] {
                if let Some(child) = map.get(key) {
                    collect_outline(child, core, out);
                }
            }
        }
        serde_json::Value::Array(items) => {
            for item in items {
                collect_outline(item, core, out);
            }
        }
        _ => {}
    }
}

/// Headings with their 0-based page; empty when the document has none.
pub fn outline(core: &DocumentCore) -> Result<Vec<OutlineEntry>, String> {
    let json = core
        .get_structure_native("auto")
        .map_err(|err| format!("outline error: {err}"))?;
    let value: serde_json::Value =
        serde_json::from_str(&json).map_err(|err| format!("outline JSON error: {err}"))?;
    let mut entries = Vec::new();
    collect_outline(&value, core, &mut entries);
    Ok(entries)
}
