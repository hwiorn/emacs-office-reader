//! Package validation: well-formedness of every markup file, manifest and
//! spine consistency, references, and epubcheck findings when it is
//! installed. Each finding names an archive path and, when known, a
//! 1-based line and column in that file.

use crate::book::{CONTAINER, NCX, REQUIRED, SVG, XHTML, itemrefs, package_items};
use crate::href;
use crate::store::{MIMETYPE, Store};
use crate::xml::{Document, check_entities, line_col};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Severity {
    Error,
    Warning,
    Info,
}

impl Severity {
    pub fn as_str(self) -> &'static str {
        match self {
            Severity::Error => "error",
            Severity::Warning => "warning",
            Severity::Info => "info",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Finding {
    pub severity: Severity,
    pub file: String,
    pub line: Option<usize>,
    pub column: Option<usize>,
    pub message: String,
    /// "office-reader" or "epubcheck".
    pub source: &'static str,
}

const SOURCE: &str = "office-reader";
const ENCRYPTION: &str = "META-INF/encryption.xml";

fn finding(severity: Severity, file: &str, at: Option<(&str, usize)>, message: String) -> Finding {
    let (line, column) = at.map(|(src, offset)| line_col(src, offset)).unzip();
    Finding { severity, file: file.to_string(), line, column, message, source: SOURCE }
}

struct Parsed {
    src: String,
    doc: Document,
}

fn parse_markup(store: &Store, path: &str, out: &mut Vec<Finding>) -> Option<Parsed> {
    let src = match store.read_string(path) {
        Ok(s) => s,
        Err(e) => {
            out.push(finding(Severity::Error, path, None, e));
            return None;
        }
    };
    let text = crate::xml::strip_bom(&src).to_string();
    match Document::parse(&src) {
        Ok(doc) => {
            for e in check_entities(&doc) {
                out.push(finding(Severity::Error, path, Some((&text, e.offset)), e.message));
            }
            Some(Parsed { src: text, doc })
        }
        Err(e) => {
            out.push(finding(Severity::Error, path, Some((&text, e.offset)), format!("not well-formed: {}", e.message)));
            None
        }
    }
}

/// Checks that need no external tool.
pub fn internal(store: &Store, opf_path: &str) -> Vec<Finding> {
    let mut out = Vec::new();
    if !store.mimetype_ok() {
        out.push(finding(
            Severity::Warning,
            MIMETYPE,
            None,
            "mimetype is not the first, stored entry; saving rewrites it".into(),
        ));
    }
    if store.contains(CONTAINER) {
        parse_markup(store, CONTAINER, &mut out);
    } else {
        out.push(finding(Severity::Error, CONTAINER, None, "container.xml is missing".into()));
    }
    let Some(opf) = parse_markup(store, opf_path, &mut out) else { return out };
    let items = package_items(&opf.doc, opf_path);
    let metadata = opf.doc.child_by_local(opf.doc.root, "metadata");
    for name in REQUIRED {
        let present = metadata.is_some_and(|m| opf.doc.element_children(m).into_iter().any(|n| opf.doc.local(n) == name));
        if !present {
            out.push(finding(Severity::Error, opf_path, None, format!("required metadata dc:{name} is missing")));
        }
    }
    let at = |node: usize| Some((opf.src.as_str(), opf.doc.nodes[node].span.0));
    let mut ids = HashSet::new();
    let mut listed = HashSet::new();
    let mut markup: HashMap<String, Parsed> = HashMap::new();
    for item in &items {
        if item.id.is_empty() {
            out.push(finding(Severity::Error, opf_path, at(item.node), "manifest item without id".into()));
        } else if !ids.insert(item.id.clone()) {
            out.push(finding(Severity::Error, opf_path, at(item.node), format!("duplicate manifest id {}", item.id)));
        }
        if item.path.is_empty() {
            let remote = opf.doc.attr(item.node, "href").filter(|h| href::is_external(h));
            out.push(match remote {
                Some(h) => finding(Severity::Warning, opf_path, at(item.node), format!("manifest item {} is a remote resource ({h}); it is not shown", item.id)),
                None => finding(Severity::Error, opf_path, at(item.node), format!("manifest item {} has no href", item.id)),
            });
            continue;
        }
        listed.insert(item.path.clone());
        if !store.contains(&item.path) {
            out.push(finding(
                Severity::Error,
                opf_path,
                at(item.node),
                format!("manifest item {} refers to missing file {}", item.id, item.path),
            ));
            continue;
        }
        if matches!(item.media_type.as_str(), XHTML | NCX | SVG)
            && let Some(parsed) = parse_markup(store, &item.path, &mut out)
        {
            markup.insert(item.path.clone(), parsed);
        }
    }
    check_encryption(store, &mut out);
    let refs = itemrefs(&opf.doc);
    if refs.is_empty() {
        out.push(finding(Severity::Error, opf_path, None, "the spine is empty".into()));
    }
    for r in refs {
        let idref = opf.doc.attr(r, "idref").unwrap_or_default();
        if !ids.contains(&idref) {
            out.push(finding(Severity::Error, opf_path, at(r), format!("spine itemref {idref:?} is not in the manifest")));
        }
        if let Some(item) = items.iter().find(|i| i.id == idref).filter(|i| !matches!(i.media_type.as_str(), XHTML | SVG)) {
            let message = format!("spine item {idref:?} is declared as {}, not as a content document", item.media_type);
            out.push(finding(Severity::Error, opf_path, at(r), message));
        }
        if let Some(linear) = opf.doc.attr(r, "linear").filter(|l| !matches!(l.as_str(), "yes" | "no")) {
            out.push(finding(Severity::Error, opf_path, at(r), format!("spine itemref {idref:?} has linear={linear:?}; yes or no is expected")));
        }
    }
    for name in store.names() {
        let package_file = name == MIMETYPE || name.starts_with("META-INF/") || name == opf_path || name.ends_with('/');
        if !package_file && !listed.contains(name) {
            out.push(finding(Severity::Warning, name, None, "file is not listed in the manifest".into()));
        }
    }
    let doc_ids: HashMap<&str, HashSet<String>> =
        markup.iter().map(|(p, parsed)| (p.as_str(), crate::chapter::ids(&parsed.doc))).collect();
    let mut paths: Vec<&String> = markup.keys().collect();
    paths.sort();
    for path in paths {
        let parsed = &markup[path];
        for el in parsed.doc.elements() {
            for key in ["href", "src", "xlink:href"] {
                let Some(value) = parsed.doc.attr(el, key) else { continue };
                let Some((target, fragment)) = href::resolve(path, &value) else { continue };
                let pos = Some((parsed.src.as_str(), parsed.doc.nodes[el].span.0));
                if !store.contains(&target) {
                    out.push(finding(Severity::Error, path, pos, format!("reference to missing file {target} ({value})")));
                } else if let (Some(f), Some(known)) = (fragment, doc_ids.get(target.as_str()))
                    && !known.contains(&f)
                {
                    out.push(finding(Severity::Warning, path, pos, format!("fragment #{f} does not exist in {target}")));
                }
            }
        }
    }
    out
}

/// Resources hidden by an algorithm other than the two font-obfuscation ones cannot be shown.
fn check_encryption(store: &Store, out: &mut Vec<Finding>) {
    const OBFUSCATION: [&str; 2] = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"];
    if !store.contains(ENCRYPTION) {
        return;
    }
    let Some(parsed) = parse_markup(store, ENCRYPTION, out) else { return };
    for el in parsed.doc.elements() {
        if parsed.doc.local(el) != "EncryptionMethod" {
            continue;
        }
        let algorithm = parsed.doc.attr(el, "Algorithm").unwrap_or_default();
        if !OBFUSCATION.contains(&algorithm.as_str()) {
            let at = Some((parsed.src.as_str(), parsed.doc.nodes[el].span.0));
            out.push(finding(Severity::Warning, ENCRYPTION, at, format!("resources are encrypted with {algorithm:?}; they cannot be shown")));
        }
    }
}

/// `epubcheck` on PATH, if any.
pub fn find_epubcheck() -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path).map(|dir| dir.join("epubcheck")).find(|p| p.is_file())
}

