//! Page raster post-processing: rotation, dark-mode inversion, PNG I/O.

use std::io::Cursor;

/// Straight (non-premultiplied) RGBA8 pixels, rows top to bottom, no padding.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rgba {
    pub width: u32,
    pub height: u32,
    pub pixels: Vec<u8>,
}

impl Rgba {
    pub fn new(width: u32, height: u32, pixels: Vec<u8>) -> Result<Self, String> {
        let expected = width as usize * height as usize * 4;
        if width == 0 || height == 0 || pixels.len() != expected {
            return Err(format!(
                "RGBA buffer of {} bytes does not match {width}x{height}",
                pixels.len()
            ));
        }
        Ok(Self { width, height, pixels })
    }
}

/// Normalise degrees to 0, 90, 180 or 270 (nearest quarter turn).
pub fn normalize_rotation(degrees: i64) -> i64 {
    let m = degrees.rem_euclid(360);
    ((m + 45) / 90 * 90) % 360
}

/// Rotate clockwise by `rotation` degrees and optionally invert RGB.
pub fn transform(image: Rgba, rotation: i64, invert: bool) -> Rgba {
    let rot = normalize_rotation(rotation);
    let mut out = if rot == 0 {
        image
    } else {
        let (w, h) = (image.width as usize, image.height as usize);
        let (nw, nh) = if rot == 180 { (w, h) } else { (h, w) };
        let mut pixels = vec![0u8; image.pixels.len()];
        for y in 0..h {
            for x in 0..w {
                let (nx, ny) = match rot {
                    90 => (h - 1 - y, x),
                    180 => (w - 1 - x, h - 1 - y),
                    _ => (y, w - 1 - x),
                };
                let src = (y * w + x) * 4;
                let dst = (ny * nw + nx) * 4;
                pixels[dst..dst + 4].copy_from_slice(&image.pixels[src..src + 4]);
            }
        }
        Rgba { width: nw as u32, height: nh as u32, pixels }
    };
    if invert {
        for px in out.pixels.chunks_exact_mut(4) {
            px[0] = 255 - px[0];
            px[1] = 255 - px[1];
            px[2] = 255 - px[2];
        }
    }
    out
}

/// Encode RGBA pixels as PNG.
pub fn encode_png(image: &Rgba) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut out, image.width, image.height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        let mut writer = encoder
            .write_header()
            .map_err(|err| format!("PNG encode error: {err}"))?;
        writer
            .write_image_data(&image.pixels)
            .map_err(|err| format!("PNG encode error: {err}"))?;
    }
    Ok(out)
}

/// Decode an 8-bit RGB or RGBA PNG into RGBA pixels.
pub fn decode_png(bytes: &[u8]) -> Result<Rgba, String> {
    let mut decoder = png::Decoder::new(Cursor::new(bytes));
    decoder.set_transformations(png::Transformations::EXPAND | png::Transformations::STRIP_16);
    let mut reader = decoder
        .read_info()
        .map_err(|err| format!("PNG decode error: {err}"))?;
    let size = reader
        .output_buffer_size()
        .ok_or_else(|| "PNG decode error: image too large".to_string())?;
    let mut buf = vec![0u8; size];
    let info = reader
        .next_frame(&mut buf)
        .map_err(|err| format!("PNG decode error: {err}"))?;
    buf.truncate(info.buffer_size());
    let pixels = match info.color_type {
        png::ColorType::Rgba => buf,
        png::ColorType::Rgb => buf
            .chunks_exact(3)
            .flat_map(|p| [p[0], p[1], p[2], 255])
            .collect(),
        png::ColorType::Grayscale => buf.iter().flat_map(|&g| [g, g, g, 255]).collect(),
        png::ColorType::GrayscaleAlpha => buf
            .chunks_exact(2)
            .flat_map(|p| [p[0], p[0], p[0], p[1]])
            .collect(),
        png::ColorType::Indexed => {
            return Err("PNG decode error: indexed colour was not expanded".into())
        }
    };
    Rgba::new(info.width, info.height, pixels)
}

/// PNG `bytes` turned clockwise by `rotation` degrees and inverted when `invert`; the input
/// itself when neither applies.
pub fn transform_png(bytes: Vec<u8>, rotation: i64, invert: bool) -> Result<Vec<u8>, String> {
    if normalize_rotation(rotation) == 0 && !invert {
        return Ok(bytes);
    }
    encode_png(&transform(decode_png(&bytes)?, rotation, invert))
}

