use crate::ffi::{XtBuf, input_slice, is_cancelled};
use regex::RegexBuilder;

/// Hybrid Regex Engine:
/// - Runs Rust `regex` (SIMD Teddy + linear-time DFA, immune to catastrophic backtracking).
/// - If the pattern contains lookaround/backreferences unsupported by linear DFA, returns code = 2
///   so the Swift wrapper transparently delegates to budget-guarded ICU (0 feature loss!).
///
/// Binary output format on success (code = 0):
/// [match_count: u32 LE]
/// [total_captures: u32 LE]
/// [named_group_count: u32 LE]
/// [group_name_count: u32 LE] (1..=N slots; empty string for unnamed)
///   for each slot: [name_len: u32 LE][utf8]
/// for each match:
///   [byte_start: u32 LE][byte_end: u32 LE][cap_count: u32 LE]
///   for each capture (group 1..N that matched):
///     [slot_index: u32 LE][byte_start: u32 LE][byte_end: u32 LE]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_regex_analyze(
    pat_ptr: *const u8,
    pat_len: usize,
    flags_ptr: *const u8,
    flags_len: usize,
    text_ptr: *const u8,
    text_len: usize,
    max_matches: u32,
    max_captures: u32,
    cancel: *const u8,
) -> XtBuf {
    let pat_bytes = unsafe { input_slice(pat_ptr, pat_len) };
    let flags_bytes = unsafe { input_slice(flags_ptr, flags_len) };
    let text_bytes = unsafe { input_slice(text_ptr, text_len) };

    let (Ok(pattern), Ok(flags), Ok(text)) = (
        std::str::from_utf8(pat_bytes),
        std::str::from_utf8(flags_bytes),
        std::str::from_utf8(text_bytes),
    ) else {
        return XtBuf::err(2, "non-utf8");
    };

    // Quick check for syntax that requires ICU (lookaround / backrefs / possessive)
    if needs_icu_fallback(pattern) {
        return XtBuf::err(2, "icu_required");
    }

    let mut global = false;
    let mut case_insensitive = false;
    let mut multi_line = false;
    let mut dot_matches_nl = false;
    let mut ignore_ws = false;
    for &b in flags.as_bytes() {
        match b {
            b'g' => global = true,
            b'i' => case_insensitive = true,
            b'm' => multi_line = true,
            b's' => dot_matches_nl = true,
            b'x' => ignore_ws = true,
            _ => return XtBuf::err(2, "unknown_flag"),
        }
    }

    let mut builder = RegexBuilder::new(pattern);
    builder
        .case_insensitive(case_insensitive)
        .multi_line(multi_line)
        .dot_matches_new_line(dot_matches_nl)
        .ignore_whitespace(ignore_ws)
        .size_limit(8 * 1024 * 1024)
        .dfa_size_limit(8 * 1024 * 1024);

    let re = match builder.build() {
        Ok(r) => r,
        Err(_) => return XtBuf::err(2, "fallback_to_icu_for_exact_error"),
    };

    let group_names: Vec<&str> = re.capture_names().skip(1).map(|o| o.unwrap_or("")).collect();
    let named_group_count = group_names.iter().filter(|n| !n.is_empty()).count() as u32;
    let has_groups = !group_names.is_empty();

    let mut out = Vec::with_capacity(256);
    // Reserve header (16 bytes)
    out.extend_from_slice(&[0u8; 16]);
    for name in &group_names {
        out.extend_from_slice(&(name.len() as u32).to_le_bytes());
        out.extend_from_slice(name.as_bytes());
    }

    let mut match_count = 0u32;
    let mut total_captures = 0u32;

    if !has_groups {
        for m in re.find_iter(text) {
            if (match_count & 255) == 0 && is_cancelled(cancel) {
                return XtBuf::cancelled();
            }
            if match_count >= max_matches {
                return XtBuf::err(3, "match_limit_exceeded");
            }
            out.extend_from_slice(&(m.start() as u32).to_le_bytes());
            out.extend_from_slice(&(m.end() as u32).to_le_bytes());
            out.extend_from_slice(&0u32.to_le_bytes());
            match_count += 1;
            if !global {
                break;
            }
        }
    } else {
        let mut locs = re.capture_locations();
        let mut pos = 0usize;
        while pos <= text.len() {
            if (match_count & 127) == 0 && is_cancelled(cancel) {
                return XtBuf::cancelled();
            }
            let Some(m) = re.captures_read_at(&mut locs, text, pos) else {
                break;
            };
            if match_count >= max_matches {
                return XtBuf::err(3, "match_limit_exceeded");
            }
            out.extend_from_slice(&(m.start() as u32).to_le_bytes());
            out.extend_from_slice(&(m.end() as u32).to_le_bytes());
            let cap_count_pos = out.len();
            out.extend_from_slice(&0u32.to_le_bytes());
            let mut local_caps = 0u32;
            for slot in 1..=group_names.len() {
                if let Some((cs, ce)) = locs.get(slot) {
                    if total_captures >= max_captures {
                        return XtBuf::err(4, "capture_limit_exceeded");
                    }
                    out.extend_from_slice(&(slot as u32).to_le_bytes());
                    out.extend_from_slice(&(cs as u32).to_le_bytes());
                    out.extend_from_slice(&(ce as u32).to_le_bytes());
                    local_caps += 1;
                    total_captures += 1;
                }
            }
            out[cap_count_pos..cap_count_pos + 4].copy_from_slice(&local_caps.to_le_bytes());
            match_count += 1;
            if !global {
                break;
            }
            if m.end() > m.start() {
                pos = m.end();
            } else {
                // Advance one UTF-8 char on zero-width match
                if pos >= text.len() {
                    break;
                }
                let ch = text[pos..].chars().next().unwrap();
                pos += ch.len_utf8();
            }
        }
    }

    out[0..4].copy_from_slice(&match_count.to_le_bytes());
    out[4..8].copy_from_slice(&total_captures.to_le_bytes());
    out[8..12].copy_from_slice(&named_group_count.to_le_bytes());
    out[12..16].copy_from_slice(&(group_names.len() as u32).to_le_bytes());
    XtBuf::ok(out)
}

fn needs_icu_fallback(pattern: &str) -> bool {
    let b = pattern.as_bytes();
    let n = b.len();
    let mut i = 0;
    let mut in_class = false;
    while i < n {
        match b[i] {
            b'\\' => {
                if i + 1 < n {
                    let next = b[i + 1];
                    // Backreferences \1..\9, \k<name>, \G, \X, \R
                    if (!in_class && (next.is_ascii_digit() && next != b'0'))
                        || matches!(next, b'k' | b'G' | b'X' | b'R')
                    {
                        return true;
                    }
                    i += 2;
                    continue;
                }
            }
            b'[' if !in_class => in_class = true,
            b']' if in_class => in_class = false,
            b'(' if !in_class => {
                if i + 2 < n && b[i + 1] == b'?' {
                    let c = b[i + 2];
                    // Lookahead (?=, (?!, lookbehind (?<=, (?<!, atomic (?>
                    if matches!(c, b'=' | b'!' | b'>') {
                        return true;
                    }
                    if c == b'<' && i + 3 < n && matches!(b[i + 3], b'=' | b'!') {
                        return true;
                    }
                }
            }
            b'+' if !in_class && i > 0 => {
                // Possessive quantifiers *+, ++, ?+, }+
                if matches!(b[i - 1], b'*' | b'+' | b'?' | b'}') {
                    return true;
                }
            }
            _ => {}
        }
        i += 1;
    }
    false
}
