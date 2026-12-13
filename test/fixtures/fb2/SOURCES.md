# FB2 fixtures

| File | Book | Source | Basis | sha256 |
|------|------|--------|-------|--------|
| `skorina-ecclesiastes.fb2` | *Ecclesiastes or the Gatherer* (Скарына, Эклезіастес), Francysk Skaryna, printed Prague 1518, e-edition of the Vilnius Belarusian Museum (2022); UTF-8, 17 sections, one cover image, no notes body | https://archive.org/download/skorina-eklesiastes-1518/Skorina_Eklesiastes_2022.fb2, downloaded unchanged on 2026-12-13 with a generic `curl` client | Internet Archive item `skorina-eklesiastes-1518`, licence URL Public Domain Mark 1.0 (http://creativecommons.org/publicdomain/mark/1.0/) | `ae95e8c63b9558883e9d3bea7a7d2e16eea61501b2996b6f300fe53d707317f2` |
| `skorina-ecclesiastes.fb2.zip` | The same file in a zip archive, made with `zip -X -9 skorina-ecclesiastes.fb2.zip skorina-ecclesiastes.fb2` (FB2.zip is by convention one `.fb2` in a zip) | derived from the file above | as above | `1245ff818c3b9f2095341a7dd9a3200ccae2acd24be2fc2b96414ac4897603aa` |

No free real FB2 with a notes body, poems, tables or footnote links was found; the Rust tests in
`rust/epub-dyn/tests/fb2.rs` and the footnote test in `test/office-reader-epub-viewing-converted-test.el`
build small synthetic FB2 documents for those elements (written for this project, nothing
copied).
