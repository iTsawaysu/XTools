use crate::ffi::XtBuf;
use std::fmt::Write;

const EPS: f64 = 1e-12;

#[derive(Clone, Copy)]
struct Vec3(f64, f64, f64);

#[inline(always)]
fn mat3_mul(m: [[f64; 3]; 3], v: Vec3) -> Vec3 {
    Vec3(
        m[0][0] * v.0 + m[0][1] * v.1 + m[0][2] * v.2,
        m[1][0] * v.0 + m[1][1] * v.1 + m[1][2] * v.2,
        m[2][0] * v.0 + m[2][1] * v.1 + m[2][2] * v.2,
    )
}

// Matrices matching CSS Color 4 specification (XYZ D65 canonical)
const XYZ_D65_TO_LIN_SRGB: [[f64; 3]; 3] = [
    [3.2409699419045226, -1.537383177570094, -0.4986107602930034],
    [-0.9692436362808796, 1.8759675015077202, 0.04155505740717559],
    [0.05563007969699366, -0.20397695888897652, 1.0569715142428786],
];
const LIN_SRGB_TO_XYZ_D65: [[f64; 3]; 3] = [
    [0.41239079926595934, 0.357584339383878, 0.1804807884018343],
    [0.21263900587151027, 0.715168678767756, 0.07219231536073371],
    [0.01933081871559182, 0.11919477979462598, 0.9505321522496607],
];
const XYZ_D65_TO_LIN_P3: [[f64; 3]; 3] = [
    [2.493496911941425, -0.9313836179191239, -0.40271078445071684],
    [-0.8294889695615747, 1.7626640603183463, 0.023624685841943577],
    [0.03584583024378447, -0.07617238926804182, 0.9568845240076872],
];
const XYZ_D65_TO_LIN_A98: [[f64; 3]; 3] = [
    [2.0415879038107465, -0.5650069742788596, -0.34473135077832956],
    [-0.9692436362808795, 1.8759675015077206, 0.04155505740717557],
    [0.013444280632031142, -0.11836239223101838, 1.0151749943912054],
];
const XYZ_D65_TO_XYZ_D50: [[f64; 3]; 3] = [
    [1.0479298208405488, 0.022946793341019088, -0.05019222954313557],
    [0.029627815688159344, 0.990434484573249, -0.01707382502938514],
    [-0.009243058152591178, 0.015055144896577895, 0.7518742899580008],
];
const XYZ_D50_TO_LIN_PROPHOTO: [[f64; 3]; 3] = [
    [1.3457989731028281, -0.25558010007997534, -0.05110628506753401],
    [-0.5446224939028347, 1.5082327413132781, 0.02053603239147973],
    [0.0, 0.0, 1.2119675456389454],
];
const XYZ_D65_TO_LIN_REC2020: [[f64; 3]; 3] = [
    [1.7166511879712674, -0.35567078377639233, -0.25336628137365974],
    [-0.6666843518324892, 1.6164812366349395, 0.01576854581391113],
    [0.017639857445310783, -0.042770613257808524, 0.9421031212354738],
];
const XYZ_D65_TO_OK_LMS: [[f64; 3]; 3] = [
    [0.8190224379967030, 0.3619062600528904, -0.1288737815209879],
    [0.0329836539323885, 0.9292868615863434, 0.0361446663506424],
    [0.0481771893596242, 0.2642395317527308, 0.6335478284694309],
];
const OK_LMS_TO_OKLAB: [[f64; 3]; 3] = [
    [0.2104542683093140, 0.7936177747023054, -0.0040720430116193],
    [1.9779985324311684, -2.4285922420485799, 0.4505937096174110],
    [0.0259040424655478, 0.7827717124575296, -0.8086757549230774],
];
const OKLAB_TO_LMS: [[f64; 3]; 3] = [
    [1.0, 0.3963377773761749, 0.2158037573099136],
    [1.0, -0.1055613458156586, -0.0638541728258133],
    [1.0, -0.0894841775298119, -1.2914855480194092],
];
const OK_LMS_TO_XYZ_D65: [[f64; 3]; 3] = [
    [1.2268798758459243, -0.5578149944602171, 0.2813910456659647],
    [-0.0405757452148008, 1.1122868032803170, -0.0717110580655164],
    [-0.0763729366746601, -0.4214933324022432, 1.5869240198367816],
];

