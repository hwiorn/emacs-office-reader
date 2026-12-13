//! MOBI and AZW3 books open as EPUB (converted in memory), read-only; KFX,
//! Topaz and DRM-protected files are refused by name. The fixtures are real
//! books (test/fixtures/{mobi,azw3}/SOURCES.md); the refusals use real
//! files with one header field changed or synthetic headers.

use office_reader_epub_dyn::book::{Book, TocNode};
use office_reader_epub_dyn::convert::Origin;
use office_reader_epub_dyn::validate::Severity;
use std::collections::HashMap;
use std::path::PathBuf;

fn fixture(dir: &str, name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures").join(dir).join(name)
}

fn open(dir: &str, name: &str) -> Book {
    Book::open(&fixture(dir, name)).unwrap_or_else(|e| panic!("{name}: {e}"))
}

fn chapter_text(book: &Book, index: usize) -> String {
    book.chapter_annotated(index).unwrap().1.into_iter().map(|n| n.text).collect::<Vec<_>>().join(" ").replace('\u{ad}', "")
}

fn all_text(book: &Book) -> String {
    (0..book.spine().len()).map(|i| chapter_text(book, i)).collect::<Vec<_>>().join("\n")
}

fn words(text: &str) -> HashMap<String, usize> {
    let mut counts = HashMap::new();
    for w in text.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()) {
        *counts.entry(w.to_lowercase()).or_insert(0) += 1;
    }
    counts
}

fn labels(nodes: &[TocNode]) -> Vec<&str> {
    nodes.iter().map(|n| n.label.as_str()).collect()
}

fn count(nodes: &[TocNode]) -> usize {
    nodes.iter().map(|n| 1 + count(&n.children)).sum()
}

fn refusal(bytes: Vec<u8>) -> String {
    Book::from_bytes(bytes).err().expect("the file must be refused")
}

const YW_MOBI: &str = "yellow-wallpaper-gutenberg.mobi";
const YW_AZW3: &str = "yellow-wallpaper-gutenberg.azw3";
const EPI_AZW3: &str = "epictetus-short-works-standard-ebooks.azw3";

#[test]
fn a_mobi_book_opens_as_an_epub_with_its_metadata_and_text() {
    let book = open("mobi", YW_MOBI);
    assert_eq!(book.origin(), Origin::Mobi);
    let md = book.metadata();
    let value = |name: &str| md.elements.iter().find(|(k, _)| k == name).map(|(_, v)| v.clone());
    assert_eq!(value("title"), Some(vec!["The Yellow Wallpaper".to_string()]));
    assert_eq!(value("creator"), Some(vec!["Charlotte Perkins Gilman".to_string()]));
    assert_eq!(value("language"), Some(vec!["en".to_string()]));
    let text = all_text(&book);
    assert!(text.contains("It is very seldom that mere ordinary people like John and myself secure ancestral halls"));
    assert!(text.contains("really fond of the room in spite of the wallpaper"));
    assert_eq!(book.cover().unwrap().as_deref(), Some("OEBPS/images/image_0000.jpg"));
}

#[test]
fn mobi_chapter_markup_is_well_formed_xhtml_without_mobipocket_leftovers() {
    let book = open("mobi", YW_MOBI);
    for i in 0..book.spine().len() {
        let xhtml = book.chapter_xhtml(i).unwrap();
        assert!(!xhtml.contains("mbp:"), "chapter {i} keeps Mobipocket tags");
        assert!(office_reader_epub_dyn::xml::Document::parse(&xhtml).is_ok(), "chapter {i} is not well formed");
    }
}

#[test]
fn an_azw3_book_opens_with_images_stylesheets_and_its_table_of_contents() {
    let book = open("azw3", EPI_AZW3);
    assert_eq!(book.origin(), Origin::Azw3);
    assert_eq!(book.spine().len(), 7);
    assert!(book.images().unwrap().len() >= 2, "{:?}", book.images());
    let toc = book.toc();
    assert_eq!(labels(&toc), ["Titlepage", "Imprint", "The Enchiridion", "Fragments", "Endnotes", "Colophon", "Uncopyright"]);
    assert!(chapter_text(&book, 2).contains("Of things some are in our power, and others are not."));
}

