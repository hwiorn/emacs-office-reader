# AZW4 (Kindle Print Replica) fixture

| File | What | Origin | sha256 |
|------|------|--------|--------|
| `four-pages.azw4` | `../pdf/four-pages.pdf` (written for this project, GPL-3.0-or-later) inside a Print Replica container | **Synthetic.** No free real AZW4 exists: the files are only sold, and protected. Built from the documented structure (KindleUnpack's `processPrintReplica`) by `tools/make-azw4-fixture.py`: a Palm database (`BOOKMOBI`) whose record 0 has a PalmDOC header, a MOBI header (version 6) and EXTH metadata, whose text records (uncompressed, 4096 bytes each) hold `%MOP`, the table count, the section count, an (offset, length) index and the PDF. | `250f8c17b37423021ee71e5f58c584c880f1b589b9daf3721640da4e67e500eb` |

Regenerate with `tools/make-azw4-fixture.py test/fixtures/pdf/four-pages.pdf test/fixtures/azw4/four-pages.azw4 "Four Pages (print replica)"`.
Real Print Replica books compress their text records (PalmDOC); the decoder is covered by the
unit tests of `rust/office-common/src/kindle.rs`, which build compressed records. The DRM refusal
test sets the encryption field of this file to 2 in memory.
