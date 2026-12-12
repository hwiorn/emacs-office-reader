//! `meta.xml`: document properties.

use crate::xml::Xml;
use crate::{NAMESPACES, ODF_VERSION};

/// The properties a writer carries over; empty strings are left out.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Meta {
    pub title: String,
    pub subject: String,
    pub author: String,
    pub keywords: String,
    pub description: String,
    pub generator: String,
}

impl Meta {
    /// The `meta.xml` part.
    pub fn to_xml(&self) -> Result<String, String> {
        let mut x = Xml::new();
        x.open("office:document-meta");
        for (k, v) in NAMESPACES {
            x.attr(k, v);
        }
        x.attr("office:version", ODF_VERSION);
        x.open("office:meta");
        if !self.generator.is_empty() {
            x.leaf("meta:generator", &self.generator);
        }
        for (name, value) in [("dc:title", &self.title), ("dc:subject", &self.subject), ("dc:description", &self.description), ("meta:initial-creator", &self.author)] {
            if !value.is_empty() {
                x.leaf(name, value);
            }
        }
        for keyword in self.keywords.split([',', ';']).map(str::trim).filter(|k| !k.is_empty()) {
            x.leaf("meta:keyword", keyword);
        }
        x.close();
        x.close();
        x.finish()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_only_present_properties() {
        let m = Meta { title: "T & U".into(), keywords: "a, b;c".into(), generator: "g".into(), ..Meta::default() };
        let xml = m.to_xml().unwrap();
        assert!(xml.contains("<dc:title>T &amp; U</dc:title>"));
        assert_eq!(xml.matches("<meta:keyword>").count(), 3);
        assert!(!xml.contains("dc:subject"));
        assert!(xml.contains("office:version=\"1.2\""));
    }
}
