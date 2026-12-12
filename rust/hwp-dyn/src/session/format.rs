//! Character, paragraph, list and style commands, find/replace and the
//! format painter.

use rhwp::document_core::native_interaction::NativeTextPosition;
use rhwp::native_host::search::NativeSearchRequest;
use rhwp::DocumentCore;
use serde_json::{json, Map, Value};

use super::ops::{legacy_path, parse_json, Done, Site, TableTarget};
use super::{paragraph_at, EditResult, Engine, HwpSession};

fn engine<T>(result: Result<T, rhwp::HwpError>) -> Result<T, String> {
    result.map_err(|err| err.to_string())
}

/// A run of one paragraph: where it is, and the character range inside it.
#[derive(Debug, Clone)]
pub(super) struct Span {
    pub position: NativeTextPosition,
    pub start: usize,
    pub end: usize,
}

fn paragraph_length(core: &DocumentCore, position: &NativeTextPosition) -> Result<usize, String> {
    paragraph_at(core, position)
        .map(|paragraph| paragraph.text.chars().count())
        .ok_or_else(|| "selected paragraph not found".to_string())
}

fn at_paragraph(like: &NativeTextPosition, index: u32) -> NativeTextPosition {
    let mut position = like.clone();
    match position.cell_path.last_mut() {
        Some(leaf) => leaf.paragraph = index,
        None => position.paragraph = index,
    }
    position.scalar_offset = 0;
    position
}

fn leaf_paragraph(position: &NativeTextPosition) -> u32 {
    position.cell_path.last().map_or(position.paragraph, |leaf| leaf.paragraph)
}

/// The text the formatting commands act on: every paragraph of the cell
/// block, or the paragraphs of the selection with their selected ranges.
/// With `whole`, each touched paragraph is taken entirely (and a caret alone
/// selects its paragraph).
pub(super) fn spans(core: &DocumentCore, site: &Site, whole: bool) -> Result<Vec<Span>, String> {
    if let Some(block) = &site.block {
        let t = TableTarget::of(core, site)?;
        let (table, _) = super::ops::table_of(core, &site.focus)?;
        let mut out = Vec::new();
        for row in t.range.0..=t.range.2 {
            for col in t.range.1..=t.range.3 {
                let Some(index) = table.cell_index_at(row, col) else { continue };
                for paragraph in 0..table.cells[index].paragraphs.len() {
                    let mut position = at_paragraph(&block.anchor, paragraph as u32);
                    if let Some(leaf) = position.cell_path.last_mut() {
                        leaf.cell = index as u32;
                    }
                    let end = paragraph_length(core, &position)?;
                    out.push(Span { position, start: 0, end });
                }
            }
        }
        return Ok(out);
    }
    let (anchor, focus) = (&site.anchor, &site.focus);
    let same_container = anchor.section == focus.section
        && anchor.cell_path.len() == focus.cell_path.len()
        && (anchor.cell_path.is_empty()
            || (anchor.paragraph == focus.paragraph
                && anchor.cell_path[..anchor.cell_path.len() - 1] == focus.cell_path[..focus.cell_path.len() - 1]
                && anchor.cell_path.last().map(|e| (e.control, e.cell)) == focus.cell_path.last().map(|e| (e.control, e.cell))));
    if !same_container {
        return Err("the selection spans table cells; select a cell block (F5) instead".into());
    }
    let key = |p: &NativeTextPosition| (leaf_paragraph(p), p.scalar_offset);
    let (low, high) = if key(anchor) <= key(focus) { (anchor, focus) } else { (focus, anchor) };
    if !whole && key(low) == key(high) {
        return Err("select some text first".into());
    }
    let mut out = Vec::new();
    for paragraph in leaf_paragraph(low)..=leaf_paragraph(high) {
        let position = at_paragraph(low, paragraph);
        let length = paragraph_length(core, &position)?;
        let (start, end) = if whole {
            (0, length)
        } else {
            (
                if paragraph == leaf_paragraph(low) { low.scalar_offset as usize } else { 0 },
                if paragraph == leaf_paragraph(high) { high.scalar_offset as usize } else { length },
            )
        };
        out.push(Span { position, start, end });
    }
    Ok(out)
}

