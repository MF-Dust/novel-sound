//! x-ladon: a custom 34-round ARX block cipher over u64.

use base64::Engine as _;
use md5::{Digest, Md5};

/// Builds the 288-byte hash table from the 32-char lowercase md5 hex string.
pub fn ladon_expand_hash_table(md5_hex: &str) -> [u8; 288] {
    let mut ht = [0u8; 288];
    let bytes = md5_hex.as_bytes();
    let prefix_len = 32.min(bytes.len());
    ht[..prefix_len].copy_from_slice(&bytes[..prefix_len]);

    let load = |off: usize| -> u64 {
        let mut b = [0u8; 8];
        b.copy_from_slice(&ht[off..off + 8]);
        u64::from_le_bytes(b)
    };

    let mut buf_b0 = load(0);
    let mut buf_b8 = load(8);
    let mut r0 = load(16);
    let mut r1 = load(24);

    for i in 0..34usize {
        let x9 = buf_b0;
        let mut x8 = buf_b8;

        x8 = x8.rotate_right(8);
        x8 = x8.wrapping_add(x9);
        x8 ^= i as u64;

        let new_tail = x8;
        let ror_x9 = x9.rotate_left(3);
        x8 ^= ror_x9;

        ht[(i + 1) * 8..(i + 2) * 8].copy_from_slice(&x8.to_le_bytes());

        buf_b0 = x8;
        buf_b8 = r0;
        r0 = r1;
        r1 = new_tail;
    }
    ht
}

pub fn ladon_encrypt_block(ht: &[u8; 288], block: &[u8]) -> [u8; 16] {
    let mut b0 = [0u8; 8];
    let mut b1 = [0u8; 8];
    b0.copy_from_slice(&block[..8]);
    b1.copy_from_slice(&block[8..16]);
    let mut data0 = u64::from_le_bytes(b0);
    let mut data1 = u64::from_le_bytes(b1);

    for i in 0..34usize {
        let mut hb = [0u8; 8];
        hb.copy_from_slice(&ht[i * 8..(i + 1) * 8]);
        let hash = u64::from_le_bytes(hb);
        let rotated = data1.rotate_right(8);
        let sum = data0.wrapping_add(rotated);
        data1 = hash ^ sum;

        let rotated = data0.rotate_left(3);
        data0 = data1 ^ rotated;
    }

    let mut out = [0u8; 16];
    out[..8].copy_from_slice(&data0.to_le_bytes());
    out[8..16].copy_from_slice(&data1.to_le_bytes());
    out
}

pub fn ladon_encrypt_raw(md5_hex: &str, data: &[u8]) -> Vec<u8> {
    let ht = ladon_expand_hash_table(md5_hex);
    let size = data.len();
    let full_blocks = size / 16;
    let rem = size % 16;
    let new_size = (full_blocks + 1) * 16;
    let pad_val = (16 - rem) as u8;

    let mut out = Vec::with_capacity(new_size);
    for i in 0..full_blocks {
        out.extend_from_slice(&ladon_encrypt_block(&ht, &data[i * 16..i * 16 + 16]));
    }
    let mut tail = [pad_val; 16];
    if rem > 0 {
        tail[..rem].copy_from_slice(&data[full_blocks * 16..]);
    }
    out.extend_from_slice(&ladon_encrypt_block(&ht, &tail));
    out
}

#[inline]
fn push_i64_ascii(buf: &mut [u8], pos: &mut usize, v: i64) {
    let mut tmp = [0u8; 24];
    let mut n = v.unsigned_abs();
    let mut i = tmp.len();
    loop {
        i -= 1;
        tmp[i] = b'0' + (n % 10) as u8;
        n /= 10;
        if n == 0 {
            break;
        }
    }
    if v < 0 {
        i -= 1;
        tmp[i] = b'-';
    }
    let slice = &tmp[i..];
    buf[*pos..*pos + slice.len()].copy_from_slice(slice);
    *pos += slice.len();
}

/// x-ladon value from khronos, lcId, aid and 4 random bytes.
pub fn ladon_encrypt(khronos: i64, lc_id: i64, aid: i64, random_bytes: &[u8]) -> String {
    let mut aid_stack = [0u8; 24];
    let mut aid_len = 0;
    push_i64_ascii(&mut aid_stack, &mut aid_len, aid);

    let mut hasher = Md5::new();
    hasher.update(random_bytes);
    hasher.update(&aid_stack[..aid_len]);
    let digest = hasher.finalize();
    let mut hex_buf = [0u8; 32];
    let _ = hex::encode_to_slice(digest, &mut hex_buf);
    let md5_hex = std::str::from_utf8(&hex_buf).unwrap_or("");

    let mut data_stack = [0u8; 72];
    let mut data_len = 0;
    push_i64_ascii(&mut data_stack, &mut data_len, khronos);
    data_stack[data_len] = b'-';
    data_len += 1;
    push_i64_ascii(&mut data_stack, &mut data_len, lc_id);
    data_stack[data_len] = b'-';
    data_len += 1;
    data_stack[data_len..data_len + aid_len].copy_from_slice(&aid_stack[..aid_len]);
    data_len += aid_len;

    let encrypted = ladon_encrypt_raw(md5_hex, &data_stack[..data_len]);
    let mut out = Vec::with_capacity(random_bytes.len() + encrypted.len());
    out.extend_from_slice(random_bytes);
    out.extend_from_slice(&encrypted);
    base64::engine::general_purpose::STANDARD.encode(&out)
}
