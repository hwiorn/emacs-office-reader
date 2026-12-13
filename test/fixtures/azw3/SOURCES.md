# AZW3 (KF8) fixtures

Real books, downloaded unchanged on 2026-12-13 with a generic `curl` client; the texts are public
domain. Nothing in them was executed or modified.

| File | Book | Source | Basis | sha256 |
|------|------|--------|-------|--------|
| `yellow-wallpaper-gutenberg.azw3` | *The Yellow Wallpaper*, Charlotte Perkins Gilman (1892), Project Gutenberg #1952, "Kindle" (KF8) download | https://www.gutenberg.org/ebooks/1952.kf8.images | Public domain in the USA (the book's own `dc:rights`) | `11f69a319e0cc089c696689f7c5dd566ffe708b0db4cb0415b6fd83aaf219dfe` |
| `epictetus-short-works-standard-ebooks.azw3` | *Short Works*, Epictetus, tr. George Long, Standard Ebooks (2026-12-08 build) | https://standardebooks.org/ebooks/epictetus/short-works/george-long/downloads/epictetus_short-works_george-long.azw3 (the site hands the file out after a "download has started" page; the file is the one linked from it) | Text public domain; Standard Ebooks dedicates its contribution to the public domain (CC0 1.0) | `ffc1f794fe7f4cb9b957065a8477fb4fe173f49def5ceb2455e298ad7a4b24fe` |

The Standard Ebooks file has endnote back-links to anchors (`#aid-...`) that the KF8 conversion
did not keep in the text (55 of 440 internal links); the reader points those at their chapter.
