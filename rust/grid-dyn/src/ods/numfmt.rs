//! Excel number format codes as ODF number data styles.
//!
//! A code of up to four sections becomes one main style whose `style:map` entries point at the
//! further sections (`value()<0`, `value()=0`, explicit `[>100]` conditions). The kind of the
//! main section decides how a cell's value is typed (float, percentage, currency, date, time).

use std::collections::HashMap;

use odf_writer::Xml;

/// What a cell formatted by a style holds.
#[derive(Clone, Debug, PartialEq)]
pub enum Kind {
    Number,
    Percentage,
    /// An ISO 4217 code.
    Currency(String),
    Date,
    Time,
    Text,
}

/// A registered data style: its name in `office:automatic-styles` and what it formats.
#[derive(Clone, Debug, PartialEq)]
pub struct DataStyle {
    pub name: String,
    pub kind: Kind,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum DateTok {
    Year(usize),
    Month(usize),
    Minute(usize),
    Day(usize),
    Hour(usize),
    Second(usize),
    Frac(usize),
    AmPm,
    Elapsed(char, usize),
}

#[derive(Clone, Debug, PartialEq)]
enum Tok {
    Lit(String),
    Digit(char),
    Point,
    Comma,
    Percent,
    Exp,
    Slash,
    At,
    General,
    Currency(String),
    Date(DateTok),
}

#[derive(Debug, Default)]
struct Section {
    cond: Option<String>,
    color: Option<[u8; 3]>,
    toks: Vec<Tok>,
}

const CURRENCIES: &[(&str, &str)] = &[
    ("$", "USD"),
    ("€", "EUR"),
    ("£", "GBP"),
    ("¥", "JPY"),
    ("￥", "CNY"),
    ("₩", "KRW"),
    ("₹", "INR"),
    ("₽", "RUB"),
    ("฿", "THB"),
    ("₫", "VND"),
    ("₪", "ILS"),
    ("₺", "TRY"),
    ("₴", "UAH"),
    ("₦", "NGN"),
    ("zł", "PLN"),
    ("kr", "SEK"),
    ("R$", "BRL"),
];

const COLORS: &[(&str, [u8; 3])] = &[
    ("black", [0, 0, 0]),
    ("blue", [0, 0, 255]),
    ("cyan", [0, 255, 255]),
    ("green", [0, 255, 0]),
    ("magenta", [255, 0, 255]),
    ("red", [255, 0, 0]),
    ("white", [255, 255, 255]),
    ("yellow", [255, 255, 0]),
];

fn currency_code(symbol: &str) -> String {
    if symbol.len() == 3 && symbol.chars().all(|c| c.is_ascii_uppercase()) {
        return symbol.to_string();
    }
    CURRENCIES.iter().find(|(s, _)| *s == symbol).map_or_else(|| "XXX".to_string(), |(_, c)| (*c).to_string())
}

/// The sections of `code` split at `;` outside quotes, brackets and escapes.
fn split_sections(code: &str) -> Vec<String> {
    let mut sections = vec![String::new()];
    let mut chars = code.chars();
    let (mut quoted, mut bracket) = (false, false);
    while let Some(c) = chars.next() {
        let current = sections.last_mut().expect("starts non-empty");
        match c {
            '"' if !bracket => {
                quoted = !quoted;
                current.push(c);
            }
            '[' if !quoted => {
                bracket = true;
                current.push(c);
            }
            ']' if !quoted => {
                bracket = false;
                current.push(c);
            }
            '\\' | '_' | '*' if !quoted && !bracket => {
                current.push(c);
                if let Some(next) = chars.next() {
                    current.push(next);
                }
            }
            ';' if !quoted && !bracket => sections.push(String::new()),
            c => current.push(c),
        }
    }
    sections
}

fn condition(text: &str) -> Option<String> {
    let t = text.trim();
    let op_len = t.chars().take_while(|c| matches!(c, '<' | '>' | '=')).count();
    if op_len == 0 || op_len > 2 {
        return None;
    }
    let (op, num) = t.split_at(op_len);
    num.trim().parse::<f64>().ok()?;
    let op = match op {
        "<>" => "!=",
        o => o,
    };
    Some(format!("value(){op}{}", num.trim()))
}

fn parse_section(text: &str) -> Section {
    let mut section = Section::default();
    let chars: Vec<char> = text.chars().collect();
    let mut i = 0;
    let mut literal = String::new();
    let flush = |literal: &mut String, toks: &mut Vec<Tok>| {
        if !literal.is_empty() {
            toks.push(Tok::Lit(std::mem::take(literal)));
        }
    };
    while i < chars.len() {
        let c = chars[i];
        match c {
            '"' => {
                i += 1;
                while i < chars.len() && chars[i] != '"' {
                    literal.push(chars[i]);
                    i += 1;
                }
            }
            '\\' => {
                i += 1;
                if let Some(n) = chars.get(i) {
                    literal.push(*n);
                }
            }
            '_' => {
                i += 1;
                literal.push(' ');
            }
            '*' => i += 1,
            '[' => {
                let end = chars[i..].iter().position(|c| *c == ']').map_or(chars.len(), |p| i + p);
                let inner: String = chars[i + 1..end.min(chars.len())].iter().collect();
                let lower = inner.to_lowercase();
                i = end;
                if let Some(rest) = inner.strip_prefix('$') {
                    let symbol = rest.split('-').next().unwrap_or("");
                    if !symbol.is_empty() {
                        flush(&mut literal, &mut section.toks);
                        section.toks.push(Tok::Currency(symbol.to_string()));
                    }
                } else if let Some((_, rgb)) = COLORS.iter().find(|(n, _)| *n == lower) {
                    section.color = Some(*rgb);
                } else if let Some(cond) = condition(&inner) {
                    section.cond = Some(cond);
                } else if matches!(lower.as_str(), "h" | "hh" | "m" | "mm" | "s" | "ss") {
                    flush(&mut literal, &mut section.toks);
                    let letter = lower.chars().next().unwrap_or('h');
                    section.toks.push(Tok::Date(DateTok::Elapsed(letter, lower.len())));
                }
            }
            'y' | 'Y' | 'm' | 'M' | 'd' | 'D' | 'h' | 'H' | 's' | 'S' => {
                let lc = c.to_ascii_lowercase();
                let run = chars[i..].iter().take_while(|x| x.to_ascii_lowercase() == lc).count();
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::Date(match lc {
                    'y' => DateTok::Year(run),
                    'm' => DateTok::Month(run),
                    'd' => DateTok::Day(run),
                    'h' => DateTok::Hour(run),
                    _ => DateTok::Second(run),
                }));
                i += run - 1;
            }
            'a' | 'A' => {
                let rest: String = chars[i..].iter().take(5).collect::<String>().to_lowercase();
                if rest.starts_with("am/pm") {
                    flush(&mut literal, &mut section.toks);
                    section.toks.push(Tok::Date(DateTok::AmPm));
                    i += 4;
                } else if rest.starts_with("a/p") {
                    flush(&mut literal, &mut section.toks);
                    section.toks.push(Tok::Date(DateTok::AmPm));
                    i += 2;
                } else {
                    literal.push(c);
                }
            }
            'e' | 'E' if matches!(chars.get(i + 1), Some('+' | '-')) => {
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::Exp);
                i += 1;
            }
            'G' | 'g' if chars[i..].iter().take(7).collect::<String>().eq_ignore_ascii_case("general") => {
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::General);
                i += 6;
            }
            '0' | '#' | '?' => {
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::Digit(c));
            }
            '.' => {
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::Point);
            }
            ',' => {
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::Comma);
            }
            '%' => {
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::Percent);
            }
            '/' => {
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::Slash);
            }
            '@' => {
                flush(&mut literal, &mut section.toks);
                section.toks.push(Tok::At);
            }
            c => literal.push(c),
        }
        i += 1;
    }
    flush(&mut literal, &mut section.toks);
    resolve_minutes(&mut section.toks);
    turn_fractions_of_seconds(&mut section.toks);
    section
}

