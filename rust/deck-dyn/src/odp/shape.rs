//! Shapes: autoshapes, text boxes and placeholders, lines and connectors, pictures, groups.

use deckcraft_engine::geom::{Affine, BezPath, PathEl, Point, Rect, Xfrm, group_child_affine, preset};
use deckcraft_engine::model::resolve::{self, Ctx};
use deckcraft_engine::model::style::PictureFill;
use deckcraft_engine::model::text::{Anchor, AutoFit, TextDir};
use deckcraft_engine::model::{Geom, PhType, Shape, ShapeKind};
use odf_writer::{Xml, units};

use super::Writer;
use super::paint::Props;

/// One path command in ODF `svg:d` coordinates.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Seg {
    M(f64, f64),
    L(f64, f64),
    Q(f64, f64, f64, f64),
    C(f64, f64, f64, f64, f64, f64),
    Z,
}

/// Path coordinates are written in hundredths of a point.
const PATH_SCALE: f64 = 100.0;

fn segs_of(path: &BezPath) -> Vec<Seg> {
    path.iter()
        .map(|el| match el {
            PathEl::MoveTo(p) => Seg::M(p.x, p.y),
            PathEl::LineTo(p) => Seg::L(p.x, p.y),
            PathEl::QuadTo(a, p) => Seg::Q(a.x, a.y, p.x, p.y),
            PathEl::CurveTo(a, b, p) => Seg::C(a.x, a.y, b.x, b.y, p.x, p.y),
            PathEl::ClosePath => Seg::Z,
        })
        .collect()
}

/// Segments of a custom-geometry path string (`M x y`, `L`, `C`, `Q`, `Z`), scaled from its
/// own `pw`x`ph` space to `w`x`h`.
fn parse_custom(d: &str, pw: f64, ph: f64, w: f64, h: f64) -> Vec<Seg> {
    let (sx, sy) = (if pw > 0.0 { w / pw } else { 1.0 }, if ph > 0.0 { h / ph } else { 1.0 });
    let mut out = Vec::new();
    let mut tokens = d.split_whitespace().peekable();
    let num = |t: &mut std::iter::Peekable<std::str::SplitWhitespace<'_>>| t.next().and_then(|s| s.parse::<f64>().ok());
    while let Some(cmd) = tokens.next() {
        let seg = match cmd {
            "M" => num(&mut tokens).zip(num(&mut tokens)).map(|(x, y)| Seg::M(x * sx, y * sy)),
            "L" => num(&mut tokens).zip(num(&mut tokens)).map(|(x, y)| Seg::L(x * sx, y * sy)),
            "Q" => {
                let v: Vec<f64> = (0..4).filter_map(|_| num(&mut tokens)).collect();
                (v.len() == 4).then(|| Seg::Q(v[0] * sx, v[1] * sy, v[2] * sx, v[3] * sy))
            }
            "C" => {
                let v: Vec<f64> = (0..6).filter_map(|_| num(&mut tokens)).collect();
                (v.len() == 6).then(|| Seg::C(v[0] * sx, v[1] * sy, v[2] * sx, v[3] * sy, v[4] * sx, v[5] * sy))
            }
            "Z" | "z" => Some(Seg::Z),
            _ => None,
        };
        out.extend(seg);
    }
    out
}

/// `svg:d` for `segs` in a `w`x`h` box, mirrored as asked.
fn path_data(segs: &[Seg], w: f64, h: f64, flip_h: bool, flip_v: bool) -> String {
    let fx = |x: f64| ((if flip_h { w - x } else { x }) * PATH_SCALE).round() as i64;
    let fy = |y: f64| ((if flip_v { h - y } else { y }) * PATH_SCALE).round() as i64;
    let mut d = String::new();
    for s in segs {
        if !d.is_empty() {
            d.push(' ');
        }
        match *s {
            Seg::M(x, y) => d.push_str(&format!("M {} {}", fx(x), fy(y))),
            Seg::L(x, y) => d.push_str(&format!("L {} {}", fx(x), fy(y))),
            Seg::Q(a, b, x, y) => d.push_str(&format!("Q {} {} {} {}", fx(a), fy(b), fx(x), fy(y))),
            Seg::C(a, b, c, e, x, y) => d.push_str(&format!("C {} {} {} {} {} {}", fx(a), fy(b), fx(c), fy(e), fx(x), fy(y))),
            Seg::Z => d.push('Z'),
        }
    }
    d
}

