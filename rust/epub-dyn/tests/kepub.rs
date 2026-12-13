//! Kobo KEPUB: an EPUB whose sentences are wrapped in `koboSpan` elements.
//! The fixture is `epub2.epub` with those spans added (see SOURCES.md), so
//! every reading result must equal the plain book's.

use office_reader_epub_dyn::book::Book;
use office_reader_epub_dyn::validate::Severity;
use std::path::PathBuf;

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/epub").join(name)
}

fn open(name: &str) -> Book {
    Book::open(&fixture(name)).unwrap_or_else(|e| panic!("{name}: {e}"))
}

fn chapter_text(book: &Book, index: usize) -> String {
    book.chapter_annotated(index).unwrap().1.into_iter().map(|n| n.text).collect()
}

#[test]
fn a_kepub_reads_the_same_text_as_the_book_it_was_made_from() {
    let (plain, kepub) = (open("epub2.epub"), open("kepub.kepub.epub"));
    assert_eq!(kepub.spine().len(), plain.spine().len());
    for index in 0..plain.spine().len() {
        assert_eq!(chapter_text(&kepub, index), chapter_text(&plain, index), "chapter {index}");
    }
    assert!(chapter_text(&kepub, 3).contains("안녕하세요. 이것은 한국어 장입니다."), "the sentences join without a gap");
}

#[test]
fn the_spans_are_kept_in_the_chapter_markup() {
    let kepub = open("kepub.kepub.epub");
    let xhtml = kepub.chapter_xhtml(3).unwrap();
    assert!(xhtml.contains(r#"<span class="koboSpan" id="kobo.2.2">"#), "{xhtml}");
    let (annotated, _) = kepub.chapter_annotated(3).unwrap();
    assert!(annotated.contains(r#"<span class="koboSpan" id="kobo.2.2"><span data-cfi-node="#), "{annotated}");
}

#[test]
fn every_position_of_a_kepub_round_trips_through_a_cfi() {
    let kepub = open("kepub.kepub.epub");
    let mut positions = 0;
    for index in 0..kepub.spine().len() {
        let (_, pieces) = kepub.chapter_annotated(index).unwrap();
        let mut start = 0;
        for piece in pieces {
            let length = piece.text.chars().count();
            for local in 0..=length {
                let cfi = kepub.cfi_make(index, &piece.path, piece.chunk_offset + local).unwrap();
                assert_eq!(kepub.cfi_resolve(&cfi).unwrap(), (index, start + local), "{cfi}");
                positions += 1;
            }
            start += length;
        }
    }
    assert!(positions > 30, "{positions} positions checked");
}

#[test]
fn a_cfi_in_a_second_sentence_names_its_span() {
    let kepub = open("kepub.kepub.epub");
    let (_, pieces) = kepub.chapter_annotated(3).unwrap();
    let second = pieces.iter().find(|n| n.text.starts_with("이것은")).unwrap();
    let cfi = kepub.cfi_make(3, &second.path, second.chunk_offset + 2).unwrap();
    assert!(cfi.contains("[kobo.2.2]"), "{cfi}");
}

#[test]
fn a_kepub_validates_without_errors() {
    let found = open("kepub.kepub.epub").validate(None).unwrap();
    assert!(!found.iter().any(|f| f.severity == Severity::Error), "{found:?}");
}

#[test]
fn saving_an_edited_kepub_keeps_the_spans_of_untouched_chapters() {
    let dir = std::env::temp_dir().join(format!("office-reader-kepub-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let out = dir.join("edited.kepub.epub");
    let mut kepub = open("kepub.kepub.epub");
    let untouched = kepub.store().read("EPUB/text/ch001.xhtml").unwrap();
    let edited = kepub.chapter_xhtml(3).unwrap().replace("더 많은 텍스트.", "고친 텍스트.");
    kepub.set_chapter(3, &edited).unwrap();
    kepub.save(&out).unwrap();

    let again = Book::open(&out).unwrap();
    assert_eq!(again.store().read("EPUB/text/ch001.xhtml").unwrap(), untouched);
    assert!(String::from_utf8(untouched).unwrap().contains(r#"class="koboSpan""#));
    let saved = again.chapter_xhtml(3).unwrap();
    assert!(saved.contains("고친 텍스트."));
    assert!(saved.contains(r#"<span class="koboSpan" id="kobo.2.1">"#), "{saved}");
    std::fs::remove_dir_all(&dir).unwrap();
}

/// A real Standard Ebooks KEPUB (test/fixtures/kepub/SOURCES.md): the Kobo conversion wraps every
/// sentence in a `koboSpan` and adds an `se-span` element around linked text.
fn real() -> Book {
    Book::open(&PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/kepub/epictetus-short-works-standard-ebooks.kepub.epub"))
        .unwrap()
}

#[test]
fn a_real_kobo_conversion_opens_clean_with_its_chapters_and_toc() {
    let book = real();
    assert_eq!(book.spine().len(), 7);
    assert_eq!(book.toc().len(), 7);
    assert_eq!(book.toc()[2].children.len(), 53);
    assert_eq!(book.toc()[3].children.len(), 141);
    let findings = book.validate(None).unwrap();
    assert!(findings.iter().all(|f| f.severity != Severity::Error), "{findings:?}");
}

#[test]
fn the_text_of_a_real_kepub_reads_without_span_breaks() {
    let book = real();
    let text = chapter_text(&book, 2);
    assert!(text.contains("Of things some are in our power, and others are not. In our power are opinion"), "{}", &text[..300]);
    assert!(!text.contains("kobo"), "span markup must not leak into the text");
    let sentence = "Of things some are in our power";
    assert_eq!(text.matches(sentence).count(), 1);
}

#[test]
fn real_kepub_spans_stay_in_the_markup_and_cfis_round_trip() {
    let book = real();
    assert!(book.chapter_xhtml(2).unwrap().contains(r#"<span id="kobo.1.1" class="koboSpan">"#));
    let (_, nodes) = book.chapter_annotated(2).unwrap();
    let node = nodes.iter().find(|n| n.text.starts_with("Of things some are")).expect("the first sentence");
    let cfi = book.cfi_make(2, &node.path, node.chunk_offset + 3).unwrap();
    let (index, _) = book.cfi_resolve(&cfi).unwrap();
    assert_eq!(index, 2);
}
