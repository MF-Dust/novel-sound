//! AES-256-GCM value encryption for the local store.
//!
//! Every row is encrypted on its own so a stolen database file never exposes
//! plaintext, and every row is bound to its position with an AEAD associated
//! data blob (`"{table}\0{record_key}"`). Copying a ciphertext from one table
//! or record key to another therefore fails authentication instead of silently
//! decrypting into the wrong slot.
//!
//! Stored blob layout:
//!
//! ```text
//! [version: 1 byte = 1][nonce: 12 bytes][ciphertext + 16 byte GCM tag]
//! ```

use aes_gcm::aead::{AeadInPlace, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce, Tag};
use rand::rngs::OsRng;
use rand::RngCore;
use zeroize::Zeroizing;

/// AES-256 key length in bytes.
pub const KEY_LEN: usize = 32;
/// GCM nonce length in bytes (96 bits).
pub const NONCE_LEN: usize = 12;
/// GCM tag length in bytes.
pub const TAG_LEN: usize = 16;
/// Version byte of the blob format written by [`encrypt_value`].
pub const BLOB_VERSION: u8 = 1;
/// `version byte + nonce`.
pub const HEADER_LEN: usize = 1 + NONCE_LEN;
/// Shortest possible valid blob (`header + tag`, empty plaintext).
pub const MIN_BLOB_LEN: usize = HEADER_LEN + TAG_LEN;

/// A 32 byte store key that scrubs itself when dropped.
pub type StorageKey = Zeroizing<[u8; KEY_LEN]>;

/// Copies `bytes` into a self-scrubbing [`StorageKey`].
///
/// Returns `Err` when the length is not exactly [`KEY_LEN`].
pub fn key_from_bytes(bytes: &[u8]) -> Result<StorageKey, String> {
    if bytes.len() != KEY_LEN {
        return Err(format!(
            "存储密钥长度必须为 {KEY_LEN} 字节，实际为 {} 字节",
            bytes.len()
        ));
    }
    let mut key = [0u8; KEY_LEN];
    key.copy_from_slice(bytes);
    Ok(Zeroizing::new(key))
}

const STACK_AAD_LEN: usize = 256;

/// Passes the AEAD associated data (`"{table}\0{record_key}"`) to `f` without
/// heap allocation for ordinary key sizes.
#[inline]
fn with_aad<R>(table: &str, record_key: &str, f: impl FnOnce(&[u8]) -> R) -> R {
    let len = table.len() + 1 + record_key.len();
    if len <= STACK_AAD_LEN {
        let mut buf = [0u8; STACK_AAD_LEN];
        let t = table.as_bytes();
        let k = record_key.as_bytes();
        buf[..t.len()].copy_from_slice(t);
        buf[t.len()] = 0;
        buf[t.len() + 1..len].copy_from_slice(k);
        return f(&buf[..len]);
    }
    let mut aad = Vec::with_capacity(len);
    aad.extend_from_slice(table.as_bytes());
    aad.push(0);
    aad.extend_from_slice(record_key.as_bytes());
    f(&aad)
}

/// Reusable AES-256-GCM cipher holding an expanded key schedule so per-row
/// operations avoid re-running AES key expansion.
#[derive(Clone)]
pub struct RecordCipher(Aes256Gcm);

impl RecordCipher {
    /// Expands `key` once for reuse across all row operations.
    pub fn new(key: &[u8; KEY_LEN]) -> Result<Self, String> {
        Aes256Gcm::new_from_slice(key)
            .map(Self)
            .map_err(|_| "初始化 AES-256-GCM 加密器失败".to_string())
    }

    /// Encrypts `plaintext` with single-buffer allocation and zero key-schedule
    /// re-expansion.
    pub fn encrypt(
        &self,
        table: &str,
        record_key: &str,
        plaintext: &[u8],
    ) -> Result<Vec<u8>, String> {
        let mut nonce_bytes = [0u8; NONCE_LEN];
        OsRng.fill_bytes(&mut nonce_bytes);

        let mut blob = Vec::with_capacity(HEADER_LEN + plaintext.len() + TAG_LEN);
        blob.push(BLOB_VERSION);
        blob.extend_from_slice(&nonce_bytes);
        blob.extend_from_slice(plaintext);

        let tag = with_aad(table, record_key, |aad| {
            self.0.encrypt_in_place_detached(
                Nonce::from_slice(&nonce_bytes),
                aad,
                &mut blob[HEADER_LEN..],
            )
        })
        .map_err(|_| format!("加密失败（{table}/{record_key}）"))?;
        blob.extend_from_slice(tag.as_slice());
        Ok(blob)
    }