/// `m` is minutes when an hour comes before it or seconds come after it, month otherwise.
fn resolve_minutes(toks: &mut [Tok]) {
    let date_at = |i: usize, toks: &[Tok], forward: bool| -> Option<DateTok> {
        let mut seq: Box<dyn Iterator<Item = &Tok>> =
            if forward { Box::new(toks[i + 1..].iter()) } else { Box::new(toks[..i].iter().rev()) };
        seq.find_map(|t| if let Tok::Date(d) = t { Some(*d) } else { None })
    };
    for i in 0..toks.len() {
        if let Tok::Date(DateTok::Month(n)) = toks[i] {
            let after_hour = matches!(date_at(i, toks, false), Some(DateTok::Hour(_) | DateTok::Elapsed('h', _)));
            let before_second = matches!(date_at(i, toks, true), Some(DateTok::Second(_) | DateTok::Elapsed('s', _)));
            if after_hour || before_second {
                toks[i] = Tok::Date(DateTok::Minute(n));
            }
        }
    }
}

/// `.00` straight after seconds is the fraction of the second, not a decimal point.
fn turn_fractions_of_seconds(toks: &mut Vec<Tok>) {
    let mut i = 0;
    while i + 1 < toks.len() {
        if matches!(toks[i], Tok::Date(DateTok::Second(_) | DateTok::Elapsed('s', _))) && toks[i + 1] == Tok::Point {
            let zeros = toks[i + 2..].iter().take_while(|t| **t == Tok::Digit('0')).count();
            if zeros > 0 {
                toks.splice(i + 1..i + 2 + zeros, [Tok::Date(DateTok::Frac(zeros))]);
            }
        }
        i += 1;
    }
}

