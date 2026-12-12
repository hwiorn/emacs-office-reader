//! The ODS writer on real workbooks: package layout, well-formed XML, the structure of
//! `content.xml` and `settings.xml`, the values and formulas an independent ODS reader
//! (`craft-ods`) finds, and a round trip through the engine's own ODS import.

use std::collections::HashMap;
use std::io::Read;
use std::path::PathBuf;

use craft_ods::ValueType;
use office_reader_grid_dyn::doc::GridDoc;
use serde_json::json;

fn fixture(name: &str) -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/grid").join(name).to_string_lossy().into_owned()
}

fn scratch(name: &str) -> String {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("grid-dyn-ods-tests");
    std::fs::create_dir_all(&dir).expect("scratch dir");
    dir.join(name).to_string_lossy().into_owned()
}

fn save(fixture_name: &str, out: &str) -> String {
    let mut doc = GridDoc::open(&fixture(fixture_name)).expect("open fixture");
    let path = scratch(out);
    doc.save_ods(&path).expect("save ods");
    path
}

struct Package {
    names: Vec<String>,
    parts: HashMap<String, Vec<u8>>,
    first_method_stored: bool,
}

impl Package {
    fn read(path: &str) -> Package {
        let mut zip = zip::ZipArchive::new(std::fs::File::open(path).expect("file")).expect("zip");
        let (mut names, mut parts) = (Vec::new(), HashMap::new());
        let first_method_stored = zip.by_index(0).expect("first").compression() == zip::CompressionMethod::Stored;
        for i in 0..zip.len() {
            let mut f = zip.by_index(i).expect("entry");
            let mut data = Vec::new();
            f.read_to_end(&mut data).expect("read");
            let name = f.name().expect("entry name").to_string();
            names.push(name.clone());
            parts.insert(name, data);
        }
        Package { names, parts, first_method_stored }
    }

    fn text(&self, name: &str) -> String {
        String::from_utf8(self.parts.get(name).unwrap_or_else(|| panic!("no part {name}")).clone()).expect("utf-8")
    }
}

fn assert_well_formed(name: &str, xml: &str) {
    let mut reader = quick_xml::Reader::from_str(xml);
    loop {
        match reader.read_event() {
            Ok(quick_xml::events::Event::Eof) => break,
            Ok(_) => {}
            Err(e) => panic!("{name} is not well-formed XML: {e}"),
        }
    }
}

#[test]
fn package_has_mimetype_first_a_manifest_and_well_formed_parts() {
    let path = save("rich.xlsx", "rich.ods");
    let pkg = Package::read(&path);
    assert_eq!(pkg.names[0], "mimetype");
    assert!(pkg.first_method_stored, "mimetype must be stored uncompressed");
    assert_eq!(pkg.text("mimetype"), "application/vnd.oasis.opendocument.spreadsheet");
    let manifest = pkg.text("META-INF/manifest.xml");
    for part in pkg.names.iter().filter(|n| *n != "mimetype" && *n != "META-INF/manifest.xml") {
        assert!(manifest.contains(&format!("manifest:full-path=\"{part}\"")), "{part} missing from the manifest: {manifest}");
    }
    assert!(manifest.contains("manifest:full-path=\"/\" manifest:media-type=\"application/vnd.oasis.opendocument.spreadsheet\""));
    assert!(manifest.contains("manifest:full-path=\"Object 1/\" manifest:media-type=\"application/vnd.oasis.opendocument.chart\""));
    for name in ["content.xml", "styles.xml", "meta.xml", "settings.xml", "META-INF/manifest.xml", "Object 1/content.xml"] {
        assert_well_formed(name, &pkg.text(name));
    }
    let content = pkg.text("content.xml");
    for element in ["<office:document-content", "<office:automatic-styles", "<office:body><office:spreadsheet>", "</office:spreadsheet></office:body>"] {
        assert!(content.contains(element), "{element} missing");
    }
    assert!(content.contains("office:version=\"1.2\""));
}

#[test]
fn sheets_keep_names_order_and_visibility() {
    let content = Package::read(&save("rich.xlsx", "rich-sheets.ods")).text("content.xml");
    let names: Vec<&str> = content.split("<table:table table:name=\"").skip(1).map(|s| s.split('"').next().unwrap()).collect();
    assert_eq!(names, ["Summary", "Q&amp;A Data", "Hidden"]);
    let hidden_style = content.split("<table:table table:name=\"Hidden\" table:style-name=\"").nth(1).unwrap().split('"').next().unwrap().to_string();
    assert!(content.contains(&format!("style:name=\"{hidden_style}\" style:family=\"table\"")));
    let style = content.split(&format!("style:name=\"{hidden_style}\" style:family=\"table\"")).nth(1).unwrap();
    assert!(style.starts_with(" style:master-page-name=\"Default\"><style:table-properties table:display=\"false\""), "{style}");
}

