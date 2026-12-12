//! Number and length formatting for ODF attribute values.

/// `v` as the shortest decimal that parses back to the same `f64`, never in exponent form.
pub fn number(v: f64) -> String {
    format!("{v}")
}

fn trimmed(v: f64, decimals: usize) -> String {
    let s = format!("{v:.decimals$}");
    let s = s.trim_end_matches('0').trim_end_matches('.');
    if s.is_empty() || s == "-" || s == "-0" { "0".to_string() } else { s.to_string() }
}

/// A length in points (`12.5pt`).
pub fn pt(v: f64) -> String {
    format!("{}pt", trimmed(v, 3))
}

/// A length in centimetres from points.
pub fn cm_from_pt(v: f64) -> String {
    format!("{}cm", trimmed(v * 2.54 / 72.0, 4))
}

/// A length in centimetres from CSS pixels (96 per inch).
pub fn cm_from_px(v: f64) -> String {
    format!("{}cm", trimmed(v * 2.54 / 96.0, 4))
}

/// A length in centimetres from English Metric Units (914 400 per inch).
pub fn cm_from_emu(v: f64) -> String {
    format!("{}cm", trimmed(v / 360_000.0, 4))
}

/// `#rrggbb` from channels.
pub fn hex_color(rgb: [u8; 3]) -> String {
    format!("#{:02x}{:02x}{:02x}", rgb[0], rgb[1], rgb[2])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lengths_are_trimmed() {
        assert_eq!(pt(12.0), "12pt");
        assert_eq!(pt(10.5), "10.5pt");
        assert_eq!(pt(-0.0), "0pt");
        assert_eq!(cm_from_pt(72.0), "2.54cm");
        assert_eq!(cm_from_px(96.0), "2.54cm");
        assert_eq!(cm_from_emu(360_000.0), "1cm");
    }

    #[test]
    fn numbers_round_trip() {
        for v in [0.1, 1e21, 1e-7, 123456789.123456789, -5.0] {
            assert_eq!(number(v).parse::<f64>().unwrap(), v);
            assert!(!number(v).contains('e'));
        }
    }

    #[test]
    fn colours_are_lower_hex() {
        assert_eq!(hex_color([255, 0, 171]), "#ff00ab");
    }
}
