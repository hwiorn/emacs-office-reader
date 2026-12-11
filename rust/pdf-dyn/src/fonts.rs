//! The installed faces used to write new text into PDFs in any script.
//!
//! pdfcraft's fallback faces cover Latin, Greek and Cyrillic (Inter) and, only in builds with
//! craft-fonts, Japanese and Hebrew. Text in other scripts (Korean, Chinese, Japanese, Arabic,
//! Hebrew, Thai, Devanagari, ...) is written with one of the user's installed faces instead: the
//! one the user set for the script and style ([`set`]), else the first installed face in the
//! script's order of preference ([`Script::candidates`]) that has every character of the text,
//! else any installed face that has them all ([`for_text`]). The Korean face is also registered
//! with the renderer as the stand-in for Korean fonts a document does not embed.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

use pdfcraft_fonts::fallback::{set_installed_face, InstalledFace, InstalledScript};
use skrifa::raw::FileRef;
use skrifa::string::StringId;
use skrifa::{FontRef, MetadataProvider};
use unicode_normalization::UnicodeNormalization;

/// The script new text is written in, which decides the installed faces tried first.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Script {
    Korean,
    Japanese,
    ChineseSimplified,
    ChineseTraditional,
    Arabic,
    Hebrew,
    Thai,
    Devanagari,
    /// Any other script: no preferred faces, only the search for one that covers the text.
    Other,
}

/// Every script, in the order [`Script::parse`] lists them in errors.
pub const SCRIPTS: [Script; 9] = [
    Script::Korean,
    Script::Japanese,
    Script::ChineseSimplified,
    Script::ChineseTraditional,
    Script::Arabic,
    Script::Hebrew,
    Script::Thai,
    Script::Devanagari,
    Script::Other,
];

