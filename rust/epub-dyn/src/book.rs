//! An opened EPUB: rbook for the package model, the raw-copy store for
//! content and saving, and source-level edits of the package files.
//!
//! Every edit runs in a transaction: the entry list is snapshotted, the
//! edit applied, and rbook re-reads the package when a package file (OPF,
//! nav, NCX, container) changed; any failure restores the snapshot.

use crate::chapter;
use crate::convert::{self, Converted, Origin};
use crate::drm;
use crate::cfi::{self, Cfi};
use crate::href;
use crate::relink::{self, LinkMap, Target};
use crate::store::{Bytes, Entry, Source, Store};
use crate::validate::{self, Finding};
use crate::xml::{Document, NodeId, strip_bom};
use rbook::Epub;
use std::collections::HashMap;
use std::io::Cursor;
use std::path::{Path, PathBuf};

pub const CONTAINER: &str = "META-INF/container.xml";
const APPLE_OPTIONS: &str = "META-INF/com.apple.ibooks.display-options.xml";
pub const XHTML: &str = "application/xhtml+xml";
pub const NCX: &str = "application/x-dtbncx+xml";
pub const SVG: &str = "image/svg+xml";
pub const CSS: &str = "text/css";

/// The fifteen Dublin Core elements `set-metadata` accepts.
pub const DUBLIN_CORE: [&str; 15] = [
    "contributor", "coverage", "creator", "date", "description", "format", "identifier", "language",
    "publisher", "relation", "rights", "source", "subject", "title", "type",
];
pub const REQUIRED: [&str; 3] = ["identifier", "title", "language"];
const DC_NS: &str = "http://purl.org/dc/elements/1.1/";

