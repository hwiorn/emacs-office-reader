//! Emacs dynamic module `office-reader-weavon-dyn`: Pandoc 3.14-compatible
//! multi-format document conversion (importer, Org exporter, and document-to-Org)
//! backed by Weavon (https://github.com/weavon/weavon).
//!
//! Functions are exposed as `office-reader-weavon-dyn-NAME`.
//! Errors and panics signal `rust-error`.

use std::fs;
use std::io;
use std::path::Path;

use emacs::{Env, Result, Value, defun};
use office_common::guard;
use weavon::{CompatMode, Context, FormatId, Output, formats, pipeline};
use weavon_templates::Template;

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-weavon-dyn", separator = "-")]
fn init(_env: &Env) -> Result<()> {
    Ok(())
}

/// Core conversion helper turning input bytes into Weavon `Output` (text or binary).
pub fn convert_bytes_raw(
    input: &[u8],
    source_path: Option<&Path>,
    from: Option<&str>,
    to: &str,
    standalone: bool,
) -> std::result::Result<Output, String> {
    let mut options = pipeline::PipelineOptions::new(CompatMode::Native, to);
    options.from = from.filter(|s| !s.is_empty()).map(str::to_owned);
    options.reader_options.standalone = standalone;

    if standalone {
        let base_to = to.split(['+', '-']).next().unwrap_or(to);
        if let Some(tpl) = weavon_data::default_template(base_to) {
            let compiled = Template::compile(
                &format!("default.{base_to}"),
                tpl,
                32,
                &mut |path| {
                    let leaf = path.rsplit('/').next().unwrap_or(path);
                    let key = format!("templates/{leaf}");
                    weavon_data::data_file(&key)
                        .or_else(|| weavon_data::data_file(path))
                        .map(|b| String::from_utf8_lossy(b).into_owned())
                        .ok_or_else(|| io::Error::other(format!("Missing partial {path}.")))
                },
            )
            .map_err(|e| format!("weavon template: {e}"))?;
            options.writer_options.template = Some(compiled);
        }
    }

    let mut context = Context::pure();
    let source_name = source_path.and_then(|p| p.to_str());
    let result = pipeline::convert_bytes(input, source_name, &options, &mut context)
        .map_err(|e| format!("weavon: {e}"))?;

    Ok(result.output)
}

/// Core conversion helper turning input bytes into UTF-8 text via Weavon.
pub fn convert_bytes_to_text(
    input: &[u8],
    source_path: Option<&Path>,
    from: Option<&str>,
    to: &str,
    standalone: bool,
) -> std::result::Result<String, String> {
    match convert_bytes_raw(input, source_path, from, to, standalone)? {
        Output::Text(text) => Ok(text.into_string()),
        Output::Binary(_) => Err(format!(
            "weavon: target format '{to}' produces binary output, expected text"
        )),
    }
}

/// Core conversion helper writing either text or binary output to `out_path`.
pub fn convert_bytes_to_file(
    input: &[u8],
    source_path: Option<&Path>,
    out_path: &Path,
    from: Option<&str>,
    to: &str,
    standalone: bool,
) -> std::result::Result<String, String> {
    let output = convert_bytes_raw(input, source_path, from, to, standalone)?;
    let bytes = output.into_bytes();
    if let Some(parent) = out_path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent)
            .map_err(|e| format!("cannot create directory {}: {e}", parent.display()))?;
    }
    fs::write(out_path, &bytes)
        .map_err(|e| format!("cannot write {}: {e}", out_path.display()))?;
    Ok(out_path.to_string_lossy().into_owned())
}

/// Convert UTF-8 string TEXT from format FROM to format TO (default "org").
/// When STANDALONE is non-nil, emit document metadata headers.
#[defun]
fn convert_string(
    text: String,
    from: String,
    to: Option<String>,
    standalone: Value,
) -> Result<String> {
    let target = to.unwrap_or_else(|| "org".to_owned());
    let standalone = standalone.is_not_nil();
    guard(|| convert_bytes_to_text(text.as_bytes(), None, Some(&from), &target, standalone))
}

/// Convert the file at PATH from format FROM (or nil/"" to infer from extension)
/// to format TO (default "org"), returning UTF-8 text.
#[defun]
fn convert_file(
    path: String,
    from: Option<String>,
    to: Option<String>,
    standalone: Value,
) -> Result<String> {
    let target = to.unwrap_or_else(|| "org".to_owned());
    let standalone = standalone.is_not_nil();
    guard(|| {
        let p = Path::new(&path);
        let bytes = fs::read(p).map_err(|e| format!("cannot read {path}: {e}"))?;
        convert_bytes_to_text(&bytes, Some(p), from.as_deref(), &target, standalone)
    })
}

/// Convert input file IN-PATH to output file OUT-PATH (supports both text and binary targets).
/// FROM may be nil/"" to auto-detect from IN-PATH.  Returns OUT-PATH.
#[defun]
fn convert_file_to_file(
    in_path: String,
    out_path: String,
    from: Option<String>,
    to: String,
    standalone: Value,
) -> Result<String> {
    let standalone = standalone.is_not_nil();
    guard(|| {
        let src = Path::new(&in_path);
        let dst = Path::new(&out_path);
        let bytes = fs::read(src).map_err(|e| format!("cannot read {in_path}: {e}"))?;
        convert_bytes_to_file(&bytes, Some(src), dst, from.as_deref(), &to, standalone)
    })
}

