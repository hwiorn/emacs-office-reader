//! Read access to the archive formats a comic can come in.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

pub const PASSWORD_REQUIRED: &str = "password required";
pub const WRONG_PASSWORD: &str = "wrong password";

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Zip,
    Tar,
    SevenZ,
    Rar,
    Ace,
    Dir,
}

impl Kind {
    /// Formats the module can write back; RAR and ACE are read-only.
    pub fn writable(self) -> bool {
        matches!(self, Kind::Zip | Kind::Tar | Kind::SevenZ)
    }

    pub fn label(self) -> &'static str {
        match self {
            Kind::Zip => "cbz",
            Kind::Tar => "cbt",
            Kind::SevenZ => "cb7",
            Kind::Rar => "cbr",
            Kind::Ace => "cba",
            Kind::Dir => "dir",
        }
    }
}

pub struct Entry {
    pub name: String,
    pub size: u64,
    pub encrypted: bool,
}

pub enum Container {
    Zip {
        archive: zip::ZipArchive<File>,
        password: Option<String>,
    },
    Tar {
        file: File,
        spans: Vec<(u64, u64)>,
    },
    SevenZ(Box<sevenz_rust2::ArchiveReader<File>>, Vec<String>),
    Rar {
        archive: Box<rars::Archive>,
        password: Option<String>,
    },
    Ace {
        path: PathBuf,
        headers: Vec<unarc_rs::ace::FileHeader>,
        password: Option<String>,
        solid_cache: Option<Vec<Vec<u8>>>,
    },
    Dir(Vec<PathBuf>),
}

fn io_err(context: &str) -> impl Fn(std::io::Error) -> String + '_ {
    move |e| format!("{context}: {e}")
}

