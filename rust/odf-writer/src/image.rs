//! Embedded pictures: format detection and a pool that stores identical bytes once.

use std::collections::HashMap;

/// `(file extension, media type)` of an encoded picture, from its leading bytes.
pub fn sniff_image(data: &[u8]) -> Option<(&'static str, &'static str)> {
    let is = |p: &[u8]| data.starts_with(p);
    if is(b"\x89PNG\r\n\x1a\n") {
        Some(("png", "image/png"))
    } else if is(&[0xff, 0xd8, 0xff]) {
        Some(("jpg", "image/jpeg"))
    } else if is(b"GIF87a") || is(b"GIF89a") {
        Some(("gif", "image/gif"))
    } else if is(b"BM") && data.len() > 14 {
        Some(("bmp", "image/bmp"))
    } else if data.len() > 12 && is(b"RIFF") && &data[8..12] == b"WEBP" {
        Some(("webp", "image/webp"))
    } else if is(b"II*\0") || is(b"MM\0*") {
        Some(("tiff", "image/tiff"))
    } else if is(&[0xd7, 0xcd, 0xc6, 0x9a]) {
        Some(("wmf", "image/x-wmf"))
    } else if data.len() > 44 && is(&[1, 0, 0, 0]) && &data[40..44] == b" EMF" {
        Some(("emf", "image/x-emf"))
    } else if data.iter().take(512).copied().collect::<Vec<u8>>().windows(4).any(|w| w == b"<svg") {
        Some(("svg", "image/svg+xml"))
    } else {
        None
    }
}

/// One picture stored in the package.
#[derive(Debug, PartialEq)]
pub struct Picture {
    pub path: String,
    pub media_type: &'static str,
    pub data: Vec<u8>,
}

/// Pictures to embed under `Pictures/`; `add` returns the same path for the same bytes.
#[derive(Debug, Default)]
pub struct ImagePool {
    pictures: Vec<Picture>,
    index: HashMap<Vec<u8>, usize>,
}

impl ImagePool {
    pub fn new() -> ImagePool {
        ImagePool::default()
    }

    /// Stores `data` and returns its package path (`Pictures/image1.png`), or `None` when the
    /// bytes are not a picture format an ODF consumer can show.
    pub fn add(&mut self, data: &[u8]) -> Option<String> {
        if let Some(i) = self.index.get(data) {
            return Some(self.pictures[*i].path.clone());
        }
        let (ext, media_type) = sniff_image(data)?;
        let path = format!("Pictures/image{}.{ext}", self.pictures.len() + 1);
        self.index.insert(data.to_vec(), self.pictures.len());
        self.pictures.push(Picture { path: path.clone(), media_type, data: data.to_vec() });
        Some(path)
    }

    pub fn pictures(&self) -> &[Picture] {
        &self.pictures
    }

    pub fn is_empty(&self) -> bool {
        self.pictures.is_empty()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const PNG: &[u8] = b"\x89PNG\r\n\x1a\nrest";

    #[test]
    fn sniffs_formats() {
        assert_eq!(sniff_image(PNG), Some(("png", "image/png")));
        assert_eq!(sniff_image(&[0xff, 0xd8, 0xff, 0xe0]), Some(("jpg", "image/jpeg")));
        assert_eq!(sniff_image(b"GIF89a.."), Some(("gif", "image/gif")));
        assert_eq!(sniff_image(b"<?xml?><svg xmlns=''/>"), Some(("svg", "image/svg+xml")));
        assert_eq!(sniff_image(b"plain text"), None);
    }

    #[test]
    fn pool_dedups_and_numbers() {
        let mut pool = ImagePool::new();
        let a = pool.add(PNG).unwrap();
        let b = pool.add(&[0xff, 0xd8, 0xff, 1]).unwrap();
        assert_eq!((a.as_str(), b.as_str()), ("Pictures/image1.png", "Pictures/image2.jpg"));
        assert_eq!(pool.add(PNG).unwrap(), a);
        assert_eq!(pool.pictures().len(), 2);
        assert_eq!(pool.add(b"nope"), None);
    }
}
