//! Behaviour of `Book` on the EPUB fixtures in test/fixtures/epub.

use office_reader_epub_dyn::book::{Book, TocNode};
use office_reader_epub_dyn::validate::Severity;
use std::io::Read;
use std::path::{Path, PathBuf};
use zip::ZipArchive;

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/epub").join(name)
}

fn tmpdir(tag: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("epub-dyn-test-{tag}-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn open(name: &str) -> Book {
    Book::open(&fixture(name)).unwrap()
}

fn flatten(nodes: &[TocNode]) -> Vec<&TocNode> {
    nodes.iter().flat_map(|n| std::iter::once(n).chain(flatten(&n.children))).collect()
}

fn toc_entry<'a>(book: &'a [TocNode], label: &str) -> &'a TocNode {
    flatten(book).into_iter().find(|n| n.label == label).unwrap_or_else(|| panic!("no TOC entry {label}"))
}

struct RawEntry {
    name: String,
    raw: Vec<u8>,
    crc: u32,
    method: String,
    mtime: String,
}

fn raw_entries(path: &Path) -> Vec<RawEntry> {
    let mut z = ZipArchive::new(std::fs::File::open(path).unwrap()).unwrap();
    (0..z.len())
        .map(|i| {
            let mut f = z.by_index_raw(i).unwrap();
            let mut raw = Vec::new();
            f.read_to_end(&mut raw).unwrap();
            RawEntry {
                name: f.name().unwrap().to_string(),
                raw,
                crc: f.crc32(),
                method: format!("{:?}", f.compression()),
                mtime: format!("{:?}", f.last_modified()),
            }
        })
        .collect()
}

#[test]
fn reads_epub2_epub3_and_fixed_layout() {
    let b2 = open("epub2.epub");
    let md = b2.metadata();
    assert_eq!(md.version, "2.0");
    assert_eq!(md.elements.iter().find(|(k, _)| k == "title").unwrap().1, ["프로브 책 Probe Book"]);
    assert_eq!(md.unique_identifier.as_deref(), Some("urn:uuid:11111111-2222-3333-4444-555555555555"));
    let spine = b2.spine();
    assert_eq!(spine.len(), 4);
    assert_eq!(spine[2].href.as_deref(), Some("EPUB/text/ch001.xhtml"));
    assert!(spine[0].linear);
    let toc = b2.toc();
    let s11 = toc_entry(&toc, "Section 1.1");
    assert_eq!((s11.href.as_deref(), s11.fragment.as_deref(), s11.spine), (Some("EPUB/text/ch001.xhtml"), Some("s11"), Some(2)));
    assert_eq!(toc_entry(&toc, "Chapter One").children.len(), 1);
    assert_eq!(b2.rendition().layout, "reflowable");

    let b3 = open("epub3-ko.epub");
    assert_eq!(b3.metadata().version, "3.0");
    let ko = toc_entry(&b3.toc(), "제2장 한국어").clone();
    assert_eq!((ko.fragment.as_deref(), ko.spine), (Some("ch2"), Some(3)));
    assert!(b3.chapter_xhtml(3).unwrap().contains("안녕하세요. 이것은 한국어 장입니다."));

    let fx = open("fixed-layout.epub");
    let r = fx.rendition();
    assert_eq!((r.layout.as_str(), r.spread.as_str(), r.orientation.as_str()), ("pre-paginated", "none", "portrait"));
    assert_eq!(fx.spine()[0].properties, ["page-spread-right"]);
    let png = fx.resource("img/p1.png", Some("OPS/p1.xhtml")).unwrap();
    assert_eq!(&png[..4], b"\x89PNG");
    assert_eq!(fx.resource("OPS/img/p1.png", None).unwrap(), png);
    assert!(fx.resource("OPS/img/none.png", None).is_err());
}