    /// Decrypts `blob` into `out` (cleared and reused) to avoid per-row allocations in scans.
    pub fn decrypt_into(
        &self,
        table: &str,
        record_key: &str,
        blob: &[u8],
        out: &mut Vec<u8>,
    ) -> Result<(), String> {
        if blob.len() < MIN_BLOB_LEN {
            return Err(format!(
                "加密数据长度不足（{} 字节，至少需要 {MIN_BLOB_LEN} 字节，{table}/{record_key}）",
                blob.len()
            ));
        }
        if blob[0] != BLOB_VERSION {
            return Err(format!(
                "不支持的加密数据版本 {}（{table}/{record_key}）",
                blob[0]
            ));
        }
        let tag_start = blob.len() - TAG_LEN;
        out.clear();
        out.extend_from_slice(&blob[HEADER_LEN..tag_start]);
        with_aad(table, record_key, |aad| {
            self.0.decrypt_in_place_detached(
                Nonce::from_slice(&blob[1..HEADER_LEN]),
                aad,
                out,
                Tag::from_slice(&blob[tag_start..]),
            )
        })
        .map_err(|_| format!("解密失败：密钥或记录标识不匹配（{table}/{record_key}）"))
    }

    /// Decrypts `blob` in place into a single output buffer, verifying version,
    /// AEAD tag, and `{table}\0{record_key}` associated data.
    pub fn decrypt(
        &self,
        table: &str,
        record_key: &str,
        blob: &[u8],
    ) -> Result<Vec<u8>, String> {
        let mut out = Vec::with_capacity(blob.len().saturating_sub(MIN_BLOB_LEN));
        self.decrypt_into(table, record_key, blob, &mut out)?;
        Ok(out)
    }
}

/// Encrypts `plaintext` for `table`/`record_key` with a fresh random nonce.
///
/// Output: `[version: 1u8][nonce: 12B][ciphertext + tag]`.
pub fn encrypt_value(
    key: &[u8; KEY_LEN],
    table: &str,
    record_key: &str,
    plaintext: &[u8],
) -> Result<Vec<u8>, String> {
    RecordCipher::new(key)?.encrypt(table, record_key, plaintext)
}

/// Decrypts a blob produced by [`encrypt_value`] for the same table/record key.
///
/// Fails closed on a wrong version, a truncated blob, a wrong key, or a blob
/// moved to another table/record key (AEAD tag mismatch).
pub fn decrypt_value(
    key: &[u8; KEY_LEN],
    table: &str,
    record_key: &str,
    blob: &[u8],
) -> Result<Vec<u8>, String> {
    RecordCipher::new(key)?.decrypt(table, record_key, blob)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_layout_and_nonce_uniqueness() {
        let key = [7u8; KEY_LEN];
        let blob = encrypt_value(&key, "meta", "k1", b"hello").expect("encrypt");
        assert_eq!(blob[0], BLOB_VERSION);
        assert_eq!(blob.len(), HEADER_LEN + 5 + TAG_LEN);
        assert_eq!(
            decrypt_value(&key, "meta", "k1", &blob).expect("decrypt"),
            b"hello"
        );

        let again = encrypt_value(&key, "meta", "k1", b"hello").expect("encrypt");
        assert_ne!(blob[1..HEADER_LEN], again[1..HEADER_LEN]);
        assert_ne!(blob, again);
    }

    #[test]
    fn empty_plaintext_is_supported() {
        let key = [9u8; KEY_LEN];
        let blob = encrypt_value(&key, "ui_caches", "", b"").expect("encrypt");
        assert_eq!(blob.len(), MIN_BLOB_LEN);
        assert!(decrypt_value(&key, "ui_caches", "", &blob)
            .expect("decrypt")
            .is_empty());
    }

    #[test]
    fn key_from_bytes_rejects_wrong_length() {
        assert!(key_from_bytes(&[0u8; 31]).is_err());
        assert!(key_from_bytes(&[]).is_err());
        let key = key_from_bytes(&[3u8; KEY_LEN]).expect("key");
        assert_eq!(*key, [3u8; KEY_LEN]);
    }

    #[test]
    fn rejects_tampered_and_misplaced_blobs() {
        let key = [1u8; KEY_LEN];
        let record_key = concat!("b\0c\0p\0", "1");
        let other_key = concat!("b\0c\0p\0", "2");
        let blob = encrypt_value(&key, "reader_underlines", record_key, b"mark").expect("encrypt");

        // AAD binding: another table or another record key must fail.
        assert!(decrypt_value(&key, "reader_bookmarks", record_key, &blob).is_err());
        assert!(decrypt_value(&key, "reader_underlines", other_key, &blob).is_err());

        // Wrong key must fail.
        let mut wrong_key = key;
        wrong_key[31] ^= 0xff;
        assert!(decrypt_value(&wrong_key, "reader_underlines", record_key, &blob).is_err());

        // Flipped ciphertext bit must fail.
        let mut tampered = blob.clone();
        let last = tampered.len() - 1;
        tampered[last] ^= 0x01;
        assert!(decrypt_value(&key, "reader_underlines", record_key, &tampered).is_err());

        // Flipped nonce must fail.
        let mut moved_nonce = blob.clone();
        moved_nonce[1] ^= 0x80;
        assert!(decrypt_value(&key, "reader_underlines", record_key, &moved_nonce).is_err());

        // Version mismatch and truncation must fail.
        let mut wrong_version = blob.clone();
        wrong_version[0] = 2;
        assert!(decrypt_value(&key, "reader_underlines", record_key, &wrong_version).is_err());
        assert!(decrypt_value(
            &key,
            "reader_underlines",
            record_key,
            &blob[..blob.len() - 1]
        )
        .is_err());
        assert!(decrypt_value(&key, "reader_underlines", record_key, &[]).is_err());
    }
}
