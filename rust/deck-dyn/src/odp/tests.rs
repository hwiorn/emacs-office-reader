//! ODP writer tests: package layout, well-formed XML, and a test-only reader that recovers the
//! slides, texts, notes and structure from the written `content.xml`, compared with the deck
//! that was saved. deckcraft cannot open ODP, so the reader is the independent check.

use std::collections::{HashMap, HashSet};
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};

use quick_xml::Reader;
use quick_xml::events::{BytesStart, Event};

use crate::deck::Deck;

fn fixture(name: &str) -> String {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/deck").join(name).to_string_lossy().into_owned()
}

fn scratch(name: &str) -> PathBuf {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("target/test-out");
    std::fs::create_dir_all(&dir).expect("scratch dir");
    dir.join(name)
}

struct Package {
    names: Vec<String>,
    parts: HashMap<String, Vec<u8>>,
    mimetype_stored_first: bool,
}

impl Package {
    fn of(bytes: Vec<u8>) -> Package {
        let mut zip = zip::ZipArchive::new(Cursor::new(bytes)).expect("zip");
        let mimetype_stored_first = {
            let first = zip.by_index(0).expect("first entry");
            first.name().is_ok_and(|n| n == "mimetype") && first.compression() == zip::CompressionMethod::Stored
        };
        let (mut names, mut parts) = (Vec::new(), HashMap::new());
        for i in 0..zip.len() {
            let mut f = zip.by_index(i).expect("entry");
            let mut data = Vec::new();
            f.read_to_end(&mut data).expect("read");
            let name = f.name().expect("name").to_string();
            names.push(name.clone());
            parts.insert(name, data);
        }
        Package { names, parts, mimetype_stored_first }
    }

    fn text(&self, name: &str) -> String {
        String::from_utf8(self.parts.get(name).unwrap_or_else(|| panic!("no part {name}")).clone()).expect("utf-8")
    }
}

fn saved(fixture_name: &str) -> (Package, Deck) {
    let deck = Deck::open(&fixture(fixture_name)).expect("open fixture");
    let path = scratch(&format!("{fixture_name}-{:?}.odp", std::thread::current().id()));
    deck.save_odp(&path.to_string_lossy()).expect("save odp");
    (Package::of(std::fs::read(path).expect("written file")), deck)
}

fn assert_well_formed(name: &str, xml: &str) {
    let mut reader = Reader::from_str(xml);
    loop {
        match reader.read_event() {
            Ok(Event::Eof) => break,
            Ok(_) => {}
            Err(e) => panic!("{name} is not well-formed XML: {e}"),
        }
    }
}

fn attr(e: &BytesStart<'_>, name: &str) -> Option<String> {
    e.attributes().flatten().find(|a| a.key.as_ref() == name.as_bytes()).and_then(|a| a.normalized_value(quick_xml::XmlVersion::Implicit1_0).ok().map(|v| v.into_owned()))
}

/// What the reader finds on one `draw:page`.
#[derive(Default, Debug)]
struct SlidePage {
    name: String,
    style: String,
    master: String,
    paragraphs: Vec<String>,
    notes: Vec<String>,
    elements: HashMap<String, usize>,
    images: Vec<String>,
    links: Vec<String>,
    list_depth: usize,
    spans: Vec<(String, String)>,
}

struct Content {
    pages: Vec<SlidePage>,
    /// Properties of every automatic style by name, as `attr=value` strings.
    styles: HashMap<String, Vec<String>>,
}

