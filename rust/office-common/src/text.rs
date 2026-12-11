//! UTF-8 byte offsets <-> character (Unicode scalar) offsets.
//!
//! Emacs buffer positions count characters; engines usually count UTF-8
//! bytes or Unicode scalars. Offsets past the end clamp to the end, and a
//! byte offset inside a multi-byte character maps to that character.

/// Character index of the character containing byte `byte` of `s`.
pub fn byte_to_char(s: &str, byte: usize) -> usize {
    let mut boundary = byte.min(s.len());
    while !s.is_char_boundary(boundary) {
        boundary -= 1;
    }
    s[..boundary].chars().count()
}

/// Byte index where character `ch` of `s` starts.
pub fn char_to_byte(s: &str, ch: usize) -> usize {
    s.char_indices().nth(ch).map_or(s.len(), |(i, _)| i)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ascii_offsets_are_identical() {
        assert_eq!(byte_to_char("abc", 2), 2);
        assert_eq!(char_to_byte("abc", 2), 2);
    }

    #[test]
    fn korean_characters_are_three_bytes() {
        let s = "a한글b";
        assert_eq!(char_to_byte(s, 0), 0);
        assert_eq!(char_to_byte(s, 1), 1);
        assert_eq!(char_to_byte(s, 2), 4);
        assert_eq!(char_to_byte(s, 3), 7);
        assert_eq!(byte_to_char(s, 4), 2);
        assert_eq!(byte_to_char(s, 7), 3);
    }

    #[test]
    fn byte_inside_a_character_maps_to_that_character() {
        assert_eq!(byte_to_char("한글", 4), 1);
        assert_eq!(byte_to_char("한글", 1), 0);
    }

    #[test]
    fn offsets_past_the_end_clamp() {
        assert_eq!(byte_to_char("한글", 99), 2);
        assert_eq!(char_to_byte("한글", 9), 6);
        assert_eq!(byte_to_char("", 0), 0);
        assert_eq!(char_to_byte("", 0), 0);
    }

    #[test]
    fn round_trip_for_every_character_boundary() {
        let s = "표 1: 대한민국 Emacs";
        for (ch, (byte, _)) in s.char_indices().enumerate() {
            assert_eq!(char_to_byte(s, ch), byte);
            assert_eq!(byte_to_char(s, byte), ch);
        }
    }
}
