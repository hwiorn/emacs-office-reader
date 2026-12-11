//! The Korean faces used to edit and draw Korean text in PDFs.
//!
//! Two styles are kept, gothic (sans) and myeongjo (serif), so an edit can match the family of
//! the text it replaces. Each is either set by the user ([`set`]) or picked from the installed
//! fonts in the order Noto Sans/Serif KR, Nanum, Apple SD Gothic Neo/AppleMyungjo ([`find`]).
//! The gothic face (or, without one, the myeongjo face) is also registered with the renderer as
//! the stand-in for Korean fonts a document does not embed.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

use pdfcraft_fonts::fallback::{set_installed_face, InstalledFace, InstalledScript};
use skrifa::raw::FileRef;
use skrifa::string::StringId;
use skrifa::{FontRef, MetadataProvider};

/// Gothic (sans-serif) or myeongjo (serif).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Style {
    Gothic,
    Myeongjo,
}

impl Style {
    /// Parse `gothic` / `myeongjo` (also `sans`, `serif`, `myungjo`).
    pub fn parse(name: &str) -> Result<Self, String> {
        match name.to_ascii_lowercase().as_str() {
            "gothic" | "sans" | "dotum" => Ok(Self::Gothic),
            "myeongjo" | "myungjo" | "serif" | "batang" => Ok(Self::Myeongjo),
            other => Err(format!(
                "unknown Korean font style {other:?} (gothic, myeongjo)"
            )),
        }
    }

    /// The style a PDF font name asks for: serif names (Myeongjo, Batang, Serif, Ming, Gungsuh)
    /// are myeongjo, everything else gothic.
    pub fn of_font(base_font: &str) -> Self {
        let name = base_font.to_ascii_lowercase();
        let serif = [
            "myeongjo",
            "myungjo",
            "batang",
            "serif",
            "ming",
            "gungsuh",
            "hcrbatang",
            "명조",
            "바탕",
        ];
        if serif.iter().any(|s| name.contains(s)) {
            Self::Myeongjo
        } else {
            Self::Gothic
        }
    }

    /// File-name prefixes (lower case) of the installed faces, in order of preference.
    fn candidates(self) -> &'static [&'static str] {
        match self {
            Self::Gothic => &[
                "notosanskr-regular",
                "notosanskr",
                "notosanscjkkr-regular",
                "notosanscjk-regular",
                "notosanscjk",
                "nanumgothic-regular",
                "nanumgothic.",
                "applesdgothicneo",
            ],
            Self::Myeongjo => &[
                "notoserifkr-regular",
                "notoserifkr",
                "notoserifcjkkr-regular",
                "notoserifcjk-regular",
                "notoserifcjk",
                "nanummyeongjo-regular",
                "nanummyeongjo.",
                "applemyungjo",
            ],
        }
    }
}

/// One face of an installed font file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KoreanFont {
    pub path: PathBuf,
    /// Face index in a collection (0 for a standalone font).
    pub face: u32,
    /// The face's full name.
    pub name: String,
}

/// The faces in use: set by the user, else found once among the installed fonts.
#[derive(Default)]
struct Chosen {
    gothic: Option<KoreanFont>,
    myeongjo: Option<KoreanFont>,
    /// The installed fonts were searched (whatever was found).
    searched: bool,
}

static CHOSEN: Mutex<Chosen> = Mutex::new(Chosen {
    gothic: None,
    myeongjo: None,
    searched: false,
});

/// Directories searched for installed fonts on this platform, as fontconfig and macOS list them.
pub fn font_dirs() -> Vec<PathBuf> {
    let home = std::env::var_os("HOME").map(PathBuf::from);
    let mut dirs = Vec::new();
    if cfg!(target_os = "macos") {
        dirs.extend(home.iter().map(|h| h.join("Library/Fonts")));
        dirs.extend(
            [
                "/Library/Fonts",
                "/System/Library/Fonts",
                "/System/Library/Fonts/Supplemental",
            ]
            .map(PathBuf::from),
        );
    } else {
        if let Some(data) = std::env::var_os("XDG_DATA_HOME") {
            dirs.push(PathBuf::from(data).join("fonts"));
        }
        dirs.extend(
            home.iter()
                .flat_map(|h| [h.join(".local/share/fonts"), h.join(".fonts")]),
        );
        dirs.extend(["/usr/local/share/fonts", "/usr/share/fonts"].map(PathBuf::from));
    }
    dirs
}

