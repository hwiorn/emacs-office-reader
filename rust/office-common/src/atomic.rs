//! Replace a file atomically: write a sibling temp file, then rename it over the target.
//!
//! A failed or cancelled write leaves the target as it was and removes the
//! temp file, so a save that stops half way never costs the user the original.

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process;
use std::sync::atomic::{AtomicU64, Ordering};

use crate::job::JobCtx;

/// Bytes written between cancellation checks and progress reports.
const CHUNK: usize = 1 << 20;

fn temp_sibling(path: &Path) -> Result<PathBuf, String> {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let name = path.file_name().ok_or_else(|| format!("{}: not a file name", path.display()))?;
    let n = COUNTER.fetch_add(1, Ordering::SeqCst);
    let mut temp = std::ffi::OsString::from(".");
    temp.push(name);
    temp.push(format!(".office-reader-{}-{n}.tmp", process::id()));
    Ok(path.with_file_name(temp))
}

/// Write `bytes` to `path` through a temp file in the same folder.
///
/// The target keeps its permissions when it exists.  With a `ctx`, progress
/// runs from `from` to `to` (fractions of the whole job) and a cancel request
/// stops the write between chunks with the original untouched.
pub fn write_atomic(path: &Path, bytes: &[u8], ctx: Option<&JobCtx>, from: f64, to: f64) -> Result<(), String> {
    let temp = temp_sibling(path)?;
    let result = write_then_rename(path, &temp, bytes, ctx, from, to);
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
}

fn write_then_rename(path: &Path, temp: &Path, bytes: &[u8], ctx: Option<&JobCtx>, from: f64, to: f64) -> Result<(), String> {
    let shown = path.display();
    let mut file = fs::File::create_new(temp).map_err(|e| format!("{shown}: cannot create a temporary file: {e}"))?;
    let mut written = 0;
    for chunk in bytes.chunks(CHUNK) {
        if let Some(ctx) = ctx {
            ctx.check()?;
        }
        file.write_all(chunk).map_err(|e| format!("{shown}: write failed: {e}"))?;
        written += chunk.len();
        if let Some(ctx) = ctx {
            ctx.progress(from + (to - from) * written as f64 / bytes.len() as f64, "write");
        }
    }
    file.sync_all().map_err(|e| format!("{shown}: cannot flush: {e}"))?;
    drop(file);
    if let Ok(meta) = fs::metadata(path) {
        fs::set_permissions(temp, meta.permissions()).map_err(|e| format!("{shown}: cannot keep the file permissions: {e}"))?;
    }
    if let Some(ctx) = ctx {
        ctx.check()?;
    }
    fs::rename(temp, path).map_err(|e| format!("{shown}: cannot replace the file: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::job::{self, CANCELLED};
    use std::os::unix::fs::PermissionsExt;
    use std::time::{Duration, Instant};

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("office-common-atomic-{}-{name}", process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn leftovers(dir: &Path) -> Vec<String> {
        fs::read_dir(dir).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).filter(|n| n.ends_with(".tmp")).collect()
    }

    #[test]
    fn replaces_the_target_and_keeps_its_permissions() {
        let dir = scratch("replace");
        let target = dir.join("doc.bin");
        fs::write(&target, b"old").unwrap();
        fs::set_permissions(&target, fs::Permissions::from_mode(0o640)).unwrap();
        write_atomic(&target, b"new content", None, 0.0, 1.0).unwrap();
        assert_eq!(fs::read(&target).unwrap(), b"new content");
        assert_eq!(fs::metadata(&target).unwrap().permissions().mode() & 0o777, 0o640);
        assert!(leftovers(&dir).is_empty());
    }

    #[test]
    fn creates_a_missing_target() {
        let dir = scratch("create");
        let target = dir.join("fresh.bin");
        write_atomic(&target, b"x", None, 0.0, 1.0).unwrap();
        assert_eq!(fs::read(&target).unwrap(), b"x");
    }

    #[test]
    fn an_unwritable_folder_is_an_error_and_leaves_nothing() {
        let dir = scratch("unwritable");
        let target = dir.join("gone").join("doc.bin");
        let err = write_atomic(&target, b"x", None, 0.0, 1.0).unwrap_err();
        assert!(err.contains("cannot create a temporary file"), "{err}");
        assert!(leftovers(&dir).is_empty());
    }

    #[test]
    fn a_cancelled_write_keeps_the_original_and_removes_the_temp_file() {
        let dir = scratch("cancel");
        let target = dir.join("doc.bin");
        fs::write(&target, b"original").unwrap();
        let big = vec![7u8; 8 * CHUNK];
        let dir2 = dir.clone();
        let target2 = target.clone();
        let id = job::spawn(move |ctx| {
            while !ctx.cancelled() {
                std::thread::sleep(Duration::from_millis(1));
            }
            write_atomic(&target2, &big, Some(ctx), 0.0, 1.0)
        });
        job::cancel(id);
        let deadline = Instant::now() + Duration::from_secs(10);
        while job::status(id).unwrap().state == "running" {
            assert!(Instant::now() < deadline);
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(job::take::<()>(id), Err(CANCELLED.to_string()));
        assert_eq!(fs::read(&target).unwrap(), b"original");
        assert!(leftovers(&dir2).is_empty());
    }
}