fn is_date(s: &Section) -> bool {
    s.toks.iter().any(|t| matches!(t, Tok::Date(_)))
}

fn kind_of(s: &Section) -> Kind {
    if is_date(s) {
        let calendar = s.toks.iter().any(|t| matches!(t, Tok::Date(DateTok::Year(_) | DateTok::Month(_) | DateTok::Day(_))));
        return if calendar { Kind::Date } else { Kind::Time };
    }
    let digits = s.toks.iter().any(|t| matches!(t, Tok::Digit(_)));
    if let Some(Tok::Currency(sym)) = s.toks.iter().find(|t| matches!(t, Tok::Currency(_))) {
        return Kind::Currency(currency_code(sym));
    }
    if s.toks.contains(&Tok::Percent) {
        return Kind::Percentage;
    }
    if !digits && s.toks.contains(&Tok::At) {
        return Kind::Text;
    }
    if digits
        && let Some(Tok::Lit(sym)) = s.toks.iter().find(|t| matches!(t, Tok::Lit(l) if CURRENCIES.iter().any(|(c, _)| l.contains(c))))
        && let Some((_, code)) = CURRENCIES.iter().find(|(c, _)| sym.contains(c))
    {
        return Kind::Currency((*code).to_string());
    }
    Kind::Number
}

fn is_fraction(s: &Section) -> bool {
    let Some(slash) = s.toks.iter().position(|t| *t == Tok::Slash) else { return false };
    matches!(s.toks[..slash].last(), Some(Tok::Digit(_))) && matches!(s.toks.get(slash + 1), Some(Tok::Digit(_) | Tok::Lit(_)))
}

fn text(x: &mut Xml, s: &str) {
    if !s.is_empty() {
        x.leaf("number:text", s);
    }
}

fn long(x: &mut Xml, n: usize) {
    if n >= 2 {
        x.attr("number:style", "long");
    }
}

