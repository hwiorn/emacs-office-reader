//! Excel A1 formulas as OpenFormula (`of:=`): `SUM(A1:B2;C3)` becomes `SUM([.A1:.B2];[.C3])`,
//! references to other sheets `[$Sheet2.A1]`, argument separators `;`, array rows `|`.

/// A table a structured reference can name, with its place on its sheet (0-based).
#[derive(Clone, Debug)]
pub struct TableInfo {
    pub name: String,
    pub sheet: String,
    pub columns: Vec<String>,
    pub top: u32,
    pub left: u32,
    pub bottom: u32,
    pub header: bool,
    pub totals: bool,
}

/// Functions OpenFormula (ODF 1.2) lacks that spreadsheet applications know under a
/// `COM.MICROSOFT.` name.
const MICROSOFT: &[&str] = &[
    "STDEV.S", "STDEV.P", "VAR.S", "VAR.P", "MODE.SNGL", "MODE.MULT", "PERCENTILE.INC", "PERCENTILE.EXC", "QUARTILE.INC", "QUARTILE.EXC",
    "PERCENTRANK.INC", "PERCENTRANK.EXC", "RANK.EQ", "RANK.AVG", "NORM.DIST", "NORM.INV", "NORM.S.DIST", "NORM.S.INV", "T.DIST", "T.DIST.2T",
    "T.DIST.RT", "T.INV", "T.INV.2T", "T.TEST", "CHISQ.DIST", "CHISQ.DIST.RT", "CHISQ.INV", "CHISQ.INV.RT", "CHISQ.TEST", "F.DIST",
    "F.DIST.RT", "F.INV", "F.INV.RT", "F.TEST", "BINOM.DIST", "BINOM.INV", "POISSON.DIST", "EXPON.DIST", "GAMMA.DIST", "GAMMA.INV",
    "BETA.DIST", "BETA.INV", "LOGNORM.DIST", "LOGNORM.INV", "WEIBULL.DIST", "HYPGEOM.DIST", "NEGBINOM.DIST", "CONFIDENCE.NORM",
    "CONFIDENCE.T", "COVARIANCE.P", "COVARIANCE.S", "Z.TEST", "CEILING.MATH", "FLOOR.MATH", "CEILING.PRECISE", "FLOOR.PRECISE",
    "IFS", "SWITCH", "MAXIFS", "MINIFS", "CONCAT", "TEXTJOIN", "XLOOKUP", "XMATCH", "FILTER", "SORT", "SORTBY", "UNIQUE", "SEQUENCE",
    "RANDARRAY", "LET", "FORECAST.LINEAR", "DAYS", "ISOWEEKNUM", "ARABIC", "BASE", "DECIMAL", "COMBINA", "GAMMALN.PRECISE", "ERF.PRECISE",
    "ERFC.PRECISE", "STDEVA", "XOR",
];

fn is_word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_' || c == '.'
}

fn column_number(letters: &str) -> Option<u32> {
    if letters.is_empty() || letters.len() > 3 {
        return None;
    }
    let n = letters.bytes().try_fold(0u32, |acc, b| b.is_ascii_alphabetic().then(|| acc * 26 + u32::from(b.to_ascii_uppercase() - b'A' + 1)))?;
    (n <= 16384).then_some(n)
}

fn column_letters(mut n: u32) -> String {
    let mut out = Vec::new();
    while n > 0 {
        let r = (n - 1) % 26;
        out.push(char::from(b'A' + r as u8));
        n = (n - 1) / 26;
    }
    out.iter().rev().collect()
}

/// A cell, column or row reference part with its `$` marks.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Part {
    col: Option<(u32, bool)>,
    row: Option<(u32, bool)>,
}

impl Part {
    fn text(&self) -> String {
        let mut s = String::new();
        if let Some((c, abs)) = self.col {
            if abs {
                s.push('$');
            }
            s.push_str(&column_letters(c));
        }
        if let Some((r, abs)) = self.row {
            if abs {
                s.push('$');
            }
            s.push_str(&r.to_string());
        }
        s
    }
}

