//! Text bodies: paragraphs, runs, bullets and numbering.

use deckcraft_engine::model::resolve::{self, Ctx};
use deckcraft_engine::model::text::{Action, Align, Bullet, Caps, ParaProps, RunKind, RunProps, Spacing, Strike, TextBody};
use deckcraft_engine::model::{Fill, Paragraph, Shape};
use odf_writer::text::write_inline;
use odf_writer::{Xml, units};

use super::Writer;
use super::paint::{Props, hex};

/// How a numbering scheme of DrawingML is written in ODF: (format, prefix, suffix).
fn numbering(scheme: &str) -> (&'static str, &'static str, &'static str) {
    let format = if scheme.starts_with("roman") {
        if scheme.starts_with("romanUc") { "I" } else { "i" }
    } else if scheme.starts_with("alpha") {
        if scheme.starts_with("alphaUc") { "A" } else { "a" }
    } else {
        "1"
    };
    if scheme.ends_with("ParenBoth") {
        (format, "(", ")")
    } else if scheme.ends_with("ParenR") {
        (format, "", ")")
    } else if scheme.ends_with("Plain") {
        (format, "", "")
    } else {
        (format, "", ".")
    }
}

fn underline(name: &str) -> Option<(&'static str, &'static str, &'static str)> {
    // (style, type, width)
    Some(match name {
        "none" => return None,
        "dbl" => ("solid", "double", "auto"),
        "heavy" => ("solid", "single", "bold"),
        "dotted" | "dottedHeavy" => ("dotted", "single", "auto"),
        "dash" | "dashHeavy" | "lgDash" | "lgDashHeavy" => ("dash", "single", "auto"),
        "wavy" | "wavyHeavy" | "wavyDbl" => ("wave", "single", "auto"),
        _ => ("solid", "single", "auto"),
    })
}

fn has_bullet(p: &ParaProps) -> bool {
    matches!(p.bullet, Some(Bullet::Char { .. } | Bullet::AutoNum { .. } | Bullet::Picture { .. }))
}

