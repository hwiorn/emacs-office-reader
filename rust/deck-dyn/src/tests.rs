use std::path::{Path, PathBuf};

use deckcraft_engine::Session;
use serde_json::{Value, json};

use crate::deck::{Deck, PointerAction, guard, mods_from_names};

const W: f64 = 1600.0;
const SECTIONS: [&str; 3] = ["Introduction", "Science", "In the Field"];

fn fixture_dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/deck")
}

/// The committed sample deck: deckcraft's sample presentation (8 slides, 3 sections) as PPTX.
/// Rewritten only when missing, so the fixture stays stable between runs.
fn fixture() -> PathBuf {
    let path = fixture_dir().join("sample.pptx");
    if !path.exists() {
        std::fs::create_dir_all(fixture_dir()).expect("fixture dir");
        let mut s = Session::new();
        deckcraft_engine::sample::open_sample(&mut s).expect("sample");
        s.execute("file.saveAs", &json!({"path": path.to_string_lossy(), "format": "pptx"})).expect("save fixture");
    }
    path
}

fn scratch(name: &str) -> PathBuf {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("target/test-out");
    std::fs::create_dir_all(&dir).expect("scratch dir");
    dir.join(name)
}

fn open() -> Deck {
    Deck::open(&fixture().to_string_lossy()).expect("open fixture")
}

/// Pixel centre of shape `id` at render width `W`.
fn centre(d: &Deck, id: u32) -> (f64, f64) {
    let [x, y, w, h] = d.shape_rect(id, W).expect("rect").expect("shape on slide");
    (x + w / 2.0, y + h / 2.0)
}

fn shape_ids(d: &Deck) -> Vec<u32> {
    d.session.doc().expect("doc").shapes().iter().map(|s| s.id.0).collect()
}

fn slide_texts(d: &Deck) -> Vec<String> {
    let st = d.session.doc().expect("doc");
    st.doc.slides.iter().map(|sl| sl.shapes.iter().filter_map(|x| x.text.as_ref()).map(|t| t.text()).collect::<Vec<_>>().join("/")).collect()
}

fn slide_titles(d: &Deck) -> Vec<String> {
    let st = d.session.doc().expect("doc");
    st.doc.slides.iter().map(|sl| sl.shapes.first().and_then(|x| x.text.as_ref()).map(|t| t.text()).unwrap_or_default()).collect()
}

fn all_text(d: &Deck) -> String {
    slide_texts(d).join("|")
}

#[test]
fn opens_fixture_with_slides_sections_and_size() {
    let d = open();
    assert_eq!(d.slide_count().unwrap(), 8);
    let (w, h) = d.slide_size().unwrap();
    assert!(w > 0.0 && h > 0.0, "slide size {w}x{h}");
    let secs = d.sections().unwrap();
    let names: Vec<&str> = secs.as_array().unwrap().iter().map(|s| s["name"].as_str().unwrap()).collect();
    assert_eq!(names, SECTIONS);
    let order: Vec<u64> = secs.as_array().unwrap().iter().flat_map(|s| s["slides"].as_array().unwrap().iter().map(|i| i.as_u64().unwrap())).collect();
    assert_eq!(order, (0..8).collect::<Vec<u64>>(), "every slide in one section, in order");
    assert!(!d.modified_p().unwrap());
}

#[test]
fn renders_every_slide_to_png_at_requested_width() {
    let mut d = open();
    let (sw, sh) = d.slide_size().unwrap();
    for i in 0..d.slide_count().unwrap() {
        let png = d.render_slide(i, 1600).unwrap();
        assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n");
        let width = u32::from_be_bytes(png[16..20].try_into().unwrap());
        let height = u32::from_be_bytes(png[20..24].try_into().unwrap());
        assert_eq!(width, 1600);
        assert!((f64::from(height) - 1600.0 * sh / sw).abs() <= 1.0, "height {height}");
        println!("render slide {i}: {:.1} ms, {} bytes", d.last_render_ms(), png.len());
    }
    let thumb = d.thumbnail(1, 192).unwrap();
    assert_eq!(u32::from_be_bytes(thumb[16..20].try_into().unwrap()), 192);
    println!("thumbnail slide 1: {:.1} ms", d.last_render_ms());
    assert!(d.render_slide(99, 100).is_err());
    assert!(d.render_slide(0, 0).is_err());
}

