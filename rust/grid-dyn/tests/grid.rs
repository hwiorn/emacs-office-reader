//! Adapter tests on real fixtures: values, recalculation, undo/redo, structural edits,
//! save/reopen, CSV and chart SVG text.

use std::path::PathBuf;
use std::time::Instant;

use office_reader_grid_dyn::doc::{FLAG_FORMULA, FLAG_NUMBER, GridDoc, SaveFormat, Viewport};
use serde_json::json;

fn fixture(name: &str) -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../test/fixtures/grid")
        .join(name)
        .to_string_lossy()
        .into_owned()
}

fn scratch(name: &str) -> String {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("grid-dyn-tests");
    std::fs::create_dir_all(&dir).expect("scratch dir");
    dir.join(name).to_string_lossy().into_owned()
}

fn open_ext() -> GridDoc {
    GridDoc::open(&fixture("ext.xlsx")).expect("open ext.xlsx")
}

fn view(doc: &GridDoc) -> Viewport {
    doc.viewport(0, 0, 0, 10, 8).expect("viewport")
}

fn text(v: &Viewport, row: u32, col: u32) -> String {
    v.cell(row, col)
        .map(|c| c.display.clone())
        .unwrap_or_default()
}

fn bold(v: &Viewport, row: u32, col: u32) -> bool {
    v.cell(row, col).is_some_and(|c| v.style_of(c).bold)
}

#[test]
fn opens_xlsx_with_values_styles_and_layout() {
    let doc = open_ext();
    let sheets = doc.sheets().unwrap();
    assert_eq!(sheets.len(), 1);
    assert_eq!(sheets[0].name, "Data");
    assert!(sheets[0].active);
    assert_eq!(sheets[0].visibility, "visible");
    assert_eq!(doc.dims(0).unwrap(), Some([0, 0, 6, 3]));

    let v = view(&doc);
    assert_eq!(text(&v, 0, 0), "Item");
    assert_eq!(text(&v, 1, 2), "1.50");
    assert_eq!(text(&v, 4, 3), "21.35");
    let d5 = v.cell(4, 3).unwrap();
    assert_eq!(d5.input, "=SUM(D2:D4)");
    assert_eq!(
        d5.flags & (FLAG_FORMULA | FLAG_NUMBER),
        FLAG_FORMULA | FLAG_NUMBER
    );
    assert_eq!(
        v.style_of(d5).halign,
        "right",
        "General numbers align right"
    );

    let a1 = v.style_of(v.cell(0, 0).unwrap());
    assert!(a1.bold);
    assert_eq!(a1.font_color.as_deref(), Some("#FF0000"));
    assert_eq!(
        v.style_of(v.cell(0, 1).unwrap()).fill_color.as_deref(),
        Some("#FFFF00")
    );
    let c1 = v.style_of(v.cell(0, 2).unwrap());
    let bottom = c1.borders[3].as_ref().expect("C1 bottom border");
    assert_eq!(
        (bottom.style, bottom.color.as_deref()),
        ("thick", Some("#0000FF"))
    );
    assert_eq!(v.style_of(v.cell(1, 2).unwrap()).num_fmt, "0.00");

    assert!(v.merges.contains(&[6, 0, 6, 2]), "{:?}", v.merges);
    assert_eq!(v.frozen, Some((1, 1)));
    assert_eq!(v.col_widths[0], 140);
    assert_eq!(v.row_heights[0], 40);
    assert!(!doc.modified());
}

#[test]
fn setting_a_value_recalculates_dependent_formulas() {
    let mut doc = open_ext();
    doc.execute("cell.set", json!({"cell": "B2", "input": "10"}))
        .unwrap();
    let v = view(&doc);
    assert_eq!(text(&v, 1, 3), "15");
    assert_eq!(text(&v, 4, 3), "31.85");
    assert!(doc.modified());
    let got = doc.cell_get(0, "D5").unwrap();
    assert_eq!(got["value"], json!(31.85));
    assert_eq!(got["formula"], json!("=SUM(D2:D4)"));
}