fn write_date_parts(x: &mut Xml, toks: &[Tok]) {
    for (i, t) in toks.iter().enumerate() {
        match t {
            Tok::Lit(s) => text(x, s),
            Tok::Date(d) => match *d {
                DateTok::Year(n) => {
                    x.open("number:year");
                    if n >= 3 {
                        x.attr("number:style", "long");
                    }
                    x.close();
                }
                DateTok::Month(n) => {
                    x.open("number:month");
                    if n >= 3 {
                        x.attr("number:textual", "true");
                    }
                    if n == 2 || n >= 4 {
                        x.attr("number:style", "long");
                    }
                    x.close();
                }
                DateTok::Day(n) if n >= 3 => {
                    x.open("number:day-of-week");
                    if n >= 4 {
                        x.attr("number:style", "long");
                    }
                    x.close();
                }
                DateTok::Day(n) => {
                    x.open("number:day");
                    long(x, n);
                    x.close();
                }
                DateTok::Hour(n) => {
                    x.open("number:hours");
                    long(x, n);
                    x.close();
                }
                DateTok::Minute(n) => {
                    x.open("number:minutes");
                    long(x, n);
                    x.close();
                }
                DateTok::Second(n) => {
                    x.open("number:seconds");
                    long(x, n);
                    if let Some(Tok::Date(DateTok::Frac(places))) = toks.get(i + 1) {
                        x.attr("number:decimal-places", places);
                    }
                    x.close();
                }
                DateTok::Frac(_) => {}
                DateTok::AmPm => {
                    x.open("number:am-pm");
                    x.close();
                }
                DateTok::Elapsed(letter, n) => {
                    x.open(match letter {
                        'h' => "number:hours",
                        'm' => "number:minutes",
                        _ => "number:seconds",
                    });
                    long(x, n);
                    x.attr("number:truncate-on-overflow", "false");
                    if let Some(Tok::Date(DateTok::Frac(places))) = toks.get(i + 1) {
                        x.attr("number:decimal-places", places);
                    }
                    x.close();
                }
            },
            _ => {}
        }
    }
}

/// Counts of digit placeholders around the decimal point and the commas that group or scale.
struct Digits {
    min_int: usize,
    decimals: usize,
    min_decimals: usize,
    grouping: bool,
    scale: u32,
}

fn digits_of(toks: &[Tok]) -> Digits {
    let mut d = Digits { min_int: 0, decimals: 0, min_decimals: 0, grouping: false, scale: 0 };
    let mut after_point = false;
    let last_digit = toks.iter().rposition(|t| matches!(t, Tok::Digit(_)));
    let first_digit = toks.iter().position(|t| matches!(t, Tok::Digit(_)));
    for (i, t) in toks.iter().enumerate() {
        match t {
            Tok::Digit(c) if after_point => {
                d.decimals += 1;
                d.min_decimals += usize::from(*c == '0');
            }
            Tok::Digit(c) => d.min_int += usize::from(*c == '0'),
            Tok::Point if first_digit.is_some() => after_point = true,
            Tok::Exp | Tok::Slash => break,
            Tok::Comma => match (first_digit, last_digit) {
                (Some(f), Some(l)) if i > f && i < l && !after_point => d.grouping = true,
                (Some(_), Some(l)) if i > l => d.scale += 1,
                _ => {}
            },
            _ => {}
        }
    }
    d
}