impl Script {
    /// The script's name as Lisp spells it.
    pub fn name(self) -> &'static str {
        match self {
            Self::Korean => "korean",
            Self::Japanese => "japanese",
            Self::ChineseSimplified => "chinese-simplified",
            Self::ChineseTraditional => "chinese-traditional",
            Self::Arabic => "arabic",
            Self::Hebrew => "hebrew",
            Self::Thai => "thai",
            Self::Devanagari => "devanagari",
            Self::Other => "other",
        }
    }

    pub fn parse(name: &str) -> Result<Self, String> {
        SCRIPTS.into_iter().find(|s| s.name() == name).ok_or_else(|| {
            let names: Vec<_> = SCRIPTS.iter().map(|s| s.name()).collect();
            format!("unknown script {name:?} ({})", names.join(", "))
        })
    }

    /// A character every face for the script has, used to pick the script's face in a collection.
    fn probe(self) -> Option<char> {
        match self {
            Self::Korean => Some('\u{D55C}'),             // 한
            Self::Japanese => Some('\u{3042}'),           // あ
            Self::ChineseSimplified => Some('\u{4EEC}'),  // 们
            Self::ChineseTraditional => Some('\u{5011}'), // 們
            Self::Arabic => Some('\u{0627}'),
            Self::Hebrew => Some('\u{05D0}'),
            Self::Thai => Some('\u{0E01}'),
            Self::Devanagari => Some('\u{0915}'),
            Self::Other => None,
        }
    }

    /// Family-name marks of a face made for the script, as in "Noto Sans KR", "Heiti TC",
    /// "Hiragino Sans GB" or "Hiragino Mincho ProN".
    fn family_marks(self) -> &'static [&'static str] {
        match self {
            Self::Korean => &[" kr", "korean", " k "],
            Self::Japanese => &[" jp", "japanese", "pron", "hiragino sans w", "hiragino mincho"],
            Self::ChineseSimplified => &[" sc", " gb", "simplified"],
            Self::ChineseTraditional => &[" tc", " hk", "traditional"],
            _ => &[],
        }
    }

    /// File-name prefixes (lower case) of the installed faces, in order of preference: Noto
    /// first (Linux and user installs), then the faces macOS ships.
    fn candidates(self, style: Style) -> Vec<&'static str> {
        let (sans, serif): (&[&str], &[&str]) = match self {
            Self::Korean => (
                &[
                    "notosanskr-regular",
                    "notosanskr",
                    "notosanscjkkr-regular",
                    "notosanscjk-regular",
                    "nanumgothic-regular",
                    "nanumgothic.",
                    "applesdgothicneo",
                ],
                &[
                    "notoserifkr-regular",
                    "notoserifkr",
                    "notoserifcjkkr-regular",
                    "notoserifcjk-regular",
                    "nanummyeongjo-regular",
                    "nanummyeongjo.",
                    "applemyungjo",
                ],
            ),
            Self::Japanese => (
                &[
                    "notosansjp-regular",
                    "notosansjp",
                    "notosanscjkjp-regular",
                    "notosanscjk-regular",
                    "ヒラギノ角ゴシック w3",
                    "hiraginosans-w3",
                    "yugothic",
                    "ipaexg",
                    "ipagp",
                    "ipag",
                    "takaopgothic",
                    "vl-gothic",
                ],
                &[
                    "notoserifjp-regular",
                    "notoserifjp",
                    "notoserifcjkjp-regular",
                    "notoserifcjk-regular",
                    "ヒラギノ明朝",
                    "yumincho",
                    "ipaexm",
                    "ipamp",
                    "ipam",
                    "takaopmincho",
                ],
            ),
            Self::ChineseSimplified => (
                &[
                    "notosanssc-regular",
                    "notosanssc",
                    "notosanscjksc-regular",
                    "notosanscjk-regular",
                    "hiragino sans gb",
                    "pingfang",
                    "stheiti light",
                    "wqy-microhei",
                    "wqy-zenhei",
                    "droidsansfallback",
                ],
                &[
                    "notoserifsc-regular",
                    "notoserifsc",
                    "notoserifcjksc-regular",
                    "notoserifcjk-regular",
                    "songti",
                    "stsong",
                ],
            ),
            Self::ChineseTraditional => (
                &[
                    "notosanstc-regular",
                    "notosanstc",
                    "notosanscjktc-regular",
                    "notosanscjk-regular",
                    "pingfang",
                    "stheiti light",
                    "hiragino sans gb",
                    "arial unicode",
                    "wqy-zenhei",
                    "droidsansfallback",
                ],
                &[
                    "notoseriftc-regular",
                    "notoseriftc",
                    "notoserifcjktc-regular",
                    "notoserifcjk-regular",
                    "songti",
                ],
            ),
            Self::Arabic => (
                &[
                    "notosansarabic-regular",
                    "notosansarabic",
                    "notonaskharabic-regular",
                    "geezapro",
                    "arial unicode",
                ],
                &["notonaskharabic-regular", "notonaskharabic", "decotypenaskh"],
            ),
            Self::Hebrew => (
                &[
                    "notosanshebrew-regular",
                    "notosanshebrew",
                    "sfhebrew.",
                    "arialhb",
                    "arial unicode",
                ],
                &["notoserifhebrew-regular", "notoserifhebrew"],
            ),
            Self::Thai => (
                &[
                    "notosansthai-regular",
                    "notosansthai",
                    "silom",
                    "sathu",
                    "krungthep",
                    "arial unicode",
                ],
                &["notoserifthai-regular", "notoserifthai", "sathu", "silom"],
            ),
            Self::Devanagari => (
                &[
                    "notosansdevanagari-regular",
                    "notosansdevanagari",
                    "kohinoor.",
                    "itfdevanagari",
                    "devanagari sangam",
                    "devanagarimt",
                ],
                &["notoserifdevanagari-regular", "notoserifdevanagari"],
            ),
            Self::Other => (&[], &[]),
        };
        // A serif request falls back to the sans faces: a face that has the text beats none.
        match style {
            Style::Sans => sans.to_vec(),
            Style::Serif => serif.iter().chain(sans).copied().collect(),
        }
    }

    /// The script of `ch` when it settles one (Han alone does not), `None` otherwise.
    fn of_char(ch: char) -> Option<Self> {
        Some(match u32::from(ch) {
            0xAC00..=0xD7A3 | 0x1100..=0x11FF | 0x3130..=0x318F | 0xA960..=0xA97F => Self::Korean,
            0x3040..=0x30FF | 0x31F0..=0x31FF | 0xFF66..=0xFF9F => Self::Japanese,
            0x0600..=0x06FF | 0x0750..=0x077F | 0x08A0..=0x08FF | 0xFB50..=0xFDFF | 0xFE70..=0xFEFF => {
                Self::Arabic
            }
            0x0590..=0x05FF | 0xFB1D..=0xFB4F => Self::Hebrew,
            0x0E00..=0x0E7F => Self::Thai,
            0x0900..=0x097F | 0xA8E0..=0xA8FF => Self::Devanagari,
            _ => return None,
        })
    }

    /// The script of a Han-only text, from the family of the font it replaces.
    fn of_han_font(base_font: &str) -> Self {
        let name = base_font.rsplit('+').next().unwrap_or(base_font).to_ascii_lowercase();
        let has = |marks: &[&str]| marks.iter().any(|m| name.contains(m));
        if has(&["kr", "korea", "batang", "gulim", "dotum", "malgun", "nanum", "myeongjo", "myungjo", "gothicneo"]) {
            Self::Korean
        } else if has(&["jp", "japan", "mincho", "hiragino", "yugothic", "meiryo", "msgothic", "ipa", "kozuka", "kozmin", "kozgo", "osaka"]) {
            Self::Japanese
        } else if has(&["tc", "hk", "ming", "jhenghei", "big5", "kai"]) && !has(&["sc", "gb"]) {
            Self::ChineseTraditional
        } else {
            Self::ChineseSimplified
        }
    }
}

