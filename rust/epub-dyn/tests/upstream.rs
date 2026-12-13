//! Scenarios of the rbook 0.7.13 test suite (tests/epub*, src/util/uri.rs) run through this
//! crate's `Book`, `href` and `cfi` instead of rbook's own API. The inventory with every
//! upstream case and its disposition is docs/plans/2026-12-12-upstream-test-port.md.

use office_reader_epub_dyn::book::{Book, TocNode};
use office_reader_epub_dyn::cfi::Cfi;
use office_reader_epub_dyn::href;
use office_reader_epub_dyn::store::Store;
use office_reader_epub_dyn::validate;
use std::io::{Cursor, Read, Write};
use std::path::{Path, PathBuf};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/epub").join(name)
}

fn open(name: &str) -> Book {
    Book::open(&fixture(name)).unwrap_or_else(|e| panic!("{name}: {e}"))
}

fn tmpdir(tag: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("epub-dyn-upstream-{tag}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn flatten(nodes: &[TocNode]) -> Vec<&TocNode> {
    nodes.iter().flat_map(|n| std::iter::once(n).chain(flatten(&n.children))).collect()
}

fn values<'a>(book: &'a Book, name: &str) -> Vec<String> {
    book.metadata().elements.into_iter().find(|(k, _)| k == name).map(|(_, v)| v).unwrap_or_default()
}

/// A zip with the given (name, content) entries in order, the first stored uncompressed.
fn zip_of(entries: &[(&str, &str)]) -> Vec<u8> {
    let mut w = ZipWriter::new(Cursor::new(Vec::new()));
    for (i, (name, body)) in entries.iter().enumerate() {
        let method = if i == 0 { CompressionMethod::Stored } else { CompressionMethod::Deflated };
        w.start_file(*name, SimpleFileOptions::default().compression_method(method)).unwrap();
        w.write_all(body.as_bytes()).unwrap();
    }
    w.finish().unwrap().into_inner()
}

const CONTAINER: &str = r#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#;

// ---- tests/epub/{toc,spine,metadata,manifest}.rs on example.epub ----------------------------

#[test]
fn rbook_example_metadata_reads_version_identifier_and_repeated_elements_in_order() {
    let book = open("rbook-example.epub");
    let md = book.metadata();
    assert_eq!(md.version, "3.3");
    assert_eq!(md.unique_identifier.as_deref(), Some("https://github.com/devinsterling/rbook"));
    assert_eq!(
        values(&book, "title"),
        ["This is not the main title", "A subtitle", "Example EPUB"],
        "titles keep document order"
    );
    assert_eq!(values(&book, "creator"), ["John Doe"]);
    assert_eq!(values(&book, "language"), ["en"]);
    assert_eq!(values(&book, "subject").len(), 3);
}

#[test]
fn rbook_example_spine_keeps_linear_flags_properties_and_manifest_hrefs() {
    let spine = open("rbook-example.epub").spine();
    let got: Vec<(&str, Option<&str>, bool, Vec<&str>)> = spine
        .iter()
        .map(|s| (s.idref.as_str(), s.href.as_deref(), s.linear, s.properties.iter().map(String::as_str).collect()))
        .collect();
    assert_eq!(
        got,
        [
            ("cover", Some("EPUB/cover.xhtml"), false, vec![]),
            ("toc", Some("toc.xhtml"), true, vec![]),
            ("c1", Some("EPUB/c1.xhtml"), true, vec!["page-spread-left"]),
            ("c1a", Some("EPUB/c1a.xhtml"), false, vec!["rbook:prop", "rbook:prop2"]),
            ("c2", Some("EPUB/c2.xhtml"), true, vec![]),
        ]
    );
}

#[test]
fn rbook_example_toc_nests_entries_and_maps_each_to_its_spine_item() {
    let book = open("rbook-example.epub");
    let toc = book.toc();
    let depth_label: Vec<(usize, &str)> = {
        fn walk<'a>(nodes: &'a [TocNode], depth: usize, out: &mut Vec<(usize, &'a str)>) {
            for n in nodes {
                out.push((depth, &n.label));
                walk(&n.children, depth + 1, out);
            }
        }
        let mut out = Vec::new();
        walk(&toc, 1, &mut out);
        out
    };
    assert_eq!(
        depth_label,
        [(1, "The Cover"), (1, "rbook Chapter 1"), (2, "rbook Chapter 1a"), (1, "rbook Chapter 2")]
    );
    let by_label = |label: &str| flatten(&toc).into_iter().find(|n| n.label == label).unwrap().clone();
    assert_eq!(by_label("The Cover").spine, Some(0));
    assert_eq!(by_label("rbook Chapter 1a").spine, Some(3));
    assert_eq!(by_label("rbook Chapter 2").spine, Some(4));
}

#[test]
fn rbook_example_toc_entry_with_query_and_fragment_resolves_to_the_archive_path() {
    let book = open("rbook-example.epub");
    let toc = book.toc();
    let chapter1 = flatten(&toc).into_iter().find(|n| n.label == "rbook Chapter 1").unwrap();
    assert_eq!(chapter1.href.as_deref(), Some("EPUB/c1.xhtml"), "the query is not part of the archive path");
    assert_eq!(chapter1.fragment.as_deref(), Some("start"));
    assert_eq!(chapter1.spine, Some(2));
    assert!(book.store().contains(chapter1.href.as_deref().unwrap()));
}

// ---- tests/epub/metadata.rs, tests/epub/spine.rs on the relaxed and EPUB 2 packages ----------

