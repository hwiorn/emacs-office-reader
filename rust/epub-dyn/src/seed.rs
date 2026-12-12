//! A new EPUB 3 package built in memory: `new` of the Lisp API starts a
//! book with these files, after which the editing functions apply.

use crate::store::EPUB_MIME;
use crate::xml::{escape_attr, escape_text};
use std::io::{Cursor, Write};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

/// What a new book holds. `chapters` are complete XHTML documents, written
/// to `EPUB/text/chapter-N.xhtml` (N from 1) and spined in order; `nav_list`
/// is the `<ol>` of the table of contents, linking to those files as
/// `text/chapter-N.xhtml#id`.
pub struct Seed {
    pub title: String,
    pub language: String,
    pub identifier: String,
    pub creators: Vec<String>,
    pub chapters: Vec<String>,
    pub nav_list: String,
    pub stylesheet: String,
}

const CONTAINER_XML: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">\n\
  <rootfiles>\n\
    <rootfile full-path=\"EPUB/package.opf\" media-type=\"application/oebps-package+xml\"/>\n\
  </rootfiles>\n\
</container>\n";

fn chapter_name(index: usize) -> String {
    format!("text/chapter-{}.xhtml", index + 1)
}

fn package(seed: &Seed) -> String {
    let creators: String = seed
        .creators
        .iter()
        .map(|c| format!("    <dc:creator>{}</dc:creator>\n", escape_text(c)))
        .collect();
    let items: String = (0..seed.chapters.len())
        .map(|i| {
            format!(
                "    <item id=\"chapter-{}\" href=\"{}\" media-type=\"application/xhtml+xml\"/>\n",
                i + 1,
                chapter_name(i)
            )
        })
        .collect();
    let refs: String = (0..seed.chapters.len()).map(|i| format!("    <itemref idref=\"chapter-{}\"/>\n", i + 1)).collect();
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"book-id\" xml:lang=\"{lang}\">\n\
  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\n\
    <dc:identifier id=\"book-id\">{id}</dc:identifier>\n\
    <dc:title>{title}</dc:title>\n\
    <dc:language>{lang}</dc:language>\n\
{creators}\
    <meta property=\"dcterms:modified\">{modified}</meta>\n\
  </metadata>\n\
  <manifest>\n\
    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n\
    <item id=\"style\" href=\"style.css\" media-type=\"text/css\"/>\n\
{items}\
  </manifest>\n\
  <spine>\n\
{refs}\
  </spine>\n\
</package>\n",
        lang = escape_attr(&seed.language),
        id = escape_text(&seed.identifier),
        title = escape_text(&seed.title),
        modified = modified_stamp(),
    )
}

fn navigation(seed: &Seed) -> String {
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
<!DOCTYPE html>\n\
<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" lang=\"{lang}\" xml:lang=\"{lang}\">\n\
<head><meta charset=\"utf-8\"/><title>{title}</title></head>\n\
<body>\n\
<nav epub:type=\"toc\" id=\"toc\">\n{list}\n</nav>\n\
</body>\n\
</html>\n",
        lang = escape_attr(&seed.language),
        title = escape_text(&seed.title),
        list = seed.nav_list,
    )
}

/// UTC time as `CCYY-MM-DDThh:mm:ssZ`, the form `dcterms:modified` requires.
fn modified_stamp() -> String {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64);
    let (days, rem) = (secs.div_euclid(86_400), secs.rem_euclid(86_400));
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}Z", rem / 3_600, rem % 3_600 / 60, rem % 60)
}

/// The archive bytes of a new book for `seed`.
pub fn build(seed: &Seed) -> Result<Vec<u8>, String> {
    if seed.chapters.is_empty() {
        return Err("a new EPUB needs at least one chapter".into());
    }
    let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
    let deflated = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
    let mut zw = ZipWriter::new(Cursor::new(Vec::new()));
    let mut put = |name: &str, options: SimpleFileOptions, data: &[u8]| -> Result<(), String> {
        zw.start_file(name, options).map_err(|e| format!("{name}: {e}"))?;
        zw.write_all(data).map_err(|e| format!("{name}: {e}"))
    };
    put("mimetype", stored, EPUB_MIME)?;
    put("META-INF/container.xml", deflated, CONTAINER_XML.as_bytes())?;
    put("EPUB/package.opf", deflated, package(seed).as_bytes())?;
    put("EPUB/nav.xhtml", deflated, navigation(seed).as_bytes())?;
    put("EPUB/style.css", deflated, seed.stylesheet.as_bytes())?;
    for (i, xhtml) in seed.chapters.iter().enumerate() {
        put(&format!("EPUB/{}", chapter_name(i)), deflated, xhtml.as_bytes())?;
    }
    Ok(zw.finish().map_err(|e| format!("finishing the archive: {e}"))?.into_inner())
}