/// Font files under `dirs`, at most four levels deep and 20000 entries in all.
fn font_files(dirs: &[PathBuf]) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let mut budget = 20_000usize;
    let mut stack: Vec<(PathBuf, usize)> = dirs.iter().map(|d| (d.clone(), 0)).collect();
    while let Some((dir, depth)) = stack.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            if budget == 0 {
                return out;
            }
            budget -= 1;
            let path = entry.path();
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            if kind.is_dir() && depth < 4 {
                stack.push((path, depth + 1));
            } else if kind.is_file()
                && path.extension().and_then(|e| e.to_str()).is_some_and(|e| {
                    ["ttf", "otf", "ttc", "otc"].contains(&e.to_ascii_lowercase().as_str())
                })
            {
                out.push(path);
            }
        }
    }
    out
}

/// A string of the face's name table, English first.
fn name_of(font: &FontRef, id: StringId) -> String {
    font.localized_strings(id)
        .find(|s| s.language() == Some("en") || s.language() == Some("en-US"))
        .or_else(|| font.localized_strings(id).next())
        .map(|s| s.to_string())
        .unwrap_or_default()
}

/// The best Korean face in `bytes`: one that maps 한 and can be embedded, preferring a Regular
/// face whose family says Korean (`KR`, `Korean`) or is Korean-only. `None` when there is none.
pub fn korean_face(bytes: &[u8]) -> Option<(u32, String)> {
    let count = match FileRef::new(bytes).ok()? {
        FileRef::Font(_) => 1,
        FileRef::Collection(c) => c.len(),
    };
    let mut best: Option<(i32, u32, String)> = None;
    for index in 0..count.min(64) {
        let Ok(font) = FontRef::from_index(bytes, index) else {
            continue;
        };
        if font
            .charmap()
            .map('\u{D55C}')
            .is_none_or(|g| g.to_u32() == 0)
        {
            continue;
        }
        let family = name_of(&font, StringId::FAMILY_NAME);
        let sub = name_of(&font, StringId::SUBFAMILY_NAME);
        let typographic = name_of(&font, StringId::TYPOGRAPHIC_SUBFAMILY_NAME);
        let mut score = 0;
        if sub == "Regular" && (typographic.is_empty() || typographic == "Regular") {
            score += 4;
        }
        if family.contains(" KR") || family.contains("Korean") || family.ends_with("KR") {
            score += 2;
        }
        if !family.contains("CJK") {
            score += 1;
        }
        if best.as_ref().is_none_or(|(s, ..)| score > *s) {
            let full = name_of(&font, StringId::FULL_NAME);
            best = Some((score, index, if full.is_empty() { family } else { full }));
        }
    }
    best.map(|(_, index, name)| (index, name))
}

/// A face of `path` the editor can embed: one face taken out of a collection, then the
/// installed-font program checks.
fn usable(path: &Path, face: u32) -> Result<String, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let one = pdfcraft_fonts::embedding::collection_face(&bytes, face)?;
    pdfcraft_fonts::embedding::validate_installed(&one)?;
    let font = FontRef::new(&one).map_err(|e| e.to_string())?;
    if font
        .charmap()
        .map('\u{D55C}')
        .is_none_or(|g| g.to_u32() == 0)
    {
        return Err(format!("{} has no Hangul", path.display()));
    }
    let full = name_of(&font, StringId::FULL_NAME);
    Ok(if full.is_empty() {
        name_of(&font, StringId::FAMILY_NAME)
    } else {
        full
    })
}

/// The first installed face of `style` under `dirs`, in the order of [`Style::candidates`].
pub fn find(style: Style, dirs: &[PathBuf]) -> Option<KoreanFont> {
    let files = font_files(dirs);
    for prefix in style.candidates() {
        let mut matching: Vec<&PathBuf> = files
            .iter()
            .filter(|p| {
                p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|n| n.to_ascii_lowercase().starts_with(prefix))
            })
            .collect();
        matching.sort();
        for path in matching {
            let Ok(bytes) = std::fs::read(path) else {
                continue;
            };
            let Some((face, _)) = korean_face(&bytes) else {
                continue;
            };
            if let Ok(name) = usable(path, face) {
                return Some(KoreanFont {
                    path: path.clone(),
                    face,
                    name,
                });
            }
        }
    }
    None
}

