//! Formula conformance through the adapter's formula path: each case is a formula gridcraft's
//! function tests check (`crates/functions/src`, rev 2acbe102, MIT OR Apache-2.0), typed into a
//! fresh workbook with `cell.set` and read back with `cell.get`.
//! `test/fixtures/grid/upstream-formulas.json` comes from tools/extract-formula-cases.py.

use std::path::PathBuf;

use office_reader_grid_dyn::doc::GridDoc;
use serde_json::{Value as Json, json};

fn cases() -> Json {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/grid/upstream-formulas.json");
    let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{path:?}: {e}"));
    serde_json::from_str(&text).expect("formula cases json")
}

/// What `case` expects against what the cell holds: `None` when they agree.
fn mismatch(case: &Json, cell: &Json) -> Option<String> {
    let want = &case["expect"];
    let kind = cell["type"].as_str().unwrap_or_default();
    let got = &cell["value"];
    let ok = if case["error"] == json!(true) {
        kind == "error" && got["error"] == *want
    } else if case["bool"] == json!(true) {
        kind == "boolean" && got == want
    } else if let Some(x) = want.as_f64() {
        let tol = case["tol"].as_f64().unwrap_or(1e-9);
        kind == "number" && got.as_f64().is_some_and(|g| (g - x).abs() <= tol * x.abs().max(1.0))
    } else {
        kind == "text" && got == want
    };
    (!ok).then(|| format!("expected {want}, got {kind} {got}"))
}

#[test]
fn every_extracted_function_case_shows_the_value_gridcraft_expects() {
    let data = cases();
    let cases = data["cases"].as_array().expect("cases");
    assert!(cases.len() > 500, "{} cases", cases.len());
    let mut failures = Vec::new();
    for case in cases {
        let formula = case["formula"].as_str().expect("formula");
        let mut doc = GridDoc::new_workbook();
        let outcome = match doc.execute("cell.set", json!({"cell": "A1", "input": formula})) {
            Ok(_) => doc.cell_get(0, "A1").ok().and_then(|cell| mismatch(case, &cell)),
            Err(e) => Some(format!("refused on entry: {e}")),
        };
        if let Some(why) = outcome {
            failures.push(format!("{formula}  ({}) {why}", case["source"].as_str().unwrap_or_default()));
        }
    }
    assert!(failures.is_empty(), "{} of {} cases differ:\n{}", failures.len(), cases.len(), failures.join("\n"));
}
