//! A comic: ordered pages, ComicInfo metadata, undoable edits, saving.

use crate::container::{self, Container, Kind};
use crate::info::{ComicInfo, PageMeta};
use crate::natural::{extension, is_page_name, natural_cmp};
use crate::pixels::{self, Adjust};
use crate::store::{self, OutEntry, Source};
use image::RgbaImage;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::Arc;

const RAW_CACHE: usize = 6;

#[derive(Clone)]
pub struct Page {
    id: u64,
    name: String,
    source: Source,
    meta: PageMeta,
    dims: Option<(u32, u32)>,
}

#[derive(Clone)]
struct Snapshot {
    pages: Vec<Page>,
    info: ComicInfo,
    rev: u64,
}

struct Other {
    name: String,
    source: Source,
}

pub struct Comic {
    path: PathBuf,
    container: Container,
    kind: Kind,
    target: Kind,
    pages: Vec<Page>,
    others: Vec<Other>,
    info: ComicInfo,
    had_info: bool,
    adjust: Adjust,
    next_id: u64,
    rev: u64,
    next_rev: u64,
    saved_rev: u64,
    undo: Vec<(String, Snapshot)>,
    redo: Vec<(String, Snapshot)>,
    raw_cache: Vec<(usize, Arc<Vec<u8>>)>,
    composite: Option<(Vec<u64>, Arc<RgbaImage>)>,
}

fn target_kind(path: &Path) -> Result<Kind, String> {
    match extension(&path.to_string_lossy()).as_deref() {
        Some("cbz" | "zip") => Ok(Kind::Zip),
        Some("cbt" | "tar") => Ok(Kind::Tar),
        Some("cb7" | "7z") => Ok(Kind::SevenZ),
        _ => Err("Save as a .cbz, .cbt or .cb7 file: RAR and ACE archives cannot be written".into()),
    }
}

fn unique_name(taken: &[String], wanted: &str) -> String {
    if !taken.iter().any(|n| n == wanted) {
        return wanted.to_string();
    }
    let (stem, ext) = wanted.rsplit_once('.').map_or((wanted, ""), |(s, e)| (s, e));
    (2..)
        .map(|n| if ext.is_empty() { format!("{stem}-{n}") } else { format!("{stem}-{n}.{ext}") })
        .find(|c| !taken.iter().any(|n| n == c))
        .unwrap()
}

impl Comic {
    pub fn open(path: &Path, password: Option<&str>) -> Result<Comic, String> {
        let (mut container, entries, kind) = container::open(path, password)?;
        if let Some(i) = entries.iter().position(|e| e.encrypted && !e.name.ends_with('/')) {
            if password.is_none_or(str::is_empty) {
                return Err(format!("{}: {}", container::PASSWORD_REQUIRED, entries[i].name));
            }
            container.read(i)?;
        }
        let mut page_idx: Vec<usize> = (0..entries.len()).filter(|&i| is_page_name(&entries[i].name)).collect();
        page_idx.sort_by(|&a, &b| natural_cmp(&entries[a].name, &entries[b].name));
        let info_idx = entries
            .iter()
            .enumerate()
            .filter(|(_, e)| e.name.rsplit('/').next().is_some_and(|f| f.eq_ignore_ascii_case("ComicInfo.xml")))
            .min_by_key(|(_, e)| e.name.matches('/').count())
            .map(|(i, _)| i);
        let (info, had_info) = match info_idx {
            Some(i) => (ComicInfo::parse(&container.read(i)?).unwrap_or_default(), true),
            None => (ComicInfo::default(), false),
        };
        let mut pages: Vec<Page> = page_idx
            .iter()
            .enumerate()
            .map(|(n, &i)| Page {
                id: n as u64,
                name: entries[i].name.clone(),
                source: Source::Base(i),
                meta: PageMeta::default(),
                dims: None,
            })
            .collect();
        for (image, meta) in &info.pages {
            if let Some(p) = pages.get_mut(*image) {
                p.meta = meta.clone();
            }
        }
        let others = entries
            .iter()
            .enumerate()
            .filter(|(i, e)| !e.name.ends_with('/') && !page_idx.contains(i) && Some(*i) != info_idx)
            .map(|(i, e)| Other { name: e.name.clone(), source: Source::Base(i) })
            .collect();
        let next_id = pages.len() as u64;
        Ok(Comic {
            path: path.to_path_buf(),
            container,
            kind,
            target: kind,
            pages,
            others,
            info,
            had_info,
            adjust: Adjust::default(),
            next_id,
            rev: 0,
            next_rev: 1,
            saved_rev: 0,
            undo: Vec::new(),
            redo: Vec::new(),
            raw_cache: Vec::new(),
            composite: None,
        })
    }