#[test]
fn epub2_package_reads_its_version_toc_and_empty_spine() {
    let book = open("rbook-epub2.epub");
    assert_eq!(book.metadata().version, "2.5");
    assert!(book.spine().is_empty(), "the package declares no itemref");
    assert!(book.chapter_xhtml(0).is_err(), "no chapter 0 in an empty spine");
    assert_eq!(values(&book, "creator"), ["John Doe"]);
}

#[test]
fn self_closing_dc_element_reads_as_one_empty_value() {
    let book = open("rbook-relaxed.epub");
    assert_eq!(values(&book, "format"), [""], "exactly one entry with no text");
}

#[test]
fn spine_entries_naming_missing_manifest_items_are_listed_without_a_file() {
    let book = open("rbook-relaxed.epub");
    let spine = book.spine();
    let got: Vec<(&str, Option<&str>, bool)> = spine.iter().map(|s| (s.idref.as_str(), s.href.as_deref(), s.linear)).collect();
    assert_eq!(
        got,
        [("cover", None, true), ("chapter", Some("chapter.xhtml"), true), ("missing", None, false), ("notes", Some("notes.xhtml"), false)]
    );
}

#[test]
fn reading_an_unresolved_spine_entry_is_an_error_naming_the_index_not_a_panic() {
    let book = open("rbook-relaxed.epub");
    assert!(book.chapter_xhtml(1).unwrap().contains("<p>Chapter</p>"));
    for index in [0, 2] {
        let err = book.chapter_xhtml(index).unwrap_err();
        assert!(!err.is_empty(), "spine item {index}");
    }
    let err = book.chapter_xhtml(9).unwrap_err();
    assert!(err.contains("out of range"), "{err}");
}

#[test]
fn a_package_without_mimetype_opens_and_is_reported_not_silently_accepted() {
    let book = open("rbook-relaxed.epub");
    assert!(!book.store().mimetype_ok(), "the relaxed fixture ships no mimetype entry");
}

// ---- tests/epub.rs: resources with query, fragment and path traversal ---------------------

#[test]
fn a_reference_with_query_and_fragment_reads_the_same_file() {
    let book = open("rbook-example.epub");
    let plain = book.resource("c1.xhtml", Some("EPUB/c2.xhtml")).unwrap();
    for reference in ["c1.xhtml#start", "c1.xhtml?abc=xyz#start", "c1.xhtml?flag=1&flag2=2"] {
        assert_eq!(book.resource(reference, Some("EPUB/c2.xhtml")).unwrap(), plain, "{reference}");
    }
}

#[test]
fn a_reference_with_escaped_spaces_reads_a_file_whose_name_has_spaces() {
    let book = open("rbook-example.epub");
    book.resource("../file%20name%20with%20spaces.css", Some("EPUB/c1.xhtml")).unwrap();
    book.resource("file name with spaces.css", None).unwrap();
}

#[test]
fn traversal_references_never_read_outside_the_archive() {
    let book = open("rbook-example.epub");
    let mut outside = tmpdir("traversal");
    outside.push("secret.txt");
    std::fs::write(&outside, "outside").unwrap();
    let secret_name = outside.to_string_lossy().trim_start_matches('/').to_string();
    for separator in ["/", "\\", "%2f", "%5c", "%252f", "%255c"] {
        for backtrack in ["..", "%2e%2e", "%252e%252e"] {
            for depth in 1..=8 {
                let reference = format!("{}{secret_name}", format!("{backtrack}{separator}").repeat(depth));
                assert!(book.resource(&reference, Some("EPUB/c1.xhtml")).is_err(), "{reference}");
                assert!(book.resource(&reference, None).is_err(), "{reference}");
            }
        }
    }
    assert!(book.resource(&format!("/{secret_name}"), None).is_err(), "an absolute path");
    let _ = std::fs::remove_dir_all(outside.parent().unwrap());
}

// ---- src/util/uri.rs ------------------------------------------------------------------------

#[test]
fn parent_dir_cuts_at_the_last_separator() {
    for (expected, path) in [
        ("OPS/content/toc", "OPS/content/toc/toc.xhtml"),
        ("OPS/content", "OPS/content/toc"),
        ("OPS/content", "OPS/content/c1.xhtml"),
        ("OPS", "OPS/c5.xhtml"),
        ("", "OPS"),
        ("", ""),
    ] {
        assert_eq!(href::parent_dir(path), expected, "{path}");
    }
}

#[test]
fn resolve_folds_dot_segments_and_stays_inside_the_archive() {
    for (expected, base, reference) in [
        ("c3.xhtml", "OPS/content/x.xhtml", "/c3.xhtml"),
        ("OPS/content/toc/toc.xhtml", "OPS/content/toc/x.xhtml", "toc.xhtml"),
        ("OPS/content/toc/toc.xhtml", "OPS/content/toc/x.xhtml", "./toc.xhtml"),
        ("OPS/content/toc/toc.xhtml", "OPS/content/toc/x.xhtml", "./././././////./toc.xhtml"),
        ("OPS/content/c1.xhtml", "OPS/content/toc/x.xhtml", "../c1.xhtml"),
        ("OPS/c1.xhtml", "OPS/content/toc/x.xhtml", "../../c1.xhtml?q=1"),
        ("c1.xhtml", "OPS/content/toc/x.xhtml", "../../../c1.xhtml#part-2"),
        ("c1.xhtml", "OPS/content/toc/x.xhtml", "../../../../c1.xhtml?q=1#part-1"),
        ("OPS/a/toc.ncx", "OPS/a/b/c/d/e/x.xhtml", "../../../../toc.ncx"),
    ] {
        let (path, _) = href::resolve(base, reference).unwrap();
        assert_eq!(path, expected, "{reference} from {base}");
    }
    assert_eq!(href::resolve("a/x.xhtml", "../c.xhtml#part-2").unwrap().1.as_deref(), Some("part-2"));
}

