//! Emacs dynamic module for EPUB: `office-reader-epub-dyn-*` functions.
//!
//! Paths exchanged with Lisp are archive paths ("EPUB/text/ch001.xhtml").
//! Spine indices are 0-based. Errors signal `rust-error`.
//!
//! CFI design: `chapter-annotated` returns the chapter XHTML with every text
//! piece wrapped in `<span data-cfi-node="K">` plus the list of pieces
//! `(PATH CHUNK-OFFSET TEXT)`; Lisp's shr handler for `span` keeps K (or the
//! piece itself) as a text property. A buffer position inside piece K at
//! character I becomes a CFI with `(cfi-make DOC SPINE PATH (+ CHUNK-OFFSET
//! I))`. `cfi-resolve` returns `(SPINE . OFFSET)` where OFFSET counts
//! characters over the pieces' TEXT in order, so Lisp finds the piece by
//! summing lengths. See `cfi.rs` for the indexing rules.

pub mod book;
pub mod cfi;
pub mod chapter;
pub mod convert;
pub mod drm;
pub mod href;
pub mod relink;
pub mod seed;
pub mod store;
pub mod validate;
pub mod xml;

use book::{Book, TocNode};
use emacs::{Env, IntoLisp, Result, Value, defun};
use office_common::lisp::{list, unibyte};
use office_common::{guard, with_mut, with_ref};
use std::cell::RefCell;
use std::path::Path;

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-epub-dyn")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

type Doc = RefCell<Book>;

/// The session behind a handle returned by `open`.
fn handle(doc: Value<'_>) -> Result<&Doc> {
    doc.into_rust()
}

fn kw<'e>(env: &'e Env, name: &str) -> Result<Value<'e>> {
    env.intern(&format!(":{name}"))
}

fn nil(env: &Env) -> Result<Value<'_>> {
    env.intern("nil")
}

fn opt_string<'e>(env: &'e Env, s: Option<&str>) -> Result<Value<'e>> {
    match s {
        Some(s) => s.into_lisp(env),
        None => nil(env),
    }
}

fn strings<'e>(env: &'e Env, items: &[String]) -> Result<Value<'e>> {
    let values = items.iter().map(|s| s.into_lisp(env)).collect::<Result<Vec<_>>>()?;
    list(env, values)
}

fn bool_value(env: &Env, b: bool) -> Result<Value<'_>> {
    env.intern(if b { "t" } else { "nil" })
}

/// Decode standard base64 (as produced by `base64-encode-string`).
pub(crate) fn base64_decode(text: &str) -> std::result::Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(text.len() / 4 * 3);
    let (mut acc, mut bits) = (0u32, 0u32);
    for c in text.bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            b'=' | b'\n' | b'\r' | b' ' | b'\t' => continue,
            _ => return Err(format!("invalid base64 byte {c:#x}")),
        };
        acc = (acc << 6) | u32::from(v);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
            acc &= (1 << bits) - 1;
        }
    }
    Ok(out)
}

/// Bytes of a Lisp string: multibyte strings as UTF-8, unibyte strings raw.
fn string_bytes(env: &Env, data: Value<'_>) -> Result<Vec<u8>> {
    if env.call("multibyte-string-p", [data])?.is_not_nil() {
        return Ok(data.into_rust::<String>()?.into_bytes());
    }
    let encoded: String = env.call("base64-encode-string", (data, env.intern("t")?))?.into_rust()?;
    guard(|| base64_decode(&encoded))
}

/// Open the EPUB, MOBI, AZW3 or FB2 file PATH and return a document handle.
#[defun(user_ptr)]
fn open(path: String) -> Result<Book> {
    guard(|| Book::open(Path::new(&path)))
}

/// The message refusing the book at PATH by name (DRM of any scheme, KFX, Topaz, a Kindle
/// print replica), else nil.  DRM is never removed.
#[defun]
fn refusal<'e>(env: &'e Env, path: String) -> Result<Value<'e>> {
    let message = guard(|| drm::refusal(Path::new(&path)))?;
    opt_string(env, message.as_deref())
}

/// The format DOC was read from: "epub", "mobi", "azw3" or "fb2".  Anything but "epub" is read-only
/// until it is saved as an EPUB.
#[defun]
fn origin(doc: Value<'_>) -> Result<String> {
    with_ref(handle(doc)?, |b| Ok(b.origin().name().to_string()))
}

/// The strings of the Lisp list LIST.
fn string_list(env: &Env, list: Value<'_>) -> Result<Vec<String>> {
    let mut out = Vec::new();
    let mut rest = list;
    while rest.is_not_nil() {
        out.push(env.call("car", [rest])?.into_rust::<String>()?);
        rest = env.call("cdr", [rest])?;
    }
    Ok(out)
}

