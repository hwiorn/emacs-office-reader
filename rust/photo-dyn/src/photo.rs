//! One image document of the photocraft engine: open, render, run commands, save.
//!
//! `file.open`, `file.save` and `file.saveAs` are shell commands of photocraft (the UI carries
//! them out), so this module implements them over `photocraft-io` and `photocraft-format` and
//! then hands the document to the engine's `Session`.

use std::path::Path;

use photocraft_compose::Buffer;
use photocraft_engine::Session;
use photocraft_geom::Rect;
use serde_json::{Value, json};

pub type R<T> = Result<T, String>;

/// Run `f`, turning a panic into an error (the module's own copy of `office_common::catch`).
pub fn guard<T>(f: impl FnOnce() -> R<T>) -> R<T> {
    office_common::catch(f)
}

/// The most pixels one view render may read from the document.
const MAX_REGION_PIXELS: u64 = 1 << 28;

pub struct Photo {
    session: Session,
    source_read_only: bool,
    warnings: Vec<String>,
}

fn err<E: ToString>(e: E) -> String {
    e.to_string()
}

fn new_session() -> Session {
    Session::new()
}

impl Photo {
    /// A new document of WIDTH x HEIGHT pixels filled with BACKGROUND ("white", "transparent", ...).
    pub fn new(width: u32, height: u32, background: &str) -> R<Photo> {
        let mut session = new_session();
        session
            .execute("file.new", json!({"width": width, "height": height, "background": background}))
            .map_err(err)?;
        Ok(Photo { session, source_read_only: false, warnings: Vec::new() })
    }

    /// Open the image file or `.pcraft` bundle at PATH.
    pub fn open(path: &str) -> R<Photo> {
        let p = Path::new(path);
        let (document, warnings, source_read_only) = if p.is_dir() {
            let document = photocraft_format::load_path(p).map_err(err)?;
            let warnings = photocraft_io::open_warnings(&document);
            (document, warnings, false)
        } else {
            let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            let r = photocraft_io::import_file(&name, p, &photocraft_io::ImportOptions::default(), &photocraft_raster::Interrupt::NONE)
                .map_err(err)?;
            (r.document, r.warnings, r.source_read_only)
        };
        let mut session = new_session();
        session.add_document(document, Some(path.to_string()));
        Ok(Photo { session, source_read_only, warnings })
    }

    /// Open image BYTES whose file name is NAME (the extension picks the decoder).
    pub fn open_bytes(name: &str, bytes: &[u8]) -> R<Photo> {
        let r = photocraft_io::import_with_options(name, bytes, &photocraft_io::ImportOptions::default()).map_err(err)?;
        let mut session = new_session();
        session.add_document(r.document, None);
        Ok(Photo { session, source_read_only: r.source_read_only, warnings: r.warnings })
    }

    pub fn warnings(&self) -> &[String] {
        &self.warnings
    }

    pub fn source_read_only(&self) -> bool {
        self.source_read_only
    }

    fn document(&self) -> R<std::sync::Arc<photocraft_doc::Document>> {
        Ok(self.session.active().ok_or("no document is open")?.doc().clone())
    }

    /// `document.inspect` of the engine: size, mode, layers, history, selection.
    pub fn inspect(&mut self) -> R<Value> {
        let mut v = self.session.execute("document.inspect", json!({})).map_err(err)?;
        if let Some(obj) = v.as_object_mut() {
            obj.insert("sourceReadOnly".into(), Value::Bool(self.source_read_only));
            obj.insert("modified".into(), Value::Bool(self.modified()));
        }
        Ok(v)
    }

    /// Run engine command ID with PARAMS; the result is the engine's JSON.
    pub fn execute(&mut self, id: &str, params: Value) -> R<Value> {
        let params = if params.is_null() { json!({}) } else { params };
        self.session.execute(id, params).map_err(err)
    }