/// Identify the container by content: comic archives are routinely mislabelled
/// (a `.cbr` that is a ZIP is common).  The extension only decides when no
/// signature matches (an old-style TAR has none).
pub fn sniff(path: &Path) -> Result<Kind, String> {
    if path.is_dir() {
        return Ok(Kind::Dir);
    }
    let mut file = File::open(path).map_err(io_err("cannot open file"))?;
    let mut head = vec![0u8; 512];
    let n = file.read(&mut head).map_err(io_err("cannot read file"))?;
    head.truncate(n);
    if head.starts_with(b"PK\x03\x04") || head.starts_with(b"PK\x05\x06") {
        return Ok(Kind::Zip);
    }
    if head.starts_with(b"Rar!\x1a\x07") {
        return Ok(Kind::Rar);
    }
    if head.starts_with(&[0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) {
        return Ok(Kind::SevenZ);
    }
    if head.len() > 14 && &head[7..14] == b"**ACE**" {
        return Ok(Kind::Ace);
    }
    if head.len() > 262 && &head[257..262] == b"ustar" {
        return Ok(Kind::Tar);
    }
    match crate::natural::extension(&path.to_string_lossy()).as_deref() {
        Some("cbt" | "tar") => Ok(Kind::Tar),
        _ => Err(format!(
            "{} is not a supported comic archive (CBZ, CBT, CB7, CBR, CBA or a folder of images)",
            path.display()
        )),
    }
}

fn normalize(name: &str) -> String {
    name.replace('\\', "/").trim_start_matches("./").to_string()
}

pub fn open(path: &Path, password: Option<&str>) -> Result<(Container, Vec<Entry>, Kind), String> {
    let kind = sniff(path)?;
    let password = password.filter(|p| !p.is_empty()).map(str::to_string);
    let (container, entries) = match kind {
        Kind::Zip => open_zip(path, password)?,
        Kind::Tar => open_tar(path)?,
        Kind::SevenZ => open_sevenz(path, password)?,
        Kind::Rar => open_rar(path, password)?,
        Kind::Ace => open_ace(path, password)?,
        Kind::Dir => open_dir(path)?,
    };
    Ok((container, entries, kind))
}

fn open_zip(path: &Path, password: Option<String>) -> Result<(Container, Vec<Entry>), String> {
    let file = File::open(path).map_err(io_err("cannot open file"))?;
    let mut archive = zip::ZipArchive::new(file).map_err(|e| format!("not a valid ZIP archive: {e}"))?;
    let mut entries = Vec::with_capacity(archive.len());
    for i in 0..archive.len() {
        let f = archive.by_index_raw(i).map_err(|e| format!("cannot read ZIP entry {i}: {e}"))?;
        let raw = f
            .name()
            .map(|n| n.into_owned())
            .unwrap_or_else(|_| String::from_utf8_lossy(f.name_raw()).into_owned());
        entries.push(Entry {
            name: if f.is_dir() { format!("{}/", normalize(&raw)) } else { normalize(&raw) },
            size: f.size(),
            encrypted: f.encrypted(),
        });
    }
    Ok((Container::Zip { archive, password }, entries))
}

fn open_tar(path: &Path) -> Result<(Container, Vec<Entry>), String> {
    let file = File::open(path).map_err(io_err("cannot open file"))?;
    let mut archive = tar::Archive::new(&file);
    let mut entries = Vec::new();
    let mut spans = Vec::new();
    for entry in archive.entries_with_seek().map_err(|e| format!("not a valid TAR archive: {e}"))? {
        let entry = entry.map_err(|e| format!("cannot read TAR entry: {e}"))?;
        let name = normalize(&entry.path().map_err(|e| format!("bad TAR entry name: {e}"))?.to_string_lossy());
        let size = entry.size();
        let kind = entry.header().entry_type();
        let name = if kind.is_dir() { format!("{name}/") } else { name };
        // Links, devices and PAX headers hold no page bytes; keep the slot so
        // indices stay aligned but never name them as files.
        let name = if kind.is_file() || kind.is_dir() { name } else { format!("{name}/") };
        entries.push(Entry { name, size, encrypted: false });
        spans.push((entry.raw_file_position(), size));
    }
    drop(archive);
    Ok((Container::Tar { file, spans }, entries))
}

fn map_sevenz_error(e: sevenz_rust2::Error) -> String {
    match e {
        sevenz_rust2::Error::PasswordRequired => PASSWORD_REQUIRED.to_string(),
        sevenz_rust2::Error::MaybeBadPassword(_) => WRONG_PASSWORD.to_string(),
        other => format!("not a valid 7z archive: {other}"),
    }
}

fn open_sevenz(path: &Path, password: Option<String>) -> Result<(Container, Vec<Entry>), String> {
    let pw = password
        .as_deref()
        .map(sevenz_rust2::Password::new)
        .unwrap_or_else(sevenz_rust2::Password::empty);
    let reader = sevenz_rust2::ArchiveReader::open(path, pw).map_err(map_sevenz_error)?;
    let archive = reader.archive();
    let mut entries = Vec::new();
    let mut names = Vec::new();
    for (i, f) in archive.files.iter().enumerate() {
        let raw = f.name().to_string();
        let name = if f.is_directory() { format!("{}/", normalize(&raw)) } else { normalize(&raw) };
        entries.push(Entry {
            name,
            size: f.size(),
            encrypted: archive.is_file_encrypted(i),
        });
        names.push(raw);
    }
    Ok((Container::SevenZ(Box::new(reader), names), entries))
}

fn map_rar_error(e: rars::Error) -> String {
    match e.kind() {
        rars::ErrorKind::PasswordRequired => PASSWORD_REQUIRED.to_string(),
        rars::ErrorKind::BadPassword => WRONG_PASSWORD.to_string(),
        _ => format!("RAR error: {e}"),
    }
}

fn open_rar(path: &Path, password: Option<String>) -> Result<(Container, Vec<Entry>), String> {
    let options = rars::ArchiveReadOptions::with_optional_password(password.as_deref().map(str::as_bytes));
    let file = File::open(path).map_err(io_err("cannot open file"))?;
    let archive = rars::ArchiveReader::read_reader_with_options(file, options).map_err(map_rar_error)?;
    let entries = archive
        .members()
        .map(|m| {
            let raw = String::from_utf8_lossy(&m.meta.name).to_string();
            let name = if m.meta.is_directory { format!("{}/", normalize(&raw)) } else { normalize(&raw) };
            Entry {
                name,
                size: m.meta.unpacked_size,
                encrypted: m.meta.is_encrypted,
            }
        })
        .collect();
    Ok((Container::Rar { archive: Box::new(archive), password }, entries))
}

fn open_ace(path: &Path, password: Option<String>) -> Result<(Container, Vec<Entry>), String> {
    let file = File::open(path).map_err(io_err("cannot open file"))?;
    let mut archive = unarc_rs::ace::AceArchive::new(file).map_err(|e| format!("not a valid ACE archive: {e}"))?;
    if archive.is_multivolume() {
        return Err("multi-volume ACE archives are not supported".into());
    }
    let mut headers = Vec::new();
    while let Some(h) = archive.get_next_entry().map_err(|e| format!("cannot read ACE entry: {e}"))? {
        archive.skip(&h).map_err(|e| format!("cannot skip ACE entry: {e}"))?;
        headers.push(h);
    }
    let solid = archive.is_solid();
    let entries = headers
        .iter()
        .map(|h| Entry {
            name: if h.is_directory() { format!("{}/", normalize(&h.filename)) } else { normalize(&h.filename) },
            size: h.original_size,
            encrypted: h.is_encrypted(),
        })
        .collect();
    let solid_cache = solid.then(Vec::new);
    Ok((
        Container::Ace { path: path.to_path_buf(), headers, password, solid_cache },
        entries,
    ))
}

fn open_dir(path: &Path) -> Result<(Container, Vec<Entry>), String> {
    fn walk(dir: &Path, root: &Path, out: &mut Vec<PathBuf>) -> Result<(), String> {
        for item in std::fs::read_dir(dir).map_err(io_err("cannot read folder"))? {
            let p = item.map_err(io_err("cannot read folder"))?.path();
            if p.is_dir() {
                walk(&p, root, out)?;
            } else {
                out.push(p.strip_prefix(root).map_err(|e| e.to_string())?.to_path_buf());
            }
        }
        Ok(())
    }
    let mut files = Vec::new();
    walk(path, path, &mut files)?;
    let entries = files
        .iter()
        .map(|rel| Entry {
            name: normalize(&rel.to_string_lossy()),
            size: std::fs::metadata(path.join(rel)).map(|m| m.len()).unwrap_or(0),
            encrypted: false,
        })
        .collect();
    let files = files.into_iter().map(|rel| path.join(rel)).collect();
    Ok((Container::Dir(files), entries))
}

fn ace_open(path: &Path, password: Option<&str>) -> Result<unarc_rs::ace::AceArchive<File>, String> {
    let file = File::open(path).map_err(io_err("cannot open file"))?;
    let mut archive = unarc_rs::ace::AceArchive::new(file).map_err(|e| format!("cannot reopen ACE: {e}"))?;
    if let Some(pw) = password {
        archive.set_password(pw);
    }
    Ok(archive)
}

fn ace_read(
    archive: &mut unarc_rs::ace::AceArchive<File>,
    header: &unarc_rs::ace::FileHeader,
    have_password: bool,
) -> Result<Vec<u8>, String> {
    if header.is_encrypted() && !have_password {
        return Err(PASSWORD_REQUIRED.to_string());
    }
    archive.read(header).map_err(|e| {
        if header.is_encrypted() {
            WRONG_PASSWORD.to_string()
        } else {
            format!("cannot decompress ACE entry: {e}")
        }
    })
}

impl Container {
    /// Bytes of the entry at INDEX (the position reported by `open`).
    pub fn read(&mut self, index: usize) -> Result<Vec<u8>, String> {
        match self {
            Container::Zip { archive, password } => {
                let mut buf = Vec::new();
                let encrypted = archive
                    .by_index_raw(index)
                    .map_err(|e| format!("cannot read ZIP entry: {e}"))?
                    .encrypted();
                if encrypted {
                    let pw = password.as_deref().ok_or(PASSWORD_REQUIRED)?;
                    let mut f = archive
                        .by_index_decrypt(index, pw.as_bytes())
                        .map_err(|_| WRONG_PASSWORD.to_string())?;
                    f.read_to_end(&mut buf).map_err(|_| WRONG_PASSWORD.to_string())?;
                } else {
                    let mut f = archive.by_index(index).map_err(|e| format!("cannot read ZIP entry: {e}"))?;
                    f.read_to_end(&mut buf).map_err(|e| format!("cannot decompress ZIP entry: {e}"))?;
                }
                Ok(buf)
            }
            Container::Tar { file, spans } => {
                let (pos, size) = *spans.get(index).ok_or("no such TAR entry")?;
                file.seek(SeekFrom::Start(pos)).map_err(io_err("cannot seek in TAR"))?;
                let mut buf = Vec::new();
                file.by_ref().take(size).read_to_end(&mut buf).map_err(io_err("cannot read TAR entry"))?;
                Ok(buf)
            }
            Container::SevenZ(reader, names) => {
                let name = names.get(index).ok_or("no such 7z entry")?.clone();
                reader.read_file(&name).map_err(map_sevenz_error)
            }
            Container::Rar { archive, password } => archive
                .read_member_at(index, password.as_deref().map(str::as_bytes))
                .map_err(map_rar_error)?
                .ok_or_else(|| "RAR member has no data".to_string()),
            Container::Ace { path, headers, password, solid_cache } => {
                let mut archive = ace_open(path, password.as_deref())?;
                match solid_cache {
                    Some(cache) => {
                        if cache.is_empty() {
                            // A solid ACE archive can only be decoded from its first member on.
                            let mut all = Vec::with_capacity(headers.len());
                            while let Some(h) = archive.get_next_entry().map_err(|e| format!("cannot read ACE entry: {e}"))? {
                                all.push(if h.is_directory() { Vec::new() } else { ace_read(&mut archive, &h, password.is_some())? });
                            }
                            *cache = all;
                        }
                        cache.get(index).cloned().ok_or_else(|| "no such ACE entry".to_string())
                    }
                    None => {
                        let h = headers.get(index).ok_or("no such ACE entry")?;
                        ace_read(&mut archive, h, password.is_some())
                    }
                }
            }
            Container::Dir(files) => {
                let p = files.get(index).ok_or("no such file")?;
                std::fs::read(p).map_err(io_err("cannot read file"))
            }
        }
    }
}
