/// Fast SIMD-vectorizable RGBA8 alpha transparency scan:
/// returns 0 if all pixels have alpha == 255 (fully opaque), 1 if any pixel has alpha < 255
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_image_has_transparency_rgba8(ptr: *const u8, pixel_count: usize, alpha_offset: u8) -> i32 {
    if ptr.is_null() || pixel_count == 0 || alpha_offset >= 4 {
        return 0;
    }
    let Some(byte_len) = pixel_count.checked_mul(4) else {
        return 0;
    };
    let bytes = unsafe { std::slice::from_raw_parts(ptr, byte_len) };
    let off = alpha_offset as usize;
    let mut i = off;
    let n = bytes.len();
    // Unrolled 8-pixel scan for auto-vectorization on Apple Silicon NEON
    while i + 32 <= n {
        let m = bytes[i]
            & bytes[i + 4]
            & bytes[i + 8]
            & bytes[i + 12]
            & bytes[i + 16]
            & bytes[i + 20]
            & bytes[i + 24]
            & bytes[i + 28];
        if m != 255 {
            return 1;
        }
        i += 32;
    }
    while i < n {
        if bytes[i] != 255 {
            return 1;
        }
        i += 4;
    }
    0
}

/// Fast BT.709 integer fixed-point RGBA8 grayscale conversion in-place or out-of-place
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_image_grayscale_rgba8(src_ptr: *const u8, dst_ptr: *mut u8, pixel_count: usize) {
    if src_ptr.is_null() || dst_ptr.is_null() || pixel_count == 0 {
        return;
    }
    let Some(byte_len) = pixel_count.checked_mul(4) else {
        return;
    };
    let src = unsafe { std::slice::from_raw_parts(src_ptr, byte_len) };
    let dst = unsafe { std::slice::from_raw_parts_mut(dst_ptr, byte_len) };
    for (s, d) in src.chunks_exact(4).zip(dst.chunks_exact_mut(4)) {
        // Rec. 709 luma: 0.2126 R + 0.7152 G + 0.0722 B (scaled by 65536)
        let y = ((13933u32 * s[0] as u32 + 46871u32 * s[1] as u32 + 4732u32 * s[2] as u32 + 32768) >> 16) as u8;
        d[0] = y;
        d[1] = y;
        d[2] = y;
        d[3] = s[3];
    }
}
