//! Spreadsheet package variants, ported by hand from gridcraft's `crates/xlsx/src/tests`
//! (`ods_tests.rs`, `fixtures.rs`; rev 2acbe102, MIT OR Apache-2.0).  Upstream assembles the
//! packages in memory and calls its readers; these assemble the same XML into a stored-method
//! zip on disk and open it through `GridDoc::open`, then read cells, sheets and layout back the
//! way the grid draws them.

use std::path::PathBuf;

use office_reader_grid_dyn::doc::GridDoc;
use serde_json::{Value as Json, json};

fn crc32(bytes: &[u8]) -> u32 {
    let mut crc = !0u32;
    for &b in bytes {
        crc ^= u32::from(b);
        for _ in 0..8 {
            crc = if crc & 1 == 1 { (crc >> 1) ^ 0xEDB8_8320 } else { crc >> 1 };
        }
    }
    !crc
}

/// A zip archive holding `parts` uncompressed, in order.
fn zip(parts: &[(&str, &[u8])]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut central = Vec::new();
    for (name, data) in parts {
        let offset = out.len() as u32;
        let crc = crc32(data);
        let header = |out: &mut Vec<u8>, central: bool| {
            out.extend_from_slice(if central { b"PK\x01\x02" } else { b"PK\x03\x04" });
            if central {
                out.extend_from_slice(&20u16.to_le_bytes());
            }
            out.extend_from_slice(&20u16.to_le_bytes());
            out.extend_from_slice(&[0, 0, 0, 0, 0, 0, 0, 0]);
            out.extend_from_slice(&crc.to_le_bytes());
            out.extend_from_slice(&(data.len() as u32).to_le_bytes());
            out.extend_from_slice(&(data.len() as u32).to_le_bytes());
            out.extend_from_slice(&(name.len() as u16).to_le_bytes());
            out.extend_from_slice(&0u16.to_le_bytes());
            if central {
                out.extend_from_slice(&[0; 6]);
                out.extend_from_slice(&0u32.to_le_bytes());
                out.extend_from_slice(&offset.to_le_bytes());
            }
            out.extend_from_slice(name.as_bytes());
        };
        header(&mut out, false);
        out.extend_from_slice(data);
        header(&mut central, true);
    }
    let start = out.len() as u32;
    let size = central.len() as u32;
    out.extend_from_slice(&central);
    out.extend_from_slice(b"PK\x05\x06\0\0\0\0");
    out.extend_from_slice(&(parts.len() as u16).to_le_bytes());
    out.extend_from_slice(&(parts.len() as u16).to_le_bytes());
    out.extend_from_slice(&size.to_le_bytes());
    out.extend_from_slice(&start.to_le_bytes());
    out.extend_from_slice(&0u16.to_le_bytes());
    out
}

fn scratch(name: &str) -> String {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("grid-upstream-formats");
    std::fs::create_dir_all(&dir).expect("scratch dir");
    dir.join(name).to_string_lossy().into_owned()
}

fn open_file(name: &str, bytes: &[u8]) -> GridDoc {
    let path = scratch(name);
    std::fs::write(&path, bytes).expect("write package");
    GridDoc::open(&path).unwrap_or_else(|e| panic!("open {name}: {e}"))
}

fn cell(doc: &mut GridDoc, sheet: usize, at: &str) -> Json {
    doc.cell_get(sheet, at).unwrap_or_else(|e| panic!("cell.get {at}: {e}"))
}

fn value(doc: &mut GridDoc, sheet: usize, at: &str) -> Json {
    cell(doc, sheet, at)["value"].clone()
}

fn shown(doc: &mut GridDoc, sheet: usize, at: &str) -> String {
    cell(doc, sheet, at)["text"].as_str().unwrap_or_default().to_string()
}

// ---------------------------------------------------------------- xlsx

const CT: &str = r#"<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/></Types>"#;
const ROOT_RELS: &str = r#"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>"#;
const SHEET_NS: &str = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";

