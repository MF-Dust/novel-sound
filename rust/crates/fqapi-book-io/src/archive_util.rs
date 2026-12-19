use std::fs;
use std::io::{Cursor, Read, Write};
use std::path::{Component, Path};
#[cfg(test)]
use std::path::PathBuf;

use zip::ZipArchive;

/// Maximum uncompressed size allowed for a single font file (32 MiB, matching Dart `pickFont`).
pub const MAX_FONT_BYTES: usize = 32 * 1024 * 1024;
/// Maximum entry count allowed inside a single ZIP archive.
pub const MAX_ARCHIVE_ENTRIES: usize = 4000;
/// Default maximum total uncompressed bytes allowed when extracting a ZIP archive (128 MiB).
pub const MAX_ARCHIVE_TOTAL_BYTES: u64 = 128 * 1024 * 1024;
/// Maximum allowed uncompressed-to-compressed ratio before treating an entry as a ZIP bomb.
pub const MAX_ZIP_COMPRESSION_RATIO: f64 = 1000.0;
/// Allowed font extensions (lowercase, without leading dot), matching `OnlineFontStore`.
pub const ALLOWED_FONT_EXTENSIONS: &[&str] = &["ttf", "otf", "ttc"];

#[cfg(test)]
const COPY_BUF_SIZE: usize = 64 * 1024;

/// One input entry for creating a ZIP archive.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ZipEntryInput {
    pub name: String,
    pub bytes: Vec<u8>,
}

/// Builds a compressed ZIP byte buffer from safe relative entry names and payloads.
pub fn create_zip_bytes(entries: &[ZipEntryInput]) -> Result<Vec<u8>, String> {
    if entries.len() > MAX_ARCHIVE_ENTRIES {
        return Err(format!("ZIP 条目过多 ({})", entries.len()));
    }
    let mut buf = Vec::new();
    {
        let mut writer = zip::ZipWriter::new(Cursor::new(&mut buf));
        let options = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);
        let mut total_bytes: u64 = 0;
        for entry in entries {
            if !is_safe_archive_entry_path(&entry.name) {
                return Err(format!("ZIP 条目路径不安全: {}", entry.name));
            }
            total_bytes = total_bytes
                .checked_add(entry.bytes.len() as u64)
                .ok_or_else(|| "ZIP 归档总大小溢出".to_string())?;
            if total_bytes > MAX_ARCHIVE_TOTAL_BYTES {
                return Err(format!(
                    "ZIP 归档总大小超出限制 ({MAX_ARCHIVE_TOTAL_BYTES} 字节)"
                ));
            }
            writer
                .start_file(&entry.name, options)
                .map_err(|e| format!("写入 ZIP 条目失败: {e}"))?;
            writer
                .write_all(&entry.bytes)
                .map_err(|e| format!("写入 ZIP 数据失败: {e}"))?;
        }
        writer
            .finish()
            .map_err(|e| format!("完成 ZIP 归档失败: {e}"))?;
    }
    Ok(buf)
}

/// A font payload extracted from a ZIP archive.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExtractedFont {
    pub file_name: String,
    pub bytes: Vec<u8>,
}

struct ValidatedEntry {
    index: usize,
    rel_path: String,
    is_dir: bool,
    declared_size: u64,
}

/// Returns `true` when `bytes` starts with the ZIP local/central magic (`PK`).
pub fn looks_like_zip(bytes: &[u8]) -> bool {
    bytes.len() >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B
}

/// Returns `true` if `name` has a supported font extension (`.ttf`, `.otf`, or `.ttc`).
pub fn is_allowed_font_file_name(name: &str) -> bool {
    let base = name.rsplit('/').next().unwrap_or(name);
    let Some((stem, ext)) = base.rsplit_once('.') else {
        return false;
    };
    if stem.is_empty() {
        return false;
    }
    let lower = ext.to_ascii_lowercase();
    ALLOWED_FONT_EXTENSIONS.contains(&lower.as_str())
}

/// Validates that an archive entry name is a strictly safe relative path without traversal,
/// absolute paths, Windows drive prefixes, backslashes, or NUL bytes.
pub fn is_safe_archive_entry_path(raw_name: &str) -> bool {
    validate_entry_segments(raw_name, true).is_ok()
}