/// Turn `fontNames` (font slot to face name) into the `fontIds` the engine
/// takes, keeping the faces of the slots that are not named.
fn resolve_font_names(core: &mut DocumentCore, span: &Span, properties: &str) -> Result<String, String> {
    let mut value = parse_json(properties)?;
    let Some(names) = value.as_object_mut().and_then(|map| map.remove("fontNames")) else {
        return Ok(properties.to_string());
    };
    let names = names.as_object().ok_or("`fontNames` must map a font slot (0-6) to a face name")?;
    let shape = char_properties(core, span)?;
    let id = shape.get("charShapeId").and_then(Value::as_u64).ok_or("the engine reported no character shape")? as usize;
    let mut ids = core.document().doc_info.char_shapes.get(id).ok_or("character shape out of range")?.font_ids;
    for (slot, name) in names {
        let slot: usize = slot.parse().ok().filter(|slot| *slot < 7).ok_or_else(|| format!("`{slot}` is not a font slot (0-6)"))?;
        let name = name.as_str().ok_or("a face name must be a string")?;
        let found = core.find_or_create_font_id_for_lang(slot, name);
        ids[slot] = u16::try_from(found).map_err(|_| format!("no font `{name}` for slot {slot}"))?;
    }
    value["fontIds"] = json!(ids);
    Ok(value.to_string())
}

fn apply_char(core: &mut DocumentCore, span: &Span, properties: &str) -> Result<String, String> {
    let resolved = resolve_font_names(core, span, properties)?;
    let properties = resolved.as_str();
    let p = &span.position;
    if p.cell_path.is_empty() {
        engine(core.apply_char_format_native(p.section as usize, p.paragraph as usize, span.start, span.end, properties))
    } else {
        engine(core.apply_char_format_in_cell_by_path(
            p.section as usize,
            p.paragraph as usize,
            &legacy_path(p),
            span.start,
            span.end,
            properties,
        ))
    }
}

fn apply_para(core: &mut DocumentCore, position: &NativeTextPosition, properties: &str) -> Result<String, String> {
    if position.cell_path.is_empty() {
        engine(core.apply_para_format_native(position.section as usize, position.paragraph as usize, properties))
    } else {
        engine(core.apply_para_format_in_cell_by_path(
            position.section as usize,
            position.paragraph as usize,
            &legacy_path(position),
            properties,
        ))
    }
}

pub(super) fn char_properties(core: &mut DocumentCore, span: &Span) -> Result<Map<String, Value>, String> {
    let p = &span.position;
    let raw = if p.cell_path.is_empty() {
        engine(core.get_char_properties_at_native(p.section as usize, p.paragraph as usize, span.start))?
    } else {
        engine(core.get_cell_char_properties_at_by_path(p.section as usize, p.paragraph as usize, &legacy_path(p), span.start))?
    };
    object(parse_json(&raw)?)
}

pub(super) fn para_properties(core: &DocumentCore, position: &NativeTextPosition) -> Result<Map<String, Value>, String> {
    let raw = if position.cell_path.is_empty() {
        engine(core.get_para_properties_at_native(position.section as usize, position.paragraph as usize))?
    } else {
        engine(core.get_cell_para_properties_at_by_path(
            position.section as usize,
            position.paragraph as usize,
            &legacy_path(position),
        ))?
    };
    object(parse_json(&raw)?)
}

fn object(value: Value) -> Result<Map<String, Value>, String> {
    match value {
        Value::Object(map) => Ok(map),
        other => Err(format!("engine returned {other} where an object was expected")),
    }
}

/// Apply `properties` to every span's characters; the engine reports one result.
fn format_chars(core: &mut DocumentCore, site: &Site, properties: &Value) -> Result<Done, String> {
    let text = properties.to_string();
    let mut last = String::from("{}");
    let mut touched = 0;
    for span in spans(core, site, false)? {
        if span.start >= span.end {
            continue;
        }
        last = apply_char(core, &span, &text)?;
        touched += 1;
    }
    if touched == 0 {
        return Err("select some text first".into());
    }
    Done::json(&last)
}

fn format_paragraphs(core: &mut DocumentCore, site: &Site, properties: &Value) -> Result<Done, String> {
    let text = properties.to_string();
    let mut last = String::from("{}");
    let mut seen = Vec::new();
    for span in spans(core, site, true)? {
        if seen.contains(&span.position) {
            continue;
        }
        last = apply_para(core, &span.position, &text)?;
        seen.push(span.position);
    }
    Done::json(&last)
}

pub(super) fn first_span(core: &DocumentCore, site: &Site) -> Result<Span, String> {
    let mut all = spans(core, site, true)?;
    if all.is_empty() {
        return Err("nothing is selected".into());
    }
    let mut first = all.remove(0);
    if site.block.is_none() && first.start == 0 {
        first.start = site.anchor.scalar_offset.min(site.focus.scalar_offset) as usize;
    }
    Ok(first)
}

