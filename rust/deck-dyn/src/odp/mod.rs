//! OpenDocument Presentation writer for a deckcraft presentation.
//!
//! Written: slides in order with names, hidden flag, background, basic transitions, speaker notes
//! and comments; one master page per used layout (background and the layout's and master's
//! graphics); autoshapes, text boxes, placeholders, lines and connectors, custom and preset
//! geometry as `draw:path`, pictures, groups and tables; paragraphs and runs with their effective
//! fonts, colours, alignment, bullets and numbering. The list of what is dropped is in
//! `docs/save-formats.md`.

mod auto;
mod paint;
mod shape;
mod table;
mod text;
#[cfg(test)]
mod tests;

use std::cell::Cell;
use std::collections::{BTreeSet, HashMap};

use deckcraft_engine::geom::Affine;
use deckcraft_engine::model::resolve::{self, Ctx};
use deckcraft_engine::model::{Layout, Master, MediaId, Presentation, Slide, Transition};
use odf_writer::text::write_paragraphs;
use odf_writer::{ImagePool, Meta, NAMESPACES, ODF_VERSION, Package, Xml, units};

use auto::{Auto, Named};

const MIMETYPE: &str = "application/vnd.oasis.opendocument.presentation";
const GENERATOR: &str = "emacs-office-reader";

pub(crate) struct Writer<'a> {
    pres: &'a Presentation,
    auto: Auto,
    named: Named,
    images: ImagePool,
    media_paths: HashMap<MediaId, Option<String>>,
    z: Cell<u32>,
}

/// A master page: the layout (and the master it belongs to) a group of slides uses.
struct MasterPage<'a> {
    name: String,
    master: &'a Master,
    layout: &'a Layout,
}

fn sanitize(name: &str, fallback: &str) -> String {
    let n: String = name.chars().filter(|c| !c.is_control()).collect();
    if n.trim().is_empty() { fallback.to_string() } else { n }
}

/// The SMIL type, subtype and direction of a PowerPoint transition, `None` for one with no
/// equivalent.
fn smil(t: &Transition) -> Option<(&'static str, &'static str, Option<&'static str>)> {
    let from = |o: &str| match o {
        "l" => "fromRight",
        "r" => "fromLeft",
        "u" => "fromBottom",
        _ => "fromTop",
    };
    let vertical = t.option.starts_with("vert");
    Some(match t.kind.as_str() {
        "fade" => ("fade", "crossfade", None),
        "dissolve" => ("dissolve", "default", None),
        "push" => ("pushWipe", from(&t.option), None),
        "cover" => ("slideWipe", from(&t.option), None),
        "uncover" => ("slideWipe", from(&t.option), Some("reverse")),
        "wipe" => (
            "barWipe",
            if matches!(t.option.as_str(), "u" | "d") { "topToBottom" } else { "leftToRight" },
            matches!(t.option.as_str(), "l" | "u").then_some("reverse"),
        ),
        "split" => ("barnDoorWipe", if vertical { "vertical" } else { "horizontal" }, None),
        "blinds" => ("blindsWipe", if vertical { "vertical" } else { "horizontal" }, None),
        "checker" => ("checkerBoardWipe", "across", None),
        "randomBar" => ("randomBarWipe", if vertical { "vertical" } else { "horizontal" }, None),
        "zoom" => ("zoom", "default", None),
        "clock" => ("clockWipe", "clockwiseTwelve", None),
        _ => return None,
    })
}

fn duration(ms: u32) -> String {
    let secs = ms / 1000;
    format!("PT{:02}H{:02}M{:02}S", secs / 3600, (secs / 60) % 60, secs % 60)
}

fn root(x: &mut Xml, name: &str) {
    x.open(name);
    for (k, v) in NAMESPACES {
        x.attr(k, v);
    }
    x.attr("office:version", ODF_VERSION);
}

impl<'a> Writer<'a> {
    fn new(pres: &'a Presentation) -> Writer<'a> {
        Writer { pres, auto: Auto::default(), named: Named::default(), images: ImagePool::new(), media_paths: HashMap::new(), z: Cell::new(1) }
    }

    fn master_pages(&self) -> Vec<MasterPage<'a>> {
        let mut pages: Vec<MasterPage<'a>> = Vec::new();
        for slide in &self.pres.slides {
            let Some((master, Some(layout))) = self.pres.master_for(slide) else { continue };
            if pages.iter().any(|p| p.layout.id == layout.id && std::ptr::eq(p.master, master)) {
                continue;
            }
            let base = sanitize(&layout.name, "Layout");
            let name = if pages.iter().any(|p| p.name == base) { format!("{base} {}", pages.len() + 1) } else { base };
            pages.push(MasterPage { name, master, layout });
        }
        pages
    }

