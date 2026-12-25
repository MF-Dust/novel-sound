//! Directory byte-budget LRU sweep for the image cache (`PosterCache`).

use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// Deletes the oldest regular files directly inside `root_dir` until total size
/// is at or below `limit_bytes`. Returns the number of deleted files.
/// Best-effort: files that vanish mid-sweep count as freed, and files that cannot
/// be deleted (e.g. held open on Windows) are skipped.
pub fn enforce_image_cache_budget(root_dir: &Path, limit_bytes: u64) -> u64 {
    let Ok(read_dir) = fs::read_dir(root_dir) else {
        return 0;
    };
    let mut entries: Vec<(PathBuf, u64, SystemTime)> = Vec::new();
    let mut total: u64 = 0;

    for item in read_dir.flatten() {
        let path = item.path();
        let Ok(meta) = fs::metadata(&path) else {
            continue;
        };
        if !meta.is_file() {
            continue;
        }
        let size = meta.len();
        let modified = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
        total = total.saturating_add(size);
        entries.push((path, size, modified));
    }

    if total <= limit_bytes {
        return 0;
    }

    entries.sort_by_key(|(_, _, modified)| *modified);
    let mut removed: u64 = 0;
    for (path, size, _) in entries {
        if total <= limit_bytes {
            break;
        }
        match fs::remove_file(&path) {
            Ok(()) => {
                total = total.saturating_sub(size);
                removed += 1;
            }
            Err(error) if error.kind() == ErrorKind::NotFound => {
                total = total.saturating_sub(size);
            }
            Err(_) => continue,
        }
    }
    removed
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn evicts_oldest_files_until_within_budget() {
        let dir = std::env::temp_dir().join(format!("fqapi-poster-sweep-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let p1 = dir.join("old.bin");
        let p2 = dir.join("mid.bin");
        let p3 = dir.join("new.bin");
        fs::write(&p1, vec![1u8; 100]).unwrap();
        std::thread::sleep(Duration::from_millis(20));
        fs::write(&p2, vec![2u8; 100]).unwrap();
        std::thread::sleep(Duration::from_millis(20));
        fs::write(&p3, vec![3u8; 100]).unwrap();

        let removed = enforce_image_cache_budget(&dir, 150);
        assert_eq!(removed, 2);
        assert!(!p1.exists());
        assert!(!p2.exists());
        assert!(p3.exists());

        let _ = fs::remove_dir_all(&dir);
    }
}