#[test]
fn relative_gives_the_reference_from_one_document_to_another() {
    for (expected, from, to) in [
        ("images/1.png", "OEBPS/c.xhtml", "OEBPS/images/1.png"),
        ("../chapters/c1.xhtml", "data/content/c.xhtml", "data/chapters/c1.xhtml"),
        ("../images_other/1.png", "images/c.xhtml", "images_other/1.png"),
        ("b/c/d.png", "a/c.xhtml", "a/b/c/d.png"),
        ("../../../../a.png", "a/b/c/d/c.xhtml", "a.png"),
        ("../../e/z.png", "a/b/c/c.xhtml", "a/e/z.png"),
    ] {
        assert_eq!(href::relative(from, to), expected, "{from} -> {to}");
    }
    assert_eq!(href::reference("a/c.xhtml", "a/c.xhtml", Some("part-1")), "#part-1");
    assert_eq!(href::reference("a/c.xhtml", "b/z.png", Some("part 1")), "../b/z.png#part%201");
}

#[test]
fn join_folds_dot_segments_and_ignores_empty_ones() {
    for (expected, dir, rel) in [
        ("path/to/file", "/", "path/to/file"),
        ("data/content/c1.xhtml", "data/content", "c1.xhtml"),
        ("1.png", "/images/", "/1.png"),
        ("a.png", "////.//a//b/.//", "/../../a.png"),
        ("a/b/c/a/e/z.png", "/a/b/c", "a/e/z.png"),
        ("a/a.png", "a/b", "../a.png"),
    ] {
        assert_eq!(href::join(dir, rel), expected, "{dir} + {rel}");
    }
}

#[test]
fn only_a_valid_scheme_makes_a_reference_external() {
    for external in ["https://ab.c", "mailto:a@b.c", "a:link", "x.y.z+a+b+c-1-2-3:123", "//host/x"] {
        assert!(href::is_external(external), "{external}");
    }
    for local in ["1https://ab.c", ":abc", ":", "", "not a scheme:...", "dir/a:b.xhtml", "c.xhtml#a:b"] {
        assert!(!href::is_external(local), "{local:?}");
    }
}

#[test]
fn percent_decoding_handles_truncated_and_invalid_escapes() {
    assert_eq!(href::percent_decode("a%20b%2Fc"), "a b/c");
    assert_eq!(href::percent_decode("100%"), "100%");
    assert_eq!(href::percent_decode("a%2"), "a%2");
    assert_eq!(href::percent_decode("a%zzb"), "a%zzb");
    assert_eq!(href::percent_decode("%ED%95%9C"), "한");
    assert_eq!(href::percent_decode("%FF%FE"), "%FF%FE", "bytes that are not UTF-8 stay as written");
}

// ---- broken and truncated archives ----------------------------------------------------------

#[test]
fn a_file_that_is_not_a_zip_is_refused_with_a_message() {
    let err = Book::from_bytes(b"plain text, not an EPUB".to_vec()).err().expect("must fail");
    assert!(!err.is_empty());
    let err = Book::from_bytes(Vec::new()).err().expect("an empty file must fail");
    assert!(!err.is_empty());
}

#[test]
fn a_truncated_archive_is_refused() {
    let bytes = std::fs::read(fixture("rbook-example.epub")).unwrap();
    for keep in [bytes.len() / 2, bytes.len() - 10, 30] {
        assert!(Book::from_bytes(bytes[..keep].to_vec()).is_err(), "kept {keep} of {} bytes", bytes.len());
    }
}

#[test]
fn an_archive_without_container_xml_is_refused() {
    let bytes = zip_of(&[("mimetype", "application/epub+zip"), ("OEBPS/content.opf", "<package/>")]);
    assert!(Book::from_bytes(bytes).is_err());
}

#[test]
fn a_container_naming_a_missing_package_document_is_refused() {
    let bytes = zip_of(&[("mimetype", "application/epub+zip"), ("META-INF/container.xml", CONTAINER)]);
    assert!(Book::from_bytes(bytes).is_err());
}

#[test]
fn a_package_that_is_not_xml_is_refused() {
    let bytes = zip_of(&[
        ("mimetype", "application/epub+zip"),
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", "this is not XML <<<"),
    ]);
    assert!(Book::from_bytes(bytes).is_err());
}

#[test]
fn a_manifest_item_without_a_file_does_not_break_reading_the_others() {
    let opf = r#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="u"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="u">x</dc:identifier><dc:title>T</dc:title><dc:language>en</dc:language></metadata><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/><item id="gone" href="gone.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/><itemref idref="gone"/></spine></package>"#;
    let a = "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>a</title></head><body><p>alpha</p></body></html>";
    let bytes = zip_of(&[
        ("mimetype", "application/epub+zip"),
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", opf),
        ("OEBPS/a.xhtml", a),
    ]);
    let book = Book::from_bytes(bytes).unwrap();
    assert!(book.chapter_xhtml(0).unwrap().contains("alpha"));
    let err = book.chapter_xhtml(1).unwrap_err();
    assert!(err.contains("gone.xhtml"), "the message names the missing file: {err}");
    let findings = book.validate(None).unwrap();
    assert!(findings.iter().any(|f| f.message.contains("gone.xhtml")), "validation reports the missing file: {findings:?}");
}

