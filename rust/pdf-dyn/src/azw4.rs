//! Kindle Print Replica (AZW4): a PDF inside a Kindle container. The PDF is extracted and
//! opened like any other; a protected book is refused by name.

use office_common::kindle;
use std::path::Path;

/// The PDF inside the print replica at `path`.
pub fn extract(path: &Path) -> Result<Vec<u8>, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
    kindle::print_replica_pdf(&bytes)
}

/// Write the PDF inside the print replica at `path` to `out`.
pub fn extract_to(path: &Path, out: &Path) -> Result<(), String> {
    let pdf = extract(path)?;
    std::fs::write(out, pdf).map_err(|e| format!("cannot write {}: {e}", out.display()))
}
