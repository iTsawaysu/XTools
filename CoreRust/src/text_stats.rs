use crate::ffi::{input_slice, is_cancelled};
use std::ffi::c_void;
use unicode_segmentation::UnicodeSegmentation;

pub type CancelCallback = Option<unsafe extern "C" fn(*mut c_void) -> u8>;

#[repr(C)]
#[derive(Default, Debug, PartialEq, Eq)]
pub struct XtTextStats {
    pub characters: usize,
    pub non_whitespace: usize,
    pub words: usize,
    pub lines: usize,
    pub sentences: usize,
    pub bytes: usize,
    pub status: i32, // 0 = OK, -1 = cancelled
}

#[inline(always)]
fn check_cancel(cancel: *const u8, cb: CancelCallback, ctx: *mut c_void) -> bool {
    if is_cancelled(cancel) {
        return true;
    }
    if let Some(f) = cb {
        return unsafe { f(ctx) != 0 };
    }
    false
}

#[inline(always)]
fn wc_style_line_count(characters: usize, line_breaks: usize, ends_with_lb: bool) -> usize {
    if characters == 0 {
        return 0;
    }
    if !ends_with_lb {
        return line_breaks + 1;
    }
    if characters == 1 {
        0
    } else {
        line_breaks
    }
}

#[inline]
fn is_english_abbreviation(word: &[u8]) -> bool {
    if word.is_empty() || word.len() > 5 {
        return false;
    }
    let mut lower = [0u8; 5];
    for (i, &b) in word.iter().enumerate() {
        lower[i] = b.to_ascii_lowercase();
    }
    matches!(
        &lower[..word.len()],
        b"mr" | b"mrs" | b"ms" | b"dr" | b"prof" | b"sr" | b"jr" | b"st"
            | b"vs" | b"etc" | b"fig" | b"no" | b"vol" | b"inc" | b"ltd" | b"co"
    )
}

pub fn analyze_text_stats(
    bytes: &[u8],
    cancel: *const u8,
    cb: CancelCallback,
    ctx: *mut c_void,
) -> XtTextStats {
    if check_cancel(cancel, cb, ctx) {
        return XtTextStats { status: -1, ..Default::default() };
    }
    if bytes.is_empty() {
        return XtTextStats::default();
    }

    if let Some(res) = scan_ascii(bytes, cancel, cb, ctx) {
        return res;
    }
    if check_cancel(cancel, cb, ctx) {
        return XtTextStats { status: -1, ..Default::default() };
    }

    let text = match std::str::from_utf8(bytes) {
        Ok(s) => s,
        Err(_) => {
            let owned = String::from_utf8_lossy(bytes);
            return analyze_unicode(&owned, bytes.len(), cancel, cb, ctx);
        }
    };
    analyze_unicode(text, bytes.len(), cancel, cb, ctx)
}

#[inline(always)]
fn is_ascii_ws(b: u8) -> bool {
    b == b' ' || b == b'\t' || (0x0A..=0x0D).contains(&b)
}

// 0 = non-ASCII, 1 = alnum, 2 = horiz ws (' ', '\t'), 3 = line break (0x0A..=0x0D), 4 = printable punct > 0x20, 5 = other ctrl < 0x20
const ASCII_CLASS: [u8; 256] = {
    let mut t = [0u8; 256];
    let mut i = 0usize;
    while i < 128 {
        let b = i as u8;
        t[i] = if b.is_ascii_alphanumeric() {
            1
        } else if b == b' ' || b == b'\t' {
            2
        } else if b >= 0x0A && b <= 0x0D {
            3
        } else if b > 0x20 {
            4
        } else {
            5
        };
        i += 1;
    }
    t
};