/// A new book: TITLE, LANGUAGE and IDENTIFIER strings, CREATORS a list of
/// strings, CHAPTERS a list of complete XHTML documents (spine order, files
/// `EPUB/text/chapter-N.xhtml`), NAV-LIST the `<ol>` of the table of contents
/// (links `text/chapter-N.xhtml#ID`) and STYLESHEET the text of
/// `EPUB/style.css`.  VERSION is \"2.0\" or \"3.0\"; a 2.0 book has an NCX
/// instead of the navigation document and NAV-LIST is then the content of the
/// NCX `<navMap>`.  Return a document handle; `save` writes it.
#[defun(user_ptr)]
fn new(
    env: &Env,
    title: String,
    language: String,
    identifier: String,
    creators: Value<'_>,
    chapters: Value<'_>,
    nav_list: String,
    stylesheet: String,
    version: String,
) -> Result<Book> {
    let creators = string_list(env, creators)?;
    let chapters = string_list(env, chapters)?;
    guard(|| {
        let bytes = seed::build(&seed::Seed { version, title, language, identifier, creators, chapters, nav_list, stylesheet })?;
        Book::from_bytes(bytes)
    })
}

/// Dublin Core metadata of DOC as a plist.
/// Keys are `:version', `:unique-identifier' (strings) and one keyword per
/// Dublin Core element present (`:title', `:creator', …), each mapped to
/// the list of its values in document order.
#[defun]
fn metadata<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    let md = with_ref(handle(doc)?, |b| Ok(b.metadata()))?;
    let mut items = vec![kw(env, "version")?, md.version.into_lisp(env)?];
    items.push(kw(env, "unique-identifier")?);
    items.push(opt_string(env, md.unique_identifier.as_deref())?);
    for (key, values) in &md.elements {
        items.push(kw(env, key)?);
        items.push(strings(env, values)?);
    }
    list(env, items)
}

/// Spine of DOC: a list of (:idref ID :href PATH :linear BOOL :properties LIST).
#[defun]
fn spine<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    let spine = with_ref(handle(doc)?, |b| Ok(b.spine()))?;
    let mut items = Vec::with_capacity(spine.len());
    for s in &spine {
        items.push(list(
            env,
            vec![
                kw(env, "idref")?,
                s.idref.as_str().into_lisp(env)?,
                kw(env, "href")?,
                opt_string(env, s.href.as_deref())?,
                kw(env, "linear")?,
                bool_value(env, s.linear)?,
                kw(env, "properties")?,
                strings(env, &s.properties)?,
            ],
        )?);
    }
    list(env, items)
}

fn toc_value<'e>(env: &'e Env, nodes: &[TocNode]) -> Result<Value<'e>> {
    let mut items = Vec::with_capacity(nodes.len());
    for n in nodes {
        items.push(list(
            env,
            vec![
                kw(env, "label")?,
                n.label.as_str().into_lisp(env)?,
                kw(env, "href")?,
                opt_string(env, n.href.as_deref())?,
                kw(env, "fragment")?,
                opt_string(env, n.fragment.as_deref())?,
                kw(env, "spine")?,
                match n.spine {
                    Some(i) => (i as i64).into_lisp(env)?,
                    None => nil(env)?,
                },
                kw(env, "children")?,
                toc_value(env, &n.children)?,
            ],
        )?);
    }
    list(env, items)
}

/// Table of contents of DOC (EPUB 3 nav, else NCX): a list of
/// (:label S :href PATH :fragment F :spine INDEX :children LIST).
#[defun]
fn toc<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    let toc = with_ref(handle(doc)?, |b| Ok(b.toc()))?;
    toc_value(env, &toc)
}

/// Rendition properties of DOC as a plist of symbols:
/// (:layout pre-paginated|reflowable :spread S :orientation S :flow S).
#[defun]
fn rendition<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    let r = with_ref(handle(doc)?, |b| Ok(b.rendition()))?;
    list(
        env,
        vec![
            kw(env, "layout")?,
            env.intern(&r.layout)?,
            kw(env, "spread")?,
            env.intern(&r.spread)?,
            kw(env, "orientation")?,
            env.intern(&r.orientation)?,
            kw(env, "flow")?,
            env.intern(&r.flow)?,
        ],
    )
}

/// XHTML source of spine item INDEX of DOC.
#[defun]
fn chapter_xhtml(doc: Value<'_>, index: usize) -> Result<String> {
    with_ref(handle(doc)?, |b| b.chapter_xhtml(index))
}