#[derive(Debug, Clone, PartialEq)]
pub struct SpineItem {
    pub idref: String,
    pub href: Option<String>,
    pub linear: bool,
    pub properties: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TocNode {
    pub label: String,
    pub href: Option<String>,
    pub fragment: Option<String>,
    pub spine: Option<usize>,
    pub children: Vec<TocNode>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Rendition {
    pub layout: String,
    pub spread: String,
    pub orientation: String,
    pub flow: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Metadata {
    pub version: String,
    pub unique_identifier: Option<String>,
    /// Dublin Core element name -> values in document order.
    pub elements: Vec<(String, Vec<String>)>,
}

/// One text piece of `chapter-annotated`: CFI node path, characters of
/// its chunk before it, and its text.
#[derive(Debug, Clone, PartialEq)]
pub struct AnnotatedNode {
    pub path: String,
    pub chunk_offset: usize,
    pub text: String,
}

/// A manifest `<item>` of the package document.
#[derive(Debug, Clone)]
pub struct Item {
    pub node: NodeId,
    pub id: String,
    pub path: String,
    pub media_type: String,
    pub properties: String,
}

/// One step of the structural history: the archive entries as they were before it.
struct Step {
    label: String,
    entries: Vec<Entry>,
}

pub struct Book {
    origin: Origin,
    /// The file the book was opened from, when it was opened from one.
    source: Option<PathBuf>,
    store: Store,
    epub: Epub,
    opf_path: String,
    modified: bool,
    undo: Vec<Step>,
    redo: Vec<Step>,
}

/// Archive path of an rbook href ("/EPUB/a%20b.xhtml?q=1#f" -> "EPUB/a b.xhtml"); a literal
/// "?" or "#" in a file name is percent-encoded, so the first one starts the query or fragment.
fn archive_path(rbook_href: &str) -> String {
    let path = rbook_href.split(['#', '?']).next().unwrap_or("");
    href::percent_decode(path.trim_start_matches('/'))
}

fn normalize(path: &str) -> String {
    href::join("", path)
}

fn read_epub(bytes: Bytes) -> Result<Epub, String> {
    Epub::read(Cursor::new(bytes)).map_err(|e| format!("cannot read the EPUB package: {e}"))
}

fn parse_doc(path: &str, src: &str) -> Result<Document, String> {
    Document::parse(src).map_err(|e| format!("{path}:{}", e.describe(src)))
}

pub fn package_items(opf: &Document, opf_path: &str) -> Vec<Item> {
    let Some(manifest) = opf.child_by_local(opf.root, "manifest") else { return Vec::new() };
    opf.element_children(manifest)
        .into_iter()
        .filter(|&n| opf.local(n) == "item")
        .map(|n| Item {
            node: n,
            id: opf.attr(n, "id").unwrap_or_default(),
            path: opf
                .attr(n, "href")
                .and_then(|h| href::resolve(opf_path, &h))
                .map(|(p, _)| p)
                .unwrap_or_default(),
            media_type: opf.attr(n, "media-type").unwrap_or_default(),
            properties: opf.attr(n, "properties").unwrap_or_default(),
        })
        .collect()
}

pub fn itemrefs(opf: &Document) -> Vec<NodeId> {
    opf.child_by_local(opf.root, "spine")
        .map(|s| opf.element_children(s).into_iter().filter(|&n| opf.local(n) == "itemref").collect())
        .unwrap_or_default()
}

fn is_markup(media_type: &str) -> bool {
    matches!(media_type, XHTML | NCX | SVG)
}

impl Book {
    pub fn open(path: &Path) -> Result<Book, String> {
        let bytes = std::fs::read(path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
        let mut book = Book::from_bytes(bytes)?;
        book.source = Some(path.to_path_buf());
        Ok(book)
    }

    /// Open a book held in memory; MOBI, AZW3 and FB2 are converted to EPUB first.
    pub fn from_bytes(bytes: Vec<u8>) -> Result<Book, String> {
        let Converted { epub, origin } = convert::to_epub(bytes)?;
        let data: Bytes = epub.into();
        let store = Store::new(data.clone())?;
        if let Some(drm) = drm::detect(&store) {
            return Err(drm.message());
        }
        let epub = read_epub(data)?;
        let opf_path = archive_path(epub.package().location().as_str());
        Ok(Book { origin, source: None, store, epub, opf_path, modified: false, undo: Vec::new(), redo: Vec::new() })
    }

    /// The format the book was read from; anything but EPUB is read-only.
    pub fn origin(&self) -> Origin {
        self.origin
    }

    pub fn store(&self) -> &Store {
        &self.store
    }

    pub fn opf_path(&self) -> &str {
        &self.opf_path
    }

    pub fn modified(&self) -> bool {
        self.modified
    }

    fn opf(&self) -> Result<Document, String> {
        let src = self.store.read_string(&self.opf_path)?;
        parse_doc(&self.opf_path, &src)
    }

    fn put_opf(&mut self, opf: &Document) {
        self.store.put(&self.opf_path.clone(), opf.serialize().into_bytes());
    }

    fn nav_path(&self) -> Option<String> {
        self.epub
            .manifest()
            .iter()
            .find(|m| m.properties().has_property("nav"))
            .map(|m| archive_path(m.href().as_str()))
    }

    fn ncx_path(&self) -> Option<String> {
        self.epub.manifest().iter().find(|m| m.media_type() == NCX).map(|m| archive_path(m.href().as_str()))
    }

    fn package_paths(&self) -> Vec<String> {
        let mut paths = vec![self.opf_path.clone(), CONTAINER.to_string()];
        paths.extend(self.nav_path());
        paths.extend(self.ncx_path());
        paths
    }

    fn reparse(&mut self) -> Result<(), String> {
        let epub = read_epub(self.store.to_bytes()?.into())?;
        self.opf_path = archive_path(epub.package().location().as_str());
        self.epub = epub;
        Ok(())
    }

    /// Run an edit; with a `label` it becomes one step of the structural history (undone with
    /// `undo`). Chapter text edits (`label` is `None`) are the source buffers' own undo.
    fn edit<T>(&mut self, label: Option<&str>, f: impl FnOnce(&mut Book) -> Result<T, String>) -> Result<T, String> {
        let saved = self.store.entries.clone();
        let package = self.package_paths();
        let result = f(self).and_then(|value| {
            let source = |entries: &[crate::store::Entry], name: &str| {
                entries.iter().find(|e| e.name == name).map(|e| match &e.source {
                    Source::Base(i) => (Some(*i), None),
                    Source::Data(d) => (None, Some(d.clone())),
                })
            };
            if package.iter().any(|p| source(&saved, p) != source(&self.store.entries, p)) {
                self.reparse()?;
            }
            Ok(value)
        });
        match result {
            Ok(value) => {
                self.modified = true;
                if let Some(label) = label {
                    self.undo.push(Step { label: label.into(), entries: saved });
                    self.redo.clear();
                }
                Ok(value)
            }
            Err(e) => {
                self.store.entries = saved;
                Err(e)
            }
        }
    }

    // ---------------------------------------------------------------- reading

    pub fn metadata(&self) -> Metadata {
        let md = self.epub.metadata();
        let mut elements: Vec<(String, Vec<String>)> = Vec::new();
        for entry in md.iter().filter(|e| e.kind().is_dublin_core()) {
            let property = entry.property();
            let key = crate::xml::local_name(property.as_str()).to_string();
            let value = entry.value().to_string();
            match elements.iter_mut().find(|(k, _)| *k == key) {
                Some((_, values)) => values.push(value),
                None => elements.push((key, vec![value])),
            }
        }
        let package = self.epub.package();
        let uid = package.unique_identifier();
        Metadata {
            version: package.version_str().to_string(),
            unique_identifier: md.by_id(uid).map(|e| e.value().to_string()),
            elements,
        }
    }

    pub fn spine(&self) -> Vec<SpineItem> {
        self.epub
            .spine()
            .iter()
            .map(|s| SpineItem {
                idref: s.idref().to_string(),
                href: s.manifest_entry().map(|m| archive_path(m.href().as_str())),
                linear: s.is_linear(),
                properties: s.properties().as_str().split_whitespace().map(String::from).collect(),
            })
            .collect()
    }

    pub fn toc(&self) -> Vec<TocNode> {
        let spine: HashMap<String, usize> =
            self.epub.spine().iter().enumerate().map(|(i, s)| (s.idref().to_string(), i)).collect();
        fn walk<'a>(entry: &rbook::epub::toc::EpubTocEntry<'a>, spine: &HashMap<String, usize>) -> Vec<TocNode> {
            entry
                .iter()
                .map(|child| {
                    let raw = child.href().map(|h| h.as_str().to_string());
                    TocNode {
                        label: child.label().to_string(),
                        href: raw.as_deref().map(archive_path),
                        fragment: raw
                            .as_deref()
                            .and_then(|h| h.split_once('#'))
                            .map(|(_, f)| href::percent_decode(f)),
                        spine: child.manifest_entry().and_then(|m| spine.get(m.id()).copied()),
                        children: walk(&child, spine),
                    }
                })
                .collect()
        }
        self.epub.toc().contents().map(|root| walk(&root, &spine)).unwrap_or_default()
    }

    pub fn rendition(&self) -> Rendition {
        let md = self.epub.metadata();
        let property = |name: &str| md.by_property(name).next().map(|e| e.value().trim().to_string());
        let apple_fixed = self.store.read_string(APPLE_OPTIONS).ok().is_some_and(|xml| {
            Document::parse(&xml).is_ok_and(|doc| {
                doc.elements().into_iter().any(|e| {
                    doc.local(e) == "option"
                        && doc.attr(e, "name").as_deref() == Some("fixed-layout")
                        && doc.text_content(e).trim() == "true"
                })
            })
        });
        let layout = property("rendition:layout")
            .unwrap_or_else(|| if apple_fixed { "pre-paginated".into() } else { "reflowable".into() });
        Rendition {
            layout,
            spread: property("rendition:spread").unwrap_or_else(|| "auto".into()),
            orientation: property("rendition:orientation").unwrap_or_else(|| "auto".into()),
            flow: property("rendition:flow").unwrap_or_else(|| "auto".into()),
        }
    }

    pub fn chapter_path(&self, index: usize) -> Result<String, String> {
        let entry = self
            .epub
            .spine()
            .get(index)
            .ok_or_else(|| format!("spine index {index} is out of range (0..{})", self.epub.spine().len()))?;
        entry
            .manifest_entry()
            .map(|m| archive_path(m.href().as_str()))
            .ok_or_else(|| format!("spine item {} has no manifest entry", entry.idref()))
    }

    pub fn chapter_xhtml(&self, index: usize) -> Result<String, String> {
        let path = self.chapter_path(index)?;
        Ok(strip_bom(&self.store.read_string(&path)?).to_string())
    }

    fn chapter_dom(&self, index: usize) -> Result<Document, String> {
        let path = self.chapter_path(index)?;
        parse_doc(&path, &self.chapter_xhtml(index)?)
    }

    /// Chapter XHTML with every text piece wrapped in
    /// `<span data-cfi-node="K">`, K indexing the returned nodes.
    pub fn chapter_annotated(&self, index: usize) -> Result<(String, Vec<AnnotatedNode>), String> {
        let dom = self.chapter_dom(index)?;
        let pieces = cfi::pieces(&dom);
        let wrap: HashMap<NodeId, String> =
            pieces.iter().enumerate().map(|(k, p)| (p.node, format!("<span data-cfi-node=\"{k}\">"))).collect();
        let nodes = pieces
            .into_iter()
            .map(|p| AnnotatedNode { path: p.path, chunk_offset: p.chunk_offset, text: p.text })
            .collect();
        Ok((dom.serialize_with(&wrap), nodes))
    }

    /// Bytes of a file: `reference` is an archive path, or relative to the
    /// archive path `base` when given.
    pub fn resource(&self, reference: &str, base: Option<&str>) -> Result<Vec<u8>, String> {
        let path = match base {
            Some(b) => href::resolve(b, reference)
                .map(|(p, _)| p)
                .ok_or_else(|| format!("external reference: {reference}"))?,
            None => normalize(&href::percent_decode(reference.split('#').next().unwrap_or(""))),
        };
        self.store.read(&path)
    }

    pub fn cfi_resolve(&self, cfi: &str) -> Result<(usize, usize), String> {
        let parsed = Cfi::parse(cfi)?;
        let index = cfi::spine_index(&self.opf()?, &parsed)?;
        if parsed.document.is_empty() {
            return Ok((index, 0));
        }
        let dom = self.chapter_dom(index)?;
        let target = cfi::walk(&dom, dom.root, &parsed.document)?;
        Ok((index, cfi::chapter_offset(&dom, target, parsed.offset)))
    }

    pub fn cfi_make(&self, index: usize, path: &str, char_offset: usize) -> Result<String, String> {
        let dom = self.chapter_dom(index)?;
        cfi::make(&self.opf()?, index, &dom, path, char_offset)
    }

    // ---------------------------------------------------------------- editing

    pub fn set_chapter(&mut self, index: usize, xhtml: &str) -> Result<(), String> {
        let path = self.chapter_path(index)?;
        parse_doc(&path, xhtml)?;
        if self.store.read(&path)? == xhtml.as_bytes() {
            return Ok(());
        }
        self.redo.clear();
        self.edit(None, |book| {
            book.store.put(&path, xhtml.as_bytes().to_vec());
            Ok(())
        })
    }

    /// Set Dublin Core elements: each key gets exactly the given values
    /// (an empty list removes the element).
    pub fn set_metadata(&mut self, changes: &[(String, Vec<String>)]) -> Result<(), String> {
        for (key, values) in changes {
            if !DUBLIN_CORE.contains(&key.as_str()) {
                return Err(format!("not a Dublin Core element: {key}"));
            }
            if values.is_empty() && REQUIRED.contains(&key.as_str()) {
                return Err(format!("dc:{key} is required and cannot be removed"));
            }
        }
        self.edit(Some("Edit metadata"), |book| {
            let mut opf = book.opf()?;
            let metadata = opf.child_by_local(opf.root, "metadata").ok_or("package has no <metadata>")?;
            let prefix = dc_prefix(&opf, metadata);
            let uid = opf.attr(opf.root, "unique-identifier");
            for (key, values) in changes {
                set_dc(&mut opf, metadata, &prefix, key, values, uid.as_deref());
            }
            book.put_opf(&opf);
            Ok(())
        })
    }

    /// Set whether spine item `index` is read in sequence and its spine
    /// `properties` (`page-spread-left`, ...).
    pub fn set_spine_item(&mut self, index: usize, linear: bool, properties: &[String]) -> Result<(), String> {
        self.chapter_path(index)?;
        self.edit(Some("Edit chapter properties"), |book| {
            let mut opf = book.opf()?;
            let itemref = *itemrefs(&opf).get(index).ok_or("spine and package disagree")?;
            if linear {
                opf.remove_attr(itemref, "linear");
            } else {
                opf.set_attr(itemref, "linear", "no");
            }
            if properties.is_empty() {
                opf.remove_attr(itemref, "properties");
            } else {
                opf.set_attr(itemref, "properties", &properties.join(" "));
            }
            book.put_opf(&opf);
            Ok(())
        })
    }

    /// Archive paths of the images the manifest lists.
    pub fn images(&self) -> Result<Vec<String>, String> {
        let opf = self.opf()?;
        Ok(package_items(&opf, &self.opf_path)
            .into_iter()
            .filter(|i| i.media_type.starts_with("image/"))
            .map(|i| i.path)
            .collect())
    }

    /// Archive path of the cover image: the manifest item with the
    /// `cover-image` property, else the item the EPUB 2 `cover` meta names.
    pub fn cover(&self) -> Result<Option<String>, String> {
        let opf = self.opf()?;
        let items = package_items(&opf, &self.opf_path);
        if let Some(item) = items.iter().find(|i| i.properties.split_whitespace().any(|p| p == "cover-image")) {
            return Ok(Some(item.path.clone()));
        }
        let named = opf.child_by_local(opf.root, "metadata").and_then(|metadata| {
            opf.element_children(metadata)
                .into_iter()
                .find(|&m| opf.local(m) == "meta" && opf.attr(m, "name").as_deref() == Some("cover"))
                .and_then(|m| opf.attr(m, "content"))
        });
        Ok(named.and_then(|id| items.iter().find(|i| i.id == id).map(|i| i.path.clone())))
    }

    /// Make the manifest image at `path` the cover (or, with `None`, none),
    /// as the `cover-image` property and the EPUB 2 `cover` meta.
    pub fn set_cover(&mut self, path: Option<&str>) -> Result<(), String> {
        self.edit(Some("Set cover"), |book| {
            let mut opf = book.opf()?;
            let items = package_items(&opf, &book.opf_path);
            let chosen = match path {
                Some(path) => Some(
                    items
                        .iter()
                        .find(|i| i.path == path && i.media_type.starts_with("image/"))
                        .ok_or_else(|| format!("{path} is not an image in the manifest"))?,
                ),
                None => None,
            };
            for item in &items {
                let mut kept: Vec<&str> = item.properties.split_whitespace().filter(|p| *p != "cover-image").collect();
                if chosen.is_some_and(|c| c.node == item.node) {
                    kept.push("cover-image");
                }
                if kept.is_empty() {
                    opf.remove_attr(item.node, "properties");
                } else {
                    opf.set_attr(item.node, "properties", &kept.join(" "));
                }
            }
            let metadata = opf.child_by_local(opf.root, "metadata").ok_or("package has no <metadata>")?;
            let meta = opf
                .element_children(metadata)
                .into_iter()
                .find(|&m| opf.local(m) == "meta" && opf.attr(m, "name").as_deref() == Some("cover"));
            match (meta, chosen) {
                (Some(meta), Some(item)) => opf.set_attr(meta, "content", &item.id),
                (Some(meta), None) => opf.remove_with_indent(meta),
                (None, Some(item)) if opf.attr(opf.root, "version").is_some_and(|v| v.starts_with('2')) => {
                    let meta = opf.new_element("meta", &[("name", "cover"), ("content", &item.id)]);
                    opf.append_indented(metadata, meta);
                }
                (None, _) => {}
            }
            book.put_opf(&opf);
            Ok(())
        })
    }

    fn unused_sibling(&self, path: &str) -> String {
        let (dir, file) = path.rsplit_once('/').map_or(("", path), |(d, f)| (d, f));
        let (stem, ext) = file.rsplit_once('.').map_or((file, ""), |(s, e)| (s, e));
        (1..)
            .map(|n| {
                let name = if ext.is_empty() { format!("{stem}-{n}") } else { format!("{stem}-{n}.{ext}") };
                if dir.is_empty() { name } else { format!("{dir}/{name}") }
            })
            .find(|candidate| !self.store.contains(candidate))
            .unwrap_or_else(|| path.to_string())
    }

    /// Split spine item `index` at byte `offset` of its XHTML; returns the
    /// spine index of the new second half.
    pub fn split_chapter(&mut self, index: usize, offset: usize) -> Result<usize, String> {
        self.edit(Some("Split chapter"), |book| {
            let path = book.chapter_path(index)?;
            if Some(&path) == book.nav_path().as_ref() {
                return Err("the navigation document cannot be split".into());
            }
            let (left, right) = chapter::split(&book.chapter_xhtml(index)?, offset)?;
            let moved = chapter::body_ids(&parse_doc(&path, &right)?);
            let new_path = book.unused_sibling(&path);
            let opf_path = book.opf_path.clone();
            let mut opf = book.opf()?;
            let item = package_items(&opf, &opf_path)
                .into_iter()
                .find(|i| i.path == path)
                .ok_or_else(|| format!("{path} is not in the manifest"))?;
            let itemref = *itemrefs(&opf).get(index).ok_or("spine and package disagree")?;
            let taken = chapter::ids(&opf);
            let new_id = chapter::unique_name(&format!("{}-1", item.id), &taken);
            let item_name = opf.name(item.node).to_string();
            let new_item = opf.new_element(
                &item_name,
                &[("id", &new_id), ("href", &href::relative(&opf_path, &new_path)), ("media-type", &item.media_type)],
            );
            opf.insert_after_indented(item.node, new_item);
            let ref_name = opf.name(itemref).to_string();
            let mut attrs = vec![("idref", new_id.as_str())];
            let linear = opf.attr(itemref, "linear");
            if linear.as_deref() == Some("no") {
                attrs.push(("linear", "no"));
            }
            let new_ref = opf.new_element(&ref_name, &attrs);
            opf.insert_after_indented(itemref, new_ref);
            book.put_opf(&opf);
            book.store.put(&path, left.into_bytes());
            book.store.put(&new_path, right.into_bytes());
            let map = |p: &str, f: Option<&str>| -> Option<Target> {
                (p == path && f.is_some_and(|f| moved.contains(f))).then(|| (new_path.clone(), f.map(String::from)))
            };
            book.relink_all(&map, &HashMap::from([(new_path.clone(), path.clone())]))?;
            Ok(index + 1)
        })
    }

    /// Append spine item `index + 1` to spine item `index` and remove it.
    pub fn merge_chapters(&mut self, index: usize) -> Result<(), String> {
        self.edit(Some("Merge chapters"), |book| {
            let left_path = book.chapter_path(index)?;
            let right_path = book.chapter_path(index + 1)?;
            let nav = book.nav_path();
            if left_path == right_path {
                return Err("both spine items refer to the same file".into());
            }
            if nav.as_ref() == Some(&left_path) || nav.as_ref() == Some(&right_path) {
                return Err("the navigation document cannot be merged".into());
            }
            let mut left = book.chapter_dom(index)?;
            let mut right = book.chapter_dom(index + 1)?;
            let left_body = cfi::body(&left).ok_or_else(|| format!("{left_path} has no <body>"))?;
            let right_body = cfi::body(&right).ok_or_else(|| format!("{right_path} has no <body>"))?;
            let mut taken = chapter::ids(&left);
            taken.extend(chapter::ids(&right));
            let left_ids = chapter::ids(&left);
            let mut renamed: HashMap<String, String> = HashMap::new();
            for el in right.elements() {
                if let Some(id) = right.attr(el, "id").filter(|id| left_ids.contains(id)) {
                    let fresh = chapter::unique_name(&id, &taken);
                    taken.insert(fresh.clone());
                    right.set_attr(el, "id", &fresh);
                    renamed.insert(id, fresh);
                }
            }
            let opf_path = book.opf_path.clone();
            let mut opf = book.opf()?;
            let items = package_items(&opf, &opf_path);
            let right_item = items
                .iter()
                .find(|i| i.path == right_path)
                .ok_or_else(|| format!("{right_path} is not in the manifest"))?
                .clone();
            let anchor = match right.element_children(right_body).first() {
                Some(&first) => Some(match right.attr(first, "id") {
                    Some(id) => id,
                    None => {
                        let id = chapter::unique_name(&right_item.id, &taken);
                        right.set_attr(first, "id", &id);
                        id
                    }
                }),
                None => None,
            };
            let map = |p: &str, f: Option<&str>| -> Option<Target> {
                (p == right_path).then(|| {
                    let fragment = match f {
                        Some(f) => Some(renamed.get(f).cloned().unwrap_or_else(|| f.to_string())),
                        None => anchor.clone(),
                    };
                    (left_path.clone(), fragment)
                })
            };
            relink::relink_dom(&mut right, &left_path, &right_path, &map);
            let content = right.serialize_children(right_body);
            let raw = left.new_raw(&content);
            left.append(left_body, raw);
            book.store.put(&left_path, left.serialize().into_bytes());
            book.store.remove(&right_path)?;
            opf.remove_with_indent(right_item.node);
            for r in itemrefs(&opf) {
                if opf.attr(r, "idref").as_deref() == Some(right_item.id.as_str()) {
                    opf.remove_with_indent(r);
                }
            }
            book.put_opf(&opf);
            book.relink_all(&map, &HashMap::new())
        })
    }

    /// Add a file and its manifest item; with `spine_index`, also insert it
    /// into the spine there. Returns the manifest id.
    pub fn add_resource(
        &mut self,
        path: &str,
        media_type: &str,
        data: Vec<u8>,
        spine_index: Option<usize>,
    ) -> Result<String, String> {
        let path = normalize(path);
        if path.is_empty() {
            return Err("empty resource path".into());
        }
        if self.store.contains(&path) {
            return Err(format!("{path} already exists"));
        }
        self.edit(Some("Add resource"), |book| {
            if is_markup(media_type) {
                let text = std::str::from_utf8(&data).map_err(|e| format!("{path} is not UTF-8: {e}"))?;
                parse_doc(&path, text)?;
            }
            let opf_path = book.opf_path.clone();
            let mut opf = book.opf()?;
            let manifest = opf.child_by_local(opf.root, "manifest").ok_or("package has no <manifest>")?;
            let items = package_items(&opf, &opf_path);
            let item_name = items.first().map_or("item".to_string(), |i| opf.name(i.node).to_string());
            let file = path.rsplit('/').next().unwrap_or(&path);
            let id = chapter::unique_name(file, &chapter::ids(&opf));
            let rel = href::relative(&opf_path, &path);
            let item = opf.new_element(&item_name, &[("id", &id), ("href", &rel), ("media-type", media_type)]);
            opf.append_indented(manifest, item);
            if let Some(at) = spine_index {
                let refs = itemrefs(&opf);
                if at > refs.len() {
                    return Err(format!("spine index {at} is out of range (0..={})", refs.len()));
                }
                let spine = opf.child_by_local(opf.root, "spine").ok_or("package has no <spine>")?;
                let ref_name = refs.first().map_or("itemref".to_string(), |&r| opf.name(r).to_string());
                let itemref = opf.new_element(&ref_name, &[("idref", &id)]);
                match refs.get(at) {
                    Some(&before) => opf.insert_before_indented(before, itemref),
                    None => opf.append_indented(spine, itemref),
                }
            }
            book.put_opf(&opf);
            book.store.put(&path, data);
            Ok(id)
        })
    }

    pub fn remove_resource(&mut self, path: &str) -> Result<(), String> {
        let path = normalize(path);
        let protected = [Some(self.opf_path.clone()), Some(CONTAINER.into()), self.nav_path(), self.ncx_path()];
        if protected.contains(&Some(path.clone())) || path == crate::store::MIMETYPE {
            return Err(format!("{path} is a package file and cannot be removed"));
        }
        self.edit(Some("Remove resource"), |book| {
            book.store.remove(&path)?;
            let opf_path = book.opf_path.clone();
            let mut opf = book.opf()?;
            for item in package_items(&opf, &opf_path).into_iter().filter(|i| i.path == path) {
                opf.remove_with_indent(item.node);
                for r in itemrefs(&opf) {
                    if opf.attr(r, "idref").as_deref() == Some(item.id.as_str()) {
                        opf.remove_with_indent(r);
                    }
                }
            }
            book.put_opf(&opf);
            Ok(())
        })
    }

    /// Rename a file, updating the manifest and every reference to it.
    pub fn rename_resource(&mut self, old: &str, new: &str) -> Result<(), String> {
        let (old, new) = (normalize(old), normalize(new));
        if old == self.opf_path || old == CONTAINER || old == crate::store::MIMETYPE {
            return Err(format!("{old} cannot be renamed"));
        }
        if new.is_empty() || new == crate::store::MIMETYPE || new.starts_with("META-INF/") {
            return Err(format!("{new} is not a valid content path"));
        }
        self.edit(Some("Rename resource"), |book| {
            book.store.rename(&old, &new)?;
            let opf_path = book.opf_path.clone();
            let mut opf = book.opf()?;
            for item in package_items(&opf, &opf_path).into_iter().filter(|i| i.path == old) {
                opf.set_attr(item.node, "href", &href::relative(&opf_path, &new));
            }
            book.put_opf(&opf);
            let map = |p: &str, f: Option<&str>| -> Option<Target> {
                (p == old).then(|| (new.clone(), f.map(String::from)))
            };
            book.relink_all(&map, &HashMap::from([(new.clone(), old.clone())]))
        })
    }

    /// Apply `map` to the references of every manifest document and the
    /// package document. `bases` names documents whose content was written
    /// for another path.
    fn relink_all(&mut self, map: LinkMap, bases: &HashMap<String, String>) -> Result<(), String> {
        let opf_path = self.opf_path.clone();
        let mut opf = self.opf()?;
        for item in package_items(&opf, &opf_path) {
            if !self.store.contains(&item.path) {
                continue;
            }
            let base = bases.get(&item.path).unwrap_or(&item.path);
            if is_markup(&item.media_type) {
                let src = self.store.read_string(&item.path)?;
                let mut dom = Document::parse(&src)
                    .map_err(|e| format!("cannot update links in {}: {}", item.path, e.describe(&src)))?;
                if relink::relink_dom(&mut dom, &item.path, base, map) {
                    self.store.put(&item.path, dom.serialize().into_bytes());
                }
            } else if item.media_type == CSS {
                let css = self.store.read_string(&item.path)?;
                if let Some(new) = relink::relink_css(&css, &item.path, base, map) {
                    self.store.put(&item.path, new.into_bytes());
                }
            }
        }
        if relink::relink_dom(&mut opf, &opf_path, &opf_path, map) {
            self.put_opf(&opf);
        }
        Ok(())
    }

    // ---------------------------------------------------------------- checking and saving

    /// Internal checks, then epubcheck findings when `epubcheck` is given.
    pub fn validate(&self, epubcheck: Option<&Path>) -> Result<Vec<Finding>, String> {
        let mut findings = validate::internal(&self.store, &self.opf_path);
        if let Some(cmd) = epubcheck {
            findings.extend(validate::epubcheck(cmd, &self.store)?);
        }
        Ok(findings)
    }

    /// Labels of the structural steps `undo` can take back, newest first.
    pub fn undo_labels(&self) -> Vec<String> {
        self.undo.iter().rev().map(|s| s.label.clone()).collect()
    }

    /// Labels of the structural steps `redo` can bring back, newest first.
    pub fn redo_labels(&self) -> Vec<String> {
        self.redo.iter().rev().map(|s| s.label.clone()).collect()
    }

    /// Take back the newest structural step; return its label.
    pub fn undo(&mut self) -> Result<String, String> {
        let step = self.undo.pop().ok_or("Nothing to undo")?;
        self.travel(step, true)
    }

    /// Bring back the structural step last undone; return its label.
    pub fn redo(&mut self) -> Result<String, String> {
        let step = self.redo.pop().ok_or("Nothing to redo")?;
        self.travel(step, false)
    }

    /// Swap the archive entries with those of `step`, keeping the current ones as the step that
    /// reverses it (`undone`: on the redo stack, else on the undo stack).
    fn travel(&mut self, step: Step, undone: bool) -> Result<String, String> {
        let current = std::mem::replace(&mut self.store.entries, step.entries.clone());
        if let Err(e) = self.reparse() {
            self.store.entries = current;
            if undone { self.undo.push(step) } else { self.redo.push(step) }
            return Err(e);
        }
        let label = step.label.clone();
        let reverse = Step { label: step.label, entries: current };
        if undone { self.redo.push(reverse) } else { self.undo.push(reverse) }
        self.modified = true;
        Ok(label)
    }

    /// Save atomically to `path` and continue from the saved file.
    pub fn save(&mut self, path: &Path) -> Result<(), String> {
        if !self.origin.writable() {
            let epub_name = path.extension().is_some_and(|e| e.eq_ignore_ascii_case("epub"));
            if self.source.as_deref() == Some(path) || !epub_name {
                return Err(format!(
                    "{} books are read-only; use Save As EPUB to keep a copy (a file ending in .epub)",
                    self.origin.name().to_uppercase()
                ));
            }
        }
        self.store.save(path)?;
        *self = Book::open(path)?;
        Ok(())
    }
}

/// Namespace prefix bound to Dublin Core on `metadata` or the package.
fn dc_prefix(opf: &Document, metadata: NodeId) -> String {
    for el in [metadata, opf.root] {
        if let Some(element) = opf.element(el)
            && let Some(attr) = element.attrs.iter().find(|a| a.key.starts_with("xmlns:") && a.raw == DC_NS)
        {
            return attr.key["xmlns:".len()..].to_string();
        }
    }
    "dc".into()
}

fn set_dc(opf: &mut Document, metadata: NodeId, prefix: &str, key: &str, values: &[String], uid: Option<&str>) {
    let name = format!("{prefix}:{key}");
    let mut existing: Vec<NodeId> =
        opf.element_children(metadata).into_iter().filter(|&e| opf.name(e) == name).collect();
    if let Some(pos) = existing.iter().position(|&e| uid.is_some() && opf.attr(e, "id").as_deref() == uid) {
        let unique = existing.remove(pos);
        existing.insert(0, unique);
    }
    if opf.attr(metadata, &format!("xmlns:{prefix}")).is_none()
        && opf.attr(opf.root, &format!("xmlns:{prefix}")).is_none()
    {
        opf.set_attr(metadata, &format!("xmlns:{prefix}"), DC_NS);
    }
    let mut last = existing.last().copied();
    for i in 0..existing.len().max(values.len()) {
        match (existing.get(i), values.get(i)) {
            (Some(&el), Some(value)) => {
                if opf.text_content(el) != *value {
                    opf.set_text(el, value);
                }
            }
            (Some(&el), None) => {
                if let Some(id) = opf.attr(el, "id") {
                    let target = format!("#{id}");
                    for meta in opf.element_children(metadata) {
                        if opf.attr(meta, "refines").as_deref() == Some(target.as_str()) {
                            opf.remove_with_indent(meta);
                        }
                    }
                }
                opf.remove_with_indent(el);
            }
            (None, Some(value)) => {
                let el = opf.new_element(&name, &[]);
                opf.set_text(el, value);
                match last {
                    Some(prev) => opf.insert_after_indented(prev, el),
                    None => opf.append_indented(metadata, el),
                }
                last = Some(el);
            }
            (None, None) => {}
        }
    }
}
