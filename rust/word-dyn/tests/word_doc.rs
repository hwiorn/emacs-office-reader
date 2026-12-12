//! The adapter on a real DOCX fixture (`test/fixtures/word/sample.docx`, written by
//! `examples/make_fixture.rs`): open, render, positions, editing, undo steps, changed pages,
//! save and reopen.

use std::path::PathBuf;
use std::time::Instant;

use office_reader_word_dyn::word::{CharPos, Direction, PageRect, Unit, WordDoc, registry};
use serde_json::json;
use wordcraft_doc::StoryRef;

fn fixture() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/word/sample.docx")
}

fn open() -> WordDoc {
    WordDoc::open(&fixture()).expect("open fixture")
}

fn scratch(name: &str) -> PathBuf {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    std::fs::create_dir_all(&dir).expect("tmp dir");
    dir.join(name)
}

/// The start of the first body paragraph whose text begins with `prefix`.
fn para_starting(doc: &mut WordDoc, prefix: &str) -> CharPos {
    let text = doc.text();
    let index = text.lines().position(|l| l.starts_with(prefix)).unwrap_or_else(|| panic!("no paragraph starting {prefix:?}"));
    // Body paragraphs before the table are top-level blocks in text order.
    CharPos { story: Default::default(), path: vec![index as u32], ch: 0 }
}

fn png_size(png: &[u8]) -> (u32, u32) {
    assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n", "PNG magic");
    let be = |i: usize| u32::from_be_bytes(png[i..i + 4].try_into().expect("4 bytes"));
    (be(16), be(20))
}

#[test]
fn opens_and_renders_pages() {
    let mut doc = open();
    let pages = doc.page_count();
    assert!(pages >= 3, "fixture has several pages, got {pages}");
    let (w, h) = doc.page_size(0).expect("size");
    assert!(w > 500.0 && h > 700.0, "a Letter or A4 page in points: {w}x{h}");
    let png = doc.render_page(1, 800, false).expect("render");
    let (pw, ph) = png_size(&png);
    assert_eq!(pw, 800);
    assert!((ph as f32 - h * 800.0 / w).abs() <= 1.0, "height follows the page's aspect: {ph}");
    assert!(png.len() > 10_000, "a page with text is not blank: {} bytes", png.len());
    assert!(doc.render_page(pages, 800, false).is_err(), "page past the end");
    assert!(doc.text().contains("한국어 문단입니다"));
}

#[test]
fn outline_lists_headings_with_levels_and_pages() {
    let mut doc = open();
    let outline = doc.outline();
    let titles: Vec<(u8, &str)> = outline.iter().map(|h| (h.level, h.title.as_str())).collect();
    assert_eq!(titles, [(1, "Summary"), (1, "Background"), (1, "Findings"), (2, "First finding"), (1, "Recommendations")]);
    assert!(outline.iter().all(|h| h.page == 0 && h.pos.ch == 0));
}

#[test]
fn hit_and_caret_round_trip() {
    let mut doc = open();
    let width = 1000;
    let (w, _) = doc.page_size(0).expect("size");
    let scale = width as f32 / w;
    let korean = para_starting(&mut doc, "한국어");
    for ch in [0, 1, 2, 5, 9] {
        let pos = CharPos { ch, ..korean.clone() };
        let r = doc.caret_rect(&pos).expect("caret").expect("caret is on a page");
        assert_eq!(r.page, 0);
        let hit = doc.hit(0, (r.x + 0.5) * scale, (r.y + r.h / 2.0) * scale, width).expect("hit").expect("hit lands");
        assert_eq!(hit, pos, "hit at the caret of {ch}");
    }
}

