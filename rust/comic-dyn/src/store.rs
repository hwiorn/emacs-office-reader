//! Writing a comic archive: CBZ keeps the bytes of untouched entries, CBT and
//! CB7 are rebuilt.  Every save goes to a temporary file that replaces the
//! target atomically.

use crate::container::{Container, Kind};
use std::fs::{self, File};
use std::io::{Seek, Write};
use std::path::Path;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, DateTime, ZipWriter};

/// Where an entry's bytes come from.
#[derive(Clone)]
pub enum Source {
    /// Entry number in the archive the document was opened from.
    Base(usize),
    /// Bytes added or replaced in this session.
    Data(Arc<Vec<u8>>),
}

pub struct OutEntry {
    pub name: String,
    pub source: Source,
    /// Already compressed image data: stored, not recompressed.
    pub image: bool,
}

fn io_err(context: &str) -> impl Fn(std::io::Error) -> String + '_ {
    move |e| format!("{context}: {e}")
}

fn zip_err(context: &str) -> impl Fn(zip::result::ZipError) -> String + '_ {
    move |e| format!("{context}: {e}")
}

fn unix_now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

/// Current UTC time as a zip timestamp (civil-from-days, Howard Hinnant).
fn zip_now() -> DateTime {
    let secs = unix_now() as i64;
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u8;
    let month = if mp < 10 { mp + 3 } else { mp - 9 } as u8;
    let year = (yoe + era * 400 + i64::from(month <= 2)) as u16;
    DateTime::from_date_and_time(year, month, day, (rem / 3600) as u8, (rem % 3600 / 60) as u8, (rem % 60) as u8)
        .unwrap_or_default()
}

fn bytes_of(container: &mut Container, entry: &OutEntry) -> Result<Arc<Vec<u8>>, String> {
    match &entry.source {
        Source::Data(d) => Ok(d.clone()),
        Source::Base(i) => container.read(*i).map(Arc::new).map_err(|e| format!("{}: {e}", entry.name)),
    }
}

fn write_zip<W: Write + Seek>(w: W, container: &mut Container, entries: &[OutEntry]) -> Result<W, String> {
    let mut zw = ZipWriter::new(w);
    let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored).last_modified_time(zip_now());
    let deflated = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated).last_modified_time(zip_now());
    for e in entries {
        if let (Source::Base(i), Container::Zip { archive, .. }) = (&e.source, &mut *container) {
            let file = archive.by_index_raw(*i).map_err(zip_err(&e.name))?;
            if file.name().is_ok_and(|n| n == e.name) {
                zw.raw_copy_file(file).map_err(zip_err(&e.name))?;
            } else {
                zw.raw_copy_file_rename(file, &e.name).map_err(zip_err(&e.name))?;
            }
            continue;
        }
        let data = bytes_of(container, e)?;
        zw.start_file(&e.name, if e.image { stored } else { deflated }).map_err(zip_err(&e.name))?;
        zw.write_all(&data).map_err(io_err(&e.name))?;
    }
    zw.finish().map_err(zip_err("finishing the archive"))
}

fn write_tar<W: Write>(w: W, container: &mut Container, entries: &[OutEntry]) -> Result<W, String> {
    let mut builder = tar::Builder::new(w);
    let mtime = unix_now();
    for e in entries {
        let data = bytes_of(container, e)?;
        let mut header = tar::Header::new_gnu();
        header.set_size(data.len() as u64);
        header.set_mode(0o644);
        header.set_mtime(mtime);
        builder.append_data(&mut header, &e.name, &data[..]).map_err(io_err(&e.name))?;
    }
    builder.into_inner().map_err(io_err("finishing the archive"))
}

fn write_sevenz<W: Write + Seek>(w: W, container: &mut Container, entries: &[OutEntry]) -> Result<W, String> {
    use sevenz_rust2::{ArchiveEntry, ArchiveWriter, EncoderConfiguration, EncoderMethod};
    let mut writer = ArchiveWriter::new(w).map_err(|e| format!("cannot start 7z archive: {e}"))?;
    for e in entries {
        let data = bytes_of(container, e)?;
        let method = if e.image { EncoderMethod::COPY } else { EncoderMethod::LZMA2 };
        writer.set_content_methods(vec![EncoderConfiguration::new(method)]);
        writer
            .push_archive_entry(ArchiveEntry::new_file(&e.name), Some(&data[..]))
            .map_err(|err| format!("{}: {err}", e.name))?;
    }
    writer.finish().map_err(io_err("finishing the archive"))
}

/// Write ENTRIES as a TARGET archive at PATH, replacing PATH atomically.
pub fn save(target: Kind, container: &mut Container, entries: &[OutEntry], path: &Path) -> Result<(), String> {
    let dir = match path.parent() {
        Some(d) if !d.as_os_str().is_empty() => d.to_path_buf(),
        _ => Path::new(".").to_path_buf(),
    };
    let file_name = path
        .file_name()
        .ok_or_else(|| format!("not a file name: {}", path.display()))?
        .to_string_lossy();
    let tmp = dir.join(format!(".{file_name}.{}.tmp", std::process::id()));
    let written = (|| {
        let file = File::create(&tmp).map_err(io_err("creating the temporary file"))?;
        let file = match target {
            Kind::Zip => write_zip(file, container, entries)?,
            Kind::Tar => write_tar(file, container, entries)?,
            Kind::SevenZ => write_sevenz(file, container, entries)?,
            other => return Err(format!("cannot write {} archives", other.label())),
        };
        file.sync_all().map_err(io_err("syncing the temporary file"))?;
        fs::rename(&tmp, path).map_err(io_err("replacing the target file"))
    })();
    if let Err(e) = written {
        return match fs::remove_file(&tmp) {
            Ok(()) => Err(e),
            Err(rm) if rm.kind() == std::io::ErrorKind::NotFound => Err(e),
            Err(rm) => Err(format!("{e}; temporary file {} left behind: {rm}", tmp.display())),
        };
    }
    #[cfg(unix)]
    File::open(&dir)
        .and_then(|d| d.sync_all())
        .map_err(io_err("syncing the target directory"))?;
    Ok(())
}
