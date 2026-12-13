//! MOBI, PRC and AZW3 (KF8) books become EPUBs through boko; its chapters
//! are then repaired into XHTML, links to anchors the conversion lost point
//! at their chapter instead, and the table of contents is cleaned.

use super::{toc, xhtml};
use crate::href;
use crate::store::Store;
use crate::xml::Document;
use boko::export::{EpubExporter, Exporter};
use office_common::kindle::{self, Format, Sniff};
use std::collections::{HashMap, HashSet};
use std::io::Cursor;

fn is_markup(name: &str) -> bool {
    name.ends_with(".xhtml") || name.ends_with(".html") || name.ends_with(".htm")
}

/// The EPUB made from the Kindle book `bytes`, which `sniff` identified.
pub fn to_epub(bytes: &[u8], sniff: &Sniff) -> Result<Vec<u8>, String> {
    let format = match sniff.format {
        Format::Mobi => boko::Format::Mobi,
        Format::Azw3 => boko::Format::Azw3,
        _ => return Err("not a MOBI or AZW3 book".to_string()),
    };
    let book = boko::Book::from_bytes(bytes, format).map_err(|e| match e {
        boko::Error::DrmProtected(_) => kindle::drm_message("Mobipocket encryption"),
        other => format!("cannot read the Kindle book: {other}"),
    })?;
    let mut epub = Cursor::new(Vec::new());
    EpubExporter::new().export(&book, &mut epub).map_err(|e| format!("cannot convert the Kindle book to EPUB: {e}"))?;
    tidy(epub.into_inner())
}

/// The ids and names each chapter defines, by archive path.
fn anchors(store: &Store, chapters: &[String]) -> Result<HashMap<String, HashSet<String>>, String> {
    let mut out = HashMap::new();
    for path in chapters {
        let doc = Document::parse(&store.read_string(path)?).map_err(|e| format!("{path}: {}", e.message))?;
        let ids = doc
            .elements()
            .into_iter()
            .flat_map(|n| [doc.attr(n, "id"), doc.attr(n, "name")])
            .flatten()
            .collect();
        out.insert(path.clone(), ids);
    }
    Ok(out)
}

/// Point every link of `doc_path` whose anchor is missing at the target chapter; true if any changed.
fn relink(doc: &mut Document, doc_path: &str, known: &HashMap<String, HashSet<String>>) -> bool {
    let mut changed = false;
    for node in doc.elements() {
        if doc.local(node) != "a" {
            continue;
        }
        let Some(link) = doc.attr(node, "href") else { continue };
        let Some((target, Some(fragment))) = href::resolve(doc_path, &link) else { continue };
        if known.get(&target).is_some_and(|ids| !ids.contains(&fragment)) {
            doc.set_attr(node, "href", &href::reference(doc_path, &target, None));
            changed = true;
        }
    }
    changed
}

fn tidy(epub: Vec<u8>) -> Result<Vec<u8>, String> {
    let mut store = Store::new(epub.into())?;
    let chapters: Vec<String> = store.names().filter(|n| is_markup(n) && !n.ends_with("nav.xhtml")).map(String::from).collect();
    for path in &chapters {
        let src = store.read_string(path)?;
        let fixed = xhtml::well_formed(&src);
        if fixed != src {
            store.put(path, fixed.into_bytes());
        }
    }
    let known = anchors(&store, &chapters)?;
    for path in &chapters {
        let src = store.read_string(path)?;
        let mut doc = Document::parse(&src).map_err(|e| format!("{path}: {}", e.message))?;
        if relink(&mut doc, path, &known) {
            store.put(path, doc.serialize().into_bytes());
        }
    }
    tidy_toc(&mut store, &known)?;
    store.to_bytes()
}

fn tidy_toc(store: &mut Store, known: &HashMap<String, HashSet<String>>) -> Result<(), String> {
    let Some(nav_path) = store.names().find(|n| n.ends_with("nav.xhtml")).map(String::from) else { return Ok(()) };
    let nav = store.read_string(&nav_path)?;
    let exists = |target: &str| match href::resolve(&nav_path, target) {
        Some((path, Some(fragment))) => known.get(&path).is_some_and(|ids| ids.contains(&fragment)),
        Some((path, None)) => known.contains_key(&path),
        None => true,
    };
    let entries = toc::clean(toc::parse_nav(&nav)?, &exists);
    let title = Document::parse(&nav)
        .ok()
        .and_then(|d| d.elements().into_iter().find(|&n| d.local(n) == "title").map(|n| d.text_content(n)))
        .unwrap_or_default();
    store.put(&nav_path, toc::render_nav(&title, &entries).into_bytes());
    let ncx_path = store.names().find(|n| n.ends_with(".ncx")).map(String::from);
    if let Some(ncx_path) = ncx_path {
        let ncx = store.read_string(&ncx_path)?;
        store.put(&ncx_path, toc::render_ncx(&ncx, &entries).into_bytes());
    }
    Ok(())
}
