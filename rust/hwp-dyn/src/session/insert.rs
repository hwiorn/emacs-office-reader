//! Insert commands: links, notes, fields, bookmarks, memos, pictures, text
//! boxes, and the commands that act on a selected object.

use rhwp::document_core::native_interaction::NativeTextPosition;
use rhwp::document_core::hyperlink::{HyperlinkInfo, HyperlinkTarget};
use rhwp::model::control::Control;
use rhwp::model::shape::ShapeObject;
use rhwp::DocumentCore;
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};

use super::ops::{legacy_path, parse_json, Done, Site};
use super::{EditResult, HwpSession, Label};

fn engine<T>(result: Result<T, rhwp::HwpError>) -> Result<T, String> {
    result.map_err(|err| err.to_string())
}

/// A control in a body paragraph that commands can act on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ObjectRef {
    pub section: usize,
    pub paragraph: usize,
    pub control: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    Picture,
    Shape,
    Equation,
    Table,
    Chart,
}

impl Kind {
    fn name(self) -> &'static str {
        match self {
            Self::Picture => "picture",
            Self::Shape => "shape",
            Self::Equation => "equation",
            Self::Table => "table",
            Self::Chart => "chart",
        }
    }
}

fn kind_of(control: &Control) -> Option<Kind> {
    match control {
        Control::Picture(_) => Some(Kind::Picture),
        Control::Equation(_) => Some(Kind::Equation),
        Control::Table(_) => Some(Kind::Table),
        Control::Shape(shape) => Some(if matches!(**shape, ShapeObject::Chart(_)) { Kind::Chart } else { Kind::Shape }),
        _ => None,
    }
}

fn kind_at(core: &DocumentCore, object: ObjectRef) -> Result<Kind, String> {
    let control = core
        .document()
        .sections
        .get(object.section)
        .and_then(|s| s.paragraphs.get(object.paragraph))
        .and_then(|p| p.controls.get(object.control))
        .ok_or("the selected object no longer exists")?;
    kind_of(control).ok_or_else(|| "the selected control is not an object".to_string())
}

pub(super) fn hyperlink_target(position: &NativeTextPosition) -> HyperlinkTarget {
    HyperlinkTarget {
        section: position.section as usize,
        para: position.paragraph as usize,
        cell_path: legacy_path(position),
    }
}

/// The paragraph range a link, memo or similar covers: the selection, or
/// the caret alone.
fn selected_range(site: &Site) -> Result<(usize, usize), String> {
    let (a, f) = (&site.anchor, &site.focus);
    if !(a.section == f.section && a.paragraph == f.paragraph && a.cell_path == f.cell_path) {
        return Err("the selection must stay within one paragraph".into());
    }
    let (start, end) = (a.scalar_offset.min(f.scalar_offset), a.scalar_offset.max(f.scalar_offset));
    Ok((start as usize, end as usize))
}

/// Whether a body paragraph other than `para` can still hold the caret.
fn has_other_editable_paragraph(core: &DocumentCore, sec: usize, para: usize) -> bool {
    (0..core.document().sections[sec].paragraphs.len())
        .filter(|other| *other != para)
        .any(|other| super::editable(core, &super::body(sec as u32, other as u32, 0)))
}

/// rhwp's editor cannot hold a caret in a paragraph that carries a note or an
/// inline object; keep another paragraph so the caret has somewhere to go.
/// A caret position in a paragraph other than `host` that body typing accepts
/// (it carries no control but the section and column definitions), searching
/// after `host` first.
pub(super) fn typable_caret(core: &DocumentCore, section: usize, host: usize) -> Option<NativeTextPosition> {
    let paragraphs = &core.document().sections.get(section)?.paragraphs;
    (host + 1..paragraphs.len()).chain(0..host).find_map(|index| {
        let paragraph = &paragraphs[index];
        let plain = paragraph.controls.iter().all(|c| matches!(c, Control::SectionDef(_) | Control::ColumnDef(_)));
        let position = NativeTextPosition {
            section: section as u32,
            paragraph: index as u32,
            scalar_offset: paragraph.text.chars().count() as u32,
            cell_path: Vec::new(),
        };
        (plain && core.validate_native_text_position(&position).is_ok()).then_some(position)
    })
}