/// Places a shape of local size `w`x`h` by matrix `m` as a position, size, rotation and flip.
fn decompose(m: Affine, w: f64, h: f64) -> Xfrm {
    let p0 = m * Point::new(0.0, 0.0);
    let px = m * Point::new(w, 0.0);
    let py = m * Point::new(0.0, h);
    let c = m * Point::new(w / 2.0, h / 2.0);
    let (ex, ey) = (px - p0, py - p0);
    let (nw, nh) = (ex.hypot(), ey.hypot());
    let flipped = ex.x * ey.y - ex.y * ey.x < 0.0;
    let rot = if flipped { (-ex.y).atan2(-ex.x) } else { ex.y.atan2(ex.x) }.to_degrees().rem_euclid(360.0);
    Xfrm { x: c.x - nw / 2.0, y: c.y - nh / 2.0, w: nw, h: nh, rot, flip_h: flipped, flip_v: false }
}

fn class_of(kind: PhType) -> &'static str {
    match kind {
        PhType::Title | PhType::CtrTitle => "title",
        PhType::SubTitle => "subtitle",
        PhType::Body => "outline",
        PhType::Obj | PhType::ClipArt | PhType::Diagram | PhType::Media => "object",
        PhType::Chart => "chart",
        PhType::Table => "table",
        PhType::Picture => "graphic",
        PhType::Date => "date-time",
        PhType::Footer => "footer",
        PhType::SlideNum => "page-number",
        PhType::Header => "header",
        PhType::SlideImage => "page",
    }
}

fn is_line_geometry(name: &str) -> bool {
    matches!(name, "line" | "straightConnector1")
}

fn rect_corner_radius(adj: &[f64], w: f64, h: f64) -> f64 {
    adj.first().copied().unwrap_or(16667.0) / 100_000.0 * w.min(h)
}