#[test]
fn a_cyrillic_mobi_keeps_its_text_and_its_chapters() {
    let book = open("mobi", "skorina-ecclesiastes.mobi");
    assert_eq!(book.spine().len(), 18);
    assert!(chapter_text(&book, 0).contains("Еклесиастес или Соборник премудрого царя Саломона"));
    assert_eq!(book.toc().len(), 17);
    assert_eq!(book.toc()[4].label.chars().take(8).collect::<String>(), "Глава 1.");
}

#[test]
fn the_flat_numbered_mobi_toc_becomes_a_tree() {
    let book = open("mobi", "epictetus-short-works-boko.mobi");
    let toc = book.toc();
    assert_eq!(
        labels(&toc),
        [
            "Titlepage",
            "Imprint",
            "The Enchiridion",
            "Fragments",
            "Fragments of Disputed Authorship",
            "Some Fragments of Epictetus Omitted by Upton and by Meibomius",
            "Endnotes",
            "Colophon",
            "Uncopyright"
        ]
    );
    let sizes: Vec<usize> = toc.iter().map(|n| n.children.len()).collect();
    assert_eq!(sizes, [0, 0, 53, 136, 32, 13, 0, 0, 0]);
    assert_eq!(count(&toc), 243);
    assert_eq!(labels(&toc[2].children)[..3], ["I", "II", "III"]);
    assert!(toc[2].children.iter().all(|n| n.spine.is_some() && n.fragment.is_some()));
}

#[test]
fn toc_entries_point_at_anchors_that_exist() {
    for (dir, name) in [("mobi", "epictetus-short-works-boko.mobi"), ("azw3", EPI_AZW3), ("mobi", YW_MOBI), ("azw3", YW_AZW3)] {
        let book = open(dir, name);
        fn walk(book: &Book, nodes: &[TocNode], bad: &mut Vec<String>) {
            for n in nodes {
                if let (Some(href), Some(fragment)) = (&n.href, &n.fragment) {
                    let xhtml = String::from_utf8(book.store().read(href).unwrap()).unwrap();
                    if !xhtml.contains(&format!("id=\"{fragment}\"")) && !xhtml.contains(&format!("name=\"{fragment}\"")) {
                        bad.push(format!("{} -> {href}#{fragment}", n.label));
                    }
                }
                walk(book, &n.children, bad);
            }
        }
        let mut bad = Vec::new();
        walk(&book, &book.toc(), &mut bad);
        assert!(bad.is_empty(), "{name}: {bad:?}");
    }
}

#[test]
fn internal_links_of_a_converted_book_resolve() {
    let book = open("azw3", EPI_AZW3);
    let findings = book.validate(None).unwrap();
    let broken: Vec<_> = findings
        .iter()
        .filter(|f| f.severity == Severity::Error || f.message.contains("fragment") || f.message.contains("not found"))
        .map(|f| format!("{}: {}", f.file, f.message))
        .collect();
    assert!(broken.is_empty(), "{broken:?}");
}

#[test]
fn the_converted_text_is_complete_against_the_epub_of_the_same_book() {
    let reference = open("kepub", "epictetus-short-works-standard-ebooks.kepub.epub");
    let wanted = words(&all_text(&reference));
    for (dir, name) in [("azw3", EPI_AZW3), ("mobi", "epictetus-short-works-boko.mobi")] {
        let got = words(&all_text(&open(dir, name)));
        let total: usize = wanted.values().sum();
        let missing: usize = wanted.iter().map(|(w, n)| n.saturating_sub(*got.get(w).unwrap_or(&0))).sum();
        assert!(missing * 200 < total, "{name}: {missing} of {total} words missing");
    }
}