fn scan_ascii(
    bytes: &[u8],
    cancel: *const u8,
    cb: CancelCallback,
    ctx: *mut c_void,
) -> Option<XtTextStats> {
    let n = bytes.len();
    let has_cancel = !cancel.is_null() || cb.is_some();
    let mut characters = 0usize;
    let mut non_ws = 0usize;
    let mut line_breaks = 0usize;
    let mut ends_with_lb = false;
    let mut words = 0usize;
    let mut in_word = false;
    let mut word_start = 0usize;
    let mut sentences = 0usize;
    let mut sentence_has_alnum = false;
    let mut i = 0usize;

    while i < n {
        if has_cancel && check_cancel(cancel, cb, ctx) {
            return Some(XtTextStats { status: -1, ..Default::default() });
        }
        let chunk_end = (i + 4096).min(n);
        while i < chunk_end {
            let b = unsafe { *bytes.get_unchecked(i) };
            let cls = unsafe { *ASCII_CLASS.get_unchecked(b as usize) };
            if cls == 1 {
                characters += 1;
                non_ws += 1;
                ends_with_lb = false;
                if !in_word {
                    words += 1;
                    in_word = true;
                    word_start = i;
                }
                sentence_has_alnum = true;
                i += 1;
            } else if cls == 2 {
                characters += 1;
                in_word = false;
                ends_with_lb = false;
                i += 1;
            } else if cls == 4 {
                characters += 1;
                non_ws += 1;
                ends_with_lb = false;
                if in_word {
                    if b == b'\'' {
                        if i > 0
                            && i + 1 < n
                            && bytes[i - 1].is_ascii_alphabetic()
                            && bytes[i + 1].is_ascii_alphabetic()
                        {
                            i += 1;
                            continue;
                        }
                    } else if (b == b'.' || b == b',')
                        && i > 0
                        && i + 1 < n
                        && bytes[i - 1].is_ascii_digit()
                        && bytes[i + 1].is_ascii_digit()
                    {
                        i += 1;
                        continue;
                    }
                }
                let prev_word = if in_word { &bytes[word_start..i] } else { &[][..] };
                in_word = false;

                if (b == b'.' || b == b'!' || b == b'?') && sentence_has_alnum {
                    let mut skip_split = false;
                    if b == b'.' {
                        if i + 1 < n && bytes[i + 1] == b'.' {
                            skip_split = true;
                        } else if i > 0 && bytes[i - 1] == b'.' {
                            let mut k = i + 1;
                            while k < n && (bytes[k] == b' ' || bytes[k] == b'\t') {
                                k += 1;
                            }
                            if k < n && bytes[k].is_ascii_lowercase() {
                                skip_split = true;
                            }
                        } else if is_english_abbreviation(prev_word) {
                            let mut k = i + 1;
                            while k < n && (bytes[k] == b' ' || bytes[k] == b'\t') {
                                k += 1;
                            }
                            if k < n && bytes[k].is_ascii_alphabetic() {
                                skip_split = true;
                            }
                        }
                    }

                    if !skip_split {
                        let next_ends = i + 1 == n
                            || is_ascii_ws(bytes[i + 1])
                            || bytes[i + 1] == b'"'
                            || bytes[i + 1] == b'\''
                            || bytes[i + 1] == b')'
                            || bytes[i + 1] == b']';
                        if next_ends {
                            sentences += 1;
                            sentence_has_alnum = false;
                        }
                    }
                }
                i += 1;
            } else if cls == 3 {
                characters += 1;
                in_word = false;
                line_breaks += 1;
                ends_with_lb = true;
                if sentence_has_alnum {
                    sentences += 1;
                    sentence_has_alnum = false;
                }
                if b == 0x0D && i + 1 < n && bytes[i + 1] == 0x0A {
                    i += 2;
                } else {
                    i += 1;
                }
            } else if cls == 0 {
                return None;
            } else {
                characters += 1;
                in_word = false;
                non_ws += 1;
                ends_with_lb = false;
                i += 1;
            }
        }
    }

    if sentence_has_alnum {
        sentences += 1;
    }

    Some(XtTextStats {
        characters,
        non_whitespace: non_ws,
        words,
        lines: wc_style_line_count(characters, line_breaks, ends_with_lb),
        sentences,
        bytes: n,
        status: 0,
    })
}