/// Parses `$?COL$?ROW`, `$?COL` or `$?ROW` at `i`; returns the part and the index after it.
fn parse_part(chars: &[char], mut i: usize, allow_bare: bool) -> Option<(Part, usize)> {
    let col_abs = chars.get(i) == Some(&'$');
    if col_abs {
        i += 1;
    }
    let start = i;
    while chars.get(i).is_some_and(char::is_ascii_alphabetic) {
        i += 1;
    }
    let letters: String = chars[start..i].iter().collect();
    let col = column_number(&letters);
    let row_abs = chars.get(i) == Some(&'$');
    let digits_at = if row_abs { i + 1 } else { i };
    let mut j = digits_at;
    while chars.get(j).is_some_and(char::is_ascii_digit) {
        j += 1;
    }
    let digits: String = chars[digits_at..j].iter().collect();
    match (col, digits.parse::<u32>().ok().filter(|r| *r >= 1 && !digits.starts_with('0'))) {
        (Some(c), Some(r)) => Some((Part { col: Some((c, col_abs)), row: Some((r, row_abs)) }, j)),
        (Some(c), None) if allow_bare && !row_abs && digits.is_empty() => Some((Part { col: Some((c, col_abs)), row: None }, i)),
        (None, Some(r)) if allow_bare && letters.is_empty() && !col_abs && !row_abs => Some((Part { col: None, row: Some((r, false)) }, j)),
        _ => None,
    }
}

fn sheet_token(name: &str) -> String {
    let plain = !name.is_empty() && !name.starts_with(|c: char| c.is_ascii_digit()) && name.chars().all(|c| c.is_alphanumeric() || c == '_');
    if plain { name.to_string() } else { format!("'{}'", name.replace('\'', "''")) }
}

/// A reference in OpenFormula: `[.A1:.B2]`, `[$Other.A1]`.
fn reference(sheet: Option<&str>, a: &str, b: Option<&str>) -> String {
    let prefix = sheet.map_or(String::new(), |s| format!("${}", sheet_token(s)));
    match b {
        Some(b) => format!("[{prefix}.{a}:.{b}]"),
        None => format!("[{prefix}.{a}]"),
    }
}

/// Translates formulas of one sheet.
pub struct Translator<'a> {
    pub tables: &'a [TableInfo],
    /// 0-based row of the formula's cell, for `[#This Row]`.
    pub row: u32,
}

