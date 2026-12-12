//! Conversion of adapter results into compact Lisp data for the Emacs grid.

use std::collections::HashMap;

use emacs::{Env, IntoLisp, Result, Value};

use crate::doc::{BorderView, ChartInfo, SheetInfo, StyleView, Viewport};

/// Interns each symbol once per call.
pub struct Syms<'e> {
    env: &'e Env,
    map: HashMap<&'static str, Value<'e>>,
}

impl<'e> Syms<'e> {
    pub fn new(env: &'e Env) -> Syms<'e> {
        Syms {
            env,
            map: HashMap::new(),
        }
    }
    pub fn get(&mut self, name: &'static str) -> Result<Value<'e>> {
        if let Some(v) = self.map.get(name) {
            return Ok(*v);
        }
        let v = self.env.intern(name)?;
        self.map.insert(name, v);
        Ok(v)
    }
}

pub fn vector<'e>(env: &'e Env, items: &[Value<'e>]) -> Result<Value<'e>> {
    env.call("vector", items)
}

pub fn list<'e>(env: &'e Env, items: &[Value<'e>]) -> Result<Value<'e>> {
    env.list(items)
}

fn u32s<'e>(env: &'e Env, xs: &[u32]) -> Result<Vec<Value<'e>>> {
    xs.iter().map(|x| i64::from(*x).into_lisp(env)).collect()
}

fn border<'e>(env: &'e Env, syms: &mut Syms<'e>, b: &Option<BorderView>) -> Result<Value<'e>> {
    match b {
        None => ().into_lisp(env),
        Some(b) => env.cons(syms.get(b.style)?, b.color.as_deref()),
    }
}

/// `[BOLD ITALIC UNDERLINE STRIKE FONT-COLOR FILL-COLOR HALIGN VALIGN WRAP NUMFMT BORDERS
/// FONT-NAME FONT-SIZE INDENT ROTATION]`; BORDERS is `[LEFT RIGHT TOP BOTTOM]`, each nil or
/// `(STYLE . COLOR)`.
fn style<'e>(env: &'e Env, syms: &mut Syms<'e>, s: &StyleView) -> Result<Value<'e>> {
    let borders = [
        border(env, syms, &s.borders[0])?,
        border(env, syms, &s.borders[1])?,
        border(env, syms, &s.borders[2])?,
        border(env, syms, &s.borders[3])?,
    ];
    let underline = match s.underline {
        Some(u) => syms.get(u)?,
        None => ().into_lisp(env)?,
    };
    vector(
        env,
        &[
            s.bold.into_lisp(env)?,
            s.italic.into_lisp(env)?,
            underline,
            s.strike.into_lisp(env)?,
            s.font_color.as_deref().into_lisp(env)?,
            s.fill_color.as_deref().into_lisp(env)?,
            syms.get(s.halign)?,
            syms.get(s.valign)?,
            s.wrap.into_lisp(env)?,
            s.num_fmt.as_str().into_lisp(env)?,
            vector(env, &borders)?,
            s.font_name.as_str().into_lisp(env)?,
            (f64::from(s.font_size_centi) / 100.0).into_lisp(env)?,
            i64::from(s.indent).into_lisp(env)?,
            i64::from(s.rotation).into_lisp(env)?,
        ],
    )
}

/// See the `office-reader-grid-dyn-viewport` docstring for the layout. Built with as few module
/// calls as possible (each crosses into Emacs): one `vector` funcall per cell and per row, small
/// integers made once, and one string shared when the input text equals the display text.
pub fn viewport<'e>(env: &'e Env, v: &Viewport) -> Result<Value<'e>> {
    let mut syms = Syms::new(env);
    let nil = ().into_lisp(env)?;
    let make_vector = syms.get("vector")?;
    let mut ints: HashMap<u32, Value<'e>> = HashMap::new();
    let mut int = |n: u32| -> Result<Value<'e>> {
        if let Some(x) = ints.get(&n) {
            return Ok(*x);
        }
        let x = i64::from(n).into_lisp(env)?;
        ints.insert(n, x);
        Ok(x)
    };
    let ncols = v.ncols as usize;
    let mut rows = Vec::with_capacity(v.nrows as usize);
    let mut row = Vec::with_capacity(ncols);
    for r in 0..v.nrows as usize {
        row.clear();
        for c in 0..ncols {
            row.push(match &v.cells[r * ncols + c] {
                Some(cell) => {
                    let display = cell.display.as_str().into_lisp(env)?;
                    let input = if cell.input == cell.display {
                        display
                    } else {
                        cell.input.as_str().into_lisp(env)?
                    };
                    if cell.bar.is_some() || cell.icon.is_some() {
                        let bar = match &cell.bar {
                            Some((fraction, color, gradient)) => list(
                                env,
                                &[
                                    f64::from(*fraction).into_lisp(env)?,
                                    color.as_str().into_lisp(env)?,
                                    gradient.into_lisp(env)?,
                                ],
                            )?,
                            None => nil,
                        };
                        let icon = match &cell.icon {
                            Some((set, index)) => {
                                env.cons(set.as_str(), *index as i64)?
                            }
                            None => nil,
                        };
                        make_vector.call(
                            [display, input, int(cell.style)?, int(cell.flags)?, bar, icon]
                                .as_slice(),
                        )?
                    } else {
                        make_vector.call(
                            [display, input, int(cell.style)?, int(cell.flags)?].as_slice(),
                        )?
                    }
                }
                None => nil,
            });
        }
        rows.push(make_vector.call(row.as_slice())?);
    }
    let rows = make_vector.call(rows.as_slice())?;
    let styles: Vec<Value<'e>> = v
        .styles
        .iter()
        .map(|s| style(env, &mut syms, s))
        .collect::<Result<_>>()?;
    let merges: Vec<Value<'e>> = v
        .merges
        .iter()
        .map(|m| vector(env, &u32s(env, m)?))
        .collect::<Result<_>>()?;
    let frozen = match v.frozen {
        Some((r, c)) => env.cons(i64::from(r), i64::from(c))?,
        None => nil,
    };
    vector(
        env,
        &[
            i64::from(v.row0).into_lisp(env)?,
            i64::from(v.col0).into_lisp(env)?,
            i64::from(v.nrows).into_lisp(env)?,
            i64::from(v.ncols).into_lisp(env)?,
            rows,
            vector(env, &styles)?,
            list(env, &merges)?,
            vector(env, &u32s(env, &v.col_widths)?)?,
            vector(env, &u32s(env, &v.row_heights)?)?,
            frozen,
            list(env, &u32s(env, &v.hidden_rows)?)?,
            list(env, &u32s(env, &v.hidden_cols)?)?,
            v.gridlines.into_lisp(env)?,
        ],
    )
}

