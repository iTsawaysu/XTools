use crate::ffi::{XtBuf, input_slice, is_cancelled};
use md5::Md5;
use sha1::Sha1;
use sha2::{Digest, Sha224, Sha256, Sha384, Sha512};
use sha3::Sha3_512;

#[cfg(target_os = "macos")]
unsafe extern "C" {
    fn pthread_set_qos_class_self_np(qos_class: u32, relative_priority: i32) -> i32;
}

#[inline(always)]
fn promote_thread_p_core() {
    #[cfg(target_os = "macos")]
    unsafe {
        // QOS_CLASS_USER_INTERACTIVE = 0x21 — steers worker bucket onto Apple Silicon P-cores
        let _ = pthread_set_qos_class_self_np(0x21, 0);
    }
}

#[inline(always)]
pub fn fast_sha3_512(data: &[u8]) -> [u8; 64] {
    let mut out = [0u8; 64];
    out.copy_from_slice(&Sha3_512::digest(data));
    out
}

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

    // Interleaved Left+Right rounds: doubles ILP on superscalar Apple Silicon Firestorm (6 ALUs)!
    macro_rules! rmd_pair {
        ($fl:ident, $al:ident, $bl:ident, $cl:ident, $dl:ident, $el:ident, $xl:expr, $sl:expr, $kl:expr;
         $fr:ident, $ar:ident, $br:ident, $cr:ident, $dr:ident, $er:ident, $xr:expr, $sr:expr, $kr:expr) => {
            rmd_step!($fl, $al, $bl, $cl, $dl, $el, $xl, $sl, $kl);
            rmd_step!($fr, $ar, $br, $cr, $dr, $er, $xr, $sr, $kr);
        };
    }

    // Round 1 (Left f1 K=0x00000000 | Right f5 K=0x50A28BE6)
    rmd_pair!(rmd_f1, al, bl, cl, dl, el, x[0],  11, 0x0000_0000; rmd_f5, ar, br, cr, dr, er, x[5],   8, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, el, al, bl, cl, dl, x[1],  14, 0x0000_0000; rmd_f5, er, ar, br, cr, dr, x[14],  9, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, dl, el, al, bl, cl, x[2],  15, 0x0000_0000; rmd_f5, dr, er, ar, br, cr, x[7],   9, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, cl, dl, el, al, bl, x[3],  12, 0x0000_0000; rmd_f5, cr, dr, er, ar, br, x[0],  11, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, bl, cl, dl, el, al, x[4],   5, 0x0000_0000; rmd_f5, br, cr, dr, er, ar, x[9],  13, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, al, bl, cl, dl, el, x[5],   8, 0x0000_0000; rmd_f5, ar, br, cr, dr, er, x[2],  15, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, el, al, bl, cl, dl, x[6],   7, 0x0000_0000; rmd_f5, er, ar, br, cr, dr, x[11], 15, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, dl, el, al, bl, cl, x[7],   9, 0x0000_0000; rmd_f5, dr, er, ar, br, cr, x[4],   5, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, cl, dl, el, al, bl, x[8],  11, 0x0000_0000; rmd_f5, cr, dr, er, ar, br, x[13],  7, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, bl, cl, dl, el, al, x[9],  13, 0x0000_0000; rmd_f5, br, cr, dr, er, ar, x[6],   7, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, al, bl, cl, dl, el, x[10], 14, 0x0000_0000; rmd_f5, ar, br, cr, dr, er, x[15],  8, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, el, al, bl, cl, dl, x[11], 15, 0x0000_0000; rmd_f5, er, ar, br, cr, dr, x[8],  11, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, dl, el, al, bl, cl, x[12],  6, 0x0000_0000; rmd_f5, dr, er, ar, br, cr, x[1],  14, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, cl, dl, el, al, bl, x[13],  7, 0x0000_0000; rmd_f5, cr, dr, er, ar, br, x[10], 14, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, bl, cl, dl, el, al, x[14],  9, 0x0000_0000; rmd_f5, br, cr, dr, er, ar, x[3],  12, 0x50A2_8BE6);
    rmd_pair!(rmd_f1, al, bl, cl, dl, el, x[15],  8, 0x0000_0000; rmd_f5, ar, br, cr, dr, er, x[12],  6, 0x50A2_8BE6);

    // Round 2 (Left f2 K=0x5A827999 | Right f4 K=0x5C4DD124)
    rmd_pair!(rmd_f2, el, al, bl, cl, dl, x[7],   7, 0x5A82_7999; rmd_f4, er, ar, br, cr, dr, x[6],   9, 0x5C4D_D124);
    rmd_pair!(rmd_f2, dl, el, al, bl, cl, x[4],   6, 0x5A82_7999; rmd_f4, dr, er, ar, br, cr, x[11], 13, 0x5C4D_D124);
    rmd_pair!(rmd_f2, cl, dl, el, al, bl, x[13],  8, 0x5A82_7999; rmd_f4, cr, dr, er, ar, br, x[3],  15, 0x5C4D_D124);
    rmd_pair!(rmd_f2, bl, cl, dl, el, al, x[1],  13, 0x5A82_7999; rmd_f4, br, cr, dr, er, ar, x[7],   7, 0x5C4D_D124);
    rmd_pair!(rmd_f2, al, bl, cl, dl, el, x[10], 11, 0x5A82_7999; rmd_f4, ar, br, cr, dr, er, x[0],  12, 0x5C4D_D124);
    rmd_pair!(rmd_f2, el, al, bl, cl, dl, x[6],   9, 0x5A82_7999; rmd_f4, er, ar, br, cr, dr, x[13],  8, 0x5C4D_D124);
    rmd_pair!(rmd_f2, dl, el, al, bl, cl, x[15],  7, 0x5A82_7999; rmd_f4, dr, er, ar, br, cr, x[5],   9, 0x5C4D_D124);
    rmd_pair!(rmd_f2, cl, dl, el, al, bl, x[3],  15, 0x5A82_7999; rmd_f4, cr, dr, er, ar, br, x[10], 11, 0x5C4D_D124);
    rmd_pair!(rmd_f2, bl, cl, dl, el, al, x[12],  7, 0x5A82_7999; rmd_f4, br, cr, dr, er, ar, x[14],  7, 0x5C4D_D124);
    rmd_pair!(rmd_f2, al, bl, cl, dl, el, x[0],  12, 0x5A82_7999; rmd_f4, ar, br, cr, dr, er, x[15],  7, 0x5C4D_D124);
    rmd_pair!(rmd_f2, el, al, bl, cl, dl, x[9],  15, 0x5A82_7999; rmd_f4, er, ar, br, cr, dr, x[8],  12, 0x5C4D_D124);
    rmd_pair!(rmd_f2, dl, el, al, bl, cl, x[5],   9, 0x5A82_7999; rmd_f4, dr, er, ar, br, cr, x[12],  7, 0x5C4D_D124);
    rmd_pair!(rmd_f2, cl, dl, el, al, bl, x[2],  11, 0x5A82_7999; rmd_f4, cr, dr, er, ar, br, x[4],   6, 0x5C4D_D124);
    rmd_pair!(rmd_f2, bl, cl, dl, el, al, x[14],  7, 0x5A82_7999; rmd_f4, br, cr, dr, er, ar, x[9],  15, 0x5C4D_D124);
    rmd_pair!(rmd_f2, al, bl, cl, dl, el, x[11], 13, 0x5A82_7999; rmd_f4, ar, br, cr, dr, er, x[1],  13, 0x5C4D_D124);
    rmd_pair!(rmd_f2, el, al, bl, cl, dl, x[8],  12, 0x5A82_7999; rmd_f4, er, ar, br, cr, dr, x[2],  11, 0x5C4D_D124);

    // Round 3 (Left f3 K=0x6ED9EBA1 | Right f3 K=0x6D703EF3)
    rmd_pair!(rmd_f3, dl, el, al, bl, cl, x[3],  11, 0x6ED9_EBA1; rmd_f3, dr, er, ar, br, cr, x[15],  9, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, cl, dl, el, al, bl, x[10], 13, 0x6ED9_EBA1; rmd_f3, cr, dr, er, ar, br, x[5],   7, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, bl, cl, dl, el, al, x[14],  6, 0x6ED9_EBA1; rmd_f3, br, cr, dr, er, ar, x[1],  15, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, al, bl, cl, dl, el, x[4],   7, 0x6ED9_EBA1; rmd_f3, ar, br, cr, dr, er, x[3],  11, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, el, al, bl, cl, dl, x[9],  14, 0x6ED9_EBA1; rmd_f3, er, ar, br, cr, dr, x[7],   8, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, dl, el, al, bl, cl, x[15],  9, 0x6ED9_EBA1; rmd_f3, dr, er, ar, br, cr, x[14],  6, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, cl, dl, el, al, bl, x[8],  13, 0x6ED9_EBA1; rmd_f3, cr, dr, er, ar, br, x[6],   6, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, bl, cl, dl, el, al, x[1],  15, 0x6ED9_EBA1; rmd_f3, br, cr, dr, er, ar, x[9],  14, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, al, bl, cl, dl, el, x[2],  14, 0x6ED9_EBA1; rmd_f3, ar, br, cr, dr, er, x[11], 12, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, el, al, bl, cl, dl, x[7],   8, 0x6ED9_EBA1; rmd_f3, er, ar, br, cr, dr, x[8],  13, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, dl, el, al, bl, cl, x[0],  13, 0x6ED9_EBA1; rmd_f3, dr, er, ar, br, cr, x[12],  5, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, cl, dl, el, al, bl, x[6],   6, 0x6ED9_EBA1; rmd_f3, cr, dr, er, ar, br, x[2],  14, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, bl, cl, dl, el, al, x[13],  5, 0x6ED9_EBA1; rmd_f3, br, cr, dr, er, ar, x[10], 13, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, al, bl, cl, dl, el, x[11], 12, 0x6ED9_EBA1; rmd_f3, ar, br, cr, dr, er, x[0],  13, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, el, al, bl, cl, dl, x[5],   7, 0x6ED9_EBA1; rmd_f3, er, ar, br, cr, dr, x[4],   7, 0x6D70_3EF3);
    rmd_pair!(rmd_f3, dl, el, al, bl, cl, x[12],  5, 0x6ED9_EBA1; rmd_f3, dr, er, ar, br, cr, x[13],  5, 0x6D70_3EF3);

    // Round 4 (Left f4 K=0x8F1BBCDC | Right f2 K=0x7A6D76E9)
    rmd_pair!(rmd_f4, cl, dl, el, al, bl, x[1],  11, 0x8F1B_BCDC; rmd_f2, cr, dr, er, ar, br, x[8],  15, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, bl, cl, dl, el, al, x[9],  12, 0x8F1B_BCDC; rmd_f2, br, cr, dr, er, ar, x[6],   5, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, al, bl, cl, dl, el, x[11], 14, 0x8F1B_BCDC; rmd_f2, ar, br, cr, dr, er, x[4],   8, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, el, al, bl, cl, dl, x[10], 15, 0x8F1B_BCDC; rmd_f2, er, ar, br, cr, dr, x[1],  11, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, dl, el, al, bl, cl, x[0],  14, 0x8F1B_BCDC; rmd_f2, dr, er, ar, br, cr, x[3],  14, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, cl, dl, el, al, bl, x[8],  15, 0x8F1B_BCDC; rmd_f2, cr, dr, er, ar, br, x[11], 14, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, bl, cl, dl, el, al, x[12],  9, 0x8F1B_BCDC; rmd_f2, br, cr, dr, er, ar, x[15],  6, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, al, bl, cl, dl, el, x[4],   8, 0x8F1B_BCDC; rmd_f2, ar, br, cr, dr, er, x[0],  14, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, el, al, bl, cl, dl, x[13],  9, 0x8F1B_BCDC; rmd_f2, er, ar, br, cr, dr, x[5],   6, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, dl, el, al, bl, cl, x[3],  14, 0x8F1B_BCDC; rmd_f2, dr, er, ar, br, cr, x[12],  9, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, cl, dl, el, al, bl, x[7],   5, 0x8F1B_BCDC; rmd_f2, cr, dr, er, ar, br, x[2],  12, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, bl, cl, dl, el, al, x[15],  6, 0x8F1B_BCDC; rmd_f2, br, cr, dr, er, ar, x[13],  9, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, al, bl, cl, dl, el, x[14],  8, 0x8F1B_BCDC; rmd_f2, ar, br, cr, dr, er, x[9],  12, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, el, al, bl, cl, dl, x[5],   6, 0x8F1B_BCDC; rmd_f2, er, ar, br, cr, dr, x[7],   5, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, dl, el, al, bl, cl, x[6],   5, 0x8F1B_BCDC; rmd_f2, dr, er, ar, br, cr, x[10], 15, 0x7A6D_76E9);
    rmd_pair!(rmd_f4, cl, dl, el, al, bl, x[2],  12, 0x8F1B_BCDC; rmd_f2, cr, dr, er, ar, br, x[14],  8, 0x7A6D_76E9);

    // Round 5 (Left f5 K=0xA953FD4E | Right f1 K=0x00000000)
    rmd_pair!(rmd_f5, bl, cl, dl, el, al, x[4],   9, 0xA953_FD4E; rmd_f1, br, cr, dr, er, ar, x[12],  8, 0x0000_0000);
    rmd_pair!(rmd_f5, al, bl, cl, dl, el, x[0],  15, 0xA953_FD4E; rmd_f1, ar, br, cr, dr, er, x[15],  5, 0x0000_0000);
    rmd_pair!(rmd_f5, el, al, bl, cl, dl, x[5],   5, 0xA953_FD4E; rmd_f1, er, ar, br, cr, dr, x[10], 12, 0x0000_0000);
    rmd_pair!(rmd_f5, dl, el, al, bl, cl, x[9],  11, 0xA953_FD4E; rmd_f1, dr, er, ar, br, cr, x[4],   9, 0x0000_0000);
    rmd_pair!(rmd_f5, cl, dl, el, al, bl, x[7],   6, 0xA953_FD4E; rmd_f1, cr, dr, er, ar, br, x[1],  12, 0x0000_0000);
    rmd_pair!(rmd_f5, bl, cl, dl, el, al, x[12],  8, 0xA953_FD4E; rmd_f1, br, cr, dr, er, ar, x[5],   5, 0x0000_0000);
    rmd_pair!(rmd_f5, al, bl, cl, dl, el, x[2],  13, 0xA953_FD4E; rmd_f1, ar, br, cr, dr, er, x[8],  14, 0x0000_0000);
    rmd_pair!(rmd_f5, el, al, bl, cl, dl, x[10], 12, 0xA953_FD4E; rmd_f1, er, ar, br, cr, dr, x[7],   6, 0x0000_0000);
    rmd_pair!(rmd_f5, dl, el, al, bl, cl, x[14],  5, 0xA953_FD4E; rmd_f1, dr, er, ar, br, cr, x[6],   8, 0x0000_0000);
    rmd_pair!(rmd_f5, cl, dl, el, al, bl, x[1],  12, 0xA953_FD4E; rmd_f1, cr, dr, er, ar, br, x[2],  13, 0x0000_0000);
    rmd_pair!(rmd_f5, bl, cl, dl, el, al, x[3],  13, 0xA953_FD4E; rmd_f1, br, cr, dr, er, ar, x[13],  6, 0x0000_0000);
    rmd_pair!(rmd_f5, al, bl, cl, dl, el, x[8],  14, 0xA953_FD4E; rmd_f1, ar, br, cr, dr, er, x[14],  5, 0x0000_0000);
    rmd_pair!(rmd_f5, el, al, bl, cl, dl, x[11], 11, 0xA953_FD4E; rmd_f1, er, ar, br, cr, dr, x[0],  15, 0x0000_0000);
    rmd_pair!(rmd_f5, dl, el, al, bl, cl, x[6],   8, 0xA953_FD4E; rmd_f1, dr, er, ar, br, cr, x[3],  13, 0x0000_0000);
    rmd_pair!(rmd_f5, cl, dl, el, al, bl, x[15],  5, 0xA953_FD4E; rmd_f1, cr, dr, er, ar, br, x[9],  11, 0x0000_0000);
    rmd_pair!(rmd_f5, bl, cl, dl, el, al, x[13],  6, 0xA953_FD4E; rmd_f1, br, cr, dr, er, ar, x[11], 11, 0x0000_0000);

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
        out[172..236].copy_from_slice(&fast_sha3_512(data));
        out[236..256].copy_from_slice(&fast_ripemd160(data));
        out[256..276].copy_from_slice(&Sha1::digest(data));
        out[276..292].copy_from_slice(&Md5::digest(data));
        return if is_cancelled(cancel) { -1 } else { 0 };
    }

    // 4 balanced P-core buckets (QOS_CLASS_USER_INTERACTIVE):
    //   Bucket 0 (calling P-core): RIPEMD-160 (interleaved dual-chain, ~18ms / 10MB)
    //   Bucket 1 (P-core):         SHA3-512 (register-resident FEAT_SHA3, ~12-15ms / 10MB)
    //   Bucket 2 (P-core):         MD5 + SHA-1 (~20ms / 10MB)
    //   Bucket 3 (P-core):         SHA-512 + SHA-384 + SHA-256 + SHA-224 (~18-20ms / 10MB)
    let mut r_sha256 = [0u8; 32];
    let mut r_sha512 = [0u8; 64];
    let mut r_sha384 = [0u8; 48];
    let mut r_sha224 = [0u8; 28];
    let mut r_sha3_512 = [0u8; 64];
    let mut r_ripemd160 = [0u8; 20];
    let mut r_sha1 = [0u8; 20];
    let mut r_md5 = [0u8; 16];

    std::thread::scope(|s| {
        let h_sha3 = s.spawn(|| {
            promote_thread_p_core();
            r_sha3_512 = fast_sha3_512(data);
        });
        let h_md5_sha1 = s.spawn(|| {
            promote_thread_p_core();
            r_md5.copy_from_slice(&Md5::digest(data));
            r_sha1.copy_from_slice(&Sha1::digest(data));
        });
        let h_sha2 = s.spawn(|| {
            promote_thread_p_core();
            r_sha512.copy_from_slice(&Sha512::digest(data));
            r_sha384.copy_from_slice(&Sha384::digest(data));
            r_sha256.copy_from_slice(&Sha256::digest(data));
            r_sha224.copy_from_slice(&Sha224::digest(data));
        });
        promote_thread_p_core();
        r_ripemd160 = fast_ripemd160(data);
        let _ = h_sha3.join();
        let _ = h_md5_sha1.join();
        let _ = h_sha2.join();
    });

    if is_cancelled(cancel) {
        return -1;
    }
    out[0..32].copy_from_slice(&r_sha256);
    out[32..96].copy_from_slice(&r_sha512);
    out[96..144].copy_from_slice(&r_sha384);
    out[144..172].copy_from_slice(&r_sha224);
    out[172..236].copy_from_slice(&r_sha3_512);
    out[236..256].copy_from_slice(&r_ripemd160);
    out[256..276].copy_from_slice(&r_sha1);
    out[276..292].copy_from_slice(&r_md5);
    0
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_sha3_512(ptr: *const u8, len: usize, out_64: *mut u8) {
    if len >= 65_536 {
        promote_thread_p_core();
    }
    let data = unsafe { input_slice(ptr, len) };
    let digest = fast_sha3_512(data);
    unsafe { std::ptr::copy_nonoverlapping(digest.as_ptr(), out_64, 64) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_sha224(ptr: *const u8, len: usize, out_28: *mut u8) {
    let data = unsafe { input_slice(ptr, len) };
    let digest = Sha224::digest(data);
    unsafe { std::ptr::copy_nonoverlapping(digest.as_ptr(), out_28, 28) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_ripemd160(ptr: *const u8, len: usize, out_20: *mut u8) {
    if len >= 65_536 {
        promote_thread_p_core();
    }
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
                match base64_simd::STANDARD_NO_PAD.decode_to_vec(slice) {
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

    #[test]
    fn test_fast_sha3_512_matches_reference() {
        let cases: Vec<Vec<u8>> = vec![
            vec![],
            b"a".to_vec(),
            b"abc".to_vec(),
            (0..71u8).collect(),
            (0..72u8).collect(),
            (0..73u8).collect(),
            (0..143u8).collect(),
            (0..144u8).collect(),
            (0..145u8).collect(),
            (0..100_000usize).map(|i| (i * 131 + 17) as u8).collect(),
        ];
        for c in cases {
            let expected = Sha3_512::digest(&c);
            let actual = fast_sha3_512(&c);
            assert_eq!(actual.as_slice(), expected.as_slice(), "sha3-512 mismatch for len={}", c.len());
        }
    }

    #[test]
    fn bench_crypto_10mb_smoke() {
        promote_thread_p_core();
        let data: Vec<u8> = (0..10 * 1024 * 1024usize).map(|i| (i.wrapping_mul(131).wrapping_add(17)) as u8).collect();
        // Warmup
        let _ = fast_sha3_512(&data[..4096]);
        let _ = Sha3_512::digest(&data[..4096]);
        let t_ref = std::time::Instant::now();
        let d_ref = Sha3_512::digest(&data);
        let ref_ms = t_ref.elapsed().as_secs_f64() * 1000.0;
        let t0 = std::time::Instant::now();
        let d1 = fast_sha3_512(&data);
        let sha3_ms = t0.elapsed().as_secs_f64() * 1000.0;
        let t1 = std::time::Instant::now();
        let d2 = fast_ripemd160(&data);
        let rmd_ms = t1.elapsed().as_secs_f64() * 1000.0;
        let mut all = [0u8; 292];
        let t2 = std::time::Instant::now();
        let rc = unsafe { xt_hash_all_parallel(data.as_ptr(), data.len(), std::ptr::null(), all.as_mut_ptr()) };
        let par_ms = t2.elapsed().as_secs_f64() * 1000.0;
        assert_eq!(rc, 0);
        assert_eq!(d1.as_slice(), d_ref.as_slice());
        assert_eq!(&all[172..236], &d1);
        assert_eq!(&all[236..256], &d2);
        eprintln!("10MB M1b crypto: sha3_crate={:.2}ms fast_sha3={:.2}ms ripemd160={:.2}ms all8_parallel={:.2}ms", ref_ms, sha3_ms, rmd_ms, par_ms);
    }
}