/// Convert UTF-8 string TEXT from format FROM and write the result to OUT-PATH.
/// Supports both text and binary targets (e.g. docx, odt, epub, typst, rst, ipynb).
#[defun]
fn convert_string_to_file(
    text: String,
    out_path: String,
    from: String,
    to: String,
    standalone: Value,
) -> Result<String> {
    let standalone = standalone.is_not_nil();
    guard(|| {
        let dst = Path::new(&out_path);
        convert_bytes_to_file(text.as_bytes(), None, dst, Some(&from), &to, standalone)
    })
}

/// Return all input format names supported by Weavon (Pandoc + native).
pub fn all_reader_names() -> Vec<&'static str> {
    let mut names: Vec<&'static str> = FormatId::ALL
        .iter()
        .map(|id| id.as_str())
        .chain(formats::native_reader_names().iter().copied())
        .filter(|name| formats::reader_with_mode(name, CompatMode::Native).is_some())
        .collect();
    names.sort_unstable();
    names.dedup();
    names
}

/// Return all output format names supported by Weavon (Pandoc + native).
pub fn all_writer_names() -> Vec<&'static str> {
    let mut names: Vec<&'static str> = FormatId::ALL
        .iter()
        .map(|id| id.as_str())
        .chain(formats::native_writer_names().iter().copied())
        .filter(|name| formats::writer_with_mode(name, CompatMode::Native).is_some())
        .collect();
    names.sort_unstable();
    names.dedup();
    names
}

/// Return a JSON array of all input format names supported by Weavon.
#[defun]
fn readers() -> Result<String> {
    guard(|| serde_json::to_string(&all_reader_names()).map_err(|e| e.to_string()))
}

/// Return a JSON array of all output format names supported by Weavon.
#[defun]
fn writers() -> Result<String> {
    guard(|| serde_json::to_string(&all_writer_names()).map_err(|e| e.to_string()))
}

/// Return the embedded Weavon version string.
#[defun]
fn version() -> Result<String> {
    Ok(weavon::WEAVON_VERSION.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn fixture(rel: &str) -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../test/fixtures")
            .join(rel)
    }

    #[test]
    fn html_converts_to_org_with_structure_and_inline_markup() {
        let html = r#"<!DOCTYPE html>
<html>
<head><title>Spec Doc</title><meta name="author" content="Ada"></head>
<body>
<h1>Overview</h1>
<p>Hello <strong>bold</strong>, <em>italic</em>, and <code>code</code>.</p>
<ul><li>First</li><li>Second</li></ul>
<table>
  <thead><tr><th>Key</th><th>Val</th></tr></thead>
  <tbody><tr><td>A</td><td>10</td></tr></tbody>
</table>
</body>
</html>"#;
        let org = convert_bytes_to_text(html.as_bytes(), None, Some("html"), "org", true).unwrap();
        assert!(org.contains("#+title: Spec Doc") || org.contains("#+TITLE: Spec Doc"), "org:\n{org}");
        assert!(org.contains("* Overview"), "org:\n{org}");
        assert!(org.contains("*bold*"), "org:\n{org}");
        assert!(org.contains("/italic/"), "org:\n{org}");
        assert!(org.contains("| Key") && org.contains("| A"), "org:\n{org}");
    }

    #[test]
    fn org_converts_to_diverse_markup_and_binary_formats() {
        let org = "#+TITLE: Demo\n\n* Intro\nHello *bold* and ~code~.\n";
        for target in ["gfm", "rst", "typst", "asciidoc", "djot", "ipynb", "docbook5", "revealjs", "beamer", "man", "texinfo"] {
            let out = convert_bytes_to_text(org.as_bytes(), None, Some("org"), target, true)
                .unwrap_or_else(|e| panic!("org -> {target} failed: {e}"));
            assert!(!out.trim().is_empty(), "empty output for org -> {target}");
        }
        let docx = convert_bytes_raw(org.as_bytes(), None, Some("org"), "docx", true).unwrap();
        assert!(docx.into_bytes().starts_with(b"PK\x03\x04"));
    }

    #[test]
    fn lists_readers_and_writers() {
        let r = all_reader_names();
        let w = all_writer_names();
        assert!(r.contains(&"markdown") && r.contains(&"rst") && r.contains(&"typst") && r.contains(&"docx"));
        assert!(w.contains(&"org") && w.contains(&"typst") && w.contains(&"asciidoc") && w.contains(&"ipynb"));
    }

    #[test]
    fn converts_real_office_fixtures_to_org() {
        for (rel, fmt) in [
            ("word/sample.docx", "docx"),
            ("deck/sample.pptx", "pptx"),
            ("grid/multisheet.xlsx", "xlsx"),
            ("epub/epub3-ko.epub", "epub"),
            ("pdf/multipage4.pdf", "pdf"),
        ] {
            let path = fixture(rel);
            if !path.exists() {
                continue;
            }
            let bytes = fs::read(&path).unwrap();
            let org = convert_bytes_to_text(&bytes, Some(&path), Some(fmt), "org", true)
                .unwrap_or_else(|e| panic!("failed on {rel} ({fmt}): {e}"));
            assert!(
                !org.trim().is_empty(),
                "expected non-empty org output for {rel}"
            );
        }
    }
}