    fn page_style(&mut self, ctx: &Ctx, slide: Option<&Slide>, transition: Option<&Transition>, hidden: bool, show_master_shapes: bool) -> Result<String, String> {
        let background = match slide {
            Some(s) if s.background.is_some() => {
                let (fill, ph) = resolve::background(ctx, Some(s));
                Some(self.fill_props(ctx, Some(&fill), ph)?)
            }
            Some(_) => None,
            None => {
                let (fill, ph) = resolve::background(ctx, None);
                Some(self.fill_props(ctx, Some(&fill), ph)?)
            }
        };
        self.auto.style("drawing-page", "dp", None, |x| {
            x.open("style:drawing-page-properties");
            if let Some(props) = &background {
                for (k, v) in props {
                    x.attr(k, v);
                }
                x.attr("draw:background-size", "border");
            }
            x.attr("presentation:background-visible", "true").attr("presentation:background-objects-visible", show_master_shapes);
            if hidden {
                x.attr("presentation:visibility", "hidden");
            }
            let effect = transition.and_then(|t| smil(t).map(|e| (t, e)));
            if let Some((t, (kind, sub, direction))) = effect {
                x.attr("smil:type", kind).attr("smil:subtype", sub).attr_opt("smil:direction", direction);
                let speed = match t.duration_ms {
                    0..=500 => "fast",
                    501..=1500 => "medium",
                    _ => "slow",
                };
                x.attr("presentation:transition-speed", speed);
            }
            match transition.and_then(|t| t.advance_after_ms.map(|ms| (t, ms))) {
                Some((t, ms)) => {
                    x.attr("presentation:transition-type", if t.advance_on_click { "semi-automatic" } else { "automatic" }).attr("presentation:duration", duration(ms));
                }
                None if effect.is_some() => {
                    x.attr("presentation:transition-type", "manual");
                }
                None => {}
            }
            x.close();
        })
    }

    fn write_master_page(&mut self, x: &mut Xml, page: &MasterPage<'a>) -> Result<(), String> {
        self.auto.in_master = true;
        let ctx = Ctx::for_layout(self.pres, page.master, page.layout);
        let style = self.page_style(&ctx, None, None, false, true)?;
        x.open("style:master-page").attr("style:name", &page.name).attr("style:page-layout-name", "PM1").attr("draw:style-name", style);
        if page.layout.show_master_shapes {
            let mctx = Ctx::for_master(self.pres, page.master);
            self.write_shapes(x, &mctx, &page.master.shapes, Affine::IDENTITY, true)?;
        }
        self.write_shapes(x, &ctx, &page.layout.shapes, Affine::IDENTITY, true)?;
        x.close();
        self.auto.in_master = false;
        Ok(())
    }

    fn write_notes(&mut self, x: &mut Xml, slide: &Slide, number: usize) {
        if slide.notes.is_empty() {
            return;
        }
        let page = self.pres.slide_size;
        let notes = self.pres.notes_size;
        let (nw, nh) = (if notes.width > 0.0 { notes.width } else { 540.0 }, if notes.height > 0.0 { notes.height } else { 720.0 });
        let margin = nw * 0.1;
        let thumb_w = nw - 2.0 * margin;
        let thumb_h = if page.width > 0.0 { thumb_w * page.height / page.width } else { thumb_w * 0.5625 };
        x.open("presentation:notes");
        x.open("draw:page-thumbnail").attr("draw:layer", "layout").attr("svg:width", units::cm_from_pt(thumb_w)).attr("svg:height", units::cm_from_pt(thumb_h));
        x.attr("svg:x", units::cm_from_pt(margin)).attr("svg:y", units::cm_from_pt(margin)).attr("draw:page-number", number).attr("presentation:class", "page");
        x.close();
        x.open("draw:frame").attr("presentation:class", "notes").attr("svg:width", units::cm_from_pt(thumb_w)).attr("svg:height", units::cm_from_pt((nh - thumb_h - 3.0 * margin).max(margin)));
        x.attr("svg:x", units::cm_from_pt(margin)).attr("svg:y", units::cm_from_pt(thumb_h + 2.0 * margin));
        x.open("draw:text-box");
        write_paragraphs(x, &slide.notes.text(), None);
        x.close();
        x.close();
        x.close();
    }