#[test]
fn save_keeps_untouched_entries_byte_identical() {
    let src = fixture("epub3-ko.epub");
    let mut book = Book::open(&src).unwrap();
    assert!(!book.modified());
    let edited = book.chapter_xhtml(3).unwrap().replace("더 많은 텍스트.", "더 많은 텍스트. 수정됨.");
    book.set_chapter(3, &edited).unwrap();
    assert!(book.modified());
    let out = tmpdir("identity").join("saved.epub");
    book.save(&out).unwrap();
    assert!(!book.modified());

    let before = raw_entries(&src);
    let after = raw_entries(&out);
    assert_eq!(after[0].name, "mimetype");
    assert_eq!(after[0].method, "Stored");
    assert_eq!(before.iter().map(|e| &e.name).collect::<Vec<_>>(), after.iter().map(|e| &e.name).collect::<Vec<_>>());
    let mut identical = 0;
    for (b, a) in before.iter().zip(&after) {
        if b.name == "EPUB/text/ch002.xhtml" {
            assert_ne!(b.raw, a.raw);
            continue;
        }
        assert_eq!((&b.raw, b.crc, &b.method, &b.mtime), (&a.raw, a.crc, &a.method, &a.mtime), "{}", b.name);
        identical += 1;
    }
    assert_eq!(identical, before.len() - 1);
    println!("byte-identical untouched entries: {identical}/{}", before.len() - 1);

    let reopened = Book::open(&out).unwrap();
    assert!(reopened.chapter_xhtml(3).unwrap().contains("수정됨"));
    // Saving the saved book again copies every entry raw.
    let again = out.with_file_name("again.epub");
    let mut book = Book::open(&out).unwrap();
    book.save(&again).unwrap();
    let (x, y) = (raw_entries(&out), raw_entries(&again));
    assert!(x.iter().zip(&y).all(|(a, b)| a.raw == b.raw && a.crc == b.crc && a.mtime == b.mtime));
}

#[test]
fn cfi_round_trip_on_korean_chapter() {
    let book = open("epub3-ko.epub");
    let (xhtml, nodes) = book.chapter_annotated(3).unwrap();
    assert!(xhtml.contains("<span data-cfi-node=\"1\">안녕하세요. 이것은 한국어 장입니다.</span>"), "{xhtml}");
    assert!(xhtml.starts_with("<?xml") && xhtml.contains("<!DOCTYPE html>"));
    let texts: Vec<&str> = nodes.iter().map(|n| n.text.as_str()).collect();
    assert_eq!(texts, ["제2장 한국어", "안녕하세요. 이것은 한국어 장입니다.", "소절 2.1", "더 많은 텍스트."]);
    assert_eq!(nodes[1].path, "/4/2[ch2]/4/1");
    let mut start = 0;
    for node in &nodes {
        let len = node.text.chars().count();
        for local in 0..=len {
            let cfi = book.cfi_make(3, &node.path, node.chunk_offset + local).unwrap();
            assert_eq!(book.cfi_resolve(&cfi).unwrap(), (3, start + local), "{cfi}");
        }
        start += len;
    }
    assert_eq!(book.cfi_make(3, "/4/2[ch2]/4/1", 3).unwrap(), "epubcfi(/6/8!/4/2[ch2]/4/1:3)");
    // A CFI from another reading system: element target, stale index fixed by the id.
    assert_eq!(book.cfi_resolve("epubcfi(/6/8!/4/2[ch2]/6[s21])").unwrap(), (3, 27));
    assert!(book.cfi_resolve("epubcfi(/6/8!/4/9[s21]/2/1:2)").unwrap_err().contains("not the last step"));
    assert_eq!(book.cfi_resolve("epubcfi(/6/8!/4/2[ch2]/6[s21]/2/1:2)").unwrap(), (3, 29));
    assert_eq!(book.cfi_resolve("epubcfi(/6/6)").unwrap(), (2, 0));
    assert!(book.cfi_make(3, "/4/2[ch2]/4/1", 99).is_err());
    assert!(book.cfi_resolve("garbage").is_err());
}