/// The style of face: sans (gothic, hei) or serif (myeongjo, mincho, song, ming, naskh).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Style {
    Sans,
    Serif,
}

impl Style {
    pub fn parse(name: &str) -> Result<Self, String> {
        match name {
            "sans" | "gothic" | "dotum" => Ok(Self::Sans),
            "serif" | "myeongjo" | "myungjo" | "batang" | "mincho" | "song" | "ming" => Ok(Self::Serif),
            other => Err(format!("unknown font style {other:?} (sans, serif)")),
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Sans => "sans",
            Self::Serif => "serif",
        }
    }

    /// The style a PDF font name asks for: serif names (Myeongjo, Batang, Mincho, Song, Ming,
    /// Serif, Times, Naskh, ...) are serif, everything else is sans.
    pub fn of_font(base_font: &str) -> Self {
        let name = base_font.to_lowercase();
        let serif = [
            "myeongjo", "myungjo", "batang", "serif", "ming", "gungsuh", "mincho", "song", "times",
            "naskh", "georgia", "hiramin", "garamond", "명조", "바탕", "明朝", "宋",
        ];
        if serif.iter().any(|s| name.contains(s)) {
            Self::Serif
        } else {
            Self::Sans
        }
    }
}

/// One face of an installed font file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InstalledFont {
    pub path: PathBuf,
    /// Face index in a collection (0 for a standalone font).
    pub face: u32,
    /// The face's full name.
    pub name: String,
}

/// The faces in use per script and style: set by the user, else found among the installed fonts
/// (`None` once searched and nothing was found).
#[derive(Default)]
struct Chosen {
    set: HashMap<(Script, Style), InstalledFont>,
    found: HashMap<(Script, Style), Option<InstalledFont>>,
    renderer_registered: bool,
}

static CHOSEN: Mutex<Option<Chosen>> = Mutex::new(None);

fn with_chosen<T>(f: impl FnOnce(&mut Chosen) -> T) -> T {
    let mut guard = CHOSEN.lock().unwrap_or_else(PoisonError::into_inner);
    f(guard.get_or_insert_with(Chosen::default))
}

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
    out.sort();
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

/// Whether pdfcraft can shape text of `script` with `font`: scripts whose letters join or stack
/// marks need OpenType layout, and a face with only Apple's AAT tables (`morx` without `GSUB` or
/// `GPOS`, like Thonburi) draws their marks as dotted circles.
fn shapes(font: &FontRef, script: Script) -> bool {
    use skrifa::raw::types::Tag;
    let complex = matches!(script, Script::Arabic | Script::Hebrew | Script::Thai | Script::Devanagari);
    let has = |tag: &[u8; 4]| font.table_data(Tag::new(tag)).is_some();
    !complex || has(b"GSUB") || has(b"GPOS") || !has(b"morx")
}

fn has_glyph(font: &FontRef, ch: char) -> bool {
    font.charmap().map(ch).is_some_and(|g| g.to_u32() != 0)
}