/// Spine item INDEX of DOC prepared for position mapping: (XHTML . NODES).
/// XHTML wraps every text piece in <span data-cfi-node="K">; NODES lists
/// the pieces as (PATH CHUNK-OFFSET TEXT), K indexing this list. Pieces are
/// the non-blank text nodes under <body> outside script/style/svg/math.
#[defun]
fn chapter_annotated<'e>(env: &'e Env, doc: Value<'_>, index: usize) -> Result<Value<'e>> {
    let (xhtml, nodes) = with_ref(handle(doc)?, |b| b.chapter_annotated(index))?;
    let mut items = Vec::with_capacity(nodes.len());
    for n in &nodes {
        items.push(list(
            env,
            vec![n.path.as_str().into_lisp(env)?, (n.chunk_offset as i64).into_lisp(env)?, n.text.as_str().into_lisp(env)?],
        )?);
    }
    env.cons(xhtml, list(env, items)?)
}

/// Bytes of file HREF in DOC as a unibyte string. HREF is an archive path,
/// or, when BASE is non-nil, a reference relative to the archive path BASE
/// (pass nil for none).
#[defun]
fn resource<'e>(env: &'e Env, doc: Value<'_>, href: String, base: Option<String>) -> Result<Value<'e>> {
    let bytes = with_ref(handle(doc)?, |b| b.resource(&href, base.as_deref()))?;
    unibyte(env, &bytes)
}

/// Resolve CFI in DOC to (SPINE-INDEX . OFFSET); OFFSET counts characters
/// over the TEXT of `chapter-annotated' NODES in order.
#[defun]
fn cfi_resolve<'e>(env: &'e Env, doc: Value<'_>, cfi: String) -> Result<Value<'e>> {
    let (index, offset) = with_ref(handle(doc)?, |b| b.cfi_resolve(&cfi))?;
    env.cons(index as i64, offset as i64)
}

/// CFI string for spine item INDEX, node PATH (from `chapter-annotated')
/// and character OFFSET within that text chunk.
#[defun]
fn cfi_make(doc: Value<'_>, index: usize, path: String, offset: usize) -> Result<String> {
    with_ref(handle(doc)?, |b| b.cfi_make(index, &path, offset))
}

/// Replace the XHTML of spine item INDEX of DOC; it must be well-formed.
#[defun]
fn set_chapter(doc: Value<'_>, index: usize, xhtml: String) -> Result<()> {
    with_mut(handle(doc)?, |b| b.set_chapter(index, &xhtml))
}

/// Set Dublin Core metadata from PLIST: each key (`:title', `:creator', …)
/// maps to a string, a list of strings, or nil to remove the element.
#[defun]
fn set_metadata(env: &Env, doc: Value<'_>, plist: Value<'_>) -> Result<()> {
    let mut changes = Vec::new();
    let mut rest = plist;
    while rest.is_not_nil() {
        let key: Value = env.call("car", [rest])?;
        let value: Value = env.call("cadr", [rest])?;
        rest = env.call("cddr", [rest])?;
        let name: String = env.call("symbol-name", [key])?.into_rust()?;
        let name = name.strip_prefix(':').unwrap_or(&name).to_string();
        let values = if !value.is_not_nil() {
            Vec::new()
        } else if env.call("stringp", [value])?.is_not_nil() {
            vec![value.into_rust::<String>()?]
        } else {
            let mut out = Vec::new();
            let mut items = value;
            while items.is_not_nil() {
                out.push(env.call("car", [items])?.into_rust::<String>()?);
                items = env.call("cdr", [items])?;
            }
            out
        };
        changes.push((name, values));
    }
    with_mut(handle(doc)?, |b| b.set_metadata(&changes))
}

/// Set whether spine item INDEX of DOC is linear, and its spine properties
/// (a list of strings such as "page-spread-left").
#[defun]
fn set_spine_item(env: &Env, doc: Value<'_>, index: usize, linear: Value<'_>, properties: Value<'_>) -> Result<()> {
    let properties = string_list(env, properties)?;
    with_mut(handle(doc)?, |b| b.set_spine_item(index, linear.is_not_nil(), &properties))
}

/// Archive paths of the images the manifest of DOC lists.
#[defun]
fn images<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    let images = with_ref(handle(doc)?, |b| b.images())?;
    strings(env, &images)
}

/// Archive path of the cover image of DOC, or nil.
#[defun]
fn cover<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    let cover = with_ref(handle(doc)?, |b| b.cover())?;
    opt_string(env, cover.as_deref())
}

/// Make the image at archive path PATH the cover of DOC; nil removes the cover.
#[defun]
fn set_cover(doc: Value<'_>, path: Value<'_>) -> Result<()> {
    let path: Option<String> = if path.is_not_nil() { Some(path.into_rust()?) } else { None };
    with_mut(handle(doc)?, |b| b.set_cover(path.as_deref()))
}

