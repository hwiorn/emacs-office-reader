//! FB2 and FB2.zip open as EPUB, read-only: sections become chapters, the
//! notes body becomes footnotes, binaries become images. The real book is
//! test/fixtures/fb2 (see its SOURCES.md); the element coverage uses a
//! synthetic book written for this test, because no free real book has every
//! element.

use office_reader_epub_dyn::book::{Book, TocNode};
use office_reader_epub_dyn::convert::Origin;
use office_reader_epub_dyn::validate::Severity;
use std::path::PathBuf;

const PNG: &str = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==";

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/fb2").join(name)
}

fn synthetic() -> String {
    format!(
        r##"<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
<description>
 <title-info>
  <genre>prose_classic</genre><genre>sf</genre>
  <author><first-name>Anna</first-name><middle-name>B.</middle-name><last-name>Writer</last-name></author>
  <author><nickname>Pen</nickname></author>
  <book-title>Test &amp; Book</book-title>
  <annotation><p>About the book.</p></annotation>
  <date value="1999-01-02">January 2, 1999</date>
  <coverpage><image l:href="#cover.png"/></coverpage>
  <lang>en</lang>
  <translator><first-name>T</first-name><last-name>Ranslator</last-name></translator>
  <sequence name="Series X" number="2"/>
 </title-info>
 <document-info><author><nickname>scanner</nickname></author><id>doc-id-1</id><version>1.0</version></document-info>
 <publish-info><publisher>Pub Co</publisher><year>2001</year></publish-info>
</description>
<body>
<title><p>Main body</p></title>
<epigraph><p>Epi text</p><text-author>Epi Author</text-author></epigraph>
<section id="s1"><title><p>Chapter One</p><p>second line</p></title>
 <p>Plain <emphasis>em</emphasis> <strong>st</strong> <strikethrough>del</strikethrough> H<sub>2</sub>O x<sup>2</sup> <code>c</code> <a l:href="#n1" type="note">[1]</a> <a l:href="http://example.org/">ext</a> <style name="fancy">sty</style></p>
 <empty-line/>
 <subtitle>A subtitle</subtitle>
 <cite><p>Quote</p><text-author>Q Author</text-author></cite>
 <poem><title><p>Poem T</p></title><stanza><v>line one</v><v>line two</v></stanza><text-author>PA</text-author></poem>
 <table><tr><th>H</th><td align="right" colspan="2">cell</td></tr></table>
 <image l:href="#pic.png" title="A picture"/>
 <p>Inline <image l:href="#pic.png"/> picture.</p>
 <section id="s1a"><title><p>Nested</p></title><p>Deep &amp; wide</p></section>
</section>
<section><title><p>Chapter Two</p></title><p>Two text</p></section>
</body>
<body name="notes"><section id="n1"><title><p>1</p></title><p>The note.</p></section></body>
<binary id="cover.png" content-type="image/png">{PNG}</binary>
<binary id="pic.png" content-type="image/png">
{PNG}
</binary>
</FictionBook>"##
    )
}

fn open_bytes(bytes: Vec<u8>) -> Book {
    Book::from_bytes(bytes).unwrap_or_else(|e| panic!("{e}"))
}

fn chapter_text(book: &Book, index: usize) -> String {
    book.chapter_annotated(index).unwrap().1.into_iter().map(|n| n.text).collect::<Vec<_>>().join(" ")
}

fn labels(nodes: &[TocNode]) -> Vec<&str> {
    nodes.iter().map(|n| n.label.as_str()).collect()
}

fn value(book: &Book, name: &str) -> Vec<String> {
    book.metadata().elements.iter().find(|(k, _)| k == name).map(|(_, v)| v.clone()).unwrap_or_default()
}

#[test]
fn the_title_info_becomes_the_metadata() {
    let book = open_bytes(synthetic().into_bytes());
    assert_eq!(book.origin(), Origin::Fb2);
    assert_eq!(value(&book, "title"), ["Test & Book"]);
    assert_eq!(value(&book, "creator"), ["Anna B. Writer", "Pen"]);
    assert_eq!(value(&book, "language"), ["en"]);
    assert_eq!(value(&book, "identifier"), ["doc-id-1"]);
    assert_eq!(value(&book, "publisher"), ["Pub Co"]);
    assert_eq!(value(&book, "subject"), ["prose_classic", "sf"]);
    assert_eq!(value(&book, "date"), ["1999-01-02"]);
    assert_eq!(value(&book, "description"), ["About the book."]);
    assert_eq!(value(&book, "contributor"), ["T Ranslator"]);
}

