use fast_image_resize::images::{Image, ImageRef};
use fast_image_resize::{FilterType, PixelType, ResizeAlg, ResizeOptions, Resizer};

/// ARM NEON SIMD Lanczos3 RGBA8 resize (~4-8x faster than CGContext sequential scaling)
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_image_resize_rgba8(
    src_ptr: *const u8,
    src_w: u32,
    src_h: u32,
    dst_ptr: *mut u8,
    dst_w: u32,
    dst_h: u32,
) -> i32 {
    if src_ptr.is_null() || dst_ptr.is_null() || src_w == 0 || src_h == 0 || dst_w == 0 || dst_h == 0 {
        return 1;
    }
    let Some(src_len) = (src_w as usize).checked_mul(src_h as usize).and_then(|n| n.checked_mul(4)) else {
        return 1;
    };
    let Some(dst_len) = (dst_w as usize).checked_mul(dst_h as usize).and_then(|n| n.checked_mul(4)) else {
        return 1;
    };
    let src_slice = unsafe { std::slice::from_raw_parts(src_ptr, src_len) };
    let dst_slice = unsafe { std::slice::from_raw_parts_mut(dst_ptr, dst_len) };

    let Ok(src_img) = ImageRef::new(src_w, src_h, src_slice, PixelType::U8x4) else {
        return 2;
    };
    let mut dst_img = Image::new(dst_w, dst_h, PixelType::U8x4);
    let mut resizer = Resizer::new();
    let opts = ResizeOptions::new().resize_alg(ResizeAlg::Convolution(FilterType::Lanczos3));
    if resizer.resize(&src_img, &mut dst_img, Some(&opts)).is_err() {
        return 3;
    }
    dst_slice.copy_from_slice(dst_img.buffer());
    0
}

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
