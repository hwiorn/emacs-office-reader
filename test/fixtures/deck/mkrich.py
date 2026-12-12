"""Regenerate test/fixtures/deck/rich.pptx, the deck the ODP writer tests save:
uv run --with python-pptx --with pillow python test/fixtures/deck/mkrich.py test/fixtures/deck

Slide 1 (Title Slide layout): title, subtitle, notes.
Slide 2 (Title and Content): a bulleted list with a second level, bold/italic/coloured runs, a
hyperlink, notes with two paragraphs.
Slide 3 (Blank layout): rectangle, ellipse, right arrow, rounded rectangle, a straight
connector with an arrowhead, a picture, a group of two shapes, a table with a merged header,
a slide background colour and a fade transition.
Slide 4: hidden, title only.
"""
import io
import os
import sys

from lxml import etree
from PIL import Image
from pptx import Presentation
from pptx.dml.color import RGBColor
from pptx.enum.shapes import MSO_CONNECTOR, MSO_SHAPE
from pptx.oxml.ns import qn
from pptx.util import Emu, Inches, Pt


def main(out):
    prs = Presentation()
    prs.slide_width = Inches(10)
    prs.slide_height = Inches(5.625)

    s1 = prs.slides.add_slide(prs.slide_layouts[0])
    s1.shapes.title.text = "Quarterly review"
    s1.placeholders[1].text = "Numbers & plans"
    s1.notes_slide.notes_text_frame.text = "Welcome the team."

    s2 = prs.slides.add_slide(prs.slide_layouts[1])
    s2.shapes.title.text = "Agenda"
    body = s2.placeholders[1].text_frame
    body.text = "Results"
    p = body.add_paragraph()
    p.text = "Revenue up"
    p.level = 1
    p = body.add_paragraph()
    run = p.add_run()
    run.text = "Risks "
    run.font.bold = True
    run.font.italic = True
    run.font.color.rgb = RGBColor(0xC0, 0x00, 0x00)
    run.font.size = Pt(28)
    link = p.add_run()
    link.text = "see site"
    link.hyperlink.address = "https://example.com/risks"
    s2.notes_slide.notes_text_frame.text = "First point.\nSecond point."

    s3 = prs.slides.add_slide(prs.slide_layouts[6])
    s3.background.fill.solid()
    s3.background.fill.fore_color.rgb = RGBColor(0xF2, 0xF2, 0xE6)
    rect = s3.shapes.add_shape(MSO_SHAPE.RECTANGLE, Inches(0.5), Inches(0.5), Inches(2), Inches(1))
    rect.fill.solid()
    rect.fill.fore_color.rgb = RGBColor(0x1F, 0x77, 0xB4)
    rect.text_frame.text = "Box"
    ell = s3.shapes.add_shape(MSO_SHAPE.OVAL, Inches(3), Inches(0.5), Inches(1.5), Inches(1))
    ell.fill.solid()
    ell.fill.fore_color.rgb = RGBColor(0x2C, 0xA0, 0x2C)
    arrow = s3.shapes.add_shape(MSO_SHAPE.RIGHT_ARROW, Inches(5), Inches(0.5), Inches(1.5), Inches(1))
    arrow.fill.solid()
    arrow.fill.fore_color.rgb = RGBColor(0xFF, 0x7F, 0x0E)
    rr = s3.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(7), Inches(0.5), Inches(2), Inches(1))
    rr.rotation = 15
    conn = s3.shapes.add_connector(MSO_CONNECTOR.STRAIGHT, Inches(0.5), Inches(2), Inches(3), Inches(2.5))
    conn.line.width = Pt(3)
    ln = conn.line._get_or_add_ln()
    tail = etree.SubElement(ln, qn("a:tailEnd"))
    tail.set("type", "triangle")

    buf = io.BytesIO()
    Image.new("RGB", (60, 40), (180, 40, 40)).save(buf, "PNG")
    buf.seek(0)
    s3.shapes.add_picture(buf, Inches(4), Inches(2), Inches(1.5), Inches(1))

    grp = s3.shapes.add_group_shape()
    g1 = grp.shapes.add_shape(MSO_SHAPE.RECTANGLE, Inches(6), Inches(2), Inches(1), Inches(0.6))
    g2 = grp.shapes.add_shape(MSO_SHAPE.OVAL, Inches(7.2), Inches(2), Inches(1), Inches(0.6))
    g1.text_frame.text = "in group"

    tbl = s3.shapes.add_table(3, 3, Inches(0.5), Inches(3.3), Inches(6), Inches(1.5)).table
    tbl.cell(0, 0).text = "Header"
    tbl.cell(0, 0).merge(tbl.cell(0, 1))
    tbl.cell(0, 2).text = "Total"
    for r in (1, 2):
        for c in range(3):
            tbl.cell(r, c).text = f"r{r}c{c}"

    trans = etree.fromstring(
        '<p:transition xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" spd="med"><p:fade/></p:transition>'
    )
    s3._element.insert(list(s3._element).index(s3._element.find(qn("p:clrMapOvr"))) + 1, trans)

    s4 = prs.slides.add_slide(prs.slide_layouts[5])
    s4.shapes.title.text = "Backup"
    s4._element.set("show", "0")

    prs.save(os.path.join(out, "rich.pptx"))


if __name__ == "__main__":
    main(sys.argv[1])
