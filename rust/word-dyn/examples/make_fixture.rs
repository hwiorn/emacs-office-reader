//! Writes `test/fixtures/word/sample.docx` with the wordcraft engine: the report sample's
//! headings, a Korean paragraph, a 2×2 table, filler that runs onto later pages, and a final
//! section in two columns.
//!
//! cargo run --release --manifest-path rust/word-dyn/Cargo.toml --example make_fixture -- test/fixtures/word/sample.docx

use serde_json::{Value, json};
use wordcraft_engine::{Session, sample};

fn run(s: &mut Session, id: &str, params: Value) -> Result<(), String> {
    s.run(id, &params).map(drop).map_err(|e| format!("{id}: {e}"))
}

fn main() -> Result<(), String> {
    let out = std::env::args().nth(1).ok_or("usage: make_fixture OUT.docx")?;
    let mut s = Session::new(sample::report());
    run(&mut s, "caret.docEnd", json!({}))?;
    run(&mut s, "text.newParagraph", json!({}))?;
    run(&mut s, "text.insert", json!({"text": "한국어 문단입니다. 표와 단 나누기를 시험합니다."}))?;
    run(&mut s, "text.newParagraph", json!({}))?;
    run(&mut s, "insert.table", json!({"rows": 2, "cols": 2}))?;
    for (i, cell) in ["A1 cell", "B1 cell", "A2 cell", "B2 cell"].iter().enumerate() {
        if i > 0 {
            run(&mut s, "text.tab", json!({}))?;
        }
        run(&mut s, "text.insert", json!({"text": cell}))?;
    }
    run(&mut s, "caret.docEnd", json!({}))?;
    let filler = (0..70).map(|i| format!("Filler paragraph {i} with enough words to wrap across the line at least once in the body text area.")).collect::<Vec<_>>().join("\n");
    run(&mut s, "text.insert", json!({"text": filler, "paragraphs": true}))?;
    run(&mut s, "layout.break", json!({"kind": "nextPage"}))?;
    run(&mut s, "layout.columns", json!({"count": 2}))?;
    let columns = (0..60).map(|i| format!("Column text {i} flows down the first column and on into the second.")).collect::<Vec<_>>().join("\n");
    run(&mut s, "text.insert", json!({"text": columns, "paragraphs": true}))?;
    run(&mut s, "file.saveAs", json!({"path": out}))?;
    let pages = s.layout().pages.len();
    println!("{out}: {pages} pages");
    Ok(())
}