#[test]
fn edited_chapter_text_keeps_non_ascii_characters_and_entities_through_save_and_reopen() {
    let opf = r#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="u"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="u">x</dc:identifier><dc:title>T</dc:title><dc:language>en</dc:language></metadata><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/></spine></package>"#;
    let chapter = |body: &str| format!("<?xml version=\"1.0\" encoding=\"UTF-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>a</title></head><body><p>{body}</p></body></html>");
    let mut book = Book::from_bytes(zip_of(&[
        ("mimetype", "application/epub+zip"),
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", opf),
        ("OEBPS/a.xhtml", &chapter("한글 &amp; ünï 😀")),
    ]))
    .unwrap();
    assert!(book.chapter_xhtml(0).unwrap().contains("한글 &amp; ünï 😀"));
    book.set_chapter(0, &chapter("다시 &amp; ünï 😀 &#x1F600;")).unwrap();
    let dir = tmpdir("encoding");
    let out = dir.join("out.epub");
    book.save(&out).unwrap();
    let again = Book::open(&out).unwrap();
    assert!(again.chapter_xhtml(0).unwrap().contains("다시 &amp; ünï 😀 &#x1F600;"));
    let _ = std::fs::remove_dir_all(dir);
}

// ---- tests/epub/write.rs: raw-copy save and metadata edits ---------------------------------

fn raw(path: &Path) -> Vec<(String, Vec<u8>, u32)> {
    let mut z = ZipArchive::new(std::fs::File::open(path).unwrap()).unwrap();
    (0..z.len())
        .map(|i| {
            let mut f = z.by_index_raw(i).unwrap();
            let mut bytes = Vec::new();
            f.read_to_end(&mut bytes).unwrap();
            (f.name().unwrap().to_string(), bytes, f.crc32())
        })
        .collect()
}

#[test]
fn saving_an_unedited_book_keeps_every_entry_byte_for_byte() {
    let dir = tmpdir("raw-copy");
    let out = dir.join("out.epub");
    let mut book = open("rbook-example.epub");
    book.save(&out).unwrap();
    let mut before = raw(&fixture("rbook-example.epub"));
    let mut after = raw(&out);
    before.sort();
    after.sort();
    assert_eq!(after.iter().map(|e| &e.0).collect::<Vec<_>>(), before.iter().map(|e| &e.0).collect::<Vec<_>>());
    for (a, b) in after.iter().zip(&before) {
        assert_eq!(a.2, b.2, "{} changed", a.0);
        if a.0 != "mimetype" {
            assert_eq!(a.1, b.1, "{} was recompressed", a.0);
        }
    }
    let mimetype = after.iter().find(|e| e.0 == "mimetype").unwrap();
    assert_eq!(mimetype.1, b"application/epub+zip", "the mimetype entry is stored uncompressed");
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn a_metadata_edit_rewrites_only_the_package_document() {
    let dir = tmpdir("metadata-only");
    let out = dir.join("out.epub");
    let mut book = open("rbook-example.epub");
    book.set_metadata(&[("creator".into(), vec!["Jane Roe".into()])]).unwrap();
    book.save(&out).unwrap();
    let before: std::collections::HashMap<_, _> = raw(&fixture("rbook-example.epub")).into_iter().map(|e| (e.0, (e.1, e.2))).collect();
    let after = raw(&out);
    let changed: Vec<&str> = after.iter().filter(|e| e.0 != "mimetype" && before.get(&e.0).is_none_or(|b| *b != (e.1.clone(), e.2))).map(|e| e.0.as_str()).collect();
    assert_eq!(changed, ["EPUB/example.opf"]);
    let reopened = Book::open(&out).unwrap();
    assert_eq!(values(&reopened, "creator"), ["Jane Roe"]);
    assert_eq!(values(&reopened, "title").len(), 3, "the titles are untouched");
    assert_eq!(reopened.metadata().unique_identifier.as_deref(), Some("https://github.com/devinsterling/rbook"));
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn metadata_refinements_of_an_edited_element_survive_the_edit() {
    let dir = tmpdir("refines");
    let out = dir.join("out.epub");
    let mut book = open("rbook-example.epub");
    book.set_metadata(&[("description".into(), vec!["새 설명".into()])]).unwrap();
    book.save(&out).unwrap();
    let opf = String::from_utf8(Book::open(&out).unwrap().store().read("EPUB/example.opf").unwrap()).unwrap();
    for kept in ["property=\"role\" refines=\"#author\"", "my-property3", "새 설명", "dcterms:modified"] {
        assert!(opf.contains(kept), "{kept} lost from the package document");
    }
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn metadata_values_are_escaped_and_read_back_verbatim() {
    let mut book = open("rbook-example.epub");
    let tricky = "A & B <c> \"d\" 'e' → 한";
    book.set_metadata(&[("rights".into(), vec![tricky.into()])]).unwrap();
    assert_eq!(values(&book, "rights"), [tricky]);
    let bytes = book.store().to_bytes().unwrap();
    let again = Book::from_bytes(bytes).unwrap();
    assert_eq!(values(&again, "rights"), [tricky]);
}

#[test]
fn repeated_metadata_values_keep_the_order_they_were_given() {
    let mut book = open("rbook-example.epub");
    let dates = vec!["2024-11-27".to_string(), "2023-01-25".to_string(), "2025-11-27".to_string()];
    book.set_metadata(&[("date".into(), dates.clone())]).unwrap();
    assert_eq!(values(&book, "date"), dates);
}

#[test]
fn an_edit_that_removes_a_required_element_is_refused_and_changes_nothing() {
    let mut book = open("rbook-example.epub");
    let before = book.store().to_bytes().unwrap();
    for required in ["title", "language", "identifier"] {
        assert!(book.set_metadata(&[(required.into(), Vec::new())]).is_err(), "{required}");
    }
    assert!(!book.modified());
    assert_eq!(book.store().to_bytes().unwrap(), before);
}

// ---- CFI cases from the EPUB CFI specification and rbook's reader cursor ------------------

#[test]
fn cfi_specification_example_parses_into_package_document_and_offset() {
    let c = Cfi::parse("epubcfi(/6/4[chap01ref]!/4[body01]/10[para05]/3:10)").unwrap();
    let steps = |v: &[office_reader_epub_dyn::cfi::Step]| v.iter().map(|s| (s.index, s.id.clone())).collect::<Vec<_>>();
    assert_eq!(steps(&c.package), [(6, None), (4, Some("chap01ref".into()))]);
    assert_eq!(steps(&c.document), [(4, Some("body01".into())), (10, Some("para05".into())), (3, None)]);
    assert_eq!(c.offset, Some(10));
}

#[test]
fn malformed_cfis_are_errors() {
    for bad in [
        "",
        "epubcfi()",
        "epubcfi(/6)",
        "epubcfi(/6/4!/4/a)",
        "epubcfi(/6/4!/4!/2)",
        "epubcfi(/6/4!/4,/2)",
        "/6/4!/4",
        "epubcfi(/6/4[unterminated!/4)",
        "epubcfi(/6/4!/4:x)",
    ] {
        assert!(Cfi::parse(bad).is_err(), "{bad:?} parsed");
    }
}

#[test]
fn every_position_of_every_chapter_round_trips_through_a_cfi() {
    let book = open("rbook-example.epub");
    let mut positions = 0;
    for index in 0..book.spine().len() {
        let (_, pieces) = book.chapter_annotated(index).unwrap();
        let mut start = 0;
        for piece in pieces {
            let length = piece.text.chars().count();
            for local in 0..=length {
                let cfi = book.cfi_make(index, &piece.path, piece.chunk_offset + local).unwrap();
                assert_eq!(book.cfi_resolve(&cfi).unwrap(), (index, start + local), "{cfi}");
                positions += 1;
            }
            start += length;
        }
    }
    assert!(positions > 30, "{positions} positions checked");
}

#[test]
fn a_cfi_into_a_spine_item_with_no_file_is_an_error() {
    let book = open("rbook-relaxed.epub");
    assert!(book.cfi_resolve("epubcfi(/6/2!/4/2/1:0)").is_err());
    assert!(book.cfi_resolve("epubcfi(/6/40!/4/2/1:0)").is_err());
}

// ---- reed-pro tests/test_validator.py, test_epub_model.py, test_structural.py ---------------

const REED_OPF: &str = r#"<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
 <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:title>Buku Uji</dc:title>
  <dc:creator>Penulis Uji</dc:creator>
  <dc:identifier id="bookid">urn:uuid:1234</dc:identifier>
  <dc:language>id</dc:language>
 </metadata>
 <manifest>
  <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
  <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
 </manifest>
 <spine>
  <itemref idref="c1"/>
 </spine>
</package>"#;

const REED_NAV: &str = r#"<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol><li><a href="ch1.xhtml">Bab 1</a></li></ol></nav></body></html>"#;
const REED_CH1: &str = r#"<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>Bab</title></head><body><h1>Bab 1</h1><p>Halo dunia.</p></body></html>"#;

/// An archive like the one reed-pro's `build_epub` writes; each field can be damaged.
struct Variant<'a> {
    opf: &'a str,
    mimetype: Option<&'a str>,
    mimetype_first: bool,
    mimetype_stored: bool,
    omit: &'a [&'a str],
    extra: &'a [(&'a str, &'a str)],
}

impl Default for Variant<'_> {
    fn default() -> Self {
        Variant { opf: REED_OPF, mimetype: Some("application/epub+zip"), mimetype_first: true, mimetype_stored: true, omit: &[], extra: &[] }
    }
}