    /// Every engine command: [{id,label,menu,shortcut,params,journal,enabled}].
    pub fn commands(&self) -> Value {
        let list: Vec<Value> = photocraft_engine::command_specs()
            .iter()
            .map(|c| {
                json!({
                    "id": c.id, "label": c.label, "menu": c.menu, "shortcut": c.shortcut,
                    "params": c.params, "journal": c.journal,
                    "enabled": (c.enabled)(&self.session).is_ok(),
                })
            })
            .collect();
        Value::Array(list)
    }

    pub fn modified(&self) -> bool {
        self.session.active().is_some_and(|st| st.is_dirty())
    }

    pub fn size(&self) -> R<(u32, u32)> {
        let b = self.document()?.bounds();
        Ok((b.width(), b.height()))
    }

    /// Render the document rectangle X0,Y0,X1,Y1 (pixels, clipped to the canvas) scaled to
    /// OUT_W x OUT_H as an opaque PNG; transparency shows a checkerboard (DARK picks its tones).
    pub fn render_region(&self, x0: f64, y0: f64, x1: f64, y1: f64, out_w: u32, out_h: u32, dark: bool) -> R<Vec<u8>> {
        if out_w == 0 || out_h == 0 || out_w > 16384 || out_h > 16384 {
            return Err(format!("unsupported render size {out_w}x{out_h}"));
        }
        let doc = self.document()?;
        let canvas = doc.bounds();
        let rect = Rect::new(
            (x0.floor() as i32).max(canvas.x0),
            (y0.floor() as i32).max(canvas.y0),
            (x1.ceil() as i32).min(canvas.x1),
            (y1.ceil() as i32).min(canvas.y1),
        );
        if rect.is_empty() {
            return Err("the region lies outside the image".into());
        }
        let whole = rect == canvas;
        let scale = f64::from(out_w) / (x1 - x0).max(1e-9);
        let (buffer, covers) = if whole && scale < 1.0 {
            let longest = f64::from(canvas.width().max(canvas.height()));
            (photocraft_compose::thumbnail_buffer(&doc, ((longest * scale).ceil() as u32).max(1)), rect)
        } else {
            if u64::from(rect.width()) * u64::from(rect.height()) > MAX_REGION_PIXELS {
                return Err("the region is too large to render at once".into());
            }
            (photocraft_compose::render(&doc, rect), rect)
        };
        let rgba = resample(&buffer, covers, (x0, y0, x1, y1), out_w, out_h, dark);
        office_common::image::encode_png(&office_common::image::Rgba::new(out_w, out_h, rgba)?)
    }

    /// The whole image scaled to fit MAX_SIDE pixels on its longer side, as PNG.
    pub fn render_fit(&self, max_side: u32, dark: bool) -> R<Vec<u8>> {
        let (w, h) = self.size()?;
        let longest = f64::from(w.max(h));
        let scale = (f64::from(max_side) / longest).min(1.0);
        let (ow, oh) = (((f64::from(w) * scale).round() as u32).max(1), ((f64::from(h) * scale).round() as u32).max(1));
        self.render_region(0.0, 0.0, f64::from(w), f64::from(h), ow, oh, dark)
    }

    /// The layer ID alone (effects, mask and opacity included) fitted into MAX_SIDE pixels.
    pub fn layer_thumbnail(&self, id: u64, max_side: u32, dark: bool) -> R<Vec<u8>> {
        let doc = self.document()?;
        let layer = doc.layer(photocraft_doc::LayerId(id as _)).ok_or_else(|| format!("no layer {id}"))?;
        let canvas = doc.bounds();
        let region = photocraft_compose::composite_bounds(layer, canvas).unwrap_or(canvas).intersect(&canvas);
        let region = if region.is_empty() { canvas } else { region };
        if u64::from(region.width()) * u64::from(region.height()) > MAX_REGION_PIXELS {
            return Err("the layer is too large to render".into());
        }
        let buffer = photocraft_compose::render_layer(layer, region);
        let longest = region.width().max(region.height()).max(1);
        let scale = (f64::from(max_side) / f64::from(longest)).min(1.0);
        let (ow, oh) = (((f64::from(region.width()) * scale).round() as u32).max(1), ((f64::from(region.height()) * scale).round() as u32).max(1));
        let rgba = resample(&buffer, region, (f64::from(region.x0), f64::from(region.y0), f64::from(region.x1), f64::from(region.y1)), ow, oh, dark);
        office_common::image::encode_png(&office_common::image::Rgba::new(ow, oh, rgba)?)
    }