    fn write_slide(&mut self, x: &mut Xml, index: usize, slide: &Slide, pages: &[MasterPage<'a>]) -> Result<(), String> {
        let Some(ctx) = Ctx::for_slide(self.pres, slide) else { return Ok(()) };
        let page = ctx.layout.and_then(|l| pages.iter().find(|p| p.layout.id == l.id && std::ptr::eq(p.master, ctx.master)));
        let (show_layout, show_master) = resolve::show_master_shapes(slide, ctx.layout);
        let style = self.page_style(&ctx, Some(slide), slide.transition.as_ref(), slide.hidden, show_layout || show_master)?;
        let name = sanitize(&slide.name, &format!("Slide {}", index + 1));
        x.open("draw:page").attr("draw:name", name).attr("draw:style-name", style);
        x.attr_opt("draw:master-page-name", page.map(|p| p.name.as_str()));
        for c in &slide.comments {
            x.open("office:annotation").attr("office:display", "false");
            x.leaf("dc:creator", &c.author);
            if c.date.len() >= 10 && c.date.as_bytes()[4] == b'-' {
                x.leaf("dc:date", c.date.trim_end_matches('Z'));
            }
            write_paragraphs(x, &c.text, None);
            x.close();
        }
        self.z.set(1);
        self.write_shapes(x, &ctx, &slide.shapes, Affine::IDENTITY, false)?;
        self.write_notes(x, slide, index + 1);
        x.close();
        Ok(())
    }
}

fn font_decls(x: &mut Xml, fonts: &BTreeSet<String>) {
    x.open("office:font-face-decls");
    for f in fonts {
        let family = if f.contains(' ') { format!("'{f}'") } else { f.clone() };
        x.open("style:font-face").attr("style:name", f).attr("svg:font-family", family);
        x.close();
    }
    x.close();
}

/// The presentation as the bytes of an `.odp` package.
pub fn write_odp(pres: &Presentation) -> Result<Vec<u8>, String> {
    if pres.slides.is_empty() {
        return Err("the presentation has no slides".into());
    }
    let mut w = Writer::new(pres);
    let pages = w.master_pages();

    let mut masters = Xml::fragment();
    masters.open("office:master-styles");
    for p in &pages {
        w.write_master_page(&mut masters, p)?;
    }
    masters.close();
    let masters = masters.finish()?;

    let mut body = Xml::fragment();
    body.open("office:body").open("office:presentation");
    for (i, slide) in pres.slides.iter().enumerate() {
        w.write_slide(&mut body, i, slide, &pages)?;
    }
    body.close();
    body.close();
    let body = body.finish()?;

    let mut content = Xml::new();
    root(&mut content, "office:document-content");
    content.open("office:scripts");
    content.close();
    font_decls(&mut content, &w.auto.fonts);
    content.open("office:automatic-styles");
    for s in &w.auto.content {
        content.raw(s);
    }
    content.close();
    content.raw(&body);
    content.close();

    let size = pres.slide_size;
    let mut styles = Xml::new();
    root(&mut styles, "office:document-styles");
    font_decls(&mut styles, &w.auto.fonts);
    styles.open("office:styles");
    styles.open("style:default-style").attr("style:family", "graphic");
    styles.close();
    styles.open("style:style").attr("style:name", "Default").attr("style:family", "graphic");
    styles.close();
    w.named.write(&mut styles);
    styles.close();
    styles.open("office:automatic-styles");
    styles.open("style:page-layout").attr("style:name", "PM1");
    styles.open("style:page-layout-properties").attr("fo:margin-top", "0cm").attr("fo:margin-bottom", "0cm").attr("fo:margin-left", "0cm").attr("fo:margin-right", "0cm");
    styles.attr("fo:page-width", units::cm_from_pt(size.width)).attr("fo:page-height", units::cm_from_pt(size.height));
    styles.attr("style:print-orientation", if size.width >= size.height { "landscape" } else { "portrait" });
    styles.close();
    styles.close();
    for s in &w.auto.master {
        styles.raw(s);
    }
    styles.close();
    styles.raw(&masters);
    styles.close();

    let props = &pres.props;
    let meta = Meta {
        title: props.title.clone(),
        subject: props.subject.clone(),
        author: props.author.clone(),
        keywords: props.keywords.clone(),
        description: props.comments.clone(),
        generator: GENERATOR.into(),
    }
    .to_xml()?;

    let mut settings = Xml::new();
    root(&mut settings, "office:document-settings");
    settings.open("office:settings");
    settings.close();
    settings.close();

    let mut pkg = Package::new(MIMETYPE);
    pkg.add("content.xml", "text/xml", content.finish()?.into_bytes());
    pkg.add("styles.xml", "text/xml", styles.finish()?.into_bytes());
    pkg.add("meta.xml", "text/xml", meta.into_bytes());
    pkg.add("settings.xml", "text/xml", settings.finish()?.into_bytes());
    pkg.add_pictures(&w.images);
    pkg.finish()
}
