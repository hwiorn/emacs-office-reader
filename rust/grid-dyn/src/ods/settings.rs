//! `settings.xml`: the active sheet and each sheet's frozen panes and zoom.

use gridcraft_engine::model::Workbook;
use odf_writer::{NAMESPACES, ODF_VERSION, Xml};

fn item(x: &mut Xml, name: &str, kind: &str, value: impl std::fmt::Display) {
    x.open("config:config-item").attr("config:name", name).attr("config:type", kind).text(&value.to_string());
    x.close();
}

/// The settings part of the package.
pub fn settings_xml(wb: &Workbook) -> Result<String, String> {
    let mut x = Xml::new();
    x.open("office:document-settings");
    for (k, v) in NAMESPACES {
        x.attr(k, v);
    }
    x.attr("office:version", ODF_VERSION);
    x.open("office:settings");
    x.open("config:config-item-set").attr("config:name", "ooo:view-settings");
    x.open("config:config-item-map-indexed").attr("config:name", "Views");
    x.open("config:config-item-map-entry");
    item(&mut x, "ViewId", "string", "view1");
    x.open("config:config-item-map-named").attr("config:name", "Tables");
    for sheet in &wb.sheets {
        x.open("config:config-item-map-entry").attr("config:name", &sheet.name);
        let (rows, cols) = sheet.freeze.unwrap_or((0, 0));
        item(&mut x, "CursorPositionX", "int", sheet.view_active.col);
        item(&mut x, "CursorPositionY", "int", sheet.view_active.row);
        item(&mut x, "HorizontalSplitMode", "short", if cols > 0 { 2 } else { 0 });
        item(&mut x, "VerticalSplitMode", "short", if rows > 0 { 2 } else { 0 });
        item(&mut x, "HorizontalSplitPosition", "int", cols);
        item(&mut x, "VerticalSplitPosition", "int", rows);
        item(&mut x, "ActiveSplitRange", "short", if rows > 0 { 2 } else { 3 });
        item(&mut x, "PositionLeft", "int", 0);
        item(&mut x, "PositionRight", "int", cols);
        item(&mut x, "PositionTop", "int", 0);
        item(&mut x, "PositionBottom", "int", rows);
        item(&mut x, "ZoomType", "short", 0);
        item(&mut x, "ZoomValue", "int", sheet.zoom.max(10));
        item(&mut x, "ShowGrid", "boolean", sheet.show_gridlines);
        x.close();
    }
    x.close();
    let active = wb.sheets.get(wb.active_sheet()).or_else(|| wb.sheets.first()).map_or("", |s| s.name.as_str());
    item(&mut x, "ActiveTable", "string", active);
    x.close();
    x.close();
    x.close();
    x.close();
    x.close();
    x.finish()
}
