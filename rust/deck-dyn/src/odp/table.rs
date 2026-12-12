//! Tables: `draw:frame` holding a `table:table`, with the look the table style gives each cell.

use deckcraft_engine::geom::Xfrm;
use deckcraft_engine::model::resolve::Ctx;
use deckcraft_engine::model::style::{Fill, Line};
use deckcraft_engine::model::table::{TableBorder, TablePart, TablePartStyle};
use deckcraft_engine::model::text::Anchor;
use deckcraft_engine::model::{Cell, ColorRef, Rgba, SchemeSlot, Shape, Table};
use deckcraft_engine::render::table_cell_body;
use odf_writer::{Xml, units};

use super::Writer;
use super::paint::{Props, hex};

type Side = Option<(Rgba, f64)>;

struct Look {
    fill: Option<Rgba>,
    sides: [Side; 4],
}

/// `a` mixed with white: `tint` is the share of `a` left, in 1/100 000.
fn tint(a: Rgba, tint: f64) -> Rgba {
    let t = tint / 100_000.0;
    let mix = |c: u8| (f64::from(c) * t + 255.0 * (1.0 - t)).round() as u8;
    Rgba::rgba(mix(a.r), mix(a.g), mix(a.b), a.a)
}

fn shade(a: Rgba, shade: f64) -> Rgba {
    let s = shade / 100_000.0;
    let mix = |c: u8| (f64::from(c) * s).round() as u8;
    Rgba::rgba(mix(a.r), mix(a.g), mix(a.b), a.a)
}

fn line_look(ctx: &Ctx, line: &Line) -> Side {
    match &line.fill {
        Some(Fill::Solid { color }) => Some((ctx.color(color, None), line.width.unwrap_or(0.75))),
        _ => None,
    }
}

fn border_look(ctx: &Ctx, b: &TableBorder) -> Side {
    match b {
        TableBorder::Line { line } => line_look(ctx, line),
        TableBorder::Ref { idx, color } if *idx > 0 => Some((ctx.color(color, None), 0.75)),
        TableBorder::Ref { .. } => None,
    }
}

fn part_fill(ctx: &Ctx, ps: &TablePartStyle) -> Option<Option<Rgba>> {
    if let Some((idx, color)) = &ps.fill_ref {
        return Some((*idx > 0).then(|| ctx.color(color, None)));
    }
    match ps.fill.as_ref()? {
        Fill::Solid { color } => Some(Some(ctx.color(color, None))),
        Fill::None => Some(None),
        Fill::Gradient(g) => Some(g.stops.first().map(|s| ctx.color(&s.color, None))),
        Fill::Pattern(p) => Some(Some(ctx.color(&p.bg, None))),
        _ => None,
    }
}

/// The fill and borders a table style gives cell (`r`, `c`): the parts of a style the file
/// defines, else the built-in styles generated from the theme accents.
fn style_look(ctx: &Ctx, t: &Table, r: usize, c: usize) -> Look {
    let (rows, cols) = (t.rows.len(), t.cols.len());
    let header = t.first_row && r == 0;
    let total = t.last_row && r + 1 == rows && rows > 1;
    let first_col = t.first_col && c == 0;
    let last_col = t.last_col && c + 1 == cols && cols > 1;
    let body_r = r.saturating_sub(usize::from(t.first_row));
    let body_c = c.saturating_sub(usize::from(t.first_col));
    if let Some(def) = ctx.pres.table_styles.iter().find(|d| d.id.eq_ignore_ascii_case(&t.style)) {
        let mut look = Look { fill: None, sides: [None; 4] };
        for part in TablePart::ALL {
            let on = match part {
                TablePart::WholeTbl => true,
                TablePart::Band1H => t.band_row && !header && !total && body_r % 2 == 0,
                TablePart::Band2H => t.band_row && !header && !total && body_r % 2 == 1,
                TablePart::Band1V => t.band_col && !first_col && !last_col && body_c % 2 == 0,
                TablePart::Band2V => t.band_col && !first_col && !last_col && body_c % 2 == 1,
                TablePart::LastCol => last_col,
                TablePart::FirstCol => first_col,
                TablePart::LastRow => total,
                TablePart::FirstRow => header,
                TablePart::SeCell => total && last_col,
                TablePart::SwCell => total && first_col,
                TablePart::NeCell => header && last_col,
                TablePart::NwCell => header && first_col,
            };
            let Some(ps) = def.part(part).filter(|_| on) else { continue };
            if let Some(f) = part_fill(ctx, ps) {
                look.fill = f;
            }
            for (side, index) in [(0, 0), (1, 1), (2, 2), (3, 3)] {
                let inside = if side < 2 { 5 } else { 4 };
                if let Some(b) = ps.borders[index].as_ref().or(ps.borders[inside].as_ref()) {
                    look.sides[side] = border_look(ctx, b);
                }
            }
        }
        return look;
    }
    let slot = match t.style.rsplit('-').next().unwrap_or("accent1") {
        "accent2" => SchemeSlot::Accent2,
        "accent3" => SchemeSlot::Accent3,
        "accent4" => SchemeSlot::Accent4,
        "accent5" => SchemeSlot::Accent5,
        "accent6" => SchemeSlot::Accent6,
        "tx1" => SchemeSlot::Tx1,
        _ => SchemeSlot::Accent1,
    };
    let a = ctx.color(&ColorRef::scheme(slot), None);
    let strong = header || total || first_col || last_col;
    let banded = (t.band_row && !header && !total && body_r % 2 == 0) || (t.band_col && c % 2 == 0);
    let all = |line: Side| [line; 4];
    match t.style.split('-').next().unwrap_or("medium2") {
        "none" => Look { fill: None, sides: [None; 4] },
        "grid" => Look { fill: None, sides: all(Some((ctx.color(&ColorRef::scheme(SchemeSlot::Tx1), None), 0.75))) },
        "light1" => Look { fill: banded.then(|| tint(a, 20_000.0)), sides: [None, None, header.then_some((a, 1.0)), (header || total).then_some((a, 1.0))] },
        "light2" => Look { fill: header.then_some(a), sides: all(Some((a, 1.0))) },
        "dark1" => Look {
            fill: Some(if header {
                Rgba::BLACK
            } else if banded {
                shade(a, 60_000.0)
            } else {
                shade(a, 75_000.0)
            }),
            sides: all(Some((Rgba::WHITE, 1.0))),
        },
        "medium4" => Look { fill: Some(if header || banded { tint(a, 40_000.0) } else { tint(a, 20_000.0) }), sides: all(Some((a, 0.75))) },
        _ => Look { fill: Some(if strong { a } else if banded { tint(a, 40_000.0) } else { tint(a, 20_000.0) }), sides: all(Some((Rgba::WHITE, 1.0))) },
    }
}