/// Parse epubcheck's text report for the file at `epub`.
pub fn parse_epubcheck(report: &str, epub: &str) -> Vec<Finding> {
    let mut out = Vec::new();
    for line in report.lines() {
        let Some((level, rest)) = line.split_once('(') else { continue };
        let severity = match level.trim() {
            "FATAL" | "ERROR" => Severity::Error,
            "WARNING" => Severity::Warning,
            "INFO" | "USAGE" => Severity::Info,
            _ => continue,
        };
        let Some((code, rest)) = rest.split_once("): ") else { continue };
        let (location, message) = match rest.find("): ") {
            Some(close) if rest[..close].rfind('(').is_some_and(|open| {
                rest[open + 1..close].split(',').all(|n| n.trim().parse::<i64>().is_ok())
            }) =>
            {
                (&rest[..close + 1], &rest[close + 3..])
            }
            _ => rest.split_once(": ").unwrap_or(("", rest)),
        };
        let (file, line_no, column) = match location.rfind('(') {
            Some(open) if location.ends_with(')') => {
                let mut nums = location[open + 1..location.len() - 1].split(',').map(|n| n.trim().parse::<i64>().ok());
                let line_no = nums.next().flatten().filter(|&n| n > 0).map(|n| n as usize);
                let column = nums.next().flatten().filter(|&n| n > 0).map(|n| n as usize);
                (&location[..open], line_no, column)
            }
            _ => (location, None, None),
        };
        let file = file.strip_prefix(epub).map_or(file, |f| f.trim_start_matches('/'));
        out.push(Finding {
            severity,
            file: file.to_string(),
            line: line_no,
            column,
            message: format!("{code}: {}", message.trim()),
            source: "epubcheck",
        });
    }
    out
}

