# MOBI fixtures

Real books, downloaded unchanged on 2026-12-13 with a generic `curl` client. Only
public-domain texts are used. Nothing in them was executed or modified.

| File | Book | Source | Basis | sha256 |
|------|------|--------|-------|--------|
| `yellow-wallpaper-gutenberg.mobi` | *The Yellow Wallpaper*, Charlotte Perkins Gilman (1892), Project Gutenberg #1952, "Kindle (older)" download | https://www.gutenberg.org/ebooks/1952.kindle.images | Public domain in the USA (the book's own `dc:rights`); the Project Gutenberg licence text inside the file applies to the trademark only | `4c43faf9a01fe4669331fc6b6d3f41b44ae4370e2915cbed1f79c46c21e9a315` |
| `skorina-ecclesiastes.mobi` | *Ecclesiastes or the Gatherer* (Скарына, Эклезіастес), Francysk Skaryna, printed Prague 1518, e-edition of the Vilnius Belarusian Museum (2022), Cyrillic | https://archive.org/download/skorina-eklesiastes-1518/Skorina_Eklesiastes_2022.mobi | Internet Archive item `skorina-eklesiastes-1518`, licence URL Public Domain Mark 1.0 (http://creativecommons.org/publicdomain/mark/1.0/) | `fc51a161b85151a8f7643e3289c6b7216588cc7e9e137a10ef215bfeeed9975f` |
| `epictetus-short-works-boko.mobi` | *Short Works*, Epictetus, tr. George Long, Standard Ebooks | the `tests/fixtures/epictetus.mobi` of https://github.com/zacharydenton/boko (the file as of the commit that last changed it, 79a3c9a, 2026-01-16), made from the Standard Ebooks edition | The text is public domain; Standard Ebooks dedicates its contribution to the public domain (CC0 1.0). The repository itself is GPL-3.0-or-later | `22024182e48d3d6a0d294604ac737818cd3e484735a974597d6daafbc84a5583` |

Why these three: the Gutenberg file is a plain MOBI 6 with an NCX of two entries; the Skorina file
is MOBI with UTF-8 Cyrillic text and 17 chapters; the Epictetus file has the flat 243-entry
numbered table of contents (restarting roman numerals under four parts) that the reader nests.

The DRM refusals in `test/office-reader-epub-viewing-converted-test.el` and `rust/epub-dyn/tests/kindle.rs`
set the PalmDOC encryption field of the Gutenberg file (record 0, byte 12) to 1 or 2 in memory;
no encrypted book is stored.
