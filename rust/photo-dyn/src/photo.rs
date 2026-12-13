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

/// Where a rendered view looks at the document and how it is drawn.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct View {
    /// The document rectangle shown, in pixels at 100%; it may reach past the canvas.
    pub rect: (f64, f64, f64, f64),
    /// Size of the unrotated raster.
    pub size: (u32, u32),
    pub dark: bool,
    /// View rotation: a multiple of 90 degrees, clockwise.
    pub rotation: i64,
}

/// The last view rendered without its overlays, reused while only the overlays change (a drag
/// redraws the rubber band over the same picture).
struct CachedView {
    view: View,
    rgba: Vec<u8>,
}

pub struct Photo {
    session: Session,
    source_read_only: bool,
    warnings: Vec<String>,
    cache: Option<CachedView>,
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
        Ok(Photo { session, source_read_only: false, warnings: Vec::new(), cache: None })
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
        Ok(Photo { session, source_read_only, warnings, cache: None })
    }

    /// Open image BYTES whose file name is NAME (the extension picks the decoder).
    pub fn open_bytes(name: &str, bytes: &[u8]) -> R<Photo> {
        let r = photocraft_io::import_with_options(name, bytes, &photocraft_io::ImportOptions::default()).map_err(err)?;
        let mut session = new_session();
        session.add_document(r.document, None);
        Ok(Photo { session, source_read_only: r.source_read_only, warnings: r.warnings, cache: None })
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
        self.cache = None;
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

    /// Render VIEW as an opaque PNG and draw OVERLAYS (a JSON array of shapes) over it.  The
    /// picture is the document rectangle scaled to the view's size: transparency shows a
    /// checkerboard, and what lies outside the canvas shows the desk colour.
    pub fn render_view(&mut self, view: View, overlays: &Value) -> R<Vec<u8>> {
        let (w, h) = view.size;
        if w == 0 || h == 0 || w > 16384 || h > 16384 {
            return Err(format!("unsupported render size {w}x{h}"));
        }
        if !matches!(view.rotation, 0 | 90 | 180 | 270) {
            return Err(format!("unsupported view rotation {}", view.rotation));
        }
        if self.cache.as_ref().is_none_or(|c| c.view != view) {
            let rgba = self.render_base(&view)?;
            self.cache = Some(CachedView { view, rgba });
        }
        let mut rgba = self.cache.as_ref().map(|c| c.rgba.clone()).unwrap_or_default();
        draw_overlays(&mut rgba, view, overlays)?;
        let image = office_common::image::Rgba::new(w, h, rgba)?;
        let image = office_common::image::transform(image, view.rotation, false);
        office_common::image::encode_png(&image)
    }

    fn render_base(&self, view: &View) -> R<Vec<u8>> {
        let (x0, y0, x1, y1) = view.rect;
        let (out_w, out_h) = view.size;
        let doc = self.document()?;
        let canvas = doc.bounds();
        let rect = Rect::new(
            (x0.floor() as i32).max(canvas.x0),
            (y0.floor() as i32).max(canvas.y0),
            (x1.ceil() as i32).min(canvas.x1),
            (y1.ceil() as i32).min(canvas.y1),
        );
        if rect.is_empty() {
            return Ok(resample(None, canvas, rect, view.rect, out_w, out_h, view.dark));
        }
        let scale = f64::from(out_w) / (x1 - x0).max(1e-9);
        let buffer = if rect == canvas && scale < 1.0 {
            let longest = f64::from(canvas.width().max(canvas.height()));
            photocraft_compose::thumbnail_buffer(&doc, ((longest * scale).ceil() as u32).max(1))
        } else {
            if u64::from(rect.width()) * u64::from(rect.height()) > MAX_REGION_PIXELS {
                return Err("the region is too large to render at once".into());
            }
            photocraft_compose::render(&doc, rect)
        };
        Ok(resample(Some(&buffer), canvas, rect, view.rect, out_w, out_h, view.dark))
    }

    /// Render the document rectangle X0,Y0,X1,Y1 scaled to OUT_W x OUT_H, no overlays.
    pub fn render_region(&mut self, x0: f64, y0: f64, x1: f64, y1: f64, out_w: u32, out_h: u32, dark: bool) -> R<Vec<u8>> {
        self.render_view(View { rect: (x0, y0, x1, y1), size: (out_w, out_h), dark, rotation: 0 }, &Value::Null)
    }

    /// The whole image scaled to fit MAX_SIDE pixels on its longer side, as PNG.
    pub fn render_fit(&mut self, max_side: u32, dark: bool) -> R<Vec<u8>> {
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
        let rgba = resample(Some(&buffer), region, region, (f64::from(region.x0), f64::from(region.y0), f64::from(region.x1), f64::from(region.y1)), ow, oh, dark);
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
/// any resolution), over the document rectangle VIEW into an opaque OUT_W x OUT_H RGBA8 raster:
/// transparency shows a checkerboard, the part of VIEW outside CANVAS the desk colour.
fn resample(src: Option<&Buffer>, canvas: Rect, covers: Rect, view: (f64, f64, f64, f64), out_w: u32, out_h: u32, dark: bool) -> Vec<u8> {
    let (vx0, vy0, vx1, vy1) = view;
    let sx_per_out = (vx1 - vx0) / f64::from(out_w);
    let sy_per_out = (vy1 - vy0) / f64::from(out_h);
    let (tone_a, tone_b) = if dark { (0x33u8, 0x44u8) } else { (0xffu8, 0xe6u8) };
    let desk = if dark { [0x1e, 0x1e, 0x1e, 0xff] } else { [0xb8, 0xb8, 0xb8, 0xff] };
    let mut out = vec![0u8; out_w as usize * out_h as usize * 4];
    let (sw, sh, fx, fy) = match src {
        Some(b) => {
            let (sw, sh) = (i64::from(b.rect.width()), i64::from(b.rect.height()));
            (sw, sh, sw as f64 / f64::from(covers.width().max(1)), sh as f64 / f64::from(covers.height().max(1)))
        }
        None => (0, 0, 0.0, 0.0),
    };
    for oy in 0..out_h {
        let dy0 = vy0 + f64::from(oy) * sy_per_out;
        let centre_y = dy0 + sy_per_out / 2.0;
        let sy0 = ((dy0 - f64::from(covers.y0)) * fy).clamp(0.0, sh as f64);
        let sy1 = ((dy0 + sy_per_out - f64::from(covers.y0)) * fy).clamp(0.0, sh as f64);
        for ox in 0..out_w {
            let i = (oy as usize * out_w as usize + ox as usize) * 4;
            let dx0 = vx0 + f64::from(ox) * sx_per_out;
            let centre_x = dx0 + sx_per_out / 2.0;
            let inside = centre_x >= f64::from(canvas.x0) && centre_x < f64::from(canvas.x1) && centre_y >= f64::from(canvas.y0) && centre_y < f64::from(canvas.y1);
            let Some(src) = src.filter(|_| inside && sw > 0 && sh > 0) else {
                out[i..i + 4].copy_from_slice(&desk);
                continue;
            };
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

fn parse_color(text: &str) -> [u8; 3] {
    let hex = text.trim_start_matches('#');
    let channel = |i: usize| hex.get(i..i + 2).and_then(|h| u8::from_str_radix(h, 16).ok()).unwrap_or(0);
    if hex.len() == 6 { [channel(0), channel(2), channel(4)] } else { [0x1a, 0x73, 0xe8] }
}

fn put(rgba: &mut [u8], w: u32, h: u32, x: i64, y: i64, color: [u8; 3]) {
    if x >= 0 && y >= 0 && x < i64::from(w) && y < i64::from(h) {
        let i = (y as usize * w as usize + x as usize) * 4;
        rgba[i..i + 3].copy_from_slice(&color);
    }
}

/// A line from A to B in raster pixels; DASH alternates black and white 4-pixel runs (marching
/// ants), otherwise the line is COLOR and two pixels thick.
fn line(rgba: &mut [u8], w: u32, h: u32, a: (f64, f64), b: (f64, f64), color: [u8; 3], dash: bool, phase: &mut u64) {
    let (dx, dy) = (b.0 - a.0, b.1 - a.1);
    let steps = dx.abs().max(dy.abs()).ceil().max(1.0) as u64;
    for s in 0..=steps {
        let t = s as f64 / steps as f64;
        let (x, y) = ((a.0 + dx * t).round() as i64, (a.1 + dy * t).round() as i64);
        if dash {
            let shade = if (*phase / 4) % 2 == 0 { [0, 0, 0] } else { [255, 255, 255] };
            put(rgba, w, h, x, y, shade);
        } else {
            for (ox, oy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                put(rgba, w, h, x + ox, y + oy, color);
            }
        }
        *phase += 1;
    }
}

/// Draw OVERLAYS (a JSON array) over the raster of VIEW.  Shapes are in document pixels:
/// `{"rect":[x0,y0,x1,y1],"ellipse":bool,"handles":bool,"dash":bool,"color":"#rrggbb"}`,
/// `{"poly":[[x,y],...],"closed":bool,"dash":bool,"color":...}` and
/// `{"cross":[x,y],"size":px,"color":...}`.
fn draw_overlays(rgba: &mut [u8], view: View, overlays: &Value) -> R<()> {
    let Some(shapes) = overlays.as_array() else {
        return Ok(());
    };
    let (w, h) = view.size;
    let scale = f64::from(w) / (view.rect.2 - view.rect.0).max(1e-9);
    let to_px = |x: f64, y: f64| ((x - view.rect.0) * scale, (y - view.rect.1) * scale);
    let number = |v: &Value| v.as_f64().ok_or_else(|| format!("overlay coordinate {v} is not a number"));
    for shape in shapes {
        let color = parse_color(shape.get("color").and_then(Value::as_str).unwrap_or(""));
        let dash = shape.get("dash").and_then(Value::as_bool).unwrap_or(false);
        let mut phase = 0u64;
        if let Some(rect) = shape.get("rect").and_then(Value::as_array) {
            let c = rect.iter().map(number).collect::<R<Vec<_>>>()?;
            let [x0, y0, x1, y1] = c[..] else {
                return Err("an overlay rect needs four numbers".into());
            };
            let (a, b) = (to_px(x0.min(x1), y0.min(y1)), to_px(x0.max(x1), y0.max(y1)));
            if shape.get("ellipse").and_then(Value::as_bool).unwrap_or(false) {
                let (cx, cy, rx, ry) = ((a.0 + b.0) / 2.0, (a.1 + b.1) / 2.0, (b.0 - a.0) / 2.0, (b.1 - a.1) / 2.0);
                let point = |i: usize| (cx + rx * (i as f64 * std::f64::consts::TAU / 96.0).cos(), cy + ry * (i as f64 * std::f64::consts::TAU / 96.0).sin());
                for i in 0..96 {
                    line(rgba, w, h, point(i), point(i + 1), color, dash, &mut phase);
                }
            } else {
                for (p, q) in [(a, (b.0, a.1)), ((b.0, a.1), b), (b, (a.0, b.1)), ((a.0, b.1), a)] {
                    line(rgba, w, h, p, q, color, dash, &mut phase);
                }
            }
            if shape.get("handles").and_then(Value::as_bool).unwrap_or(false) {
                let (mx, my) = ((a.0 + b.0) / 2.0, (a.1 + b.1) / 2.0);
                for (hx, hy) in [(a.0, a.1), (mx, a.1), (b.0, a.1), (a.0, my), (b.0, my), (a.0, b.1), (mx, b.1), (b.0, b.1)] {
                    for oy in -3i64..=3 {
                        for ox in -3i64..=3 {
                            let edge = ox.abs() == 3 || oy.abs() == 3;
                            put(rgba, w, h, hx.round() as i64 + ox, hy.round() as i64 + oy, if edge { [255, 255, 255] } else { color });
                        }
                    }
                }
            }
        } else if let Some(points) = shape.get("poly").and_then(Value::as_array) {
            let pts = points
                .iter()
                .map(|p| {
                    let xy = p.as_array().ok_or("an overlay point is [x, y]")?;
                    let (x, y) = (number(xy.first().ok_or("an overlay point needs x")?)?, number(xy.get(1).ok_or("an overlay point needs y")?)?);
                    Ok(to_px(x, y))
                })
                .collect::<R<Vec<_>>>()?;
            for pair in pts.windows(2) {
                line(rgba, w, h, pair[0], pair[1], color, dash, &mut phase);
            }
            if shape.get("closed").and_then(Value::as_bool).unwrap_or(false) && pts.len() > 2 {
                line(rgba, w, h, pts[pts.len() - 1], pts[0], color, dash, &mut phase);
            }
        } else if let Some(at) = shape.get("cross").and_then(Value::as_array) {
            let (x, y) = (number(at.first().ok_or("an overlay cross needs x")?)?, number(at.get(1).ok_or("an overlay cross needs y")?)?);
            let size = shape.get("size").and_then(Value::as_f64).unwrap_or(6.0);
            let c = to_px(x, y);
            line(rgba, w, h, (c.0 - size, c.1), (c.0 + size, c.1), color, dash, &mut phase);
            line(rgba, w, h, (c.0, c.1 - size), (c.0, c.1 + size), color, dash, &mut phase);
        } else {
            return Err("an overlay shape is a rect, a poly or a cross".into());
        }
    }
    Ok(())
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
        "flip" => match op.get("axis").and_then(Value::as_str) {
            Some("horizontal") => ("image.imageRotation.flipCanvasHorizontal", json!({})),
            Some("vertical") => ("image.imageRotation.flipCanvasVertical", json!({})),
            _ => return Err("operation flip needs \"axis\": \"horizontal\" or \"vertical\"".into()),
        },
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

/// Command ids that run through the history machinery but leave the pixels alone (selections,
/// view state, tool options, queries); the command map offers them in read-only mode too.
const NON_MUTATING: &[&str] = &[
    "select.", "view.", "tools.", "tool.", "layer.select", "layer.pickAt", "document.", "history.select", "history.step",
    "file.fileInfo", "file.export", "file.print", "file.saveACopy", "file.revealInFinder", "file.approve", "file.templates",
    "edit.preferences", "edit.checkSpelling", "edit.keyboard", "edit.menus", "edit.toolbar", "edit.colorSettings",
    "edit.profileInfo", "edit.installedProfiles", "edit.copy", "edit.purge", "edit.presets", "layer.list",
    "image.analysis.info", "plugin.", "prefs.", "jobs.", "count.", "session.", "command.", "measurementLog",
];

/// Whether engine command ID edits the document (`journal` is the engine's own flag for steps it
/// records in the history).
pub fn is_mutating(id: &str, journal: bool) -> bool {
    journal && !NON_MUTATING.iter().any(|prefix| id.starts_with(prefix)) && !id.ends_with(".list")
}

/// The engine catalog in the shape `tools/import-engine-catalog.el` reads.
pub fn catalog_dump() -> Value {
    Value::Array(
        photocraft_engine::command_specs()
            .iter()
            .map(|c| {
                json!({
                    "id": c.id, "label": c.label, "menu": c.menu, "shortcut": c.shortcut,
                    "params": c.params, "mutates": is_mutating(c.id, c.journal),
                })
            })
            .collect(),
    )
}
