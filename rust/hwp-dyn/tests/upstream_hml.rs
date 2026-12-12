//! Ports of rhwp's HML (HWPML 2.x) reader tests (`tests/hml_parser.rs`) and its table-cell
//! search test (`tests/issue_3865_search_text_in_table_cells.rs`) through `HwpSession::open`
//! and `HwpSession::search`: the encodings and entity rules decide whether a file opens, and
//! text inside table cells and text boxes is found by a search.
//! See docs/plans/2026-12-12-upstream-test-port-word-hwp.md.

use std::path::PathBuf;

use office_reader_hwp_dyn::session::HwpSession;

const HML_29: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<HWPML Style="embed" SubVersion="9.0.1.0" Version="2.9">
  <HEAD SecCnt="1" />
  <BODY><SECTION Id="0"><P ParaShape="0" Style="0"><TEXT CharShape="0"><CHAR>안녕 HML 123</CHAR></TEXT></P></SECTION></BODY>
  <TAIL />
</HWPML>"#;

const TABLE_HML: &str = r#"<HWPML Version="2.91"><HEAD/><BODY><SECTION>
  <P><TEXT><CHAR>본문전용단어 공통단어</CHAR></TEXT></P>
  <P><TEXT><TABLE RowCount="1" ColCount="1">
    <SHAPEOBJECT><SIZE Width="4000" Height="1200"/></SHAPEOBJECT>
    <ROW><CELL ColAddr="0" RowAddr="0" Width="4000" Height="1200"><PARALIST>
      <P><TEXT><CHAR>셀전용단어 공통단어</CHAR></TEXT></P>
    </PARALIST></CELL></ROW>
  </TABLE></TEXT></P>
</SECTION></BODY><TAIL/></HWPML>"#;

const TEXTBOX_HML: &str = r#"<HWPML Version="2.91"><HEAD/><BODY><SECTION>
  <P><TEXT><RECTANGLE X0="0" X1="1000" X2="1000" X3="0" Y0="0" Y1="0" Y2="500" Y3="500">
    <SHAPEOBJECT><SIZE Width="1000" Height="500"/></SHAPEOBJECT>
    <DRAWINGOBJECT><SHAPECOMPONENT XPos="0" YPos="0" OriWidth="1000" OriHeight="500" CurWidth="1000" CurHeight="500"/>
      <LINESHAPE Width="0" Style="Solid" EndCap="Flat" Alpha="0"/>
      <DRAWTEXT><TEXTMARGIN Left="0" Right="0" Top="0" Bottom="0"/><PARALIST>
        <P><TEXT><CHAR>글상자전용단어</CHAR></TEXT></P>
      </PARALIST></DRAWTEXT>
    </DRAWINGOBJECT>
  </RECTANGLE></TEXT></P>
</SECTION></BODY><TAIL/></HWPML>"#;

fn utf16le_bom(text: &str) -> Vec<u8> {
    let mut bytes = vec![0xff, 0xfe];
    text.encode_utf16().for_each(|u| bytes.extend_from_slice(&u.to_le_bytes()));
    bytes
}

fn utf16be_bom(text: &str) -> Vec<u8> {
    let mut bytes = vec![0xfe, 0xff];
    text.encode_utf16().for_each(|u| bytes.extend_from_slice(&u.to_be_bytes()));
    bytes
}

fn utf8_bom(text: &str) -> Vec<u8> {
    let mut bytes = vec![0xef, 0xbb, 0xbf];
    bytes.extend_from_slice(text.as_bytes());
    bytes
}

fn write(case: &str, name: &str, bytes: &[u8]) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("office-reader-hwp-hml-{}", std::process::id())).join(case);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join(name);
    std::fs::write(&path, bytes).unwrap();
    path
}

fn opens(case: &str, name: &str, bytes: &[u8]) -> Result<HwpSession, String> {
    HwpSession::open(&write(case, name, bytes), None).map_err(|e| e.to_string())
}

#[test]
fn a_minimal_hml_document_opens_with_its_text() {
    let s = opens("minimal", "doc.hml", HML_29.as_bytes()).unwrap();
    assert!(s.text().contains("안녕 HML 123"), "{:?}", s.text());
}

#[test]
fn hml_opens_by_content_in_utf8_with_bom_and_in_both_utf16_orders() {
    for (case, bytes) in [
        ("utf8-bom", utf8_bom(HML_29)),
        ("utf16le", utf16le_bom(HML_29)),
        ("utf16be", utf16be_bom(HML_29)),
    ] {
        let s = opens(case, "doc.hml", &bytes).unwrap_or_else(|e| panic!("{case}: {e}"));
        assert!(s.text().contains("안녕 HML 123"), "{case}: {:?}", s.text());
    }
}

#[test]
fn hml_opens_whatever_its_file_name_says() {
    let s = opens("renamed", "letter.hwp", HML_29.as_bytes()).unwrap();
    assert!(s.text().contains("안녕 HML 123"), "{:?}", s.text());
}