#[test]
fn split_and_merge_update_spine_manifest_nav_and_ncx() {
    let mut book = open("epub2.epub");
    let src = book.chapter_xhtml(2).unwrap();
    let at = src.find("<div id=\"s11\"").unwrap();
    assert_eq!(book.split_chapter(2, at).unwrap(), 3);
    let spine = book.spine();
    assert_eq!(spine.len(), 5);
    assert_eq!(spine[3].href.as_deref(), Some("EPUB/text/ch001-1.xhtml"));
    assert_eq!(spine[4].href.as_deref(), Some("EPUB/text/ch002.xhtml"));
    let toc = book.toc();
    let s11 = toc_entry(&toc, "Section 1.1");
    assert_eq!((s11.href.as_deref(), s11.spine), (Some("EPUB/text/ch001-1.xhtml"), Some(3)));
    assert_eq!(toc_entry(&toc, "Chapter One").spine, Some(2));
    assert!(book.chapter_xhtml(3).unwrap().contains("<h2>Section 1.1</h2>"));
    assert!(!book.chapter_xhtml(2).unwrap().contains("Section 1.1"));
    let nav = String::from_utf8(book.resource("EPUB/nav.xhtml", None).unwrap()).unwrap();
    assert!(nav.contains("href=\"text/ch001-1.xhtml#s11\""), "{nav}");
    let ncx = String::from_utf8(book.resource("EPUB/toc.ncx", None).unwrap()).unwrap();
    assert!(ncx.contains("src=\"text/ch001-1.xhtml#s11\""), "{ncx}");
    assert!(ncx.contains("src=\"text/ch001.xhtml#ch1\""));
    let opf = String::from_utf8(book.resource("EPUB/content.opf", None).unwrap()).unwrap();
    assert!(opf.contains("<item id=\"ch001_xhtml-1\" href=\"text/ch001-1.xhtml\" media-type=\"application/xhtml+xml\"/>"), "{opf}");
    assert!(opf.contains("    <itemref idref=\"ch001_xhtml\" />\n    <itemref idref=\"ch001_xhtml-1\"/>\n"), "{opf}");

    let out = tmpdir("split").join("split.epub");
    book.save(&out).unwrap();
    let mut book = Book::open(&out).unwrap();
    assert_eq!(toc_entry(&book.toc(), "Section 1.1").spine, Some(3));
    let errors: Vec<_> = book.validate(None).unwrap().into_iter().filter(|f| f.severity == Severity::Error).collect();
    assert!(errors.is_empty(), "{errors:?}");

    book.merge_chapters(2).unwrap();
    assert_eq!(book.spine().len(), 4);
    let toc = book.toc();
    let s11 = toc_entry(&toc, "Section 1.1");
    assert_eq!((s11.href.as_deref(), s11.spine), (Some("EPUB/text/ch001.xhtml"), Some(2)));
    let merged = book.chapter_xhtml(2).unwrap();
    assert!(merged.contains("Intro text.") && merged.contains("<h2>Section 1.1</h2>"));
    assert!(book.resource("EPUB/text/ch001-1.xhtml", None).is_err());
    let ncx = String::from_utf8(book.resource("EPUB/toc.ncx", None).unwrap()).unwrap();
    assert!(ncx.contains("src=\"text/ch001.xhtml#s11\""), "{ncx}");
    assert!(book.validate(None).unwrap().iter().all(|f| f.severity != Severity::Error));
}

#[test]
fn merge_points_chapter_links_at_the_merged_part() {
    let mut book = open("epub3-ko.epub");
    book.merge_chapters(2).unwrap();
    let toc = book.toc();
    let ko = toc_entry(&toc, "제2장 한국어");
    assert_eq!((ko.href.as_deref(), ko.fragment.as_deref(), ko.spine), (Some("EPUB/text/ch001.xhtml"), Some("ch2"), Some(2)));
    let cfi = book.cfi_make(2, "/4/4[ch2]/4/1", 2).unwrap();
    assert_eq!(cfi, "epubcfi(/6/6!/4/4[ch2]/4/1:2)");
    assert!(book.merge_chapters(2).is_err(), "only one chapter follows");
    assert!(book.merge_chapters(0).is_err(), "nav cannot be merged");
}