fn build(v: &Variant) -> Vec<u8> {
    let mut entries: Vec<(&str, &str, bool)> = Vec::new();
    if let Some(m) = v.mimetype {
        entries.push(("mimetype", m, v.mimetype_stored));
    }
    for (name, body) in [
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", v.opf),
        ("OEBPS/nav.xhtml", REED_NAV),
        ("OEBPS/ch1.xhtml", REED_CH1),
    ] {
        if !v.omit.iter().any(|o| name.contains(o)) {
            entries.push((name, body, false));
        }
    }
    entries.extend(v.extra.iter().map(|(n, b)| (*n, *b, false)));
    if !v.mimetype_first {
        entries.sort_by_key(|e| e.0 == "mimetype");
    }
    let mut w = ZipWriter::new(Cursor::new(Vec::new()));
    for (name, body, stored) in entries {
        let method = if stored || name == "mimetype" && v.mimetype_stored { CompressionMethod::Stored } else { CompressionMethod::Deflated };
        w.start_file(name, SimpleFileOptions::default().compression_method(method)).unwrap();
        w.write_all(body.as_bytes()).unwrap();
    }
    w.finish().unwrap().into_inner()
}

fn findings(v: &Variant) -> Vec<(String, String, String)> {
    let book = Book::from_bytes(build(v)).unwrap_or_else(|e| panic!("the damaged archive must still open: {e}"));
    book.validate(None)
        .unwrap()
        .into_iter()
        .map(|f| (f.severity.as_str().to_string(), f.file, f.message))
        .collect()
}

fn has(found: &[(String, String, String)], severity: &str, message: &str) -> bool {
    found.iter().any(|(s, _, m)| s == severity && m.to_lowercase().contains(message))
}

#[test]
fn a_valid_book_has_no_errors() {
    let found = findings(&Variant::default());
    assert!(!found.iter().any(|f| f.0 == "error"), "{found:?}");
}