/// Run epubcheck `cmd` on the current state of `store`.
pub fn epubcheck(cmd: &Path, store: &Store) -> Result<Vec<Finding>, String> {
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    let tmp = std::env::temp_dir().join(format!("office-reader-epubcheck-{}-{stamp}.epub", std::process::id()));
    let file = std::fs::File::create(&tmp).map_err(|e| format!("cannot create {}: {e}", tmp.display()))?;
    let run = store
        .write_to(file, true)
        .and_then(|_| Command::new(cmd).arg(&tmp).output().map_err(|e| format!("cannot run {}: {e}", cmd.display())));
    let removed = std::fs::remove_file(&tmp);
    let output = run?;
    removed.map_err(|e| format!("cannot remove {}: {e}", tmp.display()))?;
    let report = format!("{}\n{}", String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
    let findings = parse_epubcheck(&report, &tmp.to_string_lossy());
    if findings.is_empty() && !output.status.success() {
        return Err(format!("epubcheck failed: {}", report.trim()));
    }
    Ok(findings)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_epubcheck_lines() {
        let report = "Validating using EPUB version 3.3 rules.\n\
            ERROR(RSC-005): /tmp/b.epub/EPUB/text/ch001.xhtml(12,5): Error while parsing file: element \"foo\" not allowed here\n\
            WARNING(OPF-085): /tmp/b.epub/EPUB/content.opf(4,40): dc:identifier \"x\" is marked as a UUID\n\
            ERROR(PKG-006): /tmp/b.epub: Mimetype file entry is missing or is not the first file in the archive.\n\
            FATAL(RSC-016): /tmp/b.epub/EPUB/nav.xhtml(-1,-1): Fatal Error: bad\n\
            Check finished with errors\n";
        let f = parse_epubcheck(report, "/tmp/b.epub");
        assert_eq!(f.len(), 4);
        assert_eq!((f[0].file.as_str(), f[0].line, f[0].column), ("EPUB/text/ch001.xhtml", Some(12), Some(5)));
        assert_eq!(f[0].severity, Severity::Error);
        assert!(f[0].message.starts_with("RSC-005: Error while parsing file"));
        assert_eq!(f[1].severity, Severity::Warning);
        assert_eq!((f[2].file.as_str(), f[2].line), ("", None));
        assert!(f[2].message.contains("Mimetype"));
        assert_eq!((f[3].file.as_str(), f[3].line), ("EPUB/nav.xhtml", None));
    }
}