#[test]
fn metadata_edits_round_trip() {
    let mut book = open("epub3-ko.epub");
    book.set_metadata(&[
        ("title".into(), vec!["새 제목 New".into()]),
        ("creator".into(), vec!["김작가".into(), "Second Author".into()]),
        ("date".into(), vec![]),
        ("publisher".into(), vec!["출판사 & Co".into()]),
    ])
    .unwrap();
    assert!(book.set_metadata(&[("title".into(), vec![])]).is_err());
    assert!(book.set_metadata(&[("bogus".into(), vec!["x".into()])]).is_err());
    let out = tmpdir("meta").join("meta.epub");
    book.save(&out).unwrap();
    let md = Book::open(&out).unwrap().metadata();
    let get = |k: &str| md.elements.iter().find(|(key, _)| key == k).map(|(_, v)| v.clone());
    assert_eq!(get("title").unwrap(), ["새 제목 New"]);
    assert_eq!(get("creator").unwrap(), ["김작가", "Second Author"]);
    assert_eq!(get("publisher").unwrap(), ["출판사 & Co"]);
    assert_eq!(get("date"), None);
    let opf = String::from_utf8(Book::open(&out).unwrap().resource("EPUB/content.opf", None).unwrap()).unwrap();
    assert!(opf.contains("<dc:creator id=\"epub-creator-1\">김작가</dc:creator>\n    <dc:creator>Second Author</dc:creator>"), "{opf}");
    assert!(opf.contains("<meta refines=\"#epub-creator-1\""));
}

#[test]
fn resources_add_rename_remove_and_validate() {
    let mut book = open("epub3-ko.epub");
    assert!(book.validate(None).unwrap().iter().all(|f| f.severity != Severity::Error));
    let id = book.add_resource("EPUB/fonts/나눔.otf", "font/otf", b"OTTO".to_vec(), None).unwrap();
    assert_eq!(id, "나눔.otf");
    assert_eq!(book.resource("EPUB/fonts/나눔.otf", None).unwrap(), b"OTTO");
    assert!(book.add_resource("EPUB/fonts/나눔.otf", "font/otf", vec![], None).is_err());
    let chapter = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>n</title></head><body><p>새 장</p></body></html>";
    book.add_resource("EPUB/text/new.xhtml", "application/xhtml+xml", chapter.as_bytes().to_vec(), Some(4)).unwrap();
    assert_eq!(book.spine()[4].href.as_deref(), Some("EPUB/text/new.xhtml"));
    assert!(book.add_resource("EPUB/text/bad.xhtml", "application/xhtml+xml", b"<p>".to_vec(), None).is_err());

    book.rename_resource("EPUB/media/file0.png", "EPUB/images/그림 1.png").unwrap();
    let ch1 = book.chapter_xhtml(2).unwrap();
    assert!(ch1.contains("src=\"../images/그림%201.png\""), "{ch1}");
    assert_eq!(&book.resource("../images/그림%201.png", Some("EPUB/text/ch001.xhtml")).unwrap()[..4], b"\x89PNG");
    book.rename_resource("EPUB/text/ch002.xhtml", "EPUB/chapters/two.xhtml").unwrap();
    let toc = book.toc();
    assert_eq!(toc_entry(&toc, "소절 2.1").href.as_deref(), Some("EPUB/chapters/two.xhtml"));
    let two = book.chapter_xhtml(3).unwrap();
    assert!(two.contains("href=\"../styles/stylesheet1.css\""), "{two}");
    assert!(book.validate(None).unwrap().iter().all(|f| f.severity != Severity::Error));

    book.remove_resource("EPUB/images/그림 1.png").unwrap();
    let findings = book.validate(None).unwrap();
    let broken = findings.iter().find(|f| f.severity == Severity::Error).expect("broken image reference");
    assert_eq!((broken.file.as_str(), broken.line), ("EPUB/text/ch001.xhtml", Some(18)));
    assert!(book.remove_resource("EPUB/nav.xhtml").is_err());
    assert!(book.remove_resource("EPUB/content.opf").is_err());
}

#[test]
fn failed_edits_leave_the_book_unchanged() {
    let mut book = open("epub3-ko.epub");
    let before = book.chapter_xhtml(2).unwrap();
    let err = book.set_chapter(2, "<html><body><p>open</body></html>").unwrap_err();
    assert!(err.starts_with("EPUB/text/ch001.xhtml:1:"), "{err}");
    assert!(book.split_chapter(2, 5).is_err());
    assert!(book.split_chapter(9, 5).is_err());
    assert!(book.rename_resource("EPUB/text/ch001.xhtml", "EPUB/text/ch002.xhtml").is_err());
    assert!(!book.modified());
    assert_eq!(book.chapter_xhtml(2).unwrap(), before);
}