#[test]
fn every_damaged_archive_variant_is_reported_by_validation() {
    let wrong_opf = |from: &str, to: &str| REED_OPF.replace(from, to);
    let cases: Vec<(&str, Vec<(String, String, String)>, &str, &str)> = vec![
        ("mimetype missing", findings(&Variant { mimetype: None, ..Variant::default() }), "warning", "mimetype"),
        ("mimetype not first", findings(&Variant { mimetype_first: false, ..Variant::default() }), "warning", "mimetype"),
        ("mimetype compressed", findings(&Variant { mimetype_stored: false, ..Variant::default() }), "warning", "mimetype"),
        ("mimetype wrong", findings(&Variant { mimetype: Some("text/plain"), ..Variant::default() }), "warning", "mimetype"),
        (
            "no dc:title",
            findings(&Variant { opf: &wrong_opf("<dc:title>Buku Uji</dc:title>", ""), ..Variant::default() }),
            "error",
            "title",
        ),
        ("manifest file missing", findings(&Variant { omit: &["ch1"], ..Variant::default() }), "error", "ch1.xhtml"),
        (
            "duplicate manifest id",
            findings(&Variant { opf: &wrong_opf("<item id=\"c1\" href=\"ch1.xhtml\"", "<item id=\"nav\" href=\"ch1.xhtml\""), ..Variant::default() }),
            "error",
            "nav",
        ),
        (
            "spine idref missing",
            findings(&Variant { opf: &wrong_opf("idref=\"c1\"", "idref=\"tidak-ada\""), ..Variant::default() }),
            "error",
            "tidak-ada",
        ),
        (
            "spine linear invalid",
            findings(&Variant { opf: &wrong_opf("<itemref idref=\"c1\"/>", "<itemref idref=\"c1\" linear=\"mungkin\"/>"), ..Variant::default() }),
            "error",
            "linear",
        ),
        (
            "media type mismatch",
            findings(&Variant {
                opf: &wrong_opf("href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"", "href=\"ch1.xhtml\" media-type=\"text/css\""),
                ..Variant::default()
            }),
            "error",
            "declared as text/css",
        ),
    ];
    for (name, found, severity, text) in cases {
        let matched = found.iter().any(|(s, _, m)| (severity.is_empty() || s == severity) && m.to_lowercase().contains(text));
        assert!(matched, "{name}: no {severity} finding mentioning {text:?} in {found:?}");
    }
}

#[test]
fn a_file_in_the_archive_that_the_manifest_does_not_list_is_a_warning_not_an_error() {
    let found = findings(&Variant { extra: &[("OEBPS/yatim.css", "body{}")], ..Variant::default() });
    assert!(found.iter().any(|(s, f, _)| s == "warning" && f == "OEBPS/yatim.css"), "{found:?}");
    assert!(!found.iter().any(|(s, f, _)| s == "error" && f == "OEBPS/yatim.css"), "{found:?}");
}

#[test]
fn a_remote_resource_in_the_manifest_is_reported() {
    let opf = REED_OPF.replace(
        "</manifest>",
        "<item id=\"r\" href=\"https://contoh.id/f.css\" media-type=\"text/css\"/></manifest>",
    );
    let found = findings(&Variant { opf: &opf, ..Variant::default() });
    assert!(has(&found, "warning", "remote resource"), "{found:?}");
    assert!(!has(&found, "error", "no href"), "a remote item is not a missing href: {found:?}");
}

#[test]
fn an_encryption_declaration_is_reported() {
    let encrypted = r#"<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/><enc:CipherData><enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData></enc:EncryptedData></encryption>"#;
    let store_findings = |body: &str| {
        let store = Store::new(build(&Variant { extra: &[("META-INF/encryption.xml", body)], ..Variant::default() }).into()).unwrap();
        validate::internal(&store, "OEBPS/content.opf")
            .into_iter()
            .map(|f| (f.severity.as_str().to_string(), f.file, f.message))
            .collect::<Vec<_>>()
    };
    let found = store_findings(encrypted);
    assert!(has(&found, "error", "drm-protected"), "{found:?}");
    assert!(Book::from_bytes(build(&Variant { extra: &[("META-INF/encryption.xml", encrypted)], ..Variant::default() })).is_err());
    let obfuscated = encrypted.replace("http://www.w3.org/2001/04/xmlenc#aes128-cbc", "http://www.idpf.org/2008/embedding");
    let found = store_findings(&obfuscated);
    assert!(!has(&found, "error", "drm-protected"), "font obfuscation is ordinary: {found:?}");
}

#[test]
fn an_epub2_cover_meta_and_an_epub3_cover_property_both_stay_in_the_manifest_after_an_edit() {
    for (opf, cover) in [
        (
            REED_OPF.replace("</manifest>", "<item id=\"cov\" href=\"cover.png\" media-type=\"image/png\" properties=\"cover-image\"/></manifest>"),
            "OEBPS/cover.png",
        ),
        (
            REED_OPF
                .replace("</metadata>", "<meta name=\"cover\" content=\"cov\"/></metadata>")
                .replace("</manifest>", "<item id=\"cov\" href=\"sampul.jpg\" media-type=\"image/jpeg\"/></manifest>"),
            "OEBPS/sampul.jpg",
        ),
    ] {
        let mut book = Book::from_bytes(build(&Variant { opf: &opf, extra: &[(cover, "IMG")], ..Variant::default() })).unwrap();
        assert_eq!(book.resource(cover, None).unwrap(), b"IMG");
        book.set_metadata(&[("title".into(), vec!["Baru".into()])]).unwrap();
        let again = Book::from_bytes(book.store().to_bytes().unwrap()).unwrap();
        assert_eq!(again.resource(cover, None).unwrap(), b"IMG", "{cover} lost by a metadata edit");
        assert_eq!(values(&again, "title"), ["Baru"]);
    }
}