/// Register the face the renderer draws non-embedded Korean fonts with.
fn register_renderer(chosen: &Chosen) -> Result<(), String> {
    let Some(font) = chosen.gothic.as_ref().or(chosen.myeongjo.as_ref()) else {
        set_installed_face(InstalledScript::Korean, None);
        return Ok(());
    };
    let bytes = std::fs::read(&font.path).map_err(|e| format!("{}: {e}", font.path.display()))?;
    let face = InstalledFace::new(InstalledScript::Korean, Arc::new(bytes), font.face)?;
    set_installed_face(InstalledScript::Korean, Some(face));
    Ok(())
}

/// Use face `face` of `path` for `style`. The face must be embeddable and have Hangul.
pub fn set(style: Style, path: &Path, face: Option<u32>) -> Result<KoreanFont, String> {
    let face = match face {
        Some(face) => face,
        None => {
            let bytes = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
            korean_face(&bytes)
                .ok_or_else(|| format!("{} has no Korean face", path.display()))?
                .0
        }
    };
    let name = usable(path, face)?;
    let font = KoreanFont {
        path: path.to_path_buf(),
        face,
        name,
    };
    let mut chosen = CHOSEN.lock().unwrap_or_else(PoisonError::into_inner);
    ensure_searched(&mut chosen);
    match style {
        Style::Gothic => chosen.gothic = Some(font.clone()),
        Style::Myeongjo => chosen.myeongjo = Some(font.clone()),
    }
    register_renderer(&chosen)?;
    Ok(font)
}

/// Search the installed fonts once for the styles the user has not set.
fn ensure_searched(chosen: &mut Chosen) {
    if chosen.searched {
        return;
    }
    chosen.searched = true;
    let dirs = font_dirs();
    if chosen.gothic.is_none() {
        chosen.gothic = find(Style::Gothic, &dirs);
    }
    if chosen.myeongjo.is_none() {
        chosen.myeongjo = find(Style::Myeongjo, &dirs);
    }
}

/// The face in use for `style`, searching the installed fonts on first use; the other style
/// stands in when only it is available.
pub fn current(style: Style) -> Option<KoreanFont> {
    let mut chosen = CHOSEN.lock().unwrap_or_else(PoisonError::into_inner);
    ensure_searched(&mut chosen);
    match style {
        Style::Gothic => chosen.gothic.clone().or_else(|| chosen.myeongjo.clone()),
        Style::Myeongjo => chosen.myeongjo.clone().or_else(|| chosen.gothic.clone()),
    }
}

/// Register the renderer's Korean stand-in from the faces in use (searching on first use).
pub fn activate_renderer() -> Result<(), String> {
    let mut chosen = CHOSEN.lock().unwrap_or_else(PoisonError::into_inner);
    let first = !chosen.searched;
    ensure_searched(&mut chosen);
    if first {
        register_renderer(&chosen)?;
    }
    Ok(())
}

/// Whether `text` holds Hangul (syllables, jamo or compatibility jamo).
pub fn has_hangul(text: &str) -> bool {
    text.chars().any(|c| matches!(c, '\u{AC00}'..='\u{D7A3}' | '\u{1100}'..='\u{11FF}' | '\u{3130}'..='\u{318F}'))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn styles_follow_the_source_family() {
        assert_eq!(Style::of_font("ABCDEF+NanumMyeongjo"), Style::Myeongjo);
        assert_eq!(Style::of_font("HCRBatang"), Style::Myeongjo);
        assert_eq!(Style::of_font("NotoSerifKR-Regular"), Style::Myeongjo);
        assert_eq!(Style::of_font("JGOTDY+MalgunGothic"), Style::Gothic);
        assert_eq!(Style::of_font("Helvetica"), Style::Gothic);
        assert_eq!(Style::parse("serif").unwrap(), Style::Myeongjo);
        assert!(Style::parse("comic").is_err());
    }

    #[test]
    fn hangul_is_detected() {
        assert!(has_hangul("abc 한"));
        assert!(has_hangul("\u{3131}"));
        assert!(!has_hangul("abc 日本"));
    }

    #[test]
    fn non_fonts_have_no_korean_face() {
        assert_eq!(korean_face(b"not a font"), None);
        assert!(usable(Path::new("/nonexistent/font.ttf"), 0).is_err());
    }

    #[test]
    fn an_empty_search_finds_nothing() {
        let dir = std::env::temp_dir().join(format!("pdf-dyn-empty-fonts-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(find(Style::Gothic, &[dir.clone()]), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
