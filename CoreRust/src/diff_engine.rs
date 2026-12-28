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

/// Splits pure LF/CRLF UTF-8 bytes into (start, end) byte spans.
/// Returns Err(2) if bare CR or Unicode NEL/LS/PS separators are encountered (Swift fallback),
/// Err(3) if max_lines exceeded, Err(-1) if cancelled.
fn split_pure_newline_spans(
    bytes: &[u8],
    max_lines: usize,
    cancel: *const u8,
) -> Result<Vec<(u32, u32)>, i32> {
    let n = bytes.len();
    if n == 0 {
        return Ok(Vec::new());
    }
    if n > u32::MAX as usize {
        return Err(2);
    }
    let mut spans: Vec<(u32, u32)> = Vec::with_capacity((n / 40 + 1).min(max_lines + 1));
    let mut start = 0usize;
    let mut i = 0usize;
    while i < n {
        if (i & 16383) == 0 && is_cancelled(cancel) {
            return Err(-1);
        }
        // SIMD scan for next '\n', '\r', or non-ASCII lead byte (>= 0xC2)
        let b = bytes[i];
        if b == b'\n' {
            if spans.len() >= max_lines {
                return Err(3);
            }
            let end = if i > start && bytes[i - 1] == b'\r' { i - 1 } else { i };
            spans.push((start as u32, end as u32));
            start = i + 1;
        } else if b == b'\r' {
            if i + 1 >= n || bytes[i + 1] != b'\n' {
                return Err(2);
            }
        } else if b == 0xC2 && i + 1 < n && bytes[i + 1] == 0x85 {
            return Err(2);
        } else if b == 0xE2 && i + 2 < n && bytes[i + 1] == 0x80 && (bytes[i + 2] == 0xA8 || bytes[i + 2] == 0xA9) {
            return Err(2);
        }
        i += 1;
    }
    if start < n {
        if spans.len() >= max_lines {
            return Err(3);
        }
        spans.push((start as u32, n as u32));
    } else if bytes[n - 1] == b'\n' {
        if spans.len() >= max_lines {
            return Err(3);
        }
        spans.push((n as u32, n as u32));
    }
    Ok(spans)
}

struct ByteSpanSource<'a> {
    src: &'a [u8],
    spans: &'a [(u32, u32)],
}

impl<'a> TokenSource for ByteSpanSource<'a> {
    type Token = &'a [u8];
    type Tokenizer = ByteSpanIter<'a>;
    fn tokenize(&self) -> Self::Tokenizer {
        ByteSpanIter { src: self.src, spans: self.spans, idx: 0 }
    }
    fn estimate_tokens(&self) -> u32 {
        self.spans.len() as u32
    }
}

struct ByteSpanIter<'a> {
    src: &'a [u8],
    spans: &'a [(u32, u32)],
    idx: usize,
}

impl<'a> Iterator for ByteSpanIter<'a> {
    type Item = &'a [u8];
    #[inline(always)]
    fn next(&mut self) -> Option<Self::Item> {
        if self.idx >= self.spans.len() {
            return None;
        }
        let (s, e) = self.spans[self.idx];
        self.idx += 1;
        Some(&self.src[s as usize..e as usize])
    }
}

