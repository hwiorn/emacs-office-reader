//! CSV edge cases, ported by hand from gridcraft's `crates/xlsx/src/tests/csv_tests.rs`
//! (rev 2acbe102, MIT OR Apache-2.0).  Upstream calls its CSV reader and writer on byte
//! strings; these write the same bytes to a file, open it through `GridDoc::open` and read the
//! cells back as the grid shows them.

use std::path::PathBuf;

use office_reader_grid_dyn::doc::{GridDoc, SaveFormat};
use serde_json::json;

fn scratch(name: &str) -> String {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("grid-upstream-csv");
    std::fs::create_dir_all(&dir).expect("scratch dir");
    dir.join(name).to_string_lossy().into_owned()
}

fn open_bytes(name: &str, bytes: &[u8]) -> GridDoc {
    let path = scratch(name);
    std::fs::write(&path, bytes).expect("write csv");
    GridDoc::open(&path).unwrap_or_else(|e| panic!("open {name}: {e}"))
}

fn open(name: &str, text: &str) -> GridDoc {
    open_bytes(name, text.as_bytes())
}

/// The value and type `cell.get` reports for `at`.
fn cell(doc: &mut GridDoc, at: &str) -> (String, serde_json::Value) {
    let c = doc.cell_get(0, at).expect("cell.get");
    (c["type"].as_str().unwrap_or_default().to_string(), c["value"].clone())
}

fn text(doc: &mut GridDoc, at: &str) -> String {
    let (kind, value) = cell(doc, at);
    assert_eq!(kind, "text", "{at} should hold text, holds {value}");
    value.as_str().unwrap_or_default().to_string()
}

fn number(doc: &mut GridDoc, at: &str) -> f64 {
    let (kind, value) = cell(doc, at);
    assert_eq!(kind, "number", "{at} should hold a number, holds {value}");
    value.as_f64().unwrap_or(f64::NAN)
}

fn is_empty(doc: &mut GridDoc, at: &str) -> bool {
    cell(doc, at).0 == "empty"
}