#[test]
fn values_formulas_and_types_read_back_with_an_independent_reader() {
    let bytes = std::fs::read(save("rich.xlsx", "rich-read.ods")).unwrap();
    let book = craft_ods::read(&bytes, &craft_ods::Options::default()).expect("craft-ods reads the file");
    assert_eq!(book.sheets.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["Summary", "Q&A Data", "Hidden"]);
    let s = &book.sheets[0];
    let cell = |a: &str| {
        let r = gridcraft_ref(a);
        s.cells.get(&craft_sheet_ref(r.0, r.1)).unwrap_or_else(|| panic!("no cell {a}"))
    };
    assert_eq!(cell("A1").text, "Title");
    assert_eq!((cell("A2").value_type, cell("A2").raw.as_deref()), (Some(ValueType::Date), Some("2024-03-15")));
    assert_eq!((cell("B2").value_type, cell("B2").raw.as_deref()), (Some(ValueType::Date), Some("2024-03-15T13:45:30")));
    assert_eq!((cell("C2").value_type, cell("C2").raw.as_deref()), (Some(ValueType::Time), Some("PT08H05M00S")));
    assert_eq!((cell("A3").value_type, cell("A3").raw.as_deref()), (Some(ValueType::Percentage), Some("0.256")));
    assert_eq!((cell("B3").value_type, cell("B3").raw.as_deref(), cell("B3").currency.as_deref()), (Some(ValueType::Currency), Some("1234.5"), Some("USD")));
    assert_eq!((cell("C3").value_type, cell("C3").raw.as_deref()), (Some(ValueType::Boolean), Some("true")));
    assert_eq!(cell("A4").paragraphs, 2);
    assert!(cell("A4").text.contains("line one") && cell("A4").text.contains("line two"));
    assert_eq!(cell("A5").formula.as_deref(), Some("of:=[.B4]*[.C4]"));
    assert_eq!(cell("A5").raw.as_deref(), Some("294"));
    assert_eq!(cell("B5").formula.as_deref(), Some("of:=SUM([.B4:.C4])"));
    assert_eq!(cell("C5").formula.as_deref(), Some("of:=[$'Q&A Data'.B2]+TaxRate"));
    assert_eq!(cell("A6").formula.as_deref(), Some("of:=IF([.B4]>[.C4];\"big\";\"small\")"));
    assert_eq!(cell("A6").raw.as_deref(), Some("big"));
    assert_eq!(cell("A6").text, "big");
    assert_eq!(cell("B6").formula.as_deref(), Some("of:=1/0"));
    assert_eq!(cell("B6").text, "#DIV/0!");
    let q = &book.sheets[1];
    let b6 = &q.cells[&craft_sheet_ref(5, 1)];
    assert_eq!(b6.formula.as_deref(), Some("of:=SUM([$'Q&A Data'.B2:.B4])"), "structured reference resolves to its range");
    assert_eq!(b6.raw.as_deref(), Some("247"));
}

#[test]
fn merges_hidden_lines_widths_and_pane_are_written() {
    let pkg = Package::read(&save("rich.xlsx", "rich-layout.ods"));
    let content = pkg.text("content.xml");
    assert!(content.contains("table:number-columns-spanned=\"3\" table:number-rows-spanned=\"2\""), "merge origin");
    assert_eq!(content.matches("<table:covered-table-cell").count(), 5, "five covered cells of a 3x2 merge");
    assert!(content.contains("table:visibility=\"collapse\""), "hidden row or column");
    assert!(content.contains("style:column-width=\"") && content.contains("style:use-optimal-column-width=\"false\""));
    assert!(content.contains("style:use-optimal-row-height=\"false\""), "row 1 has a set height");
    let settings = pkg.text("settings.xml");
    for item in [
        "config:name=\"HorizontalSplitMode\" config:type=\"short\">2<",
        "config:name=\"VerticalSplitMode\" config:type=\"short\">2<",
        "config:name=\"HorizontalSplitPosition\" config:type=\"int\">1<",
        "config:name=\"VerticalSplitPosition\" config:type=\"int\">1<",
        "config:name=\"ActiveTable\" config:type=\"string\">Summary<",
    ] {
        assert!(settings.contains(item), "{item} missing: {settings}");
    }
}