/// The best face in `bytes` for `script` that has every one of `chars`: a Regular face whose
/// family is marked for the script ranks first. `None` when no face has them all.
pub fn best_face(bytes: &[u8], script: Script, chars: &[char]) -> Option<(u32, String)> {
    let count = match FileRef::new(bytes).ok()? {
        FileRef::Font(_) => 1,
        FileRef::Collection(c) => c.len(),
    };
    let mut best: Option<(i32, u32, String)> = None;
    for index in 0..count.min(64) {
        let Ok(font) = FontRef::from_index(bytes, index) else {
            continue;
        };
        if !script.probe().into_iter().chain(chars.iter().copied()).all(|c| has_glyph(&font, c))
            || !shapes(&font, script)
        {
            continue;
        }
        let family = name_of(&font, StringId::FAMILY_NAME);
        let sub = name_of(&font, StringId::SUBFAMILY_NAME);
        let typographic = name_of(&font, StringId::TYPOGRAPHIC_SUBFAMILY_NAME);
        let lower = format!("{} ", family.to_lowercase());
        let mut score = 0;
        if sub == "Regular" && (typographic.is_empty() || typographic == "Regular") {
            score += 4;
        }
        if script.family_marks().iter().any(|m| lower.contains(m)) {
            score += 2;
        }
        if !lower.contains("cjk") {
            score += 1;
        }
        if best.as_ref().is_none_or(|(s, _, _)| score > *s) {
            let full = name_of(&font, StringId::FULL_NAME);
            best = Some((score, index, if full.is_empty() { family } else { full }));
        }
    }
    best.map(|(_, index, name)| (index, name))
}

/// The face `face` of `path` when it can be embedded and has every one of `chars`; its full name.
fn usable(path: &Path, face: u32, chars: &[char]) -> Result<String, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let one = pdfcraft_fonts::embedding::collection_face(&bytes, face)?;
    pdfcraft_fonts::embedding::validate_installed(&one)?;
    let font = FontRef::new(&one).map_err(|e| format!("{}: {e}", path.display()))?;
    if let Some(ch) = chars.iter().find(|c| !has_glyph(&font, **c)) {
        return Err(format!("{} has no glyph for {ch} (U+{:04X})", path.display(), u32::from(*ch)));
    }
    let full = name_of(&font, StringId::FULL_NAME);
    Ok(if full.is_empty() {
        name_of(&font, StringId::FAMILY_NAME)
    } else {
        full
    })
}

/// The first usable face in `files` (taken in order) for `script` that has every one of `chars`.
fn first_usable<'a>(
    files: impl IntoIterator<Item = &'a PathBuf>,
    script: Script,
    chars: &[char],
) -> Option<InstalledFont> {
    files.into_iter().find_map(|path| {
        // Faces over pdfcraft's 32 MiB limit for installed programs are refused anyway.
        if std::fs::metadata(path).ok()?.len() > 32 << 20 {
            return None;
        }
        let bytes = std::fs::read(path).ok()?;
        let (face, _) = best_face(&bytes, script, chars)?;
        let name = usable(path, face, chars).ok()?;
        Some(InstalledFont { path: path.clone(), face, name })
    })
}

/// The first installed face in `script`'s order of preference for `style` that has `chars`.
pub fn find(script: Script, style: Style, chars: &[char], dirs: &[PathBuf]) -> Option<InstalledFont> {
    let files = font_files(dirs);
    let lower: Vec<String> = files
        .iter()
        .map(|p| {
            // macOS stores names decomposed (ヒラギノ as ヒラキ + U+3099 ...): compare composed.
            p.file_name().map(|n| n.to_string_lossy().nfc().collect::<String>().to_lowercase()).unwrap_or_default()
        })
        .collect();
    // Within a prefix, Regular weights first (NotoSansCJKkr-Regular before -Black).
    let preferred = script.candidates(style).into_iter().flat_map(|prefix| {
        let mut matches: Vec<(&PathBuf, &String)> =
            files.iter().zip(&lower).filter(|(_, n)| n.starts_with(prefix)).collect();
        matches.sort_by_key(|(_, n)| !n.contains("regular"));
        matches.into_iter().map(|(p, _)| p)
    });
    first_usable(preferred, script, chars)
}

/// Any installed face that has every one of `chars`, Regular faces of a family marked for
/// `script` first. The last resort for a script without preferred faces.
fn search_all(script: Script, chars: &[char], dirs: &[PathBuf]) -> Option<InstalledFont> {
    first_usable(&font_files(dirs), script, chars)
}

/// The characters of `text` pdfcraft's own faces may lack: everything but white space and ASCII.
pub fn needs_installed(text: &str) -> bool {
    text.chars().any(|c| !c.is_whitespace() && !c.is_ascii())
}

