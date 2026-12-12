//! Cell styles: gridcraft styles as ODF `style:style` elements of the `table-cell` family.

use std::collections::{BTreeSet, HashMap};

use gridcraft_engine::model::{
    BorderLine, BorderStyle, Color, Fill, HAlign, PatternType, Style, StyleId, Theme, Underline, VAlign, VertAlign, Workbook,
};
use odf_writer::{Xml, units};

use super::numfmt::{DataStyle, DataStyles};

/// The styles one document uses, named in order of first use.
pub struct CellStyles<'a> {
    wb: &'a Workbook,
    pub data: DataStyles,
    named: HashMap<StyleId, (Option<String>, Option<DataStyle>)>,
    markup: Vec<String>,
    pub fonts: BTreeSet<String>,
}

fn rgb(color: &Color, theme: &Theme) -> Option<String> {
    color.resolve(theme).map(units::hex_color)
}

fn border(line: &BorderLine, theme: &Theme) -> Option<String> {
    let colour = rgb(&line.color, theme).unwrap_or_else(|| "#000000".to_string());
    let (width, kind) = match line.style {
        BorderStyle::None => return None,
        BorderStyle::Hair => ("0.25pt", "solid"),
        BorderStyle::Thin => ("0.75pt", "solid"),
        BorderStyle::Dotted => ("0.75pt", "dotted"),
        BorderStyle::Dashed | BorderStyle::DashDot | BorderStyle::DashDotDot => ("0.75pt", "dashed"),
        BorderStyle::Medium => ("1.5pt", "solid"),
        BorderStyle::MediumDashed | BorderStyle::MediumDashDot | BorderStyle::MediumDashDotDot | BorderStyle::SlantDashDot => ("1.5pt", "dashed"),
        BorderStyle::Thick => ("2.25pt", "solid"),
        BorderStyle::Double => ("1.5pt", "double"),
    };
    Some(format!("{width} {kind} {colour}"))
}

/// Share of the foreground colour a pattern shows, for flattening it to one fill colour.
fn pattern_density(p: PatternType) -> f64 {
    match p {
        PatternType::None => 0.0,
        PatternType::Solid | PatternType::Gray75 => 1.0,
        PatternType::Gray50 | PatternType::DarkHorizontal | PatternType::DarkVertical | PatternType::DarkDown | PatternType::DarkUp | PatternType::DarkGrid | PatternType::DarkTrellis => 0.5,
        PatternType::Gray25 | PatternType::LightHorizontal | PatternType::LightVertical | PatternType::LightDown | PatternType::LightUp | PatternType::LightGrid | PatternType::LightTrellis => 0.25,
        PatternType::Gray125 => 0.125,
        PatternType::Gray0625 => 0.0625,
    }
}

fn background(fill: &Fill, theme: &Theme) -> Option<String> {
    if fill.pattern == PatternType::None {
        return None;
    }
    let fg = fill.fg.resolve(theme).unwrap_or([0, 0, 0]);
    let bg = fill.bg.resolve(theme).unwrap_or([255, 255, 255]);
    let t = if fill.pattern == PatternType::Gray75 { 0.75 } else { pattern_density(fill.pattern) };
    let mix = |a: u8, b: u8| (f64::from(a) * t + f64::from(b) * (1.0 - t)).round() as u8;
    Some(units::hex_color([mix(fg[0], bg[0]), mix(fg[1], bg[1]), mix(fg[2], bg[2])]))
}

fn font_family(name: &str) -> String {
    if name.contains(' ') { format!("'{name}'") } else { name.to_string() }
}