    /// Per-channel 256-bin histograms of the flattened image: {r,g,b,luma}.
    pub fn histogram(&self) -> R<Value> {
        let doc = self.document()?;
        let img = photocraft_compose::thumbnail(&doc, 1024);
        let mut bins = [[0u64; 256]; 4];
        for px in img.pixels.chunks_exact(4) {
            if px[3] == 0 {
                continue;
            }
            for c in 0..3 {
                bins[c][px[c] as usize] += 1;
            }
            let luma = (0.2126 * f64::from(px[0]) + 0.7152 * f64::from(px[1]) + 0.0722 * f64::from(px[2])).round() as usize;
            bins[3][luma.min(255)] += 1;
        }
        Ok(json!({"r": bins[0].to_vec(), "g": bins[1].to_vec(), "b": bins[2].to_vec(), "luma": bins[3].to_vec()}))
    }

    /// Save to PATH in the format of its extension, or FORMAT when given.  OPTIONS keys: `quality`
    /// (JPEG 1-100), `webpLossless`, `webpQuality`, `layers` (layered TIFF), `stripExif`.
    /// A save of the document's own path or to a `.pcraft`/`.psd` target marks the document
    /// saved; `copy` writes a copy that leaves the document's file and state alone.
    pub fn save(&mut self, path: &str, format: Option<&str>, options: &Value, copy: bool) -> R<Vec<String>> {
        let doc = self.document()?;
        let p = Path::new(path);
        let ext = format
            .map(|f| f.trim_start_matches('.').to_ascii_lowercase())
            .or_else(|| p.extension().map(|e| e.to_string_lossy().to_ascii_lowercase()))
            .ok_or_else(|| format!("cannot tell the format of {path}"))?;
        let own_path = self.session.active().and_then(|st| st.path.clone());
        if self.source_read_only && !copy && own_path.as_deref() == Some(path) {
            return Err(format!("{path} is read-only in this format; save it under another name"));
        }
        let mut opts = photocraft_io::ExportOptions::default();
        if let Some(q) = options.get("quality").and_then(Value::as_u64) {
            opts.encode.jpeg_quality = q.clamp(1, 100) as u8;
        }
        if let Some(b) = options.get("webpLossless").and_then(Value::as_bool) {
            opts.encode.webp_lossless = b;
        }
        if let Some(q) = options.get("webpQuality").and_then(Value::as_u64) {
            opts.encode.webp_quality = q.min(100) as u8;
        }
        if let Some(b) = options.get("layers").and_then(Value::as_bool) {
            opts.tiff_layers = b;
        }
        if let Some(b) = options.get("stripExif").and_then(Value::as_bool) {
            opts.strip_exif = b;
        }
        opts.document_path = Some(p.to_path_buf());
        let warnings = if ext == photocraft_format::EXTENSION {
            let mut named = (*doc).clone();
            if let Some(name) = p.file_name() {
                named.name = name.to_string_lossy().into_owned();
            }
            let save_opts = photocraft_format::SaveOptions {
                thumbnail: Some(photocraft_compose::thumbnail(&doc, 256)),
                composite: Some(photocraft_compose::thumbnail(&doc, 1024)),
                ..Default::default()
            };
            photocraft_format::PcraftWriter::new().save_path(&named, p, &save_opts).map_err(err)?;
            Vec::new()
        } else {
            let r = photocraft_io::export_with_renderer(&doc, &ext, &opts, &photocraft_raster::Interrupt::NONE, None).map_err(err)?;
            photocraft_format::atomic_write(p, &r.bytes).map_err(err)?;
            r.warnings
        };
        if !copy {
            self.session.saved_to(path.to_string());
            self.source_read_only = false;
        }
        Ok(warnings)
    }