pub(super) fn ensure_spare_paragraph(core: &mut DocumentCore, sec: usize, para: usize) -> Result<(), String> {
    if has_other_editable_paragraph(core, sec, para) {
        return Ok(());
    }
    let length = core.document().sections[sec].paragraphs[para].text.chars().count();
    engine(core.split_paragraph_native(sec, para, length, None)).map(|_| ())
}

fn str_param<'a>(params: &'a Map<String, Value>, key: &str) -> Result<&'a str, String> {
    params
        .get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| format!("parameter `{key}` is required"))
}

impl HwpSession {
    /// Every object in the body paragraphs: kind, address and page.
    pub fn objects(&self) -> Result<Vec<Value>, String> {
        let mut core = self.scratch_core()?;
        let mut found = Vec::new();
        for (s, section) in core.document().sections.iter().enumerate() {
            for (p, paragraph) in section.paragraphs.iter().enumerate() {
                for (c, control) in paragraph.controls.iter().enumerate() {
                    let Some(kind) = kind_of(control) else { continue };
                    found.push((kind, s, p, c));
                }
            }
        }
        let mut out = Vec::new();
        for (kind, s, p, c) in found {
            let page = core.pages_covering_paragraphs(&[(s, p)]).and_then(|pages| pages.first().copied());
            out.push(json!({ "kind": kind.name(), "section": s, "paragraph": p, "control": c, "page": page }));
        }
        Ok(out)
    }

    pub fn select_object(&mut self, object: Option<ObjectRef>) -> Result<(), String> {
        if let Some(object) = object {
            kind_at(self.core(), object)?;
        }
        self.object = object;
        Ok(())
    }

    /// The object of `params["object"]`, else the selected one.
    fn target_object(&self, params: &Map<String, Value>) -> Result<ObjectRef, String> {
        match params.get("object") {
            Some(value) => serde_json::from_value(value.clone()).map_err(|err| format!("parameter `object`: {err}")),
            None => self.object.ok_or_else(|| "no object is selected; select one first (Insert > Select Object)".to_string()),
        }
    }

    fn object_edit(
        &mut self,
        label: &str,
        object: ObjectRef,
        op: impl FnOnce(&mut DocumentCore, Kind, ObjectRef) -> Result<Done, String>,
    ) -> Result<EditResult, String> {
        self.structural(label, move |core, _| {
            let kind = kind_at(core, object)?;
            op(core, kind, object)
        })
    }

    fn set_object_properties(core: &mut DocumentCore, kind: Kind, o: ObjectRef, properties: &str) -> Result<String, String> {
        match kind {
            Kind::Picture => engine(core.set_picture_properties_native(o.section, o.paragraph, o.control, properties)),
            Kind::Shape | Kind::Chart => engine(core.set_shape_properties_native(o.section, o.paragraph, o.control, properties)),
            Kind::Table => engine(core.set_table_properties_native(o.section, o.paragraph, o.control, properties)),
            Kind::Equation => engine(core.set_equation_properties_native(o.section, o.paragraph, o.control, None, None, properties)),
        }
    }

    fn get_object_properties(core: &mut DocumentCore, kind: Kind, o: ObjectRef) -> Result<Map<String, Value>, String> {
        let raw = match kind {
            Kind::Picture => engine(core.get_picture_properties_native(o.section, o.paragraph, o.control))?,
            Kind::Shape | Kind::Chart => engine(core.get_shape_properties_native(o.section, o.paragraph, o.control))?,
            Kind::Table => engine(core.get_table_properties_native(o.section, o.paragraph, o.control))?,
            Kind::Equation => engine(core.get_equation_properties_native(o.section, o.paragraph, o.control, None, None))?,
        };
        match parse_json(&raw)? {
            Value::Object(map) => Ok(map),
            other => Err(format!("engine returned {other} where an object was expected")),
        }
    }

