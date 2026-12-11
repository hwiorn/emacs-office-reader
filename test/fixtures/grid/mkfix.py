"""Regenerate the grid fixtures:
uv run --with openpyxl python test/fixtures/grid/mkfix.py test/fixtures/grid

ext.xlsx   small sheet: bold/colour/fill/border/number format, formulas without cached
           values (openpyxl writes none), a merge, frozen panes and a column chart.
big.xlsx   200 x 20 sheet of numbers, text, formulas and styles for viewport timing.
simple.csv three-row CSV for the CSV round trip.
"""
import os
import sys

from openpyxl import Workbook
from openpyxl.chart import BarChart, Reference
from openpyxl.styles import Border, Font, PatternFill, Side


def ext(path):
    wb = Workbook()
    ws = wb.active
    ws.title = "Data"
    ws["A1"] = "Item"
    ws["B1"] = "Qty"
    ws["C1"] = "Price"
    ws["D1"] = "Total"
    for i, (n, q, p) in enumerate([("apple", 3, 1.5), ("pear", 5, 2.25), ("fig", 7, 0.8)], start=2):
        ws[f"A{i}"] = n
        ws[f"B{i}"] = q
        ws[f"C{i}"] = p
        ws[f"D{i}"] = f"=B{i}*C{i}"
    ws["D5"] = "=SUM(D2:D4)"
    ws["A1"].font = Font(bold=True, color="FFFF0000")
    ws["B1"].fill = PatternFill("solid", fgColor="FFFFFF00")
    ws["C1"].border = Border(bottom=Side(style="thick", color="FF0000FF"))
    ws["C2"].number_format = "0.00"
    ws.column_dimensions["A"].width = 20
    ws.row_dimensions[1].height = 30
    ws.merge_cells("A7:C7")
    ws["A7"] = "merged"
    ws.freeze_panes = "B2"
    ch = BarChart()
    ch.add_data(Reference(ws, min_col=2, min_row=1, max_row=4), titles_from_data=True)
    ch.set_categories(Reference(ws, min_col=1, min_row=2, max_row=4))
    ws.add_chart(ch, "F2")
    wb.save(path)


def big(path):
    wb = Workbook()
    ws = wb.active
    ws.title = "Big"
    bold = Font(bold=True, italic=True, color="FF336699")
    fill = PatternFill("solid", fgColor="FFDDEEFF")
    thin = Border(left=Side(style="thin"), right=Side(style="thin"), top=Side(style="thin"), bottom=Side(style="thin"))
    for r in range(1, 201):
        for c in range(1, 21):
            cell = ws.cell(row=r, column=c)
            if c == 1:
                cell.value = f"row {r}"
                cell.font = bold
            elif c % 5 == 0:
                cell.value = f"=B{r}*{c}"
                cell.number_format = "#,##0.00"
            else:
                cell.value = r * 100 + c
            if r % 2 == 0:
                cell.fill = fill
            if c % 3 == 0:
                cell.border = thin
    ws.merge_cells("A202:D203")
    ws["A202"] = "footer"
    wb.save(path)


def csv(path):
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write("name,qty\napple,3\npear,5\n")


if __name__ == "__main__":
    out = sys.argv[1]
    ext(os.path.join(out, "ext.xlsx"))
    big(os.path.join(out, "big.xlsx"))
    csv(os.path.join(out, "simple.csv"))