fn flag(map: &Map<String, Value>, key: &str) -> bool {
    map.get(key).and_then(Value::as_bool).unwrap_or(false)
}

fn int(map: &Map<String, Value>, key: &str) -> Option<i64> {
    map.get(key).and_then(Value::as_i64)
}

fn list_param<'a>(params: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    params.get(key).and_then(Value::as_str)
}

/// A numbering definition whose first level uses `format` (`^1.` and so on)
/// in number format `number_format`.
fn numbering_levels(format: &str, number_format: u32) -> Value {
    let levels: Vec<Value> = (1..=10)
        .map(|level| {
            let (text, nf) = if level == 1 { (format.to_string(), number_format) } else { (format!("^{level}."), 0) };
            json!({
                "format": text, "numberFormat": nf, "start": 1, "align": 0,
                "useInstWidth": true, "autoIndent": true, "widthAdjust": 0, "textOffset": 50
            })
        })
        .collect();
    json!({ "levels": levels })
}

impl HwpSession {
    fn scale_char_array(&mut self, label: &'static str, key: &'static str, delta: i64, low: i64, high: i64) -> Result<EditResult, String> {
        self.structural(label, move |core, site| {
            let span = first_span(core, site)?;
            let current = char_properties(core, &span)?;
            let values = current
                .get(key)
                .and_then(Value::as_array)
                .ok_or_else(|| format!("the engine reports no `{key}` for this text"))?;
            let next: Vec<Value> = values
                .iter()
                .map(|v| json!((v.as_i64().unwrap_or(0) + delta).clamp(low, high)))
                .collect();
            format_chars(core, site, &json!({ key: next }))
        })
    }

    fn toggle_char_flag(&mut self, label: &'static str, key: &'static str, exclusive: Option<&'static str>) -> Result<EditResult, String> {
        self.structural(label, move |core, site| {
            let span = first_span(core, site)?;
            let current = char_properties(core, &span)?;
            let on = if key == "outline" { int(&current, "outlineType").unwrap_or(0) != 0 } else { flag(&current, key) };
            let mut change = Map::new();
            if key == "outline" {
                change.insert("outlineType".into(), json!(if on { 0 } else { 1 }));
            } else {
                change.insert(key.into(), json!(!on));
                if let (false, Some(other)) = (on, exclusive) {
                    change.insert(other.into(), json!(false));
                }
            }
            format_chars(core, site, &Value::Object(change))
        })
    }

    fn step_line_spacing(&mut self, delta: i64) -> Result<EditResult, String> {
        self.structural(if delta > 0 { "Increase Line Spacing" } else { "Decrease Line Spacing" }, move |core, site| {
            let first = spans(core, site, true)?.into_iter().next().ok_or("nothing is selected")?;
            let current = para_properties(core, &first.position)?;
            let spacing = int(&current, "lineSpacing").unwrap_or(160);
            format_paragraphs(core, site, &json!({ "lineSpacing": (spacing + delta).clamp(50, 500), "lineSpacingType": "Percent" }))
        })
    }

    fn step_level(&mut self, delta: i64) -> Result<EditResult, String> {
        self.structural(if delta > 0 { "Demote One Level" } else { "Promote One Level" }, move |core, site| {
            let first = spans(core, site, true)?.into_iter().next().ok_or("nothing is selected")?;
            let current = para_properties(core, &first.position)?;
            let level = int(&current, "paraLevel").unwrap_or(0);
            format_paragraphs(core, site, &json!({ "paraLevel": (level + delta).clamp(0, 6) }))
        })
    }

    fn toggle_head(&mut self, label: &'static str, head: &'static str) -> Result<EditResult, String> {
        self.structural(label, move |core, site| {
            let first = spans(core, site, true)?.into_iter().next().ok_or("nothing is selected")?;
            let current = para_properties(core, &first.position)?;
            let now = current.get("headType").and_then(Value::as_str).unwrap_or("None");
            let properties = if now == head {
                json!({ "headType": "None" })
            } else if head == "Number" {
                json!({ "headType": "Number", "numberingId": int(&current, "numberingId").filter(|id| *id > 0).unwrap_or(1) })
            } else {
                let bullet = engine(core.create_bullet_native(&json!({ "char": "●" }).to_string(), None))?;
                json!({ "headType": "Bullet", "numberingId": bullet })
            };
            format_paragraphs(core, site, &properties)
        })
    }