/// Full zero-copy line split + prefix/suffix trim + Histogram diff directly on raw UTF-8 byte buffers.
/// Binary layout:
///   [left_count: u32 LE][right_count: u32 LE][op_count: u32 LE]
///   [left_spans: (start: u32, end: u32) * left_count]
///   [right_spans: (start: u32, end: u32) * right_count]
///   [ops: (kind: u8, ls: u32, le: u32, rs: u32, re: u32) * op_count]
pub(crate) fn diff_aligned_bytes(
    lb: &[u8],
    rb: &[u8],
    max_lines: usize,
    max_lcs_cells: usize,
    cancel: *const u8,
) -> Result<Vec<u8>, i32> {
    if is_cancelled(cancel) {
        return Err(-1);
    }
    let l_spans = split_pure_newline_spans(lb, max_lines, cancel)?;
    let r_spans = split_pure_newline_spans(rb, max_lines, cancel)?;
    if is_cancelled(cancel) {
        return Err(-1);
    }

    let l_count = l_spans.len();
    let r_count = r_spans.len();

    let mut prefix = 0usize;
    while prefix < l_count && prefix < r_count {
        let (ls, le) = l_spans[prefix];
        let (rs, re) = r_spans[prefix];
        if (le - ls) != (re - rs) || lb[ls as usize..le as usize] != rb[rs as usize..re as usize] {
            break;
        }
        prefix += 1;
    }

    let mut suffix = 0usize;
    while suffix < (l_count - prefix) && suffix < (r_count - prefix) {
        let (ls, le) = l_spans[l_count - 1 - suffix];
        let (rs, re) = r_spans[r_count - 1 - suffix];
        if (le - ls) != (re - rs) || lb[ls as usize..le as usize] != rb[rs as usize..re as usize] {
            break;
        }
        suffix += 1;
    }

    let mid_l = l_count - prefix - suffix;
    let mid_r = r_count - prefix - suffix;
    if mid_l > 0 && mid_r > 0 {
        let cells = (mid_l.saturating_add(1)).checked_mul(mid_r.saturating_add(1));
        if cells.is_none_or(|c| c > max_lcs_cells) {
            return Err(2);
        }
    }

    let mut ops: Vec<(u8, u32, u32, u32, u32)> = Vec::with_capacity(64);
    if prefix > 0 {
        ops.push((0, 0, prefix as u32, 0, prefix as u32));
    }

    if mid_l > 0 && mid_r == 0 {
        ops.push((1, prefix as u32, (prefix + mid_l) as u32, prefix as u32, prefix as u32));
    } else if mid_l == 0 && mid_r > 0 {
        ops.push((2, prefix as u32, prefix as u32, prefix as u32, (prefix + mid_r) as u32));
    } else if mid_l > 0 && mid_r > 0 {
        let l_mid = &l_spans[prefix..l_count - suffix];
        let r_mid = &r_spans[prefix..r_count - suffix];
        let input = InternedInput::new(
            ByteSpanSource { src: lb, spans: l_mid },
            ByteSpanSource { src: rb, spans: r_mid },
        );
        let p = prefix as u32;
        let mut prev_l = 0u32;
        let mut prev_r = 0u32;
        diff(Algorithm::Histogram, &input, |before: Range<u32>, after: Range<u32>| {
            if before.start > prev_l {
                ops.push((0, p + prev_l, p + before.start, p + prev_r, p + after.start));
            }
            if !before.is_empty() {
                ops.push((1, p + before.start, p + before.end, p + after.start, p + after.start));
            }
            if !after.is_empty() {
                ops.push((2, p + before.end, p + before.end, p + after.start, p + after.end));
            }
            prev_l = before.end;
            prev_r = after.end;
        });
        if (prev_l as usize) < mid_l || (prev_r as usize) < mid_r {
            ops.push((0, p + prev_l, (prefix + mid_l) as u32, p + prev_r, (prefix + mid_r) as u32));
        }
    }

    if suffix > 0 {
        ops.push((
            0,
            (l_count - suffix) as u32,
            l_count as u32,
            (r_count - suffix) as u32,
            r_count as u32,
        ));
    }

    if is_cancelled(cancel) {
        return Err(-1);
    }

    let mut out = Vec::with_capacity(12 + (l_count + r_count) * 8 + ops.len() * 17);
    out.extend_from_slice(&(l_count as u32).to_le_bytes());
    out.extend_from_slice(&(r_count as u32).to_le_bytes());
    out.extend_from_slice(&(ops.len() as u32).to_le_bytes());
    for &(s, e) in &l_spans {
        out.extend_from_slice(&s.to_le_bytes());
        out.extend_from_slice(&e.to_le_bytes());
    }
    for &(s, e) in &r_spans {
        out.extend_from_slice(&s.to_le_bytes());
        out.extend_from_slice(&e.to_le_bytes());
    }
    for (k, ls, le, rs, re) in ops {
        out.push(k);
        out.extend_from_slice(&ls.to_le_bytes());
        out.extend_from_slice(&le.to_le_bytes());
        out.extend_from_slice(&rs.to_le_bytes());
        out.extend_from_slice(&re.to_le_bytes());
    }
    Ok(out)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_diff_aligned_fast(
    left_ptr: *const u8,
    left_len: usize,
    right_ptr: *const u8,
    right_len: usize,
    max_lines: u32,
    max_lcs_cells: u64,
    cancel: *const u8,
) -> XtBuf {
    let lb = unsafe { input_slice(left_ptr, left_len) };
    let rb = unsafe { input_slice(right_ptr, right_len) };
    match diff_aligned_bytes(lb, rb, max_lines as usize, max_lcs_cells as usize, cancel) {
        Ok(bytes) => XtBuf::ok(bytes),
        Err(-1) => XtBuf::cancelled(),
        Err(c) => XtBuf::err(c, "fallback"),
    }
}