/// The script `text` is written in: the commonest script its letters settle, else (Han only) the
/// one the replaced font's family suggests, else [`Script::Other`].
pub fn script_of_text(text: &str, base_font: &str) -> Script {
    let mut counts: HashMap<Script, usize> = HashMap::new();
    let mut han = false;
    for ch in text.chars() {
        if let Some(s) = Script::of_char(ch) {
            *counts.entry(s).or_default() += 1;
        } else if matches!(u32::from(ch), 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x2FA1F) {
            han = true;
        }
    }
    if let Some((script, _)) = counts.into_iter().max_by_key(|(s, n)| (*n, std::cmp::Reverse(*s as u8))) {
        return script;
    }
    if han {
        Script::of_han_font(base_font)
    } else {
        Script::Other
    }
}

/// The installed face to write `text` with in place of the font `base_font`: the user's face for
/// the text's script and the font's style, else the found one, if it has every character; else the
/// first in the script's preference order that has them; else any installed face that has them.
pub fn for_text(text: &str, base_font: &str) -> Result<InstalledFont, String> {
    let chars: Vec<char> = {
        let mut cs: Vec<char> = text.chars().filter(|c| !c.is_whitespace() && !c.is_control()).collect();
        cs.sort_unstable();
        cs.dedup();
        cs
    };
    let script = script_of_text(text, base_font);
    let style = Style::of_font(base_font);
    let covers = |f: &InstalledFont| usable(&f.path, f.face, &chars).is_ok();
    let known = with_chosen(|c| {
        [style, other(style)]
            .into_iter()
            .flat_map(|s| [c.set.get(&(script, s)).cloned(), c.found.get(&(script, s)).cloned().flatten()])
            .flatten()
            .collect::<Vec<_>>()
    });
    if let Some(f) = known.into_iter().find(|f| covers(f)) {
        return Ok(f);
    }
    let dirs = font_dirs();
    let found = find(script, style, &chars, &dirs).or_else(|| search_all(script, &chars, &dirs));
    with_chosen(|c| {
        c.found.entry((script, style)).or_insert_with(|| found.clone());
    });
    found.ok_or_else(|| {
        let shown: String = chars.iter().filter(|c| !c.is_ascii()).take(8).collect();
        format!(
            "no installed font has every character of the new text ({shown}, {} script); install one \
             (for example Noto Sans for the script) or choose one with office-reader-pdf-script-font",
            script.name()
        )
    })
}

fn other(style: Style) -> Style {
    match style {
        Style::Sans => Style::Serif,
        Style::Serif => Style::Sans,
    }
}

/// Use face `face` (`None`: the best one for the script) of `path` for new text of `script` in
/// `style`. Refused when the face cannot be embedded or lacks the script.
pub fn set(script: Script, style: Style, path: &Path, face: Option<u32>) -> Result<InstalledFont, String> {
    let face = match face {
        Some(face) => face,
        None => {
            let bytes = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
            best_face(&bytes, script, &[])
                .ok_or_else(|| format!("{} has no {} face", path.display(), script.name()))?
                .0
        }
    };
    let probe: Vec<char> = script.probe().into_iter().collect();
    let name = usable(path, face, &probe)?;
    let font = InstalledFont { path: path.to_path_buf(), face, name };
    with_chosen(|c| {
        c.set.insert((script, style), font.clone());
    });
    if script == Script::Korean {
        register_renderer()?;
    }
    Ok(font)
}

/// The face in use for `script` and `style` (searching the installed fonts once), else the
/// script's face of the other style.
pub fn current(script: Script, style: Style) -> Option<InstalledFont> {
    let probe: Vec<char> = script.probe().into_iter().collect();
    for s in [style, other(style)] {
        let known = with_chosen(|c| c.set.get(&(script, s)).cloned().or_else(|| c.found.get(&(script, s)).cloned().flatten()));
        if known.is_some() {
            return known;
        }
        let searched = with_chosen(|c| c.found.contains_key(&(script, s)));
        if !searched && script != Script::Other {
            let found = find(script, s, &probe, &font_dirs());
            with_chosen(|c| {
                c.found.insert((script, s), found.clone());
            });
            if found.is_some() {
                return found;
            }
        }
    }
    None
}

/// Register the Korean sans face (else serif) with the renderer, which draws Korean fonts a
/// document does not embed with it.
fn register_renderer() -> Result<(), String> {
    let face = match current(Script::Korean, Style::Sans) {
        Some(font) => {
            let bytes = std::fs::read(&font.path).map_err(|e| format!("{}: {e}", font.path.display()))?;
            Some(InstalledFace::new(InstalledScript::Korean, Arc::new(bytes), font.face)?)
        }
        None => None,
    };
    set_installed_face(InstalledScript::Korean, face);
    Ok(())
}

