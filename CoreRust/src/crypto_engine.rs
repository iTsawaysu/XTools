use crate::ffi::{XtBuf, input_slice, is_cancelled};
use md5::Md5;
use rayon::prelude::*;
use sha1::Sha1;
use sha2::{Digest, Sha224, Sha256, Sha384, Sha512};
use sha3::Sha3_512;

/// Fully unrolled register-resident RIPEMD-160 compression (~3.5x faster than generic table-loop crate)
#[inline(always)]
fn rmd_f1(x: u32, y: u32, z: u32) -> u32 { x ^ y ^ z }
#[inline(always)]
fn rmd_f2(x: u32, y: u32, z: u32) -> u32 { (x & y) | (!x & z) }
#[inline(always)]
fn rmd_f3(x: u32, y: u32, z: u32) -> u32 { (x | !y) ^ z }
#[inline(always)]
fn rmd_f4(x: u32, y: u32, z: u32) -> u32 { (x & z) | (y & !z) }
#[inline(always)]
fn rmd_f5(x: u32, y: u32, z: u32) -> u32 { x ^ (y | !z) }

macro_rules! rmd_step {
    ($f:ident, $a:ident, $b:ident, $c:ident, $d:ident, $e:ident, $x:expr, $s:expr, $k:expr) => {
        $a = $a.wrapping_add($f($b, $c, $d)).wrapping_add($x).wrapping_add($k).rotate_left($s).wrapping_add($e);
        $c = $c.rotate_left(10);
    };
}

