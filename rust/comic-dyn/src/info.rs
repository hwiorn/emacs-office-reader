//! ComicInfo.xml (ComicRack / Anansi schema): metadata and per-page flags.

use quick_xml::escape::{escape, unescape};
use quick_xml::events::Event;
use quick_xml::reader::Reader;

#[derive(Clone, Debug, PartialEq, Default)]
pub struct PageMeta {
    /// Attributes of the `Page` element other than `Image` (Type, DoublePage, ...).
    pub attrs: Vec<(String, String)>,
}

impl PageMeta {
    pub fn get(&self, key: &str) -> Option<&str> {
        self.attrs.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str())
    }

    pub fn set(&mut self, key: &str, value: Option<&str>) {
        self.attrs.retain(|(k, _)| k != key);
        if let Some(v) = value {
            self.attrs.push((key.to_string(), v.to_string()));
        }
    }

    /// Space separated `Type` values.
    pub fn types(&self) -> Vec<&str> {
        self.get("Type").map(|t| t.split_whitespace().collect()).unwrap_or_default()
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct ComicInfo {
    /// Text children in document order (Title, Series, Manga, ...).
    pub fields: Vec<(String, String)>,
    /// Children with nested markup this module does not interpret, kept verbatim.
    pub raw: Vec<String>,
    /// `Pages/Page` rows by `Image` index.
    pub pages: Vec<(usize, PageMeta)>,
}

impl ComicInfo {
    pub fn get(&self, key: &str) -> Option<&str> {
        self.fields.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str())
    }

    /// Set KEY to VALUE; an empty value removes the field.
    pub fn set(&mut self, key: &str, value: &str) {
        let value = value.trim();
        if value.is_empty() {
            self.fields.retain(|(k, _)| k != key);
        } else if let Some(slot) = self.fields.iter_mut().find(|(k, _)| k == key) {
            slot.1 = value.to_string();
        } else {
            self.fields.push((key.to_string(), value.to_string()));
        }
    }

    /// True when the metadata asks for right-to-left reading.
    pub fn right_to_left(&self) -> bool {
        self.get("Manga").is_some_and(|m| m == "YesAndRightToLeft")
    }

    pub fn parse(bytes: &[u8]) -> Result<Self, String> {
        let bytes = bytes.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(bytes);
        let text = std::str::from_utf8(bytes).map_err(|_| "ComicInfo.xml is not UTF-8".to_string())?;
        let mut reader = Reader::from_str(text);
        let mut info = ComicInfo::default();
        let mut depth = 0usize;
        loop {
            let before = reader.buffer_position() as usize;
            let event = reader.read_event().map_err(|e| format!("bad ComicInfo.xml: {e}"))?;
            match event {
                Event::Eof => break,
                Event::Start(e) if depth == 0 => {
                    if e.name().as_ref() != "ComicInfo" {
                        return Err("bad ComicInfo.xml: root element is not ComicInfo".into());
                    }
                    depth = 1;
                }
                Event::Start(e) => {
                    let name = e.name().as_ref().to_string();
                    let span = reader.read_to_end(e.name()).map_err(|e| format!("bad ComicInfo.xml: {e}"))?;
                    let inner = &text[span.start as usize..span.end as usize];
                    if name == "Pages" {
                        parse_pages(inner, &mut info)?;
                    } else if inner.contains('<') {
                        info.raw.push(text[before..reader.buffer_position() as usize].to_string());
                    } else {
                        let value = unescape(inner).map_err(|e| format!("bad ComicInfo.xml: {e}"))?;
                        info.fields.push((name, value.trim().to_string()));
                    }
                }
                Event::Empty(e) if depth == 1 => {
                    let name = e.name().as_ref().to_string();
                    if name != "Pages" {
                        info.fields.push((name, String::new()));
                    }
                }
                _ => {}
            }
        }
        if depth == 0 {
            return Err("bad ComicInfo.xml: no ComicInfo element".into());
        }
        Ok(info)
    }

    /// Serialise with PAGES in place of the parsed `Pages` rows.
    pub fn to_xml(&self, pages: &[(usize, PageMeta)]) -> Vec<u8> {
        let mut out = String::from(
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<ComicInfo xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\">\n",
        );
        for (k, v) in &self.fields {
            out.push_str(&format!("  <{k}>{}</{k}>\n", escape(v.as_str())));
        }
        for raw in &self.raw {
            out.push_str("  ");
            out.push_str(raw);
            out.push('\n');
        }
        let rows: Vec<_> = pages.iter().filter(|(_, m)| !m.attrs.is_empty()).collect();
        if !rows.is_empty() {
            out.push_str("  <Pages>\n");
            for (image, meta) in rows {
                out.push_str(&format!("    <Page Image=\"{image}\""));
                for (k, v) in &meta.attrs {
                    out.push_str(&format!(" {k}=\"{}\"", escape(v.as_str())));
                }
                out.push_str(" />\n");
            }
            out.push_str("  </Pages>\n");
        }
        out.push_str("</ComicInfo>\n");
        out.into_bytes()
    }
}

