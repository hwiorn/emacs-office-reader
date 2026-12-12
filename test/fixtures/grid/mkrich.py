"""Regenerate test/fixtures/grid/rich.xlsx, the workbook the ODS writer tests save:
uv run --with openpyxl --with pillow python test/fixtures/grid/mkrich.py test/fixtures/grid

Sheet "Summary": typed values (date, time, percentage, currency, boolean, text with a line
break), formulas (same sheet, other sheet, a defined name), styles, a merge, a comment, a
hyperlink, hidden row and column, widths and heights, frozen panes, an image and a chart.
Sheet "Q&A Data" (a name needing quotes): a table and an AutoFilter. Sheet "Hidden": hidden.
"""
import datetime
import io
import os
import sys

from openpyxl import Workbook
from openpyxl.chart import BarChart, Reference
from openpyxl.comments import Comment
from openpyxl.drawing.image import Image
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.workbook.defined_name import DefinedName
from openpyxl.worksheet.table import Table
from PIL import Image as PILImage


def main(out):
    wb = Workbook()
    ws = wb.active
    ws.title = "Summary"
    other = wb.create_sheet("Q&A Data")
    hidden = wb.create_sheet("Hidden")
    hidden.sheet_state = "hidden"

    ws["A1"] = "Title"
    ws["A1"].font = Font(name="Arial", size=14, bold=True, italic=True, underline="single", color="FFC00000")
    ws["A1"].fill = PatternFill("solid", fgColor="FFFFFF99")
    ws["A1"].alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
    ws["A1"].border = Border(left=Side(style="thin"), right=Side(style="thick", color="FF0000FF"),
                             top=Side(style="dashed"), bottom=Side(style="double"))
    ws["A2"] = datetime.date(2024, 3, 15)
    ws["A2"].number_format = "yyyy-mm-dd"
    ws["B2"] = datetime.datetime(2024, 3, 15, 13, 45, 30)
    ws["B2"].number_format = "yyyy-mm-dd hh:mm:ss"
    ws["C2"] = datetime.time(8, 5, 0)
    ws["C2"].number_format = "hh:mm:ss"
    ws["A3"] = 0.256
    ws["A3"].number_format = "0.0%"
    ws["B3"] = 1234.5
    ws["B3"].number_format = '"$"#,##0.00'
    ws["C3"] = True
    ws["A4"] = "line one\nline two  spaced"
    ws["A4"].alignment = Alignment(wrap_text=True)
    ws["B4"] = 42
    ws["C4"] = 7
    ws["A5"] = "=B4*C4"
    ws["B5"] = "=SUM(B4:C4)"
    ws["C5"] = "='Q&A Data'!B2+TaxRate"
    ws["A6"] = '=IF(B4>C4,"big","small")'
    ws["B6"] = "=1/0"
    ws["A7"] = "merged cells"
    ws.merge_cells("A7:C8")
    ws["D1"] = "link"
    ws["D1"].hyperlink = "https://example.com/page"
    ws["D2"] = "note"
    ws["D2"].comment = Comment("check this value", "Reviewer")
    ws.row_dimensions[9].hidden = True
    ws["A9"] = "hidden row"
    ws.column_dimensions["E"].hidden = True
    ws["E1"] = "hidden col"
    ws.column_dimensions["A"].width = 24
    ws.row_dimensions[1].height = 32
    ws.freeze_panes = "B2"
    wb.defined_names["TaxRate"] = DefinedName("TaxRate", attr_text="0.07")
    wb.defined_names["Totals"] = DefinedName("Totals", attr_text="Summary!$B$4:$C$4")

    buf = io.BytesIO()
    PILImage.new("RGB", (40, 20), (200, 30, 30)).save(buf, "PNG")
    buf.seek(0)
    img = Image(buf)
    img.width, img.height = 80, 40
    ws.add_image(img, "G2")

    other.append(["Name", "Score", "Grade"])
    for i, (n, s, g) in enumerate([("ann", 90, "A"), ("bob", 72, "C"), ("cy", 85, "B")], start=2):
        other.append([n, s, g])
    tab = Table(displayName="Scores", ref="A1:C4")
    other.add_table(tab)
    ch = BarChart()
    ch.title = "Scores"
    ch.add_data(Reference(other, min_col=2, min_row=1, max_row=4), titles_from_data=True)
    ch.set_categories(Reference(other, min_col=1, min_row=2, max_row=4))
    other.add_chart(ch, "E2")
    other["B6"] = "=SUM(Scores[Score])"

    hidden["A1"] = "secret"
    wb.save(os.path.join(out, "rich.xlsx"))


if __name__ == "__main__":
    main(sys.argv[1])