#[test]
fn sections_become_chapters_and_the_toc_follows_the_nesting() {
    let book = open_bytes(synthetic().into_bytes());
    assert_eq!(book.spine().len(), 4, "front matter, two chapters, notes");
    let toc = book.toc();
    assert_eq!(labels(&toc), ["Test & Book", "Chapter One second line", "Chapter Two", "Notes"]);
    assert_eq!(labels(&toc[1].children), ["Nested"]);
    assert_eq!(toc[1].children[0].fragment.as_deref(), Some("s1a"));
    assert_eq!(toc[1].spine, Some(1));
    let front = chapter_text(&book, 0);
    for want in ["Test & Book", "Anna B. Writer", "Pen", "About the book.", "Main body", "Epi text", "Epi Author"] {
        assert!(front.contains(want), "front matter lacks {want:?}: {front}");
    }
}

#[test]
fn every_inline_and_block_element_has_an_xhtml_form() {
    let book = open_bytes(synthetic().into_bytes());
    let x = book.chapter_xhtml(1).unwrap();
    for want in [
        "<em>em</em>",
        "<strong>st</strong>",
        "<s>del</s>",
        "H<sub>2</sub>O",
        "x<sup>2</sup>",
        "<code>c</code>",
        r##"<a href="notes.xhtml#n1" epub:type="noteref" role="doc-noteref">[1]</a>"##,
        r#"<a href="http://example.org/">ext</a>"#,
        r#"<span class="fancy">sty</span>"#,
        r#"<p class="empty-line"><br/></p>"#,
        r#"<p class="subtitle">A subtitle</p>"#,
        r#"<blockquote class="cite"><p>Quote</p><p class="text-author">Q Author</p></blockquote>"#,
        r#"<div class="poem">"#,
        r#"<div class="stanza"><p class="verse">line one</p><p class="verse">line two</p></div>"#,
        r#"<td align="right" colspan="2">cell</td>"#,
        "<th>H</th>",
        r#"<div class="image"><img src="../images/pic.png" alt="A picture"/></div>"#,
        r#"Inline <img src="../images/pic.png" alt=""/> picture."#,
        r#"<section id="s1a"><h2>Nested</h2><p>Deep &amp; wide</p></section>"#,
    ] {
        assert!(x.contains(want), "missing {want:?} in {x}");
    }
    assert!(x.contains("<h1>Chapter One<br/>second line</h1>"), "{x}");
    let front = book.chapter_xhtml(0).unwrap();
    assert!(front.contains(r#"<blockquote class="epigraph"><p>Epi text</p><p class="text-author">Epi Author</p></blockquote>"#), "{front}");
}

#[test]
fn the_notes_body_becomes_footnotes_the_reader_can_pop_up() {
    let book = open_bytes(synthetic().into_bytes());
    let notes = book.chapter_xhtml(3).unwrap();
    assert!(notes.contains(r#"<aside epub:type="footnote" role="doc-footnote" id="n1">"#), "{notes}");
    assert!(notes.contains("The note."), "{notes}");
    assert_eq!(book.chapter_path(3).unwrap(), "EPUB/text/notes.xhtml");
}

#[test]
fn binaries_become_images_and_the_cover() {
    let book = open_bytes(synthetic().into_bytes());
    assert_eq!(book.images().unwrap(), ["EPUB/images/cover.png", "EPUB/images/pic.png"]);
    assert_eq!(book.cover().unwrap().as_deref(), Some("EPUB/images/cover.png"));
    let png = book.store().read("EPUB/images/pic.png").unwrap();
    assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n");
}

#[test]
fn the_converted_book_validates() {
    let book = open_bytes(synthetic().into_bytes());
    let errors: Vec<_> = book.validate(None).unwrap().into_iter().filter(|f| f.severity == Severity::Error).collect();
    assert!(errors.is_empty(), "{errors:?}");
}

#[test]
fn an_fb2_in_a_legacy_encoding_is_decoded() {
    let src = r#"<?xml version="1.0" encoding="windows-1251"?><FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"><description><title-info><book-title>Книга</book-title><lang>ru</lang></title-info></description><body><section><p>Привет, мир</p></section></body></FictionBook>"#;
    let (bytes, _, _) = encoding_rs::WINDOWS_1251.encode(src);
    let book = open_bytes(bytes.into_owned());
    assert_eq!(value(&book, "title"), ["Книга"]);
    assert!(chapter_text(&book, 1).contains("Привет, мир"));
}

#[test]
fn a_book_without_sections_is_one_chapter() {
    let src = r#"<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"><description><title-info><book-title>Flat</book-title><lang>en</lang></title-info></description><body><p>Just text</p></body></FictionBook>"#;
    let book = open_bytes(src.as_bytes().to_vec());
    assert_eq!(book.spine().len(), 1);
    assert!(chapter_text(&book, 0).contains("Just text"));
}

#[test]
fn a_single_wrapper_section_is_replaced_by_its_subsections() {
    let src = r#"<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"><description><title-info><book-title>W</book-title><lang>en</lang></title-info></description><body><section><title><p>All</p></title><section><title><p>One</p></title><p>a</p></section><section><title><p>Two</p></title><p>b</p></section></section></body></FictionBook>"#;
    let book = open_bytes(src.as_bytes().to_vec());
    assert_eq!(labels(&book.toc()), ["W", "One", "Two"]);
}

#[test]
fn text_that_is_not_fb2_is_an_error_not_a_panic() {
    for src in ["<FictionBook><description>", "<FictionBook xmlns=\"x\"><body></FictionBook>", "<FictionBook></FictionBook>"] {
        let err = Book::from_bytes(src.as_bytes().to_vec()).err().expect(src);
        assert!(err.contains("FB2"), "{err}");
    }
}

#[test]
fn the_real_book_opens_with_its_chapters_cover_and_text() {
    let book = Book::open(&fixture("skorina-ecclesiastes.fb2")).unwrap();
    assert_eq!(book.origin(), Origin::Fb2);
    assert_eq!(value(&book, "title"), ["Еклесиастес или Соборник"]);
    assert_eq!(value(&book, "language"), ["be"]);
    assert_eq!(book.spine().len(), 18, "front matter and the 17 sections");
    let toc = book.toc();
    assert_eq!(toc.len(), 18);
    assert_eq!(toc[5].label, "Глава 1.");
    assert_eq!(toc[17].label, "Божиею милостию доконана ест сия книга");
    assert!(toc[4].label.starts_with("Еклесиастест или Соборник премудраго царя Саломона, зуполне") && toc[4].label.ends_with('…'), "{}", toc[4].label);
    assert!(toc[4].label.chars().count() <= 81);
    assert!(chapter_text(&book, 5).contains("(2) Суета над суетами, рече Соборник."));
    assert_eq!(book.images().unwrap(), ["EPUB/images/_0.jpg"]);
    assert_eq!(book.cover().unwrap().as_deref(), Some("EPUB/images/_0.jpg"));
    let jpeg = book.store().read("EPUB/images/_0.jpg").unwrap();
    assert_eq!(&jpeg[..3], b"\xff\xd8\xff");
}

#[test]
fn every_word_of_the_real_book_survives_the_conversion() {
    let source = std::fs::read_to_string(fixture("skorina-ecclesiastes.fb2")).unwrap();
    let body = &source[source.find("<body>").unwrap()..source.find("</body>").unwrap()];
    let plain: String = {
        let mut out = String::new();
        let mut inside = false;
        for c in body.chars() {
            match c {
                '<' => inside = true,
                '>' => {
                    inside = false;
                    out.push(' ');
                }
                c if !inside => out.push(c),
                _ => {}
            }
        }
        out
    };
    let wanted: Vec<&str> = plain.split_whitespace().collect();
    let book = Book::open(&fixture("skorina-ecclesiastes.fb2")).unwrap();
    let got: String = (0..book.spine().len()).map(|i| chapter_text(&book, i)).collect::<Vec<_>>().join(" ");
    let got: std::collections::HashSet<&str> = got.split_whitespace().collect();
    let missing: Vec<&&str> = wanted.iter().filter(|w| !got.contains(*w)).collect();
    assert!(missing.is_empty(), "{} of {} words missing: {:?}", missing.len(), wanted.len(), &missing[..missing.len().min(10)]);
}

#[test]
fn an_fb2_zip_opens_like_the_fb2_inside_it() {
    let plain = Book::open(&fixture("skorina-ecclesiastes.fb2")).unwrap();
    let zipped = Book::open(&fixture("skorina-ecclesiastes.fb2.zip")).unwrap();
    assert_eq!(zipped.origin(), Origin::Fb2);
    assert_eq!(zipped.spine().len(), plain.spine().len());
    assert_eq!(chapter_text(&zipped, 7), chapter_text(&plain, 7));
}

#[test]
fn the_real_book_saves_as_an_epub_that_reopens() {
    let dir = std::env::temp_dir().join(format!("office-reader-fb2-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let source = dir.join("copy.fb2");
    std::fs::copy(fixture("skorina-ecclesiastes.fb2"), &source).unwrap();
    let mut book = Book::open(&source).unwrap();
    assert!(book.save(&source).unwrap_err().contains("Save As EPUB"));
    let out = dir.join("copy.epub");
    book.save(&out).unwrap();
    let again = Book::open(&out).unwrap();
    assert_eq!(again.origin(), Origin::Epub);
    assert_eq!(again.spine().len(), 18);
    assert_eq!(again.toc().len(), 18);
    assert!(again.cover().unwrap().is_some());
    std::fs::remove_dir_all(&dir).unwrap();
}