#[test]
fn ordinary_xml_and_html_are_not_taken_for_hml() {
    for (case, xml) in [
        ("catalog", r#"<?xml version="1.0"?><catalog><item>HWPML</item></catalog>"#),
        ("html", r#"<?xml version="1.0"?><html><body>server error</body></html>"#),
        ("unversioned", r#"<?xml version="1.0"?><HWPML/>"#),
    ] {
        assert!(opens(case, "doc.hml", xml.as_bytes()).is_err(), "{case}: opened as a document");
    }
}

#[test]
fn hml_with_malformed_utf8_is_refused() {
    let mut bytes = HML_29.as_bytes().to_vec();
    bytes.push(0xff);
    assert!(opens("bad-utf8", "doc.hml", &bytes).is_err());
}

#[test]
fn a_doctype_declaring_only_a_literal_entity_still_opens() {
    let xml = r#"<?xml version="1.0"?>
<!DOCTYPE HWPML [<!ENTITY secret "expanded">]>
<HWPML Style="embed" SubVersion="9.0.1.0" Version="2.9">
  <HEAD SecCnt="1"/><BODY><SECTION Id="0"/></BODY><TAIL/>
</HWPML>"#;
    assert!(opens("literal-entity", "doc.hml", xml.as_bytes()).is_ok());
}

#[test]
fn entities_that_expand_into_entities_or_read_files_are_refused() {
    let nested = r#"<?xml version="1.0"?>
<!DOCTYPE HWPML [
  <!ENTITY a "AAAAAAAAAA">
  <!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">
]>
<HWPML Style="embed" SubVersion="9.0.1.0" Version="2.9">
  <HEAD SecCnt="1"/><BODY><SECTION Id="0">&b;</SECTION></BODY><TAIL/>
</HWPML>"#;
    let external = r#"<?xml version="1.0"?>
<!DOCTYPE HWPML [
  <!ENTITY xx SYSTEM "file:///etc/passwd">
]>
<HWPML Style="embed" SubVersion="9.0.1.0" Version="2.9">
  <HEAD SecCnt="1"/><BODY><SECTION Id="0">&xx;</SECTION></BODY><TAIL/>
</HWPML>"#;
    assert!(opens("nested-entity", "doc.hml", nested.as_bytes()).is_err());
    assert!(opens("external-entity", "doc.hml", external.as_bytes()).is_err());
}

#[test]
fn entities_standing_for_characters_xml_forbids_are_refused() {
    for char_ref in ["&#0;", "&#x1F;", "&#xFFFE;"] {
        let doctype = format!("<!DOCTYPE HWPML [<!ENTITY invalid \"{char_ref}\">]>");
        let xml = HML_29.replacen("\n<HWPML", &format!("\n{doctype}\n<HWPML"), 1).replacen("안녕 HML 123", "&invalid;", 1);
        assert!(opens("char-ref", "doc.hml", xml.as_bytes()).is_err(), "{char_ref}: accepted");
    }
}

#[test]
fn malformed_hml_is_refused() {
    let xml = br#"<HWPML Version="2.9"><HEAD/><BODY><SECTION><P></SECTION></BODY></HWPML>"#;
    assert!(opens("malformed", "doc.hml", xml).is_err());
}

#[test]
fn a_rectangle_positioned_left_of_and_above_its_anchor_opens() {
    let xml = br#"<HWPML Version="2.91"><HEAD/><BODY><SECTION><P><TEXT><RECTANGLE>
        <SHAPEOBJECT><SIZE Width="1000" Height="500"/><POSITION TreatAsChar="true" FlowWithText="false" AllowOverlap="true" HorzOffset="-100" VertOffset="-200" HorzRelTo="Page" VertRelTo="Page" HorzAlign="Left" VertAlign="Top"/></SHAPEOBJECT>
      </RECTANGLE></TEXT></P></SECTION></BODY><TAIL/></HWPML>"#;
    assert!(opens("negative-offsets", "doc.hml", xml).is_ok());
}

#[test]
fn a_search_finds_words_in_the_body_and_in_table_cells() {
    let s = opens("search-table", "doc.hml", TABLE_HML.as_bytes()).unwrap();
    assert_eq!(s.search("본문전용단어", true, 10).len(), 1, "a body word");
    assert_eq!(s.search("셀전용단어", true, 10).len(), 1, "a word only in a table cell");
    assert_eq!(s.search("공통단어", true, 10).len(), 2, "a word in the body and in the cell");
}

#[test]
fn a_search_finds_words_in_a_text_box() {
    let s = opens("search-textbox", "doc.hml", TEXTBOX_HML.as_bytes()).unwrap();
    assert_eq!(s.search("글상자전용단어", true, 10).len(), 1);
}

#[test]
fn a_search_for_a_missing_word_finds_nothing() {
    let s = opens("search-missing", "doc.hml", TABLE_HML.as_bytes()).unwrap();
    assert!(s.search("없는단어", true, 10).is_empty());
}
