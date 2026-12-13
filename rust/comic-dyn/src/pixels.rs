//! Decoding, scaling and colour adjustment of page images.

use image::imageops::{self, FilterType};
use image::{ImageFormat, RgbaImage};
use std::io::Cursor;

fn is_jxl(bytes: &[u8]) -> bool {
    bytes.starts_with(&[0xff, 0x0a]) || bytes.starts_with(&[0, 0, 0, 0x0c, b'J', b'X', b'L', b' '])
}

/// Colour-correction applied after scaling: BRIGHTNESS adds (-1..1 of full
/// range), CONTRAST multiplies around mid grey (1 is neutral), GAMMA >1
/// brightens mid tones (1 is neutral).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Adjust {
    pub brightness: f64,
    pub contrast: f64,
    pub gamma: f64,
}

impl Default for Adjust {
    fn default() -> Self {
        Adjust { brightness: 0.0, contrast: 1.0, gamma: 1.0 }
    }
}

impl Adjust {
    pub fn is_neutral(&self) -> bool {
        *self == Adjust::default()
    }

    fn table(&self) -> [u8; 256] {
        let mut table = [0u8; 256];
        for (i, slot) in table.iter_mut().enumerate() {
            let mut v = i as f64 / 255.0;
            v = v.powf(1.0 / self.gamma.max(0.01));
            v = (v - 0.5) * self.contrast + 0.5 + self.brightness;
            *slot = (v.clamp(0.0, 1.0) * 255.0).round() as u8;
        }
        table
    }
}

pub fn adjust(img: &mut RgbaImage, a: &Adjust) {
    if a.is_neutral() {
        return;
    }
    let table = a.table();
    for px in img.pixels_mut() {
        for c in 0..3 {
            px.0[c] = table[px.0[c] as usize];
        }
    }
}

/// Pixel size without decoding the whole image.
pub fn dimensions(bytes: &[u8]) -> Result<(u32, u32), String> {
    if is_jxl(bytes) {
        let image = jxl_oxide::JxlImage::builder()
            .read(Cursor::new(bytes))
            .map_err(|e| format!("cannot read JPEG XL header: {e}"))?;
        return Ok((image.width(), image.height()));
    }
    image::ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|e| format!("cannot identify image: {e}"))?
        .into_dimensions()
        .map_err(|e| format!("cannot read image size: {e}"))
}

fn flatten_alpha(img: &mut RgbaImage) {
    for px in img.pixels_mut() {
        let a = px.0[3] as u32;
        if a != 255 {
            for c in 0..3 {
                px.0[c] = ((px.0[c] as u32 * a + 255 * (255 - a)) / 255) as u8;
            }
            px.0[3] = 255;
        }
    }
}

fn decode_jxl(bytes: &[u8]) -> Result<RgbaImage, String> {
    let image = jxl_oxide::JxlImage::builder()
        .read(Cursor::new(bytes))
        .map_err(|e| format!("cannot decode JPEG XL: {e}"))?;
    let render = image.render_frame(0).map_err(|e| format!("cannot render JPEG XL: {e}"))?;
    let mut stream = render.stream();
    let (w, h, c) = (stream.width(), stream.height(), stream.channels() as usize);
    let mut buf = vec![0u8; w as usize * h as usize * c];
    stream.write_to_buffer(&mut buf);
    let mut rgba = Vec::with_capacity(w as usize * h as usize * 4);
    for px in buf.chunks_exact(c) {
        match c {
            1 => rgba.extend_from_slice(&[px[0], px[0], px[0], 255]),
            2 => rgba.extend_from_slice(&[px[0], px[0], px[0], px[1]]),
            3 => rgba.extend_from_slice(&[px[0], px[1], px[2], 255]),
            _ => rgba.extend_from_slice(&[px[0], px[1], px[2], px[3]]),
        }
    }
    RgbaImage::from_raw(w, h, rgba).ok_or_else(|| "JPEG XL buffer size mismatch".to_string())
}

