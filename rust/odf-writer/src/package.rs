//! The OpenDocument ZIP package: `mimetype` stored first and uncompressed, then the parts, then
//! `META-INF/manifest.xml` listing every part.

use std::io::{Cursor, Write};

use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

use crate::image::ImagePool;
use crate::xml::Xml;
use crate::ODF_VERSION;

struct Part {
    path: String,
    media_type: String,
    data: Vec<u8>,
}

/// A package under construction.
pub struct Package {
    mimetype: String,
    parts: Vec<Part>,
    directories: Vec<(String, String)>,
}

impl Package {
    /// A package of document type `mimetype` (`application/vnd.oasis.opendocument.spreadsheet`).
    pub fn new(mimetype: &str) -> Package {
        Package { mimetype: mimetype.to_string(), parts: Vec::new(), directories: Vec::new() }
    }

    /// Adds a part; `media_type` is its manifest entry (empty for a plain data part).
    pub fn add(&mut self, path: &str, media_type: &str, data: Vec<u8>) {
        self.parts.push(Part { path: path.to_string(), media_type: media_type.to_string(), data });
    }

    /// Adds a manifest entry for an embedded object's directory (`Object 1/`).
    pub fn add_directory(&mut self, path: &str, media_type: &str) {
        self.directories.push((path.to_string(), media_type.to_string()));
    }

    /// Adds every picture of `pool`.
    pub fn add_pictures(&mut self, pool: &ImagePool) {
        for p in pool.pictures() {
            self.add(&p.path, p.media_type, p.data.clone());
        }
    }

    fn manifest(&self) -> Result<String, String> {
        let mut x = Xml::new();
        x.open("manifest:manifest");
        x.attr("xmlns:manifest", "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0");
        x.attr("manifest:version", ODF_VERSION);
        let mut entry = |path: &str, media_type: &str| {
            x.open("manifest:file-entry").attr("manifest:full-path", path).attr("manifest:media-type", media_type);
            x.close();
        };
        entry("/", &self.mimetype);
        for (path, media_type) in &self.directories {
            entry(path, media_type);
        }
        for p in &self.parts {
            entry(&p.path, &p.media_type);
        }
        x.close();
        x.finish()
    }

    /// The package bytes.
    pub fn finish(self) -> Result<Vec<u8>, String> {
        let manifest = self.manifest()?;
        let mut zip = ZipWriter::new(Cursor::new(Vec::new()));
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        let deflated = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
        let err = |e: &dyn std::fmt::Display| format!("cannot write the package: {e}");
        zip.start_file("mimetype", stored).map_err(|e| err(&e))?;
        zip.write_all(self.mimetype.as_bytes()).map_err(|e| err(&e))?;
        for p in &self.parts {
            zip.start_file(&p.path, deflated).map_err(|e| err(&e))?;
            zip.write_all(&p.data).map_err(|e| err(&e))?;
        }
        zip.start_file("META-INF/manifest.xml", deflated).map_err(|e| err(&e))?;
        zip.write_all(manifest.as_bytes()).map_err(|e| err(&e))?;
        Ok(zip.finish().map_err(|e| err(&e))?.into_inner())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Read;

    #[test]
    fn mimetype_is_first_and_stored() {
        let mut p = Package::new("application/vnd.oasis.opendocument.spreadsheet");
        p.add("content.xml", "text/xml", b"<a/>".to_vec());
        p.add("Pictures/a.png", "image/png", vec![1, 2, 3]);
        p.add_directory("Object 1/", "application/vnd.oasis.opendocument.chart");
        let bytes = p.finish().unwrap();
        let mut zip = zip::ZipArchive::new(Cursor::new(bytes)).unwrap();
        assert_eq!(&*zip.by_index(0).unwrap().name().unwrap(), "mimetype");
        {
            let first = zip.by_index(0).unwrap();
            assert_eq!(first.compression(), CompressionMethod::Stored);
            assert_eq!(first.size(), "application/vnd.oasis.opendocument.spreadsheet".len() as u64);
        }
        let mut manifest = String::new();
        zip.by_name("META-INF/manifest.xml").unwrap().read_to_string(&mut manifest).unwrap();
        assert!(manifest.contains("manifest:full-path=\"/\" manifest:media-type=\"application/vnd.oasis.opendocument.spreadsheet\""), "{manifest}");
        for path in ["content.xml", "Pictures/a.png", "Object 1/"] {
            assert!(manifest.contains(&format!("manifest:full-path=\"{path}\"")), "{path} missing: {manifest}");
        }
        assert!(manifest.contains("xmlns:manifest="));
    }
}
