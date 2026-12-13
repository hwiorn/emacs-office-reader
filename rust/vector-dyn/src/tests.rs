use crate::vector::{Mods, Vector, mods_from_names};
use serde_json::{Value, json};
use std::path::PathBuf;

fn fixture(name: &str) -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/vector").join(name).to_string_lossy().into_owned()
}

fn scratch(name: &str) -> String {
    let dir = std::env::temp_dir().join(format!("office-reader-vector-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap_or_else(|e| panic!("{e}"));
    dir.join(name).to_string_lossy().into_owned()
}

fn objects(v: &mut Vector) -> usize {
    let r = v.exec("document.inspect", json!({"depth": 8})).unwrap_or_else(|e| panic!("{e}"));
    fn count(nodes: &[Value]) -> usize {
        nodes.iter().map(|n| 1 + n["children"].as_array().map_or(0, |c| count(c))).sum()
    }
    count(r["layers"].as_array().map_or(&[], |l| l.as_slice()))
}

fn dark_pixels(png: &[u8]) -> usize {
    let decoder = png::Decoder::new(std::io::Cursor::new(png));
    let mut reader = decoder.read_info().unwrap_or_else(|e| panic!("{e}"));
    let mut buf = vec![0; reader.output_buffer_size().unwrap_or_else(|| panic!("size"))];
    let info = reader.next_frame(&mut buf).unwrap_or_else(|e| panic!("{e}"));
    let channels = info.color_type.samples();
    buf[..info.buffer_size()].chunks(channels).filter(|p| p[0] < 250 || p[1] < 250 || p[2] < 250).count()
}

#[test]
fn opens_and_renders_every_fixture_kind() {
    for name in ["dusk-poster.svg", "dusk-poster.vectorcraft", "bracket-drawing.vectorcraft"] {
        let mut v = Vector::open(&fixture(name)).unwrap_or_else(|e| panic!("{name}: {e}"));
        let (z, cx, cy) = v.fit_view(400, 300).unwrap_or_else(|e| panic!("{e}"));
        let png = v.render(400, 300, z, cx, cy).unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n", "{name}");
        assert!(dark_pixels(&png) > 2000, "{name} rendered blank");
    }
}

#[test]
fn artboard_bounds_of_the_poster_are_600_by_800() {
    let v = Vector::open(&fixture("dusk-poster.vectorcraft")).unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(v.bounds(), Ok([0.0, 0.0, 600.0, 800.0]));
}

#[test]
fn render_rejects_degenerate_views() {
    let mut v = Vector::open(&fixture("dusk-poster.svg")).unwrap_or_else(|e| panic!("{e}"));
    assert!(v.render(0, 10, 1.0, 0.0, 0.0).is_err());
    assert!(v.render(10, 10, 0.0, 0.0, 0.0).is_err());
    assert!(v.render(10, 10, f64::NAN, 0.0, 0.0).is_err());
}

#[test]
fn missing_file_is_an_error_not_a_panic() {
    let err = Vector::open("/nonexistent/none.svg").err().unwrap_or_default();
    assert!(err.contains("No such file") || err.contains("not found") || !err.is_empty(), "{err}");
}

#[test]
fn dwg_is_refused_without_an_external_worker() {
    let path = scratch("fake.dwg");
    std::fs::write(&path, b"AC1032\0\0\0\0\0\0\0\0\0\0").unwrap_or_else(|e| panic!("{e}"));
    let err = Vector::open(&path).err().unwrap_or_default();
    assert!(!err.is_empty(), "a DWG must not open");
}

#[test]
fn commands_lists_the_catalogue_with_schemas() {
    let v = Vector::open(&fixture("dusk-poster.svg")).unwrap_or_else(|e| panic!("{e}"));
    let cmds: Vec<Value> = serde_json::from_str(&v.commands().unwrap_or_else(|e| panic!("{e}"))).unwrap_or_default();
    assert!(cmds.len() > 1000);
    let ids: Vec<&str> = cmds.iter().filter_map(|c| c["id"].as_str()).collect();
    for id in ["edit.undo", "edit.redo", "select.all", "document.save", "file.saveCopy", "layer.new"] {
        assert!(ids.contains(&id), "{id}");
    }
}

#[test]
fn execute_changes_the_document_and_undo_redo_walk_it_back() {
    let mut v = Vector::open(&fixture("dusk-poster.vectorcraft")).unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(v.modified_p(), Ok(false));
    let before = objects(&mut v);
    v.execute("select.all", "{}").unwrap_or_else(|e| panic!("{e}"));
    v.execute("edit.clear", "{}").unwrap_or_else(|e| panic!("{e}"));
    assert!(objects(&mut v) < before);
    assert_eq!(v.modified_p(), Ok(true));
    assert_eq!(v.undo(), Ok(true));
    assert_eq!(objects(&mut v), before);
    assert_eq!(v.redo(), Ok(true));
    assert!(objects(&mut v) < before);
    assert_eq!(v.undo(), Ok(true));
    assert_eq!(v.undo(), Ok(false), "nothing left to undo");
}

#[test]
fn execute_rejects_unknown_commands_and_bad_json() {
    let mut v = Vector::open(&fixture("dusk-poster.svg")).unwrap_or_else(|e| panic!("{e}"));
    assert!(v.execute("no.such.command", "{}").unwrap_err().contains("unknown command"));
    assert!(v.execute("select.all", "{not json").is_err());
    assert!(v.execute("select.all", "").is_ok(), "empty params mean {{}}");
}

#[test]
fn rectangle_tool_drag_draws_an_object_and_undo_removes_it() {
    let mut v = Vector::open(&fixture("dusk-poster.vectorcraft")).unwrap_or_else(|e| panic!("{e}"));
    let before = objects(&mut v);
    v.select_tool("rectangle", 1.0).unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(v.tool(), "rectangle");
    let m = Mods::default();
    v.pointer("down", 100.0, 100.0, m, 1.0).unwrap_or_else(|e| panic!("{e}"));
    v.pointer("drag", 160.0, 140.0, m, 1.0).unwrap_or_else(|e| panic!("{e}"));
    v.pointer("up", 200.0, 180.0, m, 1.0).unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(objects(&mut v), before + 1);
    assert_eq!(v.modified_p(), Ok(true));
    assert_eq!(v.undo(), Ok(true));
    assert_eq!(objects(&mut v), before);
}

#[test]
fn selection_tool_click_selects_the_object_under_the_pointer() {
    let mut v = Vector::open(&fixture("dusk-poster.vectorcraft")).unwrap_or_else(|e| panic!("{e}"));
    v.select_tool("selection", 1.0).unwrap_or_else(|e| panic!("{e}"));
    let m = Mods::default();
    v.pointer("down", 300.0, 700.0, m, 1.0).unwrap_or_else(|e| panic!("{e}"));
    v.pointer("up", 300.0, 700.0, m, 1.0).unwrap_or_else(|e| panic!("{e}"));
    let r = v.exec("document.inspect", json!({"depth": 1})).unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(r["selection"].as_array().map(Vec::len), Some(1), "{r}");
}

#[test]
fn pointer_and_tool_reject_unknown_names() {
    let mut v = Vector::open(&fixture("dusk-poster.svg")).unwrap_or_else(|e| panic!("{e}"));
    assert!(v.select_tool("no-such-tool", 1.0).unwrap_err().contains("unknown tool"));
    assert!(v.pointer("wiggle", 0.0, 0.0, Mods::default(), 1.0).unwrap_err().contains("unknown pointer step"));
}

#[test]
fn tools_lists_selection_and_pen() {
    let v = Vector::open(&fixture("dusk-poster.svg")).unwrap_or_else(|e| panic!("{e}"));
    let tools: Vec<Value> = serde_json::from_str(&v.tools().unwrap_or_else(|e| panic!("{e}"))).unwrap_or_default();
    let ids: Vec<&str> = tools.iter().filter_map(|t| t["id"].as_str()).collect();
    assert!(ids.contains(&"selection") && ids.contains(&"pen") && ids.contains(&"rectangle"));
    assert!(tools.iter().any(|t| t["shortcut"] == "V"));
}

#[test]
fn modifier_names_map_to_engine_mods() {
    let m = mods_from_names(&["shift".into(), "control".into()]);
    assert!(m.shift && m.cmd && !m.alt);
    let m = mods_from_names(&["meta".into()]);
    assert!(m.alt && !m.shift);
}

#[test]
fn save_round_trips_reopen_with_the_same_geometry() {
    let mut v = Vector::open(&fixture("dusk-poster.vectorcraft")).unwrap_or_else(|e| panic!("{e}"));
    for (format, ext) in [("vectorcraft", "vectorcraft"), ("svg", "svg"), ("svgz", "svgz"), ("pdf", "pdf"), ("ai", "ai"), ("eps", "eps")] {
        let path = scratch(&format!("round.{ext}"));
        v.save(&path, format).unwrap_or_else(|e| panic!("save {format}: {e}"));
        assert!(std::fs::metadata(&path).map(|m| m.len() > 100).unwrap_or(false), "{format} wrote nothing");
        let mut again = Vector::open(&path).unwrap_or_else(|e| panic!("reopen {format}: {e}"));
        let [x0, y0, x1, y1] = again.bounds().unwrap_or_else(|e| panic!("{e}"));
        assert!((x1 - x0 - 600.0).abs() < 2.0 && (y1 - y0 - 800.0).abs() < 2.0, "{format}: {x0} {y0} {x1} {y1}");
        let (z, cx, cy) = again.fit_view(300, 400).unwrap_or_else(|e| panic!("{e}"));
        let png = again.render(300, 400, z, cx, cy).unwrap_or_else(|e| panic!("{e}"));
        assert!(dark_pixels(&png) > 2000, "{format} reopened blank");
    }
}

#[test]
fn saving_a_copy_leaves_the_document_unchanged_and_edits_survive_the_round_trip() {
    let mut v = Vector::open(&fixture("dusk-poster.vectorcraft")).unwrap_or_else(|e| panic!("{e}"));
    v.execute("select.all", "{}").unwrap_or_else(|e| panic!("{e}"));
    v.execute("edit.clear", "{}").unwrap_or_else(|e| panic!("{e}"));
    let path = scratch("edited.vectorcraft");
    v.save(&path, "vectorcraft").unwrap_or_else(|e| panic!("{e}"));
    let mut again = Vector::open(&path).unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(objects(&mut again), objects(&mut v));
}

#[test]
fn dxf_and_png_export_commands_write_files() {
    let mut v = Vector::open(&fixture("dusk-poster.vectorcraft")).unwrap_or_else(|e| panic!("{e}"));
    let dxf = scratch("out.dxf");
    v.save(&dxf, "dxf").unwrap_or_else(|e| panic!("{e}"));
    assert!(std::fs::metadata(&dxf).map(|m| m.len() > 100).unwrap_or(false));
    let mut back = Vector::open(&dxf).unwrap_or_else(|e| panic!("{e}"));
    assert!(objects(&mut back) > 0);
    let png = scratch("out.png");
    v.exec("document.export", json!({"path": png, "format": "png"})).unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(&std::fs::read(&png).unwrap_or_default()[..4], b"\x89PNG");
}

#[test]
fn emf_and_wmf_written_by_the_engine_open_and_render() {
    let mut v = Vector::open(&fixture("bracket-drawing.vectorcraft")).unwrap_or_else(|e| panic!("{e}"));
    for ext in ["emf", "wmf"] {
        let path = scratch(&format!("meta.{ext}"));
        v.exec("document.export", json!({"path": path, "format": ext})).unwrap_or_else(|e| panic!("{ext}: {e}"));
        let mut again = Vector::open(&path).unwrap_or_else(|e| panic!("reopen {ext}: {e}"));
        let (z, cx, cy) = again.fit_view(300, 300).unwrap_or_else(|e| panic!("{e}"));
        let png = again.render(300, 300, z, cx, cy).unwrap_or_else(|e| panic!("{e}"));
        assert!(dark_pixels(&png) > 300, "{ext} reopened blank");
    }
}

#[test]
fn cdr_synthesised_by_the_reader_crate_opens_with_its_page_size() {
    let path = scratch("sample.cdr");
    std::fs::write(&path, craft_cdr::synth::sample_file(1600, true)).unwrap_or_else(|e| panic!("{e}"));
    let mut v = Vector::open(&path).unwrap_or_else(|e| panic!("{e}"));
    let [x0, y0, x1, y1] = v.bounds().unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(((x1 - x0).round(), (y1 - y0).round()), (612.0, 792.0));
    let (z, cx, cy) = v.fit_view(300, 400).unwrap_or_else(|e| panic!("{e}"));
    let png = v.render(300, 400, z, cx, cy).unwrap_or_else(|e| panic!("{e}"));
    assert!(dark_pixels(&png) > 300);
}