impl Writer<'_> {
    /// `svg:x`, `svg:y`, `svg:width`, `svg:height` or a `draw:transform` for a rotated shape.
    fn place(x: &mut Xml, xf: &Xfrm) {
        x.attr("svg:width", units::cm_from_pt(xf.w)).attr("svg:height", units::cm_from_pt(xf.h));
        if xf.rot.abs() > 1e-6 {
            let theta = xf.rot.to_radians();
            let (cx, cy) = (xf.x + xf.w / 2.0, xf.y + xf.h / 2.0);
            let (vx, vy) = (-xf.w / 2.0, -xf.h / 2.0);
            let tx = cx + vx * theta.cos() - vy * theta.sin();
            let ty = cy + vx * theta.sin() + vy * theta.cos();
            x.attr("draw:transform", format!("rotate ({}) translate ({} {})", units::number(-theta), units::cm_from_pt(tx), units::cm_from_pt(ty)));
        } else {
            x.attr("svg:x", units::cm_from_pt(xf.x)).attr("svg:y", units::cm_from_pt(xf.y));
        }
    }

    fn text_area_props(&self, ctx: &Ctx, shape: &Shape) -> Props {
        let b = resolve::body(ctx, shape);
        let mut p: Props = Vec::new();
        for (key, v) in [("fo:padding-left", b.inset_l), ("fo:padding-top", b.inset_t), ("fo:padding-right", b.inset_r), ("fo:padding-bottom", b.inset_b)] {
            p.push((key, units::cm_from_pt(v.unwrap_or(if key.ends_with("left") || key.ends_with("right") { 7.2 } else { 3.6 }))));
        }
        p.push((
            "draw:textarea-vertical-align",
            match b.anchor {
                Some(Anchor::Middle) => "middle",
                Some(Anchor::Bottom) => "bottom",
                Some(Anchor::Justified | Anchor::Distributed) => "justify",
                _ => "top",
            }
            .into(),
        ));
        if b.wrap == Some(false) {
            p.push(("fo:wrap-option", "no-wrap".into()));
        }
        match b.autofit {
            Some(AutoFit::Shape) => p.push(("draw:auto-grow-height", "true".into())),
            Some(AutoFit::Shrink { .. }) => p.push(("style:shrink-to-fit", "true".into())),
            _ => p.push(("draw:auto-grow-height", "false".into())),
        }
        if matches!(b.vert, Some(TextDir::Vertical | TextDir::EaVertical | TextDir::Stacked)) {
            p.push(("style:writing-mode", "tb-rl".into()));
        }
        p
    }

    /// The graphic style of a shape: its resolved fill, line and shadow, plus text-area settings
    /// when `with_text`.
    fn shape_style(&mut self, ctx: &Ctx, shape: &Shape, with_text: bool, no_fill: bool, no_line: bool) -> Result<String, String> {
        let (fill, fph) = resolve::fill(ctx, shape);
        let (line, lph) = resolve::line(ctx, shape);
        let (effects, eph) = resolve::effects(ctx, shape);
        let mut props = if no_fill { vec![("draw:fill", "none".to_string())] } else { self.fill_props(ctx, fill.as_ref(), fph)? };
        props.extend(if no_line { vec![("draw:stroke", "none".to_string())] } else { self.line_props(ctx, &line, lph)? });
        props.extend(self.shadow_props(ctx, effects.as_ref(), eph));
        if with_text {
            props.extend(self.text_area_props(ctx, shape));
        }
        self.graphic_style(props)
    }

    pub fn graphic_style(&mut self, props: Props) -> Result<String, String> {
        self.auto.style("graphic", "gr", Some("Default"), |x| {
            x.open("style:graphic-properties");
            for (k, v) in &props {
                x.attr(k, v);
            }
            x.close();
        })
    }

    pub(super) fn shape_header(&self, x: &mut Xml, shape: &Shape, style: &str, xf: &Xfrm) {
        x.attr("draw:style-name", style);
        if !shape.name.is_empty() {
            x.attr("draw:name", &shape.name);
        }
        x.attr("draw:z-index", self.z.get());
        self.z.set(self.z.get() + 1);
        Self::place(x, xf);
    }

    pub(super) fn shape_alt(x: &mut Xml, shape: &Shape) {
        if !shape.title.is_empty() {
            x.leaf("svg:title", &shape.title);
        }
        if !shape.descr.is_empty() {
            x.leaf("svg:desc", &shape.descr);
        }
    }

    /// Writes `shapes` in z-order as children of the open element. `aff` maps their space to the
    /// page; `masters` skips placeholders (a master page shows only the layout's graphics).
    pub fn write_shapes(&mut self, x: &mut Xml, ctx: &Ctx, shapes: &[Shape], aff: Affine, skip_placeholders: bool) -> Result<(), String> {
        for shape in shapes {
            if shape.hidden || (skip_placeholders && shape.ph.is_some()) {
                continue;
            }
            self.write_shape(x, ctx, shape, aff, skip_placeholders)?;
        }
        Ok(())
    }

    fn write_shape(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, aff: Affine, skip_placeholders: bool) -> Result<(), String> {
        let local = resolve::xfrm(ctx, shape);
        let xf = if aff == Affine::IDENTITY { local } else { decompose(aff * local.affine(), local.w, local.h) };
        match &shape.kind {
            ShapeKind::Shape => self.write_autoshape(x, ctx, shape, &xf),
            ShapeKind::Picture { fill } => self.write_picture(x, ctx, shape, fill, &xf),
            ShapeKind::Group { children, child } => {
                x.open("draw:g");
                if !shape.name.is_empty() {
                    x.attr("draw:name", &shape.name);
                }
                let ch = Rect::new(child.x, child.y, child.x + child.w, child.y + child.h);
                let inner = aff * group_child_affine(&local, ch);
                self.write_shapes(x, ctx, children, inner, skip_placeholders)?;
                x.close();
                Ok(())
            }
            ShapeKind::Connector { .. } => self.write_line(x, ctx, shape, &xf, true),
            ShapeKind::Table(t) => self.write_table(x, ctx, shape, t, &xf),
            ShapeKind::Opaque { preview: Some(media), .. } => {
                let fill = PictureFill { media: *media, ..PictureFill::default() };
                self.write_picture(x, ctx, shape, &fill, &xf)
            }
            ShapeKind::Chart(_) | ShapeKind::Media(_) | ShapeKind::Ink { .. } | ShapeKind::Model3d { .. } | ShapeKind::Opaque { .. } => Ok(()),
        }
    }

    fn write_autoshape(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, xf: &Xfrm) -> Result<(), String> {
        let has_text = shape.text.as_ref().is_some_and(|t| !t.is_empty());
        let (name, adj) = match &shape.geom {
            Geom::Preset { name, adj } => (Some(name.as_str()), adj.as_slice()),
            Geom::Custom { .. } => (None, [].as_slice()),
        };
        if name.is_some_and(is_line_geometry) {
            return self.write_line(x, ctx, shape, xf, false);
        }
        if name.is_some_and(|n| n.starts_with("bentConnector") || n.starts_with("curvedConnector")) {
            return self.write_line(x, ctx, shape, xf, true);
        }
        let framed = shape.ph.is_some() || shape.text_box;
        let plain_rect = matches!(name, Some("rect" | "flowChartProcess" | "roundRect" | "ellipse"));
        if framed && matches!(name, Some("rect") | None) || (framed && plain_rect) {
            let style = self.shape_style(ctx, shape, true, false, false)?;
            x.open("draw:frame");
            self.shape_header(x, shape, &style, xf);
            if let Some(ph) = &shape.ph {
                x.attr("presentation:class", class_of(ph.kind));
            }
            x.open("draw:text-box");
            if let Some(body) = &shape.text {
                self.write_text(x, ctx, shape, body)?;
            }
            x.close();
            Self::shape_alt(x, shape);
            x.close();
            return Ok(());
        }
        match name {
            Some("rect") | Some("flowChartProcess") => {
                let style = self.shape_style(ctx, shape, true, false, false)?;
                x.open("draw:rect");
                self.shape_header(x, shape, &style, xf);
                Self::shape_alt(x, shape);
                self.write_shape_text(x, ctx, shape, has_text)?;
                x.close();
            }
            Some("roundRect") => {
                let style = self.shape_style(ctx, shape, true, false, false)?;
                x.open("draw:rect");
                self.shape_header(x, shape, &style, xf);
                x.attr("svg:rx", units::cm_from_pt(rect_corner_radius(adj, xf.w, xf.h)));
                Self::shape_alt(x, shape);
                self.write_shape_text(x, ctx, shape, has_text)?;
                x.close();
            }
            Some("ellipse") => {
                let style = self.shape_style(ctx, shape, true, false, false)?;
                x.open("draw:ellipse");
                self.shape_header(x, shape, &style, xf);
                Self::shape_alt(x, shape);
                self.write_shape_text(x, ctx, shape, has_text)?;
                x.close();
            }
            _ => self.write_path_shape(x, ctx, shape, xf, has_text)?,
        }
        Ok(())
    }

    fn write_shape_text(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, has_text: bool) -> Result<(), String> {
        if let (true, Some(body)) = (has_text, &shape.text) {
            self.write_text(x, ctx, shape, body)?;
        }
        Ok(())
    }

    /// A shape of any other geometry as `draw:path` elements: filled and stroked sub-paths
    /// together, outline-only ones apart, grouped when both exist.
    fn write_path_shape(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, xf: &Xfrm, has_text: bool) -> Result<(), String> {
        // (segments, fill, stroke, even-odd)
        let mut parts: Vec<(Vec<Seg>, bool, bool, bool)> = Vec::new();
        match &shape.geom {
            Geom::Preset { name, adj } => {
                let geometry = preset::build(name, xf.w, xf.h, adj).or_else(|| preset::build("rect", xf.w, xf.h, &[]));
                if let Some(g) = geometry {
                    for sub in &g.paths {
                        parts.push((segs_of(&sub.path), !matches!(sub.fill, preset::FillMode::None), sub.stroke, sub.even_odd));
                    }
                }
            }
            Geom::Custom { paths } => {
                for p in paths {
                    parts.push((parse_custom(&p.d, p.w, p.h, xf.w, xf.h), !matches!(p.fill, preset::FillMode::None), p.stroke, false));
                }
            }
        }
        parts.retain(|(segs, ..)| !segs.is_empty());
        if parts.is_empty() {
            return Ok(());
        }
        let classes: [(bool, bool); 3] = [(true, true), (true, false), (false, true)];
        let mut groups: Vec<(bool, bool, Vec<Seg>, bool)> = Vec::new();
        for (fill, stroke) in classes {
            let mut segs = Vec::new();
            let mut even = false;
            for (s, _, _, eo) in parts.iter().filter(|(_, f, st, _)| (*f, *st) == (fill, stroke)) {
                segs.extend_from_slice(s);
                even |= *eo;
            }
            if !segs.is_empty() {
                groups.push((fill, stroke, segs, even));
            }
        }
        let wrap = groups.len() > 1;
        if wrap {
            x.open("draw:g");
        }
        let mut text_written = false;
        for (fill, stroke, segs, even) in groups {
            let (fill_attrs, line_attrs) = {
                let (f, fph) = resolve::fill(ctx, shape);
                let (l, lph) = resolve::line(ctx, shape);
                let fa = if fill { self.fill_props(ctx, f.as_ref(), fph)? } else { vec![("draw:fill", "none".to_string())] };
                let la = if stroke { self.line_props(ctx, &l, lph)? } else { vec![("draw:stroke", "none".to_string())] };
                (fa, la)
            };
            let (effects, eph) = resolve::effects(ctx, shape);
            let mut props = fill_attrs;
            props.extend(line_attrs);
            props.extend(self.shadow_props(ctx, effects.as_ref(), eph));
            if even {
                props.push(("svg:fill-rule", "evenodd".into()));
            }
            let with_text = has_text && !text_written;
            if with_text {
                props.extend(self.text_area_props(ctx, shape));
            }
            let style = self.graphic_style(props)?;
            x.open("draw:path");
            self.shape_header(x, shape, &style, xf);
            x.attr("svg:viewBox", format!("0 0 {} {}", (xf.w * PATH_SCALE).round() as i64, (xf.h * PATH_SCALE).round() as i64));
            x.attr("svg:d", path_data(&segs, xf.w, xf.h, xf.flip_h, xf.flip_v));
            if !text_written {
                Self::shape_alt(x, shape);
            }
            if with_text {
                self.write_shape_text(x, ctx, shape, true)?;
                text_written = true;
            }
            x.close();
        }
        if wrap {
            x.close();
        }
        Ok(())
    }

    /// A straight or elbow/curved line from the shape's first to its last corner.
    fn write_line(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, xf: &Xfrm, connector: bool) -> Result<(), String> {
        let m = xf.affine();
        let a = m * Point::new(0.0, 0.0);
        let b = m * Point::new(xf.w, xf.h);
        let (line, lph) = resolve::line(ctx, shape);
        let (effects, eph) = resolve::effects(ctx, shape);
        let mut props = vec![("draw:fill", "none".to_string())];
        props.extend(self.line_props(ctx, &line, lph)?);
        props.extend(self.shadow_props(ctx, effects.as_ref(), eph));
        let style = self.graphic_style(props)?;
        let kind = match &shape.geom {
            Geom::Preset { name, .. } if name.starts_with("curvedConnector") => Some("curve"),
            Geom::Preset { name, .. } if name.starts_with("bentConnector") => Some("standard"),
            _ => connector.then_some("line"),
        };
        match kind {
            Some(t) => {
                x.open("draw:connector").attr("draw:type", t);
            }
            None => {
                x.open("draw:line");
            }
        }
        x.attr("draw:style-name", &style);
        if !shape.name.is_empty() {
            x.attr("draw:name", &shape.name);
        }
        x.attr("draw:z-index", self.z.get());
        self.z.set(self.z.get() + 1);
        x.attr("svg:x1", units::cm_from_pt(a.x)).attr("svg:y1", units::cm_from_pt(a.y));
        x.attr("svg:x2", units::cm_from_pt(b.x)).attr("svg:y2", units::cm_from_pt(b.y));
        Self::shape_alt(x, shape);
        x.close();
        Ok(())
    }

    fn write_picture(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, fill: &PictureFill, xf: &Xfrm) -> Result<(), String> {
        let Some(path) = self.picture_path(fill.media) else { return Ok(()) };
        let (line, lph) = resolve::line(ctx, shape);
        let mut props: Props = vec![("draw:fill", "none".to_string())];
        props.extend(self.line_props(ctx, &line, lph)?);
        let [l, t, r, b] = fill.crop;
        if [l, t, r, b].iter().any(|c| *c != 0.0) {
            let (full_w, full_h) = (xf.w / (1.0 - l - r).max(0.01), xf.h / (1.0 - t - b).max(0.01));
            props.push(("fo:clip", format!("rect({}, {}, {}, {})", units::cm_from_pt(t * full_h), units::cm_from_pt(r * full_w), units::cm_from_pt(b * full_h), units::cm_from_pt(l * full_w))));
        }
        if let Some(a) = fill.alpha.filter(|a| *a < 1.0) {
            props.push(("draw:image-opacity", format!("{}%", (a * 100.0).round())));
        }
        match (xf.flip_h, xf.flip_v) {
            (true, true) => props.push(("style:mirror", "horizontal vertical".into())),
            (true, false) => props.push(("style:mirror", "horizontal".into())),
            (false, true) => props.push(("style:mirror", "vertical".into())),
            _ => {}
        }
        let style = self.graphic_style(props)?;
        x.open("draw:frame");
        self.shape_header(x, shape, &style, xf);
        if let Some(ph) = &shape.ph {
            x.attr("presentation:class", class_of(ph.kind));
        }
        x.open("draw:image").attr("xlink:href", path).attr("xlink:type", "simple").attr("xlink:show", "embed").attr("xlink:actuate", "onLoad");
        x.close();
        Self::shape_alt(x, shape);
        x.close();
        Ok(())
    }
}