impl Translator<'_> {
    /// `text` (an Excel formula without the leading `=`) as OpenFormula without `of:=`.
    pub fn translate(&self, text: &str) -> String {
        let chars: Vec<char> = text.chars().collect();
        let mut out = String::with_capacity(text.len() + 16);
        let mut i = 0;
        let mut array_depth = 0usize;
        while i < chars.len() {
            let c = chars[i];
            match c {
                '"' => {
                    out.push(c);
                    i += 1;
                    while i < chars.len() {
                        out.push(chars[i]);
                        if chars[i] == '"' {
                            if chars.get(i + 1) == Some(&'"') {
                                i += 1;
                                out.push('"');
                            } else {
                                break;
                            }
                        }
                        i += 1;
                    }
                    i += 1;
                }
                '\'' => match self.quoted_sheet_reference(&chars, i) {
                    Some((text, next)) => {
                        out.push_str(&text);
                        i = next;
                    }
                    None => {
                        out.push(c);
                        i += 1;
                    }
                },
                '#' => {
                    while i < chars.len() && (chars[i] == '#' || chars[i].is_ascii_alphanumeric() || matches!(chars[i], '/' | '!' | '?')) {
                        out.push(chars[i]);
                        i += 1;
                    }
                }
                '{' => {
                    array_depth += 1;
                    out.push(c);
                    i += 1;
                }
                '}' => {
                    array_depth = array_depth.saturating_sub(1);
                    out.push(c);
                    i += 1;
                }
                ',' => {
                    out.push(';');
                    i += 1;
                }
                ';' if array_depth > 0 => {
                    out.push('|');
                    i += 1;
                }
                c if c.is_ascii_digit() || (c == '.' && chars.get(i + 1).is_some_and(char::is_ascii_digit)) => {
                    if let Some((text, next)) = self.reference_at(&chars, i, None) {
                        out.push_str(&text);
                        i = next;
                        continue;
                    }
                    let start = i;
                    while i < chars.len() && (chars[i].is_ascii_digit() || chars[i] == '.') {
                        i += 1;
                    }
                    if matches!(chars.get(i), Some('e' | 'E'))
                        && (chars.get(i + 1).is_some_and(char::is_ascii_digit)
                            || (matches!(chars.get(i + 1), Some('+' | '-')) && chars.get(i + 2).is_some_and(char::is_ascii_digit)))
                    {
                        i += 2;
                        while i < chars.len() && chars[i].is_ascii_digit() {
                            i += 1;
                        }
                    }
                    out.extend(&chars[start..i]);
                }
                '$' => match self.reference_at(&chars, i, None) {
                    Some((text, next)) => {
                        out.push_str(&text);
                        i = next;
                    }
                    None => {
                        out.push(c);
                        i += 1;
                    }
                },
                c if c.is_alphabetic() || c == '_' || c == '\\' => i = self.word(&chars, i, &mut out),
                c => {
                    out.push(c);
                    i += 1;
                }
            }
        }
        out
    }

    /// A word at `i`: a sheet prefix, function, boolean, structured reference, name or reference.
    fn word(&self, chars: &[char], i: usize, out: &mut String) -> usize {
        let mut end = i;
        while end < chars.len() && is_word_char(chars[end]) {
            end += 1;
        }
        let word: String = chars[i..end].iter().collect();
        match chars.get(end) {
            Some('!') => {
                if let Some((text, next)) = self.reference_at(chars, end + 1, Some(&word)) {
                    out.push_str(&text);
                    return next;
                }
            }
            Some('(') => {
                let bare = word.strip_prefix("_xlfn.").or_else(|| word.strip_prefix("_xlws.")).unwrap_or(&word);
                if MICROSOFT.contains(&bare.to_ascii_uppercase().as_str()) {
                    out.push_str("COM.MICROSOFT.");
                }
                out.push_str(bare);
                return end;
            }
            Some('[') => {
                if let Some((text, next)) = self.structured(chars, i, &word, end) {
                    out.push_str(&text);
                    return next;
                }
            }
            _ => {}
        }
        if matches!(word.to_ascii_uppercase().as_str(), "TRUE" | "FALSE") {
            out.push_str(&word.to_ascii_uppercase());
            out.push_str("()");
            return end;
        }
        if let Some((text, next)) = self.reference_at(chars, i, None) {
            out.push_str(&text);
            return next;
        }
        out.push_str(&word);
        end
    }

    fn quoted_sheet_reference(&self, chars: &[char], start: usize) -> Option<(String, usize)> {
        let mut name = String::new();
        let mut i = start + 1;
        loop {
            match chars.get(i)? {
                '\'' if chars.get(i + 1) == Some(&'\'') => {
                    name.push('\'');
                    i += 2;
                }
                '\'' => break,
                c => {
                    name.push(*c);
                    i += 1;
                }
            }
        }
        if chars.get(i + 1) != Some(&'!') {
            return None;
        }
        self.reference_at(chars, i + 2, Some(&name))
    }

    /// A cell, range, column range or row range at `i`, optionally on `sheet`.
    fn reference_at(&self, chars: &[char], i: usize, sheet: Option<&str>) -> Option<(String, usize)> {
        let (first, mut next) = parse_part(chars, i, true)?;
        if chars.get(next).is_some_and(|c| is_word_char(*c) || *c == '(') {
            return None;
        }
        if chars.get(next) == Some(&':')
            && let Some((second, after)) = parse_part(chars, next + 1, true)
            && !chars.get(after).is_some_and(|c| is_word_char(*c) || *c == '(')
            && (first.row.is_some() == second.row.is_some() && first.col.is_some() == second.col.is_some())
        {
            next = after;
            return Some((reference(sheet, &first.text(), Some(&second.text())), next));
        }
        (first.col.is_some() && first.row.is_some()).then(|| (reference(sheet, &first.text(), None), next))
    }

    /// `Table1[Col]`, `Table1[[#This Row],[Col]]`, `Table1[#All]` as the range they name.
    fn structured(&self, chars: &[char], _start: usize, word: &str, open: usize) -> Option<(String, usize)> {
        let table = self.tables.iter().find(|t| t.name.eq_ignore_ascii_case(word))?;
        let mut depth = 0;
        let mut end = open;
        while end < chars.len() {
            match chars[end] {
                '[' => depth += 1,
                ']' => {
                    depth -= 1;
                    if depth == 0 {
                        break;
                    }
                }
                _ => {}
            }
            end += 1;
        }
        if depth != 0 {
            return None;
        }
        let inner: String = chars[open + 1..end].iter().collect();
        let mut specifiers = Vec::new();
        let mut columns: Vec<String> = Vec::new();
        for part in inner.split(',') {
            let part = part.trim();
            let part = part.strip_prefix('[').and_then(|p| p.strip_suffix(']')).unwrap_or(part);
            if part.is_empty() {
                continue;
            }
            if part.starts_with('#') {
                specifiers.push(part.to_ascii_lowercase());
            } else {
                columns.extend(part.split("]:[").map(str::to_string));
            }
        }
        let (c0, c1) = match columns.as_slice() {
            [] => (0, table.columns.len().checked_sub(1)?),
            [one] => {
                let i = table.columns.iter().position(|c| c.eq_ignore_ascii_case(one))?;
                (i, i)
            }
            [a, b] => (
                table.columns.iter().position(|c| c.eq_ignore_ascii_case(a))?,
                table.columns.iter().position(|c| c.eq_ignore_ascii_case(b))?,
            ),
            _ => return None,
        };
        let body_top = table.top + u32::from(table.header);
        let body_bottom = table.bottom.checked_sub(u32::from(table.totals))?;
        let (top, bottom) = match specifiers.first().map(String::as_str) {
            None | Some("#data") => (body_top, body_bottom),
            Some("#all") => (table.top, table.bottom),
            Some("#headers") if table.header => (table.top, table.top),
            Some("#totals") if table.totals => (table.bottom, table.bottom),
            Some("#this row") => (self.row, self.row),
            _ => return None,
        };
        let cell = |row: u32, col: usize| format!("{}{}", column_letters(table.left + col as u32 + 1), row + 1);
        let (a, b) = (cell(top, c0.min(c1)), cell(bottom, c0.max(c1)));
        let range = if a == b { reference(Some(&table.sheet), &a, None) } else { reference(Some(&table.sheet), &a, Some(&b)) };
        Some((range, end + 1))
    }
}