fn validate_entry_segments(
    raw_name: &str,
    allow_trailing_slash: bool,
) -> Result<Vec<&str>, String> {
    if raw_name.is_empty() || raw_name.contains('\0') {
        return Err("ZIP 条目路径无效".to_string());
    }
    if raw_name.contains('\\') {
        return Err(format!("ZIP 条目包含非法反斜杠路径: {raw_name}"));
    }
    if raw_name.starts_with('/') {
        return Err(format!("ZIP 条目禁止绝对路径: {raw_name}"));
    }
    let bytes = raw_name.as_bytes();
    if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        return Err(format!("ZIP 条目禁止盘符路径: {raw_name}"));
    }
    if !allow_trailing_slash && raw_name.ends_with('/') {
        return Err(format!("ZIP 文件条目路径格式无效: {raw_name}"));
    }

    let trimmed = if allow_trailing_slash {
        raw_name.strip_suffix('/').unwrap_or(raw_name)
    } else {
        raw_name
    };
    if trimmed.is_empty() {
        return Err(format!("ZIP 条目路径为空: {raw_name}"));
    }

    let mut segments = Vec::new();
    for seg in trimmed.split('/') {
        if seg.is_empty() || seg == "." || seg == ".." {
            return Err(format!("ZIP 条目包含越界路径: {raw_name}"));
        }
        let mut comps = Path::new(seg).components();
        if !matches!(comps.next(), Some(Component::Normal(_))) || comps.next().is_some() {
            return Err(format!("ZIP 条目包含非法路径段: {raw_name}"));
        }
        segments.push(seg);
    }
    Ok(segments)
}

struct ValidatedZip<'a> {
    archive: ZipArchive<Cursor<&'a [u8]>>,
    entries: Vec<ValidatedEntry>,
}

fn open_and_validate_zip(
    bytes: &[u8],
    max_total_bytes: u64,
    max_entries: usize,
) -> Result<ValidatedZip<'_>, String> {
    if bytes.len() < 22 || !looks_like_zip(bytes) {
        return Err("不是有效的 ZIP 压缩包".to_string());
    }
    let mut archive =
        ZipArchive::new(Cursor::new(bytes)).map_err(|_| "ZIP 压缩包损坏或格式无效".to_string())?;

    let entry_count = archive.len();
    if entry_count > max_entries {
        return Err(format!("ZIP 条目数量超出限制 ({max_entries})"));
    }

    let mut declared_total: u64 = 0;
    let mut entries = Vec::with_capacity(entry_count);

    for index in 0..entry_count {
        let entry = archive
            .by_index_raw(index)
            .map_err(|_| "ZIP 目录条目损坏".to_string())?;

        let is_unix_symlink = entry
            .unix_mode()
            .is_some_and(|mode| (mode & 0o170000) == 0o120000);
        if entry.is_symlink() || is_unix_symlink {
            return Err(format!("ZIP 包含禁止的符号链接条目: {}", entry.name()));
        }

        let is_dir = entry.is_dir();
        let segments = validate_entry_segments(entry.name(), is_dir)?;
        let rel_path = segments.join("/");

        let compressed = entry.compressed_size();
        let expanded = entry.size();
        if (compressed == 0 && expanded > 0)
            || (compressed > 0 && (expanded as f64 / compressed as f64) > MAX_ZIP_COMPRESSION_RATIO)
        {
            return Err(format!("ZIP 压缩比例异常: {rel_path}"));
        }

        declared_total = declared_total
            .checked_add(expanded)
            .ok_or_else(|| "ZIP 解压总大小超出限制".to_string())?;
        if declared_total > max_total_bytes {
            return Err(format!("ZIP 解压总大小超出限制 ({max_total_bytes} 字节)"));
        }

        entries.push(ValidatedEntry {
            index,
            rel_path,
            is_dir,
            declared_size: expanded,
        });
    }

    Ok(ValidatedZip { archive, entries })
}

fn read_entry_capped(
    archive: &mut ZipArchive<Cursor<&[u8]>>,
    index: usize,
    cap: u64,
    overflow_msg: &str,
) -> Result<Vec<u8>, String> {
    let entry = archive
        .by_index(index)
        .map_err(|_| "ZIP 条目读取失败".to_string())?;
    let mut buf = Vec::new();
    let mut reader = entry.take(cap.saturating_add(1));
    reader
        .read_to_end(&mut buf)
        .map_err(|_| "ZIP 条目解压失败".to_string())?;
    if (buf.len() as u64) > cap {
        return Err(overflow_msg.to_string());
    }
    Ok(buf)
}