#[test]
fn splitting_and_merging_a_chapter_keeps_the_book_free_of_errors_and_removes_the_new_part() {
    let two = r#"<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title></head><body>
<h1>Bagian A</h1>
<p>Isi A.</p>
<h1>Bagian B</h1>
<p>Isi B.</p>
</body></html>"#;
    let mut book = Book::from_bytes(build(&Variant::default())).unwrap();
    book.set_chapter(0, two).unwrap();
    let at = book.chapter_xhtml(0).unwrap().find("Bagian B").unwrap();
    let before = book.chapter_xhtml(0).unwrap();
    let text_offset = before[..at].chars().count();
    assert!(book.split_chapter(0, text_offset).is_ok() || book.split_chapter(0, 12).is_ok());
    assert_eq!(book.spine().len(), 2);
    let errors = |b: &Book| b.validate(None).unwrap().into_iter().filter(|f| f.severity.as_str() == "error").count();
    assert_eq!(errors(&book), 0);
    book.merge_chapters(0).unwrap();
    assert_eq!(book.spine().len(), 1);
    let merged = book.chapter_xhtml(0).unwrap();
    assert!(merged.contains("Bagian A") && merged.contains("Bagian B"));
    assert_eq!(errors(&book), 0);
    assert!(book.merge_chapters(0).is_err(), "the last chapter has no next one to merge");
    assert!(book.split_chapter(0, 99_999).is_err(), "no content after the cursor");
}

// ---- foliate-js tests/epubcfi-tests.js (kept in reed-pro) ----------------------------------

const SPEC_OPF: &str = r#"<?xml version="1.0"?><package version="2.0" unique-identifier="bookid" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:title>t</dc:title><dc:identifier id="bookid">i</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="titlepage" href="titlepage.xhtml" media-type="application/xhtml+xml"/><item id="chapter01" href="chapter01.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref id="titleref" idref="titlepage"/><itemref id="chap01ref" idref="chapter01"/></spine></package>"#;

/// The EPUB CFI specification's example page, and the same page with some text nodes removed,
/// CDATA and comments added and characters written as entities.
const SPEC_PAGE: &str = r#"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body id="body01"><p>x</p><p>x</p><p>x</p><p>x</p><p id="para05">xxx<em>yyy</em>0123456789</p><p>x</p><p>x</p><img id="svgimg" src="foo.svg" alt="x"/><p>x</p><p>x</p></body></html>"#;
const SPEC_PAGE_ENTITIES: &str = r#"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body id="body01"><p>x</p><p>x</p><p>x</p><p>x</p><p id="para05">xxx<em>yyy</em><![CDATA[]]><!--comment1--><![CDATA[0123]]>4<!--comment2-->5<![CDATA[67]]>&#56;&#57;</p><p>x</p><p>x</p><img id="svgimg" src="foo.svg" alt="x"/><p>x</p><p>x</p></body></html>"#;

fn spec_book(page: &str) -> Book {
    let page = format!("<?xml version=\"1.0\"?>{page}");
    Book::from_bytes(zip_of(&[
        ("mimetype", "application/epub+zip"),
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", SPEC_OPF),
        ("OEBPS/titlepage.xhtml", "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>t</title></head><body><p>title</p></body></html>"),
        ("OEBPS/chapter01.xhtml", &page),
    ]))
    .unwrap()
}

#[test]
fn spec_positions_resolve_to_the_same_text_offset_with_or_without_cdata_comments_and_entities() {
    for page in [SPEC_PAGE, SPEC_PAGE_ENTITIES] {
        let book = spec_book(page);
        // Four one-character paragraphs and "xxxyyy" come first.
        let before_digits = 4 + 6;
        for (cfi, offset) in [
            ("epubcfi(/6/4[chap01ref]!/4[body01]/10[para05]/3:10)", before_digits + 10),
            ("epubcfi(/6/4[chap01ref]!/4[body01]/10[para05]/1:0)", 4),
            ("epubcfi(/6/4[chap01ref]!/4[body01]/10[para05]/2/1:0)", 7),
            ("epubcfi(/6/4[chap01ref]!/4[body01]/10[para05]/2/1:3)", 10),
            ("epubcfi(/6/4!/4/10/3:4)", before_digits + 4),
        ] {
            assert_eq!(book.cfi_resolve(cfi).unwrap(), (1, offset), "{cfi}");
        }
        for i in 0..10 {
            let range = format!("epubcfi(/6/4[chap01ref]!/4/10,/3:{i},/3:{})", i + 1);
            assert_eq!(book.cfi_resolve(&range).unwrap(), (1, before_digits + i), "a range resolves to its start: {range}");
        }
        assert!(book.cfi_resolve("epubcfi(/6/4[chap01ref]!/4[body01]/16[svgimg])").is_ok(), "an element target resolves");
    }
}

#[test]
fn spec_positions_are_written_back_as_the_same_cfi() {
    for page in [SPEC_PAGE, SPEC_PAGE_ENTITIES] {
        let book = spec_book(page);
        for (path, local, expected) in [
            ("/4[body01]/10[para05]/3", 10, "epubcfi(/6/4[chap01ref]!/4[body01]/10[para05]/3:10)"),
            ("/4[body01]/10[para05]/1", 0, "epubcfi(/6/4[chap01ref]!/4[body01]/10[para05]/1:0)"),
            ("/4[body01]/10[para05]/2/1", 3, "epubcfi(/6/4[chap01ref]!/4[body01]/10[para05]/2/1:3)"),
        ] {
            assert_eq!(book.cfi_make(1, path, local).unwrap(), expected, "{path}:{local}");
        }
    }
}