#[test]
fn bold_undo_redo_and_history_labels() {
    let mut doc = open_ext();
    doc.execute("home.bold", json!({"range": "A2", "on": true}))
        .unwrap();
    assert!(bold(&view(&doc), 1, 0));
    let (undo, redo) = doc.history().unwrap();
    assert_eq!(undo.first().map(String::as_str), Some("Bold"));
    assert!(redo.is_empty());

    doc.undo(1).unwrap();
    assert!(!bold(&view(&doc), 1, 0));
    assert!(
        !doc.modified(),
        "undo back to the opened state clears modified"
    );
    let (_, redo) = doc.history().unwrap();
    assert_eq!(redo, vec!["Bold".to_string()]);

    doc.redo(1).unwrap();
    assert!(bold(&view(&doc), 1, 0));
    assert!(doc.modified());
}

#[test]
fn inserting_a_row_moves_formulas_and_merges() {
    let mut doc = open_ext();
    doc.execute("home.insertRows", json!({"rows": "1:1"}))
        .unwrap();
    let v = view(&doc);
    assert_eq!(text(&v, 1, 0), "Item");
    assert_eq!(v.cell(5, 3).unwrap().input, "=SUM(D3:D5)");
    assert_eq!(text(&v, 5, 3), "21.35");
    assert!(v.merges.contains(&[7, 0, 7, 2]), "{:?}", v.merges);
    assert!(!v.merges.contains(&[6, 0, 6, 2]));
}

#[test]
fn save_and_reopen_keeps_styles_merges_and_freeze() {
    let mut doc = open_ext();
    doc.execute("home.bold", json!({"range": "A2", "on": true}))
        .unwrap();
    doc.execute("home.fillColor", json!({"range": "B3", "color": "#00FF00"}))
        .unwrap();
    doc.execute("home.columnWidth", json!({"cols": "B:B", "width": 120}))
        .unwrap();
    assert!(doc.modified());
    let out = scratch("roundtrip.xlsx");
    doc.save(&out, Some(SaveFormat::Xlsx)).unwrap();
    assert!(!doc.modified(), "save clears modified");

    let back = GridDoc::open(&out).unwrap();
    let v = view(&back);
    assert!(bold(&v, 1, 0));
    assert_eq!(
        v.style_of(v.cell(2, 1).unwrap()).fill_color.as_deref(),
        Some("#00FF00")
    );
    assert!(v.style_of(v.cell(0, 0).unwrap()).bold);
    assert!(v.merges.contains(&[6, 0, 6, 2]));
    assert_eq!(v.frozen, Some((1, 1)));
    assert_eq!(v.col_widths[1], 120);
    assert_eq!(text(&v, 4, 3), "21.35");
}

#[test]
fn csv_opens_edits_and_saves_as_csv() {
    let mut doc = GridDoc::open(&fixture("simple.csv")).unwrap();
    assert_eq!(doc.dims(0).unwrap(), Some([0, 0, 2, 1]));
    doc.execute("cell.set", json!({"cell": "B3", "input": "50"}))
        .unwrap();
    let out = scratch("edited.csv");
    doc.save(&out, None).unwrap();
    assert!(!doc.modified());
    assert_eq!(
        std::fs::read_to_string(&out).unwrap().replace("\r\n", "\n"),
        "name,qty\napple,3\npear,50\n"
    );

    let xlsx_named_csv = scratch("as-csv.dat");
    doc.save(&xlsx_named_csv, Some(SaveFormat::Csv)).unwrap();
    assert!(
        std::fs::read_to_string(&xlsx_named_csv)
            .unwrap()
            .starts_with("name,qty")
    );
}

#[test]
fn selection_round_trips() {
    let mut doc = open_ext();
    doc.set_selection("B2:C3,E5", Some("C3")).unwrap();
    let sel = doc.selection().unwrap();
    assert_eq!(sel.active, "C3");
    assert_eq!(sel.ranges, vec!["B2:C3".to_string(), "E5".to_string()]);
}

#[test]
fn sheets_can_be_added_and_activated() {
    let mut doc = GridDoc::new_workbook();
    doc.execute("home.insertSheet", json!({})).unwrap();
    let names: Vec<String> = doc.sheets().unwrap().into_iter().map(|s| s.name).collect();
    assert_eq!(names.len(), 2, "{names:?}");
    doc.set_active_sheet(0).unwrap();
    assert!(doc.sheets().unwrap()[0].active);
    doc.set_active_sheet(1).unwrap();
    assert!(doc.sheets().unwrap()[1].active);
    assert!(doc.set_active_sheet(5).is_err());
    assert_eq!(doc.dims(1).unwrap(), None);
}