/// Extracts a single font file (`.ttf`, `.otf`, or `.ttc`) from a ZIP byte slice.
///
/// Mirrors `OnlineFontStore._download`: prefers an entry whose basename matches
/// `preferred_file_name` (case-insensitive), falling back to the first allowed font entry.
/// Rejects path traversal, absolute paths, backslashes, symlinks, ZIP bombs, and oversized entries.
pub fn extract_font_from_zip_bytes(
    bytes: &[u8],
    preferred_file_name: Option<&str>,
) -> Result<ExtractedFont, String> {
    let ValidatedZip {
        mut archive,
        entries,
    } = open_and_validate_zip(bytes, MAX_ARCHIVE_TOTAL_BYTES, MAX_ARCHIVE_ENTRIES)?;

    let wanted_lower = preferred_file_name.and_then(|s| {
        let trimmed = s.trim();
        if trimmed.is_empty() {
            return None;
        }
        let leaf = trimmed.rsplit(['/', '\\']).next().unwrap_or(trimmed);
        if leaf.is_empty() {
            None
        } else {
            Some(leaf.to_lowercase())
        }
    });

    let mut fallback_idx: Option<usize> = None;
    let mut selected_idx: Option<usize> = None;

    for (pos, entry) in entries.iter().enumerate() {
        if entry.is_dir || !is_allowed_font_file_name(&entry.rel_path) {
            continue;
        }
        let base_name = entry
            .rel_path
            .rsplit('/')
            .next()
            .unwrap_or(&entry.rel_path)
            .to_lowercase();
        if wanted_lower.as_deref() == Some(base_name.as_str()) {
            selected_idx = Some(pos);
            break;
        }
        if fallback_idx.is_none() {
            fallback_idx = Some(pos);
        }
    }

    let Some(entry) = selected_idx.or(fallback_idx).map(|pos| &entries[pos]) else {
        return Err("字体包里没有字体文件".to_string());
    };

    if entry.declared_size > MAX_FONT_BYTES as u64 {
        return Err(format!("字体文件超出大小限制 ({MAX_FONT_BYTES} 字节)"));
    }

    let font_bytes = read_entry_capped(
        &mut archive,
        entry.index,
        MAX_FONT_BYTES as u64,
        &format!("字体文件超出大小限制 ({MAX_FONT_BYTES} 字节)"),
    )?;
    if font_bytes.is_empty() {
        return Err("字体文件为空".to_string());
    }

    let file_name = entry
        .rel_path
        .rsplit('/')
        .next()
        .unwrap_or(&entry.rel_path)
        .to_string();

    Ok(ExtractedFont {
        file_name,
        bytes: font_bytes,
    })
}

/// Writes a downloaded font payload (either raw font bytes or a ZIP containing a font)
/// safely to `dest_path`, matching `OnlineFontStore._download`.
pub fn extract_font_to_file(
    bytes: &[u8],
    dest_path: &str,
    preferred_file_name: Option<&str>,
) -> Result<String, String> {
    if bytes.is_empty() {
        return Err("字体包下载为空，请稍后重试".to_string());
    }

    let payload = if looks_like_zip(bytes) {
        extract_font_from_zip_bytes(bytes, preferred_file_name)?.bytes
    } else {
        if bytes.len() > MAX_FONT_BYTES {
            return Err(format!("字体文件超出大小限制 ({MAX_FONT_BYTES} 字节)"));
        }
        bytes.to_vec()
    };

    let target = Path::new(dest_path);
    if let Ok(meta) = fs::symlink_metadata(target) {
        if meta.file_type().is_symlink() || meta.file_type().is_dir() {
            return Err("目标字体路径无效".to_string());
        }
    }
    let Some(parent) = target.parent() else {
        return Err("目标字体路径无效".to_string());
    };
    if !parent.as_os_str().is_empty() {
        fs::create_dir_all(parent).map_err(|e| format!("创建字体目录失败: {e}"))?;
    }

    let file_name = target
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .filter(|n| !n.is_empty())
        .ok_or_else(|| "目标字体文件名无效".to_string())?;
    let tmp_path = parent.join(format!(".{file_name}.tmp"));
    let write_res = (|| -> Result<(), String> {
        let mut file = fs::File::create(&tmp_path).map_err(|e| format!("写入字体文件失败: {e}"))?;
        file.write_all(&payload)
            .map_err(|e| format!("写入字体文件失败: {e}"))?;
        file.sync_all()
            .map_err(|e| format!("刷新字体文件失败: {e}"))?;
        fs::rename(&tmp_path, target).map_err(|e| format!("保存字体文件失败: {e}"))?;
        Ok(())
    })();

    if write_res.is_err() {
        let _ = fs::remove_file(&tmp_path);
    }
    write_res?;
    Ok(dest_path.to_string())
}