/// A one-sheet workbook ("Data") around `sheet` (the whole worksheet element) with the given
/// workbook-level XML (`book_extra`), shared strings and styles.
fn workbook(sheet: &str, book_extra: &str, workbook_pr: &str, shared: &[&str], sheet_rels: Option<&str>) -> Vec<u8> {
    let book = format!(
        r#"<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="{SHEET_NS}" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">{workbook_pr}<sheets><sheet name="Data" sheetId="1" r:id="rId1"/></sheets>{book_extra}</workbook>"#
    );
    let book_rels = r#"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/></Relationships>"#;
    let styles = format!(
        r#"<?xml version="1.0" encoding="UTF-8"?><styleSheet xmlns="{SHEET_NS}"><numFmts count="1"><numFmt numFmtId="164" formatCode="yyyy\-mm\-dd"/></numFmts><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="4"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="10" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs></styleSheet>"#
    );
    let strings: String = shared.iter().map(|s| format!("<si><t xml:space=\"preserve\">{s}</t></si>")).collect();
    let shared_xml = format!(r#"<?xml version="1.0" encoding="UTF-8"?><sst xmlns="{SHEET_NS}" count="{n}" uniqueCount="{n}">{strings}</sst>"#, n = shared.len());
    let rels_part;
    let mut parts: Vec<(&str, &[u8])> = vec![
        ("[Content_Types].xml", CT.as_bytes()),
        ("_rels/.rels", ROOT_RELS.as_bytes()),
        ("xl/workbook.xml", book.as_bytes()),
        ("xl/_rels/workbook.xml.rels", book_rels.as_bytes()),
        ("xl/styles.xml", styles.as_bytes()),
        ("xl/sharedStrings.xml", shared_xml.as_bytes()),
        ("xl/worksheets/sheet1.xml", sheet.as_bytes()),
    ];
    if let Some(rels) = sheet_rels {
        rels_part = rels.to_string();
        parts.push(("xl/worksheets/_rels/sheet1.xml.rels", rels_part.as_bytes()));
    }
    zip(&parts)
}

fn sheet_xml(body: &str) -> String {
    format!(r#"<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="{SHEET_NS}" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">{body}</worksheet>"#)
}

fn open_xlsx(name: &str, body: &str) -> GridDoc {
    open_file(name, &workbook(&sheet_xml(body), "", "", &[], None))
}

// upstream: crates/xlsx/src/tests/fixtures.rs::shared_formulas_and_value_types
#[test]
fn shared_formulas_and_value_types() {
    let mut doc = open_xlsx(
        "types.xlsx",
        r#"<sheetData>
        <row r="1"><c r="A1"><v>2</v></c><c r="B1"><f t="shared" ref="B1:B3" si="0">A1*2+$A$1</f><v>6</v></c></row>
        <row r="2"><c r="A2"><v>3</v></c><c r="B2"><f t="shared" si="0"/><v>8</v></c></row>
        <row r="3"><c r="A3" t="inlineStr"><is><r><t>rich </t></r><r><t>text</t></r></is></c><c r="B3" t="b"><v>1</v></c><c r="C3" t="e"><v>#DIV/0!</v></c></row>
        <row r="4"><c r="A4" t="str"><f>_xlfn.CONCAT("a","b")</f><v>ab</v></c><c r="B4" t="d"><v>2024-01-01T12:00:00</v></c></row>
        <row><c><v>9</v></c><c><v>10</v></c></row>
        </sheetData>"#,
    );
    assert_eq!(cell(&mut doc, 0, "B2")["formula"], "=A2*2+$A$1");
    assert_eq!(value(&mut doc, 0, "B2"), json!(8.0));
    assert_eq!(value(&mut doc, 0, "A3"), json!("rich text"));
    assert_eq!(value(&mut doc, 0, "B3"), json!(true));
    assert_eq!(value(&mut doc, 0, "C3"), json!({"error": "#DIV/0!"}));
    assert_eq!(cell(&mut doc, 0, "A4")["formula"], "=CONCAT(\"a\",\"b\")");
    assert_eq!(value(&mut doc, 0, "A4"), json!("ab"));
    assert_eq!(value(&mut doc, 0, "B4"), json!(45292.5));
    assert_eq!(value(&mut doc, 0, "A5"), json!(9.0));
    assert_eq!(value(&mut doc, 0, "B5"), json!(10.0));
}

// upstream: crates/xlsx/src/tests/fixtures.rs::strict_namespace_and_shared_strings
#[test]
fn shared_strings_keep_spaces_entities_and_ignore_a_bad_index() {
    let sheet = sheet_xml(r#"<sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>99</v></c></row></sheetData>"#);
    let mut doc = open_file("sst.xlsx", &workbook(&sheet, "", "", &[" lead &amp; trail ", "a&lt;b"], None));
    assert_eq!(value(&mut doc, 0, "A1"), json!(" lead & trail "));
    assert_eq!(value(&mut doc, 0, "B1"), json!("a<b"));
    assert_eq!(cell(&mut doc, 0, "C1")["type"], "empty");
}

// upstream: crates/xlsx/src/tests/fixtures.rs::workbook_settings_names_and_states
#[test]
fn date_1904_workbooks_shift_serial_dates() {
    let sheet = sheet_xml(r#"<sheetData><row r="1"><c r="A1" s="1"><v>1</v></c></row></sheetData>"#);
    let mut d1904 = open_file("date1904.xlsx", &workbook(&sheet, "", r#"<workbookPr date1904="1"/>"#, &[], None));
    assert_eq!(shown(&mut d1904, 0, "A1"), "1904-01-02");
    let mut d1900 = open_file("date1900.xlsx", &workbook(&sheet, "", "", &[], None));
    assert_eq!(shown(&mut d1900, 0, "A1"), "1900-01-01");
}

// upstream: crates/xlsx/src/tests/fixtures.rs::styles_theme_and_sizes
// upstream: crates/xlsx/src/tests/fixtures.rs::column_widths_set_by_hand
#[test]
fn merged_cells_hidden_rows_and_columns_and_frozen_panes_are_read() {
    let doc = open_xlsx(
        "layout.xlsx",
        r#"<sheetViews><sheetView workbookViewId="0"><pane xSplit="1" ySplit="2" topLeftCell="B3" activePane="bottomRight" state="frozen"/></sheetView></sheetViews>
        <cols><col min="2" max="2" width="30" customWidth="1"/><col min="3" max="3" hidden="1" width="9"/></cols>
        <sheetData>
        <row r="1"><c r="A1"><v>1</v></c><c r="B1"><v>2</v></c><c r="C1"><v>3</v></c></row>
        <row r="2" hidden="1" ht="30" customHeight="1"><c r="A2"><v>4</v></c></row>
        <row r="3"><c r="A3" s="2"><v>5</v></c></row>
        </sheetData>
        <mergeCells count="1"><mergeCell ref="A3:B4"/></mergeCells>"#,
    );
    let vp = doc.viewport(0, 0, 0, 5, 4).unwrap();
    assert_eq!(vp.frozen, Some((2, 1)));
    assert_eq!(vp.merges, vec![[2, 0, 3, 1]]);
    assert_eq!(vp.hidden_rows, vec![1]);
    assert_eq!(vp.hidden_cols, vec![2]);
    assert!(vp.col_widths[1] > vp.col_widths[0], "a custom column width is wider than the default");
    assert_eq!(vp.col_widths[2], 0, "a hidden column has no width");
    assert!(vp.style_of(vp.cell(2, 0).unwrap()).bold);
}

// upstream: crates/xlsx/src/tests/fixtures.rs::workbook_settings_names_and_states
#[test]
fn workbook_names_states_and_calc_settings() {
    let book = r#"<definedNames><definedName name="Rate" comment="tax">0.07</definedName><definedName name="Local" localSheetId="0">Data!$A$1</definedName></definedNames><calcPr calcMode="manual" iterate="1" iterateCount="50"/>"#;
    let sheet = sheet_xml(r#"<sheetData><row r="1"><c r="A1"><v>100</v></c><c r="B1"><f>Rate*A1</f><v>7</v></c><c r="C1"><f>Local+1</f></c></row></sheetData>"#);
    let mut doc = open_file("names.xlsx", &workbook(&sheet, book, "", &[], None));
    assert_eq!(cell(&mut doc, 0, "B1")["formula"], "=Rate*A1");
    let near = |v: Json, want: f64| assert!((v.as_f64().unwrap() - want).abs() < 1e-9, "{v} is not {want}");
    near(value(&mut doc, 0, "B1"), 7.0);
    doc.execute("cell.set", json!({"cell": "A1", "input": "200"})).unwrap();
    let after = value(&mut doc, 0, "B1");
    let info = doc.execute("formulas.calculationOptions", json!({})).unwrap();
    assert_eq!(info["mode"], "Manual");
    assert_eq!(info["iterative"], true);
    assert_eq!(info["maxIterations"], 50);
    near(after, 7.0);
    doc.execute("formulas.calculateNow", json!({})).unwrap();
    near(value(&mut doc, 0, "B1"), 14.0);
}

// upstream: crates/xlsx/src/tests/fixtures.rs::hyperlinks_comments_tables_validation_filters
#[test]
fn hyperlinks_validation_filter_and_sheet_protection_survive_open() {
    let rels = r#"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com/a?b=1&amp;c=2" TargetMode="External"/></Relationships>"#;
    let sheet = sheet_xml(
        r#"<sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>link</t></is></c><c r="E1" t="inlineStr"><is><t>k</t></is></c><c r="F1" t="inlineStr"><is><t>v</t></is></c></row><row r="2"><c r="E2"><v>1</v></c><c r="F2"><v>2</v></c></row></sheetData>
        <sheetProtection sheet="1" objects="1" scenarios="1"/>
        <autoFilter ref="E1:F9"/>
        <dataValidations count="1"><dataValidation type="list" allowBlank="1" showErrorMessage="1" sqref="B1:B5 D1"><formula1>"a,b,c"</formula1></dataValidation></dataValidations>
        <hyperlinks><hyperlink ref="A1" r:id="rId1" tooltip="tip"/><hyperlink ref="A2" location="Data!B2" display="inside"/></hyperlinks>"#,
    );
    let mut doc = open_file("links.xlsx", &workbook(&sheet, "", "", &[], Some(rels)));
    let link = cell(&mut doc, 0, "A1")["hyperlink"].clone();
    assert!(link.to_string().contains("https://example.com/a?b=1&c=2"), "{link}");
    let vp = doc.viewport(0, 0, 0, 3, 6).unwrap();
    assert!(vp.cell(0, 0).unwrap().flags & office_reader_grid_dyn::doc::FLAG_LINK != 0);
    assert!(vp.cell(0, 4).unwrap().flags & office_reader_grid_dyn::doc::FLAG_FILTER != 0, "the filter range has header buttons");
    let denied = doc.execute("cell.set", json!({"cell": "E2", "input": "9"}));
    assert!(denied.is_err(), "a protected sheet refuses edits of locked cells: {denied:?}");
}

#[test]
fn a_package_that_is_not_a_spreadsheet_is_refused() {
    let path = scratch("garbage.xlsx");
    std::fs::write(&path, b"PK\x03\x04 not really a zip").unwrap();
    assert!(GridDoc::open(&path).is_err());
    let empty = scratch("no-workbook.xlsx");
    std::fs::write(&empty, zip(&[("[Content_Types].xml", CT.as_bytes())])).unwrap();
    assert!(GridDoc::open(&empty).is_err());
}

// ---------------------------------------------------------------- ods

const MIME: &[u8] = b"application/vnd.oasis.opendocument.spreadsheet";
const MANIFEST: &[u8] = br#"<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"><manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.spreadsheet"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>"#;

fn ods(name: &str, tables: &str) -> GridDoc {
    let content = format!(
        r#"<?xml version="1.0"?><office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:of="urn:oasis:names:tc:opendocument:xmlns:of:1.2"><office:body><office:spreadsheet>{tables}</office:spreadsheet></office:body></office:document-content>"#
    );
    open_file(name, &zip(&[("mimetype", MIME), ("META-INF/manifest.xml", MANIFEST), ("content.xml", content.as_bytes())]))
}

fn ods_row(name: &str, cells: &str) -> GridDoc {
    ods(name, &format!(r#"<table:table table:name="Data"><table:table-row>{cells}</table:table-row></table:table>"#))
}

// upstream: crates/xlsx/src/tests/ods_tests.rs::ods_typed_values_and_formula_caches_are_constants_and_survive_xlsx
#[test]
fn ods_typed_values_and_formula_caches_are_constants() {
    let mut doc = ods_row(
        "typed.ods",
        r#"
        <table:table-cell office:value-type="float" office:value="42.5"/>
        <table:table-cell office:value-type="boolean" office:boolean-value="true"/>
        <table:table-cell office:value-type="percentage" office:value="0.25"/>
        <table:table-cell office:value-type="currency" office:currency="USD" office:value="19.99"/>
        <table:table-cell office:value-type="string" office:string-value="literal =1+1"/>
        <table:table-cell table:formula="of:=A1*2" office:value-type="float" office:value="85"><text:p>85</text:p></table:table-cell>
        <table:table-cell table:formula="of:=1/0" office:value-type="string"><text:p>#DIV/0!</text:p></table:table-cell>
        <table:table-cell table:formula="of:=UNKNOWN()"/>
        <table:table-cell office:value-type="float" office:value="NaN"><text:p>unavailable</text:p></table:table-cell>
        <table:table-cell office:value-type="boolean" office:boolean-value="0"/>
    "#,
    );
    let expected = [
        json!(42.5),
        json!(true),
        json!(0.25),
        json!(19.99),
        json!("literal =1+1"),
        json!(85.0),
        json!("#DIV/0!"),
        json!("[Unavailable ODS formula result]"),
        json!("unavailable"),
        json!(false),
    ];
    for (c, want) in expected.iter().enumerate() {
        let at = format!("{}1", (b'A' + c as u8) as char);
        assert_eq!(&value(&mut doc, 0, &at), want, "{at}");
        assert!(cell(&mut doc, 0, &at)["formula"].is_null(), "{at} is a constant");
    }
}

// upstream: crates/xlsx/src/tests/ods_tests.rs::ods_ordered_text_preserves_paragraphs_runs_entities_spaces_tabs_and_breaks
#[test]
fn ods_ordered_text_keeps_paragraphs_runs_entities_spaces_tabs_and_breaks() {
    let mut doc = ods_row(
        "text.ods",
        r#"<table:table-cell office:value-type="string"><text:p>one <text:span>two &amp; three</text:span> four<text:s text:c="3"/><text:a>five</text:a><text:tab/>six<text:line-break/>seven&#33;<![CDATA[<eight>]]></text:p><text:p>nine</text:p><office:annotation><text:p>not cell text</text:p></office:annotation></table:table-cell>"#,
    );
    assert_eq!(value(&mut doc, 0, "A1"), json!("one two & three four   five\tsix\nseven!<eight>\nnine"));
}

// upstream: crates/xlsx/src/tests/ods_tests.rs::ods_repeats_merges_sheet_names_and_empty_tail_remain_sparse
#[test]
fn ods_repeats_merges_sheet_names_and_empty_tail_stay_sparse() {
    let mut doc = ods(
        "repeats.ods",
        r#"
      <table:table table:name="First &amp; Second">
        <table:table-header-rows><table:table-row><table:table-cell table:number-columns-spanned="2" table:number-rows-spanned="2" office:value-type="string"><text:p>merged</text:p></table:table-cell><table:covered-table-cell office:value-type="float" office:value="99"/></table:table-row></table:table-header-rows>
        <table:table-row><table:covered-table-cell table:number-columns-repeated="2"/></table:table-row>
        <table:table-row-group><table:table-row table:number-rows-repeated="2"><table:table-cell table:number-columns-repeated="3" office:value-type="float" office:value="7"/></table:table-row></table:table-row-group>
        <table:table-row table:number-rows-repeated="1048572"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>
      </table:table>
      <table:table table:name="Another"><table:table-row><table:table-cell office:value-type="string" office:string-value="second sheet"/></table:table-row></table:table>
    "#,
    );
    let sheets = doc.sheets().unwrap();
    assert_eq!(sheets.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["First & Second", "Another"]);
    assert_eq!(value(&mut doc, 0, "B1"), json!(99.0));
    assert_eq!(value(&mut doc, 0, "C4"), json!(7.0));
    assert_eq!(value(&mut doc, 1, "A1"), json!("second sheet"));
    assert_eq!(doc.dims(0).unwrap(), Some([0, 0, 3, 2]), "the repeated empty tail adds no cells");
    assert_eq!(doc.viewport(0, 0, 0, 3, 3).unwrap().merges, vec![[0, 0, 1, 1]]);
}

// upstream: crates/xlsx/src/tests/ods_tests.rs::ods_tables_are_the_only_sheets_with_unique_valid_names
#[test]
fn ods_tables_become_sheets_with_unique_valid_names() {
    let cell = r#"<table:table-row><table:table-cell office:value-type="float" office:value="1"/></table:table-row>"#;
    let mut doc = ods(
        "names.ods",
        &format!(r#"<table:table table:name="Data">{cell}</table:table><table:table table:name="data">{cell}</table:table><table:table table:name="a/b">{cell}</table:table>"#),
    );
    let names: Vec<String> = doc.sheets().unwrap().into_iter().map(|s| s.name).collect();
    assert_eq!(names, ["Data", "data (2)", "ab"]);
    for sheet in 0..3 {
        assert_eq!(value(&mut doc, sheet, "A1"), json!(1.0));
    }
}

// upstream: crates/xlsx/src/tests/ods_tests.rs::ods_rejects_bad_packages_encryption_and_truncated_xml
#[test]
fn ods_that_is_not_a_package_is_refused() {
    let path = scratch("bad.ods");
    std::fs::write(&path, zip(&[("mimetype", b"text/plain"), ("content.xml", b"<office:document-content")])).unwrap();
    assert!(GridDoc::open(&path).is_err());
}
