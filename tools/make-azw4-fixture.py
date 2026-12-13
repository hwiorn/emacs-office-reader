#!/usr/bin/env python3
"""Wrap a PDF in a Kindle Print Replica (AZW4) container.

usage: make-azw4-fixture.py INPUT.pdf OUTPUT.azw4 "Title"

No free real AZW4 file exists (they are only sold, DRM-protected), so the
test fixture is built from the documented structure (KindleUnpack's
`processPrintReplica`): a Palm database whose record 0 holds a PalmDOC header, a MOBI header
(version 6) and EXTH metadata, and whose text records (uncompressed, 4096 bytes each) spell
"%MOP", the table count, the sections per table, an (offset, length) index and the PDF.
"""
import struct
import sys


def build(pdf: bytes, title: bytes) -> bytes:
    index_at = 8 + 4
    text = b"%MOP" + struct.pack(">II", 1, 1) + struct.pack(">II", index_at + 8, len(pdf)) + pdf
    records = [text[i : i + 4096] for i in range(0, len(text), 4096)]
    items = [(503, title), (100, b"office-reader"), (524, b"en")]
    body = b"".join(struct.pack(">II", kind, 8 + len(value)) + value for kind, value in items)
    pad = -(12 + len(body)) % 4
    exth = b"EXTH" + struct.pack(">II", 12 + len(body) + pad, len(items)) + body + b"\0" * pad
    mobi = bytearray(232)
    mobi[0:4] = b"MOBI"
    struct.pack_into(">I", mobi, 4, 232)  # header length
    struct.pack_into(">I", mobi, 8, 2)  # type: book
    struct.pack_into(">I", mobi, 12, 65001)  # UTF-8
    struct.pack_into(">I", mobi, 20, 6)  # file version
    struct.pack_into(">I", mobi, 0x70, 0x40)  # EXTH flags: there is an EXTH header
    name_offset = 16 + len(mobi) + len(exth)
    struct.pack_into(">II", mobi, 0x54 - 16, name_offset, len(title))
    record0 = struct.pack(">HHIHHHH", 1, 0, len(text), len(records), 4096, 0, 0) + bytes(mobi) + exth + title + b"\0\0"
    everything = [record0] + records
    first = 78 + 8 * len(everything) + 2
    offsets, at = [], first
    for r in everything:
        offsets.append(at)
        at += len(r)
    head = bytearray(78)
    head[0:32] = b"Print_Replica".ljust(32, b"\0")
    struct.pack_into(">II", head, 36, 0xE0E0E0E0, 0xE0E0E0E0)
    head[60:68] = b"BOOKMOBI"
    struct.pack_into(">I", head, 68, 2 * len(everything) - 1)
    struct.pack_into(">H", head, 76, len(everything))
    table = b"".join(struct.pack(">I", off) + b"\0" + struct.pack(">I", 2 * i)[1:] for i, off in enumerate(offsets))
    return bytes(head) + table + b"\0\0" + b"".join(everything)


if __name__ == "__main__":
    source, target, title = sys.argv[1:4]
    with open(source, "rb") as f:
        pdf = f.read()
    if not pdf.startswith(b"%PDF"):
        sys.exit("the input is not a PDF")
    with open(target, "wb") as f:
        f.write(build(pdf, title.encode()))