#[inline(always)]
fn is_cjk(c: char) -> bool {
    matches!(
        c as u32,
        0x4E00..=0x9FFF
            | 0x3400..=0x4DBF
            | 0x20000..=0x2A6DF
            | 0x2A700..=0x2B73F
            | 0x2B740..=0x2B81F
            | 0x2B820..=0x2CEAF
            | 0xF900..=0xFAFF
            | 0x3040..=0x309F
            | 0x30A0..=0x30FF
            | 0xAC00..=0xD7AF
    )
}

#[inline(always)]
fn is_unicode_line_break(c: char) -> bool {
    matches!(c, '\n' | '\r' | '\u{000B}' | '\u{000C}' | '\u{0085}' | '\u{2028}' | '\u{2029}')
}

fn analyze_unicode(
    text: &str,
    byte_len: usize,
    cancel: *const u8,
    cb: CancelCallback,
    ctx: *mut c_void,
) -> XtTextStats {
    let mut characters = 0usize;
    let mut non_ws = 0usize;
    let mut line_breaks = 0usize;
    let mut ends_with_lb = false;

    let has_cancel = !cancel.is_null() || cb.is_some();
    for (idx, g) in text.graphemes(true).enumerate() {
        if has_cancel && (idx & 4095) == 0 && check_cancel(cancel, cb, ctx) {
            return XtTextStats { status: -1, ..Default::default() };
        }
        characters += 1;
        let gb = g.as_bytes();
        if gb.len() == 1 {
            let b = gb[0];
            if (0x0A..=0x0D).contains(&b) {
                line_breaks += 1;
                ends_with_lb = true;
            } else {
                ends_with_lb = false;
                if b != b' ' && b != b'\t' {
                    non_ws += 1;
                }
            }
        } else if gb == b"\r\n" {
            line_breaks += 1;
            ends_with_lb = true;
        } else {
            let mut it = g.chars();
            let first = it.next();
            let single = it.next().is_none();
            if single && first.is_some_and(is_unicode_line_break) {
                line_breaks += 1;
                ends_with_lb = true;
            } else {
                ends_with_lb = false;
                if first.is_some_and(|c| !c.is_whitespace()) || g.chars().any(|c| !c.is_whitespace()) {
                    non_ws += 1;
                }
            }
        }
    }

    // Standard UAX #29 word boundaries: each CJK ideograph is its own word segment,
    // and Latin/numeric tokens stay grouped as whole words.
    let mut words = 0usize;
    for (idx, seg) in text.split_word_bounds().enumerate() {
        if has_cancel && (idx & 4095) == 0 && check_cancel(cancel, cb, ctx) {
            return XtTextStats { status: -1, ..Default::default() };
        }
        let sb = seg.as_bytes();
        if sb.len() == 1 {
            if sb[0].is_ascii_alphanumeric() {
                words += 1;
            }
        } else if sb[0] < 0x80 && sb[0].is_ascii_alphanumeric() {
            words += 1;
        } else if seg.chars().any(|c| c.is_alphanumeric() || is_cjk(c)) {
            words += 1;
        }
    }

    let mut sentences = 0usize;
    let mut has_sent_alnum = false;
    let bytes = text.as_bytes();
    let mut prev_ascii_word_start: Option<usize> = None;
    for (idx, (byte_pos, c)) in text.char_indices().enumerate() {
        if (idx & 8191) == 0 && check_cancel(cancel, cb, ctx) {
            return XtTextStats { status: -1, ..Default::default() };
        }
        if c.is_ascii_alphabetic() {
            if prev_ascii_word_start.is_none() {
                prev_ascii_word_start = Some(byte_pos);
            }
            has_sent_alnum = true;
        } else if c.is_alphanumeric() || is_cjk(c) {
            prev_ascii_word_start = None;
            has_sent_alnum = true;
        } else if is_unicode_line_break(c) {
            prev_ascii_word_start = None;
            if has_sent_alnum {
                sentences += 1;
                has_sent_alnum = false;
            }
        } else if matches!(c, '。' | '！' | '？' | '!' | '?') {
            prev_ascii_word_start = None;
            if has_sent_alnum {
                sentences += 1;
                has_sent_alnum = false;
            }
        } else if c == '.' {
            let abbr = prev_ascii_word_start
                .map(|s| is_english_abbreviation(&bytes[s..byte_pos]))
                .unwrap_or(false);
            prev_ascii_word_start = None;
            if has_sent_alnum {
                let next_byte = bytes.get(byte_pos + 1).copied();
                let is_decimal = byte_pos > 0
                    && bytes[byte_pos - 1].is_ascii_digit()
                    && next_byte.is_some_and(|b| b.is_ascii_digit());
                let is_ellipsis_mid = next_byte == Some(b'.');
                if !is_decimal && !is_ellipsis_mid && !abbr {
                    let mut skip = false;
                    if byte_pos > 0 && bytes[byte_pos - 1] == b'.' {
                        let mut k = byte_pos + 1;
                        while k < bytes.len() && (bytes[k] == b' ' || bytes[k] == b'\t') {
                            k += 1;
                        }
                        if k < bytes.len() && bytes[k].is_ascii_lowercase() {
                            skip = true;
                        }
                    }
                    if !skip {
                        sentences += 1;
                        has_sent_alnum = false;
                    }
                }
            }
        } else {
            prev_ascii_word_start = None;
        }
    }
    if has_sent_alnum {
        sentences += 1;
    }

    XtTextStats {
        characters,
        non_whitespace: non_ws,
        words,
        lines: wc_style_line_count(characters, line_breaks, ends_with_lb),
        sentences,
        bytes: byte_len,
        status: 0,
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_text_stats(
    ptr: *const u8,
    len: usize,
    cancel: *const u8,
) -> XtTextStats {
    let bytes = unsafe { input_slice(ptr, len) };
    analyze_text_stats(bytes, cancel, None, std::ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_text_stats_cancellable(
    ptr: *const u8,
    len: usize,
    cancel_cb: CancelCallback,
    ctx: *mut c_void,
) -> XtTextStats {
    let bytes = unsafe { input_slice(ptr, len) };
    analyze_text_stats(bytes, std::ptr::null(), cancel_cb, ctx)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_hello_shijie() {
        let s = "Hi world\n你好！";
        let st = analyze_text_stats(s.as_bytes(), std::ptr::null(), None, std::ptr::null_mut());
        assert_eq!(st.characters, 12);
        assert_eq!(st.non_whitespace, 10);
        assert_eq!(st.words, 4);
        assert_eq!(st.lines, 2);
        assert_eq!(st.sentences, 2);
        assert_eq!(st.bytes, 18);
    }

    #[test]
    fn test_sentences_and_lines_edge_cases() {
        assert_eq!(analyze_text_stats(b"\n", std::ptr::null(), None, std::ptr::null_mut()).lines, 0);
        assert_eq!(analyze_text_stats(b"\n\n", std::ptr::null(), None, std::ptr::null_mut()).lines, 2);
        assert_eq!(analyze_text_stats(b"a\n", std::ptr::null(), None, std::ptr::null_mut()).lines, 1);
        assert_eq!(analyze_text_stats(b"Mr. Smith went home. It was late.", std::ptr::null(), None, std::ptr::null_mut()).sentences, 2);
        assert_eq!(analyze_text_stats(b"Hi... there", std::ptr::null(), None, std::ptr::null_mut()).sentences, 1);
        assert_eq!(analyze_text_stats(b"1. a", std::ptr::null(), None, std::ptr::null_mut()).sentences, 2);
        assert_eq!(analyze_text_stats(b"Hello\x0Bworld", std::ptr::null(), None, std::ptr::null_mut()).sentences, 2);
    }
}
