//! Commands rhwp exposes that the HWP command catalog has no row for:
//! replace all, master pages, memo replies, bookmark management, numbering
//! restart, nested tables, table fitting and widths, ruby and character
//! overlap. The Lisp side reaches them through `ui.*` rows.

use rhwp::document_core::native_interaction::{NativeCellPathEntry, NativeTextPosition};
use serde_json::{json, Map, Value};

use super::insert::{ensure_spare_paragraph, typable_caret};
use super::ops::{legacy_path, parse_json, Done, Site};
use super::story::{Story, StoryKind};
use super::{EditResult, HwpSession};

fn engine<T>(result: Result<T, rhwp::HwpError>) -> Result<T, String> {
    result.map_err(|err| err.to_string())
}

fn text<'a>(params: &'a Map<String, Value>, key: &str) -> Result<&'a str, String> {
    params
        .get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| format!("parameter `{key}` is required"))
}

fn number(params: &Map<String, Value>, key: &str, default: u64) -> Result<u64, String> {
    match params.get(key) {
        None => Ok(default),
        Some(value) => value.as_u64().ok_or_else(|| format!("parameter `{key}` must be a non-negative number")),
    }
}

/// A bookmark of the document: where it is, found by name.
struct BookmarkAt {
    section: usize,
    para: usize,
    control: usize,
}

fn find_bookmark(list: &Value, name: &str) -> Result<BookmarkAt, String> {
    let item = list
        .as_array()
        .and_then(|items| items.iter().find(|b| b.get("name").and_then(Value::as_str) == Some(name)))
        .ok_or_else(|| format!("no bookmark named `{name}`"))?;
    let at = |key: &str| {
        item.get(key)
            .and_then(Value::as_u64)
            .map(|v| v as usize)
            .ok_or_else(|| format!("bookmark `{name}` lacks `{key}`"))
    };
    Ok(BookmarkAt { section: at("sec")?, para: at("para")?, control: at("ctrlIdx")? })
}

/// Insert a composed control (ruby, overlap) at the caret, then move the
/// caret to a paragraph body typing accepts, since the host paragraph now
/// carries a control.
fn compose_at_caret(
    session: &mut HwpSession,
    label: &str,
    json: String,
    ruby: bool,
) -> Result<EditResult, String> {
    session.structural(label, move |core, site| {
        let p = &site.focus;
        if !p.cell_path.is_empty() {
            return Err("ruby and character overlap go in body text, not in a table cell".into());
        }
        let (section, para, off) = (p.section as usize, p.paragraph as usize, p.scalar_offset as usize);
        ensure_spare_paragraph(core, section, para)?;
        let raw = if ruby {
            engine(core.insert_ruby_native(section, para, off, &json))?
        } else {
            engine(core.insert_char_overlap_native(section, para, off, &json))?
        };
        let done = Done::json(&raw)?;
        Ok(match typable_caret(core, section, para) {
            Some(caret) => done.at(caret),
            None => done,
        })
    })
}

impl HwpSession {
    fn answer(&mut self, mut result: EditResult, value: Value) -> EditResult {
        result.result = Some(value);
        result
    }

