//! The values the properties pane shows: character and paragraph shape at the
//! caret, the table cell, the selected object, the page and the document.

use rhwp::document_core::native_interaction::NativeTextPosition;
use rhwp::model::control::Control;
use rhwp::DocumentCore;
use serde_json::{json, Map, Value};

use super::format::{char_properties, first_span, para_properties};
use super::ops::{parse_json, Site, TableTarget};
use super::{paragraph_at, HwpSession};

const SCRIPTS: [(&str, &str); 7] = [
    ("Korean", "ko"),
    ("Latin", "en"),
    ("Hanja", "zh"),
    ("Japanese", "ja"),
    ("Other", ""),
    ("Symbol", ""),
    ("User", ""),
];

/// The font slot (language category) of a character, as HWP files fonts by
/// script: Hangul, Latin, Hanja, Japanese kana or other.
fn script_slot(c: char) -> usize {
    match c as u32 {
        0xAC00..=0xD7A3 | 0x1100..=0x11FF | 0x3130..=0x318F => 0,
        0x4E00..=0x9FFF | 0x3400..=0x4DBF | 0xF900..=0xFAFF => 2,
        0x3040..=0x30FF | 0x31F0..=0x31FF => 3,
        _ if c.is_alphanumeric() || c.is_ascii_punctuation() || c.is_whitespace() => 1,
        _ => 4,
    }
}

/// The script of the character at `offset` of the paragraph (or the one
/// before it at the end of the text): its font slot, name and language.
fn script_at(core: &DocumentCore, position: &NativeTextPosition, offset: usize) -> Value {
    let text = paragraph_at(core, position).map(|p| p.text.clone()).unwrap_or_default();
    let under = text.chars().nth(offset).or_else(|| offset.checked_sub(1).and_then(|before| text.chars().nth(before)));
    let slot = under.map_or(0, script_slot);
    let (name, lang) = SCRIPTS[slot];
    json!({ "slot": slot, "name": name, "lang": lang })
}

fn u32_at(data: &[u8], at: usize) -> Option<usize> {
    let bytes: [u8; 4] = data.get(at..at + 4)?.try_into().ok()?;
    Some(u32::from_le_bytes(bytes) as usize)
}

/// Strings of an OLE property set (`HwpSummaryInformation`) by property id.
fn summary_strings(data: &[u8]) -> Map<String, Value> {
    const NAMES: [(usize, &str); 6] = [(2, "title"), (3, "subject"), (4, "author"), (5, "keywords"), (6, "comments"), (8, "lastAuthor")];
    let mut out = Map::new();
    let Some(section) = u32_at(data, 44) else { return out };
    let Some(count) = u32_at(data, section + 4) else { return out };
    for index in 0..count.min(64) {
        let (Some(pid), Some(offset)) = (u32_at(data, section + 8 + index * 8), u32_at(data, section + 12 + index * 8)) else {
            continue;
        };
        let Some((_, name)) = NAMES.iter().find(|(id, _)| *id == pid) else { continue };
        let at = section + offset;
        let (Some(kind), Some(length)) = (u32_at(data, at), u32_at(data, at + 4)) else { continue };
        let text = match kind {
            0x1f => data.get(at + 8..at + 8 + length * 2).map(|raw| {
                let units: Vec<u16> = raw.chunks_exact(2).map(|pair| u16::from_le_bytes([pair[0], pair[1]])).collect();
                String::from_utf16_lossy(&units)
            }),
            0x1e => data.get(at + 8..at + 8 + length).map(|raw| String::from_utf8_lossy(raw).into_owned()),
            _ => None,
        };
        if let Some(text) = text {
            out.insert((*name).to_string(), json!(text.trim_end_matches('\0')));
        }
    }
    out
}

fn column_definition(core: &DocumentCore, section: usize) -> Value {
    let columns = core.document().sections.get(section).and_then(|s| {
        s.paragraphs.iter().flat_map(|p| p.controls.iter()).find_map(|control| match control {
            Control::ColumnDef(def) => Some(def),
            _ => None,
        })
    });
    match columns {
        Some(def) => json!({ "count": def.column_count, "sameWidth": def.same_width, "spacing": def.spacing }),
        None => json!({ "count": 1, "sameWidth": true, "spacing": 0 }),
    }
}

impl HwpSession {
    /// Everything the properties pane shows, in one pass over one copy of
    /// the document: `char`, `para`, `script`, `cell`, `table`, `object`,
    /// `page`, `columns` and `document`.
    pub fn properties_info(&self) -> Result<Value, String> {
        let mut core = self.scratch_core()?;
        let mut out = Map::new();
        out.insert("document".into(), self.document_summary(&core)?);
        if let Ok(site) = self.site() {
            self.caret_properties(&mut core, &site, &mut out)?;
            out.insert("page".into(), self.page_setup_info()?);
            out.insert("columns".into(), column_definition(&core, site.focus.section as usize));
        }
        out.insert("object".into(), self.selected_object_info(&mut core)?);
        Ok(Value::Object(out))
    }

    /// The script (font slot and language) at the caret; cheap enough for the mode line.
    pub fn caret_language(&self) -> Result<Value, String> {
        let site = self.site()?;
        Ok(script_at(self.core(), &site.focus, site.focus.scalar_offset as usize))
    }

    fn caret_properties(&self, core: &mut DocumentCore, site: &Site, out: &mut Map<String, Value>) -> Result<(), String> {
        let span = first_span(core, site)?;
        let mut shape = char_properties(core, &span)?;
        shape.insert("script".into(), script_at(core, &span.position, span.start));
        out.insert("char".into(), Value::Object(shape));
        out.insert("para".into(), Value::Object(para_properties(core, &span.position)?));
        if site.focus.cell_path.is_empty() {
            return Ok(());
        }
        let target = TableTarget::of(core, site)?;
        let cell = core
            .get_cell_properties_by_cell_path_native(target.section, target.parent, &target.path, target.cell)
            .map_err(|err| err.to_string())?;
        out.insert("cell".into(), parse_json(&cell)?);
        let table = core
            .get_table_properties_by_path_native(target.section, target.parent, &target.path)
            .map_err(|err| err.to_string())?;
        out.insert("table".into(), parse_json(&table)?);
        Ok(())
    }

    fn document_summary(&self, core: &DocumentCore) -> Result<Value, String> {
        let mut summary = match parse_json(&self.info())? {
            Value::Object(map) => map,
            other => return Err(format!("document info is {other}, not an object")),
        };
        summary.insert("format".into(), json!(if matches!(self.format, super::SaveFormat::Hwp) { "hwp" } else { "hwpx" }));
        if let Some((_, data)) = core.document().extra_streams.iter().find(|(name, _)| name.contains("HwpSummaryInformation")) {
            summary.extend(summary_strings(data));
        }
        Ok(Value::Object(summary))
    }
}