fn border_attr(side: Side) -> String {
    match side {
        Some((c, w)) => format!("{} solid {}", units::pt(w), hex(c)),
        None => "none".to_string(),
    }
}

impl Writer<'_> {
    fn cell_style(&mut self, ctx: &Ctx, t: &Table, r: usize, c: usize, cell: &Cell) -> Result<String, String> {
        let mut look = style_look(ctx, t, r, c);
        if let Some(f) = &cell.fill {
            look.fill = match f {
                Fill::Solid { color } => Some(ctx.color(color, None)),
                Fill::Gradient(g) => g.stops.first().map(|s| ctx.color(&s.color, None)),
                Fill::Pattern(p) => Some(ctx.color(&p.bg, None)),
                _ => None,
            };
        }
        for (i, b) in cell.borders.iter().enumerate() {
            if let Some(line) = b {
                look.sides[i] = line_look(ctx, line);
            }
        }
        let [ml, mr, mt, mb] = cell.margins.unwrap_or([7.2, 7.2, 3.6, 3.6]);
        let mut props: Props = Vec::new();
        props.push(("fo:background-color", look.fill.map_or("transparent".to_string(), hex)));
        for (key, side) in ["fo:border-left", "fo:border-right", "fo:border-top", "fo:border-bottom"].into_iter().zip(look.sides) {
            props.push((key, border_attr(side)));
        }
        for (key, v) in [("fo:padding-left", ml), ("fo:padding-right", mr), ("fo:padding-top", mt), ("fo:padding-bottom", mb)] {
            props.push((key, units::cm_from_pt(v)));
        }
        props.push((
            "style:vertical-align",
            match cell.anchor {
                Some(Anchor::Middle) => "middle",
                Some(Anchor::Bottom) => "bottom",
                _ => "top",
            }
            .into(),
        ));
        self.auto.style("table-cell", "ce", None, |x| {
            x.open("style:table-cell-properties");
            for (k, v) in &props {
                x.attr(k, v);
            }
            x.close();
        })
    }

    pub fn write_table(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, t: &Table, xf: &Xfrm) -> Result<(), String> {
        let style = self.graphic_style(vec![("draw:fill", "none".into()), ("draw:stroke", "none".into())])?;
        x.open("draw:frame");
        self.shape_header(x, shape, &style, xf);
        x.open("table:table");
        for w in &t.cols {
            let column = self.auto.style("table-column", "co", None, |s| {
                s.open("style:table-column-properties").attr("style:column-width", units::cm_from_pt(*w));
                s.close();
            })?;
            x.open("table:table-column").attr("table:style-name", column);
            x.close();
        }
        for (r, row) in t.rows.iter().enumerate() {
            let row_style = self.auto.style("table-row", "ro", None, |s| {
                s.open("style:table-row-properties").attr("style:row-height", units::cm_from_pt(row.height)).attr("style:use-optimal-row-height", "false");
                s.close();
            })?;
            x.open("table:table-row").attr("table:style-name", row_style);
            for (c, cell) in row.cells.iter().enumerate() {
                let covered = cell.is_covered();
                let style = self.cell_style(ctx, t, r, c, cell)?;
                x.open(if covered { "table:covered-table-cell" } else { "table:table-cell" }).attr("table:style-name", style);
                if !covered {
                    if cell.grid_span > 1 {
                        x.attr("table:number-columns-spanned", cell.grid_span);
                    }
                    if cell.row_span > 1 {
                        x.attr("table:number-rows-spanned", cell.row_span);
                    }
                    let body = table_cell_body(ctx, t, r, c, cell);
                    let stand_in = Shape::table_cell(body.clone());
                    self.write_text(x, ctx, &stand_in, &body)?;
                }
                x.close();
            }
            x.close();
        }
        x.close();
        Self::shape_alt(x, shape);
        x.close();
        Ok(())
    }
}