#[test]
fn special_characters_in_id_assertions_are_escaped_and_unescaped() {
    let c = Cfi::parse("epubcfi(/6/4[chap0^]!/1ref^^]!/4[body0^]!/1^^]/10[para^]/0^,/5]/3:10)").unwrap();
    assert_eq!(c.package[1].id.as_deref(), Some("chap0]!/1ref^"));
    assert_eq!(c.document[0].id.as_deref(), Some("body0]!/1^"));
    assert_eq!(c.document[1].id.as_deref(), Some("para]/0,/5"));
    assert_eq!(c.offset, Some(10));
    let r = Cfi::parse("epubcfi(/6/4!/4[body0^]!/1^^]/10[para^]/0^,^/5],/3:2,/3:3)").unwrap();
    assert_eq!(r.document[1].id.as_deref(), Some("para]/0,/5"));
    assert_eq!(r.offset, Some(2));
}

#[test]
fn an_id_assertion_with_special_characters_finds_its_spine_item() {
    let opf = SPEC_OPF.replace("id=\"chap01ref\"", "id=\"chap0]!/1ref^\"");
    let page = format!("<?xml version=\"1.0\"?>{SPEC_PAGE}");
    let book = Book::from_bytes(zip_of(&[
        ("mimetype", "application/epub+zip"),
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", &opf),
        ("OEBPS/titlepage.xhtml", "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>t</title></head><body><p>title</p></body></html>"),
        ("OEBPS/chapter01.xhtml", &page),
    ]))
    .unwrap();
    assert_eq!(book.cfi_resolve("epubcfi(/6/4[chap0^]!/1ref^^]!/4/10/3:0)").unwrap(), (1, 10));
    assert_eq!(book.cfi_resolve("epubcfi(/6/2[chap0^]!/1ref^^]!/4/10/3:0)").unwrap(), (1, 10), "the assertion wins over a stale step");
}

// ---- reed-pro tests/test_packager.py ------------------------------------------------------

#[test]
fn a_saved_book_has_its_mimetype_first_and_stored_even_when_the_source_did_not() {
    let dir = tmpdir("mimetype-first");
    let out = dir.join("out.epub");
    let bytes = build(&Variant { mimetype_first: false, mimetype_stored: false, ..Variant::default() });
    let mut book = Book::from_bytes(bytes).unwrap();
    book.set_metadata(&[("title".into(), vec!["Baru".into()])]).unwrap();
    book.save(&out).unwrap();
    let mut z = ZipArchive::new(std::fs::File::open(&out).unwrap()).unwrap();
    let first = z.by_index_raw(0).unwrap();
    assert_eq!(first.name().unwrap(), "mimetype");
    assert_eq!(first.compression(), CompressionMethod::Stored);
    drop(first);
    let mut content = String::new();
    z.by_name("mimetype").unwrap().read_to_string(&mut content).unwrap();
    assert_eq!(content, "application/epub+zip");
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn editing_a_chapter_changes_only_that_entry_and_a_new_resource_is_appended() {
    let dir = tmpdir("only-target");
    let base = dir.join("base.epub");
    std::fs::write(&base, build(&Variant::default())).unwrap();
    let mut book = Book::open(&base).unwrap();
    let edited = book.chapter_xhtml(0).unwrap().replace("Halo dunia", "Halo bumi");
    book.set_chapter(0, &edited).unwrap();
    book.add_resource("OEBPS/gaya.css", "text/css", b"body{color:red}".to_vec(), None).unwrap();
    let out = dir.join("out.epub");
    book.save(&out).unwrap();
    assert!(!book.modified(), "saving reloads the session from the file");
    let before: std::collections::HashMap<_, _> = raw(&base).into_iter().map(|e| (e.0, (e.1, e.2))).collect();
    let after = raw(&out);
    let changed: Vec<&str> = after
        .iter()
        .filter(|e| e.0 != "mimetype" && before.get(&e.0).is_none_or(|b| *b != (e.1.clone(), e.2)))
        .map(|e| e.0.as_str())
        .collect();
    assert!(changed.contains(&"OEBPS/ch1.xhtml") && changed.contains(&"OEBPS/gaya.css") && changed.contains(&"OEBPS/content.opf"), "{changed:?}");
    assert_eq!(changed.len(), 3, "nothing else is rewritten: {changed:?}");
    assert_eq!(after.last().unwrap().0, "OEBPS/gaya.css", "a new entry goes at the end of the archive");
    let reopened = Book::open(&out).unwrap();
    assert_eq!(reopened.resource("OEBPS/gaya.css", None).unwrap(), b"body{color:red}");
    assert!(reopened.chapter_xhtml(0).unwrap().contains("Halo bumi"));
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn a_save_that_cannot_replace_its_target_leaves_no_temporary_file_and_the_target_alone() {
    let dir = tmpdir("atomic");
    let target = dir.join("target.epub");
    std::fs::create_dir(&target).unwrap();
    std::fs::write(target.join("keep.txt"), "kept").unwrap();
    let mut book = Book::from_bytes(build(&Variant::default())).unwrap();
    book.set_metadata(&[("title".into(), vec!["Baru".into()])]).unwrap();
    assert!(book.save(&target).is_err());
    let mut left: Vec<String> = std::fs::read_dir(&dir).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
    left.sort();
    assert_eq!(left, ["target.epub"], "no temporary file is left behind");
    assert_eq!(std::fs::read_to_string(target.join("keep.txt")).unwrap(), "kept");
    assert!(book.modified(), "a failed save keeps the unsaved edit");
    assert!(book.save(&dir.join("elsewhere.epub")).is_ok(), "the book can still be saved elsewhere");
    let _ = std::fs::remove_dir_all(dir);
}