#[test]
fn positions_count_characters_not_bytes() {
    let mut doc = open();
    let korean = para_starting(&mut doc, "한국어");
    let a = CharPos { ch: 4, ..korean.clone() };
    let b = CharPos { ch: 6, ..korean.clone() };
    doc.set_selection(&a, &b).expect("select");
    let (anchor, focus) = doc.selection().expect("selection");
    assert_eq!((anchor, focus), (a.clone(), b.clone()));
    let selected = doc.execute("document.selection", &json!({})).expect("selection json");
    assert!(selected.to_string().contains("문단"), "the engine selected characters 4..6: {selected}");
    // Positions in command JSON are characters both ways.
    let r = doc
        .execute("select.range", &json!({"anchor": {"story": "body", "path": korean.path, "off": 1}, "focus": {"story": "body", "path": korean.path, "off": 3}}))
        .expect("select.range");
    assert_eq!(r["focus"]["off"], json!(3), "result focus in characters: {r}");
    assert_eq!(doc.selection().expect("selection").1.ch, 3);
    let rects = doc.selection_rects(&a, &b).expect("rects");
    assert_eq!(rects.len(), 1);
    assert!(rects[0].w > 10.0);
}

#[test]
fn korean_insert_bold_backspace_save_reopen() {
    let mut doc = open();
    assert!(!doc.modified());
    let korean = para_starting(&mut doc, "한국어");
    doc.set_selection(&korean, &korean).expect("caret");
    let after = doc.insert_text("한글 테스트").expect("insert");
    assert_eq!(after.ch, 6, "caret after six characters");
    assert!(doc.text().contains("한글 테스트한국어 문단입니다"));
    assert!(doc.modified());
    doc.set_selection(&korean, &CharPos { ch: 2, ..korean.clone() }).expect("select 한글");
    doc.execute("format.bold", &json!({})).expect("bold");
    assert_eq!(doc.execute("format.state", &json!({})).expect("state")["bold"], json!(true));
    let end = CharPos { ch: 6, ..korean.clone() };
    doc.set_selection(&end, &end).expect("caret");
    doc.execute("text.backspace", &json!({})).expect("backspace");
    assert!(doc.text().contains("한글 테스한국어"), "backspace took one character");
    assert_eq!(doc.undo_history()[..3], ["Backspace", "Bold", "Typing"]);

    let saved = scratch("korean.docx");
    doc.save(&saved).expect("save");
    assert!(!doc.modified(), "saved");
    let mut reopened = WordDoc::open(&saved).expect("reopen");
    assert!(reopened.text().contains("한글 테스한국어 문단입니다"));
    let start = para_starting(&mut reopened, "한글");
    reopened.set_selection(&CharPos { ch: 1, ..start.clone() }, &CharPos { ch: 1, ..start }).expect("caret");
    assert_eq!(reopened.execute("format.state", &json!({})).expect("state")["bold"], json!(true), "bold survives the save");

    assert!(doc.undo().expect("undo"));
    assert!(doc.modified(), "undo away from the saved state");
    assert!(doc.redo().expect("redo"));
    assert!(!doc.modified(), "redo back to the saved state");
}

#[test]
fn undo_to_the_opened_state_clears_modified() {
    let mut doc = open();
    let p = para_starting(&mut doc, "Explain");
    doc.set_selection(&p, &p).expect("caret");
    doc.insert_text("x").expect("insert");
    assert!(doc.modified());
    assert!(doc.undo().expect("undo"));
    assert!(!doc.modified());
    assert!(!doc.undo().expect("nothing left to undo"));
}

fn typing_steps(doc: &WordDoc) -> usize {
    doc.undo_history().iter().filter(|l| *l == "Typing").count()
}

#[test]
fn undo_boundaries_split_typing() {
    let mut doc = open();
    let p = para_starting(&mut doc, "Explain");
    doc.set_selection(&p, &p).expect("caret");
    // Without a boundary the engine merges consecutive typing into one step.
    doc.insert_text("ab").expect("type");
    doc.insert_text("cd").expect("type");
    assert_eq!(typing_steps(&doc), 1);
    doc.undo_boundary();
    doc.insert_text("ef").expect("type");
    assert_eq!(typing_steps(&doc), 2, "explicit boundary");
    assert!(doc.undo().expect("undo"));
    assert!(doc.text().contains("abcdExplain"), "undo took back only the second word");

    let mut doc = open();
    doc.set_selection(&p, &p).expect("caret");
    doc.insert_text("one ").expect("type");
    doc.insert_text("two").expect("type");
    assert_eq!(typing_steps(&doc), 2, "a space ends the word's step");

    let mut doc = open();
    doc.set_selection(&p, &p).expect("caret");
    doc.insert_text("a").expect("type");
    doc.move_caret(Direction::Left, Unit::Char, false).expect("move");
    doc.insert_text("b").expect("type");
    assert_eq!(typing_steps(&doc), 2, "a caret move ends the step");

    let mut doc = open();
    doc.set_selection(&p, &p).expect("caret");
    doc.insert_text("a").expect("type");
    std::thread::sleep(office_reader_word_dyn::word::TYPING_PAUSE + std::time::Duration::from_millis(50));
    doc.insert_text("b").expect("type");
    assert_eq!(typing_steps(&doc), 2, "a pause ends the step");
}

