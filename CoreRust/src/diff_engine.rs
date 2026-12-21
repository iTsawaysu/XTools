use crate::ffi::{XtBuf, input_slice, is_cancelled};
use imara_diff::intern::{InternedInput, TokenSource};
use imara_diff::{Algorithm, diff};
use std::ops::Range;

struct LineSource<'a> {
    lines: Vec<&'a str>,
    normalized: Option<Vec<String>>,
}

impl<'a> LineSource<'a> {
    fn new(text: &'a str, ignore_ws: bool, ignore_case: bool) -> Self {
        let lines = split_lines_preserve(text);
        let normalized = if ignore_ws || ignore_case {
            Some(
                lines
                    .iter()
                    .map(|l| normalize_line(l, ignore_ws, ignore_case))
                    .collect(),
            )
        } else {
            None
        };
        Self { lines, normalized }
    }
}

fn split_lines_preserve(text: &str) -> Vec<&str> {
    if text.is_empty() {
        return Vec::new();
    }
    let bytes = text.as_bytes();
    let mut lines = Vec::with_capacity(bytes.len() / 48 + 1);
    let mut start = 0usize;
    let n = bytes.len();
    let mut i = 0usize;
    while i < n {
        if bytes[i] == b'\n' {
            let end = if i > start && bytes[i - 1] == b'\r' { i - 1 } else { i };
            lines.push(&text[start..end]);
            start = i + 1;
        }
        i += 1;
    }
    if start < n {
        lines.push(&text[start..n]);
    } else if bytes.last() == Some(&b'\n') {
        lines.push("");
    }
    lines
}

fn normalize_line(line: &str, ignore_ws: bool, ignore_case: bool) -> String {
    let mut out = String::with_capacity(line.len());
    if ignore_ws {
        let mut prev_ws = true;
        for c in line.chars() {
            if c.is_whitespace() {
                if !prev_ws {
                    out.push(' ');
                    prev_ws = true;
                }
            } else {
                if ignore_case {
                    for lc in c.to_lowercase() {
                        out.push(lc);
                    }
                } else {
                    out.push(c);
                }
                prev_ws = false;
            }
        }
        if out.ends_with(' ') {
            out.pop();
        }
    } else if ignore_case {
        out = line.to_lowercase();
    } else {
        out.push_str(line);
    }
    out
}

struct StrSliceSource<'a>(&'a [&'a str]);
impl<'a> TokenSource for StrSliceSource<'a> {
    type Token = &'a str;
    type Tokenizer = std::iter::Copied<std::slice::Iter<'a, &'a str>>;
    fn tokenize(&self) -> Self::Tokenizer {
        self.0.iter().copied()
    }
    fn estimate_tokens(&self) -> u32 {
        self.0.len() as u32
    }
}

struct OwnedSliceSource<'a>(&'a [String]);
impl<'a> TokenSource for OwnedSliceSource<'a> {
    type Token = &'a str;
    type Tokenizer = std::iter::Map<std::slice::Iter<'a, String>, fn(&'a String) -> &'a str>;
    fn tokenize(&self) -> Self::Tokenizer {
        self.0.iter().map(|s| s.as_str())
    }
    fn estimate_tokens(&self) -> u32 {
        self.0.len() as u32
    }
}

/// Computes compact line diff hunks using `imara-diff` (Myers/Histogram):
/// Output binary layout:
/// [op_count: u32 LE]
/// For each op (17 bytes):
///   [kind: u8] (0 = equal, 1 = removed, 2 = added)
///   [left_start: u32 LE][left_end: u32 LE]
///   [right_start: u32 LE][right_end: u32 LE]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_diff_lines(
    left_ptr: *const u8,
    left_len: usize,
    right_ptr: *const u8,
    right_len: usize,
    ignore_ws: u8,
    ignore_case: u8,
    cancel: *const u8,
) -> XtBuf {
    if is_cancelled(cancel) {
        return XtBuf::cancelled();
    }
    let lb = unsafe { input_slice(left_ptr, left_len) };
    let rb = unsafe { input_slice(right_ptr, right_len) };
    let (Ok(left), Ok(right)) = (std::str::from_utf8(lb), std::str::from_utf8(rb)) else {
        return XtBuf::err(1, "invalid_utf8");
    };

    let lsrc = LineSource::new(left, ignore_ws != 0, ignore_case != 0);
    let rsrc = LineSource::new(right, ignore_ws != 0, ignore_case != 0);
    if is_cancelled(cancel) {
        return XtBuf::cancelled();
    }

    let l_count = lsrc.lines.len() as u32;
    let r_count = rsrc.lines.len() as u32;

    let mut ops: Vec<(u8, u32, u32, u32, u32)> = Vec::new();
    let mut prev_l = 0u32;
    let mut prev_r = 0u32;

    if let (Some(ln), Some(rn)) = (&lsrc.normalized, &rsrc.normalized) {
        let input = InternedInput::new(OwnedSliceSource(ln), OwnedSliceSource(rn));
        diff(Algorithm::Histogram, &input, |before: Range<u32>, after: Range<u32>| {
            if before.start > prev_l {
                ops.push((0, prev_l, before.start, prev_r, after.start));
            }
            if !before.is_empty() {
                ops.push((1, before.start, before.end, after.start, after.start));
            }
            if !after.is_empty() {
                ops.push((2, before.end, before.end, after.start, after.end));
            }
            prev_l = before.end;
            prev_r = after.end;
        });
    } else {
        let input = InternedInput::new(StrSliceSource(&lsrc.lines), StrSliceSource(&rsrc.lines));
        diff(Algorithm::Histogram, &input, |before: Range<u32>, after: Range<u32>| {
            if before.start > prev_l {
                ops.push((0, prev_l, before.start, prev_r, after.start));
            }
            if !before.is_empty() {
                ops.push((1, before.start, before.end, after.start, after.start));
            }
            if !after.is_empty() {
                ops.push((2, before.end, before.end, after.start, after.end));
            }
            prev_l = before.end;
            prev_r = after.end;
        });
    }
    if prev_l < l_count || prev_r < r_count {
        ops.push((0, prev_l, l_count, prev_r, r_count));
    }

    if is_cancelled(cancel) {
        return XtBuf::cancelled();
    }

    let mut out = Vec::with_capacity(4 + ops.len() * 17);
    out.extend_from_slice(&(ops.len() as u32).to_le_bytes());
    for (k, ls, le, rs, re) in ops {
        out.push(k);
        out.extend_from_slice(&ls.to_le_bytes());
        out.extend_from_slice(&le.to_le_bytes());
        out.extend_from_slice(&rs.to_le_bytes());
        out.extend_from_slice(&re.to_le_bytes());
    }
    XtBuf::ok(out)
}
