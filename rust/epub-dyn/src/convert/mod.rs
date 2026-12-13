//! Books that are not EPUB but read as one: MOBI and AZW3 (through boko) and
//! FB2 are converted in memory and then opened like any EPUB. Files the
//! module will not read (KFX, Topaz, DRM) are refused here with the reason.

mod fb2;
mod kindle;
mod pack;
mod toc;
mod xhtml;

use crate::store::Store;
use office_common::kindle::{self as container, Format};

/// What a book was before it became the EPUB the module holds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Origin {
    Epub,
    Mobi,
    Azw3,
    Fb2,
}

impl Origin {
    /// The name Lisp sees: "epub", "mobi", "azw3" or "fb2".
    pub fn name(self) -> &'static str {
        match self {
            Origin::Epub => "epub",
            Origin::Mobi => "mobi",
            Origin::Azw3 => "azw3",
            Origin::Fb2 => "fb2",
        }
    }

    /// Whether the book can be written back to the file it came from.
    pub fn writable(self) -> bool {
        self == Origin::Epub
    }
}

const KFX_MESSAGE: &str = "KFX is not supported; convert it to EPUB or AZW3 first";

/// A book in EPUB form and where it came from.
pub struct Converted {
    pub epub: Vec<u8>,
    pub origin: Origin,
}

fn zip_refusal(store: &Store) -> Option<String> {
    if store.contains("resources/book.kdf") {
        return Some(KFX_MESSAGE.to_string());
    }
    let kfx = store.names().find(|n| n.to_ascii_lowercase().ends_with(".kfx"))?;
    let drm = store.read(kfx).ok().is_some_and(|b| container::sniff(&b).is_some_and(|s| s.drm.is_some()));
    Some(if drm { container::drm_message("Amazon DRMION") } else { KFX_MESSAGE.to_string() })
}

const PRINT_REPLICA_MESSAGE: &str =
    "this is a Kindle Print Replica (AZW4), a PDF in a Kindle container; open it as .azw4";

/// Why `bytes` is refused by name (KFX, Topaz, a Kindle DRM scheme, a print replica), or `None`.
pub fn refusal(bytes: &[u8]) -> Option<String> {
    if let Some(sniffed) = container::sniff(bytes) {
        return container::refusal(&sniffed).or_else(|| (sniffed.format == Format::PrintReplica).then(|| PRINT_REPLICA_MESSAGE.to_string()));
    }
    if bytes.starts_with(b"PK") {
        return Store::new(bytes.to_vec().into()).ok().and_then(|store| zip_refusal(&store));
    }
    None
}

/// The FB2 inside a zip: its only entry named `*.fb2`.
fn zipped_fb2(store: &Store) -> Option<Vec<u8>> {
    let names: Vec<&str> = store.names().filter(|n| n.to_ascii_lowercase().ends_with(".fb2")).collect();
    match names.as_slice() {
        [only] if !store.contains("META-INF/container.xml") => store.read(only).ok(),
        _ => None,
    }
}

fn is_fb2_text(bytes: &[u8]) -> bool {
    let head = String::from_utf8_lossy(&bytes[..bytes.len().min(2048)]).to_ascii_lowercase();
    head.contains("<fictionbook")
}

/// `bytes` as an EPUB: Kindle books are converted, refused files give their reason, anything
/// else (an EPUB) passes through unchanged.
pub fn to_epub(bytes: Vec<u8>) -> Result<Converted, String> {
    if let Some(refusal) = refusal(&bytes) {
        return Err(refusal);
    }
    match container::sniff(&bytes) {
        Some(sniffed) => Ok(Converted {
            epub: kindle::to_epub(&bytes, &sniffed)?,
            origin: if sniffed.format == Format::Azw3 { Origin::Azw3 } else { Origin::Mobi },
        }),
        None => {
            let fb2 = if bytes.starts_with(b"PK") {
                Store::new(bytes.clone().into()).ok().and_then(|store| zipped_fb2(&store))
            } else {
                is_fb2_text(&bytes).then(|| bytes.clone())
            };
            match fb2 {
                Some(fb2) => Ok(Converted { epub: fb2::to_epub(&fb2)?, origin: Origin::Fb2 }),
                None => Ok(Converted { epub: bytes, origin: Origin::Epub }),
            }
        }
    }
}