#[test]
fn changed_pages_follow_the_edit() {
    let mut doc = open();
    assert_eq!(doc.changed_pages(), Vec::<usize>::new());
    let p = para_starting(&mut doc, "Explain");
    doc.set_selection(&p, &p).expect("caret");
    doc.insert_text("x").expect("insert");
    assert_eq!(doc.changed_pages(), [0]);
    assert_eq!(doc.changed_pages(), Vec::<usize>::new(), "nothing since");
    let last = doc.page_count() - 1;
    doc.execute("caret.docEnd", &json!({})).expect("end");
    doc.insert_text("y").expect("insert");
    assert_eq!(doc.changed_pages(), [last]);
}

#[test]
fn caret_moves_cross_table_cells() {
    let mut doc = open();
    doc.execute("edit.find", &json!({"text": "A1 cell"})).expect("find");
    let (_, a1_end) = doc.selection().expect("selection");
    assert_eq!(a1_end.path.len(), 4, "inside a table cell: {a1_end:?}");
    doc.set_selection(&a1_end, &a1_end).expect("caret");
    let b1 = doc.move_caret(Direction::Right, Unit::Char, false).expect("right");
    assert_eq!(b1.path[0], a1_end.path[0], "same table");
    assert_eq!((b1.path[1], b1.path[2], b1.ch), (0, 1, 0), "row 0, cell 1, start");
    let a2 = doc.move_caret(Direction::Down, Unit::Line, false).expect("down");
    assert_eq!((a2.path[1], a2.path[2]), (1, 1), "down into row 1, same column");
    let extended = doc.move_caret(Direction::Right, Unit::Word, true).expect("extend");
    let (anchor, focus) = doc.selection().expect("selection");
    assert_eq!((anchor, focus.clone()), (a2, extended.clone()));
    assert!(focus.ch > 0);
}

#[test]
fn caret_down_flows_from_one_column_into_the_next() {
    let mut doc = open();
    doc.execute("edit.find", &json!({"text": "Column text 0 "})).expect("find");
    let (start, _) = doc.selection().expect("selection");
    doc.set_selection(&start, &start).expect("caret");
    let first = doc.caret_rect(&start).expect("caret").expect("on a page");
    let (w, _) = doc.page_size(first.page).expect("size");
    assert!(first.x < w / 2.0, "starts in the left column");
    let mut prev = first;
    let mut prev_pos = start;
    for _ in 0..400 {
        let pos = doc.move_caret(Direction::Down, Unit::Line, false).expect("down");
        let r = doc.caret_rect(&pos).expect("caret").expect("on a page");
        if r.page == prev.page && prev.x < w / 2.0 && r.x > w / 2.0 {
            assert!(r.y < prev.y, "the next column starts at the top: {prev:?} -> {r:?}");
            let back = doc.move_caret(Direction::Up, Unit::Line, false).expect("up");
            assert_eq!(back, prev_pos, "up from the top of a column is the foot of the one before");
            return;
        }
        prev = r;
        prev_pos = pos;
    }
    panic!("never reached the right column");
}

#[test]
fn vertical_moves_keep_the_goal_x() {
    let mut doc = open();
    doc.execute("edit.find", &json!({"text": "Filler paragraph 0 with enough"})).expect("find");
    let (start, _) = doc.selection().expect("selection");
    let mid = CharPos { ch: 60, ..start };
    doc.set_selection(&mid, &mid).expect("caret");
    let x0 = doc.caret_rect(&mid).expect("caret").expect("on page").x;
    doc.move_caret(Direction::Down, Unit::Line, false).expect("down");
    doc.move_caret(Direction::Down, Unit::Line, false).expect("down");
    doc.move_caret(Direction::Up, Unit::Line, false).expect("up");
    let back = doc.move_caret(Direction::Up, Unit::Line, false).expect("up");
    assert_eq!(back, mid, "two down and two up come back");
    assert!((doc.caret_rect(&back).expect("caret").expect("on page").x - x0).abs() < 0.5);
    let home = doc.move_caret(Direction::Up, Unit::Document, false).expect("doc start");
    assert_eq!((home.path, home.ch), (vec![0], 0));
}