#[test]
fn hit_test_maps_pixels_to_shapes_and_resize_handles() {
    let mut d = open();
    d.goto_slide(1).unwrap();
    assert_eq!(d.current_slide().unwrap(), 1);
    let body = shape_ids(&d)[1];
    let (cx, cy) = centre(&d, body);
    let hit = d.hit_test(cx, cy, W).unwrap().expect("hit");
    assert_eq!(hit["kind"], "shape");
    assert_eq!(hit["id"], body);
    assert_eq!(d.hit_test(1.0, 1.0, W).unwrap(), None, "empty corner of the slide");

    d.set_selection(&[body]).unwrap();
    assert_eq!(d.selection().unwrap()["shapes"], json!([body]));
    let [x, y, w, h] = d.shape_rect(body, W).unwrap().unwrap();
    let hit = d.hit_test(x + w, y + h, W).unwrap().expect("handle");
    assert_eq!(hit, json!({"kind": "resize", "id": body, "handle": 4}));
}

#[test]
fn pointer_drag_moves_and_resizes_a_shape_as_one_undo_step() {
    let mut d = open();
    d.goto_slide(1).unwrap();
    let body = shape_ids(&d)[1];
    let mods = mods_from_names::<&str>(&[]);
    let [x0, y0, w0, h0] = d.shape_rect(body, W).unwrap().unwrap();

    // Press on the frame edge (inside the text area a click places the caret instead).
    let (px, py) = (x0 + 3.0, y0 + h0 / 2.0);
    d.pointer(PointerAction::Down, px, py, mods, W).unwrap();
    d.pointer(PointerAction::Drag, px + 60.0, py + 30.0, mods, W).unwrap();
    d.pointer(PointerAction::Up, px + 60.0, py + 30.0, mods, W).unwrap();
    let [x1, y1, w1, h1] = d.shape_rect(body, W).unwrap().unwrap();
    assert!((x1 - x0 - 60.0).abs() <= 4.5 && (y1 - y0 - 30.0).abs() <= 4.5, "moved to {x1},{y1} from {x0},{y0}");
    assert!((w1 - w0).abs() < 0.5 && (h1 - h0).abs() < 0.5);
    assert!(d.modified_p().unwrap());

    // Resize from the south-east handle of the now selected shape.
    assert_eq!(d.selection().unwrap()["shapes"], json!([body]));
    let (hx, hy) = (x1 + w1, y1 + h1);
    d.pointer(PointerAction::Down, hx, hy, mods, W).unwrap();
    d.pointer(PointerAction::Drag, hx + 80.0, hy + 40.0, mods, W).unwrap();
    d.pointer(PointerAction::Up, hx + 80.0, hy + 40.0, mods, W).unwrap();
    let [_, _, w2, h2] = d.shape_rect(body, W).unwrap().unwrap();
    // Edges snap to guides within the 4 px hit tolerance.
    assert!((w2 - w1 - 80.0).abs() <= 4.5 && (h2 - h1 - 40.0).abs() <= 4.5, "resized {x1},{y1} {w1}x{h1} to {w2}x{h2}");

    assert!(d.undo().unwrap());
    let [x3, y3, w3, h3] = d.shape_rect(body, W).unwrap().unwrap();
    assert!((w3 - w1).abs() < 0.5 && (h3 - h1).abs() < 0.5 && (x3 - x1).abs() < 0.5 && (y3 - y1).abs() < 0.5);
    assert!(d.undo().unwrap());
    let back = d.shape_rect(body, W).unwrap().unwrap();
    assert!(back.iter().zip([x0, y0, w0, h0]).all(|(a, b)| (a - b).abs() < 0.5), "{back:?}");
    assert!(!d.modified_p().unwrap(), "undoing to the saved state clears the modified flag");
    assert!(d.redo().unwrap());
    assert!(d.modified_p().unwrap());
}

#[test]
fn click_places_caret_then_keys_and_typing_edit_text() {
    let mut d = open();
    d.goto_slide(1).unwrap();
    let body = shape_ids(&d)[1];
    let none = mods_from_names::<&str>(&[]);
    let [x, y, _, _] = d.shape_rect(body, W).unwrap().unwrap();
    d.pointer(PointerAction::Down, x + 120.0, y + 60.0, none, W).unwrap();
    d.pointer(PointerAction::Up, x + 120.0, y + 60.0, none, W).unwrap();
    let sel = d.selection().unwrap();
    assert_eq!(sel["text"]["shape"], body, "click in the body enters text editing: {sel}");
    let [cx1, cy1, cx2, cy2] = d.caret_rect(W).unwrap().expect("caret");
    assert!(cy2 > cy1 && cx1 >= x && cx2 >= x, "caret {cx1},{cy1}-{cx2},{cy2}");

    d.key("Home", none).unwrap();
    d.type_text("Hello ").unwrap();
    let caret_after = d.selection().unwrap()["text"]["caret"][1].clone();
    assert_eq!(caret_after, 6);
    d.key("Backspace", none).unwrap();
    d.type_text("! ").unwrap();
    assert!(all_text(&d).contains("Hello! "), "{}", all_text(&d));
    d.key("Escape", none).unwrap();
    assert!(d.selection().unwrap()["text"].is_null());
    assert!(d.caret_rect(W).unwrap().is_none());
}

