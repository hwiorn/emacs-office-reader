"""Regenerate test/fixtures/grid/multisheet.xlsx:
uv run --with openpyxl python test/fixtures/grid/mkmulti.py test/fixtures/grid

Three sheets (Data, Second, Third); Data holds a 40-row table with a
SUM formula, Second a small table, Third a note, so position tests can
move to a non-initial sheet and cell.
"""
import os
import sys

from openpyxl import Workbook


def main(out):
    wb = Workbook()
    ws = wb.active
    ws.title = "Data"
    ws["A1"], ws["B1"], ws["C1"], ws["D1"] = "Item", "Qty", "Price", "Total"
    for r in range(2, 41):
        ws[f"A{r}"] = f"item{r}"
        ws[f"B{r}"] = r
        ws[f"C{r}"] = 2
        ws[f"D{r}"] = f"=B{r}*C{r}"
    ws["F1"] = "=SUM(D2:D40)"
    s2 = wb.create_sheet("Second")
    s2["A1"], s2["B1"] = "name", "score"
    for r in range(2, 12):
        s2[f"A{r}"] = f"n{r}"
        s2[f"B{r}"] = r * 10
    s3 = wb.create_sheet("Third")
    s3["A1"] = "last sheet"
    wb.save(os.path.join(out, "multisheet.xlsx"))


if __name__ == "__main__":
    main(sys.argv[1])
