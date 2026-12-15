//! EPUB container with byte-preserving save.
//!
//! Entries keep their position. An entry nobody changed is written with
//! `raw_copy_file`: compressed bytes, CRC, timestamp and extra fields are
//! copied untouched. `mimetype` always goes first and stored. Saving writes
//! a temporary file in the target directory, fsyncs it, renames it over the
//! target and fsyncs the directory.

use std::fs::{self, File};
use std::io::{Cursor, Read, Seek, Write};
use std::path::Path;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, DateTime, ZipArchive, ZipWriter};

pub const MIMETYPE: &str = "mimetype";
pub const EPUB_MIME: &[u8] = b"application/epub+zip";

pub type Bytes = Arc<[u8]>;

#[derive(Clone, Debug)]
pub enum Source {
    /// Entry `index` of the opened archive, unchanged (possibly renamed).
    Base(usize),
    Data(Vec<u8>),
}

#[derive(Clone, Debug)]
pub struct Entry {
    pub name: String,
    pub source: Source,
}

#[derive(Clone)]
pub struct Store {
    base: ZipArchive<Cursor<Bytes>>,
    pub entries: Vec<Entry>,
}

fn zip_err(context: &str) -> impl Fn(zip::result::ZipError) -> String + '_ {
    move |e| format!("{context}: {e}")
}

fn io_err(context: &str) -> impl Fn(std::io::Error) -> String + '_ {
    move |e| format!("{context}: {e}")
}

/// Current UTC time as a zip timestamp.
fn now() -> DateTime {
    let secs = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs()) as i64;
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    // Civil-from-days (Howard Hinnant's algorithm).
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

impl Store {
    pub fn new(bytes: Bytes) -> Result<Store, String> {
        let mut base = ZipArchive::new(Cursor::new(bytes)).map_err(zip_err("not a zip archive"))?;
        let mut entries = Vec::with_capacity(base.len());
        for index in 0..base.len() {
            let file = base.by_index_raw(index).map_err(zip_err("bad zip entry"))?;
            let name = file.name().map_err(zip_err("bad zip entry name"))?.to_string();
            entries.push(Entry { name, source: Source::Base(index) });
        }
        Ok(Store { base, entries })
    }

    pub fn names(&self) -> impl Iterator<Item = &str> {
        self.entries.iter().map(|e| e.name.as_str())
    }

    pub fn contains(&self, name: &str) -> bool {
        self.entries.iter().any(|e| e.name == name)
    }

    fn position(&self, name: &str) -> Option<usize> {
        self.entries.iter().position(|e| e.name == name)
    }

    pub fn read(&self, name: &str) -> Result<Vec<u8>, String> {
        let entry = self
            .entries
            .iter()
            .find(|e| e.name == name)
            .ok_or_else(|| format!("no such file in the EPUB: {name}"))?;
        match &entry.source {
            Source::Data(data) => Ok(data.clone()),
            Source::Base(index) => {
                let mut base = self.base.clone();
                let mut file = base.by_index(*index).map_err(zip_err(name))?;
                let mut out = Vec::with_capacity(file.size() as usize);
                file.read_to_end(&mut out).map_err(io_err(name))?;
                Ok(out)
            }
        }
    }

    pub fn read_string(&self, name: &str) -> Result<String, String> {
        let bytes = self.read(name)?;
        let text = String::from_utf8(bytes).map_err(|e| format!("{name} is not UTF-8: {e}"))?;
        Ok(text)
    }

    /// Replace an entry's content, or append a new entry.
    pub fn put(&mut self, name: &str, data: Vec<u8>) {
        match self.position(name) {
            Some(i) => self.entries[i].source = Source::Data(data),
            None => self.entries.push(Entry { name: name.to_string(), source: Source::Data(data) }),
        }
    }

    pub fn remove(&mut self, name: &str) -> Result<(), String> {
        let i = self.position(name).ok_or_else(|| format!("no such file in the EPUB: {name}"))?;
        self.entries.remove(i);
        Ok(())
    }

    pub fn rename(&mut self, old: &str, new: &str) -> Result<(), String> {
        if self.contains(new) {
            return Err(format!("{new} already exists"));
        }
        let i = self.position(old).ok_or_else(|| format!("no such file in the EPUB: {old}"))?;
        self.entries[i].name = new.to_string();
        Ok(())
    }

    /// True when `name` will be raw-copied from the opened archive.
    pub fn is_untouched(&self, name: &str) -> bool {
        self.entries.iter().any(|e| e.name == name && matches!(e.source, Source::Base(_)))
    }

