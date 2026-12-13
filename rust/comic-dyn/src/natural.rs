//! Page ordering and page-name filtering shared by every container.

use std::cmp::Ordering;

/// Extensions of the image formats the module can decode.
const IMAGE_EXTENSIONS: [&str; 8] = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "jxl", "jpe"];

pub fn extension(name: &str) -> Option<String> {
    let file = name.rsplit('/').next().unwrap_or(name);
    let (_, ext) = file.rsplit_once('.')?;
    Some(ext.to_ascii_lowercase())
}

/// True for an entry that is a readable page: a decodable image that is not
/// inside `__MACOSX` and has no dot-file component.
pub fn is_page_name(name: &str) -> bool {
    let hidden = name
        .split('/')
        .any(|part| part.starts_with('.') || part == "__MACOSX");
    !hidden
        && !name.ends_with('/')
        && extension(name).is_some_and(|ext| IMAGE_EXTENSIONS.contains(&ext.as_str()))
}

fn split_digits(s: &str) -> Vec<(bool, &str)> {
    let mut parts = Vec::new();
    let mut start = 0;
    let mut in_digits = None;
    for (i, c) in s.char_indices() {
        let digit = c.is_ascii_digit();
        match in_digits {
            Some(d) if d == digit => {}
            Some(d) => {
                parts.push((d, &s[start..i]));
                start = i;
                in_digits = Some(digit);
            }
            None => in_digits = Some(digit),
        }
    }
    if let Some(d) = in_digits {
        parts.push((d, &s[start..]));
    }
    parts
}

fn compare_numbers(a: &str, b: &str) -> Ordering {
    let a = a.trim_start_matches('0');
    let b = b.trim_start_matches('0');
    a.len().cmp(&b.len()).then_with(|| a.cmp(b))
}

/// Natural order: digit runs compare by value, text compares without case,
/// directories sort before their contents because `/` precedes letters.
pub fn natural_cmp(a: &str, b: &str) -> Ordering {
    let pa = split_digits(a);
    let pb = split_digits(b);
    for (x, y) in pa.iter().zip(pb.iter()) {
        let ord = match (x.0, y.0) {
            (true, true) => compare_numbers(x.1, y.1),
            _ => x.1.to_lowercase().cmp(&y.1.to_lowercase()),
        };
        if ord != Ordering::Equal {
            return ord;
        }
    }
    pa.len().cmp(&pb.len()).then_with(|| a.cmp(b))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sorted(names: &[&str]) -> Vec<String> {
        let mut v: Vec<String> = names.iter().map(|s| s.to_string()).collect();
        v.sort_by(|a, b| natural_cmp(a, b));
        v
    }

    #[test]
    fn digits_compare_by_value() {
        assert_eq!(
            sorted(&["page10.jpg", "page2.jpg", "page1.jpg"]),
            ["page1.jpg", "page2.jpg", "page10.jpg"]
        );
    }

    #[test]
    fn leading_zeros_and_case_do_not_reorder() {
        assert_eq!(
            sorted(&["B-02.png", "a-010.png", "A-9.png"]),
            ["A-9.png", "a-010.png", "B-02.png"]
        );
    }

    #[test]
    fn directories_group_their_pages() {
        assert_eq!(
            sorted(&["ch2/1.jpg", "ch10/1.jpg", "ch2/10.jpg", "ch2/2.jpg"]),
            ["ch2/1.jpg", "ch2/2.jpg", "ch2/10.jpg", "ch10/1.jpg"]
        );
    }

    #[test]
    fn huge_numbers_do_not_overflow() {
        assert_eq!(
            natural_cmp("a99999999999999999999999.jpg", "a100000000000000000000000.jpg"),
            Ordering::Less
        );
    }

    #[test]
    fn page_filter_skips_non_images_and_junk() {
        for ok in ["a.jpg", "dir/b.PNG", "c.webp", "d.gif", "e.bmp", "f.jxl", "x/y.JPEG"] {
            assert!(is_page_name(ok), "{ok}");
        }
        for bad in [
            "ComicInfo.xml",
            "Thumbs.db",
            "__MACOSX/a.jpg",
            "dir/.hidden.jpg",
            ".a.jpg",
            "dir/",
            "notes.txt",
            "noext",
            "x.avif",
        ] {
            assert!(!is_page_name(bad), "{bad}");
        }
    }
}