#[test]
fn command_catalog_lists_engine_commands() {
    let doc = GridDoc::new_workbook();
    let cat = doc.commands();
    let ids: Vec<&str> = cat
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|c| c["id"].as_str())
        .collect();
    assert!(ids.len() > 300, "{}", ids.len());
    for id in [
        "cell.set",
        "edit.undo",
        "home.bold",
        "file.saveAs",
        "insert.chart",
    ] {
        assert!(ids.contains(&id), "{id}");
    }
}

#[test]
fn unknown_commands_and_bad_sheets_are_errors_not_panics() {
    let mut doc = open_ext();
    assert!(doc.execute("no.such.command", json!({})).is_err());
    assert!(doc.viewport(3, 0, 0, 5, 5).is_err());
    assert!(doc.chart_svg(0, 9).is_err());
}

#[test]
fn chart_svg_carries_text_labels() {
    let doc = open_ext();
    let charts = doc.charts(0).unwrap();
    assert_eq!(charts.len(), 1);
    let ch = &charts[0];
    assert_eq!((ch.row, ch.col), (1, 5), "anchored at F2");
    assert!(ch.width > 0.0 && ch.height > 0.0);
    let svg = doc.chart_svg(0, 0).unwrap();
    assert!(svg.starts_with("<svg ") && svg.ends_with("</svg>"));
    for label in [
        ">apple</text>",
        ">pear</text>",
        ">fig</text>",
        ">Qty</text>",
    ] {
        assert!(svg.contains(label), "{label} missing in {svg}");
    }
    assert!(svg.matches("<text ").count() >= 10, "{svg}");
}

#[test]
fn viewport_of_50_by_20_cells_is_fast() {
    let doc = GridDoc::open(&fixture("big.xlsx")).unwrap();
    let start = Instant::now();
    let runs = 20;
    let mut v = doc.viewport(0, 100, 0, 50, 20).unwrap();
    for _ in 1..runs {
        v = doc.viewport(0, 100, 0, 50, 20).unwrap();
    }
    let per = start.elapsed() / runs;
    eprintln!(
        "viewport 50x20 (adapter only): {per:?} per call, {} styles",
        v.styles.len()
    );
    assert_eq!(text(&v, 100, 0), "row 101");
    assert_eq!(v.cell(100, 4).unwrap().input, "=B101*5");
    assert_eq!(text(&v, 100, 4), "50,510.00");
    assert!(v.style_of(v.cell(100, 0).unwrap()).italic);
    assert!(per.as_millis() < 100, "{per:?}");
}

#[test]
fn ui_requests_of_a_command_are_returned_not_dropped() {
    let mut doc = open_ext();
    doc.execute_ui("home.formatCells", json!({})).unwrap();
    let requests = doc.take_ui_requests();
    assert_eq!(
        requests,
        json!([{"kind": "dialog", "id": "formatCells", "params": {}}]),
        "Format Cells without params opens its dialog"
    );
    assert_eq!(doc.take_ui_requests(), json!([]), "taking empties the queue");

    doc.execute_ui("data.sort", json!({})).unwrap();
    let sort = doc.take_ui_requests();
    assert_eq!(sort[0]["id"], "sort");
    assert_eq!(sort[0]["params"]["sheet"], "Data");

    doc.execute_ui("cell.set", json!({"cell": "A1", "value": "x"})).unwrap();
    assert_eq!(doc.take_ui_requests(), json!([]), "a command without UI requests leaves none");
}