/// Decode any supported page image to opaque RGBA (transparency over white).
pub fn decode(bytes: &[u8]) -> Result<RgbaImage, String> {
    let mut img = if is_jxl(bytes) {
        decode_jxl(bytes)?
    } else {
        let format = image::guess_format(bytes).map_err(|e| format!("unknown image format: {e}"))?;
        if !matches!(
            format,
            ImageFormat::Jpeg | ImageFormat::Png | ImageFormat::WebP | ImageFormat::Gif | ImageFormat::Bmp
        ) {
            return Err(format!("unsupported image format {format:?}"));
        }
        image::load_from_memory_with_format(bytes, format)
            .map_err(|e| format!("cannot decode image: {e}"))?
            .to_rgba8()
    };
    flatten_alpha(&mut img);
    Ok(img)
}

/// Pages side by side, scaled to the tallest one's height.
pub fn compose(images: Vec<RgbaImage>) -> RgbaImage {
    if images.len() == 1 {
        return images.into_iter().next().unwrap();
    }
    let height = images.iter().map(|i| i.height()).max().unwrap_or(1);
    let scaled: Vec<RgbaImage> = images
        .into_iter()
        .map(|i| {
            if i.height() == height {
                i
            } else {
                let w = ((i.width() as f64 * height as f64 / i.height() as f64).round() as u32).max(1);
                imageops::resize(&i, w, height, FilterType::Triangle)
            }
        })
        .collect();
    let width = scaled.iter().map(|i| i.width()).sum();
    let mut out = RgbaImage::from_pixel(width, height, image::Rgba([255, 255, 255, 255]));
    let mut x = 0;
    for img in &scaled {
        imageops::replace(&mut out, img, x as i64, 0);
        x += img.width();
    }
    out
}

/// IMG scaled by SCALE (the filter depends on the direction).
pub fn scale(img: &RgbaImage, scale: f64) -> RgbaImage {
    let w = ((img.width() as f64 * scale).round() as u32).clamp(1, 20000);
    let h = ((img.height() as f64 * scale).round() as u32).clamp(1, 20000);
    if (w, h) == img.dimensions() {
        return img.clone();
    }
    let filter = if scale < 1.0 { FilterType::Lanczos3 } else { FilterType::CatmullRom };
    imageops::resize(img, w, h, filter)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn neutral_adjust_changes_nothing() {
        let mut img = RgbaImage::from_pixel(2, 2, image::Rgba([10, 100, 200, 255]));
        adjust(&mut img, &Adjust::default());
        assert_eq!(img.get_pixel(0, 0).0, [10, 100, 200, 255]);
    }

    #[test]
    fn brightness_contrast_gamma_follow_their_formulas() {
        let mut img = RgbaImage::from_pixel(1, 1, image::Rgba([128, 128, 128, 255]));
        adjust(&mut img, &Adjust { brightness: 0.2, contrast: 1.0, gamma: 1.0 });
        assert_eq!(img.get_pixel(0, 0).0[0], 179);
        let mut img = RgbaImage::from_pixel(1, 1, image::Rgba([64, 64, 64, 255]));
        adjust(&mut img, &Adjust { brightness: 0.0, contrast: 2.0, gamma: 1.0 });
        assert_eq!(img.get_pixel(0, 0).0[0], 0);
        let mut img = RgbaImage::from_pixel(1, 1, image::Rgba([64, 64, 64, 255]));
        adjust(&mut img, &Adjust { brightness: 0.0, contrast: 1.0, gamma: 2.0 });
        assert_eq!(img.get_pixel(0, 0).0[0], 128);
    }

    #[test]
    fn transparency_is_flattened_over_white() {
        let mut img = RgbaImage::from_pixel(1, 1, image::Rgba([0, 0, 0, 0]));
        flatten_alpha(&mut img);
        assert_eq!(img.get_pixel(0, 0).0, [255, 255, 255, 255]);
    }

    #[test]
    fn compose_equalises_heights() {
        let a = RgbaImage::from_pixel(10, 20, image::Rgba([255, 0, 0, 255]));
        let b = RgbaImage::from_pixel(10, 10, image::Rgba([0, 0, 255, 255]));
        let c = compose(vec![a, b]);
        assert_eq!(c.dimensions(), (30, 20));
        assert_eq!(c.get_pixel(0, 0).0, [255, 0, 0, 255]);
        assert_eq!(c.get_pixel(29, 19).0, [0, 0, 255, 255]);
    }
}
