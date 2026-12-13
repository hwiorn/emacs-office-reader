# DjVu fixtures

Downloaded 2026-12-13 with curl (default client, no account). The files are data only; nothing in them is executed.

| File | Origin | Licence | sha256 |
|------|--------|---------|--------|
| `in-flanders-fields-1921.djvu` | John McCrae, *In Flanders Fields and Other Poems*, 1921 edition (28 pages, 500 dpi scan with an OCR text layer, no outline). Scan from the Internet Archive (https://archive.org/details/fieldsinflanders00mccrrich), stored on Wikimedia Commons as `File:In Flanders Fields - 1921.djvu`; downloaded from https://upload.wikimedia.org/wikipedia/commons/9/99/In_Flanders_Fields_-_1921.djvu. Unchanged. | Public domain (Commons marks it "Public domain", Copyrighted: False; the author died in 1918 and the book was published in 1921). | `dbd1f1bb447a85367b6439e9b4ac9f60d30fc3def7a40d014a249430a30cf886` |
| `ghostscript-example.djvu` | Wikimedia Commons `File:Example.djvu` (https://commons.wikimedia.org/wiki/File:Example.djvu), "Example for DjVu with 3 pages created from Ghostscript examples" (text, graphics and colour images, 600 dpi, 3 pages, no outline), downloaded from https://upload.wikimedia.org/wikipedia/commons/a/a2/Example.djvu. Unchanged. | AGPL-3.0 (Ghostscript authors, as stated on the Commons file page). | `b5f318efb06b06e6ac6f581fb8666f5bb13eeb6ab87f37466640448681d7e9de` |
| `ghostscript-example-outline.djvu` | `ghostscript-example.djvu` with a four-entry outline ("Title page" -> page 1; "First part" -> page 2 with the children "Second page" -> page 2 and "Third page" -> page 3) added through `djvu_rs::editor::DocumentEditor` (`SetBookmarks`); the page data is unchanged. Made for this project because no freely licensed DjVu with an outline of this size was found. | AGPL-3.0, as its source. | `34b87f1c6265b8ef3a0bf3d906bc1111bf0a4a4f4b1d7c43e73bef1d9d5ec7ef` |

The tests that use them are `rust/djvu-dyn/tests/read.rs` and `test/office-reader-djvu-test.el`.