    /// Properties of the selected object with its `kind` and `address`, or null.
    pub(super) fn selected_object_info(&self, core: &mut DocumentCore) -> Result<Value, String> {
        let Some(object) = self.object else { return Ok(Value::Null) };
        let kind = kind_at(core, object)?;
        let mut properties = Self::get_object_properties(core, kind, object)?;
        properties.insert("kind".into(), json!(kind.name()));
        properties.insert("address".into(), json!(object));
        Ok(Value::Object(properties))
    }

    fn rotate_object(&mut self, params: &Map<String, Value>, delta: i64) -> Result<EditResult, String> {
        let object = self.target_object(params)?;
        self.object_edit(if delta > 0 { "Rotate Right" } else { "Rotate Left" }, object, move |core, kind, o| {
            let current = Self::get_object_properties(core, kind, o)?;
            let angle = current.get("rotationAngle").and_then(Value::as_i64).unwrap_or(0);
            let next = (angle + delta).rem_euclid(360);
            Done::json(&Self::set_object_properties(core, kind, o, &json!({ "rotationAngle": next }).to_string())?)
        })
    }

    fn flip_object(&mut self, params: &Map<String, Value>, key: &'static str) -> Result<EditResult, String> {
        let object = self.target_object(params)?;
        self.object_edit("Flip", object, move |core, kind, o| {
            let current = Self::get_object_properties(core, kind, o)?;
            let on = current.get(key).and_then(Value::as_bool).unwrap_or(false);
            Done::json(&Self::set_object_properties(core, kind, o, &json!({ key: !on }).to_string())?)
        })
    }

    fn arrange_object(&mut self, params: &Map<String, Value>, operation: &'static str) -> Result<EditResult, String> {
        let object = self.target_object(params)?;
        self.object_edit("Arrange", object, move |core, kind, o| {
            if !matches!(kind, Kind::Shape | Kind::Picture | Kind::Chart | Kind::Equation) {
                return Err("only drawing objects, pictures and equations have a stacking order".into());
            }
            Done::json(&engine(core.change_shape_z_order_native(o.section, o.paragraph, o.control, operation))?)
        })
    }

    fn delete_object(&mut self, params: &Map<String, Value>) -> Result<EditResult, String> {
        let object = self.target_object(params)?;
        let result = self.object_edit("Delete Object", object, |core, kind, o| {
            let raw = match kind {
                Kind::Picture => engine(core.delete_picture_control_native(o.section, o.paragraph, o.control)),
                Kind::Shape | Kind::Chart => engine(core.delete_shape_control_native(o.section, o.paragraph, o.control)),
                Kind::Equation => engine(core.delete_equation_control_native(o.section, o.paragraph, o.control)),
                Kind::Table => engine(core.delete_table_control_native(o.section, o.paragraph, o.control)),
            }?;
            Done::json(&raw)
        })?;
        self.object = None;
        Ok(result)
    }

    fn insert_note(&mut self, params: &Map<String, Value>, endnote: bool) -> Result<EditResult, String> {
        let text = params.get("text").and_then(Value::as_str).unwrap_or("").to_string();
        self.structural(if endnote { "Insert Endnote" } else { "Insert Footnote" }, move |core, site| {
            let p = &site.focus;
            let (sec, para, off) = (p.section as usize, p.paragraph as usize, p.scalar_offset as usize);
            if p.cell_path.is_empty() {
                ensure_spare_paragraph(core, sec, para)?;
            }
            let raw = if p.cell_path.is_empty() {
                if endnote { engine(core.insert_endnote_native(sec, para, off))? } else { engine(core.insert_footnote_native(sec, para, off))? }
            } else if !text.is_empty() {
                return Err("note text inside a table cell is not supported; insert the note without text".into());
            } else if endnote {
                engine(core.insert_endnote_by_path_native(sec, para, &legacy_path(p), off))?
            } else {
                engine(core.insert_footnote_by_path_native(sec, para, &legacy_path(p), off))?
            };
            let made = parse_json(&raw)?;
            if !text.is_empty() {
                let at = |key: &str| made.get(key).and_then(Value::as_u64).ok_or_else(|| format!("engine answer lacks `{key}`: {raw}"));
                engine(core.insert_text_in_footnote_native(sec, at("paraIdx")? as usize, at("controlIdx")? as usize, 0, 0, &text))?;
            }
            Ok(Done { value: made, caret: None })
        })
    }