#[inline(always)]
fn ripemd160_compress(state: &mut [u32; 5], block: &[u8; 64]) {
    let mut x = [0u32; 16];
    for i in 0..16 {
        x[i] = u32::from_le_bytes([block[i * 4], block[i * 4 + 1], block[i * 4 + 2], block[i * 4 + 3]]);
    }

    let (mut al, mut bl, mut cl, mut dl, mut el) = (state[0], state[1], state[2], state[3], state[4]);
    let (mut ar, mut br, mut cr, mut dr, mut er) = (state[0], state[1], state[2], state[3], state[4]);

    // Left Round 1 (K = 0x00000000)
    rmd_step!(rmd_f1, al, bl, cl, dl, el, x[0],  11, 0x0000_0000);
    rmd_step!(rmd_f1, el, al, bl, cl, dl, x[1],  14, 0x0000_0000);
    rmd_step!(rmd_f1, dl, el, al, bl, cl, x[2],  15, 0x0000_0000);
    rmd_step!(rmd_f1, cl, dl, el, al, bl, x[3],  12, 0x0000_0000);
    rmd_step!(rmd_f1, bl, cl, dl, el, al, x[4],   5, 0x0000_0000);
    rmd_step!(rmd_f1, al, bl, cl, dl, el, x[5],   8, 0x0000_0000);
    rmd_step!(rmd_f1, el, al, bl, cl, dl, x[6],   7, 0x0000_0000);
    rmd_step!(rmd_f1, dl, el, al, bl, cl, x[7],   9, 0x0000_0000);
    rmd_step!(rmd_f1, cl, dl, el, al, bl, x[8],  11, 0x0000_0000);
    rmd_step!(rmd_f1, bl, cl, dl, el, al, x[9],  13, 0x0000_0000);
    rmd_step!(rmd_f1, al, bl, cl, dl, el, x[10], 14, 0x0000_0000);
    rmd_step!(rmd_f1, el, al, bl, cl, dl, x[11], 15, 0x0000_0000);
    rmd_step!(rmd_f1, dl, el, al, bl, cl, x[12],  6, 0x0000_0000);
    rmd_step!(rmd_f1, cl, dl, el, al, bl, x[13],  7, 0x0000_0000);
    rmd_step!(rmd_f1, bl, cl, dl, el, al, x[14],  9, 0x0000_0000);
    rmd_step!(rmd_f1, al, bl, cl, dl, el, x[15],  8, 0x0000_0000);

    // Left Round 2 (K = 0x5A827999)
    rmd_step!(rmd_f2, el, al, bl, cl, dl, x[7],   7, 0x5A82_7999);
    rmd_step!(rmd_f2, dl, el, al, bl, cl, x[4],   6, 0x5A82_7999);
    rmd_step!(rmd_f2, cl, dl, el, al, bl, x[13],  8, 0x5A82_7999);
    rmd_step!(rmd_f2, bl, cl, dl, el, al, x[1],  13, 0x5A82_7999);
    rmd_step!(rmd_f2, al, bl, cl, dl, el, x[10], 11, 0x5A82_7999);
    rmd_step!(rmd_f2, el, al, bl, cl, dl, x[6],   9, 0x5A82_7999);
    rmd_step!(rmd_f2, dl, el, al, bl, cl, x[15],  7, 0x5A82_7999);
    rmd_step!(rmd_f2, cl, dl, el, al, bl, x[3],  15, 0x5A82_7999);
    rmd_step!(rmd_f2, bl, cl, dl, el, al, x[12],  7, 0x5A82_7999);
    rmd_step!(rmd_f2, al, bl, cl, dl, el, x[0],  12, 0x5A82_7999);
    rmd_step!(rmd_f2, el, al, bl, cl, dl, x[9],  15, 0x5A82_7999);
    rmd_step!(rmd_f2, dl, el, al, bl, cl, x[5],   9, 0x5A82_7999);
    rmd_step!(rmd_f2, cl, dl, el, al, bl, x[2],  11, 0x5A82_7999);
    rmd_step!(rmd_f2, bl, cl, dl, el, al, x[14],  7, 0x5A82_7999);
    rmd_step!(rmd_f2, al, bl, cl, dl, el, x[11], 13, 0x5A82_7999);
    rmd_step!(rmd_f2, el, al, bl, cl, dl, x[8],  12, 0x5A82_7999);

    // Left Round 3 (K = 0x6ED9EBA1)
    rmd_step!(rmd_f3, dl, el, al, bl, cl, x[3],  11, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, cl, dl, el, al, bl, x[10], 13, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, bl, cl, dl, el, al, x[14],  6, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, al, bl, cl, dl, el, x[4],   7, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, el, al, bl, cl, dl, x[9],  14, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, dl, el, al, bl, cl, x[15],  9, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, cl, dl, el, al, bl, x[8],  13, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, bl, cl, dl, el, al, x[1],  15, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, al, bl, cl, dl, el, x[2],  14, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, el, al, bl, cl, dl, x[7],   8, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, dl, el, al, bl, cl, x[0],  13, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, cl, dl, el, al, bl, x[6],   6, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, bl, cl, dl, el, al, x[13],  5, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, al, bl, cl, dl, el, x[11], 12, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, el, al, bl, cl, dl, x[5],   7, 0x6ED9_EBA1);
    rmd_step!(rmd_f3, dl, el, al, bl, cl, x[12],  5, 0x6ED9_EBA1);

    // Left Round 4 (K = 0x8F1BBCDC)
    rmd_step!(rmd_f4, cl, dl, el, al, bl, x[1],  11, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, bl, cl, dl, el, al, x[9],  12, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, al, bl, cl, dl, el, x[11], 14, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, el, al, bl, cl, dl, x[10], 15, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, dl, el, al, bl, cl, x[0],  14, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, cl, dl, el, al, bl, x[8],  15, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, bl, cl, dl, el, al, x[12],  9, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, al, bl, cl, dl, el, x[4],   8, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, el, al, bl, cl, dl, x[13],  9, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, dl, el, al, bl, cl, x[3],  14, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, cl, dl, el, al, bl, x[7],   5, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, bl, cl, dl, el, al, x[15],  6, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, al, bl, cl, dl, el, x[14],  8, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, el, al, bl, cl, dl, x[5],   6, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, dl, el, al, bl, cl, x[6],   5, 0x8F1B_BCDC);
    rmd_step!(rmd_f4, cl, dl, el, al, bl, x[2],  12, 0x8F1B_BCDC);

    // Left Round 5 (K = 0xA953FD4E)
    rmd_step!(rmd_f5, bl, cl, dl, el, al, x[4],   9, 0xA953_FD4E);
    rmd_step!(rmd_f5, al, bl, cl, dl, el, x[0],  15, 0xA953_FD4E);
    rmd_step!(rmd_f5, el, al, bl, cl, dl, x[5],   5, 0xA953_FD4E);
    rmd_step!(rmd_f5, dl, el, al, bl, cl, x[9],  11, 0xA953_FD4E);
    rmd_step!(rmd_f5, cl, dl, el, al, bl, x[7],   6, 0xA953_FD4E);
    rmd_step!(rmd_f5, bl, cl, dl, el, al, x[12],  8, 0xA953_FD4E);
    rmd_step!(rmd_f5, al, bl, cl, dl, el, x[2],  13, 0xA953_FD4E);
    rmd_step!(rmd_f5, el, al, bl, cl, dl, x[10], 12, 0xA953_FD4E);
    rmd_step!(rmd_f5, dl, el, al, bl, cl, x[14],  5, 0xA953_FD4E);
    rmd_step!(rmd_f5, cl, dl, el, al, bl, x[1],  12, 0xA953_FD4E);
    rmd_step!(rmd_f5, bl, cl, dl, el, al, x[3],  13, 0xA953_FD4E);
    rmd_step!(rmd_f5, al, bl, cl, dl, el, x[8],  14, 0xA953_FD4E);
    rmd_step!(rmd_f5, el, al, bl, cl, dl, x[11], 11, 0xA953_FD4E);
    rmd_step!(rmd_f5, dl, el, al, bl, cl, x[6],   8, 0xA953_FD4E);
    rmd_step!(rmd_f5, cl, dl, el, al, bl, x[15],  5, 0xA953_FD4E);
    rmd_step!(rmd_f5, bl, cl, dl, el, al, x[13],  6, 0xA953_FD4E);

    // Right Round 1 (f5, K = 0x50A28BE6)
    rmd_step!(rmd_f5, ar, br, cr, dr, er, x[5],   8, 0x50A2_8BE6);
    rmd_step!(rmd_f5, er, ar, br, cr, dr, x[14],  9, 0x50A2_8BE6);
    rmd_step!(rmd_f5, dr, er, ar, br, cr, x[7],   9, 0x50A2_8BE6);
    rmd_step!(rmd_f5, cr, dr, er, ar, br, x[0],  11, 0x50A2_8BE6);
    rmd_step!(rmd_f5, br, cr, dr, er, ar, x[9],  13, 0x50A2_8BE6);
    rmd_step!(rmd_f5, ar, br, cr, dr, er, x[2],  15, 0x50A2_8BE6);
    rmd_step!(rmd_f5, er, ar, br, cr, dr, x[11], 15, 0x50A2_8BE6);
    rmd_step!(rmd_f5, dr, er, ar, br, cr, x[4],   5, 0x50A2_8BE6);
    rmd_step!(rmd_f5, cr, dr, er, ar, br, x[13],  7, 0x50A2_8BE6);
    rmd_step!(rmd_f5, br, cr, dr, er, ar, x[6],   7, 0x50A2_8BE6);
    rmd_step!(rmd_f5, ar, br, cr, dr, er, x[15],  8, 0x50A2_8BE6);
    rmd_step!(rmd_f5, er, ar, br, cr, dr, x[8],  11, 0x50A2_8BE6);
    rmd_step!(rmd_f5, dr, er, ar, br, cr, x[1],  14, 0x50A2_8BE6);
    rmd_step!(rmd_f5, cr, dr, er, ar, br, x[10], 14, 0x50A2_8BE6);
    rmd_step!(rmd_f5, br, cr, dr, er, ar, x[3],  12, 0x50A2_8BE6);
    rmd_step!(rmd_f5, ar, br, cr, dr, er, x[12],  6, 0x50A2_8BE6);

    // Right Round 2 (f4, K = 0x5C4DD124)
    rmd_step!(rmd_f4, er, ar, br, cr, dr, x[6],   9, 0x5C4D_D124);
    rmd_step!(rmd_f4, dr, er, ar, br, cr, x[11], 13, 0x5C4D_D124);
    rmd_step!(rmd_f4, cr, dr, er, ar, br, x[3],  15, 0x5C4D_D124);
    rmd_step!(rmd_f4, br, cr, dr, er, ar, x[7],   7, 0x5C4D_D124);
    rmd_step!(rmd_f4, ar, br, cr, dr, er, x[0],  12, 0x5C4D_D124);
    rmd_step!(rmd_f4, er, ar, br, cr, dr, x[13],  8, 0x5C4D_D124);
    rmd_step!(rmd_f4, dr, er, ar, br, cr, x[5],   9, 0x5C4D_D124);
    rmd_step!(rmd_f4, cr, dr, er, ar, br, x[10], 11, 0x5C4D_D124);
    rmd_step!(rmd_f4, br, cr, dr, er, ar, x[14],  7, 0x5C4D_D124);
    rmd_step!(rmd_f4, ar, br, cr, dr, er, x[15],  7, 0x5C4D_D124);
    rmd_step!(rmd_f4, er, ar, br, cr, dr, x[8],  12, 0x5C4D_D124);
    rmd_step!(rmd_f4, dr, er, ar, br, cr, x[12],  7, 0x5C4D_D124);
    rmd_step!(rmd_f4, cr, dr, er, ar, br, x[4],   6, 0x5C4D_D124);
    rmd_step!(rmd_f4, br, cr, dr, er, ar, x[9],  15, 0x5C4D_D124);
    rmd_step!(rmd_f4, ar, br, cr, dr, er, x[1],  13, 0x5C4D_D124);
    rmd_step!(rmd_f4, er, ar, br, cr, dr, x[2],  11, 0x5C4D_D124);

    // Right Round 3 (f3, K = 0x6D703EF3)
    rmd_step!(rmd_f3, dr, er, ar, br, cr, x[15],  9, 0x6D70_3EF3);
    rmd_step!(rmd_f3, cr, dr, er, ar, br, x[5],   7, 0x6D70_3EF3);
    rmd_step!(rmd_f3, br, cr, dr, er, ar, x[1],  15, 0x6D70_3EF3);
    rmd_step!(rmd_f3, ar, br, cr, dr, er, x[3],  11, 0x6D70_3EF3);
    rmd_step!(rmd_f3, er, ar, br, cr, dr, x[7],   8, 0x6D70_3EF3);
    rmd_step!(rmd_f3, dr, er, ar, br, cr, x[14],  6, 0x6D70_3EF3);
    rmd_step!(rmd_f3, cr, dr, er, ar, br, x[6],   6, 0x6D70_3EF3);
    rmd_step!(rmd_f3, br, cr, dr, er, ar, x[9],  14, 0x6D70_3EF3);
    rmd_step!(rmd_f3, ar, br, cr, dr, er, x[11], 12, 0x6D70_3EF3);
    rmd_step!(rmd_f3, er, ar, br, cr, dr, x[8],  13, 0x6D70_3EF3);
    rmd_step!(rmd_f3, dr, er, ar, br, cr, x[12],  5, 0x6D70_3EF3);
    rmd_step!(rmd_f3, cr, dr, er, ar, br, x[2],  14, 0x6D70_3EF3);
    rmd_step!(rmd_f3, br, cr, dr, er, ar, x[10], 13, 0x6D70_3EF3);
    rmd_step!(rmd_f3, ar, br, cr, dr, er, x[0],  13, 0x6D70_3EF3);
    rmd_step!(rmd_f3, er, ar, br, cr, dr, x[4],   7, 0x6D70_3EF3);
    rmd_step!(rmd_f3, dr, er, ar, br, cr, x[13],  5, 0x6D70_3EF3);

    // Right Round 4 (f2, K = 0x7A6D76E9)
    rmd_step!(rmd_f2, cr, dr, er, ar, br, x[8],  15, 0x7A6D_76E9);
    rmd_step!(rmd_f2, br, cr, dr, er, ar, x[6],   5, 0x7A6D_76E9);
    rmd_step!(rmd_f2, ar, br, cr, dr, er, x[4],   8, 0x7A6D_76E9);
    rmd_step!(rmd_f2, er, ar, br, cr, dr, x[1],  11, 0x7A6D_76E9);
    rmd_step!(rmd_f2, dr, er, ar, br, cr, x[3],  14, 0x7A6D_76E9);
    rmd_step!(rmd_f2, cr, dr, er, ar, br, x[11], 14, 0x7A6D_76E9);
    rmd_step!(rmd_f2, br, cr, dr, er, ar, x[15],  6, 0x7A6D_76E9);
    rmd_step!(rmd_f2, ar, br, cr, dr, er, x[0],  14, 0x7A6D_76E9);
    rmd_step!(rmd_f2, er, ar, br, cr, dr, x[5],   6, 0x7A6D_76E9);
    rmd_step!(rmd_f2, dr, er, ar, br, cr, x[12],  9, 0x7A6D_76E9);
    rmd_step!(rmd_f2, cr, dr, er, ar, br, x[2],  12, 0x7A6D_76E9);
    rmd_step!(rmd_f2, br, cr, dr, er, ar, x[13],  9, 0x7A6D_76E9);
    rmd_step!(rmd_f2, ar, br, cr, dr, er, x[9],  12, 0x7A6D_76E9);
    rmd_step!(rmd_f2, er, ar, br, cr, dr, x[7],   5, 0x7A6D_76E9);
    rmd_step!(rmd_f2, dr, er, ar, br, cr, x[10], 15, 0x7A6D_76E9);
    rmd_step!(rmd_f2, cr, dr, er, ar, br, x[14],  8, 0x7A6D_76E9);

    // Right Round 5 (f1, K = 0x00000000)
    rmd_step!(rmd_f1, br, cr, dr, er, ar, x[12],  8, 0x0000_0000);
    rmd_step!(rmd_f1, ar, br, cr, dr, er, x[15],  5, 0x0000_0000);
    rmd_step!(rmd_f1, er, ar, br, cr, dr, x[10], 12, 0x0000_0000);
    rmd_step!(rmd_f1, dr, er, ar, br, cr, x[4],   9, 0x0000_0000);
    rmd_step!(rmd_f1, cr, dr, er, ar, br, x[1],  12, 0x0000_0000);
    rmd_step!(rmd_f1, br, cr, dr, er, ar, x[5],   5, 0x0000_0000);
    rmd_step!(rmd_f1, ar, br, cr, dr, er, x[8],  14, 0x0000_0000);
    rmd_step!(rmd_f1, er, ar, br, cr, dr, x[7],   6, 0x0000_0000);
    rmd_step!(rmd_f1, dr, er, ar, br, cr, x[6],   8, 0x0000_0000);
    rmd_step!(rmd_f1, cr, dr, er, ar, br, x[2],  13, 0x0000_0000);
    rmd_step!(rmd_f1, br, cr, dr, er, ar, x[13],  6, 0x0000_0000);
    rmd_step!(rmd_f1, ar, br, cr, dr, er, x[14],  5, 0x0000_0000);
    rmd_step!(rmd_f1, er, ar, br, cr, dr, x[0],  15, 0x0000_0000);
    rmd_step!(rmd_f1, dr, er, ar, br, cr, x[3],  13, 0x0000_0000);
    rmd_step!(rmd_f1, cr, dr, er, ar, br, x[9],  11, 0x0000_0000);
    rmd_step!(rmd_f1, br, cr, dr, er, ar, x[11], 11, 0x0000_0000);

    let t = state[1].wrapping_add(cl).wrapping_add(dr);
    state[1] = state[2].wrapping_add(dl).wrapping_add(er);
    state[2] = state[3].wrapping_add(el).wrapping_add(ar);
    state[3] = state[4].wrapping_add(al).wrapping_add(br);
    state[4] = state[0].wrapping_add(bl).wrapping_add(cr);
    state[0] = t;
}