/// Excel serial number of a 1900-system date (valid from 1900-03-01).
fn serial(y: i64, m: i64, d: i64) -> f64 {
    let (y, m) = if m <= 2 { (y - 1, m + 9) } else { (y, m - 3) };
    let era_day = 365 * y + y / 4 - y / 100 + y / 400 + (153 * m + 2) / 5 + d - 1;
    (era_day - 693_900) as f64 + 1.0
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::quoting_and_newlines
#[test]
fn quoting_and_newlines() {
    let mut doc = open("quoting.csv", "a,\"b,c\",\"say \"\"hi\"\"\"\r\n\"multi\nline\",,3\n\nlast");
    assert_eq!(text(&mut doc, "A1"), "a");
    assert_eq!(text(&mut doc, "B1"), "b,c");
    assert_eq!(text(&mut doc, "C1"), "say \"hi\"");
    assert_eq!(text(&mut doc, "A2"), "multi\nline");
    assert!(is_empty(&mut doc, "B2"));
    assert_eq!(number(&mut doc, "C2"), 3.0);
    assert!(is_empty(&mut doc, "A3"));
    assert_eq!(text(&mut doc, "A4"), "last");
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::day_first_columns_read_ambiguous_dates_day_first
#[test]
fn day_first_columns_read_ambiguous_dates_day_first() {
    let src = "CustomerID,Name,City,SignupDate,RenewalDate,CardNumber,Balance\n\
        00123,Zoë Ångström,Malmö,03/04/2026,25/12/2026,4111111111111111,1234.50\n\
        00456,José Núñez,São Paulo,12/01/2026,01/02/2027,5500005555555559,99.90\n\
        00789,Françoise Lefèvre,Besançon,31/05/2026,30/11/2026,4012888888881881,0.00\n\
        01000,Jürgen Weiß,Köln,07/08/2026,13/09/2026,3530111333300000,-15.25\n";
    let mut doc = open("dayfirst.csv", src);
    for (at, (y, m, d)) in [
        ("D2", (2026, 4, 3)),
        ("D3", (2026, 1, 12)),
        ("D4", (2026, 5, 31)),
        ("D5", (2026, 8, 7)),
        ("E2", (2026, 12, 25)),
        ("E3", (2027, 2, 1)),
        ("E4", (2026, 11, 30)),
        ("E5", (2026, 9, 13)),
    ] {
        assert_eq!(number(&mut doc, at), serial(y, m, d), "{at}");
    }
    assert_eq!(number(&mut doc, "G2"), 1234.5);
    assert_eq!(number(&mut doc, "G5"), -15.25);
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::month_first_columns_keep_month_first_without_a_warning
#[test]
fn month_first_columns_keep_month_first() {
    let mut doc = open("monthfirst.csv", "When\n12/31/2026\n01/02/2027\n");
    assert_eq!(number(&mut doc, "A2"), serial(2026, 12, 31));
    assert_eq!(number(&mut doc, "A3"), serial(2027, 1, 2));
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::an_all_ambiguous_date_column_keeps_month_first_and_warns
#[test]
fn an_all_ambiguous_date_column_keeps_month_first() {
    let mut doc = open("ambiguous.csv", "When\n03/04/2026\n12/01/2026\n");
    assert_eq!(number(&mut doc, "A2"), serial(2026, 3, 4));
    assert_eq!(number(&mut doc, "A3"), serial(2026, 12, 1));
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::a_column_with_both_orders_keeps_its_dates_as_text_and_warns
#[test]
fn a_column_with_both_orders_keeps_its_dates_as_text() {
    let mut doc = open("bothorders.csv", "When\n31/05/2026\n12/31/2026\n");
    assert_eq!(text(&mut doc, "A2"), "31/05/2026");
    assert_eq!(text(&mut doc, "A3"), "12/31/2026");
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::iso_dates_are_not_reordered_by_their_column
#[test]
fn iso_dates_are_not_reordered_by_their_column() {
    let mut doc = open("iso.csv", "When\n31/05/2026\n2026-03-04\n");
    assert_eq!(number(&mut doc, "A2"), serial(2026, 5, 31));
    assert_eq!(number(&mut doc, "A3"), serial(2026, 3, 4));
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::values_and_formats
#[test]
fn values_and_formats() {
    let mut doc = open("values.csv", "1,2.5,\"1,234\",50%,TRUE,#N/A,2026-03-04,$5.00,'007,text");
    assert_eq!(number(&mut doc, "A1"), 1.0);
    assert_eq!(number(&mut doc, "B1"), 2.5);
    assert_eq!(number(&mut doc, "C1"), 1234.0);
    assert_eq!(number(&mut doc, "D1"), 0.5);
    assert_eq!(cell(&mut doc, "E1"), ("boolean".into(), json!(true)));
    assert_eq!(cell(&mut doc, "F1").0, "error");
    assert_eq!(number(&mut doc, "G1"), serial(2026, 3, 4));
    assert_eq!(text(&mut doc, "I1"), "007");
    let date = doc.cell_get(0, "G1").unwrap();
    assert_ne!(date["text"].as_str(), Some("46085"), "a date shows as a date, not its serial");
    let pct = doc.cell_get(0, "D1").unwrap();
    assert_eq!(pct["text"], "50%");
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::encodings
#[test]
fn encodings() {
    let mut utf8 = vec![0xEF, 0xBB, 0xBF];
    utf8.extend_from_slice("é,x".as_bytes());
    let mut doc = open_bytes("bom8.csv", &utf8);
    assert_eq!(text(&mut doc, "A1"), "é");
    assert_eq!(text(&mut doc, "B1"), "x");

    let mut le = vec![0xFF, 0xFE];
    for u in "ü;1".encode_utf16() {
        le.extend_from_slice(&u.to_le_bytes());
    }
    let mut doc = open_bytes("utf16le.csv", &le);
    assert_eq!(text(&mut doc, "A1"), "ü");
    assert_eq!(number(&mut doc, "B1"), 1.0);

    let mut be = vec![0xFE, 0xFF];
    for u in "ß".encode_utf16() {
        be.extend_from_slice(&u.to_be_bytes());
    }
    let mut doc = open_bytes("utf16be.csv", &be);
    assert_eq!(text(&mut doc, "A1"), "ß");

    let mut doc = open_bytes("cp1252.csv", &[0x80, b'a', 0xE9]);
    assert_eq!(text(&mut doc, "A1"), "€aé");
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::arabic_csv_in_windows_1256_reads_as_arabic
#[test]
fn arabic_csv_in_windows_1256_reads_as_arabic() {
    let bytes = [
        0xC7, 0xE1, 0xC7, 0xD3, 0xE3, b',', 0xC7, 0xE1, 0xDE, 0xED, 0xE3, 0xC9, b'\n', 0xE3, 0xD1, 0xCD, 0xC8, 0xC7, b' ', b'1', b'2', b'3', 0xA1,
        b' ', b'4', b'2', 0xBF, b',', 0xC8, 0xED, 0xC7, 0xE4, 0xC7, 0xCA, b' ', b'7', b'\n',
    ];
    let mut doc = open_bytes("arabic1256.csv", &bytes);
    assert_eq!(text(&mut doc, "A1"), "الاسم");
    assert_eq!(text(&mut doc, "B1"), "القيمة");
    assert_eq!(text(&mut doc, "A2"), "مرحبا 123، 42؟");
    assert_eq!(text(&mut doc, "B2"), "بيانات 7");
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::western_1252_text_stays_latin
#[test]
fn western_1252_text_stays_latin() {
    let cases: [(&[u8], &str); 3] = [
        (
            &[b'C', b'r', 0xE8, b'm', b'e', b' ', b'b', b'r', 0xFB, b'l', 0xE9, b'e', b',', b' ', 0xE0, b' ', b'c', 0xF4, b't', 0xE9, b',', b' ', 0xE9, b't', 0xE9],
            "Crème brûlée",
        ),
        (
            &[b'G', b'r', 0xF6, 0xDF, b'e', b',', b' ', 0xDC, b'b', b'e', b'r', b'm', b'a', 0xDF, b',', b' ', b'F', b'u', 0xDF, b'g', 0xE4, b'n', b'g', b'e', b'r'],
            "Größe",
        ),
        (&[b'K', 0xE4, b's', b'e', b',', b'B', 0xE4, b'c', b'k', b'e', b'r'], "Käse"),
    ];
    for (i, (bytes, first)) in cases.into_iter().enumerate() {
        let mut doc = open_bytes(&format!("latin{i}.csv"), bytes);
        assert_eq!(text(&mut doc, "A1"), first);
    }
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::hebrew_1255_bytes_are_not_read_as_arabic
#[test]
fn hebrew_1255_bytes_are_not_read_as_arabic() {
    let plain = [0xF9, 0xEC, 0xE5, 0xED, b',', 0xF2, 0xE5, 0xEC, 0xED];
    let mut doc = open_bytes("hebrew1255.csv", &plain);
    let first = text(&mut doc, "A1");
    assert!(!first.chars().any(|c| ('\u{0600}'..='\u{06FF}').contains(&c)), "{first:?}");
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::delimiter_sniffing
#[test]
fn delimiter_sniffing_picks_semicolon_and_tab() {
    let mut semi = open("semi.csv", "x;y\n1,5;2");
    assert_eq!(number(&mut semi, "B2"), 2.0);
    assert_eq!(text(&mut semi, "B1"), "y");
    let mut tab = open("tabbed.csv", "a\tb\n1\t2\n");
    assert_eq!(number(&mut tab, "B2"), 2.0);
}

#[test]
fn a_delimiter_inside_quotes_is_text() {
    let mut doc = open("quoted-delim.csv", "a,b\n\"x;y;z\",2\n");
    assert_eq!(text(&mut doc, "A2"), "x;y;z");
    assert_eq!(number(&mut doc, "B2"), 2.0);
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::delimiter_sniffing
#[test]
fn a_delimiter_missing_from_some_lines_is_text_not_a_separator() {
    let mut doc = open("single-col.csv", "alpha;beta\r\ngamma\r\n");
    assert_eq!(text(&mut doc, "A1"), "alpha;beta");
    assert_eq!(text(&mut doc, "A2"), "gamma");
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::a_tie_between_tab_and_comma_reads_as_tab_separated
#[test]
fn a_tie_between_tab_and_comma_reads_as_tab_separated() {
    let mut doc = open("tie.csv", "name\tnote,extra\n1\tx,y\n2\tz,w\n");
    assert_eq!(text(&mut doc, "B1"), "note,extra");
    assert_eq!(number(&mut doc, "A2"), 1.0);
    assert_eq!(text(&mut doc, "B3"), "z,w");
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::a_first_record_wider_than_the_sniff_sample_keeps_its_delimiter
#[test]
fn a_first_record_wider_than_the_sniff_sample_keeps_its_delimiter() {
    let header: Vec<String> = (0..12_000).map(|i| format!("col{i:05}")).collect();
    let text_in = format!("{}\n1;2;3\n", header.join(";"));
    assert!(text_in.len() > 96 << 10);
    let mut doc = open("wide-header.csv", &text_in);
    assert_eq!(number(&mut doc, "B2"), 2.0);
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::a_multi_byte_first_field_longer_than_64_kib_keeps_its_delimiter
#[test]
fn a_multi_byte_first_field_longer_than_64_kib_keeps_its_delimiter() {
    let first = "\u{4e00}".repeat(23_000);
    let mut doc = open("multibyte.csv", &format!("{first};title\n1;2\n3;4\n"));
    assert_eq!(text(&mut doc, "A1"), first);
    assert_eq!(text(&mut doc, "B1"), "title");
    assert_eq!(number(&mut doc, "A3"), 3.0);
    assert_eq!(number(&mut doc, "B3"), 4.0);
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::a_sparse_semicolon_export_reopens_with_its_cells
#[test]
fn a_sparse_semicolon_export_reopens_with_its_cells() {
    let mut doc = GridDoc::new_workbook();
    doc.execute("cell.set", json!({"cell": "B40001", "input": "7"})).unwrap();
    let out = scratch("sparse-out.csv");
    doc.save(&out, Some(SaveFormat::Csv)).unwrap();
    assert!(std::fs::read_to_string(&out).unwrap().starts_with(",\r\n"), "empty cells are bare separators");
    let bytes = std::fs::read(&out).unwrap();
    assert!(bytes.len() > 64 << 10);
    let mut back = GridDoc::open(&out).unwrap();
    assert_eq!(number(&mut back, "B40001"), 7.0);
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::writing
#[test]
fn writing_quotes_commas_quotes_and_newlines() {
    let mut doc = GridDoc::new_workbook();
    for (at, input) in [("B2", "a,b"), ("C2", "q\"t"), ("B3", "0.1"), ("C3", "FALSE"), ("D4", "x\ny"), ("B4", "=1/0")] {
        doc.execute("cell.set", json!({"cell": at, "input": input})).unwrap();
    }
    let out = scratch("writing.csv");
    doc.save(&out, Some(SaveFormat::Csv)).unwrap();
    let written = std::fs::read_to_string(&out).unwrap();
    assert_eq!(written, ",,,\r\n,\"a,b\",\"q\"\"t\",\r\n,0.1,FALSE,\r\n,#DIV/0!,,\"x\ny\"\r\n");
    let mut back = GridDoc::open(&out).unwrap();
    assert_eq!(text(&mut back, "B2"), "a,b");
    assert_eq!(text(&mut back, "D4"), "x\ny");
}

#[test]
fn writing_an_empty_sheet_gives_an_empty_file() {
    let mut doc = GridDoc::new_workbook();
    let out = scratch("empty-out.csv");
    doc.save(&out, Some(SaveFormat::Csv)).unwrap();
    assert!(std::fs::read(&out).unwrap().is_empty());
}

// upstream: crates/xlsx/src/tests/csv_tests.rs::hostile_csv
#[test]
fn hostile_csv_opens_without_panicking() {
    open_bytes("ff.csv", &[0xFF; 1000]);
    let mut doc = open("unterminated.csv", "\"unterminated,quote\n1,2");
    assert!(!is_empty(&mut doc, "A1"));
    let wide = ",".repeat(20_000);
    let doc = open("too-wide.csv", &format!("{wide}x"));
    assert!(doc.dims(0).unwrap().is_none_or(|d| d[3] < 16_384), "fields past column XFD are dropped");
}