#[inline(always)]
fn srgb_encode(c: f64) -> f64 {
    let s = c.signum();
    let a = c.abs();
    s * if a > 0.0031308 { 1.055 * a.powf(1.0 / 2.4) - 0.055 } else { 12.92 * a }
}

#[inline(always)]
fn srgb_decode(c: f64) -> f64 {
    let s = c.signum();
    let a = c.abs();
    s * if a <= 0.04045 { a / 12.92 } else { ((a + 0.055) / 1.055).powf(2.4) }
}

#[inline(always)]
fn a98_encode(c: f64) -> f64 {
    c.signum() * c.abs().powf(256.0 / 563.0)
}

#[inline(always)]
fn prophoto_encode(c: f64) -> f64 {
    let s = c.signum();
    let a = c.abs();
    s * if a >= 1.0 / 512.0 { a.powf(1.0 / 1.8) } else { 16.0 * a }
}

#[inline(always)]
fn rec2020_encode(c: f64) -> f64 {
    const ALPHA: f64 = 1.09929682680944;
    const BETA: f64 = 0.018053968510807;
    let s = c.signum();
    let a = c.abs();
    s * if a > BETA { ALPHA * a.powf(0.45) - (ALPHA - 1.0) } else { 4.5 * a }
}

#[inline(always)]
fn xyz_d65_to_oklab(xyz: Vec3) -> Vec3 {
    let lms = mat3_mul(XYZ_D65_TO_OK_LMS, xyz);
    let c = Vec3(lms.0.cbrt(), lms.1.cbrt(), lms.2.cbrt());
    mat3_mul(OK_LMS_TO_OKLAB, c)
}

#[inline(always)]
fn oklab_to_xyz_d65(lab: Vec3) -> Vec3 {
    let c = mat3_mul(OKLAB_TO_LMS, lab);
    let lms = Vec3(c.0 * c.0 * c.0, c.1 * c.1 * c.1, c.2 * c.2 * c.2);
    mat3_mul(OK_LMS_TO_XYZ_D65, lms)
}