#[test]
fn epubcheck_findings_are_mapped_to_archive_files() {
    let dir = tmpdir("epubcheck");
    let script = dir.join("epubcheck");
    std::fs::write(
        &script,
        "#!/bin/sh\necho \"Validating using EPUB version 3.3 rules.\"\necho \"ERROR(RSC-005): $1/EPUB/text/ch001.xhtml(14,3): element \\\"div\\\" not allowed here\" >&2\nexit 1\n",
    )
    .unwrap();
    std::process::Command::new("chmod").arg("+x").arg(&script).status().unwrap();
    let book = open("epub3-ko.epub");
    let findings = book.validate(Some(&script)).unwrap();
    let f = findings.iter().find(|f| f.source == "epubcheck").unwrap();
    assert_eq!((f.file.as_str(), f.line, f.column), ("EPUB/text/ch001.xhtml", Some(14), Some(3)));
    assert!(f.message.starts_with("RSC-005: element"));
}

#[test]
fn structural_edits_undo_and_redo_one_step_each() {
    let mut book = open("epub2.epub");
    let spine = book.spine();
    let toc = book.toc();
    let title = book.metadata().elements.iter().find(|(k, _)| k == "title").map(|(_, v)| v.clone());
    let src = book.chapter_xhtml(2).unwrap();
    assert!(book.undo().is_err(), "nothing to undo in an unedited book");

    book.set_metadata(&[("title".into(), vec!["Changed".into()])]).unwrap();
    let at = src.find("<div id=\"s11\"").unwrap();
    book.split_chapter(2, at).unwrap();
    book.add_resource("EPUB/fonts/a.otf", "font/otf", b"OTTO".to_vec(), None).unwrap();
    assert_eq!(book.undo_labels(), ["Add resource", "Split chapter", "Edit metadata"]);

    assert_eq!(book.undo().unwrap(), "Add resource");
    assert!(book.resource("EPUB/fonts/a.otf", None).is_err());
    assert_eq!(book.spine().len(), spine.len() + 1, "the split is still in place");
    assert_eq!(book.redo_labels(), ["Add resource"]);

    assert_eq!(book.undo().unwrap(), "Split chapter");
    assert_eq!(book.spine(), spine);
    assert_eq!(book.toc(), toc);
    assert_eq!(book.chapter_xhtml(2).unwrap(), src);

    assert_eq!(book.undo().unwrap(), "Edit metadata");
    let after = book.metadata().elements.iter().find(|(k, _)| k == "title").map(|(_, v)| v.clone());
    assert_eq!(after, title);

    assert_eq!(book.redo().unwrap(), "Edit metadata");
    assert_eq!(book.redo().unwrap(), "Split chapter");
    assert_eq!(book.spine().len(), spine.len() + 1);
    assert!(book.chapter_xhtml(3).unwrap().contains("<h2>Section 1.1</h2>"));
    assert!(book.validate(None).unwrap().iter().all(|f| f.severity != Severity::Error));

    book.set_metadata(&[("title".into(), vec!["Other".into()])]).unwrap();
    assert!(book.redo().is_err(), "a new edit drops the redo steps");
    assert!(book.modified());
}

