use crate::ffi::{XtBuf, input_slice};
use memchr::memmem;
use std::collections::HashSet;

const MAGIC_V2: u32 = 0x4A4D_4558;
const HEADER_BYTES: usize = 56;
const GROUP_REC_BYTES: usize = 24;
const SECTION_REC_BYTES: usize = 16;
const SUBSECTION_REC_BYTES: usize = 16;
const ENTRY_REC_BYTES: usize = 44;

#[inline(always)]
fn read_u32(data: &[u8], off: usize) -> u32 {
    u32::from_le_bytes([data[off], data[off + 1], data[off + 2], data[off + 3]])
}

/// Zero-copy direct search over mmap'd `emoji-catalog-v2.bin` with ZERO eager Swift deserialization!
/// Returns binary list of matched entry indices:
/// [is_truncated: u8][count: u32 LE][entry_idx_0: u32 LE]...
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_emoji_search_mmap(
    cat_ptr: *const u8,
    cat_len: usize,
    query_ptr: *const u8,
    query_len: usize,
    limit: u32,
) -> XtBuf {
    let data = unsafe { input_slice(cat_ptr, cat_len) };
    let q_bytes = unsafe { input_slice(query_ptr, query_len) };
    if data.len() < HEADER_BYTES || q_bytes.is_empty() || limit == 0 {
        let mut empty = vec![0u8; 5];
        empty[0] = 0;
        return XtBuf::ok(empty);
    }
    if read_u32(data, 0) != MAGIC_V2 || read_u32(data, 4) != 2 {
        return XtBuf::err(1, "invalid_catalog");
    }

    let group_count = read_u32(data, 16) as usize;
    let entry_count = read_u32(data, 20) as usize;
    let section_count = read_u32(data, 24) as usize;
    let subsection_count = read_u32(data, 28) as usize;
    let string_pool_off = read_u32(data, 36) as usize;
    let string_pool_len = read_u32(data, 40) as usize;
    let search_pool_off = read_u32(data, 44) as usize;
    let search_pool_len = read_u32(data, 48) as usize;

    let Some(entry_table_start) = group_count
        .checked_mul(GROUP_REC_BYTES)
        .and_then(|g| section_count.checked_mul(SECTION_REC_BYTES).and_then(|s| g.checked_add(s)))
        .and_then(|gs| subsection_count.checked_mul(SUBSECTION_REC_BYTES).and_then(|sub| gs.checked_add(sub)))
        .and_then(|all| HEADER_BYTES.checked_add(all))
    else {
        return XtBuf::err(1, "corrupt_catalog");
    };

    let Some(entry_table_end) = entry_count
        .checked_mul(ENTRY_REC_BYTES)
        .and_then(|bytes| entry_table_start.checked_add(bytes))
    else {
        return XtBuf::err(1, "corrupt_catalog");
    };
    let Some(string_pool_end) = string_pool_off.checked_add(string_pool_len) else {
        return XtBuf::err(1, "corrupt_catalog");
    };
    let Some(search_pool_end) = search_pool_off.checked_add(search_pool_len) else {
        return XtBuf::err(1, "corrupt_catalog");
    };

    if entry_table_end > data.len()
        || string_pool_end > data.len()
        || search_pool_end > data.len()
    {
        return XtBuf::err(1, "corrupt_catalog");
    }

    // Lowercase ASCII fast-path query + SIMD memmem Finder
    let q_lower: Vec<u8> = q_bytes.iter().map(|&b| b.to_ascii_lowercase()).collect();
    let finder = memmem::Finder::new(&q_lower);

    let mut matched: Vec<u32> = Vec::with_capacity((limit as usize).min(256));
    let mut seen_canon: HashSet<&[u8]> = HashSet::with_capacity((limit as usize).min(256));
    let mut truncated = 0u8;

#[inline(always)]
fn starts_with_grapheme_extender(rest: &[u8]) -> bool {
    if rest.is_empty() {
        return false;
    }
    let b0 = rest[0];
    if b0 < 0x80 {
        return false;
    }
    // UTF-8 variation selectors (U+FE0E/FE0F: EF B8 8E/8F), ZWJ (U+200D: E2 80 8D),
    // enclosing keycap (U+20E3: E2 83 A3), combining diacritics (U+0300..036F: CC 80..CD AF),
    // skin tone modifiers (U+1F3FB..1F3FF: F0 9F 8F BB..BF).
    if rest.len() >= 3 {
        if rest[0] == 0xEF && rest[1] == 0xB8 && (rest[2] == 0x8E || rest[2] == 0x8F) {
            return true;
        }
        if rest[0] == 0xE2 && rest[1] == 0x80 && rest[2] == 0x8D {
            return true;
        }
        if rest[0] == 0xE2 && rest[1] == 0x83 && rest[2] == 0xA3 {
            return true;
        }
    }
    if rest.len() >= 2 && (b0 == 0xCC || b0 == 0xCD) {
        return true;
    }
    if rest.len() >= 4
        && rest[0] == 0xF0
        && rest[1] == 0x9F
        && rest[2] == 0x8F
        && (0xBB..=0xBF).contains(&rest[3])
    {
        return true;
    }
    false
}

#[inline(always)]
fn ends_with_grapheme_joiner(prefix: &[u8]) -> bool {
    let n = prefix.len();
    // Immediately preceded by ZWJ (U+200D: E2 80 8D)
    if n >= 3 && prefix[n - 3] == 0xE2 && prefix[n - 2] == 0x80 && prefix[n - 1] == 0x8D {
        return true;
    }
    false
}

#[inline(always)]
fn find_grapheme_safe(finder: &memmem::Finder<'_>, haystack: &[u8], q_len: usize) -> bool {
    let mut off = 0usize;
    while off + q_len <= haystack.len() {
        let Some(rel) = finder.find(&haystack[off..]) else {
            return false;
        };
        let start = off + rel;
        let end = start + q_len;
        if !ends_with_grapheme_joiner(&haystack[..start])
            && !starts_with_grapheme_extender(&haystack[end..])
        {
            return true;
        }
        off = start + 1;
    }
    false
}

    for i in 0..entry_count {
        let rec = entry_table_start + i * ENTRY_REC_BYTES;
        let nfd_off = read_u32(data, rec + 24) as usize;
        let nfd_len = read_u32(data, rec + 28) as usize;
        let Some(nfd_end) = nfd_off.checked_add(nfd_len) else { continue; };
        if nfd_len < q_lower.len() || nfd_end > search_pool_len {
            continue;
        }
        let haystack = &data[search_pool_off + nfd_off..search_pool_off + nfd_end];
        if !find_grapheme_safe(&finder, haystack, q_lower.len()) {
            continue;
        }
        let canon_off = read_u32(data, rec + 32) as usize;
        let canon_len = read_u32(data, rec + 36) as usize;
        let Some(canon_end) = canon_off.checked_add(canon_len) else { continue; };
        if canon_end > string_pool_len {
            continue;
        }
        let canon = &data[string_pool_off + canon_off..string_pool_off + canon_end];
        if !seen_canon.insert(canon) {
            continue;
        }
        if matched.len() >= limit as usize {
            truncated = 1;
            break;
        }
        matched.push(i as u32);
    }

    let mut out = Vec::with_capacity(5 + matched.len() * 4);
    out.push(truncated);
    out.extend_from_slice(&(matched.len() as u32).to_le_bytes());
    for idx in matched {
        out.extend_from_slice(&idx.to_le_bytes());
    }
    XtBuf::ok(out)
}
