//! Reading the real DjVu fixtures: pages, rendering, text layer, search, outline.

use office_common::image::decode_png;
use office_reader_djvu_dyn::book::Djvu;
use std::path::PathBuf;

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/djvu").join(name)
}

fn flanders() -> Djvu {
    Djvu::open(&fixture("in-flanders-fields-1921.djvu")).unwrap()
}

#[test]
fn flanders_has_28_pages_of_known_size() {
    let d = flanders();
    assert_eq!(d.page_count(), 28);
    assert_eq!(d.page_size(0).unwrap(), (2493, 3590));
    assert_eq!(d.page_size(6).unwrap(), (1747, 2620));
}

#[test]
fn render_returns_a_png_of_the_scaled_size() {
    let d = flanders();
    let png = d.render(6, 0.25, 0, false).unwrap();
    assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n");
    let img = decode_png(&png).unwrap();
    assert_eq!((img.width, img.height), (437, 655));
}

#[test]
fn rotation_swaps_the_sides_and_invert_flips_the_paper() {
    let d = flanders();
    let turned = decode_png(&d.render(6, 0.25, 90, false).unwrap()).unwrap();
    assert_eq!((turned.width, turned.height), (655, 437));
    let plain = decode_png(&d.render(6, 0.25, 0, false).unwrap()).unwrap();
    let dark = decode_png(&d.render(6, 0.25, 0, true).unwrap()).unwrap();
    assert!(plain.pixels[0] > 200, "paper corner is light");
    assert!(dark.pixels[0] < 60, "inverted paper corner is dark");
}

#[test]
fn the_page_has_ink() {
    let d = flanders();
    let img = decode_png(&d.render(6, 0.25, 0, false).unwrap()).unwrap();
    let paper = img.pixels[0];
    let ink = img.pixels.chunks(4).filter(|p| p[0] < paper.saturating_sub(60)).count();
    assert!(ink > 500, "{ink} pixels darker than the paper ({paper}): the page is blank");
}

#[test]
fn bad_render_requests_are_errors() {
    let d = flanders();
    assert!(d.render(28, 1.0, 0, false).unwrap_err().contains("page 28"));
    assert!(d.render(0, 0.0, 0, false).is_err());
    assert!(d.render(0, f64::NAN, 0, false).is_err());
    assert!(d.render(0, 50.0, 0, false).unwrap_err().contains("too large"));
}

#[test]
fn thumbnail_fits_the_edge() {
    let d = flanders();
    let img = decode_png(&d.thumbnail(6, 100).unwrap()).unwrap();
    assert_eq!(img.height, 100);
    assert!(img.width < 100 && img.width > 50);
}

#[test]
fn page_text_is_clean_text_of_the_title_page() {
    let d = flanders();
    let text = d.page_text(6).unwrap();
    assert!(text.contains("FLANDERS FIELDS"), "{text:?}");
    assert!(text.contains("McCRAE") || text.contains("Mc CRAE"), "{text:?}");
    assert!(!text.chars().any(|c| c.is_control() && c != '\n'), "control characters in {text:?}");
}

#[test]
fn words_carry_rectangles_inside_the_page() {
    let d = flanders();
    let (w, h) = d.page_size(6).unwrap();
    let words = d.words(6).unwrap();
    assert!(words.len() > 5);
    for word in &words {
        let [x0, y0, x1, y1] = word.rect;
        assert!(x0 >= 0.0 && y0 >= 0.0 && x1 <= w as f64 && y1 <= h as f64 && x1 > x0 && y1 > y0, "{word:?}");
    }
}

#[test]
fn search_finds_the_title_with_its_rectangles() {
    let d = flanders();
    let hits = d.search("flanders", false, 50).unwrap();
    assert!(!hits.is_empty());
    let first = &hits[0];
    assert_eq!(first.page, 6);
    assert!(first.text.eq_ignore_ascii_case("flanders"));
    assert!(first.context.contains("FLANDERS"));
    assert!(!first.rects.is_empty());
    assert!(d.search("flanders", true, 50).unwrap().iter().all(|h| h.text == "flanders"));
    assert!(d.search("qqqzzzxx", false, 50).unwrap().is_empty());
}

#[test]
fn search_honours_the_limit_and_rejects_an_empty_query() {
    let d = flanders();
    let few = d.search("e", false, 3).unwrap();
    assert_eq!(few.len(), 3);
    assert!(d.search("", false, 3).is_err());
}

#[test]
fn flanders_has_no_outline_and_the_outline_fixture_has_four_entries() {
    assert!(flanders().outline().is_empty());
    let d = Djvu::open(&fixture("ghostscript-example-outline.djvu")).unwrap();
    let got: Vec<_> = d.outline().into_iter().map(|e| (e.level, e.title, e.page)).collect();
    assert_eq!(
        got,
        vec![
            (1, "Title page".to_string(), Some(0)),
            (1, "First part".to_string(), Some(1)),
            (2, "Second page".to_string(), Some(1)),
            (2, "Third page".to_string(), Some(2)),
        ]
    );
}

#[test]
fn info_describes_the_document() {
    let info = flanders().to_json();
    assert_eq!(info["pages"], 28);
    assert_eq!(info["pageInfo"][0]["width"], 2493);
    assert_eq!(info["pageInfo"][0]["dpi"], 500);
    assert_eq!(info["hasOutline"], false);
}

#[test]
fn garbage_and_truncated_files_fail_cleanly() {
    let dir = std::env::temp_dir().join(format!("djvu-garbage-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let text = dir.join("text.djvu");
    std::fs::write(&text, "this is not a djvu file").unwrap();
    assert!(Djvu::open(&text).err().unwrap().contains("not a DjVu"));
    let bytes = std::fs::read(fixture("in-flanders-fields-1921.djvu")).unwrap();
    for cut in [10usize, 100, 3000, bytes.len() / 2, bytes.len() - 1] {
        let path = dir.join(format!("cut-{cut}.djvu"));
        std::fs::write(&path, &bytes[..cut]).unwrap();
        if let Ok(d) = Djvu::open(&path) {
            for page in 0..d.page_count().min(3) {
                let _ = d.render(page, 0.1, 0, false);
                let _ = d.page_text(page);
            }
        }
    }
    assert!(Djvu::open(&dir.join("missing.djvu")).is_err());
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn the_second_fixture_renders_in_colour() {
    let d = Djvu::open(&fixture("ghostscript-example.djvu")).unwrap();
    assert_eq!(d.page_count(), 3);
    let img = decode_png(&d.render(0, 0.1, 0, false).unwrap()).unwrap();
    assert!(img.pixels.chunks(4).any(|p| p[0].abs_diff(p[1]) > 40 || p[1].abs_diff(p[2]) > 40), "no coloured pixel");
}