#[test]
fn a_converted_book_cannot_be_saved_over_its_source() {
    let dir = std::env::temp_dir().join(format!("office-reader-kindle-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let source = dir.join("copy.mobi");
    std::fs::copy(fixture("mobi", YW_MOBI), &source).unwrap();
    let mut book = Book::open(&source).unwrap();
    let err = book.save(&source).unwrap_err();
    assert!(err.contains("read-only") && err.contains("Save As EPUB"), "{err}");
    assert_eq!(std::fs::read(&source).unwrap(), std::fs::read(fixture("mobi", YW_MOBI)).unwrap());

    let saved = dir.join("copy.epub");
    book.save(&saved).unwrap();
    assert_eq!(book.origin(), Origin::Epub, "the saved file is an ordinary EPUB");
    let again = Book::open(&saved).unwrap();
    assert_eq!(again.origin(), Origin::Epub);
    assert_eq!(chapter_text(&again, 2), chapter_text(&open("mobi", YW_MOBI), 2));
    assert!(again.cover().unwrap().is_some());
    std::fs::remove_dir_all(&dir).unwrap();
}

/// A real MOBI with the PalmDOC header's encryption field set.
fn encrypted(field: u16) -> Vec<u8> {
    let mut bytes = std::fs::read(fixture("mobi", YW_MOBI)).unwrap();
    let record0 = u32::from_be_bytes(bytes[78..82].try_into().unwrap()) as usize;
    bytes[record0 + 12..record0 + 14].copy_from_slice(&field.to_be_bytes());
    bytes
}

#[test]
fn drm_protected_mobi_is_refused_by_name() {
    for field in [1, 2] {
        assert_eq!(refusal(encrypted(field)), "DRM-protected (Mobipocket encryption); office-reader does not remove DRM");
    }
}

#[test]
fn kfx_topaz_and_drmion_are_refused() {
    let mut kfx = b"CONT\x02\x00".to_vec();
    kfx.extend([0u8; 64]);
    assert_eq!(refusal(kfx), "KFX is not supported; convert it to EPUB or AZW3 first");
    let mut drmion = b"\xeaDRMION\xee".to_vec();
    drmion.extend([0u8; 64]);
    assert_eq!(refusal(drmion), "DRM-protected (Amazon DRMION); office-reader does not remove DRM");
    assert_eq!(refusal(b"TPZ0\x03\x00\x00\x00 topaz".to_vec()), "DRM-protected (Amazon Topaz); office-reader does not remove DRM");
}

#[test]
fn a_print_replica_is_pointed_at_the_pdf_reader() {
    let mut text = b"%MOP".to_vec();
    text.extend([0u8; 12]);
    let mut record0 = vec![0u8; 248];
    record0[0..2].copy_from_slice(&1u16.to_be_bytes());
    record0[4..8].copy_from_slice(&(text.len() as u32).to_be_bytes());
    record0[8..10].copy_from_slice(&1u16.to_be_bytes());
    record0[16..20].copy_from_slice(b"MOBI");
    let mut file = vec![0u8; 78];
    file[60..68].copy_from_slice(b"BOOKMOBI");
    file[76..78].copy_from_slice(&2u16.to_be_bytes());
    let first = 78 + 16 + 2;
    file.extend((first as u32).to_be_bytes());
    file.extend([0; 4]);
    file.extend(((first + record0.len()) as u32).to_be_bytes());
    file.extend([0; 4]);
    file.extend([0, 0]);
    file.extend(record0);
    file.extend(text);
    assert_eq!(refusal(file), "this is a Kindle Print Replica (AZW4), a PDF in a Kindle container; open it as .azw4");
}

#[test]
fn a_kfx_package_zip_is_refused() {
    let mut store = office_reader_epub_dyn::store::Store::new(std::fs::read(fixture("epub", "epub2.epub")).unwrap().into()).unwrap();
    store.put("resources/book.kdf", b"SQLite format 3\0".to_vec());
    assert_eq!(refusal(store.to_bytes().unwrap()), "KFX is not supported; convert it to EPUB or AZW3 first");
}

#[test]
fn garbage_is_an_error_not_a_panic() {
    assert!(Book::from_bytes(b"BOOKMOBI nonsense".to_vec()).is_err());
    let mut truncated = std::fs::read(fixture("mobi", YW_MOBI)).unwrap();
    truncated.truncate(5000);
    assert!(Book::from_bytes(truncated).is_err());
}

#[test]
fn a_converted_book_saves_only_as_an_epub_file() {
    let dir = std::env::temp_dir().join(format!("office-reader-kindle-ext-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    for (name, file) in [("mobi", YW_MOBI), ("azw3", YW_AZW3)] {
        let mut book = open(name, file);
        for wrong in ["copy.mobi", "copy.azw3", "copy.txt", "copy"] {
            let err = book.save(&dir.join(wrong)).unwrap_err();
            assert!(err.contains("Save As EPUB") && err.contains(".epub"), "{err}");
            assert!(!dir.join(wrong).exists(), "{wrong} was written");
        }
        book.save(&dir.join(format!("{name}.EPUB"))).unwrap();
    }
    std::fs::remove_dir_all(&dir).unwrap();
}