/// `([NAME VISIBILITY ACTIVE-P] ...)`.
pub fn sheets<'e>(env: &'e Env, sheets: &[SheetInfo]) -> Result<Value<'e>> {
    let mut syms = Syms::new(env);
    let items: Vec<Value<'e>> = sheets
        .iter()
        .map(|s| {
            vector(
                env,
                &[
                    s.name.as_str().into_lisp(env)?,
                    syms.get(s.visibility)?,
                    s.active.into_lisp(env)?,
                    s.tab_color.as_deref().into_lisp(env)?,
                ],
            )
        })
        .collect::<Result<_>>()?;
    list(env, &items)
}

/// `([ID KIND TITLE ROW COL DX DY X Y WIDTH HEIGHT] ...)`.
pub fn charts<'e>(env: &'e Env, charts: &[ChartInfo]) -> Result<Value<'e>> {
    let items: Vec<Value<'e>> = charts
        .iter()
        .map(|c| {
            vector(
                env,
                &[
                    i64::from(c.id).into_lisp(env)?,
                    c.kind.as_str().into_lisp(env)?,
                    c.title.as_deref().into_lisp(env)?,
                    i64::from(c.row).into_lisp(env)?,
                    i64::from(c.col).into_lisp(env)?,
                    f64::from(c.dx).into_lisp(env)?,
                    f64::from(c.dy).into_lisp(env)?,
                    f64::from(c.x).into_lisp(env)?,
                    f64::from(c.y).into_lisp(env)?,
                    f64::from(c.width).into_lisp(env)?,
                    f64::from(c.height).into_lisp(env)?,
                ],
            )
        })
        .collect::<Result<_>>()?;
    list(env, &items)
}

pub fn strings<'e>(env: &'e Env, xs: &[String]) -> Result<Value<'e>> {
    let items: Vec<Value<'e>> = xs
        .iter()
        .map(|s| s.as_str().into_lisp(env))
        .collect::<Result<_>>()?;
    list(env, &items)
}