/// Split spine item INDEX of DOC at byte OFFSET of its XHTML (UTF-8, as
/// returned by `chapter-xhtml'); return the spine index of the second part.
/// Spine, manifest, nav, NCX and links are updated.
#[defun]
fn split_chapter(doc: Value<'_>, index: usize, offset: usize) -> Result<usize> {
    with_mut(handle(doc)?, |b| b.split_chapter(index, offset))
}

/// Append spine item INDEX+1 of DOC to item INDEX and remove it; links to
/// it (nav, NCX, other chapters) now point into the merged file.
#[defun]
fn merge_chapters(doc: Value<'_>, index: usize) -> Result<()> {
    with_mut(handle(doc)?, |b| b.merge_chapters(index))
}

/// Add file HREF (archive path) with MEDIA-TYPE and DATA (a unibyte string
/// of bytes, or a multibyte string stored as UTF-8) to DOC's manifest; when
/// SPINE-INDEX is non-nil, insert it into the spine there. Return the
/// manifest id.
#[defun]
fn add_resource(
    env: &Env,
    doc: Value<'_>,
    href: String,
    media_type: String,
    data: Value<'_>,
    spine_index: Option<usize>,
) -> Result<String> {
    let bytes = string_bytes(env, data)?;
    with_mut(handle(doc)?, |b| b.add_resource(&href, &media_type, bytes, spine_index))
}

/// Remove file HREF from DOC, its manifest item and spine entries.
#[defun]
fn remove_resource(doc: Value<'_>, href: String) -> Result<()> {
    with_mut(handle(doc)?, |b| b.remove_resource(&href))
}

/// Rename file OLD to NEW in DOC, updating the manifest and all references.
#[defun]
fn rename_resource(doc: Value<'_>, old: String, new: String) -> Result<()> {
    with_mut(handle(doc)?, |b| b.rename_resource(&old, &new))
}

/// Check DOC: well-formedness, manifest/spine consistency, references, and
/// epubcheck when it is on PATH. Return a list of plists
/// (:severity error|warning|info :file PATH :line N :column N :message S
///  :source office-reader|epubcheck).
#[defun]
fn validate<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    let epubcheck = validate::find_epubcheck();
    let findings = with_ref(handle(doc)?, |b| b.validate(epubcheck.as_deref()))?;
    let number = |n: Option<usize>| match n {
        Some(n) => (n as i64).into_lisp(env),
        None => nil(env),
    };
    let mut items = Vec::with_capacity(findings.len());
    for f in &findings {
        items.push(list(
            env,
            vec![
                kw(env, "severity")?,
                env.intern(f.severity.as_str())?,
                kw(env, "file")?,
                f.file.as_str().into_lisp(env)?,
                kw(env, "line")?,
                number(f.line)?,
                kw(env, "column")?,
                number(f.column)?,
                kw(env, "message")?,
                f.message.as_str().into_lisp(env)?,
                kw(env, "source")?,
                env.intern(f.source)?,
            ],
        )?);
    }
    list(env, items)
}

/// Save DOC atomically to PATH; untouched files are copied byte for byte.
#[defun]
fn save(doc: Value<'_>, path: String) -> Result<()> {
    with_mut(handle(doc)?, |b| b.save(Path::new(&path)))
}

/// Take back the newest structural edit (metadata, split, merge, resources) of DOC; return its
/// label.
#[defun]
fn undo(doc: Value<'_>) -> Result<String> {
    with_mut(handle(doc)?, |b| b.undo())
}

/// Bring back the structural edit of DOC that was last undone; return its label.
#[defun]
fn redo(doc: Value<'_>) -> Result<String> {
    with_mut(handle(doc)?, |b| b.redo())
}

/// Labels of the structural edits of DOC that can be undone, newest first.
#[defun]
fn undo_labels<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    strings(env, &with_ref(handle(doc)?, |b| Ok(b.undo_labels()))?)
}

/// Labels of the structural edits of DOC that can be redone, newest first.
#[defun]
fn redo_labels<'e>(env: &'e Env, doc: Value<'_>) -> Result<Value<'e>> {
    strings(env, &with_ref(handle(doc)?, |b| Ok(b.redo_labels()))?)
}

/// Non-nil when DOC has edits since it was opened or saved.
#[defun]
fn modified_p(doc: Value<'_>) -> Result<bool> {
    with_ref(handle(doc)?, |b| Ok(b.modified()))
}

#[cfg(test)]
mod tests {
    use super::base64_decode;

    #[test]
    fn base64_round_trips_binary() {
        assert_eq!(base64_decode("iVBORw0KGgo=").unwrap(), b"\x89PNG\r\n\x1a\n");
        assert_eq!(base64_decode("7ZWc6riA").unwrap(), "한글".as_bytes());
        assert!(base64_decode("a*b").is_err());
    }
}