    /// Encode the document as BYTES in the format EXT ("png", "jpg", "webp", ...).
    pub fn encode(&self, ext: &str, options: &Value) -> R<Vec<u8>> {
        let doc = self.document()?;
        let mut opts = photocraft_io::ExportOptions::default();
        if let Some(q) = options.get("quality").and_then(Value::as_u64) {
            opts.encode.jpeg_quality = q.clamp(1, 100) as u8;
        }
        let ext = ext.trim_start_matches('.').to_ascii_lowercase();
        let r = photocraft_io::export_with_renderer(&doc, &ext, &opts, &photocraft_raster::Interrupt::NONE, None).map_err(err)?;
        Ok(r.bytes.to_vec())
    }
}

/// Area-average the straight-alpha SRC buffer, which holds the document rectangle COVERS (at
/// any resolution), over the document rectangle VIEW into an opaque OUT_W x OUT_H RGBA8 raster
/// over a checkerboard.
fn resample(src: &Buffer, covers: Rect, view: (f64, f64, f64, f64), out_w: u32, out_h: u32, dark: bool) -> Vec<u8> {
    let (vx0, vy0, vx1, vy1) = view;
    let (sw, sh) = (i64::from(src.rect.width()), i64::from(src.rect.height()));
    let fx = sw as f64 / f64::from(covers.width().max(1));
    let fy = sh as f64 / f64::from(covers.height().max(1));
    let sx_per_out = (vx1 - vx0) / f64::from(out_w);
    let sy_per_out = (vy1 - vy0) / f64::from(out_h);
    let (tone_a, tone_b) = if dark { (0x33u8, 0x44u8) } else { (0xffu8, 0xe6u8) };
    let mut out = vec![0u8; out_w as usize * out_h as usize * 4];
    for oy in 0..out_h {
        let dy0 = vy0 + f64::from(oy) * sy_per_out;
        let sy0 = ((dy0 - f64::from(covers.y0)) * fy).clamp(0.0, sh as f64);
        let sy1 = ((dy0 + sy_per_out - f64::from(covers.y0)) * fy).clamp(0.0, sh as f64);
        for ox in 0..out_w {
            let dx0 = vx0 + f64::from(ox) * sx_per_out;
            let sx0 = ((dx0 - f64::from(covers.x0)) * fx).clamp(0.0, sw as f64);
            let sx1 = ((dx0 + sx_per_out - f64::from(covers.x0)) * fx).clamp(0.0, sw as f64);
            let (mut r, mut g, mut b, mut a, mut wsum) = (0.0f64, 0.0f64, 0.0f64, 0.0f64, 0.0f64);
            let ix0 = (sx0.floor() as i64).min(sw - 1);
            let iy0 = (sy0.floor() as i64).min(sh - 1);
            let ix1 = (sx1.ceil() as i64).clamp(ix0 + 1, sw);
            let iy1 = (sy1.ceil() as i64).clamp(iy0 + 1, sh);
            for iy in iy0..iy1 {
                let wy = (sy1.min((iy + 1) as f64) - sy0.max(iy as f64)).max(1e-6);
                for ix in ix0..ix1 {
                    let wx = (sx1.min((ix + 1) as f64) - sx0.max(ix as f64)).max(1e-6);
                    let px = src.px[(iy * sw + ix) as usize];
                    let w = wx * wy;
                    let pa = f64::from(px[3].clamp(0.0, 1.0));
                    r += f64::from(px[0].clamp(0.0, 1.0)) * pa * w;
                    g += f64::from(px[1].clamp(0.0, 1.0)) * pa * w;
                    b += f64::from(px[2].clamp(0.0, 1.0)) * pa * w;
                    a += pa * w;
                    wsum += w;
                }
            }
            let i = (oy as usize * out_w as usize + ox as usize) * 4;
            let t = f64::from(if ((ox / 8) + (oy / 8)) % 2 == 0 { tone_a } else { tone_b }) / 255.0;
            // r, g, b hold colour premultiplied by alpha, so they already are the colour's
            // contribution; the checkerboard fills the rest.
            let (cr, cg, cb, alpha) = (r / wsum, g / wsum, b / wsum, a / wsum);
            let blend = |c: f64| ((c + t * (1.0 - alpha)).clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
            out[i] = blend(cr);
            out[i + 1] = blend(cg);
            out[i + 2] = blend(cb);
            out[i + 3] = 255;
        }
    }
    out
}

/// The engine command and parameters of one comic-page operation, or an error naming the
/// operation or parameter that is wrong.
pub fn page_operation(op: &Value) -> R<(&'static str, Value)> {
    let name = op.get("op").and_then(Value::as_str).ok_or("an operation needs an \"op\" name")?;
    let number = |key: &str| op.get(key).and_then(Value::as_f64).ok_or_else(|| format!("operation {name} needs a number \"{key}\""));
    let pass = |keys: &[&str]| -> Value {
        let mut out = serde_json::Map::new();
        for key in keys {
            if let Some(v) = op.get(*key) {
                out.insert((*key).to_string(), v.clone());
            }
        }
        Value::Object(out)
    };
    Ok(match name {
        "rotate" => {
            let degrees = number("degrees")?.rem_euclid(360.0);
            if degrees == 0.0 {
                ("session.noop", json!({}))
            } else if degrees == 90.0 {
                ("image.imageRotation.90cw", json!({}))
            } else if degrees == 180.0 {
                ("image.imageRotation.180", json!({}))
            } else if degrees == 270.0 {
                ("image.imageRotation.90ccw", json!({}))
            } else {
                ("image.rotation.arbitrary", json!({"angle": degrees.min(359.99), "direction": "cw"}))
            }
        }
        "crop" => {
            for key in ["x", "y", "width", "height"] {
                number(key)?;
            }
            ("image.crop", pass(&["x", "y", "width", "height"]))
        }
        "levels" => ("image.adjustments.levels", pass(&["inBlack", "gamma", "inWhite", "outBlack", "outWhite"])),
        "curves" => {
            if !op.get("points").is_some_and(Value::is_array) {
                return Err("operation curves needs \"points\": [[in, out], ...]".into());
            }
            ("image.adjustments.curves", pass(&["points"]))
        }
        "brightness-contrast" => ("image.adjustments.brightnessContrast", pass(&["brightness", "contrast"])),
        "sharpen" => ("filter.sharpen.unsharpMask", pass(&["amount", "radius", "threshold"])),
        "auto-levels" => ("image.autoTone", json!({})),
        other => return Err(format!("unknown operation {other}")),
    })
}

/// Apply OPS (a JSON array of operations, see [`page_operation`]) to the image BYTES (whose
/// file extension is EXT) and encode the result in the same format.
pub fn process_image(bytes: &[u8], ext: &str, ops: &Value) -> R<Vec<u8>> {
    let ext = ext.trim_start_matches('.').to_ascii_lowercase();
    let ops = ops.as_array().ok_or("operations must be a JSON array")?;
    let plan = ops.iter().map(page_operation).collect::<R<Vec<_>>>()?;
    let mut photo = Photo::open_bytes(&format!("page.{ext}"), bytes)?;
    for (id, params) in plan {
        if id == "session.noop" {
            continue;
        }
        photo.execute(id, params).map_err(|e| format!("{id}: {e}"))?;
    }
    photo.encode(&ext, &json!({}))
}
