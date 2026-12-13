//! Fixture archives built in code: pages are small generated images, so no
//! binary fixtures are needed for the writable formats.
#![allow(dead_code)]

use image::{ImageEncoder, RgbImage};
use std::io::{Cursor, Write};
use std::path::{Path, PathBuf};

pub fn tmpdir(tag: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("comic-dyn-test-{tag}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn shade(n: u8) -> image::Rgb<u8> {
    image::Rgb([n.wrapping_mul(40), 255 - n.wrapping_mul(40), 128])
}

fn picture(w: u32, h: u32, n: u8) -> RgbImage {
    RgbImage::from_fn(w, h, |x, y| if x < 4 && y < 4 { image::Rgb([255, 0, 0]) } else { shade(n) })
}

pub fn png(w: u32, h: u32, n: u8) -> Vec<u8> {
    let mut out = Vec::new();
    image::codecs::png::PngEncoder::new(&mut out)
        .write_image(picture(w, h, n).as_raw(), w, h, image::ExtendedColorType::Rgb8)
        .unwrap();
    out
}

pub fn jpeg(w: u32, h: u32, n: u8) -> Vec<u8> {
    let mut out = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 90)
        .write_image(picture(w, h, n).as_raw(), w, h, image::ExtendedColorType::Rgb8)
        .unwrap();
    out
}

pub fn gif(w: u32, h: u32, n: u8) -> Vec<u8> {
    let mut out = Vec::new();
    let rgba = image::DynamicImage::ImageRgb8(picture(w, h, n)).to_rgba8();
    image::codecs::gif::GifEncoder::new(&mut out).encode(rgba.as_raw(), w, h, image::ExtendedColorType::Rgba8).unwrap();
    out
}

pub fn bmp(w: u32, h: u32, n: u8) -> Vec<u8> {
    let mut out = Cursor::new(Vec::new());
    picture(w, h, n).write_to(&mut out, image::ImageFormat::Bmp).unwrap();
    out.into_inner()
}

pub fn webp(w: u32, h: u32, n: u8) -> Vec<u8> {
    let mut out = Vec::new();
    image::codecs::webp::WebPEncoder::new_lossless(&mut out)
        .write_image(picture(w, h, n).as_raw(), w, h, image::ExtendedColorType::Rgb8)
        .unwrap();
    out
}

/// A tiny JPEG XL codestream from jxl-oxide's documentation (MIT OR Apache-2.0).
pub const JXL: [u8; 42] = [
    0xff, 0x0a, 0x30, 0x54, 0x10, 0x09, 0x08, 0x06, 0x01, 0x00, 0x78, 0x00, 0x4b, 0x38, 0x41, 0x3c, 0xb6, 0x3a, 0x51,
    0xfe, 0x00, 0x47, 0x1e, 0xa0, 0x85, 0xb8, 0x27, 0x1a, 0x48, 0x45, 0x84, 0x1b, 0x71, 0x4f, 0xa8, 0x3e, 0x8e, 0x30,
    0x03, 0x92, 0x84, 0x01,
];

pub const COMIC_INFO: &str = r#"<?xml version="1.0"?>
<ComicInfo><Title>Test Comic</Title><Series>Series</Series><Number>7</Number><Writer>Writer</Writer>
<Summary>A summary.</Summary><Manga>YesAndRightToLeft</Manga>
<Pages><Page Image="0" Type="FrontCover"/><Page Image="2" DoublePage="true"/></Pages></ComicInfo>"#;

/// Entries (name, bytes) of the standard test comic: five numbered pages in
/// scrambled archive order (page10 after page2), a hidden junk entry and ComicInfo.xml.
pub fn standard_entries() -> Vec<(String, Vec<u8>)> {
    let sizes = [(40, 60), (40, 60), (80, 60), (40, 60), (40, 60)];
    let order = [4usize, 0, 2, 1, 3];
    let names = ["page1.png", "page2.png", "page3.png", "page10.png", "page11.png"];
    let mut out = vec![("__MACOSX/page1.png".to_string(), b"junk".to_vec())];
    for &i in &order {
        out.push((names[i].to_string(), png(sizes[i].0, sizes[i].1, i as u8)));
    }
    out.push(("ComicInfo.xml".to_string(), COMIC_INFO.as_bytes().to_vec()));
    out
}