impl<'a> CellStyles<'a> {
    pub fn new(wb: &'a Workbook) -> CellStyles<'a> {
        let mut fonts = BTreeSet::new();
        fonts.insert(wb.styles.get(StyleId::DEFAULT).font.name.clone());
        CellStyles { wb, data: DataStyles::default(), named: HashMap::new(), markup: Vec::new(), fonts }
    }

    /// The style name and data style for `id`; `None` for the workbook's default style.
    pub fn name_of(&mut self, id: StyleId) -> Result<(Option<String>, Option<DataStyle>), String> {
        if id == StyleId::DEFAULT {
            return Ok((None, None));
        }
        if let Some(found) = self.named.get(&id) {
            return Ok(found.clone());
        }
        let style = self.wb.styles.get(id);
        let data = self.data.style_for(style.num_fmt.as_str())?;
        let name = format!("ce{}", self.markup.len() + 1);
        let mut x = Xml::fragment();
        self.write_style(&mut x, &name, style, data.as_ref());
        self.markup.push(x.finish()?);
        self.fonts.insert(style.font.name.clone());
        let entry = (Some(name), data);
        self.named.insert(id, entry.clone());
        Ok(entry)
    }

    /// The `Default` cell style of `styles.xml`.
    pub fn default_style(&mut self) -> Result<String, String> {
        let style = self.wb.styles.get(StyleId::DEFAULT);
        let data = self.data.style_for(style.num_fmt.as_str())?;
        let mut x = Xml::fragment();
        self.write_style(&mut x, "Default", style, data.as_ref());
        x.finish()
    }

    /// Writes the numbered cell styles into `office:automatic-styles`.
    pub fn write(&self, x: &mut Xml) {
        for m in &self.markup {
            x.raw(m);
        }
    }

    fn write_style(&self, x: &mut Xml, name: &str, s: &Style, data: Option<&DataStyle>) {
        let theme = &self.wb.theme;
        x.open("style:style").attr("style:name", name).attr("style:family", "table-cell");
        if name != "Default" {
            x.attr("style:parent-style-name", "Default");
        }
        if let Some(d) = data {
            x.attr("style:data-style-name", &d.name);
        }
        let a = &s.align;
        x.open("style:table-cell-properties");
        if let Some(bg) = background(&s.fill, theme) {
            x.attr("fo:background-color", bg);
        }
        for (attr, line) in [("fo:border-left", &s.borders.left), ("fo:border-right", &s.borders.right), ("fo:border-top", &s.borders.top), ("fo:border-bottom", &s.borders.bottom)] {
            if let Some(b) = border(line, theme) {
                x.attr(attr, b);
            }
        }
        for (attr, line) in [("style:diagonal-tl-br", &s.borders.diag_down), ("style:diagonal-bl-tr", &s.borders.diag_up)] {
            if let Some(b) = border(line, theme) {
                x.attr(attr, b);
            }
        }
        match a.v {
            VAlign::Top => x.attr("style:vertical-align", "top"),
            VAlign::Center => x.attr("style:vertical-align", "middle"),
            VAlign::Bottom | VAlign::Justify | VAlign::Distributed => x,
        };
        if a.wrap {
            x.attr("fo:wrap-option", "wrap");
        }
        if a.shrink {
            x.attr("style:shrink-to-fit", "true");
        }
        match a.rotation {
            255 => {
                x.attr("style:direction", "ttb");
            }
            r if (1..=90).contains(&r) => {
                x.attr("style:rotation-angle", r);
            }
            r if (-90..0).contains(&r) => {
                x.attr("style:rotation-angle", 360 + i32::from(r));
            }
            _ => {}
        }
        if !s.protection.locked {
            x.attr("style:cell-protect", if s.protection.hidden { "formula-hidden" } else { "none" });
        } else if s.protection.hidden {
            x.attr("style:cell-protect", "protected formula-hidden");
        }
        x.close();
        let align = match a.h {
            HAlign::General | HAlign::Fill => None,
            HAlign::Left => Some("start"),
            HAlign::Center | HAlign::CenterAcross => Some("center"),
            HAlign::Right => Some("end"),
            HAlign::Justify | HAlign::Distributed => Some("justify"),
        };
        if align.is_some() || a.indent > 0 {
            x.open("style:paragraph-properties");
            if let Some(t) = align {
                x.attr("fo:text-align", t);
            }
            if a.indent > 0 {
                x.attr("fo:margin-left", units::pt(f64::from(a.indent) * 10.0));
            }
            x.close();
        }
        self.write_text_properties(x, s);
        x.close();
    }

    fn write_text_properties(&self, x: &mut Xml, s: &Style) {
        let f = &s.font;
        x.open("style:text-properties");
        x.attr("style:font-name", &f.name).attr("fo:font-size", units::pt(f64::from(f.size)));
        x.attr("style:font-name-asian", &f.name).attr("style:font-size-asian", units::pt(f64::from(f.size)));
        x.attr("style:font-name-complex", &f.name).attr("style:font-size-complex", units::pt(f64::from(f.size)));
        if f.bold {
            x.attr("fo:font-weight", "bold").attr("style:font-weight-asian", "bold").attr("style:font-weight-complex", "bold");
        }
        if f.italic {
            x.attr("fo:font-style", "italic").attr("style:font-style-asian", "italic").attr("style:font-style-complex", "italic");
        }
        let underline = match f.underline {
            Underline::None => None,
            Underline::Single | Underline::SingleAccounting => Some("single"),
            Underline::Double | Underline::DoubleAccounting => Some("double"),
        };
        if let Some(t) = underline {
            x.attr("style:text-underline-style", "solid").attr("style:text-underline-type", t);
            x.attr("style:text-underline-width", "auto").attr("style:text-underline-color", "font-color");
        }
        if f.strike {
            x.attr("style:text-line-through-style", "solid");
        }
        if let Some(c) = rgb(&f.color, &self.wb.theme) {
            x.attr("fo:color", c);
        }
        match f.vert {
            VertAlign::Baseline => {}
            VertAlign::Superscript => {
                x.attr("style:text-position", "super 58%");
            }
            VertAlign::Subscript => {
                x.attr("style:text-position", "sub 58%");
            }
        }
        x.close();
    }
}

/// `style:font-face` declarations for `fonts`.
pub fn write_font_faces(x: &mut Xml, fonts: &BTreeSet<String>) {
    x.open("office:font-face-decls");
    for f in fonts {
        x.open("style:font-face").attr("style:name", f).attr("svg:font-family", font_family(f));
        x.close();
    }
    x.close();
}

#[cfg(test)]
mod tests {
    use super::*;
    use gridcraft_engine::model::{Alignment, Borders, Font, NumFmt};