impl Writer<'_> {
    /// `style:text-properties` attributes of an effective run.
    fn text_attrs(&mut self, ctx: &Ctx, eff: &RunProps) -> Props {
        let mut p: Props = Vec::new();
        let font = resolve::font_family(ctx, eff);
        if !font.is_empty() {
            self.auto.font(&font);
            p.push(("style:font-name", font.clone()));
            p.push(("style:font-name-asian", font.clone()));
            p.push(("style:font-name-complex", font));
        }
        if let Some(size) = eff.size {
            for k in ["fo:font-size", "style:font-size-asian", "style:font-size-complex"] {
                p.push((k, units::pt(size)));
            }
        }
        if eff.bold == Some(true) {
            for k in ["fo:font-weight", "style:font-weight-asian", "style:font-weight-complex"] {
                p.push((k, "bold".into()));
            }
        }
        if eff.italic == Some(true) {
            for k in ["fo:font-style", "style:font-style-asian", "style:font-style-complex"] {
                p.push((k, "italic".into()));
            }
        }
        if let Some((style, kind, width)) = eff.underline.as_deref().and_then(underline) {
            p.push(("style:text-underline-style", style.into()));
            p.push(("style:text-underline-type", kind.into()));
            p.push(("style:text-underline-width", width.into()));
            p.push(("style:text-underline-color", "font-color".into()));
        }
        match eff.strike {
            Some(Strike::Single) => p.push(("style:text-line-through-style", "solid".into())),
            Some(Strike::Double) => {
                p.push(("style:text-line-through-style", "solid".into()));
                p.push(("style:text-line-through-type", "double".into()));
            }
            _ => {}
        }
        match eff.caps {
            Some(Caps::All) => p.push(("fo:text-transform", "uppercase".into())),
            Some(Caps::Small) => p.push(("fo:font-variant", "small-caps".into())),
            _ => {}
        }
        if let Some(b) = eff.baseline.filter(|b| *b != 0.0) {
            p.push(("style:text-position", if b > 0.0 { "super 58%".into() } else { "sub 58%".into() }));
        }
        if let Some(s) = eff.spacing.filter(|s| *s != 0.0) {
            p.push(("fo:letter-spacing", units::cm_from_pt(s)));
        }
        if let Some(h) = &eff.highlight {
            p.push(("fo:background-color", hex(ctx.color(h, None))));
        }
        if matches!(eff.fill, Some(Fill::Solid { .. } | Fill::Gradient(_) | Fill::Pattern(_))) {
            p.push(("fo:color", hex(resolve::text_color(ctx, eff))));
        }
        if let Some(lang) = eff.lang.as_deref().and_then(|l| l.split_once('-')) {
            p.push(("fo:language", lang.0.to_string()));
            p.push(("fo:country", lang.1.to_string()));
        }
        p
    }

    fn span_style(&mut self, props: Props) -> Result<Option<String>, String> {
        if props.is_empty() {
            return Ok(None);
        }
        self.auto
            .style("text", "T", None, |x| {
                x.open("style:text-properties");
                for (k, v) in &props {
                    x.attr(k, v);
                }
                x.close();
            })
            .map(Some)
    }

    fn paragraph_style(&mut self, eff: &ParaProps, listed: bool, empty_text: Props) -> Result<String, String> {
        self.auto.style("paragraph", "P", None, |x| {
            x.open("style:paragraph-properties");
            match eff.align {
                Some(Align::Left) => {
                    x.attr("fo:text-align", "start");
                }
                Some(Align::Center) => {
                    x.attr("fo:text-align", "center");
                }
                Some(Align::Right) => {
                    x.attr("fo:text-align", "end");
                }
                Some(Align::Justify | Align::JustLow | Align::Distributed | Align::ThaiDistributed) => {
                    x.attr("fo:text-align", "justify");
                }
                None => {}
            }
            if !listed {
                x.attr_opt("fo:margin-left", eff.margin_left.map(units::cm_from_pt));
                x.attr_opt("fo:text-indent", eff.indent.map(units::cm_from_pt));
            }
            x.attr_opt("fo:margin-right", eff.margin_right.map(units::cm_from_pt));
            match eff.line_spacing {
                Some(Spacing::Pct(p)) => {
                    x.attr("fo:line-height", format!("{}%", (p * if p <= 10.0 { 100.0 } else { 1.0 }).round()));
                }
                Some(Spacing::Pts(p)) => {
                    x.attr("style:line-height-at-least", units::cm_from_pt(p));
                }
                None => {}
            }
            if let Some(Spacing::Pts(p)) = eff.space_before {
                x.attr("fo:margin-top", units::cm_from_pt(p));
            }
            if let Some(Spacing::Pts(p)) = eff.space_after {
                x.attr("fo:margin-bottom", units::cm_from_pt(p));
            }
            if eff.rtl == Some(true) {
                x.attr("style:writing-mode", "rl-tb");
            }
            x.close();
            if !empty_text.is_empty() {
                x.open("style:text-properties");
                for (k, v) in &empty_text {
                    x.attr(k, v);
                }
                x.close();
            }
        })
    }

    /// The list style of a text body: one level entry per level used by a bulleted paragraph.
    fn list_style_for(&mut self, ctx: &Ctx, shape: &Shape, body: &TextBody) -> Result<Option<String>, String> {
        let mut levels: Vec<(u8, ParaProps)> = Vec::new();
        for p in &body.paragraphs {
            let eff = resolve::para(ctx, shape, p);
            if has_bullet(&eff) && !levels.iter().any(|(l, _)| *l == p.level) {
                levels.push((p.level, eff));
            }
        }
        if levels.is_empty() {
            return Ok(None);
        }
        levels.sort_by_key(|(l, _)| *l);
        let mut fonts = Vec::new();
        let name = self.auto.list_style(|x| {
            for (level, eff) in &levels {
                let n = u32::from(*level) + 1;
                let numbered = matches!(eff.bullet, Some(Bullet::AutoNum { .. }));
                match &eff.bullet {
                    Some(Bullet::AutoNum { scheme, start_at }) => {
                        let (format, prefix, suffix) = numbering(scheme);
                        x.open("text:list-level-style-number").attr("text:level", n).attr("style:num-format", format);
                        x.attr("style:num-prefix", prefix).attr("style:num-suffix", suffix).attr("text:start-value", start_at);
                    }
                    other => {
                        let ch = if let Some(Bullet::Char { char }) = other { char.chars().next().unwrap_or('•') } else { '•' };
                        x.open("text:list-level-style-bullet").attr("text:level", n).attr("text:bullet-char", ch.to_string());
                        x.attr("text:bullet-relative-size", "100%");
                    }
                }
                x.open("style:list-level-properties").attr("text:list-level-position-and-space-mode", "label-alignment");
                x.open("style:list-level-label-alignment").attr("text:label-followed-by", "listtab");
                let (left, indent) = (eff.margin_left.unwrap_or(0.0), eff.indent.unwrap_or(0.0));
                x.attr("text:list-tab-stop-position", units::cm_from_pt(left)).attr("fo:text-indent", units::cm_from_pt(indent)).attr("fo:margin-left", units::cm_from_pt(left));
                x.close();
                x.close();
                if let Some(font) = eff.bullet_font.as_deref().filter(|_| !numbered) {
                    fonts.push(font.to_string());
                    x.open("style:text-properties").attr("style:font-name", font);
                    x.close();
                }
                x.close();
            }
        })?;
        for f in fonts {
            self.auto.font(&f);
        }
        Ok(Some(name))
    }

    fn write_run(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, para: &Paragraph, run: &deckcraft_engine::model::Run) -> Result<(), String> {
        if matches!(run.kind, RunKind::Break) {
            x.open("text:line-break");
            x.close();
            return Ok(());
        }
        let eff = resolve::run(ctx, shape, para, &run.props);
        let attrs = self.text_attrs(ctx, &eff);
        let span = self.span_style(attrs)?;
        let link = match run.props.link.as_ref().map(|l| &l.action) {
            Some(Action::Url { url }) if deckcraft_engine::model::text::safe_url(url) => Some(url.clone()),
            _ => None,
        };
        if let Some(href) = &link {
            x.open("text:a").attr("xlink:type", "simple").attr("xlink:href", href);
        }
        if let Some(s) = &span {
            x.open("text:span").attr("text:style-name", s);
        }
        match &run.kind {
            RunKind::Field { field } if field.starts_with("slidenum") => {
                x.open("text:page-number").text(&run.text);
                x.close();
            }
            RunKind::Field { field } if field.starts_with("datetime") => {
                x.open("text:date").attr("text:fixed", "true").text(&run.text);
                x.close();
            }
            _ => write_inline(x, &run.text),
        }
        if span.is_some() {
            x.close();
        }
        if link.is_some() {
            x.close();
        }
        Ok(())
    }

    /// Writes the paragraphs of `body` as `text:p` and `text:list` content of the open element.
    pub fn write_text(&mut self, x: &mut Xml, ctx: &Ctx, shape: &Shape, body: &TextBody) -> Result<(), String> {
        let list_style = self.list_style_for(ctx, shape, body)?;
        let mut depth = 0usize;
        for para in &body.paragraphs {
            let eff = resolve::para(ctx, shape, para);
            let listed = has_bullet(&eff) && list_style.is_some();
            let target = if listed { usize::from(para.level) + 1 } else { 0 };
            while depth > target {
                x.close();
                x.close();
                depth -= 1;
            }
            if listed {
                if depth == target {
                    x.close();
                    self.open_item(x, &eff);
                }
                while depth < target {
                    x.open("text:list");
                    if depth == 0 {
                        x.attr_opt("text:style-name", list_style.as_deref());
                    }
                    self.open_item(x, &eff);
                    depth += 1;
                }
            }
            let empty_text = if para.runs.iter().all(|r| r.text.is_empty() && !matches!(r.kind, RunKind::Break)) {
                let end = resolve::run(ctx, shape, para, &para.end_props);
                self.text_attrs(ctx, &end).into_iter().filter(|(k, _)| k.starts_with("fo:font-size") || k.starts_with("style:font-name")).collect()
            } else {
                Vec::new()
            };
            let style = self.paragraph_style(&eff, listed, empty_text)?;
            x.open("text:p").attr("text:style-name", style);
            for run in &para.runs {
                self.write_run(x, ctx, shape, para, run)?;
            }
            x.close();
        }
        while depth > 0 {
            x.close();
            x.close();
            depth -= 1;
        }
        Ok(())
    }

    fn open_item(&self, x: &mut Xml, eff: &ParaProps) {
        x.open("text:list-item");
        if let Some(Bullet::AutoNum { start_at, .. }) = &eff.bullet
            && *start_at != 1
        {
            x.attr("text:start-value", start_at);
        }
    }
}
