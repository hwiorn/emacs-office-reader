# EPUB fixtures

| File | Origin | Licence |
|------|--------|---------|
| `epub2.epub`, `epub3-ko.epub`, `fixed-layout.epub`, `long.epub` | Written for this project (`long.epub`: three chapters of forty paragraphs, a picture, a footnote and a soft hyphen, for pagination, search and layout tests). | GPL-3.0-or-later |
| `rbook-example.epub` | `tests/ebooks/example.epub` of rbook 0.7.13 (https://github.com/devinsterling/rbook), unchanged. EPUB 3.3 with an NCX and a navigation document, landmarks, page lists, media overlays, refinement chains, a query and fragment in a TOC target. | Apache-2.0 |
| `rbook-epub2.epub` | `tests/ebooks/epub2/` of rbook 0.7.13 zipped with `zip -r -X` (no mimetype entry, empty spine). | Apache-2.0 |
| `rbook-relaxed.epub` | `tests/ebooks/epub3_relaxed/` of rbook 0.7.13 zipped with `zip -r -X` (no mimetype entry, spine entries naming missing manifest items, self-closing `dc:format`, right-to-left progression). | Apache-2.0 |
| `kepub.kepub.epub` | `epub2.epub` with each sentence of the `p`, `h1` and `h2` elements of its two chapters wrapped in `<span class="koboSpan" id="kobo.PARAGRAPH.SENTENCE">` and the chapter body wrapped in Kobo's `book-columns` and `book-inner` divs, the structure of a KEPUB made by Kobo's tools (https://wiki.mobileread.com/wiki/Kepub). Made by a script written for this project; not a Kobo product. | GPL-3.0-or-later |

The tests that use the rbook files are `rust/epub-dyn/tests/upstream.rs` and
`test/office-reader-epub-upstream-test.el`; the inventory of the upstream cases is
`docs/plans/2026-12-12-upstream-test-port.md`.

The tests that use `kepub.kepub.epub` are `rust/epub-dyn/tests/kepub.rs` and
`test/office-reader-epub-viewing-kepub-test.el`. The DRM tests build their books from
`epub2.epub` plus a synthetic marker file (`rights.xml`, `sinf.xml`,
`license.lcpl` or an `encryption.xml`) in `rust/epub-dyn/tests/drm.rs` and the
same Lisp file; no DRM-protected book is stored in the repository.