#[test]
fn new_book_has_chapters_navigation_and_validates() {
    let page = |body: &str| {
        format!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" lang=\"ko\"><head><meta charset=\"utf-8\"/><title>t</title></head><body>{body}</body></html>"
        )
    };
    let seed = office_reader_epub_dyn::seed::Seed {
        version: "3.0".into(),
        title: "제목 Title".into(),
        language: "ko".into(),
        identifier: "urn:uuid:1".into(),
        creators: vec!["저자".into()],
        chapters: vec![page("<h1 id=\"a\">One</h1>"), page("<h1 id=\"b\">Two</h1>")],
        nav_list: "<ol><li><a href=\"text/chapter-1.xhtml#a\">One</a></li><li><a href=\"text/chapter-2.xhtml#b\">Two</a></li></ol>".into(),
        stylesheet: "body { margin: 1em; }".into(),
    };
    let book = Book::from_bytes(office_reader_epub_dyn::seed::build(&seed).unwrap()).unwrap();
    assert_eq!(book.spine().len(), 2);
    assert_eq!(book.metadata().version, "3.0");
    let toc = book.toc();
    assert_eq!(toc.iter().map(|n| n.label.as_str()).collect::<Vec<_>>(), ["One", "Two"]);
    assert_eq!(toc[1].spine, Some(1));
    assert!(book.chapter_xhtml(1).unwrap().contains("Two"));
    let errors: Vec<_> = book.validate(None).unwrap().into_iter().filter(|f| f.severity == Severity::Error).collect();
    assert!(errors.is_empty(), "{errors:?}");
}

#[test]
fn new_epub2_book_has_an_ncx_and_no_navigation_document() {
    let page = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>t</title></head><body><h1 id=\"a\">One</h1></body></html>";
    let seed = office_reader_epub_dyn::seed::Seed {
        version: "2.0".into(),
        title: "Title".into(),
        language: "en".into(),
        identifier: "urn:uuid:2".into(),
        creators: vec![],
        chapters: vec![page.into()],
        nav_list: "<navPoint id=\"n1\" playOrder=\"1\"><navLabel><text>One</text></navLabel><content src=\"text/chapter-1.xhtml#a\"/></navPoint>".into(),
        stylesheet: String::new(),
    };
    let book = Book::from_bytes(office_reader_epub_dyn::seed::build(&seed).unwrap()).unwrap();
    assert_eq!(book.metadata().version, "2.0");
    assert_eq!(book.toc().iter().map(|n| n.label.as_str()).collect::<Vec<_>>(), ["One"]);
    let errors: Vec<_> = book.validate(None).unwrap().into_iter().filter(|f| f.severity == Severity::Error).collect();
    assert!(errors.is_empty(), "{errors:?}");
}

#[test]
fn new_book_with_an_unknown_version_is_an_error() {
    let seed = office_reader_epub_dyn::seed::Seed {
        version: "4.0".into(),
        title: "t".into(),
        language: "en".into(),
        identifier: "i".into(),
        creators: vec![],
        chapters: vec!["x".into()],
        nav_list: String::new(),
        stylesheet: String::new(),
    };
    assert!(office_reader_epub_dyn::seed::build(&seed).unwrap_err().contains("is not 2.0 or 3.0"));
}

#[test]
fn new_book_without_chapters_is_an_error() {
    let seed = office_reader_epub_dyn::seed::Seed {
        version: "3.0".into(),
        title: "t".into(),
        language: "en".into(),
        identifier: "i".into(),
        creators: vec![],
        chapters: vec![],
        nav_list: String::new(),
        stylesheet: String::new(),
    };
    assert!(office_reader_epub_dyn::seed::build(&seed).unwrap_err().contains("at least one chapter"));
}

#[test]
fn spine_item_and_cover_edits_are_undoable_steps() {
    let mut book = open("epub3-ko.epub");
    let before = book.spine()[0].clone();
    assert!(before.linear);
    book.set_spine_item(0, false, &["page-spread-right".into()]).unwrap();
    let after = book.spine()[0].clone();
    assert!(!after.linear);
    assert_eq!(after.properties, ["page-spread-right"]);
    assert_eq!(book.undo_labels()[0], "Edit chapter properties");
    book.undo().unwrap();
    assert_eq!(book.spine()[0].linear, before.linear);
    assert_eq!(book.spine()[0].properties, before.properties);
    assert!(book.set_spine_item(99, true, &[]).is_err());

    assert_eq!(book.cover().unwrap(), None);
    let image = "EPUB/media/file0.png".to_string();
    assert!(book.images().unwrap().contains(&image));
    book.set_cover(Some(&image)).unwrap();
    assert_eq!(book.cover().unwrap(), Some(image));
    assert_eq!(book.undo_labels()[0], "Set cover");
    book.undo().unwrap();
    assert_eq!(book.cover().unwrap(), None);
    assert!(book.set_cover(Some("nowhere.png")).is_err());
}