#[test]
fn names_comments_links_tables_and_objects_are_written() {
    let pkg = Package::read(&save("rich.xlsx", "rich-objects.ods"));
    let content = pkg.text("content.xml");
    assert!(content.contains("<table:named-range table:name=\"Totals\""), "{content}");
    assert!(content.contains("table:cell-range-address=\"$Summary.$B$4:.$C$4\""));
    assert!(content.contains("<table:named-expression table:name=\"TaxRate\" table:expression=\"of:=0.07\""));
    assert!(content.contains("<office:annotation office:display=\"false\"><dc:creator>Reviewer</dc:creator><text:p>check this value</text:p></office:annotation>"));
    assert!(content.contains("<text:a xlink:type=\"simple\" xlink:href=\"https://example.com/page\">link</text:a>"));
    assert!(content.contains("<table:database-range table:name=\"Scores\" table:target-range-address=\"'Q&amp;A Data'.A1:'Q&amp;A Data'.C4\""));
    assert!(content.contains("<draw:image xlink:href=\"Pictures/image1.png\""));
    assert!(pkg.names.contains(&"Pictures/image1.png".to_string()));
    assert!(pkg.parts["Pictures/image1.png"].starts_with(b"\x89PNG"));
    assert!(content.contains("<draw:object xlink:href=\"./Object 1\""));
    let chart = pkg.text("Object 1/content.xml");
    assert!(chart.contains("chart:class=\"chart:bar\""));
    assert!(chart.contains("chart:values-cell-range-address=\"'Q&amp;A Data'.B2:'Q&amp;A Data'.B4\""), "{chart}");
    assert!(chart.contains("<chart:categories table:cell-range-address=\"'Q&amp;A Data'.A2:'Q&amp;A Data'.A4\""));
    assert!(chart.contains("<table:table table:name=\"local-table\">") && chart.contains("<text:p>ann</text:p>"));
}

#[test]
fn text_with_runs_of_spaces_and_line_breaks_is_encoded() {
    let content = Package::read(&save("rich.xlsx", "rich-text.ods")).text("content.xml");
    assert!(content.contains("<text:p>line one</text:p><text:p>line two <text:s/>spaced</text:p>"), "{content}");
}

#[test]
fn engine_reopens_the_saved_file_with_values_names_and_merges() {
    let path = save("rich.xlsx", "rich-reopen.ods");
    let doc = GridDoc::open(&path).expect("the engine opens the ODS");
    let sheets = doc.sheets().unwrap();
    assert_eq!(sheets.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["Summary", "Q&A Data", "Hidden"]);
    let view = doc.viewport(0, 0, 0, 10, 5).unwrap();
    let shown = |r, c| view.cell(r, c).map(|c| c.display.clone()).unwrap_or_default();
    assert_eq!(shown(0, 0), "Title");
    assert_eq!(shown(4, 0), "294");
    assert_eq!(shown(4, 1), "49");
    assert_eq!(shown(5, 1), "#DIV/0!");
    assert!(view.merges.contains(&[6, 0, 7, 2]), "merge A7:C8 survives: {:?}", view.merges);
}

#[test]
fn saving_leaves_the_document_state_alone_and_writes_the_current_edits() {
    let mut doc = GridDoc::open(&fixture("rich.xlsx")).unwrap();
    doc.execute("cell.set", json!({"cell": "B4", "input": "100"})).expect("edit B4");
    assert!(doc.modified(), "the edit is unsaved");
    let path = scratch("state.ods");
    doc.save_ods(&path).unwrap();
    assert!(doc.modified(), "writing a copy does not mark the document saved");
    let book = craft_ods::read(&std::fs::read(&path).unwrap(), &craft_ods::Options::default()).unwrap();
    let a5 = &book.sheets[0].cells[&craft_sheet_ref(4, 0)];
    assert_eq!((a5.formula.as_deref(), a5.raw.as_deref()), (Some("of:=[.B4]*[.C4]"), Some("700")), "the cached result follows the edit");
}

#[test]
fn bigger_workbooks_write_repeated_empties_and_every_row() {
    let path = save("big.xlsx", "big.ods");
    let bytes = std::fs::read(&path).unwrap();
    let book = craft_ods::read(&bytes, &craft_ods::Options::default()).unwrap();
    let s = &book.sheets[0];
    assert_eq!(s.cells[&craft_sheet_ref(199, 0)].text, "row 200");
    assert_eq!(s.cells[&craft_sheet_ref(0, 4)].formula.as_deref(), Some("of:=[.B1]*5"));
    assert_eq!(s.merges.len(), 1);
    let reopened = GridDoc::open(&path).unwrap();
    assert_eq!(reopened.dims(0).unwrap(), GridDoc::open(&fixture("big.xlsx")).unwrap().dims(0).unwrap());
}

fn gridcraft_ref(a: &str) -> (u32, u32) {
    let col = a.bytes().take_while(u8::is_ascii_alphabetic).fold(0u32, |n, b| n * 26 + u32::from(b.to_ascii_uppercase() - b'A' + 1)) - 1;
    let row: u32 = a.trim_start_matches(|c: char| c.is_ascii_alphabetic()).parse().unwrap();
    (row - 1, col)
}

fn craft_sheet_ref(row: u32, col: u32) -> craft_ods::CellRef {
    craft_ods::CellRef::new(row, col)
}