#[cfg(test)]
fn ensure_safe_dir_chain(
    root: &Path,
    canonical_root: &Path,
    dir_segments: &[&str],
) -> Result<PathBuf, String> {
    let mut cur = root.to_path_buf();
    for seg in dir_segments {
        cur.push(seg);
        match fs::symlink_metadata(&cur) {
            Ok(meta) => {
                if meta.file_type().is_symlink() || !meta.file_type().is_dir() {
                    return Err(format!("目标路径包含符号链接或非目录: {}", cur.display()));
                }
            }
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
                fs::create_dir(&cur).map_err(|e| format!("创建解压目录失败: {e}"))?;
            }
            Err(err) => return Err(format!("检查解压目录失败: {err}")),
        }
        let canonical_cur = fs::canonicalize(&cur).map_err(|e| format!("校验解压目录失败: {e}"))?;
        if !canonical_cur.starts_with(canonical_root) {
            return Err("解压目录越界".to_string());
        }
    }
    Ok(cur)
}

/// Safely extracts a ZIP byte slice into `dest_dir` with strict zip-slip, traversal,
/// symlink, entry count, compression ratio, and uncompressed total size guards.
///
/// Returns the relative paths (using `/`) of all extracted files.
#[cfg(test)]
pub fn extract_zip_to_dir(
    bytes: &[u8],
    dest_dir: &str,
    max_total_bytes: Option<u64>,
    max_entries: Option<usize>,
) -> Result<Vec<String>, String> {
    let total_cap = max_total_bytes.unwrap_or(MAX_ARCHIVE_TOTAL_BYTES);
    let entry_cap = max_entries.unwrap_or(MAX_ARCHIVE_ENTRIES);

    let ValidatedZip {
        mut archive,
        entries,
    } = open_and_validate_zip(bytes, total_cap, entry_cap)?;

    let dest_root = Path::new(dest_dir);
    fs::create_dir_all(dest_root).map_err(|e| format!("创建目标目录失败: {e}"))?;
    let canonical_root =
        fs::canonicalize(dest_root).map_err(|e| format!("解析目标目录失败: {e}"))?;

    let mut actual_total: u64 = 0;
    let mut extracted_files = Vec::new();
    let mut buf = [0u8; COPY_BUF_SIZE];

    for entry in entries {
        let segments: Vec<&str> = entry.rel_path.split('/').collect();
        if entry.is_dir {
            ensure_safe_dir_chain(dest_root, &canonical_root, &segments)?;
            continue;
        }

        let (file_name, parent_segments) = segments
            .split_last()
            .ok_or_else(|| "ZIP 条目路径无效".to_string())?;
        let parent_dir = ensure_safe_dir_chain(dest_root, &canonical_root, parent_segments)?;
        let target_path = parent_dir.join(file_name);

        if let Ok(meta) = fs::symlink_metadata(&target_path) {
            if meta.file_type().is_symlink() || meta.file_type().is_dir() {
                return Err(format!(
                    "目标路径存在符号链接或同名目录: {}",
                    entry.rel_path
                ));
            }
        }

        let remaining = total_cap.saturating_sub(actual_total);
        let mut zip_file = archive
            .by_index(entry.index)
            .map_err(|_| "ZIP 条目读取失败".to_string())?;

        let copy_res = (|| -> Result<u64, String> {
            let mut out =
                fs::File::create(&target_path).map_err(|e| format!("创建解压文件失败: {e}"))?;
            let mut written: u64 = 0;
            loop {
                let n = zip_file
                    .read(&mut buf)
                    .map_err(|_| "ZIP 条目解压失败".to_string())?;
                if n == 0 {
                    break;
                }
                written = written
                    .checked_add(n as u64)
                    .ok_or_else(|| "ZIP 解压总大小超出限制".to_string())?;
                if written > remaining {
                    return Err(format!("ZIP 解压总大小超出限制 ({total_cap} 字节)"));
                }
                out.write_all(&buf[..n])
                    .map_err(|e| format!("写入解压文件失败: {e}"))?;
            }
            out.sync_all()
                .map_err(|e| format!("刷新解压文件失败: {e}"))?;
            Ok(written)
        })();

        match copy_res {
            Ok(written) => {
                actual_total = actual_total.saturating_add(written);
                extracted_files.push(entry.rel_path);
            }
            Err(err) => {
                let _ = fs::remove_file(&target_path);
                return Err(err);
            }
        }
    }

    Ok(extracted_files)
}