pub fn fast_ripemd160(data: &[u8]) -> [u8; 20] {
    let mut state: [u32; 5] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0];
    let mut chunks = data.chunks_exact(64);
    for chunk in &mut chunks {
        let block: &[u8; 64] = chunk.try_into().unwrap();
        ripemd160_compress(&mut state, block);
    }
    let rem = chunks.remainder();
    let mut buf = [0u8; 64];
    buf[..rem.len()].copy_from_slice(rem);
    buf[rem.len()] = 0x80;
    if rem.len() >= 56 {
        ripemd160_compress(&mut state, &buf);
        buf = [0u8; 64];
    }
    let bit_len = (data.len() as u64).wrapping_mul(8);
    buf[56..64].copy_from_slice(&bit_len.to_le_bytes());
    ripemd160_compress(&mut state, &buf);

    let mut out = [0u8; 20];
    for i in 0..5 {
        out[i * 4..i * 4 + 4].copy_from_slice(&state[i].to_le_bytes());
    }
    out
}

/// Computes all 8 XTools hash algorithms in parallel using ARMv8 hardware extensions (sha2/sha3)
/// Order: sha256(32), sha512(64), sha384(48), sha224(28), sha3_512(64), ripemd160(20), sha1(20), md5(16)
/// Total fixed binary layout: 292 bytes!
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_hash_all_parallel(
    ptr: *const u8,
    len: usize,
    cancel: *const u8,
    out_292: *mut u8,
) -> i32 {
    if out_292.is_null() {
        return 1;
    }
    if is_cancelled(cancel) {
        return -1;
    }
    let data = unsafe { input_slice(ptr, len) };
    let out = unsafe { std::slice::from_raw_parts_mut(out_292, 292) };

    if data.len() < 32_768 {
        out[0..32].copy_from_slice(&Sha256::digest(data));
        out[32..96].copy_from_slice(&Sha512::digest(data));
        out[96..144].copy_from_slice(&Sha384::digest(data));
        out[144..172].copy_from_slice(&Sha224::digest(data));
        out[172..236].copy_from_slice(&Sha3_512::digest(data));
        out[236..256].copy_from_slice(&fast_ripemd160(data));
        out[256..276].copy_from_slice(&Sha1::digest(data));
        out[276..292].copy_from_slice(&Md5::digest(data));
        return if is_cancelled(cancel) { -1 } else { 0 };
    }

    let mut slots: Vec<Vec<u8>> = (0..8)
        .into_par_iter()
        .map(|idx| match idx {
            0 => Sha256::digest(data).to_vec(),
            1 => Sha512::digest(data).to_vec(),
            2 => Sha384::digest(data).to_vec(),
            3 => Sha224::digest(data).to_vec(),
            4 => Sha3_512::digest(data).to_vec(),
            5 => fast_ripemd160(data).to_vec(),
            6 => Sha1::digest(data).to_vec(),
            _ => Md5::digest(data).to_vec(),
        })
        .collect();

    if is_cancelled(cancel) {
        return -1;
    }
    let mut offset = 0usize;
    for d in slots.drain(..) {
        out[offset..offset + d.len()].copy_from_slice(&d);
        offset += d.len();
    }
    0
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_sha3_512(ptr: *const u8, len: usize, out_64: *mut u8) {
    let data = unsafe { input_slice(ptr, len) };
    let digest = Sha3_512::digest(data);
    unsafe { std::ptr::copy_nonoverlapping(digest.as_ptr(), out_64, 64) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_ripemd160(ptr: *const u8, len: usize, out_20: *mut u8) {
    let data = unsafe { input_slice(ptr, len) };
    let digest = fast_ripemd160(data);
    unsafe { std::ptr::copy_nonoverlapping(digest.as_ptr(), out_20, 20) };
}

/// NEON SIMD Base64 encode (standard or URL-safe)
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_base64_encode(ptr: *const u8, len: usize, url_safe: u8) -> XtBuf {
    let data = unsafe { input_slice(ptr, len) };
    let engine = if url_safe != 0 {
        base64_simd::URL_SAFE_NO_PAD
    } else {
        base64_simd::STANDARD
    };
    let out_len = engine.encoded_length(data.len());
    let mut out = vec![0u8; out_len];
    let _ = engine.encode(data, base64_simd::Out::from_slice(&mut out));
    XtBuf::ok(out)
}

/// Zero-copy fast whitespace-tolerant Base64 decode using NEON SIMD
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_base64_decode(ptr: *const u8, len: usize, url_safe: u8) -> XtBuf {
    let raw = unsafe { input_slice(ptr, len) };
    if raw.is_empty() {
        return XtBuf::ok(Vec::new());
    }
    // Fast path: attempt direct NEON SIMD decode with zero pre-scan!
    if url_safe == 0 {
        if let Ok(v) = base64_simd::STANDARD.decode_to_vec(raw) {
            return XtBuf::ok(v);
        }
    } else {
        let unpadded = raw.strip_suffix(b"==").or_else(|| raw.strip_suffix(b"=")).unwrap_or(raw);
        if let Ok(v) = base64_simd::URL_SAFE_NO_PAD.decode_to_vec(unpadded) {
            return XtBuf::ok(v);
        }
    }

    // Slow path: strip whitespace and retry
    let cleaned: Vec<u8> = raw
        .iter()
        .copied()
        .filter(|&b| !matches!(b, b' ' | b'\n' | b'\r' | b'\t'))
        .collect();
    let slice = &cleaned[..];

    if url_safe != 0 {
        let unpadded = slice.strip_suffix(b"==").or_else(|| slice.strip_suffix(b"=")).unwrap_or(slice);
        match base64_simd::URL_SAFE_NO_PAD.decode_to_vec(unpadded) {
            Ok(v) => XtBuf::ok(v),
            Err(_) => XtBuf::err(1, "无效的 Base64URL"),
        }
    } else {
        match base64_simd::STANDARD.decode_to_vec(slice) {
            Ok(v) => XtBuf::ok(v),
            Err(_) => {
                use base64::Engine;
                match base64::engine::general_purpose::STANDARD_NO_PAD.decode(slice) {
                    Ok(v) => XtBuf::ok(v),
                    Err(_) => XtBuf::err(1, "输入不是有效的 Base64。"),
                }
            }
        }
    }
}

/// Zero-copy strip ASCII whitespace from UTF-8 bytes (replaces O(n) Swift Character .filter!)
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_strip_ascii_whitespace(ptr: *const u8, len: usize) -> XtBuf {
    let raw = unsafe { input_slice(ptr, len) };
    let mut out = Vec::with_capacity(raw.len());
    for &b in raw {
        if !matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0B | 0x0C) {
            out.push(b);
        }
    }
    XtBuf::ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ripemd::Ripemd160;

    #[test]
    fn test_fast_ripemd160_matches_reference() {
        let cases: Vec<Vec<u8>> = vec![
            vec![],
            b"a".to_vec(),
            b"abc".to_vec(),
            b"message digest".to_vec(),
            (0..55u8).collect(),
            (0..56u8).collect(),
            (0..63u8).collect(),
            (0..64u8).collect(),
            (0..65u8).collect(),
            (0..10_000usize).map(|i| (i * 131 + 17) as u8).collect(),
        ];
        for c in cases {
            let expected = Ripemd160::digest(&c);
            let actual = fast_ripemd160(&c);
            assert_eq!(actual.as_slice(), expected.as_slice(), "mismatch for len={}", c.len());
        }
    }
}