/// The range an Excel reference formula (`Sheet1!$A$1:$B$2`) names, as the `[sheet, from, to]`
/// parts of an ODF cell range address, or `None` when `formula` is anything else.
pub fn plain_range(formula: &str) -> Option<(String, String, Option<String>)> {
    let chars: Vec<char> = formula.trim().chars().collect();
    let (sheet, start) = if chars.first() == Some(&'\'') {
        let mut name = String::new();
        let mut i = 1;
        loop {
            match chars.get(i)? {
                '\'' if chars.get(i + 1) == Some(&'\'') => {
                    name.push('\'');
                    i += 2;
                }
                '\'' => break,
                c => {
                    name.push(*c);
                    i += 1;
                }
            }
        }
        if chars.get(i + 1) != Some(&'!') {
            return None;
        }
        (name, i + 2)
    } else {
        let bang = chars.iter().position(|c| *c == '!')?;
        (chars[..bang].iter().collect::<String>(), bang + 1)
    };
    let (first, next) = parse_part(&chars, start, false)?;
    if next == chars.len() {
        return Some((sheet, first.text(), None));
    }
    if chars.get(next) != Some(&':') {
        return None;
    }
    let (second, after) = parse_part(&chars, next + 1, false)?;
    (after == chars.len()).then(|| (sheet, first.text(), Some(second.text())))
}