fn write_number_parts(x: &mut Xml, s: &Section) {
    let fraction = is_fraction(s);
    let scientific = s.toks.contains(&Tok::Exp);
    let mut emitted = false;
    let d = digits_of(&s.toks);
    let fixed_denominator = fraction.then(|| s.toks.iter().position(|t| *t == Tok::Slash).map(|p| p + 1)).flatten();
    let mut i = 0;
    while i < s.toks.len() {
        match &s.toks[i] {
            Tok::Lit(t) if Some(i) == fixed_denominator && t.chars().all(|c| c.is_ascii_digit()) => {}
            Tok::Lit(t) => text(x, t),
            Tok::Percent => text(x, "%"),
            Tok::Currency(sym) => {
                x.open("number:currency-symbol").text(sym);
                x.close();
            }
            Tok::At => {
                x.open("number:text-content");
                x.close();
            }
            Tok::General => {
                x.open("number:number");
                x.close();
            }
            Tok::Digit(_) | Tok::Point | Tok::Comma | Tok::Exp | Tok::Slash if !emitted => {
                emitted = true;
                if fraction {
                    write_fraction(x, &s.toks);
                } else if scientific {
                    let exp_digits = s.toks.iter().skip_while(|t| **t != Tok::Exp).filter(|t| matches!(t, Tok::Digit(_))).count();
                    x.open("number:scientific-number");
                    x.attr("number:decimal-places", d.decimals).attr("number:min-decimal-places", d.min_decimals);
                    x.attr("number:min-integer-digits", d.min_int.max(1)).attr("number:min-exponent-digits", exp_digits.max(1));
                    x.close();
                } else {
                    x.open("number:number");
                    x.attr("number:decimal-places", d.decimals).attr("number:min-decimal-places", d.min_decimals);
                    x.attr("number:min-integer-digits", d.min_int);
                    if d.grouping {
                        x.attr("number:grouping", "true");
                    }
                    if d.scale > 0 {
                        x.attr("number:display-factor", 1000u64.pow(d.scale.min(4)));
                    }
                    x.close();
                }
            }
            _ => {}
        }
        i += 1;
    }
}

fn write_fraction(x: &mut Xml, toks: &[Tok]) {
    let slash = toks.iter().position(|t| *t == Tok::Slash).unwrap_or(0);
    let numerator = toks[..slash].iter().rev().take_while(|t| matches!(t, Tok::Digit(_))).count();
    let int_digits = toks[..slash - numerator].iter().filter(|t| matches!(t, Tok::Digit(_))).count();
    let denom: Vec<&Tok> = toks[slash + 1..].iter().take_while(|t| matches!(t, Tok::Digit(_) | Tok::Lit(_))).collect();
    let fixed: String = denom
        .iter()
        .filter_map(|t| if let Tok::Lit(l) = t { Some(l.as_str()) } else { None })
        .collect::<String>()
        .chars()
        .filter(char::is_ascii_digit)
        .collect();
    let denom_digits = denom.iter().filter(|t| matches!(t, Tok::Digit(_))).count();
    x.open("number:fraction");
    x.attr("number:min-integer-digits", toks[..slash - numerator].iter().filter(|t| **t == Tok::Digit('0')).count().min(int_digits));
    x.attr("number:min-numerator-digits", numerator.max(1));
    x.attr("number:min-denominator-digits", denom_digits.max(1));
    if !fixed.is_empty() {
        x.attr("number:denominator-value", &fixed);
    }
    x.close();
}

fn write_style(x: &mut Xml, name: &str, s: &Section, kind: &Kind, maps: &[(String, String)]) {
    let element = match kind {
        Kind::Percentage => "number:percentage-style",
        Kind::Currency(_) => "number:currency-style",
        Kind::Date => "number:date-style",
        Kind::Time => "number:time-style",
        Kind::Text => "number:text-style",
        Kind::Number => "number:number-style",
    };
    x.open(element).attr("style:name", name).attr("style:family", "data-style");
    if matches!(kind, Kind::Date | Kind::Time) {
        write_date_parts(x, &s.toks);
    } else {
        write_number_parts(x, s);
    }
    if let Some([r, g, b]) = s.color {
        x.open("style:text-properties").attr("fo:color", format!("#{r:02x}{g:02x}{b:02x}"));
        x.close();
    }
    for (cond, target) in maps {
        x.open("style:map").attr("style:condition", cond).attr("style:apply-style-name", target);
        x.close();
    }
    x.close();
}

/// Data styles registered by number format code, written once each into the automatic styles.
#[derive(Default)]
pub struct DataStyles {
    by_code: HashMap<String, Option<DataStyle>>,
    markup: Vec<String>,
}