/// True when `bytes` start with the PNG signature.
pub fn is_png(bytes: &[u8]) -> bool {
    bytes.starts_with(b"\x89PNG\r\n\x1a\n")
}

/// Rotate and/or invert an SVG document by injecting a CSS rule.
pub fn transform_svg(svg: &str, rotation: i64, invert: bool) -> String {
    let rot = normalize_rotation(rotation);
    if rot == 0 && !invert {
        return svg.to_string();
    }
    let mut rules = Vec::new();
    if invert {
        rules.push("filter: invert(1) hue-rotate(180deg);".to_string());
    }
    if rot != 0 {
        rules.push(format!("transform: rotate({rot}deg); transform-origin: center center;"));
    }
    let style = format!("<style>svg {{ {} }}</style>", rules.join(" "));
    match svg.find("<svg").and_then(|start| svg[start..].find('>').map(|end| start + end)) {
        Some(pos) => format!("{}{}{}", &svg[..=pos], style, &svg[pos + 1..]),
        None => svg.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const WHITE: [u8; 4] = [255, 255, 255, 255];
    const RED: [u8; 4] = [255, 0, 0, 255];

    fn two_by_one() -> Rgba {
        Rgba::new(2, 1, [WHITE, RED].concat()).unwrap()
    }

    fn px(img: &Rgba, x: u32, y: u32) -> [u8; 4] {
        let i = ((y * img.width + x) * 4) as usize;
        img.pixels[i..i + 4].try_into().unwrap()
    }

    #[test]
    fn rgba_rejects_mismatched_buffers() {
        assert!(Rgba::new(2, 2, vec![0; 4]).is_err());
        assert!(Rgba::new(0, 1, vec![]).is_err());
    }

    #[test]
    fn rotation_normalises() {
        assert_eq!(normalize_rotation(0), 0);
        assert_eq!(normalize_rotation(-90), 270);
        assert_eq!(normalize_rotation(450), 90);
        assert_eq!(normalize_rotation(80), 90);
    }

    #[test]
    fn rotate_90_moves_left_pixel_to_top() {
        let out = transform(two_by_one(), 90, false);
        assert_eq!((out.width, out.height), (1, 2));
        assert_eq!(px(&out, 0, 0), WHITE);
        assert_eq!(px(&out, 0, 1), RED);
    }

    #[test]
    fn rotate_270_moves_right_pixel_to_top() {
        let out = transform(two_by_one(), 270, false);
        assert_eq!((out.width, out.height), (1, 2));
        assert_eq!(px(&out, 0, 0), RED);
        assert_eq!(px(&out, 0, 1), WHITE);
    }

    #[test]
    fn rotate_180_mirrors_both_axes() {
        let out = transform(two_by_one(), 180, false);
        assert_eq!(px(&out, 0, 0), RED);
        assert_eq!(px(&out, 1, 0), WHITE);
    }

    #[test]
    fn invert_flips_rgb_and_keeps_alpha() {
        let out = transform(two_by_one(), 0, true);
        assert_eq!(px(&out, 0, 0), [0, 0, 0, 255]);
        assert_eq!(px(&out, 1, 0), [0, 255, 255, 255]);
    }

    #[test]
    fn png_round_trip_keeps_pixels() {
        let img = two_by_one();
        let bytes = encode_png(&img).unwrap();
        assert!(is_png(&bytes));
        assert_eq!(decode_png(&bytes).unwrap(), img);
        assert!(!is_png(b"<svg"));
        assert!(decode_png(b"not a png").is_err());
    }

    #[test]
    fn svg_transform_injects_style_after_root_tag() {
        let svg = r#"<?xml version="1.0"?><svg xmlns="x" width="1"><rect/></svg>"#;
        assert_eq!(transform_svg(svg, 0, false), svg);
        let out = transform_svg(svg, 90, true);
        assert!(out.contains(r#"<svg xmlns="x" width="1"><style>svg { filter: invert(1)"#));
        assert!(out.contains("rotate(90deg)"));
        assert!(out.ends_with("<rect/></svg>"));
    }
}