/// An ODF cell range address (`$Sheet1.$A$1:$B$2`) for the parts of [`plain_range`].
pub fn range_address(sheet: &str, from: &str, to: Option<&str>) -> String {
    let s = sheet_token(sheet);
    match to {
        Some(t) => format!("${s}.{from}:.{t}"),
        None => format!("${s}.{from}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tr(f: &str) -> String {
        Translator { tables: &[], row: 0 }.translate(f)
    }

    #[test]
    fn plain_references_and_separators() {
        assert_eq!(tr("SUM(A1:B2,C3)"), "SUM([.A1:.B2];[.C3])");
        assert_eq!(tr("$A$1+B$2*$C3"), "[.$A$1]+[.B$2]*[.$C3]");
        assert_eq!(tr("IF(A1>0,\"a,b\",\"c\"\"d\")"), "IF([.A1]>0;\"a,b\";\"c\"\"d\")");
    }

    #[test]
    fn other_sheets() {
        assert_eq!(tr("Sheet2!A1+1"), "[$Sheet2.A1]+1");
        assert_eq!(tr("SUM('My Sheet'!A1:B3)"), "SUM([$'My Sheet'.A1:.B3])");
        assert_eq!(tr("'It''s'!$B$2"), "[$'It''s'.$B$2]");
        assert_eq!(tr("Data!A:A"), "[$Data.A:.A]");
        assert_eq!(tr("SUM(1:3)"), "SUM([.1:.3])");
        assert_eq!(tr("'2024'!A1"), "[$'2024'.A1]");
    }

    #[test]
    fn booleans_numbers_and_functions() {
        assert_eq!(tr("IF(TRUE,1.5E+3,FALSE)"), "IF(TRUE();1.5E+3;FALSE())");
        assert_eq!(tr("STDEV.S(A1:A9)"), "COM.MICROSOFT.STDEV.S([.A1:.A9])");
        assert_eq!(tr("_xlfn.CONCAT(A1,B1)"), "COM.MICROSOFT.CONCAT([.A1];[.B1])");
        assert_eq!(tr("VLOOKUP(A1,B1:C9,2,FALSE)"), "VLOOKUP([.A1];[.B1:.C9];2;FALSE())");
        assert_eq!(tr("LOG10(100)+ATAN2(1,1)"), "LOG10(100)+ATAN2(1;1)");
    }

    #[test]
    fn names_and_errors_are_kept() {
        assert_eq!(tr("TaxRate*A1"), "TaxRate*[.A1]");
        assert_eq!(tr("IFERROR(A1,#N/A)"), "IFERROR([.A1];#N/A)");
        assert_eq!(tr("A1#"), "[.A1]#");
        assert_eq!(tr("LOG10"), "[.LOG10]");
    }

    #[test]
    fn arrays_use_pipes_between_rows() {
        assert_eq!(tr("SUM({1,2;3,4})"), "SUM({1;2|3;4})");
    }

    #[test]
    fn plain_ranges() {
        assert_eq!(plain_range("Sheet1!$A$1:$A$10"), Some(("Sheet1".into(), "$A$1".into(), Some("$A$10".into()))));
        assert_eq!(plain_range("'My Sheet'!$B$2"), Some(("My Sheet".into(), "$B$2".into(), None)));
        assert_eq!(plain_range("0.07"), None);
        assert_eq!(plain_range("Sheet1!A1+1"), None);
        assert_eq!(range_address("My Sheet", "$A$1", Some("$A$3")), "$'My Sheet'.$A$1:.$A$3");
    }

    #[test]
    fn structured_references() {
        let t = TableInfo { name: "Sales".into(), sheet: "Data".into(), columns: vec!["Item".into(), "Qty".into()], top: 0, left: 0, bottom: 5, header: true, totals: false };
        let tables = [t];
        let x = Translator { tables: &tables, row: 3 };
        assert_eq!(x.translate("SUM(Sales[Qty])"), "SUM([$Data.B2:.B6])");
        assert_eq!(x.translate("Sales[[#This Row],[Qty]]*2"), "[$Data.B4]*2");
        assert_eq!(x.translate("Sales[#All]"), "[$Data.A1:.B6]");
        assert_eq!(x.translate("Sales[[#Headers],[Item]]"), "[$Data.A1]");
    }
}
