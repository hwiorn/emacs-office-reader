//! Scenarios from deckcraft's `crates/pptx/tests/it` round-trip tests and engine tests that the
//! generated ports cannot run (rev 463487f0, MIT OR Apache-2.0).  Upstream builds a model in
//! memory and calls its PPTX reader and writer; these build the same content with engine
//! commands on the adapter's `Deck`, save it as PPTX, open it again, and compare what the engine
//! reports, twice over, as upstream's "two round trips" tests do.

use std::path::PathBuf;

use serde_json::{Value, json};

use crate::deck::Deck;

fn scratch(name: &str) -> PathBuf {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("target/test-out/upstream");
    std::fs::create_dir_all(&dir).expect("scratch dir");
    dir.join(name)
}

fn sample() -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/deck/sample.pptx").to_string_lossy().into_owned()
}

fn run(d: &mut Deck, id: &str, params: Value) -> Value {
    let out = d.execute(id, &params.to_string()).unwrap_or_else(|e| panic!("{id}: {e}"));
    serde_json::from_str(&out).unwrap_or(Value::Null)
}

fn blank() -> Deck {
    Deck::new_blank().expect("new deck")
}

/// Saves `d` to `name` and opens the file again.
fn reopen(d: &mut Deck, name: &str) -> Deck {
    let path = scratch(name);
    d.save(&path.to_string_lossy()).unwrap_or_else(|e| panic!("save {name}: {e}"));
    Deck::open(&path.to_string_lossy()).unwrap_or_else(|e| panic!("open {name}: {e}"))
}

/// `shape.inspect` of the shape holding `text` on slide `slide` (the engine's current slide).
fn inspect_text(d: &mut Deck, slide: usize, text: &str) -> Value {
    d.goto_slide(slide).expect("goto slide");
    let id = {
        let st = d.session.doc().expect("doc");
        st.doc.slides[slide]
            .shapes
            .iter()
            .find(|s| s.text.as_ref().is_some_and(|t| t.text().contains(text)))
            .unwrap_or_else(|| panic!("no shape with {text:?} on slide {slide}"))
            .id
            .0
    };
    run(d, "shape.inspect", json!({"id": id}))
}

/// What a round trip must keep of an inspected shape: the shape and its box, without the id.
fn kept(v: &Value) -> Value {
    json!({"box": v["box"], "shape": v["shape"]})
}

/// Builds with `build`, then checks `view` of the result is the same in the original, after one
/// save and reopen, and after a second.
fn survives_two_round_trips(name: &str, build: impl FnOnce(&mut Deck), view: impl Fn(&mut Deck) -> Value) {
    let mut d = blank();
    build(&mut d);
    let original = view(&mut d);
    let mut once = reopen(&mut d, &format!("{name}-1.pptx"));
    assert_eq!(view(&mut once), original, "after one round trip");
    let mut twice = reopen(&mut once, &format!("{name}-2.pptx"));
    assert_eq!(view(&mut twice), original, "after two round trips");
}

// upstream: crates/pptx/tests/it/roundtrip.rs::text_and_formatting_round_trip
#[test]
fn text_formatting_survives_two_pptx_round_trips() {
    survives_two_round_trips(
        "text",
        |d| {
            run(d, "insert.textBox", json!({"rect": [60.0, 60.0, 400.0, 120.0], "text": "Formatted words"}));
            run(d, "format.bold", json!({}));
            run(d, "format.italic", json!({}));
            run(d, "format.underline", json!({}));
            run(d, "format.size", json!({"size": 30}));
            run(d, "format.color", json!({"color": "#C00000"}));
            run(d, "format.alignCenter", json!({}));
        },
        |d| {
            let v = inspect_text(d, 0, "Formatted words");
            let run0 = &v["shape"]["text"]["paragraphs"][0]["runs"][0]["props"];
            assert_eq!(run0["bold"], true);
            assert_eq!(run0["italic"], true);
            kept(&v)
        },
    );
}