#[test]
fn command_catalog_and_shortcuts() {
    let all = registry().describe();
    assert_eq!(all.as_array().map(Vec::len), Some(685));
    assert_eq!(registry().by_shortcut("Mod+B").map(|c| c.id), Some("format.bold"));
    let mut doc = open();
    let err = doc.execute("no.such", &json!({})).expect_err("unknown command");
    assert!(err.contains("no.such"), "{err}");
}

#[test]
fn edit_relayout_render_latency() {
    let mut doc = open();
    let p = para_starting(&mut doc, "Explain");
    doc.set_selection(&p, &p).expect("caret");
    doc.render_page(0, 1000, false).expect("warm");
    let mut worst = 0.0f64;
    for t in ["가", "a", "나다", "b"] {
        let t0 = Instant::now();
        doc.insert_text(t).expect("insert");
        let changed = doc.changed_pages();
        let png = doc.render_page(changed[0], 1000, false).expect("render");
        let ms = t0.elapsed().as_secs_f64() * 1e3;
        assert!(!png.is_empty());
        worst = worst.max(ms);
        println!("latency insert {t:?} + relayout + changed-pages + render page {} @1000px: {ms:.1} ms", changed[0] + 1);
    }
    assert!(worst < 500.0, "an edit shows within half a second: {worst:.1} ms");
}

#[test]
fn ui_requests_queued_by_a_command_are_returned_once() {
    let mut doc = open();
    assert_eq!(doc.take_ui_requests(), Vec::<serde_json::Value>::new());
    doc.execute("layout.pageSetup", &json!({})).unwrap();
    assert_eq!(doc.take_ui_requests(), vec![json!({"open": "pageSetup"})]);
    assert!(doc.take_ui_requests().is_empty(), "taking empties the queue");
}

fn focus(doc: &WordDoc) -> CharPos {
    doc.selection().expect("selection").1
}

fn linear(doc: &mut WordDoc) -> String {
    doc.execute("equation.get", &json!({})).expect("equation.get")["linear"].as_str().expect("linear").to_string()
}

#[test]
fn typing_in_an_equation_goes_to_the_equation() {
    let mut doc = open();
    let before = doc.text();
    doc.execute("insert.equation", &json!({"linear": "x"})).unwrap();
    doc.insert_text("y").unwrap();
    assert!(linear(&mut doc).contains('y'), "equation: {}", linear(&mut doc));
    assert!(doc.text().ends_with(&before), "the body after the equation is untouched");
    doc.execute("text.backspace", &json!({})).unwrap();
    assert!(!linear(&mut doc).contains('y'), "Backspace deletes in the equation: {}", linear(&mut doc));
    assert!(doc.text().ends_with(&before));
    doc.move_caret(Direction::Left, Unit::Char, false).unwrap();
    doc.insert_text("z").unwrap();
    assert_eq!(linear(&mut doc), "zx", "moves stay in the equation");
    assert!(doc.text().ends_with(&before));
    doc.execute("caret.end", &json!({})).unwrap();
    doc.insert_text("/2").unwrap();
    let paragraphs = doc.text().lines().count();
    doc.execute("text.newParagraph", &json!({})).unwrap();
    assert_eq!(doc.text().lines().count(), paragraphs, "Enter builds the fraction instead of splitting the paragraph");
    assert!(linear(&mut doc).contains("/2") || linear(&mut doc).contains("2"));
}