    fn render(style: Style) -> String {
        let mut wb = Workbook::new();
        let id = wb.styles.intern(style);
        let mut cs = CellStyles::new(&wb);
        let (name, _) = cs.name_of(id).unwrap();
        assert_eq!(name.as_deref(), Some("ce1"));
        let mut x = Xml::fragment();
        x.open("r");
        cs.write(&mut x);
        x.close();
        x.finish().unwrap()
    }

    #[test]
    fn default_style_gets_no_name() {
        let wb = Workbook::new();
        let mut cs = CellStyles::new(&wb);
        assert_eq!(cs.name_of(StyleId::DEFAULT).unwrap(), (None, None));
    }

    #[test]
    fn font_fill_and_alignment() {
        let xml = render(Style {
            font: Font { name: "Noto Sans".into(), size: 14.0, bold: true, italic: true, underline: Underline::Double, strike: true, color: Color::Rgb(0xff0000), ..Font::default() },
            fill: Fill::solid(Color::Rgb(0x00ff00)),
            align: Alignment { h: HAlign::Center, v: VAlign::Top, wrap: true, indent: 2, rotation: 45, ..Alignment::default() },
            ..Style::default()
        });
        for needle in [
            "fo:background-color=\"#00ff00\"",
            "style:vertical-align=\"top\"",
            "fo:wrap-option=\"wrap\"",
            "style:rotation-angle=\"45\"",
            "fo:text-align=\"center\"",
            "fo:margin-left=\"20pt\"",
            "style:font-name=\"Noto Sans\"",
            "fo:font-size=\"14pt\"",
            "fo:font-weight=\"bold\"",
            "fo:font-style=\"italic\"",
            "style:text-underline-type=\"double\"",
            "style:text-line-through-style=\"solid\"",
            "fo:color=\"#ff0000\"",
        ] {
            assert!(xml.contains(needle), "{needle} missing: {xml}");
        }
    }

    #[test]
    fn borders_and_number_format() {
        let line = |style| BorderLine { style, color: Color::Rgb(0x112233) };
        let xml = render(Style {
            borders: Borders { left: line(BorderStyle::Thin), right: line(BorderStyle::Thick), top: line(BorderStyle::Dashed), bottom: line(BorderStyle::Double), ..Borders::default() },
            num_fmt: NumFmt::new("0.00%"),
            ..Style::default()
        });
        for needle in [
            "fo:border-left=\"0.75pt solid #112233\"",
            "fo:border-right=\"2.25pt solid #112233\"",
            "fo:border-top=\"0.75pt dashed #112233\"",
            "fo:border-bottom=\"1.5pt double #112233\"",
            "style:data-style-name=\"N1\"",
        ] {
            assert!(xml.contains(needle), "{needle} missing: {xml}");
        }
    }

    #[test]
    fn patterns_flatten_to_a_blend() {
        let theme = Theme::default();
        let fill = Fill { pattern: PatternType::Gray50, fg: Color::Rgb(0x000000), bg: Color::Rgb(0xffffff) };
        assert_eq!(background(&fill, &theme).as_deref(), Some("#808080"));
        assert_eq!(background(&Fill::default(), &theme), None);
    }
}