#[cfg(test)]
mod tests {
    use std::io::{Cursor, Write};
    use std::time::{SystemTime, UNIX_EPOCH};

    use zip::write::SimpleFileOptions;
    use zip::{CompressionMethod, ZipWriter};

    use super::*;

    fn temp_dir(name: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("fqapi_archive_util_{name}_{nanos}"));
        fs::create_dir_all(&dir).expect("create temp dir");
        dir
    }

    fn build_zip(entries: &[(&str, &[u8], CompressionMethod)]) -> Vec<u8> {
        let mut cur = Cursor::new(Vec::new());
        {
            let mut zip = ZipWriter::new(&mut cur);
            for (name, data, method) in entries {
                let opts = SimpleFileOptions::default().compression_method(*method);
                zip.start_file(*name, opts).unwrap();
                zip.write_all(data).unwrap();
            }
            zip.finish().unwrap();
        }
        cur.into_inner()
    }

    #[test]
    fn extract_font_prefers_matching_name_and_falls_back_to_first_font() {
        let readme = b"ignore me";
        let font_a = b"FAKE_OTF_DATA";
        let font_b = b"FAKE_TTF_PREFERRED";
        let zip_bytes = build_zip(&[
            ("README.txt", readme, CompressionMethod::Deflated),
            ("fonts/Alt.otf", font_a, CompressionMethod::Deflated),
            ("nested/Target.TTF", font_b, CompressionMethod::Deflated),
        ]);

        let exact = extract_font_from_zip_bytes(&zip_bytes, Some("target.ttf")).unwrap();
        assert_eq!(exact.file_name, "Target.TTF");
        assert_eq!(exact.bytes, font_b);

        let fallback = extract_font_from_zip_bytes(&zip_bytes, Some("missing.ttf")).unwrap();
        assert_eq!(fallback.file_name, "Alt.otf");
        assert_eq!(fallback.bytes, font_a);

        let no_font_zip = build_zip(&[("readme.md", b"hello", CompressionMethod::Stored)]);
        assert_eq!(
            extract_font_from_zip_bytes(&no_font_zip, None).unwrap_err(),
            "字体包里没有字体文件"
        );
    }

    #[test]
    fn extract_font_to_file_supports_raw_font_and_zip() {
        let root = temp_dir("font_file");
        let raw_dest = root.join("raw.ttf");
        let zip_dest = root.join("sub/from_zip.ttf");

        let raw_font = b"\x00\x01\x00\x00RAW_TTF";
        extract_font_to_file(raw_font, raw_dest.to_str().unwrap(), None).unwrap();
        assert_eq!(fs::read(&raw_dest).unwrap(), raw_font);

        let zip_bytes = build_zip(&[("MyFont.ttc", b"TTC_BODY", CompressionMethod::Deflated)]);
        extract_font_to_file(&zip_bytes, zip_dest.to_str().unwrap(), Some("MyFont.ttc")).unwrap();
        assert_eq!(fs::read(&zip_dest).unwrap(), b"TTC_BODY");

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn extract_zip_to_dir_unpacks_valid_package() {
        let root = temp_dir("valid_pkg");
        let zip_bytes = build_zip(&[
            ("bin/app.txt", b"hello", CompressionMethod::Deflated),
            (
                "manifest.json",
                br#"{"ok":true}"#,
                CompressionMethod::Stored,
            ),
        ]);

        let files = extract_zip_to_dir(&zip_bytes, root.to_str().unwrap(), None, None).unwrap();
        assert_eq!(files, vec!["bin/app.txt", "manifest.json"]);
        assert_eq!(fs::read(root.join("bin/app.txt")).unwrap(), b"hello");
        assert_eq!(
            fs::read(root.join("manifest.json")).unwrap(),
            br#"{"ok":true}"#
        );

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn rejects_path_traversal_absolute_paths_backslashes_and_symlinks() {
        let root = temp_dir("traversal");

        for bad_path in [
            "../evil.ttf",
            "sub/../../evil.ttf",
            "/etc/passwd.ttf",
            "sub\\..\\evil.ttf",
            "C:/evil.ttf",
            "./evil.ttf",
            "sub//evil.ttf",
        ] {
            let zip_bytes = build_zip(&[(bad_path, b"evil", CompressionMethod::Stored)]);
            assert!(
                extract_font_from_zip_bytes(&zip_bytes, None).is_err(),
                "expected font extraction to reject {bad_path}"
            );
            assert!(
                extract_zip_to_dir(&zip_bytes, root.to_str().unwrap(), None, None).is_err(),
                "expected dir extraction to reject {bad_path}"
            );
        }

        // Symlink entry via zip::ZipWriter::add_symlink
        let mut sym_cur = Cursor::new(Vec::new());
        {
            let mut zip = ZipWriter::new(&mut sym_cur);
            zip.add_symlink(
                "link.ttf",
                "/etc/passwd",
                SimpleFileOptions::default().compression_method(CompressionMethod::Stored),
            )
            .unwrap();
            zip.finish().unwrap();
        }
        let sym_zip = sym_cur.into_inner();
        assert!(extract_font_from_zip_bytes(&sym_zip, None).is_err());
        assert!(extract_zip_to_dir(&sym_zip, root.to_str().unwrap(), None, None).is_err());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn rejects_oversized_totals_entry_counts_and_zip_bombs() {
        let root = temp_dir("limits");

        // 1. Exceeds max_total_bytes (both actual stream and limit)
        let payload = vec![b'A'; 4096];
        let over_zip = build_zip(&[
            ("a.bin", &payload, CompressionMethod::Stored),
            ("b.bin", &payload, CompressionMethod::Stored),
        ]);
        assert!(extract_zip_to_dir(&over_zip, root.to_str().unwrap(), Some(5000), None).is_err());
        // Ensure nothing oversized remained on disk
        if let Ok(entries) = fs::read_dir(&root) {
            for e in entries.flatten() {
                if e.file_name() == "b.bin" {
                    panic!("oversized partial file b.bin should have been cleaned up");
                }
            }
        }

        // 2. Central directory declares > MAX_ARCHIVE_TOTAL_BYTES
        let mut patched = build_zip(&[("font.ttf", b"tiny", CompressionMethod::Stored)]);
        let cd_pos = patched
            .windows(4)
            .rposition(|w| w == [0x50, 0x4b, 0x01, 0x02])
            .expect("central directory header");
        let huge_font_size = (MAX_FONT_BYTES as u32) + 1024;
        patched[cd_pos + 24..cd_pos + 28].copy_from_slice(&huge_font_size.to_le_bytes());
        assert!(extract_font_from_zip_bytes(&patched, None).is_err());

        // 3. Deflated ZIP bomb (all zeros compressing > 1000:1)
        let zeros = vec![0u8; 2 * 1024 * 1024];
        let bomb_zip = build_zip(&[("bomb.ttf", &zeros, CompressionMethod::Deflated)]);
        assert!(extract_font_from_zip_bytes(&bomb_zip, None).is_err());
        assert!(extract_zip_to_dir(&bomb_zip, root.to_str().unwrap(), None, None).is_err());

        // 4. Too many entries
        let small_zip = build_zip(&[
            ("1.txt", b"1", CompressionMethod::Stored),
            ("2.txt", b"2", CompressionMethod::Stored),
            ("3.txt", b"3", CompressionMethod::Stored),
        ]);
        assert!(extract_zip_to_dir(&small_zip, root.to_str().unwrap(), None, Some(2)).is_err());

        // 5. create_zip_bytes roundtrip & unsafe path rejection
        let created = create_zip_bytes(&[
            ZipEntryInput {
                name: "capture.json".to_string(),
                bytes: b"{\"ok\":true}".to_vec(),
            },
            ZipEntryInput {
                name: "part-1-abc.json".to_string(),
                bytes: b"[1,2,3]".to_vec(),
            },
        ])
        .expect("create zip");
        let extracted = extract_zip_to_dir(&created, root.to_str().unwrap(), None, None).unwrap();
        assert_eq!(extracted.len(), 2);
        assert!(create_zip_bytes(&[ZipEntryInput {
            name: "../evil".to_string(),
            bytes: b"bad".to_vec(),
        }])
        .is_err());

        let _ = fs::remove_dir_all(&root);
    }
}