#[test]
fn objects_lists_shapes_charts_and_equations_with_anchor_ranges() {
    let mut doc = GridDoc::new_workbook();
    doc.execute("cell.set", json!({"cell": "A1", "value": 1})).unwrap();
    doc.execute("cell.set", json!({"cell": "A2", "value": 2})).unwrap();
    doc.execute("insert.shape", json!({"kind": "ellipse", "at": "C3", "width": 100, "height": 40, "text": "hi"}))
        .unwrap();
    doc.execute("insert.chart", json!({"range": "A1:A2", "at": "H2", "width": 200, "height": 120}))
        .unwrap();
    doc.execute("insert.equation", json!({"latex": "x^2", "at": "B8"})).unwrap();

    let objects = doc.objects(0).unwrap();
    let list = objects.as_array().unwrap();
    let kinds: Vec<&str> = list.iter().filter_map(|o| o["kind"].as_str()).collect();
    assert_eq!(kinds, ["chart", "shape", "equation"], "{objects}");

    let shape = &list[1];
    assert_eq!(shape["subKind"], "Ellipse");
    assert_eq!((shape["row"].as_u64(), shape["col"].as_u64()), (Some(2), Some(2)));
    assert_eq!(shape["width"], 100.0);
    assert_eq!(shape["height"], 40.0);
    assert!(shape["id"].is_u64());
    let (row, col) = (shape["endRow"].as_u64().unwrap(), shape["endCol"].as_u64().unwrap());
    assert!(col > 2 && row >= 3, "a 100x40 shape spans several cells: {shape}");

    let chart = &list[0];
    assert_eq!((chart["row"].as_u64(), chart["col"].as_u64()), (Some(1), Some(7)));
    assert!(chart["x"].as_f64().unwrap() > 0.0 && chart["y"].as_f64().unwrap() > 0.0);
}

/// A new workbook holding the numbers 10, 20, 30, 40 in A1:A4 under a header "N" in A1.
fn numbers_doc() -> GridDoc {
    let mut doc = GridDoc::new_workbook();
    for (cell, input) in [("A1", "N"), ("A2", "10"), ("A3", "20"), ("A4", "30"), ("A5", "40")] {
        doc.execute("cell.set", json!({"cell": cell, "input": input})).unwrap();
    }
    doc
}

#[test]
fn data_bars_and_icons_reach_the_viewport() {
    let mut doc = numbers_doc();
    doc.execute(
        "home.conditionalFormat",
        json!({"range": "A2:A5", "rule": {"type": "dataBar"}}),
    )
    .unwrap();
    let v = doc.viewport(0, 0, 0, 6, 1).unwrap();
    let (low, _, _) = v.cell(1, 0).unwrap().bar.clone().expect("bar on A2");
    let (high, color, _) = v.cell(4, 0).unwrap().bar.clone().expect("bar on A5");
    assert!(high > low && (0.0..=1.0).contains(&high), "{low} {high}");
    assert!(color.starts_with('#') && color.len() == 7, "{color}");
    assert!(v.cell(0, 0).unwrap().bar.is_none(), "the header has no bar");

    let mut icons = numbers_doc();
    icons
        .execute(
            "home.conditionalFormat",
            json!({"range": "A2:A5", "rule": {"type": "iconSet", "set": "3Arrows"}}),
        )
        .unwrap();
    let v = icons.viewport(0, 0, 0, 6, 1).unwrap();
    assert_eq!(v.cell(1, 0).unwrap().icon, Some(("3Arrows".into(), 0)));
    assert_eq!(v.cell(4, 0).unwrap().icon, Some(("3Arrows".into(), 2)));
}

#[test]
fn sparklines_carry_their_values() {
    let mut doc = numbers_doc();
    doc.execute(
        "insert.sparkline",
        json!({"range": "A2:A5", "location": "C2", "type": "column"}),
    )
    .unwrap();
    let sparks = doc.sparklines(0).unwrap();
    let first = &sparks[0];
    assert_eq!((first["row"].as_u64(), first["col"].as_u64()), (Some(1), Some(2)));
    assert_eq!(first["kind"], "column");
    assert_eq!(first["values"], json!([10.0, 20.0, 30.0, 40.0]));
    assert!(first["color"].as_str().unwrap().starts_with('#'));
}

#[test]
fn comments_list_with_author_text_and_cell() {
    let mut doc = numbers_doc();
    doc.execute("review.newComment", json!({"cell": "A3", "text": "check this", "author": "Ada"}))
        .unwrap();
    let comments = doc.comments(0).unwrap();
    assert_eq!(comments.as_array().unwrap().len(), 1);
    assert_eq!(comments[0]["cell"], "A3");
    assert_eq!(comments[0]["text"], "check this");
    assert_eq!(comments[0]["author"], "Ada");
    assert_eq!((comments[0]["row"].as_u64(), comments[0]["col"].as_u64()), (Some(2), Some(0)));
}