#[test]
fn notes_and_slide_commands_with_undo_redo() {
    let mut d = open();
    assert_eq!(d.notes(0).unwrap(), d.notes(0).unwrap());
    d.set_notes(0, "Speaker notes from Emacs").unwrap();
    assert_eq!(d.notes(0).unwrap(), "Speaker notes from Emacs");
    assert!(d.notes(99).is_err());
    assert!(d.slide_text(0).unwrap().contains("Northern Lights"));
    assert!(d.slide_text(99).is_err());

    let n = d.slide_count().unwrap();
    d.execute("slide.new", r#"{"layout": "titleOnly", "title": "Added", "at": 1}"#).unwrap();
    assert_eq!(d.slide_count().unwrap(), n + 1);
    d.execute("slide.duplicate", r#"{"index": 1}"#).unwrap();
    assert_eq!(d.slide_count().unwrap(), n + 2);
    d.execute("slide.delete", r#"{"index": 2}"#).unwrap();
    assert_eq!(d.slide_count().unwrap(), n + 1);
    d.execute("slide.move", r#"{"from": 1, "to": 0}"#).unwrap();
    assert_eq!(slide_titles(&d)[0], "Added");

    assert!(d.undo().unwrap());
    assert_eq!(slide_titles(&d)[1], "Added", "undo moves the slide back");
    assert!(d.redo().unwrap());
    assert_eq!(slide_titles(&d)[0], "Added");
    assert!(!d.redo().unwrap(), "nothing left to redo");

    let err = d.execute("no.such.command", "{}").unwrap_err();
    assert!(err.contains("no.such.command"), "{err}");
    assert!(d.execute("slide.go", "not json").is_err());
}

#[test]
fn commands_list_every_engine_command() {
    let d = open();
    let cmds: Value = serde_json::from_str(&d.commands().unwrap()).unwrap();
    let ids: Vec<&str> = cmds.as_array().unwrap().iter().map(|c| c["id"].as_str().unwrap()).collect();
    assert_eq!(ids.len(), 332);
    for id in ["edit.undo", "slide.new", "file.saveAs", "text.insert", "shape.move"] {
        assert!(ids.contains(&id), "{id} missing");
    }
}

#[test]
fn save_and_reopen_keeps_edits_and_clears_modified() {
    let mut d = open();
    d.goto_slide(1).unwrap();
    let body = shape_ids(&d)[1];
    d.set_selection(&[body]).unwrap();
    d.type_text("Replaced body").unwrap();
    d.key("Escape", mods_from_names::<&str>(&[])).unwrap();
    d.set_notes(1, "Saved notes").unwrap();
    d.execute("slide.new", r#"{"layout": "titleOnly", "title": "Appended"}"#).unwrap();
    assert!(d.modified_p().unwrap());

    let out = scratch("saved.pptx");
    d.save(&out.to_string_lossy()).unwrap();
    assert!(!d.modified_p().unwrap());
    assert!(d.undo().unwrap(), "saving keeps the undo history");
    assert!(d.modified_p().unwrap());

    let r = Deck::open(&out.to_string_lossy()).unwrap();
    assert_eq!(r.slide_count().unwrap(), 9);
    assert_eq!(r.notes(1).unwrap(), "Saved notes");
    let text = all_text(&r);
    assert!(text.contains("Replaced body") && text.contains("Appended"), "{text}");
    let names: Vec<String> = r.sections().unwrap().as_array().unwrap().iter().map(|s| s["name"].as_str().unwrap().to_string()).collect();
    assert_eq!(names, SECTIONS);
}

#[test]
fn new_deck_and_missing_file() {
    let d = Deck::new_blank().unwrap();
    assert_eq!(d.slide_count().unwrap(), 1);
    assert!(!d.modified_p().unwrap());
    let err = Deck::open("/nonexistent/deck.pptx").err().expect("missing file is an error");
    assert!(!err.is_empty());
}

#[test]
fn guard_turns_panics_into_errors() {
    let r: Result<(), String> = guard(|| panic!("boom {}", 7));
    assert_eq!(r.unwrap_err(), "panic in deck module: boom 7");
    assert_eq!(guard(|| Ok::<_, String>(3)).unwrap(), 3);
}

#[test]
fn modifier_names_follow_emacs_event_modifiers() {
    let m = mods_from_names(&["shift", "control", "click"]);
    assert!(m.shift && m.cmd && !m.alt);
    let m = mods_from_names(&["meta", "super"]);
    assert!(!m.shift && m.cmd && m.alt);
    assert_eq!(PointerAction::parse("double-click").unwrap(), PointerAction::DoubleClick);
    assert!(PointerAction::parse("wiggle").is_err());
}

#[test]
fn a_command_that_opens_a_dialog_returns_the_request() {
    let mut d = open();
    d.execute("insert.dateTime", "{}").unwrap();
    let requests: Value = serde_json::from_str(&d.take_ui_requests().unwrap()).unwrap();
    assert_eq!(requests[0]["kind"], "dialog", "{requests}");
    assert_eq!(requests[0]["id"], "dateTime");
    assert!(requests[0]["params"].is_object());
    let again: Value = serde_json::from_str(&d.take_ui_requests().unwrap()).unwrap();
    assert_eq!(again, json!([]), "taking empties the queue");
}

#[test]
fn requests_of_an_earlier_command_do_not_leak_into_the_next_one() {
    let mut d = open();
    d.execute("insert.dateTime", "{}").unwrap();
    d.execute("slide.next", "{}").unwrap();
    let requests: Value = serde_json::from_str(&d.take_ui_requests().unwrap()).unwrap();
    assert_eq!(requests, json!([]));
}

#[test]
fn recovery_saves_into_the_folder_the_adapter_was_given() {
    let dir = scratch("recovery");
    let _ = std::fs::remove_dir_all(&dir);
    let mut d = open();
    let err = d.execute("file.recovery.save", "{}").unwrap_err();
    assert!(err.contains("no recovery folder"), "{err}");
    d.set_recovery_dir(&dir.to_string_lossy());
    d.execute("slide.new", r#"{"layout": "titleOnly", "title": "Unsaved"}"#).unwrap();
    let written: Value = serde_json::from_str(&d.execute("file.recovery.save", "{}").unwrap()).unwrap();
    assert_eq!(written["written"], 1, "{written}");
    let entries = std::fs::read_dir(&dir).expect("recovery folder exists").count();
    assert!(entries > 0, "the autosave file landed in {dir:?}");
}

/// Mean of the red channel of a PNG (0..=255).
fn mean_red(png: &[u8]) -> f64 {
    let image = office_common::image::decode_png(png).expect("png");
    let reds = image.pixels.chunks_exact(4).map(|p| f64::from(p[0]));
    let count = (image.width * image.height) as f64;
    reds.sum::<f64>() / count
}

fn png_size(png: &[u8]) -> (u32, u32) {
    let image = office_common::image::decode_png(png).expect("png");
    (image.width, image.height)
}

#[test]
fn inverted_slides_and_thumbnails_are_dark_and_rotation_turns_them() {
    let mut d = open();
    let light = d.render_slide_as(0, 800, 0, false).unwrap();
    let dark = d.render_slide_as(0, 800, 0, true).unwrap();
    assert!(mean_red(&light) > 200.0, "the sample slide is light: {}", mean_red(&light));
    assert!(mean_red(&dark) < 50.0, "inverted it is dark: {}", mean_red(&dark));
    assert!(mean_red(&d.thumbnail_as(0, 192, 0, true).unwrap()) < 50.0);
    assert_eq!(d.render_slide_as(0, 800, 0, false).unwrap(), light, "no transform changes nothing");
    let turned = d.render_slide_as(0, 800, 90, false).unwrap();
    let (w, h) = (png_size(&light), png_size(&turned));
    assert_eq!((w.0, w.1), (h.1, h.0), "a quarter turn swaps width and height");
}

#[test]
fn masters_list_their_layouts_and_render() {
    let mut d = open();
    let masters = d.masters().expect("masters");
    let layouts = masters[0]["layouts"].as_array().expect("layouts");
    assert!(layouts.iter().any(|l| l == "Title Slide"), "{masters}");
    let master = d.render_layout_as(0, None, 400, 0, false).expect("master png");
    let layout = d.render_layout_as(0, Some(2), 400, 0, false).expect("layout png");
    assert!(master.starts_with(b"\x89PNG") && layout.starts_with(b"\x89PNG"));
    assert_ne!(master, layout, "the master and a layout draw differently");
    assert!(d.render_layout_as(5, None, 400, 0, false).is_err());
    assert!(d.render_layout_as(0, Some(99), 400, 0, false).is_err());
}

#[test]
fn query_keeps_the_ui_requests_the_last_command_queued() {
    let mut d = open();
    d.execute("design.fonts", "{}").expect("opens the fonts dialog");
    let inspect = d.query("document.inspect", "{}").expect("inspect");
    assert!(inspect.contains("\"slides\""));
    let requests: Value = serde_json::from_str(&d.take_ui_requests().expect("requests")).expect("json");
    assert_eq!(requests[0]["kind"], "dialog", "{requests}");
    // A plain execute still starts with an empty queue.
    d.execute("design.fonts", "{}").expect("again");
    d.execute("document.inspect", "{}").expect("inspect");
    let after: Value = serde_json::from_str(&d.take_ui_requests().expect("requests")).expect("json");
    assert_eq!(after, json!([]));
}
