//! Fills, lines, arrowheads and shadows as `style:graphic-properties` attributes.

use deckcraft_engine::model::resolve::Ctx;
use deckcraft_engine::model::style::{Dash, Fill, GradientShape, Line, LineCap, LineJoin, PictureMode};
use deckcraft_engine::model::{ColorRef, Effects, MediaId, Rgba};
use odf_writer::units;

use super::Writer;

pub type Props = Vec<(&'static str, String)>;

pub fn hex(c: Rgba) -> String {
    format!("#{:02x}{:02x}{:02x}", c.r, c.g, c.b)
}

fn percent(alpha: u8) -> String {
    format!("{}%", (f64::from(alpha) / 255.0 * 100.0).round())
}

/// The colour of `c` and, when it is see-through, an opacity attribute.
pub fn colour(ctx: &Ctx, c: &ColorRef, ph: Option<Rgba>, key: &'static str, props: &mut Props, color_key: &'static str) {
    let rgba = ctx.color(c, ph);
    props.push((color_key, hex(rgba)));
    if rgba.a < 255 {
        props.push((key, percent(rgba.a)));
    }
}

/// An ODF angle for a DrawingML gradient angle (clockwise from left to right).
fn odf_angle(deg: f64) -> String {
    format!("{}deg", (90.0 - deg).rem_euclid(360.0).round())
}

impl Writer<'_> {
    pub fn picture_path(&mut self, id: MediaId) -> Option<String> {
        if let Some(found) = self.media_paths.get(&id) {
            return found.clone();
        }
        let path = self.pres.media(id).and_then(|m| self.images.add(&m.data));
        self.media_paths.insert(id, path.clone());
        path
    }

    /// `draw:fill*` attributes for `fill`.
    pub fn fill_props(&mut self, ctx: &Ctx, fill: Option<&Fill>, ph: Option<Rgba>) -> Result<Props, String> {
        let mut props: Props = Vec::new();
        match fill {
            None | Some(Fill::None) | Some(Fill::Group) | Some(Fill::Background) => props.push(("draw:fill", "none".into())),
            Some(Fill::Solid { color }) => {
                props.push(("draw:fill", "solid".into()));
                colour(ctx, color, ph, "draw:opacity", &mut props, "draw:fill-color");
            }
            Some(Fill::Pattern(p)) => {
                props.push(("draw:fill", "solid".into()));
                colour(ctx, &p.bg, ph, "draw:opacity", &mut props, "draw:fill-color");
            }
            Some(Fill::Gradient(g)) => {
                let (Some(first), Some(last)) = (g.stops.first(), g.stops.last()) else {
                    props.push(("draw:fill", "none".into()));
                    return Ok(props);
                };
                let (start, end) = (ctx.color(&first.color, ph), ctx.color(&last.color, ph));
                let (style, angle) = match &g.shape {
                    GradientShape::Linear { angle, .. } => ("linear", odf_angle(*angle)),
                    GradientShape::Path { path, .. } if path == "circle" => ("radial", "0deg".to_string()),
                    GradientShape::Path { .. } => ("rectangular", "0deg".to_string()),
                };
                let name = self.named.get("draw:gradient", "Gradient", |x| {
                    x.attr("draw:display-name", "Gradient").attr("draw:style", style).attr("draw:start-color", hex(start)).attr("draw:end-color", hex(end));
                    x.attr("draw:start-intensity", "100%").attr("draw:end-intensity", "100%").attr("draw:angle", &angle).attr("draw:border", "0%");
                })?;
                props.push(("draw:fill", "gradient".into()));
                props.push(("draw:fill-gradient-name", name));
            }
            Some(Fill::Picture(p)) => match self.picture_path(p.media) {
                Some(path) => {
                    let name = self.named.get("draw:fill-image", "Image", |x| {
                        x.attr("xlink:href", &path).attr("xlink:type", "simple").attr("xlink:show", "embed").attr("xlink:actuate", "onLoad");
                    })?;
                    props.push(("draw:fill", "bitmap".into()));
                    props.push(("draw:fill-image-name", name));
                    props.push(("style:repeat", if matches!(p.mode, PictureMode::Tile { .. }) { "repeat" } else { "stretch" }.into()));
                    if let Some(a) = p.alpha.filter(|a| *a < 1.0) {
                        props.push(("draw:opacity", format!("{}%", (a * 100.0).round())));
                    }
                }
                None => props.push(("draw:fill", "none".into())),
            },
        }
        Ok(props)
    }

    fn marker(&mut self, kind: &str) -> Result<Option<String>, String> {
        let (display, viewbox, d) = match kind {
            "triangle" | "stealth" | "arrow" => ("Arrow", "0 0 20 30", "m10 0-10 30h20z"),
            "diamond" => ("Diamond", "0 0 30 30", "m15 0-15 15 15 15 15-15z"),
            "oval" => ("Circle", "0 0 1131 1131", "m462 1118-102-29-102-51-93-72-72-93-51-102-29-102-13-105 13-102 29-106 51-102 72-89 93-72 102-50 102-34 106-9 101 9 106 34 98 50 93 72 72 89 51 102 29 106 13 102-13 105-29 102-51 102-72 93-93 72-98 51-106 29-101 13z"),
            _ => return Ok(None),
        };
        self.named
            .get("draw:marker", "Marker", |x| {
                x.attr("draw:display-name", display).attr("svg:viewBox", viewbox).attr("svg:d", d);
            })
            .map(Some)
    }

    /// `draw:stroke*` attributes for `line`; the line's own width, colour, dash, caps and ends.
    pub fn line_props(&mut self, ctx: &Ctx, line: &Line, ph: Option<Rgba>) -> Result<Props, String> {
        let mut props: Props = Vec::new();
        let width = line.width.unwrap_or(0.75);
        let visible = !matches!(line.fill, None | Some(Fill::None)) && width > 0.0;
        if !visible {
            props.push(("draw:stroke", "none".into()));
            return Ok(props);
        }
        props.push(("svg:stroke-width", units::cm_from_pt(width)));
        match &line.fill {
            Some(Fill::Solid { color }) => colour(ctx, color, ph, "svg:stroke-opacity", &mut props, "svg:stroke-color"),
            Some(Fill::Gradient(g)) => {
                if let Some(s) = g.stops.first() {
                    props.push(("svg:stroke-color", hex(ctx.color(&s.color, ph))));
                }
            }
            _ => props.push(("svg:stroke-color", "#000000".into())),
        }
        let pattern = line.dash.as_ref().map(Dash::pattern).filter(|p| p.len() >= 2 && !matches!(&line.dash, Some(Dash::Preset { name }) if name == "solid"));
        match pattern {
            Some(p) => {
                let w = width.max(0.25);
                let name = self.named.get("draw:stroke-dash", "Dash", |x| {
                    x.attr("draw:style", "rect").attr("draw:dots1", 1).attr("draw:dots1-length", units::cm_from_pt(p[0] * w));
                    if p.len() >= 4 {
                        x.attr("draw:dots2", 1).attr("draw:dots2-length", units::cm_from_pt(p[2] * w));
                    }
                    x.attr("draw:distance", units::cm_from_pt(p[1] * w));
                })?;
                props.push(("draw:stroke", "dash".into()));
                props.push(("draw:stroke-dash", name));
            }
            None => props.push(("draw:stroke", "solid".into())),
        }
        match line.cap {
            Some(LineCap::Round) => props.push(("svg:stroke-linecap", "round".into())),
            Some(LineCap::Square) => props.push(("svg:stroke-linecap", "square".into())),
            _ => {}
        }
        match line.join {
            Some(LineJoin::Round) => props.push(("draw:stroke-linejoin", "round".into())),
            Some(LineJoin::Bevel) => props.push(("draw:stroke-linejoin", "bevel".into())),
            Some(LineJoin::Miter) => props.push(("draw:stroke-linejoin", "miter".into())),
            None => {}
        }
        let arrow_width = |w: &str| units::cm_from_pt(width.max(1.0) * match w { "sm" => 2.0, "lg" => 5.0, _ => 3.5 });
        for (end, name_key, width_key, center_key) in [
            (&line.head, "draw:marker-start", "draw:marker-start-width", "draw:marker-start-center"),
            (&line.tail, "draw:marker-end", "draw:marker-end-width", "draw:marker-end-center"),
        ] {
            if let Some(e) = end
                && let Some(marker) = self.marker(&e.kind)?
            {
                props.push((name_key, marker));
                props.push((width_key, arrow_width(&e.w)));
                props.push((center_key, "false".into()));
            }
        }
        Ok(props)
    }

    /// An outer shadow as `draw:shadow*` attributes.
    pub fn shadow_props(&self, ctx: &Ctx, effects: Option<&Effects>, ph: Option<Rgba>) -> Props {
        let mut props: Props = Vec::new();
        let Some(s) = effects.and_then(|e| e.outer_shadow.as_ref()) else { return props };
        let rad = s.dir.to_radians();
        let (dx, dy) = (s.dist * rad.cos(), s.dist * rad.sin());
        let c = ctx.color(&s.color, ph);
        props.push(("draw:shadow", "visible".into()));
        props.push(("draw:shadow-color", hex(c)));
        props.push(("draw:shadow-offset-x", units::cm_from_pt(dx)));
        props.push(("draw:shadow-offset-y", units::cm_from_pt(dy)));
        if c.a < 255 {
            props.push(("draw:shadow-opacity", percent(c.a)));
        }
        props
    }
}