/// Register the installed Korean face with the renderer the first time a document opens.
pub fn activate_renderer() -> Result<(), String> {
    if with_chosen(|c| std::mem::replace(&mut c.renderer_registered, true)) {
        return Ok(());
    }
    register_renderer()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn styles_follow_the_source_family() {
        for serif in ["NanumMyeongjo", "HCRBatang", "NotoSerifKR-Regular", "HiraMinProN-W3", "STSong", "Times-Roman"] {
            assert_eq!(Style::of_font(serif), Style::Serif, "{serif}");
        }
        for sans in ["MalgunGothic", "Helvetica", "HiraginoSans-W3", "PingFangSC-Regular"] {
            assert_eq!(Style::of_font(sans), Style::Sans, "{sans}");
        }
        assert_eq!(Style::parse("myeongjo"), Ok(Style::Serif));
        assert_eq!(Style::parse("gothic"), Ok(Style::Sans));
        assert!(Style::parse("comic").is_err());
    }

    #[test]
    fn scripts_round_trip_their_names() {
        for script in SCRIPTS {
            assert_eq!(Script::parse(script.name()), Ok(script));
        }
        assert!(Script::parse("klingon").unwrap_err().contains("chinese-traditional"));
    }

    #[test]
    fn the_text_settles_the_script() {
        assert_eq!(script_of_text("부산광역시", "Helvetica"), Script::Korean);
        assert_eq!(script_of_text("大阪府", "HiraginoSans-W3"), Script::Japanese);
        assert_eq!(script_of_text("おおさか", "Helvetica"), Script::Japanese);
        assert_eq!(script_of_text("上海市", "PingFangSC-Regular"), Script::ChineseSimplified);
        assert_eq!(script_of_text("高雄市", "PMingLiU"), Script::ChineseTraditional);
        assert_eq!(script_of_text("高雄市", "AAAAAA+Arial"), Script::ChineseSimplified);
        assert_eq!(script_of_text("الرياض", "Helvetica"), Script::Arabic);
        assert_eq!(script_of_text("חיפה", "Helvetica"), Script::Hebrew);
        assert_eq!(script_of_text("เชียงใหม่", "Helvetica"), Script::Thai);
        assert_eq!(script_of_text("मुंबई", "Helvetica"), Script::Devanagari);
        assert_eq!(script_of_text("東京와 Москва", "Helvetica"), Script::Korean);
        assert_eq!(script_of_text("Ἀθῆναι Huế", "Helvetica"), Script::Other);
    }

    #[test]
    fn only_non_ascii_text_needs_an_installed_face() {
        assert!(!needs_installed("Hello world 123"));
        assert!(needs_installed("Köln"));
        assert!(needs_installed("서울"));
    }

    #[test]
    fn non_fonts_have_no_face() {
        assert_eq!(best_face(b"not a font", Script::Korean, &[]), None);
    }

    #[test]
    fn an_empty_search_finds_nothing() {
        let dir = std::env::temp_dir().join(format!("pdf-dyn-empty-fonts-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        for script in SCRIPTS {
            assert_eq!(find(script, Style::Sans, &[], std::slice::from_ref(&dir)), None);
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// The faces this machine has: every script with preferred faces finds one that has a
    /// typical word of it (skipped where none of the script's fonts is installed).
    #[test]
    fn installed_faces_cover_their_scripts() {
        let dirs = font_dirs();
        let words = [
            (Script::Korean, "부산광역시"),
            (Script::Japanese, "大阪府おおさか"),
            (Script::ChineseSimplified, "上海市们"),
            (Script::ChineseTraditional, "高雄市們"),
            (Script::Arabic, "الرياض"),
            (Script::Hebrew, "חיפה"),
            (Script::Thai, "เชียงใหม่"),
            (Script::Devanagari, "मुंबई"),
        ];
        for (script, word) in words {
            let chars: Vec<char> = word.chars().collect();
            if let Some(font) = find(script, Style::Sans, &chars, &dirs) {
                assert!(usable(&font.path, font.face, &chars).is_ok(), "{script:?}: {font:?}");
                eprintln!("{script:?}: {} ({})", font.name, font.path.display());
            } else {
                eprintln!("{script:?}: no installed face");
            }
        }
    }
}