#[test]
fn outline_lists_groups_with_levels_and_summaries() {
    let mut doc = numbers_doc();
    doc.execute("data.group", json!({"rows": "2:3"})).unwrap();
    doc.execute("data.group", json!({"cols": "B:C"})).unwrap();
    let outline = doc.outline(0).unwrap();
    assert_eq!(outline["rows"]["maxLevel"], 1);
    assert_eq!(outline["rows"]["lines"], json!([[1, 1], [2, 1]]));
    let group = &outline["rows"]["groups"][0];
    assert_eq!((group["start"].as_u64(), group["end"].as_u64()), (Some(1), Some(2)));
    assert_eq!(group["summary"], 3);
    assert_eq!(group["collapsed"], false);
    assert_eq!(outline["cols"]["maxLevel"], 1);
    doc.execute("data.hideDetail", json!({"rows": "2:3"})).unwrap();
    assert_eq!(doc.outline(0).unwrap()["rows"]["groups"][0]["collapsed"], true);
}

#[test]
fn sheets_report_the_tab_colour() {
    let mut doc = GridDoc::new_workbook();
    assert_eq!(doc.sheets().unwrap()[0].tab_color, None);
    doc.execute("sheet.tabColor", json!({"color": "#FF0000"})).unwrap();
    assert_eq!(doc.sheets().unwrap()[0].tab_color.as_deref(), Some("#FF0000"));
}

#[test]
fn filter_checklist_round_trips_into_filter_params() {
    let mut doc = numbers_doc();
    doc.execute("selection.set", json!({"ranges": "A1:A5", "active": "A1"})).unwrap();
    doc.execute("data.filter", json!({"range": "A1:A5"})).unwrap();
    let choices = doc.filter_choices(0, 0).unwrap();
    let labels: Vec<&str> =
        choices.as_array().unwrap().iter().filter_map(|c| c["label"].as_str()).collect();
    assert_eq!(labels, ["10", "20", "30", "40"]);
    let mut edited = choices.clone();
    for c in edited.as_array_mut().unwrap() {
        c["checked"] = json!(c["label"] == "20" || c["label"] == "40");
    }
    let params = doc.filter_params(0, 0, &edited).unwrap();
    assert_eq!(params["column"], "A");
    assert_eq!(params["values"], json!(["20", "40"]));
    doc.execute("data.filterBy", params).unwrap();
    let v = doc.viewport(0, 0, 0, 6, 1).unwrap();
    assert!(v.hidden_rows.contains(&1) && v.hidden_rows.contains(&3), "{:?}", v.hidden_rows);
}

#[test]
fn chart_detail_lists_series_ranges_and_settings() {
    let doc = open_ext();
    let detail = doc.chart_detail(0, 0).unwrap();
    assert_eq!(detail["kind"], "ColumnClustered");
    let series = detail["series"].as_array().unwrap();
    assert_eq!(series.len(), 1);
    assert!(series[0]["values"].as_str().unwrap().contains("$B$2:$B$4"), "{series:?}");
    assert!(doc.chart_detail(0, 5).is_err());
}

/// The input `cell.get` reports starts the formula bar and the cell editor, so a date cell must
/// give the date back as typed (gridcraft's `editing_a_date_cell_shows_a_date_not_the_serial`).
#[test]
fn cell_get_input_of_a_date_cell_is_the_date_text_not_the_serial() {
    let mut doc = GridDoc::new_workbook();
    doc.execute("cell.set", json!({"cell": "A1", "input": "2026-03-04"})).unwrap();
    let cell = doc.cell_get(0, "A1").unwrap();
    assert_eq!(cell["input"], "2026-03-04");
    assert_eq!(cell["type"], "number", "the value stays a serial");
    let shown = doc.viewport(0, 0, 0, 1, 1).unwrap();
    assert_eq!(shown.cell(0, 0).unwrap().input, "2026-03-04", "the viewport already agrees");
}