    pub fn page_count(&self) -> usize {
        self.pages.len()
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn kind(&self) -> Kind {
        self.target
    }

    pub fn writable(&self) -> bool {
        self.target.writable()
    }

    pub fn page_name(&self, page: usize) -> Result<&str, String> {
        self.pages.get(page).map(|p| p.name.as_str()).ok_or_else(|| format!("no page {page}"))
    }

    fn page(&self, page: usize) -> Result<&Page, String> {
        self.pages.get(page).ok_or_else(|| format!("no page {} (the comic has {} pages)", page + 1, self.pages.len()))
    }

    /// Raw bytes of the image file of PAGE.
    pub fn page_bytes(&mut self, page: usize) -> Result<Arc<Vec<u8>>, String> {
        match self.page(page)?.source.clone() {
            Source::Data(d) => Ok(d),
            Source::Base(i) => {
                if let Some(pos) = self.raw_cache.iter().position(|(k, _)| *k == i) {
                    let hit = self.raw_cache.remove(pos);
                    let bytes = hit.1.clone();
                    self.raw_cache.push(hit);
                    return Ok(bytes);
                }
                let bytes = Arc::new(self.container.read(i).map_err(|e| format!("{}: {e}", self.pages[page].name))?);
                if self.raw_cache.len() >= RAW_CACHE {
                    self.raw_cache.remove(0);
                }
                self.raw_cache.push((i, bytes.clone()));
                Ok(bytes)
            }
        }
    }

    /// Pixel size of PAGE at scale 1.
    pub fn page_size(&mut self, page: usize) -> Result<(u32, u32), String> {
        if let Some(d) = self.page(page)?.dims {
            return Ok(d);
        }
        let bytes = self.page_bytes(page)?;
        let dims = pixels::dimensions(&bytes).map_err(|e| format!("{}: {e}", self.pages[page].name))?;
        self.pages[page].dims = Some(dims);
        Ok(dims)
    }

    pub fn set_adjust(&mut self, adjust: Adjust) {
        self.adjust = adjust;
    }

    fn decoded(&mut self, pages: &[usize]) -> Result<Arc<RgbaImage>, String> {
        let ids: Vec<u64> = pages.iter().map(|&p| self.page(p).map(|p| p.id)).collect::<Result<_, _>>()?;
        if let Some((key, img)) = &self.composite {
            if *key == ids {
                return Ok(img.clone());
            }
        }
        let mut images = Vec::new();
        for &p in pages {
            let bytes = self.page_bytes(p)?;
            images.push(pixels::decode(&bytes).map_err(|e| format!("{}: {e}", self.pages[p].name))?);
        }
        if images.is_empty() {
            return Err("no pages to show".into());
        }
        let img = Arc::new(pixels::compose(images));
        self.composite = Some((ids, img.clone()));
        Ok(img)
    }

    /// Size (width, height) of the PAGES laid side by side at scale 1.
    pub fn view_size(&mut self, pages: &[usize]) -> Result<(u32, u32), String> {
        let mut sizes = Vec::new();
        for &p in pages {
            sizes.push(self.page_size(p)?);
        }
        let height = sizes.iter().map(|s| s.1).max().ok_or("no pages to show")?;
        let width = sizes
            .iter()
            .map(|s| if s.1 == height { s.0 } else { ((s.0 as f64 * height as f64 / s.1 as f64).round() as u32).max(1) })
            .sum();
        Ok((width, height))
    }

    fn finish(&self, mut img: RgbaImage, rotation: i64, invert: bool) -> Result<Vec<u8>, String> {
        pixels::adjust(&mut img, &self.adjust);
        let (w, h) = img.dimensions();
        let rgba = office_common::image::Rgba::new(w, h, img.into_raw())?;
        office_common::image::encode_png(&office_common::image::transform(rgba, rotation, invert))
    }

    /// PNG of PAGES side by side at SCALE, rotated clockwise, optionally inverted.
    pub fn render(&mut self, pages: &[usize], scale: f64, rotation: i64, invert: bool) -> Result<Vec<u8>, String> {
        let img = self.decoded(pages)?;
        self.finish(pixels::scale(&img, scale), rotation, invert)
    }

    /// PNG of the rectangle X Y W H (pixels of the rotated view at SCALE).
    #[allow(clippy::too_many_arguments)]
    pub fn region(
        &mut self,
        pages: &[usize],
        scale: f64,
        rotation: i64,
        invert: bool,
        rect: (f64, f64, f64, f64),
    ) -> Result<Vec<u8>, String> {
        let img = self.decoded(pages)?;
        let rotation = office_common::image::normalize_rotation(rotation);
        let (iw, ih) = (img.width() as f64, img.height() as f64);
        let (vw, vh) = if rotation % 180 == 0 { (iw * scale, ih * scale) } else { (ih * scale, iw * scale) };
        let x0 = rect.0.clamp(0.0, vw - 1.0);
        let y0 = rect.1.clamp(0.0, vh - 1.0);
        let x1 = (rect.0 + rect.2).clamp(x0 + 1.0, vw);
        let y1 = (rect.1 + rect.3).clamp(y0 + 1.0, vh);
        // The rectangle in unrotated source pixels.
        let (sx0, sy0, sx1, sy1) = match rotation {
            0 => (x0, y0, x1, y1),
            90 => (y0, vw - x1, y1, vw - x0),
            180 => (vw - x1, vh - y1, vw - x0, vh - y0),
            _ => (vh - y1, x0, vh - y0, x1),
        };
        let (sx0, sy0) = ((sx0 / scale).floor().max(0.0), (sy0 / scale).floor().max(0.0));
        let (sx1, sy1) = ((sx1 / scale).ceil().min(iw), (sy1 / scale).ceil().min(ih));
        let crop = image::imageops::crop_imm(&*img, sx0 as u32, sy0 as u32, ((sx1 - sx0) as u32).max(1), ((sy1 - sy0) as u32).max(1)).to_image();
        self.finish(pixels::scale(&crop, scale), rotation, invert)
    }

    /// PNG thumbnail of PAGE fitting EDGE x EDGE.
    pub fn thumbnail(&mut self, page: usize, edge: u32) -> Result<Vec<u8>, String> {
        let (w, h) = self.page_size(page)?;
        let s = (edge as f64 / w.max(h) as f64).min(1.0);
        let img = self.decoded(&[page])?;
        let small = pixels::scale(&img, s);
        let (w, h) = small.dimensions();
        office_common::image::encode_png(&office_common::image::Rgba::new(w, h, small.into_raw())?)
    }

    // ---- metadata -------------------------------------------------------

    pub fn info(&self) -> &ComicInfo {
        &self.info
    }

    /// Index of the cover: the first FrontCover page, else the first page.
    pub fn cover(&self) -> usize {
        self.pages.iter().position(|p| p.meta.types().contains(&"FrontCover")).unwrap_or(0)
    }

    pub fn to_json(&self) -> Value {
        let fields: serde_json::Map<String, Value> =
            self.info.fields.iter().map(|(k, v)| (k.clone(), Value::String(v.clone()))).collect();
        let pages: Vec<Value> = self
            .pages
            .iter()
            .map(|p| {
                json!({
                    "name": p.name,
                    "type": p.meta.get("Type"),
                    "double": p.meta.get("DoublePage") == Some("true"),
                    "bookmark": p.meta.get("Bookmark"),
                    "width": p.dims.map(|d| d.0),
                    "height": p.dims.map(|d| d.1),
                })
            })
            .collect();
        json!({
            "kind": self.kind.label(),
            "format": self.target.label(),
            "writable": self.writable(),
            "path": self.path.to_string_lossy(),
            "manga": self.info.right_to_left(),
            "cover": self.cover(),
            "fields": fields,
            "pages": pages,
            "others": self.others.iter().map(|o| o.name.clone()).collect::<Vec<_>>(),
        })
    }

    // ---- editing ----------------------------------------------------------

    fn snapshot(&self) -> Snapshot {
        Snapshot { pages: self.pages.clone(), info: self.info.clone(), rev: self.rev }
    }

    fn require_writable(&self) -> Result<(), String> {
        if self.writable() {
            Ok(())
        } else {
            Err(format!(
                "{} archives are read-only; use Save as to write a .cbz, .cbt or .cb7 copy",
                self.kind.label().to_uppercase()
            ))
        }
    }

    fn edit<T>(&mut self, label: &str, f: impl FnOnce(&mut Self) -> Result<T, String>) -> Result<T, String> {
        let before = self.snapshot();
        let out = f(self);
        match out {
            Ok(v) => {
                self.undo.push((label.to_string(), before));
                self.redo.clear();
                self.rev = self.next_rev;
                self.next_rev += 1;
                self.composite = None;
                Ok(v)
            }
            Err(e) => {
                self.pages = before.pages;
                self.info = before.info;
                Err(e)
            }
        }
    }

    pub fn modified(&self) -> bool {
        self.rev != self.saved_rev
    }

    pub fn undo_labels(&self) -> Vec<String> {
        self.undo.iter().rev().map(|(l, _)| l.clone()).collect()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }

    fn restore(&mut self, snap: Snapshot) {
        self.pages = snap.pages;
        self.info = snap.info;
        self.rev = snap.rev;
        self.composite = None;
    }

    pub fn undo(&mut self) -> Result<String, String> {
        let (label, snap) = self.undo.pop().ok_or("nothing to undo")?;
        let now = self.snapshot();
        self.redo.push((label.clone(), now));
        self.restore(snap);
        Ok(label)
    }

    pub fn redo(&mut self) -> Result<String, String> {
        let (label, snap) = self.redo.pop().ok_or("nothing to redo")?;
        let now = self.snapshot();
        self.undo.push((label.clone(), now));
        self.restore(snap);
        Ok(label)
    }

    pub fn delete_page(&mut self, page: usize) -> Result<(), String> {
        self.require_writable()?;
        self.page(page)?;
        if self.pages.len() == 1 {
            return Err("cannot delete the only page".into());
        }
        self.edit("Delete page", |c| {
            c.pages.remove(page);
            Ok(())
        })
    }

    /// Move PAGE so that it ends up at index TO.
    pub fn move_page(&mut self, page: usize, to: usize) -> Result<(), String> {
        self.require_writable()?;
        self.page(page)?;
        if to >= self.pages.len() {
            return Err(format!("no page {}", to + 1));
        }
        if page == to {
            return Ok(());
        }
        self.edit("Move page", |c| {
            let p = c.pages.remove(page);
            c.pages.insert(to, p);
            Ok(())
        })
    }

    fn load_image_file(&mut self, file: &Path) -> Result<(String, Arc<Vec<u8>>), String> {
        let name = file.file_name().ok_or("not a file name")?.to_string_lossy().into_owned();
        if !is_page_name(&name) {
            return Err(format!("{name} is not a supported image (JPEG, PNG, WebP, GIF, BMP or JPEG XL)"));
        }
        let bytes = std::fs::read(file).map_err(|e| format!("cannot read {}: {e}", file.display()))?;
        pixels::dimensions(&bytes).map_err(|e| format!("{name}: {e}"))?;
        Ok((name, Arc::new(bytes)))
    }

    fn all_names(&self) -> Vec<String> {
        self.pages.iter().map(|p| p.name.clone()).chain(self.others.iter().map(|o| o.name.clone())).collect()
    }

    /// Insert the image FILES as pages starting at index AT.
    pub fn insert_pages(&mut self, at: usize, files: &[PathBuf]) -> Result<usize, String> {
        self.require_writable()?;
        if at > self.pages.len() {
            return Err(format!("no position {at}"));
        }
        let mut loaded = Vec::new();
        for f in files {
            loaded.push(self.load_image_file(f)?);
        }
        let count = loaded.len();
        self.edit("Insert pages", |c| {
            for (offset, (name, bytes)) in loaded.into_iter().enumerate() {
                let name = unique_name(&c.all_names(), &name);
                let id = c.next_id;
                c.next_id += 1;
                c.pages.insert(at + offset, Page { id, name, source: Source::Data(bytes), meta: PageMeta::default(), dims: None });
            }
            Ok(count)
        })
    }

    pub fn replace_page(&mut self, page: usize, file: &Path) -> Result<(), String> {
        self.require_writable()?;
        self.page(page)?;
        let (new_name, bytes) = self.load_image_file(file)?;
        self.edit("Replace page", |c| {
            let id = c.next_id;
            c.next_id += 1;
            let ext = extension(&new_name).unwrap_or_default();
            let old = &c.pages[page];
            let keeps_extension = extension(&old.name).as_deref() == Some(ext.as_str());
            let name = if keeps_extension {
                old.name.clone()
            } else {
                let stem = old.name.rsplit_once('.').map_or(old.name.as_str(), |(s, _)| s);
                let mut taken = c.all_names();
                taken.retain(|n| *n != old.name);
                unique_name(&taken, &format!("{stem}.{ext}"))
            };
            c.pages[page] = Page { id, name, source: Source::Data(bytes), meta: c.pages[page].meta.clone(), dims: None };
            Ok(())
        })
    }

    /// Turn PAGE clockwise by ROTATION degrees (a multiple of 90), then keep
    /// the rectangle (x, y, width, height) of the turned image when given.
    /// JPEG pages are written as JPEG, every other format as PNG.
    pub fn transform_page(&mut self, page: usize, rotation: i64, crop: Option<(u32, u32, u32, u32)>) -> Result<(), String> {
        self.require_writable()?;
        self.page(page)?;
        if rotation % 90 != 0 {
            return Err(format!("{rotation} degrees is not a quarter turn"));
        }
        let mut img = pixels::decode(&self.page_bytes(page)?).map_err(|e| format!("{}: {e}", self.pages[page].name))?;
        img = match rotation.rem_euclid(360) {
            90 => image::imageops::rotate90(&img),
            180 => image::imageops::rotate180(&img),
            270 => image::imageops::rotate270(&img),
            _ => img,
        };
        if let Some((x, y, w, h)) = crop {
            if w == 0 || h == 0 || x.checked_add(w).is_none_or(|e| e > img.width()) || y.checked_add(h).is_none_or(|e| e > img.height()) {
                return Err(format!("the crop {w}x{h} at {x},{y} does not fit the {}x{} page", img.width(), img.height()));
            }
            img = image::imageops::crop_imm(&img, x, y, w, h).to_image();
        }
        let old_name = self.pages[page].name.clone();
        let jpeg = matches!(extension(&old_name).as_deref(), Some("jpg" | "jpeg"));
        let mut bytes = Vec::new();
        if jpeg {
            let rgb = image::DynamicImage::ImageRgba8(img).to_rgb8();
            image::codecs::jpeg::JpegEncoder::new_with_quality(&mut bytes, 92)
                .encode_image(&rgb)
                .map_err(|e| format!("cannot encode {old_name}: {e}"))?;
        } else {
            img.write_to(&mut std::io::Cursor::new(&mut bytes), image::ImageFormat::Png)
                .map_err(|e| format!("cannot encode {old_name}: {e}"))?;
        }
        let bytes = Arc::new(bytes);
        self.edit("Transform page", |c| {
            let id = c.next_id;
            c.next_id += 1;
            let name = if jpeg || extension(&old_name).as_deref() == Some("png") {
                old_name.clone()
            } else {
                let stem = old_name.rsplit_once('.').map_or(old_name.as_str(), |(s, _)| s);
                let mut taken = c.all_names();
                taken.retain(|n| *n != old_name);
                unique_name(&taken, &format!("{stem}.png"))
            };
            c.pages[page] = Page { id, name, source: Source::Data(bytes), meta: c.pages[page].meta.clone(), dims: None };
            Ok(())
        })
    }

    pub fn set_cover(&mut self, page: usize) -> Result<(), String> {
        self.require_writable()?;
        self.page(page)?;
        self.edit("Set cover", |c| {
            for (i, p) in c.pages.iter_mut().enumerate() {
                let mut types: Vec<String> = p.meta.types().into_iter().filter(|t| *t != "FrontCover").map(String::from).collect();
                if i == page {
                    types.insert(0, "FrontCover".into());
                }
                p.meta.set("Type", (!types.is_empty()).then(|| types.join(" ")).as_deref());
            }
            Ok(())
        })
    }

    /// Set a metadata field (empty VALUE removes it).
    pub fn set_field(&mut self, key: &str, value: &str) -> Result<(), String> {
        self.require_writable()?;
        if key.is_empty() || !key.chars().all(|c| c.is_ascii_alphanumeric()) || key == "Pages" {
            return Err(format!("not a ComicInfo field: {key}"));
        }
        self.edit("Edit metadata", |c| {
            c.info.set(key, value);
            Ok(())
        })
    }

    /// Replace several metadata fields in one undoable step.
    pub fn set_fields(&mut self, fields: &[(String, String)]) -> Result<(), String> {
        self.require_writable()?;
        for (k, _) in fields {
            if k.is_empty() || !k.chars().all(|c| c.is_ascii_alphanumeric()) || k == "Pages" {
                return Err(format!("not a ComicInfo field: {k}"));
            }
        }
        self.edit("Edit metadata", |c| {
            for (k, v) in fields {
                c.info.set(k, v);
            }
            Ok(())
        })
    }

    pub fn set_manga(&mut self, rtl: bool) -> Result<(), String> {
        self.require_writable()?;
        self.edit(if rtl { "Right-to-left reading" } else { "Left-to-right reading" }, |c| {
            c.info.set("Manga", if rtl { "YesAndRightToLeft" } else { "No" });
            Ok(())
        })
    }

    pub fn set_double_page(&mut self, page: usize, double: bool) -> Result<(), String> {
        self.require_writable()?;
        self.page(page)?;
        self.edit(if double { "Mark double page" } else { "Unmark double page" }, |c| {
            c.pages[page].meta.set("DoublePage", double.then_some("true"));
            Ok(())
        })
    }

    // ---- saving -----------------------------------------------------------

    fn final_names(&self) -> Vec<String> {
        let ordered = self.pages.windows(2).all(|w| natural_cmp(&w[0].name, &w[1].name).is_le());
        if ordered {
            return self.pages.iter().map(|p| p.name.clone()).collect();
        }
        let width = self.pages.len().to_string().len().max(4);
        let taken: Vec<&str> = self.others.iter().map(|o| o.name.as_str()).collect();
        let prefix = if (1..=self.pages.len()).any(|i| {
            self.pages.iter().any(|p| taken.contains(&format!("{i:0width$}.{}", extension(&p.name).unwrap_or_default()).as_str()))
        }) {
            "page-"
        } else {
            ""
        };
        self.pages
            .iter()
            .enumerate()
            .map(|(i, p)| format!("{prefix}{:0width$}.{}", i + 1, extension(&p.name).unwrap_or_else(|| "jpg".into())))
            .collect()
    }

    fn out_entries(&self) -> Vec<OutEntry> {
        let names = self.final_names();
        let mut out: Vec<OutEntry> = Vec::new();
        let rows: Vec<(usize, PageMeta)> = self.pages.iter().enumerate().map(|(i, p)| (i, p.meta.clone())).collect();
        if self.had_info || !self.info.fields.is_empty() || rows.iter().any(|(_, m)| !m.attrs.is_empty()) {
            out.push(OutEntry {
                name: "ComicInfo.xml".into(),
                source: Source::Data(Arc::new(self.info.to_xml(&rows))),
                image: false,
            });
        }
        out.extend(self.pages.iter().zip(names).map(|(p, name)| OutEntry { name, source: p.source.clone(), image: true }));
        out.extend(self.others.iter().map(|o| OutEntry {
            name: o.name.clone(),
            source: o.source.clone(),
            image: extension(&o.name).is_some_and(|e| ["jpg", "jpeg", "png", "gif", "webp"].contains(&e.as_str())),
        }));
        out
    }

    /// Save to the document's own file; CBR and CBA refuse.
    pub fn save(&mut self) -> Result<(), String> {
        self.require_writable()?;
        let path = self.path.clone();
        self.write(&path, self.target)
    }

    /// Save a copy as PATH; its extension picks CBZ, CBT or CB7.  The
    /// document then belongs to PATH.
    pub fn save_as(&mut self, path: &Path) -> Result<(), String> {
        let target = target_kind(path)?;
        self.write(path, target)?;
        self.path = path.to_path_buf();
        self.target = target;
        Ok(())
    }

    fn write(&mut self, path: &Path, target: Kind) -> Result<(), String> {
        let names = self.final_names();
        let entries = self.out_entries();
        store::save(target, &mut self.container, &entries, path)?;
        for (page, name) in self.pages.iter_mut().zip(names) {
            page.name = name;
        }
        self.had_info = entries.iter().any(|e| e.name == "ComicInfo.xml");
        self.saved_rev = self.rev;
        Ok(())
    }
}