fn parse_pages(inner: &str, info: &mut ComicInfo) -> Result<(), String> {
    let mut reader = Reader::from_str(inner);
    loop {
        match reader.read_event().map_err(|e| format!("bad ComicInfo.xml: {e}"))? {
            Event::Eof => return Ok(()),
            Event::Start(e) | Event::Empty(e) if e.name().as_ref() == "Page" => {
                let mut image = None;
                let mut meta = PageMeta::default();
                for attr in e.attributes() {
                    let attr = attr.map_err(|e| format!("bad ComicInfo.xml: {e}"))?;
                    let key = attr.key.as_ref().to_string();
                    let value = attr.normalized_value(quick_xml::XmlVersion::Implicit1_0).map_err(|e| format!("bad ComicInfo.xml: {e}"))?.into_owned();
                    if key == "Image" {
                        image = value.trim().parse::<usize>().ok();
                    } else {
                        meta.attrs.push((key, value));
                    }
                }
                if let Some(i) = image {
                    info.pages.push((i, meta));
                }
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"<?xml version="1.0"?>
<ComicInfo>
  <Title>A &amp; B</Title><Series>Saga</Series><Number>3</Number>
  <Manga>YesAndRightToLeft</Manga><Summary>Line one
Line two</Summary>
  <Custom><Inner a="1"/></Custom>
  <Pages>
    <Page Image="0" Type="FrontCover" ImageWidth="800"/>
    <Page Image="4" DoublePage="true"/>
  </Pages>
</ComicInfo>"#;

    #[test]
    fn parses_fields_pages_and_unknown_markup() {
        let info = ComicInfo::parse(SAMPLE.as_bytes()).unwrap();
        assert_eq!(info.get("Title"), Some("A & B"));
        assert_eq!(info.get("Series"), Some("Saga"));
        assert!(info.right_to_left());
        assert_eq!(info.get("Summary"), Some("Line one\nLine two"));
        assert_eq!(info.raw, ["<Custom><Inner a=\"1\"/></Custom>"]);
        assert_eq!(info.pages.len(), 2);
        assert_eq!(info.pages[0].0, 0);
        assert_eq!(info.pages[0].1.types(), ["FrontCover"]);
        assert_eq!(info.pages[1].1.get("DoublePage"), Some("true"));
    }

    #[test]
    fn serialisation_round_trips() {
        let info = ComicInfo::parse(SAMPLE.as_bytes()).unwrap();
        let xml = info.to_xml(&info.pages);
        let again = ComicInfo::parse(&xml).unwrap();
        assert_eq!(info, again);
    }

    #[test]
    fn set_replaces_adds_and_removes() {
        let mut info = ComicInfo::default();
        info.set("Title", "x < y");
        info.set("Title", "z");
        info.set("Series", "S");
        info.set("Series", "  ");
        assert_eq!(info.get("Title"), Some("z"));
        assert_eq!(info.get("Series"), None);
        let again = ComicInfo::parse(&info.to_xml(&[])).unwrap();
        assert_eq!(again.get("Title"), Some("z"));
    }

    #[test]
    fn rejects_non_comicinfo_documents() {
        assert!(ComicInfo::parse(b"<foo/>").is_err());
        assert!(ComicInfo::parse(b"not xml <").is_err());
    }
}