    /// Whether the opened archive starts with a stored, correct mimetype.
    pub fn mimetype_ok(&self) -> bool {
        let Some(first) = self.entries.first() else { return false };
        first.name == MIMETYPE && self.base_mimetype_ok(&first.source)
    }

    fn base_mimetype_ok(&self, source: &Source) -> bool {
        let Source::Base(index) = source else { return false };
        let mut base = self.base.clone();
        let stored = base.by_index_raw(*index).is_ok_and(|f| f.compression() == CompressionMethod::Stored);
        stored && base.by_index(*index).is_ok_and(|mut f| {
            let mut content = Vec::new();
            f.read_to_end(&mut content).is_ok() && content == EPUB_MIME
        })
    }

    /// Write the archive to `w`. Changed entries are deflated when
    /// `compress` is set, stored otherwise.
    pub fn write_to<W: Write + Seek>(&self, w: W, compress: bool) -> Result<W, String> {
        let mut base = self.base.clone();
        let mut zw = ZipWriter::new(w);
        let stamp = now();
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored).last_modified_time(stamp);
        let changed = if compress {
            SimpleFileOptions::default().compression_method(CompressionMethod::Deflated).last_modified_time(stamp)
        } else {
            stored
        };
        let base_mimetype = self.entries.iter().find(|e| e.name == MIMETYPE).and_then(|e| match e.source {
            Source::Base(index) if self.base_mimetype_ok(&e.source) => Some(index),
            _ => None,
        });
        match base_mimetype {
            Some(index) => {
                let file = base.by_index_raw(index).map_err(zip_err(MIMETYPE))?;
                zw.raw_copy_file(file).map_err(zip_err(MIMETYPE))?;
            }
            None => {
                zw.start_file(MIMETYPE, stored).map_err(zip_err(MIMETYPE))?;
                zw.write_all(EPUB_MIME).map_err(io_err(MIMETYPE))?;
            }
        }
        for entry in self.entries.iter().filter(|e| e.name != MIMETYPE) {
            let name = entry.name.as_str();
            match &entry.source {
                Source::Base(index) => {
                    let file = base.by_index_raw(*index).map_err(zip_err(name))?;
                    let same = file.name().is_ok_and(|n| n == name);
                    if same {
                        zw.raw_copy_file(file).map_err(zip_err(name))?;
                    } else {
                        zw.raw_copy_file_rename(file, name).map_err(zip_err(name))?;
                    }
                }
                Source::Data(data) => {
                    zw.start_file(name, changed).map_err(zip_err(name))?;
                    zw.write_all(data).map_err(io_err(name))?;
                }
            }
        }
        zw.finish().map_err(zip_err("finishing the archive"))
    }

    /// The whole archive in memory, changed entries stored.
    pub fn to_bytes(&self) -> Result<Vec<u8>, String> {
        Ok(self.write_to(Cursor::new(Vec::new()), false)?.into_inner())
    }

    /// Atomically write the archive to `path`.
    pub fn save(&self, path: &Path) -> Result<(), String> {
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
            let file = self.write_to(file, true)?;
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
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Vec<u8> {
        let mut zw = ZipWriter::new(Cursor::new(Vec::new()));
        let deflate = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
        zw.start_file("META-INF/container.xml", deflate).unwrap();
        zw.write_all(b"<container/>").unwrap();
        zw.start_file(MIMETYPE, deflate).unwrap();
        zw.write_all(EPUB_MIME).unwrap();
        zw.start_file("a.txt", deflate).unwrap();
        zw.write_all("한글 text".repeat(50).as_bytes()).unwrap();
        zw.finish().unwrap().into_inner()
    }

    #[test]
    fn mimetype_is_moved_first_and_stored() {
        let store = Store::new(sample().into()).unwrap();
        assert!(!store.mimetype_ok());
        let out = Store::new(store.to_bytes().unwrap().into()).unwrap();
        assert!(out.mimetype_ok());
        assert_eq!(out.names().collect::<Vec<_>>(), [MIMETYPE, "META-INF/container.xml", "a.txt"]);
    }

    #[test]
    fn put_rename_remove() {
        let mut store = Store::new(sample().into()).unwrap();
        store.put("a.txt", b"new".to_vec());
        store.put("b.txt", b"added".to_vec());
        store.rename("META-INF/container.xml", "META-INF/c2.xml").unwrap();
        assert!(store.rename("a.txt", "b.txt").is_err());
        store.remove("b.txt").unwrap();
        let out = Store::new(store.to_bytes().unwrap().into()).unwrap();
        assert_eq!(out.read("a.txt").unwrap(), b"new");
        assert_eq!(out.read("META-INF/c2.xml").unwrap(), b"<container/>");
        assert!(!out.contains("b.txt"));
        assert!(out.read("missing").is_err());
    }
}