pub fn write_zip(path: &Path, entries: &[(String, Vec<u8>)]) {
    let mut zw = zip::ZipWriter::new(std::fs::File::create(path).unwrap());
    let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    for (name, data) in entries {
        zw.start_file(name, opts).unwrap();
        zw.write_all(data).unwrap();
    }
    zw.finish().unwrap();
}

pub fn write_tar(path: &Path, entries: &[(String, Vec<u8>)]) {
    let mut b = tar::Builder::new(std::fs::File::create(path).unwrap());
    for (name, data) in entries {
        let mut h = tar::Header::new_gnu();
        h.set_size(data.len() as u64);
        h.set_mode(0o644);
        b.append_data(&mut h, name, &data[..]).unwrap();
    }
    b.finish().unwrap();
}

pub fn write_7z(path: &Path, entries: &[(String, Vec<u8>)], solid: bool) {
    use sevenz_rust2::{ArchiveEntry, ArchiveWriter};
    let mut w = ArchiveWriter::create(path).unwrap();
    if solid {
        let (es, rs): (Vec<_>, Vec<_>) = entries
            .iter()
            .map(|(n, d)| (ArchiveEntry::new_file(n), sevenz_rust2::SourceReader::from(Cursor::new(d.clone()))))
            .unzip();
        w.push_archive_entries(es, rs).unwrap();
    } else {
        for (name, data) in entries {
            w.push_archive_entry(ArchiveEntry::new_file(name), Some(&data[..])).unwrap();
        }
    }
    w.finish().unwrap();
}

pub fn write_rar(path: &Path, entries: &[(String, Vec<u8>)], version: rars::ArchiveVersion, solid: bool, password: Option<&[u8]>) {
    let mut b = rars::Builder::new(version).solid(solid).password(password.map(<[u8]>::to_vec));
    for (name, data) in entries {
        b.add_bytes(name.clone().into_bytes(), data.clone(), None, None).unwrap();
    }
    std::fs::write(path, b.to_bytes().unwrap()).unwrap();
}

fn ace_header(data: &[u8]) -> Vec<u8> {
    let mut bytes = ((!crc32fast::hash(data)) as u16).to_le_bytes().to_vec();
    bytes.extend_from_slice(&(data.len() as u16).to_le_bytes());
    bytes.extend_from_slice(data);
    bytes
}

/// A stored (uncompressed) ACE archive.  The header layout follows the
/// synthetic builder in unarc-rs's own tests (MIT OR Apache-2.0).
pub fn write_ace(path: &Path, entries: &[(String, Vec<u8>)]) {
    let mut main = vec![0u8];
    main.extend_from_slice(&0u16.to_le_bytes());
    main.extend_from_slice(b"**ACE**");
    main.extend_from_slice(&[10, 10, 0, 0]);
    main.extend_from_slice(&[0; 12]);
    let mut bytes = ace_header(&main);
    for (name, data) in entries {
        let mut h = vec![1u8];
        h.extend_from_slice(&1u16.to_le_bytes());
        h.extend_from_slice(&(data.len() as u32).to_le_bytes());
        h.extend_from_slice(&(data.len() as u32).to_le_bytes());
        h.extend_from_slice(&[0; 8]);
        h.extend_from_slice(&(!crc32fast::hash(data)).to_le_bytes());
        h.extend_from_slice(&[0, 0]);
        h.extend_from_slice(&[0; 4]);
        h.extend_from_slice(&(name.len() as u16).to_le_bytes());
        h.extend_from_slice(name.as_bytes());
        bytes.extend(ace_header(&h));
        bytes.extend_from_slice(data);
    }
    std::fs::write(path, bytes).unwrap();
}