    fn hyperlink_at(&self, site: &Site) -> Result<HyperlinkInfo, String> {
        let target = hyperlink_target(&site.focus);
        let offset = site.focus.scalar_offset as usize;
        engine(self.core().hyperlinks_native(&target))?
            .into_iter()
            .find(|link| link.start <= offset && offset <= link.end)
            .ok_or_else(|| "the caret is not in a hyperlink".to_string())
    }

    /// The hyperlink under the caret as JSON, for prompts that edit it.
    pub fn hyperlink_info(&self) -> Result<Value, String> {
        let site = self.site()?;
        serde_json::to_value(self.hyperlink_at(&site)?).map_err(|err| format!("hyperlink: {err}"))
    }

    fn insert_picture_file(&mut self, path: &str) -> Result<EditResult, String> {
        let bytes = std::fs::read(path).map_err(|err| format!("{path}: {err}"))?;
        let (mut result, ()) = self.run_edit(Label::Named("Insert Picture".into()), move |editor, revision| {
            editor.insert_picture(revision, &bytes).map(|outcome| (outcome, ()))
        })?;
        result.result = Some(json!({ "path": path }));
        Ok(result)
    }

    /// Run an insert-menu or object command, or `None` when `id` is not one.
    pub(super) fn execute_insert(&mut self, id: &str, params: &Map<String, Value>) -> Option<Result<EditResult, String>> {
        let result = match id {
            "insert:hyperlink" => (|| {
                let uri = str_param(params, "uri")?.to_string();
                let text = params.get("text").and_then(Value::as_str).unwrap_or("").to_string();
                self.structural("Insert Hyperlink", move |core, site| {
                    let target = hyperlink_target(&site.focus);
                    let (mut start, mut end) = selected_range(site)?;
                    if start == end {
                        if text.is_empty() {
                            return Err("select the link text, or give the text to insert".into());
                        }
                        let p = &site.focus;
                        if p.cell_path.is_empty() {
                            engine(core.insert_text_native(p.section as usize, p.paragraph as usize, start, &text))?;
                        } else {
                            engine(core.insert_text_in_cell_by_path(p.section as usize, p.paragraph as usize, &legacy_path(p), start, &text))?;
                        }
                        end = start + text.chars().count();
                        start = start.min(end);
                    }
                    let field = engine(core.insert_hyperlink_native(&target, start, end, &uri))?;
                    Ok(Done { value: json!({ "fieldId": field }), caret: None })
                })
            })(),
            "hyperlink:edit" => (|| {
                let uri = str_param(params, "uri")?.to_string();
                self.structural("Edit Hyperlink", move |core, site| {
                    let target = hyperlink_target(&site.focus);
                    let offset = site.focus.scalar_offset as usize;
                    let link = engine(core.hyperlinks_native(&target))?
                        .into_iter()
                        .find(|l| l.start <= offset && offset <= l.end)
                        .ok_or("the caret is not in a hyperlink")?;
                    engine(core.update_hyperlink_native(&target, link.field_id, &uri))?;
                    Ok(Done { value: json!({ "fieldId": link.field_id }), caret: None })
                })
            })(),
            "hyperlink:remove" => self.structural("Remove Hyperlink", |core, site| {
                let target = hyperlink_target(&site.focus);
                let offset = site.focus.scalar_offset as usize;
                let link = engine(core.hyperlinks_native(&target))?
                    .into_iter()
                    .find(|l| l.start <= offset && offset <= l.end)
                    .ok_or("the caret is not in a hyperlink")?;
                engine(core.remove_hyperlink_native(&target, link.field_id))?;
                Ok(Done { value: json!({ "fieldId": link.field_id }), caret: None })
            }),
            "insert:image" => str_param(params, "path").and_then(|path| self.insert_picture_file(path)),
            "insert:textbox" => self.structural("Insert Text Box", |core, site| {
                let p = &site.focus;
                if !p.cell_path.is_empty() {
                    return Err("a text box cannot be inserted inside a table cell".into());
                }
                ensure_spare_paragraph(core, p.section as usize, p.paragraph as usize)?;
                let raw = engine(core.create_shape_control_native(
                    p.section as usize, p.paragraph as usize, p.scalar_offset as usize,
                    14_173, 8_504, 0, 0, true, "TopAndBottom", "textbox", false, false, &[],
                ))?;
                Done::json(&raw)
            }),
            "insert:field" => (|| {
                let name = str_param(params, "name")?.to_string();
                let guide = params.get("guide").and_then(Value::as_str).unwrap_or("").to_string();
                let memo = params.get("memo").and_then(Value::as_str).unwrap_or("").to_string();
                self.structural("Insert Field", move |core, site| {
                    let p = &site.focus;
                    let (sec, para, off) = (p.section as usize, p.paragraph as usize, p.scalar_offset as usize);
                    let raw = if p.cell_path.is_empty() {
                        engine(core.insert_click_here_field_at(sec, para, off, &guide, &memo, &name, true))?
                    } else {
                        engine(core.insert_click_here_field_at_by_path(sec, para, &legacy_path(p), off, &guide, &memo, &name, true))?
                    };
                    Done::json(&raw)
                })
            })(),
            "field:edit" => (|| {
                let value = params.get("value").and_then(Value::as_str).ok_or("parameter `value` is required")?.to_string();
                self.structural("Edit Field", move |core, site| {
                    let p = &site.focus;
                    let info = parse_json(&core.get_field_info_at(p.section as usize, p.paragraph as usize, p.scalar_offset as usize))?;
                    if !info.get("inField").and_then(Value::as_bool).unwrap_or(false) {
                        return Err("the caret is not in a field".into());
                    }
                    let id = info.get("fieldId").and_then(Value::as_u64).ok_or("the engine reports no field id")? as u32;
                    Done::json(&engine(core.set_field_value_by_id(id, &value))?)
                })
            })(),
            "field:remove" => self.structural("Delete Field", |core, site| {
                let p = &site.focus;
                if !p.cell_path.is_empty() {
                    return Err("deleting a field inside a table cell is not supported".into());
                }
                Done::json(&engine(core.remove_field_at(p.section as usize, p.paragraph as usize, p.scalar_offset as usize))?)
            }),
            "insert:footnote" => self.insert_note(params, false),
            "insert:endnote" => self.insert_note(params, true),
            "insert:endnote-shape" => match params.get("properties").filter(|v| v.is_object()) {
                Some(props) => {
                    let props = props.to_string();
                    let endnote = params.get("endnote").and_then(Value::as_bool).unwrap_or(true);
                    self.structural("Note Styles", move |core, site| {
                        let sec = site.focus.section as usize;
                        let raw = if endnote { engine(core.apply_endnote_shape_native(sec, &props))? } else { engine(core.apply_footnote_shape_native(sec, &props))? };
                        Done::json(&raw)
                    })
                }
                None => Err("parameter `properties` (note style settings) is required".into()),
            },
            "insert:symbols" => str_param(params, "text").and_then(|text| self.insert_text(text)),
            "insert:bookmark" => (|| {
                let name = str_param(params, "name")?.to_string();
                self.structural("Insert Bookmark", move |core, site| {
                    let p = &site.focus;
                    if !p.cell_path.is_empty() {
                        return Err("a bookmark inside a table cell is not supported".into());
                    }
                    Done::json(&engine(core.add_bookmark_native(p.section as usize, p.paragraph as usize, p.scalar_offset as usize, &name))?)
                })
            })(),
            "insert:comment" | "insert:memo-here" => (|| {
                let text = str_param(params, "text")?.to_string();
                let author = params.get("author").and_then(Value::as_str).unwrap_or("").to_string();
                self.structural("Insert Memo", move |core, site| {
                    let (start, end) = selected_range(site)?;
                    let p = &site.focus;
                    let (sec, para) = (p.section as usize, p.paragraph as usize);
                    let raw = if p.cell_path.is_empty() {
                        core.insert_memo_at(sec, para, start, end, &author, &text)
                    } else {
                        core.insert_memo_by_path(sec, para, &legacy_path(p), start, end, &author, &text)
                    }
                    .map_err(|err| err.message)?;
                    Done::json(&raw)
                })
            })(),
            "insert:picture-props" | "format:object-properties" => match params.get("properties").filter(|v| v.is_object()) {
                Some(props) => {
                    let props = props.to_string();
                    self.target_object(params)
                        .and_then(|o| self.object_edit("Object Properties", o, move |core, kind, o| Done::json(&Self::set_object_properties(core, kind, o, &props)?)))
                }
                None => Err("parameter `properties` (an object of properties) is required".into()),
            },
            "insert:equation-edit" => (|| {
                let script = str_param(params, "script")?.to_string();
                let o = self.target_object(params)?;
                self.object_edit("Edit Equation", o, move |core, kind, o| {
                    if kind != Kind::Equation {
                        return Err("the selected object is not an equation".into());
                    }
                    Done::json(&Self::set_object_properties(core, kind, o, &json!({ "script": script }).to_string())?)
                })
            })(),
            "insert:chart-data-edit" => (|| {
                let edits = params.get("edits").filter(|v| v.is_object() || v.is_array()).ok_or("parameter `edits` is required")?.to_string();
                let o = self.target_object(params)?;
                self.object_edit("Edit Chart Data", o, move |core, kind, o| {
                    if kind != Kind::Chart {
                        return Err("the selected object is not a chart".into());
                    }
                    Done::json(&engine(core.set_chart_data_native(o.section, o.paragraph, o.control, &edits))?)
                })
            })(),
            "insert:caption-toggle" => (|| {
                let o = self.target_object(params)?;
                self.object_edit("Caption", o, |core, kind, o| {
                    let current = Self::get_object_properties(core, kind, o)?;
                    let has = current.get("hasCaption").and_then(Value::as_bool).unwrap_or(false);
                    Done::json(&Self::set_object_properties(core, kind, o, &json!({ "hasCaption": !has }).to_string())?)
                })
            })(),
            "insert:arrange-front" => self.arrange_object(params, "front"),
            "insert:arrange-forward" => self.arrange_object(params, "forward"),
            "insert:arrange-backward" => self.arrange_object(params, "backward"),
            "insert:arrange-back" => self.arrange_object(params, "back"),
            "insert:picture-delete" => self.delete_object(params),
            "insert:group-shapes" => (|| {
                let objects: Vec<ObjectRef> = serde_json::from_value(params.get("objects").cloned().unwrap_or(Value::Null))
                    .map_err(|err| format!("parameter `objects` (a list of objects): {err}"))?;
                let first = *objects.first().ok_or("select two or more objects to group")?;
                self.object_edit("Group Objects", first, move |core, _, o| {
                    let targets: Vec<(usize, usize)> = objects.iter().map(|t| (t.paragraph, t.control)).collect();
                    Done::json(&engine(core.group_shapes_native(o.section, &targets))?)
                })
            })(),
            "insert:ungroup-shapes" => self.target_object(params).and_then(|o| {
                self.object_edit("Ungroup Objects", o, |core, _, o| {
                    Done::json(&engine(core.ungroup_shape_native(o.section, o.paragraph, o.control))?)
                })
            }),
            "insert:rotate-cw" => self.rotate_object(params, 90),
            "insert:rotate-ccw" => self.rotate_object(params, -90),
            "insert:flip-horz" => self.flip_object(params, "horzFlip"),
            "insert:flip-vert" => self.flip_object(params, "vertFlip"),
            _ => return None,
        };
        Some(result)
    }
}