fn read_content(xml: &str) -> Content {
    let mut reader = Reader::from_str(xml);
    let mut pages: Vec<SlidePage> = Vec::new();
    let mut styles: HashMap<String, Vec<String>> = HashMap::new();
    let mut style_name = String::new();
    let (mut in_notes, mut paragraph, mut span_style): (bool, Option<String>, Vec<(String, usize)>) = (false, None, Vec::new());
    let mut depth = 0usize;
    let mut buf = Vec::new();
    loop {
        let event = reader.read_event_into(&mut buf).expect("well-formed");
        let (start, empty) = match &event {
            Event::Start(e) => (Some(e.clone().into_owned()), false),
            Event::Empty(e) => (Some(e.clone().into_owned()), true),
            _ => (None, false),
        };
        if let Some(e) = start {
            let name = String::from_utf8_lossy(e.name().as_ref()).into_owned();
            match name.as_str() {
                "style:style" => style_name = attr(&e, "style:name").unwrap_or_default(),
                n if n.starts_with("style:") && n.ends_with("-properties") => {
                    let props = e.attributes().flatten().map(|a| format!("{}={}", String::from_utf8_lossy(a.key.as_ref()), a.normalized_value(quick_xml::XmlVersion::Implicit1_0).unwrap_or_default())).collect::<Vec<_>>();
                    styles.entry(style_name.clone()).or_default().extend(props);
                }
                "draw:page" => pages.push(SlidePage {
                    name: attr(&e, "draw:name").unwrap_or_default(),
                    style: attr(&e, "draw:style-name").unwrap_or_default(),
                    master: attr(&e, "draw:master-page-name").unwrap_or_default(),
                    ..SlidePage::default()
                }),
                _ => {}
            }
            if let Some(page) = pages.last_mut() {
                match name.as_str() {
                    "presentation:notes" => in_notes = true,
                    "text:p" => paragraph = Some(String::new()),
                    "text:list" => {
                        depth += 1;
                        page.list_depth = page.list_depth.max(depth);
                    }
                    "text:span" => {
                        if let Some(s) = attr(&e, "text:style-name") {
                            span_style.push((s, paragraph.as_ref().map_or(0, String::len)));
                        }
                    }
                    "text:a" => page.links.push(attr(&e, "xlink:href").unwrap_or_default()),
                    "draw:image" => page.images.push(attr(&e, "xlink:href").unwrap_or_default()),
                    "text:s" => {
                        if let Some(p) = paragraph.as_mut() {
                            p.push_str(&" ".repeat(attr(&e, "text:c").and_then(|c| c.parse().ok()).unwrap_or(1)));
                        }
                    }
                    "text:tab" => paragraph.get_or_insert_with(String::new).push('\t'),
                    "text:line-break" => paragraph.get_or_insert_with(String::new).push('\n'),
                    _ => {}
                }
                if name.starts_with("draw:") || name.starts_with("table:") || name == "presentation:notes" {
                    *page.elements.entry(name.clone()).or_default() += 1;
                    if let Some(c) = attr(&e, "table:number-columns-spanned") {
                        *page.elements.entry(format!("colspan={c}")).or_default() += 1;
                    }
                }
            }
            if empty {
                if name == "text:list" {
                    depth = depth.saturating_sub(1);
                }
                if name == "text:p" {
                    if let (Some(page), Some(p)) = (pages.last_mut(), paragraph.take()) {
                        if in_notes { page.notes.push(p) } else { page.paragraphs.push(p) }
                    }
                }
            }
        }
        match &event {
            Event::Text(t) => {
                if let Some(p) = paragraph.as_mut() {
                    p.push_str(&quick_xml::escape::unescape(&t.decode().expect("utf-8 text")).expect("text"));
                }
            }
            Event::GeneralRef(r) => {
                if let Some(p) = paragraph.as_mut() {
                    let name = r.decode().expect("reference name");
                    match name.as_ref() {
                        "amp" => p.push('&'),
                        "lt" => p.push('<'),
                        "gt" => p.push('>'),
                        "quot" => p.push('"'),
                        "apos" => p.push('\''),
                        other => p.push(char::from_u32(other.trim_start_matches('#').parse().expect("numeric reference")).expect("char")),
                    }
                }
            }
            Event::End(e) => {
                let name = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                match name.as_str() {
                    "text:list" => depth = depth.saturating_sub(1),
                    "presentation:notes" => in_notes = false,
                    "text:span" => {
                        if let (Some((s, from)), Some(page), Some(p)) = (span_style.pop(), pages.last_mut(), paragraph.as_ref()) {
                            page.spans.push((s, p[from..].to_string()));
                        }
                    }
                    "text:p" => {
                        if let (Some(page), Some(p)) = (pages.last_mut(), paragraph.take()) {
                            if in_notes { page.notes.push(p) } else { page.paragraphs.push(p) }
                        }
                    }
                    _ => {}
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    Content { pages, styles }
}

#[test]
fn package_is_a_valid_odf_container() {
    let (pkg, _) = saved("rich.pptx");
    assert!(pkg.mimetype_stored_first, "mimetype must be the first entry, stored");
    assert_eq!(pkg.text("mimetype"), "application/vnd.oasis.opendocument.presentation");
    let manifest = pkg.text("META-INF/manifest.xml");
    for part in pkg.names.iter().filter(|n| *n != "mimetype" && *n != "META-INF/manifest.xml") {
        assert!(manifest.contains(&format!("manifest:full-path=\"{part}\"")), "{part} missing from the manifest");
    }
    assert!(manifest.contains("manifest:full-path=\"/\" manifest:media-type=\"application/vnd.oasis.opendocument.presentation\""));
    for name in ["content.xml", "styles.xml", "meta.xml", "settings.xml", "META-INF/manifest.xml"] {
        assert_well_formed(name, &pkg.text(name));
    }
    let content = pkg.text("content.xml");
    assert!(content.contains("<office:body><office:presentation>") && content.contains("office:version=\"1.2\""));
    assert!(pkg.text("styles.xml").contains("<style:page-layout style:name=\"PM1\">"));
}

#[test]
fn slides_keep_count_order_names_hidden_flag_and_notes() {
    let (pkg, deck) = saved("rich.pptx");
    let pres = deck.presentation().expect("presentation");
    let content = read_content(&pkg.text("content.xml"));
    assert_eq!(content.pages.len(), pres.slides.len());
    assert_eq!(content.pages.len(), 4);
    let names: HashSet<_> = content.pages.iter().map(|p| p.name.clone()).collect();
    assert_eq!(names.len(), 4, "slide names are unique: {names:?}");
    for (page, slide) in content.pages.iter().zip(&pres.slides) {
        assert_eq!(page.notes, if slide.notes.is_empty() { Vec::<String>::new() } else { slide.notes.text().split('\n').map(str::to_string).collect() }, "notes of {}", page.name);
        let hidden = content.styles.get(&page.style).is_some_and(|p| p.iter().any(|a| a == "presentation:visibility=hidden"));
        assert_eq!(hidden, slide.hidden, "hidden flag of {}", page.name);
    }
    assert_eq!(content.pages[0].notes, ["Welcome the team."]);
    assert_eq!(content.pages[1].notes, ["First point.", "Second point."]);
    assert!(content.pages[3].paragraphs.contains(&"Backup".to_string()));
}

#[test]
fn every_slide_text_is_written_in_order() {
    let (pkg, deck) = saved("rich.pptx");
    let pres = deck.presentation().expect("presentation");
    let content = read_content(&pkg.text("content.xml"));
    for (i, (page, slide)) in content.pages.iter().zip(&pres.slides).enumerate() {
        let mut want = Vec::new();
        deckcraft_engine::model::walk(&slide.shapes, &mut |s, _| {
            if let Some(t) = &s.text {
                want.extend(t.paragraphs.iter().map(|p| p.text()).filter(|t| !t.is_empty()));
            }
            if let deckcraft_engine::model::ShapeKind::Table(t) = &s.kind {
                for row in &t.rows {
                    want.extend(row.cells.iter().filter(|c| !c.is_covered()).flat_map(|c| c.text.paragraphs.iter().map(|p| p.text())).filter(|t| !t.is_empty()));
                }
            }
        });
        let got: Vec<String> = page.paragraphs.iter().filter(|p| !p.is_empty()).cloned().collect();
        assert_eq!(got, want, "paragraph texts of slide {}", i + 1);
    }
}

#[test]
fn masters_backgrounds_and_transitions() {
    let (pkg, _) = saved("rich.pptx");
    let content = read_content(&pkg.text("content.xml"));
    let styles_xml = pkg.text("styles.xml");
    for page in &content.pages {
        assert!(styles_xml.contains(&format!("<style:master-page style:name=\"{}\"", page.master)), "master page {} of {}", page.master, page.name);
    }
    let slide3 = &content.pages[2];
    let props = &content.styles[&slide3.style];
    assert!(props.contains(&"draw:fill-color=#f2f2e6".to_string()), "slide background: {props:?}");
    assert!(props.contains(&"smil:type=fade".to_string()), "transition: {props:?}");
    assert!(props.contains(&"smil:subtype=crossfade".to_string()));
}

#[test]
fn shapes_pictures_groups_and_tables_are_written() {
    let (pkg, _) = saved("rich.pptx");
    let content = read_content(&pkg.text("content.xml"));
    let s3 = &content.pages[2];
    let count = |k: &str| s3.elements.get(k).copied().unwrap_or(0);
    assert!(count("draw:ellipse") >= 1, "ellipse: {:?}", s3.elements);
    assert!(count("draw:path") >= 1, "the arrow is a path: {:?}", s3.elements);
    assert!(count("draw:rect") >= 2, "rectangle and rounded rectangle: {:?}", s3.elements);
    assert!(count("draw:connector") + count("draw:line") >= 1, "the connector: {:?}", s3.elements);
    assert_eq!(count("draw:g"), 1, "the group");
    assert_eq!(count("table:table"), 1);
    assert_eq!(count("colspan=2"), 1, "merged header");
    assert_eq!(count("table:covered-table-cell"), 1);
    assert_eq!(s3.images, ["Pictures/image1.png"]);
    assert!(pkg.parts["Pictures/image1.png"].starts_with(b"\x89PNG"));
    let body = pkg.text("content.xml");
    assert!(body.contains("svg:x=\"1.27cm\""), "the rectangle's left edge, 0.5in: {body}");
    assert!(body.contains("svg:width=\"5.08cm\""), "the rectangle's width, 2in");
    assert!(body.contains("draw:transform=\"rotate ("), "the rotated rounded rectangle");
    assert!(body.contains("draw:marker-end=\""), "the arrowhead of the connector");
}

#[test]
fn fills_and_runs_carry_their_resolved_properties() {
    let (pkg, _) = saved("rich.pptx");
    let content = read_content(&pkg.text("content.xml"));
    let all: Vec<&String> = content.styles.values().flatten().collect();
    assert!(all.iter().any(|a| *a == "draw:fill-color=#1f77b4"), "blue rectangle fill");
    assert!(all.iter().any(|a| *a == "draw:fill-color=#2ca02c"), "green ellipse fill");
    let s2 = &content.pages[1];
    let (style, text) = s2.spans.iter().find(|(_, t)| t.starts_with("Risks")).expect("the Risks run");
    assert_eq!(text, "Risks ");
    assert!(s2.paragraphs.contains(&"Risks see site".to_string()));
    let props = &content.styles[style];
    for want in ["fo:color=#c00000", "fo:font-weight=bold", "fo:font-style=italic", "fo:font-size=28pt"] {
        assert!(props.contains(&want.to_string()), "{want} in {props:?}");
    }
    assert_eq!(s2.links, ["https://example.com/risks"]);
}

#[test]
fn bullets_and_levels_become_nested_lists() {
    let (pkg, _) = saved("rich.pptx");
    let content = read_content(&pkg.text("content.xml"));
    let s2 = &content.pages[1];
    assert!(s2.list_depth >= 2, "the second-level bullet nests a list: {}", s2.list_depth);
    assert!(s2.elements.is_empty() || s2.paragraphs.contains(&"Revenue up".to_string()));
    let raw = pkg.text("content.xml");
    assert!(raw.contains("<text:list-level-style-bullet text:level=\"1\""), "{raw}");
    assert!(raw.contains("text:level=\"2\""));
}

#[test]
fn saving_leaves_the_deck_alone_and_the_sample_deck_writes_too() {
    let deck = Deck::open(&fixture("sample.pptx")).expect("sample");
    let before = deck.slide_count().expect("count");
    let path = scratch(&format!("sample-{:?}.odp", std::thread::current().id()));
    let bytes = deck.save_odp(&path.to_string_lossy()).expect("save sample");
    assert!(bytes > 1000);
    let pkg = Package::of(std::fs::read(path).unwrap());
    let content = read_content(&pkg.text("content.xml"));
    assert_eq!(content.pages.len(), before);
    assert_well_formed("sample content", &pkg.text("content.xml"));
    assert_well_formed("sample styles", &pkg.text("styles.xml"));
    assert_eq!(deck.slide_count().expect("count"), before);
}
