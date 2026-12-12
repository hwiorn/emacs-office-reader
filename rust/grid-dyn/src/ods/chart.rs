//! Charts as embedded ODF chart objects: `Object N/content.xml` with the series' cell ranges and
//! a local table holding the values the series showed when the file was written.

use gridcraft_engine::core::{CellRef, Value};
use gridcraft_engine::model::{Chart, ChartKind, LegendPos, Series, Sheet, Workbook};
use gridcraft_engine::numfmt::{NumberFormat, format_value};
use odf_writer::{NAMESPACES, ODF_VERSION, Xml, units};

use super::formula::plain_range;

/// An embedded chart: its directory in the package and its `content.xml`.
pub struct Object {
    pub dir: String,
    pub content: String,
}

struct Kind {
    class: &'static str,
    vertical: bool,
    stacked: bool,
    percentage: bool,
    lines: bool,
    symbols: bool,
}

fn kind_of(k: ChartKind) -> Option<Kind> {
    use ChartKind::*;
    let plain = Kind { class: "chart:bar", vertical: false, stacked: false, percentage: false, lines: false, symbols: false };
    Some(match k {
        ColumnClustered => plain,
        ColumnStacked => Kind { stacked: true, ..plain },
        ColumnStacked100 => Kind { stacked: true, percentage: true, ..plain },
        BarClustered => Kind { vertical: true, ..plain },
        BarStacked => Kind { vertical: true, stacked: true, ..plain },
        BarStacked100 => Kind { vertical: true, stacked: true, percentage: true, ..plain },
        Line => Kind { class: "chart:line", lines: true, ..plain },
        LineMarkers => Kind { class: "chart:line", lines: true, symbols: true, ..plain },
        LineStacked => Kind { class: "chart:line", lines: true, stacked: true, ..plain },
        LineStacked100 => Kind { class: "chart:line", lines: true, stacked: true, percentage: true, ..plain },
        LineStacked100Markers => Kind { class: "chart:line", lines: true, stacked: true, percentage: true, symbols: true, ..plain },
        Area => Kind { class: "chart:area", ..plain },
        AreaStacked => Kind { class: "chart:area", stacked: true, ..plain },
        AreaStacked100 => Kind { class: "chart:area", stacked: true, percentage: true, ..plain },
        Pie => Kind { class: "chart:circle", ..plain },
        Doughnut => Kind { class: "chart:ring", ..plain },
        Scatter => Kind { class: "chart:scatter", symbols: true, ..plain },
        ScatterLines => Kind { class: "chart:scatter", lines: true, symbols: true, ..plain },
        Radar => Kind { class: "chart:radar", lines: true, ..plain },
        _ => return None,
    })
}

/// The cells a series formula names, as an ODF address and the values in row-major order.
struct Resolved {
    address: String,
    values: Vec<Value>,
}

fn resolve(wb: &Workbook, formula: &str) -> Option<Resolved> {
    let (sheet_name, from, to) = plain_range(formula)?;
    let sheet = wb.sheets.iter().find(|s| s.name.eq_ignore_ascii_case(&sheet_name))?;
    let a = CellRef::parse(&from)?;
    let b = to.as_deref().map_or(Some(a), CellRef::parse)?;
    let (r0, r1, c0, c1) = (a.row.min(b.row), a.row.max(b.row), a.col.min(b.col), a.col.max(b.col));
    let quoted = if sheet.name.chars().all(|c| c.is_alphanumeric() || c == '_') && !sheet.name.starts_with(|c: char| c.is_ascii_digit()) {
        sheet.name.clone()
    } else {
        format!("'{}'", sheet.name.replace('\'', "''"))
    };
    let address = if a == b {
        format!("{quoted}.{}", a.a1())
    } else {
        format!("{quoted}.{}:{quoted}.{}", CellRef::new(r0, c0).a1(), CellRef::new(r1, c1).a1())
    };
    let values = (r0..=r1).flat_map(|r| (c0..=c1).map(move |c| CellRef::new(r, c))).map(|c| sheet.value(c)).collect();
    Some(Resolved { address, values })
}

