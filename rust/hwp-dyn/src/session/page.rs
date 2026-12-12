//! Page and section commands: page setup, headers and footers, columns,
//! breaks, page numbers and hiding.

use rhwp::model::control::PageHide;
use serde_json::{json, Map, Value};

use super::ops::{legacy_path, parse_json, Done};
use super::{EditResult, HwpSession};

fn engine<T>(result: Result<T, rhwp::HwpError>) -> Result<T, String> {
    result.map_err(|err| err.to_string())
}

fn bool_param(params: &Map<String, Value>, key: &str) -> bool {
    params.get(key).and_then(Value::as_bool).unwrap_or(false)
}

fn u8_param(params: &Map<String, Value>, key: &str, default: u8) -> Result<u8, String> {
    match params.get(key) {
        None => Ok(default),
        Some(value) => value
            .as_u64()
            .and_then(|v| u8::try_from(v).ok())
            .ok_or_else(|| format!("parameter `{key}` must be a small non-negative number")),
    }
}

/// `header` or `footer` from the `which` parameter.
fn is_header(params: &Map<String, Value>) -> Result<bool, String> {
    match params.get("which").and_then(Value::as_str).unwrap_or("header") {
        "header" => Ok(true),
        "footer" => Ok(false),
        other => Err(format!("parameter `which` must be header or footer, not `{other}`")),
    }
}

fn hide_flags(params: &Map<String, Value>) -> PageHide {
    let flags: Vec<&str> = params
        .get("flags")
        .and_then(Value::as_array)
        .map(|list| list.iter().filter_map(Value::as_str).collect())
        .unwrap_or_default();
    PageHide {
        hide_header: flags.contains(&"header"),
        hide_footer: flags.contains(&"footer"),
        hide_master_page: flags.contains(&"master-page"),
        hide_border: flags.contains(&"border"),
        hide_fill: flags.contains(&"fill"),
        hide_page_num: flags.contains(&"page-number"),
    }
}

impl HwpSession {
    /// Page setup of the caret's section, in HWPUNIT, as JSON.
    pub fn page_setup_info(&self) -> Result<Value, String> {
        let section = self.selection().focus.section;
        let setup = self
            .session()
            .page_setup(self.session().revision(), None, Some(section))
            .map_err(super::host_err)?;
        serde_json::to_value(setup.settings).map_err(|err| format!("page setup: {err}"))
    }

    fn set_columns(&mut self, label: &str, count: u16, kind: u8, same_width: bool, spacing: i16) -> Result<EditResult, String> {
        self.structural(label, move |core, site| {
            Done::json(&engine(core.set_column_def_native(site.focus.section as usize, count, kind, same_width, spacing))?)
        })
    }