#[test]
fn typing_with_a_text_box_selected_goes_into_the_box() {
    let mut doc = open();
    doc.execute("insert.textBox", &json!({"text": "box"})).unwrap();
    let body = |ch| CharPos { story: Default::default(), path: vec![0], ch };
    doc.set_selection(&body(0), &body(1)).unwrap();
    let before = doc.text();
    doc.insert_text("Z").unwrap();
    let focus = focus(&doc);
    assert_ne!(focus.story, StoryRef::Body, "the caret moved into the box's story");
    assert!(doc.text().contains("boxZ"), "typed at the end of the box text: {:?}", &doc.text()[..20]);
    assert_eq!(doc.text().replacen("boxZ", "box", 1), before, "nothing else changed");
}

#[test]
fn every_story_shows_the_caret_it_types_into() {
    let mut doc = open();
    doc.execute("insert.editFooter", &json!({})).unwrap();
    let err = doc.execute("references.footnote", &json!({})).unwrap_err();
    assert!(err.contains("header, footer"), "{err}");
    let f = focus(&doc);
    assert!(doc.caret_rect(&f).unwrap().is_some(), "still in the footer, with a caret");
    doc.insert_text("foot").unwrap();
    assert!(doc.text().contains("foot"));
}

#[test]
fn typing_where_no_caret_is_shown_is_refused() {
    let mut doc = open();
    doc.execute("references.endnote", &json!({})).unwrap();
    doc.execute("references.footnote", &json!({})).unwrap_err();
}

#[test]
fn document_text_covers_every_story() {
    let mut doc = open();
    let body = CharPos { story: Default::default(), path: vec![0], ch: 0 };
    for (id, text) in [("insert.header", "HEADERWORDS"), ("insert.footer", "FOOTERWORDS"), ("references.footnote", "NOTEWORDS"), ("insert.textBox", "BOXWORDS")] {
        doc.set_selection(&body, &body).unwrap();
        doc.execute(id, &json!({"text": text})).unwrap();
    }
    let text = doc.text();
    for w in ["HEADERWORDS", "FOOTERWORDS", "NOTEWORDS", "BOXWORDS"] {
        assert!(text.contains(w), "{w} in {:?}", &text[..text.len().min(200)]);
    }
    assert!(text.starts_with("Report Title") || text.contains("Report Title"));
}

#[test]
fn preedit_metrics_measure_the_composition_in_the_text_face() {
    let mut doc = open();
    let narrow = doc.preedit("ii").unwrap().expect("metrics in a horizontal body paragraph");
    let wide = doc.preedit("WW").unwrap().expect("metrics");
    assert_eq!(narrow.advances.len(), 3, "an advance before each character and after the last");
    assert_eq!(narrow.advances[0], 0.0);
    assert!(narrow.advances.windows(2).all(|w| w[1] > w[0]), "{:?}", narrow.advances);
    assert!(wide.advances[2] > narrow.advances[2] * 1.5, "W is wider than i: {:?} vs {:?}", wide.advances, narrow.advances);
    let cjk = doc.preedit("가나").unwrap().expect("metrics");
    assert!(cjk.advances[2] > narrow.advances[2], "{:?}", cjk.advances);
    let caret = doc.caret_rect(&focus(&doc)).unwrap().expect("caret");
    assert_eq!(narrow.page, caret.page);
    assert!((narrow.x - caret.x).abs() < 0.01, "the composition starts at the caret");
    assert!(narrow.baseline > caret.y && narrow.baseline < caret.y + caret.h, "baseline {} within the caret bar", narrow.baseline);
    assert!(narrow.size > 4.0 && !narrow.family.is_empty());
    assert!(doc.preedit("").unwrap().is_none(), "no composition, no metrics");
}

#[test]
fn preedit_metrics_follow_the_story_the_caret_is_in() {
    let mut doc = open();
    doc.execute("insert.editFooter", &json!({})).unwrap();
    let m = doc.preedit("ab").unwrap().expect("a footer has metrics");
    let caret = doc.caret_rect(&focus(&doc)).unwrap().expect("caret");
    assert!((m.x - caret.x).abs() < 0.01 && (m.baseline - caret.y) < caret.h && m.baseline > caret.y);
}

#[test]
fn no_preedit_metrics_in_an_equation() {
    let mut doc = open();
    doc.execute("insert.equation", &json!({"linear": "x"})).unwrap();
    assert!(doc.preedit("ab").unwrap().is_none());
}