    /// Run one of these commands, or `None` when `id` is not one.
    pub(super) fn execute_extra(&mut self, id: &str, params: &Map<String, Value>) -> Option<Result<EditResult, String>> {
        let result = match id {
            "edit:replace-all" => (|| {
                let query = text(params, "query")?.to_string();
                let replacement = params.get("replacement").and_then(Value::as_str).unwrap_or("").to_string();
                let case = params.get("case_sensitive").and_then(Value::as_bool).unwrap_or(false);
                self.structural("Replace All", move |core, _| {
                    Done::json(&engine(core.replace_all_native(&query, &replacement, case))?)
                })
            })(),
            "page:master-list" => (|| {
                let section = self.selection().focus.section as usize;
                let listed = parse_json(&engine(self.core().get_master_pages_native(section))?)?;
                let state = self.result(false, Vec::new())?;
                Ok(self.answer(state, listed))
            })(),
            "page:master-create" => (|| {
                let options = match params.get("kind").and_then(Value::as_str).unwrap_or("both") {
                    "both" => json!({"applyTo": 0}),
                    "even" => json!({"applyTo": 1}),
                    "odd" => json!({"applyTo": 2}),
                    "last" => json!({"kind": "last"}),
                    "page" => json!({"kind": "page", "pageNumber": number(params, "page_number", 2)?}),
                    other => return Err(format!("unknown master page kind `{other}`")),
                };
                let mut options = options;
                if let Some(map) = options.as_object_mut() {
                    for key in ["overlap", "front"] {
                        if let Some(flag) = params.get(key).and_then(Value::as_bool) {
                            map.insert(key.into(), Value::Bool(flag));
                        }
                    }
                }
                let options = options.to_string();
                let section = self.selection().focus.section as usize;
                let created = self.structural("Create Master Page", move |core, _| {
                    Done::json(&engine(core.create_master_page_native(section, &options))?)
                })?;
                let apply_to = created
                    .result
                    .as_ref()
                    .and_then(|v| v.get("applyTo"))
                    .and_then(Value::as_u64)
                    .ok_or("the engine did not say which master page it created")? as u8;
                self.enter_master_page(section, apply_to)
            })(),
            "page:master-edit" => (|| {
                let page = self.caret_page()?;
                let target = parse_json(&engine(self.core().get_master_page_edit_target_native(page))?)?;
                if target.get("found").and_then(Value::as_bool) != Some(true) {
                    return Err("this section has no master page; create one first".into());
                }
                let section = target.get("sectionIndex").and_then(Value::as_u64).ok_or("no section for the master page")? as usize;
                let apply_to = target.get("applyTo").and_then(Value::as_u64).ok_or("no master page slot")? as u8;
                self.enter_master_page(section, apply_to)
            })(),
            "page:master-delete" => (|| {
                let section = self.selection().focus.section as usize;
                let apply_to = u8::try_from(number(params, "apply_to", 16)?)
                    .map_err(|_| "parameter `apply_to` is out of range".to_string())?;
                self.story = None;
                self.structural("Delete Master Page", move |core, _| {
                    Done::json(&engine(core.delete_master_page_native(section, apply_to))?)
                })
            })(),
            "insert:memo-reply" => (|| {
                let parent = u32::try_from(number(params, "parent", 0)?).map_err(|_| "parameter `parent` is too large".to_string())?;
                let memo = json!({
                    "author": params.get("author").and_then(Value::as_str).unwrap_or(""),
                    "text": text(params, "text")?,
                })
                .to_string();
                self.structural("Reply to Memo", move |core, _| {
                    let raw = core.insert_memo_reply_json_native(parent, &memo).map_err(|err| err.message)?;
                    Done::json(&raw)
                })
            })(),
            "insert:bookmark-list" => (|| {
                let listed = parse_json(&engine(self.core().get_bookmarks_native())?)?;
                let state = self.result(false, Vec::new())?;
                Ok(self.answer(state, listed))
            })(),
            "insert:bookmark-rename" => (|| {
                let name = text(params, "name")?.to_string();
                let new_name = text(params, "new_name")?.to_string();
                let at = find_bookmark(&parse_json(&engine(self.core().get_bookmarks_native())?)?, &name)?;
                self.structural("Rename Bookmark", move |core, _| {
                    Done::json(&engine(core.rename_bookmark_native(at.section, at.para, at.control, &new_name))?)
                })
            })(),
            "insert:bookmark-delete" => (|| {
                let name = text(params, "name")?.to_string();
                let at = find_bookmark(&parse_json(&engine(self.core().get_bookmarks_native())?)?, &name)?;
                self.structural("Delete Bookmark", move |core, _| {
                    Done::json(&engine(core.delete_bookmark_native(at.section, at.para, at.control))?)
                })
            })(),
            "format:numbering-restart" => (|| {
                let mode = u8::try_from(number(params, "mode", 0)?)
                    .ok()
                    .filter(|m| *m <= 2)
                    .ok_or("parameter `mode` is 0 (continue), 1 (continue previous list) or 2 (restart)")?;
                let start = u32::try_from(number(params, "start", 1)?).map_err(|_| "parameter `start` is too large".to_string())?;
                self.structural("Numbering Restart", move |core, site| {
                    let p = &site.focus;
                    if !p.cell_path.is_empty() {
                        return Err("numbering restart applies to body paragraphs, not table cells".into());
                    }
                    Done::json(&engine(core.set_numbering_restart_native(p.section as usize, p.paragraph as usize, mode, start))?)
                })
            })(),
            "table:nested-create" => (|| {
                let rows = u16::try_from(number(params, "rows", 2)?).map_err(|_| "parameter `rows` is too large".to_string())?;
                let columns = u16::try_from(number(params, "columns", 2)?).map_err(|_| "parameter `columns` is too large".to_string())?;
                self.structural("Insert Table in Cell", move |core, site| {
                    let p = &site.focus;
                    if p.cell_path.is_empty() {
                        return Err("the caret is not in a table cell; use Insert Table for body text".into());
                    }
                    let raw = engine(core.create_table_in_cell_by_path_native(
                        p.section as usize,
                        p.paragraph as usize,
                        &legacy_path(p),
                        p.scalar_offset as usize,
                        rows,
                        columns,
                        None,
                        None,
                        false,
                    ))?;
                    let done = Done::json(&raw)?;
                    let entries = done
                        .value
                        .get("cellPath")
                        .and_then(Value::as_array)
                        .ok_or_else(|| format!("engine answer lacks `cellPath`: {raw}"))?;
                    let entry = |e: &Value| -> Result<NativeCellPathEntry, String> {
                        let at = |key: &str| {
                            e.get(key).and_then(Value::as_u64).map(|v| v as u32).ok_or_else(|| format!("cell path entry lacks `{key}`: {e}"))
                        };
                        Ok(NativeCellPathEntry { control: at("controlIndex")?, cell: at("cellIndex")?, paragraph: at("cellParaIndex")? })
                    };
                    let cell_path = entries.iter().map(entry).collect::<Result<Vec<_>, _>>()?;
                    Ok(done.at(NativeTextPosition { cell_path, scalar_offset: 0, ..site.focus.clone() }))
                })
            })(),
            "table:fit-page" => (|| {
                self.structural("Fit Table to Page", |core, site| {
                    let (section, parent, control) = Self::top_table(site)?;
                    Done::json(&engine(core.fit_table_to_page_native(section, parent, control))?)
                })
            })(),
            "table:column-widths" => (|| {
                let widths: Vec<u32> = params
                    .get("widths")
                    .and_then(Value::as_array)
                    .ok_or("parameter `widths` (one HWPUNIT width per column) is required")?
                    .iter()
                    .map(|w| w.as_u64().and_then(|w| u32::try_from(w).ok()).ok_or_else(|| "every width must be a positive number".to_string()))
                    .collect::<Result<_, _>>()?;
                self.structural("Table Column Widths", move |core, site| {
                    let (section, parent, control) = Self::top_table(site)?;
                    Done::json(&engine(core.set_table_column_widths_native(section, parent, control, widths))?)
                })
            })(),
            "insert:ruby" => (|| {
                let value = json!({
                    "mainText": text(params, "main")?,
                    "rubyText": text(params, "ruby")?,
                    "below": params.get("below").and_then(Value::as_bool).unwrap_or(false),
                    "styleId": Value::Null,
                });
                compose_at_caret(self, "Insert Ruby", value.to_string(), true)
            })(),
            "insert:char-overlap" => (|| {
                let value = json!({
                    "text": text(params, "text")?,
                    "shape": number(params, "shape", 0)?,
                    "innerSize": params.get("inner_size").and_then(Value::as_i64).unwrap_or(0),
                    "overlap": params.get("overlap").and_then(Value::as_bool).unwrap_or(false),
                });
                compose_at_caret(self, "Insert Character Overlap", value.to_string(), false)
            })(),
            _ => return None,
        };
        Some(result)
    }

    /// The section, host paragraph and control of the table that holds the
    /// caret, when it sits directly in the body.
    fn top_table(site: &Site) -> Result<(usize, usize, usize), String> {
        let first = site.focus.cell_path.first().ok_or("the caret is not in a table")?;
        Ok((site.focus.section as usize, site.focus.paragraph as usize, first.control as usize))
    }

    fn enter_master_page(&mut self, section: usize, apply_to: u8) -> Result<EditResult, String> {
        let kind = StoryKind::HeaderFooter { section, header: true, apply_to };
        let paragraphs = kind.paragraphs(self.core()).ok_or("the master page was not found")?;
        let last = paragraphs.len().saturating_sub(1);
        let page = self.caret_page()? as i32;
        let story = Story::new(kind, page);
        let end = story.length(self.core(), last);
        self.story_set(story, (last, end))
    }
}
