//! Books that are not EPUB but read as one: MOBI and AZW3 (through boko) and
//! FB2 are converted in memory and then opened like any EPUB. Files the
//! module will not read (KFX, Topaz, DRM) are refused here with the reason.

mod kindle;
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

/// `bytes` as an EPUB: Kindle books are converted, KFX, Topaz and DRM files refused, anything
/// else (an EPUB) passes through unchanged.
pub fn to_epub(bytes: Vec<u8>) -> Result<Converted, String> {
    if let Some(sniffed) = container::sniff(&bytes) {
        if let Some(refusal) = container::refusal(&sniffed) {
            return Err(refusal);
        }
        return match sniffed.format {
            Format::PrintReplica => Err(
                "this is a Kindle Print Replica (AZW4), a PDF in a Kindle container; open it as .azw4".to_string(),
            ),
            format => Ok(Converted {
                epub: kindle::to_epub(&bytes, &sniffed)?,
                origin: if format == Format::Azw3 { Origin::Azw3 } else { Origin::Mobi },
            }),
        };
    }
    if bytes.starts_with(b"PK") {
        if let Ok(store) = Store::new(bytes.clone().into())
            && let Some(refusal) = zip_refusal(&store)
        {
            return Err(refusal);
        }
    }
    Ok(Converted { epub: bytes, origin: Origin::Epub })
}
