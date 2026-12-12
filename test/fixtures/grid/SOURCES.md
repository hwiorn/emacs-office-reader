# Grid fixtures

| file | origin | licence |
|---|---|---|
| `ext.xlsx`, `big.xlsx`, `simple.csv` | written by `mkfix.py` (openpyxl) for this project | GPL-3.0-or-later |
| `multisheet.xlsx` | written by `mkmulti.py` (openpyxl) for this project | GPL-3.0-or-later |
| `upstream-formulas.json` | formula conformance cases extracted from gridcraft's function tests (`crates/functions/src/**`, rev `2acbe102`) by `tools/extract-formula-cases.py`; each case names its upstream file and line | MIT OR Apache-2.0 (gridcraft), data only |

gridcraft keeps no binary spreadsheet fixtures: its tests build workbooks in code.  The ported
tests do the same.  `rust/grid-dyn/tests/upstream_formats.rs` writes its XLSX and ODS packages to
a scratch directory at run time, and `rust/grid-dyn/tests/upstream_csv.rs` its CSV files, so no
other file here comes from upstream.