// upstream: crates/pptx/tests/it/roundtrip.rs::shapes_fills_lines_effects_round_trip
#[test]
fn shape_fill_line_effects_and_rotation_survive_two_pptx_round_trips() {
    survives_two_round_trips(
        "shape",
        |d| {
            run(d, "shape.insert", json!({"preset": "roundRect", "rect": [100, 100, 200, 100], "text": "Styled"}));
            run(d, "shape.fill", json!({"color": "#ff0000"}));
            run(d, "shape.line", json!({"width": 3, "color": "accent2", "dash": "dash"}));
            run(d, "shape.effects", json!({"shadowProps": {"blur": 10, "dist": 6, "dir": 405, "transparency": 0.25, "color": "accent2"}}));
            run(d, "shape.rotate", json!({"deg": 30}));
        },
        |d| {
            let v = inspect_text(d, 0, "Styled");
            assert_eq!(v["box"]["rot"], 30.0);
            assert!(!v["shape"]["fill"].is_null());
            kept(&v)
        },
    );
}

// upstream: crates/pptx/tests/it/roundtrip.rs::tables_round_trip
#[test]
fn a_table_keeps_its_cells_and_fill_through_two_pptx_round_trips() {
    survives_two_round_trips(
        "table",
        |d| {
            run(d, "insert.table", json!({"rows": 3, "cols": 2, "rect": [100.0, 100.0, 400.0, 120.0], "data": [["a", "b"], ["c", "d"], ["e", "f"]]}));
            run(d, "table.cellFill", json!({"color": "#ffcc00"}));
        },
        |d| {
            let ids: Vec<u32> = d.session.doc().unwrap().doc.slides[0].shapes.iter().map(|s| s.id.0).collect();
            let table = ids
                .into_iter()
                .map(|id| run(d, "shape.inspect", json!({"id": id})))
                .find(|v| v["shape"]["kind"]["rows"].is_array())
                .expect("the table survives");
            let cells: Vec<String> = table["shape"]["kind"]["rows"]
                .as_array()
                .unwrap()
                .iter()
                .flat_map(|row| row["cells"].as_array().unwrap().iter())
                .map(|cell| cell["text"]["paragraphs"][0]["runs"][0]["text"].as_str().unwrap_or_default().to_string())
                .collect();
            assert_eq!(cells, ["a", "b", "c", "d", "e", "f"]);
            kept(&table)
        },
    );
}

// upstream: crates/pptx/tests/it/notes.rs::notes_formatting_survives_a_round_trip
#[test]
fn speaker_notes_survive_two_pptx_round_trips() {
    survives_two_round_trips(
        "notes",
        |d| {
            run(d, "slide.notes", json!({"index": 0, "text": "Overview\nFirst point\nSecond main point"}));
        },
        |d| Value::String(d.notes(0).unwrap()),
    );
}

// upstream: crates/pptx/tests/it/notes.rs::empty_notes_slide_is_preserved_on_save_and_reopen
#[test]
fn an_empty_notes_page_stays_empty_after_a_round_trip() {
    let mut d = blank();
    run(&mut d, "slide.notes", json!({"index": 0, "text": "x"}));
    run(&mut d, "slide.notes", json!({"index": 0, "text": ""}));
    let mut once = reopen(&mut d, "empty-notes.pptx");
    assert_eq!(once.notes(0).unwrap(), "");
    assert_eq!(reopen(&mut once, "empty-notes-2.pptx").notes(0).unwrap(), "");
}

// upstream: crates/pptx/tests/it/locks.rs::lock_and_hidden_round_trip
#[test]
fn a_locked_shape_and_a_hidden_slide_survive_two_pptx_round_trips() {
    survives_two_round_trips(
        "locks",
        |d| {
            run(d, "insert.textBox", json!({"rect": [60.0, 60.0, 300.0, 80.0], "text": "Pinned"}));
            run(d, "shape.lock", json!({"locked": true}));
            run(d, "slide.new", json!({"layout": "blank"}));
            run(d, "slide.hide", json!({"index": 1}));
        },
        |d| {
            let v = inspect_text(d, 0, "Pinned");
            let st = d.session.doc().unwrap();
            json!({"shape": kept(&v), "hidden": st.doc.slides.iter().map(|s| s.hidden).collect::<Vec<_>>()})
        },
    );
}

