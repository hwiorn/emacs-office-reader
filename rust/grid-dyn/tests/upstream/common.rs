//! Shared harness for the ported gridcraft engine tests (`tests/upstream_*.rs`).
//!
//! gridcraft's own tests drive an engine `Session` and read cells back as engine `Value`s.
//! The ports here drive the adapter's `GridDoc` instead, through the same command ids, so a
//! ported scenario exercises the code Emacs calls; they read the result back from the engine
//! session behind it.

#![allow(dead_code)]

use gridcraft_engine::core::{CellRef, Value};
use office_reader_grid_dyn::doc::GridDoc;
use serde_json::Value as Json;
use std::ops::Deref;

/// Stand-in for the engine `Session` the upstream tests construct: a new workbook in a `GridDoc`.
/// Commands go through the adapter; reads (`doc()`, `active()`, ...) reach the engine session
/// behind it, read-only.
pub struct Session {
    pub doc: GridDoc,
}

impl Session {
    pub fn new() -> Session {
        Session { doc: GridDoc::new_workbook() }
    }

    /// The upstream tests call `new_workbook` on a fresh session; the adapter starts with one.
    pub fn new_workbook(&mut self) {}

    pub fn execute(&mut self, id: &str, params: Json) -> Result<Json, String> {
        self.doc.execute(id, params)
    }
}

impl Deref for Session {
    type Target = gridcraft_engine::Session;
    fn deref(&self) -> &Self::Target {
        self.doc.session()
    }
}

impl Default for Session {
    fn default() -> Session {
        Session::new()
    }
}

/// A new session with an empty workbook.
pub fn s() -> Session {
    Session::new()
}

/// The value of cell `a` on the active sheet.
pub fn v(s: &Session, a: &str) -> Value {
    let doc = s.doc().unwrap();
    let (sheet, cell) = match a.rsplit_once('!') {
        Some((name, cell)) => (doc.wb.sheet_index(name.trim_matches('\'')).unwrap(), cell),
        None => (doc.wb.active_sheet(), a),
    };
    doc.wb.sheet(sheet).unwrap().value(CellRef::parse(cell).unwrap())
}

pub fn c(a: &str) -> CellRef {
    CellRef::parse(a).unwrap_or_else(|| panic!("bad cell reference {a:?}"))
}

/// calc test harness (`T`): set an input in A1 notation on the first sheet, read values back.
pub struct T {
    pub s: Session,
}

impl T {
    pub fn new() -> T {
        T { s: Session::new() }
    }

    pub fn set(&mut self, at: &str, input: &str) {
        self.s
            .execute("cell.set", serde_json::json!({"cell": at, "input": input}))
            .unwrap_or_else(|e| panic!("cell.set {at} {input:?}: {e}"));
    }

    pub fn get(&self, at: &str) -> Value {
        v(&self.s, at)
    }

    pub fn num(&self, at: &str) -> f64 {
        self.get(at).as_f64().unwrap_or_else(|| panic!("{at} = {:?}", self.get(at)))
    }
}

impl T {
    /// A workbook with iterative calculation switched on.
    pub fn iterative(max_iterations: u32, max_change: f64) -> T {
        let mut t = T::new();
        t.s.execute(
            "formulas.calculationOptions",
            serde_json::json!({"iterative": true, "maxIterations": max_iterations, "maxChange": max_change}),
        )
        .expect("calculation options");
        t
    }

    /// Stores an exact double, bypassing input parsing.
    pub fn put(&mut self, at: &str, x: f64) {
        self.s
            .execute("range.setValues", serde_json::json!({"range": at, "parse": false, "values": [[x]]}))
            .unwrap_or_else(|e| panic!("range.setValues {at} {x}: {e}"));
    }

    /// Defines workbook name `name` as `body`.
    pub fn name(&mut self, name: &str, body: &str) {
        self.s
            .execute("formulas.defineName", serde_json::json!({"name": name, "refersTo": format!("={body}")}))
            .unwrap_or_else(|e| panic!("formulas.defineName {name} {body:?}: {e}"));
    }
}

impl Default for T {
    fn default() -> T {
        T::new()
    }
}