    fn apply_bullet_char(&mut self, label: &'static str, bullet: String) -> Result<EditResult, String> {
        self.structural(label, move |core, site| {
            let id = engine(core.create_bullet_native(&json!({ "char": bullet }).to_string(), None))?;
            format_paragraphs(core, site, &json!({ "headType": "Bullet", "numberingId": id }))
        })
    }

    fn apply_numbering_style(&mut self, format: String, number_format: u32) -> Result<EditResult, String> {
        self.structural("Numbering Style", move |core, site| {
            let id = engine(core.set_numbering_native(0, &numbering_levels(&format, number_format).to_string()))?;
            format_paragraphs(core, site, &json!({ "headType": "Number", "numberingId": id }))
        })
    }

    /// Search and replace. `all` replaces every match as one undo step through
    /// the editor; otherwise the next match from the caret is replaced.
    fn find_replace(&mut self, query: &str, replacement: &str, case_sensitive: bool, all: bool) -> Result<EditResult, String> {
        if query.is_empty() {
            return Err("parameter `query` must not be empty".into());
        }
        if all {
            let request = NativeSearchRequest {
                query: query.to_string(),
                case_sensitive,
                max_matches: rhwp::native_host::search::MAX_SEARCH_MATCHES,
                range: None,
            };
            let text = replacement.to_string();
            let (mut result, replaced) = self.run_edit(super::Label::Named("Replace All".into()), move |editor, revision| {
                let done = editor.replace_all_matches(revision, &request, &text)?;
                let summary = json!({
                    "replacedCount": done.replaced_count,
                    "skippedReadOnly": done.skipped_read_only,
                    "omittedContent": done.omitted_content,
                });
                Ok((done.outcome, summary))
            })?;
            result.result = Some(replaced);
            return Ok(result);
        }
        let (query, replacement) = (query.to_string(), replacement.to_string());
        self.structural("Replace", move |core, site| {
            let from = site.focus.clone();
            let (sec, para, off) = (from.section as usize, from.paragraph as usize, from.scalar_offset as usize);
            let found = parse_json(&engine(core.search_text_native(&query, sec, para, off, true, case_sensitive, true))?)?;
            if !found.get("found").and_then(Value::as_bool).unwrap_or(false) {
                return Err(format!("`{query}` was not found after the caret"));
            }
            Done::json(&engine(core.replace_one_native(&query, &replacement, case_sensitive))?)
        })
    }

    fn format_copy(&mut self) -> Result<EditResult, String> {
        let site = self.site()?;
        let mut scratch = self.scratch_core()?;
        let span = first_span(&scratch, &site)?;
        let chars = char_properties(&mut scratch, &span)?;
        let paragraph = para_properties(&scratch, &span.position)?;
        self.painter = Some((chars, paragraph));
        self.result(false, Vec::new())
    }

    fn format_paste(&mut self) -> Result<EditResult, String> {
        let (chars, paragraph) = self.painter.clone().ok_or("copy a format with Format Painter first")?;
        self.structural("Paste Format", move |core, site| {
            let target = if site.block.is_some() || site.anchor != site.focus {
                Some(format_chars(core, site, &Value::Object(char_paint(&chars)))?)
            } else {
                None
            };
            let done = format_paragraphs(core, site, &Value::Object(para_paint(&paragraph)))?;
            Ok(target.unwrap_or(done))
        })
    }

    /// Paragraph styles of the paragraph at the caret: `{currentStyleId, styles:[{id,name}]}`.
    pub fn styles(&self) -> Result<Value, String> {
        let Engine::Edit(editor) = &self.engine else {
            return Err("this document has no editable text position".into());
        };
        let styles = editor
            .paragraph_styles(editor.session().revision(), editor.selection())
            .map_err(super::host_err)?;
        serde_json::to_value(styles).map_err(|err| format!("styles: {err}"))
    }