impl DataStyles {
    /// The data style for `code`, `None` for General (or a code with nothing to show).
    pub fn style_for(&mut self, code: &str) -> Result<Option<DataStyle>, String> {
        if let Some(found) = self.by_code.get(code) {
            return Ok(found.clone());
        }
        let made = self.make(code)?;
        self.by_code.insert(code.to_string(), made.clone());
        Ok(made)
    }

    fn make(&mut self, code: &str) -> Result<Option<DataStyle>, String> {
        let trimmed = code.trim();
        if trimmed.is_empty() || trimmed.eq_ignore_ascii_case("general") {
            return Ok(None);
        }
        let mut sections: Vec<Section> = split_sections(code).iter().take(4).map(|s| parse_section(s)).collect();
        if sections.iter().all(|s| s.toks.iter().all(|t| matches!(t, Tok::General))) {
            return Ok(None);
        }
        let last_is_text = sections.last().is_some_and(|s| s.toks.contains(&Tok::At) && !s.toks.iter().any(|t| matches!(t, Tok::Digit(_))));
        if sections.len() == 4 || (sections.len() > 1 && last_is_text) {
            sections.pop();
        }
        let id = self.markup.len() + 1;
        let name = format!("N{id}");
        let implied: Vec<Option<String>> = match sections.len() {
            1 => vec![None],
            2 => vec![None, Some("value()<0".to_string())],
            _ => vec![None, Some("value()<0".to_string()), Some("value()=0".to_string())],
        };
        let explicit = sections.iter().any(|s| s.cond.is_some());
        let conds: Vec<Option<String>> =
            sections.iter().zip(&implied).map(|(s, d)| s.cond.clone().or_else(|| if explicit { None } else { d.clone() })).collect();
        let main = conds.iter().position(Option::is_none).unwrap_or(0);
        let mut x = Xml::fragment();
        let mut maps = Vec::new();
        for (i, s) in sections.iter().enumerate() {
            if i == main {
                continue;
            }
            let part = format!("{name}P{i}");
            write_style(&mut x, &part, s, &kind_of(s), &[]);
            maps.push((conds[i].clone().unwrap_or_else(|| "value()>=0".to_string()), part));
        }
        let kind = kind_of(&sections[main]);
        write_style(&mut x, &name, &sections[main], &kind, &maps);
        self.markup.push(x.finish()?);
        Ok(Some(DataStyle { name, kind }))
    }