/// The RGB of the pixel at (x, y) of a page PNG.
fn pixel(png: &[u8], x: u32, y: u32) -> (u8, u8, u8) {
    let img = office_common::image::decode_png(png).expect("png");
    let i = ((y * img.width + x) * 4) as usize;
    (img.pixels[i], img.pixels[i + 1], img.pixels[i + 2])
}

#[test]
fn paper_colour_paints_the_page() {
    let mut doc = open();
    assert_eq!(pixel(&doc.render_page(0, 400, false).unwrap(), 3, 3), (255, 255, 255));
    doc.execute("view.paperColor", &json!({"value": "green"})).unwrap();
    assert_eq!(pixel(&doc.render_page(0, 400, false).unwrap(), 3, 3), (0xCC, 0xE8, 0xCF));
}

#[test]
fn read_mode_page_colour_sepia_and_inverse() {
    let mut doc = open();
    doc.execute("view.readMode", &json!({})).unwrap();
    doc.execute("view.readPageColor", &json!({"value": "sepia"})).unwrap();
    assert_eq!(pixel(&doc.render_page(0, 400, false).unwrap(), 3, 3), (0xE2, 0xD9, 0xD0));
    doc.execute("view.readPageColor", &json!({"value": "inverse"})).unwrap();
    let (r, g, b) = pixel(&doc.render_page(0, 400, false).unwrap(), 3, 3);
    assert!(r < 0x60 && g < 0x60 && b < 0x60, "a dark page: {r} {g} {b}");
}

#[test]
fn dark_page_inverts_lightness_with_the_engines_dark_paper() {
    let mut doc = open();
    assert_eq!(pixel(&doc.render_page(0, 400, true).unwrap(), 3, 3), (0x1a, 0x1a, 0x1a));
}

#[test]
fn view_option_changes_redraw_every_page() {
    let mut doc = open();
    doc.changed_pages();
    assert!(doc.changed_pages().is_empty(), "nothing changed since the last ask");
    doc.execute("view.paperColor", &json!({"value": "cream"})).unwrap();
    assert_eq!(doc.changed_pages().len(), doc.page_count(), "a paper colour repaints each page");
    doc.execute("view.marks", &json!({})).unwrap();
    assert_eq!(doc.changed_pages().len(), doc.page_count(), "formatting marks repaint each page");
}

#[test]
fn revision_moves_with_commands_selection_and_caret() {
    let mut doc = open();
    let r0 = doc.revision();
    assert_eq!(doc.revision(), r0, "reading changes nothing");
    doc.move_caret(Direction::Right, Unit::Char, false).unwrap();
    let r1 = doc.revision();
    assert!(r1 > r0);
    doc.insert_text("x").unwrap();
    let r2 = doc.revision();
    assert!(r2 > r1);
    let here = focus(&doc);
    doc.set_selection(&here, &here).unwrap();
    assert!(doc.revision() > r2);
}

#[test]
fn content_revision_ignores_moves_selection_and_view_commands() {
    let mut doc = open();
    let c0 = doc.content_revision();
    doc.move_caret(Direction::Right, Unit::Char, false).unwrap();
    doc.execute("caret.right", &json!({})).unwrap();
    doc.execute("select.word", &json!({})).unwrap();
    doc.execute("view.marks", &json!({})).unwrap();
    for query in ["edit.undoHistory", "format.state", "review.comments", "document.inspect", "layout.section", "file.properties"] {
        doc.execute(query, &json!({})).unwrap();
    }
    let here = focus(&doc);
    doc.set_selection(&here, &here).unwrap();
    assert_eq!(doc.content_revision(), c0);
    doc.execute("file.properties", &json!({"title": "T"})).unwrap();
    assert!(doc.content_revision() > c0, "file.properties with settings changes the document");
    let c1 = doc.content_revision();
    doc.execute("review.newComment", &json!({"text": "x"})).unwrap();
    assert!(doc.content_revision() > c1);
    let c0 = doc.content_revision();
    doc.insert_text("x").unwrap();
    assert!(doc.content_revision() > c0);
}

