//! An EPUB 3 package written from parts: what a converter that builds its
//! own chapters (FB2) hands over.

use super::toc::{self, Entry};
use crate::seed::modified_stamp;
use crate::store::EPUB_MIME;
use crate::xml::{escape_attr, escape_text};
use std::io::{Cursor, Write};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

/// One XHTML document of the spine; `name` is relative to `EPUB/text/`.
pub struct Chapter {
    pub name: String,
    pub xhtml: String,
}

/// An image; `name` is relative to `EPUB/images/`.
pub struct Image {
    pub name: String,
    pub media_type: String,
    pub data: Vec<u8>,
}

#[derive(Default)]
pub struct Package {
    pub title: String,
    pub language: String,
    pub identifier: String,
    pub creators: Vec<String>,
    pub contributors: Vec<String>,
    pub subjects: Vec<String>,
    pub description: Option<String>,
    pub publisher: Option<String>,
    pub date: Option<String>,
    /// Series name and the book's number in it.
    pub series: Option<(String, Option<String>)>,
    /// `name` of the cover image.
    pub cover: Option<String>,
    pub chapters: Vec<Chapter>,
    /// Entries link to `text/<chapter>#id` relative to `EPUB/`.
    pub toc: Vec<Entry>,
    pub images: Vec<Image>,
    pub stylesheet: String,
}

const CONTAINER_XML: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">\n\
  <rootfiles>\n\
    <rootfile full-path=\"EPUB/package.opf\" media-type=\"application/oebps-package+xml\"/>\n\
  </rootfiles>\n\
</container>\n";

fn dc(tag: &str, value: &str) -> String {
    format!("    <dc:{tag}>{}</dc:{tag}>\n", escape_text(value))
}

fn opf(p: &Package) -> String {
    let mut meta = String::new();
    meta.push_str(&format!("    <dc:identifier id=\"book-id\">{}</dc:identifier>\n", escape_text(&p.identifier)));
    meta.push_str(&dc("title", &p.title));
    meta.push_str(&dc("language", &p.language));
    p.creators.iter().for_each(|c| meta.push_str(&dc("creator", c)));
    p.contributors.iter().for_each(|c| meta.push_str(&dc("contributor", c)));
    p.subjects.iter().for_each(|c| meta.push_str(&dc("subject", c)));
    if let Some(d) = &p.description {
        meta.push_str(&dc("description", d));
    }
    if let Some(d) = &p.publisher {
        meta.push_str(&dc("publisher", d));
    }
    if let Some(d) = &p.date {
        meta.push_str(&dc("date", d));
    }
    if let Some((name, number)) = &p.series {
        meta.push_str(&format!(
            "    <meta property=\"belongs-to-collection\" id=\"series\">{}</meta>\n    <meta refines=\"#series\" property=\"collection-type\">series</meta>\n",
            escape_text(name)
        ));
        if let Some(n) = number {
            meta.push_str(&format!("    <meta refines=\"#series\" property=\"group-position\">{}</meta>\n", escape_text(n)));
        }
    }
    meta.push_str(&format!("    <meta property=\"dcterms:modified\">{}</meta>\n", modified_stamp()));
    let mut items = String::from(
        "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n    <item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>\n    <item id=\"style\" href=\"style.css\" media-type=\"text/css\"/>\n",
    );
    let mut refs = String::new();
    for (i, c) in p.chapters.iter().enumerate() {
        items.push_str(&format!(
            "    <item id=\"chapter-{i}\" href=\"text/{}\" media-type=\"application/xhtml+xml\"/>\n",
            escape_attr(&c.name)
        ));
        refs.push_str(&format!("    <itemref idref=\"chapter-{i}\"/>\n"));
    }
    for (i, img) in p.images.iter().enumerate() {
        let cover = if p.cover.as_deref() == Some(img.name.as_str()) { " properties=\"cover-image\"" } else { "" };
        items.push_str(&format!(
            "    <item id=\"image-{i}\" href=\"images/{}\" media-type=\"{}\"{cover}/>\n",
            escape_attr(&img.name),
            escape_attr(&img.media_type)
        ));
        if !cover.is_empty() {
            meta.push_str(&format!("    <meta name=\"cover\" content=\"image-{i}\"/>\n"));
        }
    }
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"book-id\" xml:lang=\"{lang}\">\n  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\n{meta}  </metadata>\n  <manifest>\n{items}  </manifest>\n  <spine toc=\"ncx\">\n{refs}  </spine>\n</package>\n",
        lang = escape_attr(&p.language),
    )
}

fn ncx_template(p: &Package) -> String {
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\" xml:lang=\"{lang}\">\n<head>\n<meta name=\"dtb:uid\" content=\"{id}\"/>\n<meta name=\"dtb:depth\" content=\"1\"/>\n<meta name=\"dtb:totalPageCount\" content=\"0\"/>\n<meta name=\"dtb:maxPageNumber\" content=\"0\"/>\n</head>\n<docTitle><text>{title}</text></docTitle>\n<navMap>\n</navMap>\n</ncx>\n",
        lang = escape_attr(&p.language),
        id = escape_attr(&p.identifier),
        title = escape_text(&p.title),
    )
}

/// The archive bytes of `p`.
pub fn write(p: &Package) -> Result<Vec<u8>, String> {
    let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
    let deflated = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
    let mut zw = ZipWriter::new(Cursor::new(Vec::new()));
    let mut put = |name: &str, options: SimpleFileOptions, data: &[u8]| -> Result<(), String> {
        zw.start_file(name, options).map_err(|e| format!("{name}: {e}"))?;
        zw.write_all(data).map_err(|e| format!("{name}: {e}"))
    };
    put("mimetype", stored, EPUB_MIME)?;
    put("META-INF/container.xml", deflated, CONTAINER_XML.as_bytes())?;
    put("EPUB/package.opf", deflated, opf(p).as_bytes())?;
    put("EPUB/nav.xhtml", deflated, toc::render_nav(&p.title, &p.toc).as_bytes())?;
    put("EPUB/toc.ncx", deflated, toc::render_ncx(&ncx_template(p), &p.toc).as_bytes())?;
    put("EPUB/style.css", deflated, p.stylesheet.as_bytes())?;
    for c in &p.chapters {
        put(&format!("EPUB/text/{}", c.name), deflated, c.xhtml.as_bytes())?;
    }
    for img in &p.images {
        put(&format!("EPUB/images/{}", img.name), deflated, &img.data)?;
    }
    Ok(zw.finish().map_err(|e| format!("finishing the archive: {e}"))?.into_inner())
}