    /// Run a page or section command, or `None` when `id` is not one.
    pub(super) fn execute_page(&mut self, id: &str, params: &Map<String, Value>) -> Option<Result<EditResult, String>> {
        let result = match id {
            "page:setup" => (|| {
                let Some(Value::Object(changes)) = params.get("settings") else {
                    return Err("parameter `settings` (page setup values) is required".to_string());
                };
                let mut settings = match self.page_setup_info()? {
                    Value::Object(map) => map,
                    other => return Err(format!("page setup is {other}, not an object")),
                };
                for (key, value) in changes {
                    settings.insert(key.clone(), value.clone());
                }
                let section = self.selection().focus.section;
                let command = serde_json::from_value(json!({
                    "command": "setPageSetup", "section": section, "settings": settings,
                }))
                .map_err(|err| format!("page setup: {err}"))?;
                self.native("Page Setup", command)
            })(),
            "page:page-border" => match params.get("properties").filter(|v| v.is_object()) {
                Some(props) => {
                    let props = props.to_string();
                    self.structural("Page Borders", move |core, site| {
                        Done::json(&engine(core.set_page_border_fill_native(site.focus.section as usize, &props))?)
                    })
                }
                None => Err("parameter `properties` (border and fill settings) is required".into()),
            },
            "page:section-settings" => match params.get("properties").filter(|v| v.is_object()) {
                Some(props) => {
                    let props = props.to_string();
                    self.structural("Section Settings", move |core, site| {
                        Done::json(&engine(core.set_section_def_native(site.focus.section as usize, &props))?)
                    })
                }
                None => Err("parameter `properties` (section settings) is required".into()),
            },
            "page:header-create" | "page:footer-create" => (|| {
                let header = id == "page:header-create";
                let apply_to = u8_param(params, "apply_to", 0)?;
                let text = params.get("text").and_then(Value::as_str).unwrap_or("").to_string();
                self.structural(if header { "Create Header" } else { "Create Footer" }, move |core, site| {
                    let section = site.focus.section as usize;
                    let host = site.focus.paragraph as usize;
                    if site.focus.cell_path.is_empty() {
                        super::insert::ensure_spare_paragraph(core, section, host)?;
                    }
                    let raw = engine(core.create_header_footer_native(section, header, apply_to))?;
                    if !text.is_empty() {
                        engine(core.insert_text_in_header_footer_native(section, header, apply_to, 0, 0, &text))?;
                    }
                    let done = Done::json(&raw)?;
                    Ok(match super::insert::typable_caret(core, section, host) {
                        Some(caret) => done.at(caret),
                        None => done,
                    })
                })
            })(),
            "page:headerfooter-delete" => (|| {
                let header = is_header(params)?;
                let apply_to = u8_param(params, "apply_to", 0)?;
                self.structural("Delete Header/Footer", move |core, site| {
                    Done::json(&engine(core.delete_header_footer_native(site.focus.section as usize, header, apply_to))?)
                })
            })(),
            "page:new-page-num" => (|| {
                let start = u16::try_from(params.get("start").and_then(Value::as_u64).ok_or("parameter `start` is required")?)
                    .map_err(|_| "parameter `start` is too large".to_string())?;
                self.structural("Restart Page Numbering", move |core, site| {
                    let p = &site.focus;
                    if !p.cell_path.is_empty() {
                        return Err("page numbering cannot restart inside a table cell".into());
                    }
                    Done::json(&engine(core.insert_new_number_native(p.section as usize, p.paragraph as usize, p.scalar_offset as usize, start))?)
                })
            })(),
            "page:hide-headerfooter" => (|| {
                let header = is_header(params)?;
                let page = self.caret_page()?;
                self.structural("Hide Header/Footer", move |core, _| Done::json(&engine(core.toggle_hide_header_footer_native(page, header))?))
            })(),
            "page:hide-current" => {
                let flags = hide_flags(params);
                match self.caret_page() {
                    Ok(page) => self.structural("Hide on Current Page", move |core, site| {
                        let p = &site.focus;
                        Done::json(&engine(core.set_page_hide_on_page_native(
                            page,
                            p.paragraph as usize,
                            &legacy_path(p),
                            p.scalar_offset as usize,
                            flags,
                        ))?)
                    }),
                    Err(err) => Err(err),
                }
            }
            "page:hide" => {
                let f = hide_flags(params);
                self.structural("Hide", move |core, site| {
                    let p = &site.focus;
                    Done::json(&engine(core.set_page_hide_native(
                        p.section as usize,
                        p.paragraph as usize,
                        f.hide_header,
                        f.hide_footer,
                        f.hide_master_page,
                        f.hide_border,
                        f.hide_fill,
                        f.hide_page_num,
                    ))?)
                })
            }
            "page:insert-field-pagenum" | "page:insert-field-totalpage" | "page:insert-field-filename" => (|| {
                let field_type = match id {
                    "page:insert-field-pagenum" => 1,
                    "page:insert-field-totalpage" => 2,
                    _ => 3,
                };
                let header = is_header(params)?;
                let apply_to = u8_param(params, "apply_to", 0)?;
                self.structural("Insert Header/Footer Field", move |core, site| {
                    let section = site.focus.section as usize;
                    let info = parse_json(&engine(core.get_header_footer_native(section, header, apply_to))?)?;
                    if !info.get("exists").and_then(Value::as_bool).unwrap_or(false) {
                        return Err(format!("this section has no {}; create one first", if header { "header" } else { "footer" }));
                    }
                    let end = info.get("text").and_then(Value::as_str).map_or(0, |t| t.chars().count());
                    Done::json(&engine(core.insert_field_in_hf_native(section, header, apply_to, 0, end, field_type))?)
                })
            })(),
            "page:apply-hf-template" => (|| {
                let header = is_header(params)?;
                let apply_to = u8_param(params, "apply_to", 0)?;
                let template = u8_param(params, "template_id", 0)?;
                self.structural("Header/Footer Template", move |core, site| {
                    Done::json(&engine(core.apply_hf_template_native(site.focus.section as usize, header, apply_to, template))?)
                })
            })(),
            "page:break" => self.structural("Page Break", |core, site| {
                let p = &site.focus;
                if !p.cell_path.is_empty() {
                    return Err("a page break cannot go inside a table cell".into());
                }
                Done::json(&engine(core.insert_page_break_native(p.section as usize, p.paragraph as usize, p.scalar_offset as usize))?)
            }),
            "page:column-break" => self.structural("Column Break", |core, site| {
                let p = &site.focus;
                if !p.cell_path.is_empty() {
                    return Err("a column break cannot go inside a table cell".into());
                }
                let done = Done::json(&engine(core.insert_column_break_native(p.section as usize, p.paragraph as usize, p.scalar_offset as usize))?)?;
                // The new paragraph is where the caret belongs; with no column
                // or page left to hold it the caret stays where it was.
                let next = super::body(p.section, p.paragraph + 1, 0);
                Ok(if core.native_caret_rect(&next).is_ok() { done.at(next) } else { done })
            }),
            "page:col-1" => self.set_columns("One Column", 1, 0, true, 0),
            "page:col-2" => self.set_columns("Two Columns", 2, 0, true, 850),
            "page:col-3" => self.set_columns("Three Columns", 3, 0, true, 850),
            "page:col-settings" => (|| {
                let count = u16::try_from(params.get("count").and_then(Value::as_u64).ok_or("parameter `count` is required")?)
                    .map_err(|_| "parameter `count` is too large".to_string())?;
                let kind = u8_param(params, "type", 0)?;
                let spacing = params.get("spacing").and_then(Value::as_i64).unwrap_or(850);
                let spacing = i16::try_from(spacing).map_err(|_| "parameter `spacing` is out of range".to_string())?;
                self.set_columns("Column Settings", count, kind, !params.contains_key("same_width") || bool_param(params, "same_width"), spacing)
            })(),
            _ => return None,
        };
        Some(result)
    }
}