#[test]
fn a_picture_or_shape_under_the_pointer_is_an_object() {
    let mut doc = open();
    doc.execute("insert.shape", &json!({"kind": "rectangle", "width": 100, "height": 50})).unwrap();
    let selected = doc.selected_object().unwrap().expect("the inserted shape is selected");
    assert_eq!(selected.kind, "shape");
    assert!(!selected.floating, "inserted in line with text");
    assert!(selected.w > 90.0 && selected.h > 40.0, "{selected:?}");
    let (cx, cy) = (selected.x + selected.w / 2.0, selected.y + selected.h / 2.0);
    let hit = doc.object_at(selected.page, cx, cy).unwrap().expect("the pointer is on it");
    assert_eq!((hit.kind, hit.pos.clone()), ("shape", selected.pos.clone()));
    assert!(doc.object_at(selected.page, 2.0, 2.0).unwrap().is_none(), "the page corner holds none");
    doc.execute("insert.textBox", &json!({"text": "box"})).unwrap();
    let body = CharPos { story: Default::default(), path: vec![0], ch: 0 };
    doc.set_selection(&body, &CharPos { ch: 1, ..body.clone() }).unwrap();
    assert_eq!(doc.selected_object().unwrap().expect("text box selected").kind, "textBox");
}

#[test]
fn a_press_on_a_table_border_or_selection_area_is_classified() {
    let mut doc = open();
    doc.execute("edit.find", &json!({"text": "A1 cell"})).expect("find");
    doc.execute("table.selectTable", &json!({})).expect("select table");
    let (a, b) = doc.selection().expect("selection");
    let rects = doc.selection_rects(&a, &b).expect("rects");
    let table = rects.iter().fold(rects[0], |acc, r| PageRect { x: acc.x.min(r.x), ..acc });
    let mid = table.y + table.h / 2.0;
    // The rectangles are the text; a cell's border lies one default cell margin (5.4 pt) left of it.
    let inner = rects.iter().map(|r| r.x).filter(|x| *x > table.x + 5.0).fold(f32::MAX, f32::min) - 5.4;
    let border = doc.press_target(table.page, inner, mid, 4.0).unwrap().expect("a column border");
    assert_eq!(border.kind, "border");
    assert_eq!(border.detail, "column");
    let bar = doc.press_target(table.page, table.x - 11.0, mid, 4.0).unwrap().expect("row selection area");
    assert!(["row", "insertRow"].contains(&bar.detail.as_str()), "{bar:?}");
    let start = para_starting(&mut doc, "Summary");
    let text = doc.caret_rect(&start).unwrap().expect("caret");
    assert!(doc.press_target(text.page, text.x + 30.0, text.y + 3.0, 4.0).unwrap().is_none(), "plain text is no target");
}

#[test]
fn links_lists_every_linked_run_with_its_range() {
    let mut doc = open();
    let start = para_starting(&mut doc, "Summarise");
    doc.set_selection(&start, &CharPos { ch: 4, ..start.clone() }).unwrap();
    doc.execute("insert.link", &json!({"url": "https://example.org/a"})).unwrap();
    doc.execute("edit.find", &json!({"text": "A1 cell"})).unwrap();
    doc.execute("insert.link", &json!({"url": "https://example.org/cell"})).unwrap();
    let links = doc.links();
    assert_eq!(links.len(), 2, "{links:?}");
    assert_eq!((links[0].url.as_str(), links[0].start.ch, links[0].end.ch), ("https://example.org/a", 0, 4));
    assert_eq!(links[0].start.path, start.path);
    assert_eq!(links[1].url, "https://example.org/cell");
    assert_eq!(links[1].start.path.len(), 4, "a link inside a table cell: {:?}", links[1].start);
}

#[test]
fn the_picture_before_the_caret_is_the_selected_object() {
    let mut doc = open();
    assert!(doc.selected_object().unwrap().is_none());
    let path = fixture().with_file_name("gradient.png");
    doc.execute("insert.picture", &json!({"path": path.to_string_lossy()})).unwrap();
    let picture = doc.selected_object().unwrap().expect("the picture just inserted");
    assert_eq!(picture.kind, "picture");
    assert!((picture.w - 90.0).abs() < 0.5 && (picture.h - 45.0).abs() < 0.5, "{picture:?}");
    let hit = doc.object_at(picture.page, picture.x + 10.0, picture.y + 10.0).unwrap().expect("under the pointer");
    assert_eq!(hit.pos, picture.pos);
}