    /// Writes every registered style as children of `office:automatic-styles`.
    pub fn write(&self, x: &mut Xml) {
        for m in &self.markup {
            x.raw(m);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn xml_of(code: &str) -> (Option<DataStyle>, String) {
        let mut ds = DataStyles::default();
        let style = ds.style_for(code).unwrap();
        let mut x = Xml::fragment();
        x.open("root");
        ds.write(&mut x);
        x.close();
        (style, x.finish().unwrap())
    }

    #[test]
    fn general_has_no_style() {
        assert_eq!(xml_of("General").0, None);
        assert_eq!(xml_of("").0, None);
    }

    #[test]
    fn fixed_decimals_with_grouping() {
        let (style, xml) = xml_of("#,##0.00");
        assert_eq!(style.unwrap().kind, Kind::Number);
        assert!(xml.contains("number:decimal-places=\"2\" number:min-decimal-places=\"2\" number:min-integer-digits=\"1\" number:grouping=\"true\""), "{xml}");
    }

    #[test]
    fn optional_decimals_and_integer_padding() {
        let xml = xml_of("0000.0#").1;
        assert!(xml.contains("number:decimal-places=\"2\" number:min-decimal-places=\"1\" number:min-integer-digits=\"4\""), "{xml}");
    }

    #[test]
    fn percentage_keeps_the_sign_as_text() {
        let (style, xml) = xml_of("0.0%");
        assert_eq!(style.unwrap().kind, Kind::Percentage);
        assert!(xml.contains("<number:percentage-style"), "{xml}");
        assert!(xml.contains("<number:text>%</number:text>"), "{xml}");
    }

    #[test]
    fn currency_symbol_and_code() {
        let (style, xml) = xml_of("[$₩-412]#,##0");
        assert_eq!(style.unwrap().kind, Kind::Currency("KRW".into()));
        assert!(xml.contains("<number:currency-symbol>₩</number:currency-symbol>"), "{xml}");
        assert_eq!(xml_of("\"$\"#,##0.00").0.unwrap().kind, Kind::Currency("USD".into()));
    }

    #[test]
    fn dates_and_month_versus_minute() {
        let (style, xml) = xml_of("yyyy-mm-dd");
        assert_eq!(style.unwrap().kind, Kind::Date);
        assert!(xml.contains("<number:year number:style=\"long\"/><number:text>-</number:text><number:month number:style=\"long\"/>"), "{xml}");
        let (style, xml) = xml_of("h:mm:ss AM/PM");
        assert_eq!(style.unwrap().kind, Kind::Time);
        assert!(xml.contains("<number:hours/><number:text>:</number:text><number:minutes number:style=\"long\"/>"), "{xml}");
        assert!(xml.contains("<number:am-pm/>"), "{xml}");
        let xml = xml_of("mmm d, yyyy").1;
        assert!(xml.contains("<number:month number:textual=\"true\"/>"), "{xml}");
        let xml = xml_of("dddd").1;
        assert!(xml.contains("<number:day-of-week number:style=\"long\"/>"), "{xml}");
    }

    #[test]
    fn elapsed_time_and_fractional_seconds() {
        let xml = xml_of("[h]:mm:ss.00").1;
        assert!(xml.contains("<number:hours number:truncate-on-overflow=\"false\"/>"), "{xml}");
        assert!(xml.contains("<number:seconds number:style=\"long\" number:decimal-places=\"2\"/>"), "{xml}");
    }

    #[test]
    fn negative_and_zero_sections_become_maps() {
        let (style, xml) = xml_of("0.00;[Red]-0.00;\"zero\"");
        let name = style.unwrap().name;
        assert!(xml.contains(&format!("style:name=\"{name}P1\"")), "{xml}");
        assert!(xml.contains("fo:color=\"#ff0000\""), "{xml}");
        assert!(xml.contains("style:condition=\"value()&lt;0\" style:apply-style-name=\""), "{xml}");
        assert!(xml.contains("style:condition=\"value()=0\""), "{xml}");
    }

    #[test]
    fn explicit_conditions() {
        let xml = xml_of("[>=1000]0.0,\"K\";0").1;
        assert!(xml.contains("style:condition=\"value()&gt;=1000\""), "{xml}");
    }

    #[test]
    fn scientific_and_fraction() {
        let xml = xml_of("0.00E+00").1;
        assert!(xml.contains("<number:scientific-number number:decimal-places=\"2\" number:min-decimal-places=\"2\" number:min-integer-digits=\"1\" number:min-exponent-digits=\"2\"/>"), "{xml}");
        let xml = xml_of("# ?/?").1;
        assert!(xml.contains("<number:fraction"), "{xml}");
        let xml = xml_of("# ??/16").1;
        assert!(xml.contains("number:denominator-value=\"16\""), "{xml}");
    }

    #[test]
    fn scaling_commas_and_text_format() {
        let xml = xml_of("0.0,,").1;
        assert!(xml.contains("number:display-factor=\"1000000\""), "{xml}");
        let (style, xml) = xml_of("\"No. \"@");
        assert_eq!(style.unwrap().kind, Kind::Text);
        assert!(xml.contains("<number:text-content/>"), "{xml}");
    }

    #[test]
    fn styles_are_shared_per_code() {
        let mut ds = DataStyles::default();
        let a = ds.style_for("0.00").unwrap().unwrap();
        let b = ds.style_for("0.00").unwrap().unwrap();
        let c = ds.style_for("0.0").unwrap().unwrap();
        assert_eq!(a, b);
        assert_ne!(a.name, c.name);
    }
}
