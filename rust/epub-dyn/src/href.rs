//! Archive paths and relative references.
//!
//! Every path the module exchanges with Lisp is an archive path: the zip
//! entry name, without a leading slash and percent-decoded
//! ("EPUB/text/ch001.xhtml").

/// Directory part of an archive path ("" at the top level).
pub fn parent_dir(path: &str) -> &str {
    path.rfind('/').map_or("", |i| &path[..i])
}

/// Join a directory and a relative path, folding "." and "..".
pub fn join(dir: &str, rel: &str) -> String {
    let mut parts: Vec<&str> = if rel.starts_with('/') {
        Vec::new()
    } else {
        dir.split('/').filter(|s| !s.is_empty()).collect()
    };
    for seg in rel.split('/') {
        match seg {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            s => parts.push(s),
        }
    }
    parts.join("/")
}

pub fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).ok();
            if let Some(v) = hex.and_then(|h| u8::from_str_radix(h, 16).ok()) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8(out).unwrap_or_else(|_| s.to_string())
}

fn percent_encode(path: &str) -> String {
    let mut out = String::with_capacity(path.len());
    for c in path.chars() {
        match c {
            '%' | '#' | '?' | '"' | '<' | '>' | '\\' | '^' | '`' | '{' | '|' | '}' => {
                let mut buf = [0u8; 4];
                for b in c.encode_utf8(&mut buf).bytes() {
                    out.push_str(&format!("%{b:02X}"));
                }
            }
            c if c <= ' ' => out.push_str(&format!("%{:02X}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

/// True for references that leave the publication ("http:", "mailto:",
/// "data:", "//host").
pub fn is_external(href: &str) -> bool {
    if href.starts_with("//") {
        return true;
    }
    let end = href.find(['/', '?', '#']).unwrap_or(href.len());
    match href[..end].find(':') {
        Some(colon) if colon > 0 => {
            let scheme = &href[..colon];
            scheme.chars().next().is_some_and(|c| c.is_ascii_alphabetic())
                && scheme.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.'))
        }
        _ => false,
    }
}

/// Resolve `href` written in the document at `base` to an archive path and
/// fragment; `None` for external references.
pub fn resolve(base: &str, href: &str) -> Option<(String, Option<String>)> {
    let href = href.trim();
    if is_external(href) {
        return None;
    }
    let (path, fragment) = match href.split_once('#') {
        Some((p, f)) => (p, Some(percent_decode(f))),
        None => (href, None),
    };
    let path = path.split('?').next().unwrap_or("");
    if path.is_empty() {
        return Some((base.to_string(), fragment));
    }
    Some((join(parent_dir(base), &percent_decode(path)), fragment))
}

/// Relative reference from the document at `from` to archive path `to`.
pub fn relative(from: &str, to: &str) -> String {
    let from_dir: Vec<&str> = parent_dir(from).split('/').filter(|s| !s.is_empty()).collect();
    let to_parts: Vec<&str> = to.split('/').collect();
    let (to_dir, file) = to_parts.split_at(to_parts.len() - 1);
    let common = from_dir.iter().zip(to_dir).take_while(|(a, b)| a == b).count();
    let mut parts: Vec<&str> = vec![".."; from_dir.len() - common];
    parts.extend(&to_dir[common..]);
    parts.extend(file);
    percent_encode(&parts.join("/"))
}

/// Reference from `from` to `to`#`fragment`; same-document targets with a
/// fragment become "#fragment".
pub fn reference(from: &str, to: &str, fragment: Option<&str>) -> String {
    match fragment {
        Some(f) if from == to => format!("#{}", percent_encode(f)),
        Some(f) => format!("{}#{}", relative(from, to), percent_encode(f)),
        None => relative(from, to),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_relative_references() {
        assert_eq!(
            resolve("EPUB/text/ch001.xhtml", "../media/a%20b.png"),
            Some(("EPUB/media/a b.png".into(), None))
        );
        assert_eq!(
            resolve("EPUB/text/ch001.xhtml", "#s11"),
            Some(("EPUB/text/ch001.xhtml".into(), Some("s11".into())))
        );
        assert_eq!(
            resolve("EPUB/nav.xhtml", "text/ch002.xhtml#ch2"),
            Some(("EPUB/text/ch002.xhtml".into(), Some("ch2".into())))
        );
        assert_eq!(resolve("a.xhtml", "http://x.org/y"), None);
        assert_eq!(resolve("a.xhtml", "mailto:me@x"), None);
        assert!(resolve("top.opf", "c:d.xhtml").is_none());
        assert_eq!(resolve("OPS/p.xhtml", "img/p1.png"), Some(("OPS/img/p1.png".into(), None)));
    }

    #[test]
    fn relative_paths_round_trip() {
        for (from, to) in [
            ("EPUB/text/ch001.xhtml", "EPUB/media/file0.png"),
            ("EPUB/nav.xhtml", "EPUB/text/ch 2.xhtml"),
            ("a.xhtml", "b/c/d.css"),
            ("b/c/d.xhtml", "e.css"),
            ("EPUB/text/한글.xhtml", "EPUB/text/한글-1.xhtml"),
        ] {
            let rel = relative(from, to);
            assert_eq!(resolve(from, &rel), Some((to.to_string(), None)), "{from} -> {to} via {rel}");
        }
        assert_eq!(relative("EPUB/text/ch001.xhtml", "EPUB/media/file0.png"), "../media/file0.png");
        assert_eq!(reference("x/a.xhtml", "x/a.xhtml", Some("f")), "#f");
        assert_eq!(reference("x/a.xhtml", "x/b.xhtml", Some("f")), "b.xhtml#f");
    }
}