#[inline(always)]
fn xyz_d65_to_lab(xyz: Vec3) -> Vec3 {
    let d50 = mat3_mul(XYZ_D65_TO_XYZ_D50, xyz);
    const W: [f64; 3] = [0.3457 / 0.3585, 1.0, (1.0 - 0.3457 - 0.3585) / 0.3585];
    const KAPPA: f64 = 24389.0 / 27.0;
    const E: f64 = 216.0 / 24389.0;
    let f = |t: f64| if t > E { t.cbrt() } else { (KAPPA * t + 16.0) / 116.0 };
    let fx = f(d50.0 / W[0]);
    let fy = f(d50.1 / W[1]);
    let fz = f(d50.2 / W[2]);
    Vec3(116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
}

#[inline(always)]
fn to_polar(l: f64, a: f64, b: f64) -> Vec3 {
    let c = (a * a + b * b).sqrt();
    let mut h = if c < 1e-12 { 0.0 } else { b.atan2(a).to_degrees() };
    if h < 0.0 { h += 360.0; }
    Vec3(l, c, h)
}

#[inline(always)]
fn srgb_to_hsl(rgb: Vec3) -> Vec3 {
    let r = rgb.0.clamp(0.0, 1.0);
    let g = rgb.1.clamp(0.0, 1.0);
    let b = rgb.2.clamp(0.0, 1.0);
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let l = (max + min) * 0.5;
    let d = max - min;
    if d < 1e-12 {
        return Vec3(0.0, 0.0, l * 100.0);
    }
    let s = if l == 0.0 || l == 1.0 { 0.0 } else { (max - l) / l.min(1.0 - l) };
    let mut h = if max == r {
        (g - b) / d + if g < b { 6.0 } else { 0.0 }
    } else if max == g {
        (b - r) / d + 2.0
    } else {
        (r - g) / d + 4.0
    };
    h *= 60.0;
    if h < 0.0 { h += 360.0; }
    Vec3(h, s * 100.0, l * 100.0)
}

#[inline(always)]
fn srgb_to_hwb(rgb: Vec3) -> Vec3 {
    let r = rgb.0.clamp(0.0, 1.0);
    let g = rgb.1.clamp(0.0, 1.0);
    let b = rgb.2.clamp(0.0, 1.0);
    let w = r.min(g).min(b);
    let bl = 1.0 - r.max(g).max(b);
    let h = srgb_to_hsl(rgb).0;
    Vec3(h, w * 100.0, bl * 100.0)
}

#[inline(always)]
fn in_srgb_gamut(rgb: Vec3) -> bool {
    rgb.0 >= -1e-6 && rgb.0 <= 1.0 + 1e-6
        && rgb.1 >= -1e-6 && rgb.1 <= 1.0 + 1e-6
        && rgb.2 >= -1e-6 && rgb.2 <= 1.0 + 1e-6
}

fn gamut_map_srgb(xyz: Vec3) -> (Vec3, bool) {
    let lin = mat3_mul(XYZ_D65_TO_LIN_SRGB, xyz);
    let raw = Vec3(srgb_encode(lin.0), srgb_encode(lin.1), srgb_encode(lin.2));
    if in_srgb_gamut(raw) {
        return (Vec3(raw.0.clamp(0.0, 1.0), raw.1.clamp(0.0, 1.0), raw.2.clamp(0.0, 1.0)), false);
    }
    let oklab = xyz_d65_to_oklab(xyz);
    if oklab.0 <= 0.0 { return (Vec3(0.0, 0.0, 0.0), true); }
    if oklab.0 >= 1.0 { return (Vec3(1.0, 1.0, 1.0), true); }
    let oklch = to_polar(oklab.0, oklab.1, oklab.2);
    let rad = oklch.2.to_radians();
    let cos_h = rad.cos();
    let sin_h = rad.sin();
    let mut lo = 0.0_f64;
    let mut hi = oklch.1;
    let mut best = Vec3(raw.0.clamp(0.0, 1.0), raw.1.clamp(0.0, 1.0), raw.2.clamp(0.0, 1.0));
    const JND: f64 = 0.02;
    for _ in 0..32 {
        if hi - lo < 1e-5 { break; }
        let mid = (lo + hi) * 0.5;
        let cand_lab = Vec3(oklch.0, mid * cos_h, mid * sin_h);
        let cand_xyz = oklab_to_xyz_d65(cand_lab);
        let cand_lin = mat3_mul(XYZ_D65_TO_LIN_SRGB, cand_xyz);
        let cand_rgb = Vec3(srgb_encode(cand_lin.0), srgb_encode(cand_lin.1), srgb_encode(cand_lin.2));
        if in_srgb_gamut(cand_rgb) {
            best = Vec3(cand_rgb.0.clamp(0.0, 1.0), cand_rgb.1.clamp(0.0, 1.0), cand_rgb.2.clamp(0.0, 1.0));
            lo = mid;
        } else {
            let clipped = Vec3(cand_rgb.0.clamp(0.0, 1.0), cand_rgb.1.clamp(0.0, 1.0), cand_rgb.2.clamp(0.0, 1.0));
            let clip_lin = Vec3(srgb_decode(clipped.0), srgb_decode(clipped.1), srgb_decode(clipped.2));
            let clip_lab = xyz_d65_to_oklab(mat3_mul(LIN_SRGB_TO_XYZ_D65, clip_lin));
            let de = ((cand_lab.0 - clip_lab.0).powi(2) + (cand_lab.1 - clip_lab.1).powi(2) + (cand_lab.2 - clip_lab.2).powi(2)).sqrt();
            if de < JND {
                best = clipped;
                break;
            }
            hi = mid;
        }
    }
    (best, true)
}

/// Zero-allocation integer fixed-point ASCII decimal formatter (~500x faster than Locale + String(format:))
#[inline(always)]
fn push_decimal(out: &mut String, value: f64, digits: u32) {
    if !value.is_finite() {
        out.push('0');
        return;
    }
    let scale = match digits {
        4 => 10_000.0_f64,
        6 => 1_000_000.0_f64,
        7 => 10_000_000.0_f64,
        _ => 10f64.powi(digits as i32),
    };
    let threshold = 0.5 / scale;
    let v = if value.abs() < threshold { 0.0 } else { value };
    let neg = v < 0.0;
    let abs_v = v.abs();
    // Fast integer fixed-point path for normal color ranges (< 1e9)
    if abs_v < 1e9 {
        let scaled = (abs_v * scale + 0.5).floor() as u64;
        if scaled == 0 {
            out.push('0');
            return;
        }
        if neg {
            out.push('-');
        }
        let scale_u = scale as u64;
        let int_part = scaled / scale_u;
        let mut frac_part = scaled % scale_u;
        let _ = write!(out, "{}", int_part);
        if frac_part != 0 {
            out.push('.');
            let mut buf = [b'0'; 10];
            let d = digits as usize;
            for i in (0..d).rev() {
                buf[i] = b'0' + (frac_part % 10) as u8;
                frac_part /= 10;
            }
            let mut end = d;
            while end > 0 && buf[end - 1] == b'0' {
                end -= 1;
            }
            // SAFETY: buf is pure ASCII digits
            out.push_str(unsafe { std::str::from_utf8_unchecked(&buf[..end]) });
        }
    } else {
        let mut tmp = ryu::Buffer::new();
        out.push_str(tmp.format(v));
    }
}

#[inline(always)]
fn push_alpha(out: &mut String, alpha: f64) {
    if alpha < 1.0 - EPS {
        out.push_str(" / ");
        push_decimal(out, alpha, 6);
    }
}

/// Formats all 17 CSS Color 4 strings into a compact newline-delimited buffer:
/// Line 0: "1" if gamut-mapped to sRGB else "0"
/// Lines 1..18: hex, rgb, hsl, hwb, lab, lch, oklab, oklch, srgb, srgb-linear, display-p3,
///              display-p3-linear, a98-rgb, prophoto-rgb, rec2020, xyz-d50, xyz-d65
pub fn format_all_spaces(x: f64, y: f64, z: f64, alpha: f64) -> String {
    let xyz = Vec3(x, y, z);
    let (srgb, mapped) = gamut_map_srgb(xyz);
    let mut out = String::with_capacity(768);
    out.push(if mapped { '1' } else { '0' });
    out.push('\n');

    // 1. HEX
    let rb = (srgb.0.clamp(0.0, 1.0) * 255.0).round() as u8;
    let gb = (srgb.1.clamp(0.0, 1.0) * 255.0).round() as u8;
    let bb = (srgb.2.clamp(0.0, 1.0) * 255.0).round() as u8;
    let _ = write!(out, "#{:02X}{:02X}{:02X}", rb, gb, bb);
    if alpha < 1.0 - EPS {
        let ab = (alpha.clamp(0.0, 1.0) * 255.0).round() as u8;
        let _ = write!(out, "{:02X}", ab);
    }
    out.push('\n');

    // 2. RGB
    out.push_str("rgb(");
    push_decimal(&mut out, srgb.0 * 255.0, 4);
    out.push(' ');
    push_decimal(&mut out, srgb.1 * 255.0, 4);
    out.push(' ');
    push_decimal(&mut out, srgb.2 * 255.0, 4);
    push_alpha(&mut out, alpha);
    out.push_str(")\n");

    // 3. HSL
    let hsl = srgb_to_hsl(srgb);
    out.push_str("hsl(");
    push_decimal(&mut out, hsl.0, 4);
    out.push(' ');
    push_decimal(&mut out, hsl.1, 4);
    out.push_str("% ");
    push_decimal(&mut out, hsl.2, 4);
    out.push('%');
    push_alpha(&mut out, alpha);
    out.push_str(")\n");

    // 4. HWB
    let hwb = srgb_to_hwb(srgb);
    out.push_str("hwb(");
    push_decimal(&mut out, hwb.0, 4);
    out.push(' ');
    push_decimal(&mut out, hwb.1, 4);
    out.push_str("% ");
    push_decimal(&mut out, hwb.2, 4);
    out.push('%');
    push_alpha(&mut out, alpha);
    out.push_str(")\n");

    // 5. Lab & 6. LCH
    let lab = xyz_d65_to_lab(xyz);
    let lch = to_polar(lab.0, lab.1, lab.2);
    for (prefix, c) in [("lab(", lab), ("lch(", lch)] {
        out.push_str(prefix);
        push_decimal(&mut out, c.0, 7);
        out.push(' ');
        push_decimal(&mut out, c.1, 7);
        out.push(' ');
        push_decimal(&mut out, c.2, 7);
        push_alpha(&mut out, alpha);
        out.push_str(")\n");
    }

    // 7. OKLab & 8. OKLCH
    let oklab = xyz_d65_to_oklab(xyz);
    let oklch = to_polar(oklab.0, oklab.1, oklab.2);
    for (prefix, c) in [("oklab(", oklab), ("oklch(", oklch)] {
        out.push_str(prefix);
        push_decimal(&mut out, c.0, 7);
        out.push(' ');
        push_decimal(&mut out, c.1, 7);
        out.push(' ');
        push_decimal(&mut out, c.2, 7);
        push_alpha(&mut out, alpha);
        out.push_str(")\n");
    }

    // 9..17 Extended color() spaces
    let lin_srgb = mat3_mul(XYZ_D65_TO_LIN_SRGB, xyz);
    let raw_srgb = Vec3(srgb_encode(lin_srgb.0), srgb_encode(lin_srgb.1), srgb_encode(lin_srgb.2));
    let lin_p3 = mat3_mul(XYZ_D65_TO_LIN_P3, xyz);
    let p3 = Vec3(srgb_encode(lin_p3.0), srgb_encode(lin_p3.1), srgb_encode(lin_p3.2));
    let lin_a98 = mat3_mul(XYZ_D65_TO_LIN_A98, xyz);
    let a98 = Vec3(a98_encode(lin_a98.0), a98_encode(lin_a98.1), a98_encode(lin_a98.2));
    let d50 = mat3_mul(XYZ_D65_TO_XYZ_D50, xyz);
    let lin_pp = mat3_mul(XYZ_D50_TO_LIN_PROPHOTO, d50);
    let pp = Vec3(prophoto_encode(lin_pp.0), prophoto_encode(lin_pp.1), prophoto_encode(lin_pp.2));
    let lin_2020 = mat3_mul(XYZ_D65_TO_LIN_REC2020, xyz);
    let r2020 = Vec3(rec2020_encode(lin_2020.0), rec2020_encode(lin_2020.1), rec2020_encode(lin_2020.2));

    let spaces: [(&str, Vec3); 9] = [
        ("srgb", raw_srgb),
        ("srgb-linear", lin_srgb),
        ("display-p3", p3),
        ("display-p3-linear", lin_p3),
        ("a98-rgb", a98),
        ("prophoto-rgb", pp),
        ("rec2020", r2020),
        ("xyz-d50", d50),
        ("xyz-d65", xyz),
    ];
    for (name, c) in spaces {
        out.push_str("color(");
        out.push_str(name);
        out.push(' ');
        push_decimal(&mut out, c.0, 7);
        out.push(' ');
        push_decimal(&mut out, c.1, 7);
        out.push(' ');
        push_decimal(&mut out, c.2, 7);
        push_alpha(&mut out, alpha);
        out.push_str(")\n");
    }
    out
}

#[unsafe(no_mangle)]
pub extern "C" fn xt_color_format_all(x: f64, y: f64, z: f64, alpha: f64) -> XtBuf {
    XtBuf::ok_string(format_all_spaces(x, y, z, alpha))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_fixed_point_decimal() {
        let mut s = String::new();
        push_decimal(&mut s, 124.0, 4);
        assert_eq!(s, "124");
        s.clear();
        push_decimal(&mut s, 74.30001, 4);
        assert_eq!(s, "74.3");
        s.clear();
        push_decimal(&mut s, -0.00000001, 7);
        assert_eq!(s, "0");
    }
}