    /// Run a character, paragraph, list, style, find or painter command, or `None`.
    pub(super) fn execute_format(&mut self, id: &str, params: &Map<String, Value>) -> Option<Result<EditResult, String>> {
        let properties = |key: &str| -> Result<Value, String> {
            params
                .get(key)
                .filter(|v| v.is_object())
                .cloned()
                .ok_or_else(|| format!("parameter `{key}` (an object of properties) is required"))
        };
        let result = match id {
            "format:char-shape" => properties("properties")
                .and_then(|p| self.structural("Character Formatting", move |core, site| format_chars(core, site, &p))),
            "format:para-shape" => properties("properties")
                .and_then(|p| self.structural("Paragraph Formatting", move |core, site| format_paragraphs(core, site, &p))),
            "format:superscript" => self.toggle_char_flag("Superscript", "superscript", Some("subscript")),
            "format:subscript" => self.toggle_char_flag("Subscript", "subscript", Some("superscript")),
            "format:emboss" => self.toggle_char_flag("Emboss", "emboss", Some("engrave")),
            "format:engrave" => self.toggle_char_flag("Engrave", "engrave", Some("emboss")),
            "format:outline" => self.toggle_char_flag("Outline", "outline", None),
            "format:char-ratio-increase" => self.scale_char_array("Widen Characters", "ratios", 5, 50, 200),
            "format:char-ratio-decrease" => self.scale_char_array("Narrow Characters", "ratios", -5, 50, 200),
            "format:char-spacing-increase" => self.scale_char_array("Expand Character Spacing", "spacings", 5, -50, 50),
            "format:char-spacing-decrease" => self.scale_char_array("Condense Character Spacing", "spacings", -5, -50, 50),
            "format:line-spacing" => match params.get("percent").and_then(Value::as_i64) {
                Some(percent) => self.structural("Line Spacing", move |core, site| {
                    format_paragraphs(core, site, &json!({ "lineSpacing": percent.clamp(50, 500), "lineSpacingType": "Percent" }))
                }),
                None => Err("parameter `percent` is required".into()),
            },
            "format:line-spacing-increase" => self.step_line_spacing(10),
            "format:line-spacing-decrease" => self.step_line_spacing(-10),
            "format:level-increase" => self.step_level(1),
            "format:level-decrease" => self.step_level(-1),
            "format:toggle-numbering" => self.toggle_head("Toggle Numbering", "Number"),
            "format:toggle-bullet" => self.toggle_head("Toggle Bullets", "Bullet"),
            "format:apply-bullet" | "format:bullet-shape" => match list_param(params, "char") {
                Some(c) => self.apply_bullet_char("Bullet Style", c.to_string()),
                None => Err("parameter `char` (the bullet character) is required".into()),
            },
            "format:para-num-shape" => match (list_param(params, "format"), params.get("number_format").and_then(Value::as_u64)) {
                (Some(format), Some(number_format)) => self.apply_numbering_style(format.to_string(), number_format as u32),
                _ => Err("parameters `format` (such as ^1.) and `number_format` are required".into()),
            },
            "format:style-dialog" => match params.get("style_id").and_then(Value::as_u64) {
                Some(style_id) => self.execute("format:apply-style", &json!({ "style_id": style_id }).to_string()),
                None => Err("parameter `style_id` is required".into()),
            },
            "edit:find-replace" => match (list_param(params, "query"), list_param(params, "replacement")) {
                (Some(query), Some(replacement)) => self.find_replace(
                    query,
                    replacement,
                    params.get("case_sensitive").and_then(Value::as_bool).unwrap_or(false),
                    params.get("all").and_then(Value::as_bool).unwrap_or(false),
                ),
                _ => Err("parameters `query` and `replacement` are required".into()),
            },
            "edit:format-copy" => self.format_copy(),
            "edit:format-paste" => self.format_paste(),
            _ => return None,
        };
        Some(result)
    }
}

/// The character properties the painter carries over.
fn char_paint(source: &Map<String, Value>) -> Map<String, Value> {
    const KEYS: [&str; 20] = [
        "bold", "italic", "underline", "strikethrough", "fontSize", "fontName", "textColor", "shadeColor",
        "underlineType", "underlineColor", "outlineType", "shadowType", "subscript", "superscript", "emboss",
        "engrave", "ratios", "spacings", "relativeSizes", "charOffsets",
    ];
    source.iter().filter(|(k, _)| KEYS.contains(&k.as_str())).map(|(k, v)| (k.clone(), v.clone())).collect()
}

fn para_paint(source: &Map<String, Value>) -> Map<String, Value> {
    const KEYS: [&str; 10] = [
        "alignment", "lineSpacing", "lineSpacingType", "indent", "marginLeft", "marginRight", "spacingBefore",
        "spacingAfter", "headType", "paraLevel",
    ];
    source.iter().filter(|(k, _)| KEYS.contains(&k.as_str())).map(|(k, v)| (k.clone(), v.clone())).collect()
}