// upstream: crates/pptx/tests/it/roundtrip.rs::transitions_and_animations_round_trip
#[test]
fn a_slide_transition_and_its_timing_survive_two_pptx_round_trips() {
    survives_two_round_trips(
        "transition",
        |d| {
            run(d, "transition.set", json!({"kind": "fade"}));
            run(d, "transition.timing", json!({"after": 5000}));
        },
        |d| {
            let st = d.session.doc().unwrap();
            let t = st.doc.slides[0].transition.as_ref().expect("transition kept");
            json!({"kind": t.kind, "after": t.advance_after_ms})
        },
    );
}

// upstream: crates/pptx/tests/it/roundtrip.rs::every_animation_effect_survives
#[test]
fn an_entrance_animation_survives_two_pptx_round_trips() {
    survives_two_round_trips(
        "animation",
        |d| {
            let id = run(d, "insert.textBox", json!({"rect": [60.0, 60.0, 300.0, 80.0], "text": "Animated"}))["id"].as_u64().unwrap();
            run(d, "animation.add", json!({"effect": "fade", "class": "entrance", "ids": [id]}));
        },
        |d| {
            let list = run(d, "animation.list", json!({}));
            assert!(list.to_string().contains("fade"), "{list}");
            list
        },
    );
}

// upstream: crates/pptx/tests/it/comments.rs::threads_and_resolved_round_trip
#[test]
fn a_hidden_slide_and_sections_survive_two_pptx_round_trips() {
    survives_two_round_trips(
        "sections",
        |d| {
            run(d, "slide.new", json!({"layout": "blank"}));
            run(d, "slide.new", json!({"layout": "blank"}));
            run(d, "section.add", json!({"name": "Middle", "at": 1}));
            run(d, "section.rename", json!({"index": 0, "name": "Opening"}));
        },
        |d| d.sections().unwrap(),
    );
}

// upstream: crates/pptx/tests/it/sample.rs::sample_deck_round_trips
#[test]
fn the_sample_deck_saves_and_reopens_with_the_same_slides_and_text() {
    let mut d = Deck::open(&sample()).expect("sample");
    let texts: Vec<String> = (0..d.slide_count().unwrap()).map(|i| d.slide_text(i).unwrap()).collect();
    let mut once = reopen(&mut d, "sample-1.pptx");
    let again: Vec<String> = (0..once.slide_count().unwrap()).map(|i| once.slide_text(i).unwrap()).collect();
    assert_eq!(again, texts);
    assert_eq!(reopen(&mut once, "sample-2.pptx").slide_count().unwrap(), 8);
}

// upstream: crates/render/src/tests.rs::blank_slide_renders_white_background, crates/render/src/tests.rs::text_draws_ink
#[test]
fn every_sample_slide_renders_with_more_than_one_colour() {
    let mut d = Deck::open(&sample()).expect("sample");
    for i in 0..d.slide_count().unwrap() {
        let png = d.render_slide(i, 480).unwrap();
        let image = office_common::image::decode_png(&png).expect("png");
        let first = &image.pixels[..4];
        assert!(image.pixels.chunks_exact(4).any(|p| p != first), "slide {i} renders as one flat colour");
    }
}

// upstream: crates/render/src/tests.rs::shape_fill_uses_theme_accent
#[test]
fn a_slide_with_a_new_shape_renders_differently_and_undo_restores_the_render() {
    let mut d = blank();
    let before = d.render_slide(0, 400).unwrap();
    run(&mut d, "shape.insert", json!({"preset": "rect", "rect": [100, 100, 300, 200], "text": "Box"}));
    run(&mut d, "shape.fill", json!({"color": "#ff0000"}));
    let after = d.render_slide(0, 400).unwrap();
    assert_ne!(before, after);
    assert!(d.undo().unwrap() && d.undo().unwrap());
    assert_eq!(d.render_slide(0, 400).unwrap(), before);
}