fn series_name(wb: &Workbook, s: &Series, index: usize) -> (Option<String>, String) {
    match s.name.as_deref() {
        Some(n) => match resolve(wb, n) {
            Some(r) => {
                let text = r.values.first().map(|v| format_value(v, &NumberFormat::general(), wb.date_system).text).unwrap_or_default();
                (Some(r.address), text)
            }
            None => (None, n.trim_matches('"').to_string()),
        },
        None => (None, format!("Series {}", index + 1)),
    }
}

fn write_cell(x: &mut Xml, v: Option<&Value>) {
    x.open("table:table-cell");
    match v {
        Some(Value::Number(n)) if n.is_finite() => {
            x.attr("office:value-type", "float").attr("office:value", units::number(*n));
            x.open("text:p").text(&units::number(*n));
            x.close();
        }
        Some(Value::Text(t)) => {
            x.attr("office:value-type", "string");
            x.open("text:p").text(t);
            x.close();
        }
        _ => {}
    }
    x.close();
}

/// The chart as an embedded object numbered `n`, or `None` for a chart kind ODF has no class for.
pub fn build(wb: &Workbook, _index: usize, _sheet: &Sheet, chart: &Chart, n: usize) -> Result<Option<Object>, String> {
    let Some(kind) = kind_of(chart.kind) else { return Ok(None) };
    let scatter = kind.class == "chart:scatter";
    let pie = matches!(kind.class, "chart:circle" | "chart:ring");
    let categories = chart.series.first().and_then(|s| s.categories.as_deref()).and_then(|c| resolve(wb, c));
    let series: Vec<(&Series, Option<Resolved>, Option<Resolved>)> =
        chart.series.iter().map(|s| (s, resolve(wb, &s.values), s.categories.as_deref().filter(|_| scatter).and_then(|c| resolve(wb, c)))).collect();
    if series.iter().any(|(_, v, _)| v.is_none()) || series.is_empty() {
        return Ok(None);
    }
    let rows = series.iter().filter_map(|(_, v, _)| v.as_ref().map(|r| r.values.len())).max().unwrap_or(0);

    let mut x = Xml::new();
    x.open("office:document-content");
    for (k, v) in NAMESPACES {
        x.attr(k, v);
    }
    x.attr("office:version", ODF_VERSION);
    x.open("office:automatic-styles");
    x.open("style:style").attr("style:name", "ch1").attr("style:family", "chart");
    x.open("style:chart-properties").attr("chart:auto-position", "true").attr("chart:auto-size", "true");
    x.close();
    x.close();
    x.open("style:style").attr("style:name", "ch2").attr("style:family", "chart");
    x.open("style:chart-properties");
    if kind.vertical {
        x.attr("chart:vertical", "true");
    }
    if kind.stacked {
        x.attr("chart:stacked", "true");
    }
    if kind.percentage {
        x.attr("chart:percentage", "true");
    }
    x.attr("chart:include-hidden-cell-content", "false").attr("chart:right-angled-axes", "true");
    x.close();
    x.close();
    for (i, (s, _, _)) in series.iter().enumerate() {
        x.open("style:style").attr("style:name", format!("ser{}", i + 1)).attr("style:family", "chart");
        x.open("style:chart-properties");
        if chart.data_labels {
            x.attr("chart:data-label-number", "value");
        }
        if kind.symbols && kind.lines {
            x.attr("chart:symbol-type", "automatic");
        } else if kind.symbols {
            x.attr("chart:symbol-type", "automatic");
        } else {
            x.attr("chart:symbol-type", "none");
        }
        if s.smooth {
            x.attr("chart:interpolation", "cubic-spline");
        }
        x.close();
        let colour = s.color.as_ref().and_then(|c| c.resolve(&wb.theme)).map(units::hex_color);
        x.open("style:graphic-properties");
        let line_only = kind.lines && !matches!(kind.class, "chart:area");
        x.attr("draw:stroke", if kind.lines || line_only { "solid" } else { "none" });
        if let Some(c) = &colour {
            if kind.lines {
                x.attr("svg:stroke-color", c);
            }
            x.attr("draw:fill", "solid").attr("draw:fill-color", c);
        }
        if scatter && !kind.lines {
            x.attr("draw:stroke", "none");
        }
        x.close();
        x.close();
    }
    x.close();
    x.open("office:body").open("office:chart");
    x.open("chart:chart").attr("chart:class", kind.class).attr("chart:style-name", "ch1");
    x.attr("svg:width", units::cm_from_px(f64::from(chart.anchor.width))).attr("svg:height", units::cm_from_px(f64::from(chart.anchor.height)));
    if let Some(t) = chart.title.as_deref().filter(|t| !t.is_empty()) {
        x.open("chart:title");
        x.leaf("text:p", t);
        x.close();
    }
    if chart.legend != LegendPos::None {
        let pos = match chart.legend {
            LegendPos::Top => "top",
            LegendPos::Left => "start",
            LegendPos::Right => "end",
            LegendPos::Bottom | LegendPos::None => "bottom",
        };
        x.open("chart:legend").attr("chart:legend-position", pos);
        x.close();
    }
    x.open("chart:plot-area").attr("chart:style-name", "ch2");
    if !pie {
        for (dimension, axis_name, title) in [("x", "primary-x", &chart.x_title), ("y", "primary-y", &chart.y_title)] {
            x.open("chart:axis").attr("chart:dimension", dimension).attr("chart:name", axis_name);
            if let Some(t) = title.as_deref().filter(|t| !t.is_empty()) {
                x.open("chart:title");
                x.leaf("text:p", t);
                x.close();
            }
            if dimension == "x"
                && !scatter
                && let Some(c) = &categories
            {
                x.open("chart:categories").attr("table:cell-range-address", &c.address);
                x.close();
            }
            if dimension == "y" && chart.gridlines {
                x.open("chart:grid").attr("chart:class", "major");
                x.close();
            }
            x.close();
        }
    }
    for (i, (s, values, domain)) in series.iter().enumerate() {
        let (label, _) = series_name(wb, s, i);
        let class = s.kind.and_then(kind_of).map_or(kind.class, |k| k.class);
        x.open("chart:series").attr("chart:style-name", format!("ser{}", i + 1)).attr("chart:class", class);
        x.attr("chart:values-cell-range-address", values.as_ref().map(|r| r.address.as_str()).unwrap_or_default());
        x.attr_opt("chart:label-cell-address", label.as_deref());
        if let Some(d) = domain {
            x.open("chart:domain").attr("table:cell-range-address", &d.address);
            x.close();
        }
        x.close();
    }
    x.open("chart:wall");
    x.close();
    x.close();
    x.open("table:table").attr("table:name", "local-table");
    x.open("table:table-header-columns").open("table:table-column");
    x.close();
    x.close();
    x.open("table:table-columns").open("table:table-column");
    if series.len() > 1 {
        x.attr("table:number-columns-repeated", series.len());
    }
    x.close();
    x.close();
    x.open("table:table-header-rows").open("table:table-row");
    x.open("table:table-cell");
    x.close();
    for (i, (s, _, _)) in series.iter().enumerate() {
        let (_, name) = series_name(wb, s, i);
        x.open("table:table-cell").attr("office:value-type", "string");
        x.leaf("text:p", &name);
        x.close();
    }
    x.close();
    x.close();
    x.open("table:table-rows");
    for r in 0..rows {
        x.open("table:table-row");
        write_cell(&mut x, categories.as_ref().and_then(|c| c.values.get(r)));
        for (_, values, _) in &series {
            write_cell(&mut x, values.as_ref().and_then(|v| v.values.get(r)));
        }
        x.close();
    }
    x.close();
    x.close();
    x.close();
    x.close();
    x.close();
    x.close();
    Ok(Some(Object { dir: format!("Object {n}"), content: x.finish()? }))
}
