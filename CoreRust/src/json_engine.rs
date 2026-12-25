use crate::ffi::{XtBuf, input_slice, is_cancelled};
use memchr::memchr2;
use serde_json::json;

const MAX_JSON_DEPTH: usize = 32;

#[derive(Clone, Copy)]
enum ValKind {
    Str { start: u32, len: u32, has_escape: bool },
    Raw { start: u32, len: u32 },
    Array { elem_start: u32, elem_len: u32 },
    Object { pair_start: u32, pair_len: u32 },
}

#[derive(Clone, Copy)]
struct ObjPair {
    key_raw_start: u32,
    key_raw_len: u32,
    key_decoded_start: u32, // u32::MAX if raw (without quotes) needs no unescaping
    key_decoded_len: u32,
    val_idx: u32,
}

#[derive(Debug)]
pub(crate) struct JsonError {
    byte_offset: usize,
    message: String,
    is_resource_limit: bool,
}

impl JsonError {
    fn syntax(byte_offset: usize, msg: impl Into<String>) -> Self {
        Self { byte_offset, message: msg.into(), is_resource_limit: false }
    }
    fn limit(byte_offset: usize, msg: impl Into<String>) -> Self {
        Self { byte_offset, message: msg.into(), is_resource_limit: true }
    }
}

struct TapeParser<'a> {
    src: &'a [u8],
    pos: usize,
    cancel: *const u8,
    checks: usize,
    max_depth: usize,
    nodes: Vec<ValKind>,
    elems: Vec<u32>,
    pairs: Vec<ObjPair>,
    decoded_keys: Vec<u8>,
    duplicate_keys: Vec<String>,
}

impl<'a> TapeParser<'a> {
    fn new(src: &'a [u8], cancel: *const u8, max_depth: usize) -> Self {
        let est = (src.len() / 24).max(16);
        Self {
            src,
            pos: 0,
            cancel,
            checks: 0,
            max_depth,
            nodes: Vec::with_capacity(est),
            elems: Vec::with_capacity(est / 2),
            pairs: Vec::with_capacity(est / 2),
            decoded_keys: Vec::new(),
            duplicate_keys: Vec::new(),
        }
    }

    #[inline(always)]
    fn check_cancel(&mut self) -> Result<(), i32> {
        self.checks += 1;
        if (self.checks & 1023) == 0 && is_cancelled(self.cancel) {
            return Err(-1);
        }
        Ok(())
    }

    #[inline(always)]
    fn skip_ws(&mut self) {
        let b = self.src;
        let mut p = self.pos;
        let n = b.len();
        while p < n {
            match b[p] {
                b' ' | b'\t' | b'\n' | b'\r' => p += 1,
                _ => break,
            }
        }
        self.pos = p;
    }

    fn scan_string(&mut self) -> Result<(usize, usize, bool), JsonError> {
        let start = self.pos;
        let b = self.src;
        let n = b.len();
        if start >= n || b[start] != b'"' {
            return Err(JsonError::syntax(start, "期望字符串起始引号"));
        }
        let mut p = start + 1;
        let mut has_escape = false;
        while p < n {
            if let Some(rel) = memchr2(b'"', b'\\', &b[p..]) {
                // Validate no unescaped control chars < 0x20 in [p .. p+rel]
                for idx in p..(p + rel) {
                    if b[idx] < 0x20 {
                        return Err(JsonError::syntax(idx, "字符串包含未转义控制字符"));
                    }
                }
                p += rel;
                if b[p] == b'"' {
                    self.pos = p + 1;
                    return Ok((start, self.pos - start, has_escape));
                }
                // backslash escape
                has_escape = true;
                p += 1;
                if p >= n {
                    return Err(JsonError::syntax(p, "字符串转义未闭合"));
                }
                match b[p] {
                    b'"' | b'\\' | b'/' | b'b' | b'f' | b'n' | b'r' | b't' => p += 1,
                    b'u' => {
                        if p + 4 >= n {
                            return Err(JsonError::syntax(p, "无效的 Unicode 转义序列"));
                        }
                        for k in 1..=4 {
                            if !b[p + k].is_ascii_hexdigit() {
                                return Err(JsonError::syntax(p + k, "无效的 Unicode 转义字符"));
                            }
                        }
                        let code = parse_hex4(&b[p + 1..p + 5]);
                        if (0xD800..=0xDBFF).contains(&code) {
                            // High surrogate MUST be followed by \uXXXX low surrogate
                            let low_pos = p + 5;
                            if low_pos + 5 >= n || b[low_pos] != b'\\' || b[low_pos + 1] != b'u' {
                                return Err(JsonError::syntax(p, "高位代理项后缺少低位代理项"));
                            }
                            for k in 2..=5 {
                                if !b[low_pos + k].is_ascii_hexdigit() {
                                    return Err(JsonError::syntax(low_pos + k, "低位代理项不合法"));
                                }
                            }
                            let low = parse_hex4(&b[low_pos + 2..low_pos + 6]);
                            if !(0xDC00..=0xDFFF).contains(&low) {
                                return Err(JsonError::syntax(low_pos, "低位代理项不合法"));
                            }
                            p = low_pos + 6;
                        } else if (0xDC00..=0xDFFF).contains(&code) {
                            return Err(JsonError::syntax(p, "低位代理项不能单独出现"));
                        } else {
                            p += 5;
                        }
                    }
                    _ => return Err(JsonError::syntax(p, "不支持的转义字符")),
                }
            } else {
                for idx in p..n {
                    if b[idx] < 0x20 {
                        return Err(JsonError::syntax(idx, "字符串包含未转义控制字符"));
                    }
                }
                return Err(JsonError::syntax(n, "字符串未闭合"));
            }
        }
        Err(JsonError::syntax(n, "字符串未闭合"))
    }

    fn decode_json_string_into(src: &[u8], raw_start: usize, raw_len: usize, out: &mut Vec<u8>) {
        let s = &src[raw_start + 1..raw_start + raw_len - 1];
        let mut i = 0;
        let n = s.len();
        while i < n {
            if s[i] != b'\\' {
                out.push(s[i]);
                i += 1;
                continue;
            }
            i += 1;
            if i >= n { break; }
            match s[i] {
                b'"' => { out.push(b'"'); i += 1; }
                b'\\' => { out.push(b'\\'); i += 1; }
                b'/' => { out.push(b'/'); i += 1; }
                b'b' => { out.push(0x08); i += 1; }
                b'f' => { out.push(0x0C); i += 1; }
                b'n' => { out.push(b'\n'); i += 1; }
                b'r' => { out.push(b'\r'); i += 1; }
                b't' => { out.push(b'\t'); i += 1; }
                b'u' if i + 4 < n => {
                    let code = parse_hex4(&s[i + 1..i + 5]);
                    i += 5;
                    let ch = if (0xD800..=0xDBFF).contains(&code)
                        && i + 5 < n
                        && s[i] == b'\\'
                        && s[i + 1] == b'u'
                    {
                        let low = parse_hex4(&s[i + 2..i + 6]);
                        if (0xDC00..=0xDFFF).contains(&low) {
                            i += 6;
                            let scalar = 0x10000 + (((code as u32 - 0xD800) << 10) | (low as u32 - 0xDC00));
                            char::from_u32(scalar).unwrap_or('\u{FFFD}')
                        } else {
                            '\u{FFFD}'
                        }
                    } else {
                        char::from_u32(code as u32).unwrap_or('\u{FFFD}')
                    };
                    let mut tmp = [0u8; 4];
                    out.extend_from_slice(ch.encode_utf8(&mut tmp).as_bytes());
                }
                other => { out.push(other); i += 1; }
            }
        }
    }

    fn scan_number(&mut self) -> Result<(usize, usize), JsonError> {
        let start = self.pos;
        let b = self.src;
        let n = b.len();
        let mut p = start;
        if p < n && b[p] == b'-' {
            p += 1;
        }
        if p >= n {
            return Err(JsonError::syntax(p, "无效的数字"));
        }
        if b[p] == b'0' {
            p += 1;
            if p < n && b[p].is_ascii_digit() {
                return Err(JsonError::syntax(p, "数字不能包含前导零"));
            }
        } else if b[p].is_ascii_digit() {
            while p < n && b[p].is_ascii_digit() {
                p += 1;
            }
        } else {
            return Err(JsonError::syntax(p, "无效的数字格式"));
        }
        if p < n && b[p] == b'.' {
            p += 1;
            if p >= n || !b[p].is_ascii_digit() {
                return Err(JsonError::syntax(p, "小数点后缺少数字"));
            }
            while p < n && b[p].is_ascii_digit() {
                p += 1;
            }
        }
        if p < n && (b[p] == b'e' || b[p] == b'E') {
            p += 1;
            if p < n && (b[p] == b'+' || b[p] == b'-') {
                p += 1;
            }
            if p >= n || !b[p].is_ascii_digit() {
                return Err(JsonError::syntax(p, "指数后缺少数字"));
            }
            while p < n && b[p].is_ascii_digit() {
                p += 1;
            }
        }
        self.pos = p;
        Ok((start, p - start))
    }

    fn parse_value(&mut self, depth: usize, track_dups: bool) -> Result<u32, Result<JsonError, i32>> {
        if let Err(c) = self.check_cancel() {
            return Err(Err(c));
        }
        self.skip_ws();
        if self.pos >= self.src.len() {
            return Err(Ok(JsonError::syntax(self.pos, "JSON 内容意外结束")));
        }
        match self.src[self.pos] {
            b'{' => self.parse_object(depth, track_dups),
            b'[' => self.parse_array(depth, track_dups),
            b'"' => {
                let (s, l, has_esc) = self.scan_string().map_err(Ok)?;
                let idx = self.nodes.len() as u32;
                self.nodes.push(ValKind::Str { start: s as u32, len: l as u32, has_escape: has_esc });
                Ok(idx)
            }
            b'-' | b'0'..=b'9' => {
                let (s, l) = self.scan_number().map_err(Ok)?;
                let idx = self.nodes.len() as u32;
                self.nodes.push(ValKind::Raw { start: s as u32, len: l as u32 });
                Ok(idx)
            }
            b't' => {
                if self.src[self.pos..].starts_with(b"true") {
                    let s = self.pos;
                    self.pos += 4;
                    let idx = self.nodes.len() as u32;
                    self.nodes.push(ValKind::Raw { start: s as u32, len: 4 });
                    Ok(idx)
                } else {
                    Err(Ok(JsonError::syntax(self.pos, "无效的字面量")))
                }
            }
            b'f' => {
                if self.src[self.pos..].starts_with(b"false") {
                    let s = self.pos;
                    self.pos += 5;
                    let idx = self.nodes.len() as u32;
                    self.nodes.push(ValKind::Raw { start: s as u32, len: 5 });
                    Ok(idx)
                } else {
                    Err(Ok(JsonError::syntax(self.pos, "无效的字面量")))
                }
            }
            b'n' => {
                if self.src[self.pos..].starts_with(b"null") {
                    let s = self.pos;
                    self.pos += 4;
                    let idx = self.nodes.len() as u32;
                    self.nodes.push(ValKind::Raw { start: s as u32, len: 4 });
                    Ok(idx)
                } else {
                    Err(Ok(JsonError::syntax(self.pos, "无效的字面量")))
                }
            }
            _ => Err(Ok(JsonError::syntax(self.pos, "遇到意外字符"))),
        }
    }

    fn parse_array(&mut self, depth: usize, track_dups: bool) -> Result<u32, Result<JsonError, i32>> {
        if depth >= self.max_depth {
            return Err(Ok(JsonError::limit(self.pos, "JSON 嵌套深度超过上限")));
        }
        self.pos += 1; // '['
        self.skip_ws();
        let node_idx = self.nodes.len() as u32;
        self.nodes.push(ValKind::Array { elem_start: 0, elem_len: 0 });
        if self.pos < self.src.len() && self.src[self.pos] == b']' {
            self.pos += 1;
            return Ok(node_idx);
        }
        let mut local: Vec<u32> = Vec::new();
        loop {
            let child = self.parse_value(depth + 1, track_dups)?;
            local.push(child);
            self.skip_ws();
            if self.pos >= self.src.len() {
                return Err(Ok(JsonError::syntax(self.pos, "数组缺少闭合 ]")));
            }
            match self.src[self.pos] {
                b',' => {
                    self.pos += 1;
                }
                b']' => {
                    self.pos += 1;
                    break;
                }
                _ => return Err(Ok(JsonError::syntax(self.pos, "数组元素之间缺少逗号或 ]"))),
            }
        }
        let elem_start = self.elems.len() as u32;
        let elem_len = local.len() as u32;
        self.elems.extend_from_slice(&local);
        self.nodes[node_idx as usize] = ValKind::Array { elem_start, elem_len };
        Ok(node_idx)
    }

    fn parse_object(&mut self, depth: usize, track_dups: bool) -> Result<u32, Result<JsonError, i32>> {
        if depth >= self.max_depth {
            return Err(Ok(JsonError::limit(self.pos, "JSON 嵌套深度超过上限")));
        }
        self.pos += 1; // '{'
        self.skip_ws();
        let node_idx = self.nodes.len() as u32;
        self.nodes.push(ValKind::Object { pair_start: 0, pair_len: 0 });
        if self.pos < self.src.len() && self.src[self.pos] == b'}' {
            self.pos += 1;
            return Ok(node_idx);
        }
        let mut local: Vec<ObjPair> = Vec::new();
        let mut seen: std::collections::HashSet<u64> = std::collections::HashSet::new();
        let mut seen_keys: Vec<(usize, usize, bool)> = Vec::new();
        loop {
            self.skip_ws();
            let (ks, kl, has_esc) = self.scan_string().map_err(Ok)?;
            let (dec_start, dec_len) = if has_esc {
                let ds = self.decoded_keys.len() as u32;
                Self::decode_json_string_into(self.src, ks, kl, &mut self.decoded_keys);
                (ds, self.decoded_keys.len() as u32 - ds)
            } else {
                (u32::MAX, 0)
            };
            if track_dups {
                let key_bytes: &[u8] = if dec_start != u32::MAX {
                    &self.decoded_keys[dec_start as usize..(dec_start + dec_len) as usize]
                } else {
                    &self.src[ks + 1..ks + kl - 1]
                };
                let h = fnv1a_64(key_bytes);
                if !seen.insert(h) {
                    // verify actual collision vs duplicate
                    let mut is_dup = false;
                    for &(prev_s, prev_l, prev_dec) in &seen_keys {
                        let pb = if prev_dec {
                            &self.decoded_keys[prev_s..prev_s + prev_l]
                        } else {
                            &self.src[prev_s..prev_s + prev_l]
                        };
                        if pb == key_bytes {
                            is_dup = true;
                            break;
                        }
                    }
                    if is_dup {
                        let kstr = String::from_utf8_lossy(key_bytes).into_owned();
                        if !self.duplicate_keys.contains(&kstr) {
                            self.duplicate_keys.push(kstr);
                        }
                    }
                }
                if dec_start != u32::MAX {
                    seen_keys.push((dec_start as usize, dec_len as usize, true));
                } else {
                    seen_keys.push((ks + 1, kl - 2, false));
                }
            }
            self.skip_ws();
            if self.pos >= self.src.len() || self.src[self.pos] != b':' {
                return Err(Ok(JsonError::syntax(self.pos, "对象键后缺少冒号 :")));
            }
            self.pos += 1;
            let val_idx = self.parse_value(depth + 1, track_dups)?;
            local.push(ObjPair {
                key_raw_start: ks as u32,
                key_raw_len: kl as u32,
                key_decoded_start: dec_start,
                key_decoded_len: dec_len,
                val_idx,
            });
            self.skip_ws();
            if self.pos >= self.src.len() {
                return Err(Ok(JsonError::syntax(self.pos, "对象缺少闭合 }")));
            }
            match self.src[self.pos] {
                b',' => self.pos += 1,
                b'}' => {
                    self.pos += 1;
                    break;
                }
                _ => return Err(Ok(JsonError::syntax(self.pos, "对象成员之间缺少逗号或 }"))),
            }
        }
        let pair_start = self.pairs.len() as u32;
        let pair_len = local.len() as u32;
        self.pairs.extend_from_slice(&local);
        self.nodes[node_idx as usize] = ValKind::Object { pair_start, pair_len };
        Ok(node_idx)
    }

    #[inline(always)]
    fn pair_key_bytes(&self, pair: &ObjPair) -> &[u8] {
        if pair.key_decoded_start != u32::MAX {
            &self.decoded_keys[pair.key_decoded_start as usize..(pair.key_decoded_start + pair.key_decoded_len) as usize]
        } else {
            &self.src[pair.key_raw_start as usize + 1..(pair.key_raw_start + pair.key_raw_len) as usize - 1]
        }
    }

    fn emit(
        &self,
        node_idx: u32,
        indent: usize,
        level: usize,
        sort_keys: bool,
        sort_arrays: bool,
        compact: bool,
        out: &mut Vec<u8>,
        cancel: *const u8,
        checks: &mut usize,
    ) -> Result<(), i32> {
        *checks += 1;
        if (*checks & 1023) == 0 && is_cancelled(cancel) {
            return Err(-1);
        }
        match self.nodes[node_idx as usize] {
            ValKind::Raw { start, len } => {
                out.extend_from_slice(&self.src[start as usize..(start + len) as usize]);
            }
            ValKind::Str { start, len, has_escape } => {
                if !has_escape {
                    out.extend_from_slice(&self.src[start as usize..(start + len) as usize]);
                } else {
                    let mut tmp = Vec::with_capacity(len as usize);
                    Self::decode_json_string_into(self.src, start as usize, len as usize, &mut tmp);
                    emit_escaped_utf8_string(&tmp, out);
                }
            }
            ValKind::Array { elem_start, elem_len } => {
                if elem_len == 0 {
                    out.extend_from_slice(b"[]");
                    return Ok(());
                }
                let slice = &self.elems[elem_start as usize..(elem_start + elem_len) as usize];
                if sort_arrays {
                    let mut rendered: Vec<Vec<u8>> = Vec::with_capacity(slice.len());
                    for &child in slice {
                        let mut buf = Vec::new();
                        self.emit(child, indent, level + 1, sort_keys, sort_arrays, compact, &mut buf, cancel, checks)?;
                        rendered.push(buf);
                    }
                    rendered.sort();
                    out.push(b'[');
                    for (i, item) in rendered.iter().enumerate() {
                        if i > 0 { out.push(b','); }
                        if !compact {
                            out.push(b'\n');
                            push_indent(out, (level + 1) * indent);
                        }
                        out.extend_from_slice(item);
                    }
                    if !compact {
                        out.push(b'\n');
                        push_indent(out, level * indent);
                    }
                    out.push(b']');
                } else {
                    out.push(b'[');
                    for (i, &child) in slice.iter().enumerate() {
                        if i > 0 { out.push(b','); }
                        if !compact {
                            out.push(b'\n');
                            push_indent(out, (level + 1) * indent);
                        }
                        self.emit(child, indent, level + 1, sort_keys, sort_arrays, compact, out, cancel, checks)?;
                    }
                    if !compact {
                        out.push(b'\n');
                        push_indent(out, level * indent);
                    }
                    out.push(b']');
                }
            }
            ValKind::Object { pair_start, pair_len } => {
                if pair_len == 0 {
                    out.extend_from_slice(b"{}");
                    return Ok(());
                }
                let slice = &self.pairs[pair_start as usize..(pair_start + pair_len) as usize];
                out.push(b'{');
                if sort_keys {
                    let mut indices: Vec<usize> = (0..slice.len()).collect();
                    indices.sort_by(|&a, &b| self.pair_key_bytes(&slice[a]).cmp(self.pair_key_bytes(&slice[b])));
                    for (pos, &idx) in indices.iter().enumerate() {
                        let pair = &slice[idx];
                        if pos > 0 { out.push(b','); }
                        if !compact {
                            out.push(b'\n');
                            push_indent(out, (level + 1) * indent);
                        }
                        if pair.key_decoded_start != u32::MAX {
                            let kb = &self.decoded_keys[pair.key_decoded_start as usize..(pair.key_decoded_start + pair.key_decoded_len) as usize];
                            emit_escaped_utf8_string(kb, out);
                        } else {
                            out.extend_from_slice(&self.src[pair.key_raw_start as usize..(pair.key_raw_start + pair.key_raw_len) as usize]);
                        }
                        if compact {
                            out.push(b':');
                        } else {
                            out.extend_from_slice(b": ");
                        }
                        self.emit(pair.val_idx, indent, level + 1, sort_keys, sort_arrays, compact, out, cancel, checks)?;
                    }
                } else {
                    for (pos, pair) in slice.iter().enumerate() {
                        if pos > 0 { out.push(b','); }
                        if !compact {
                            out.push(b'\n');
                            push_indent(out, (level + 1) * indent);
                        }
                        if pair.key_decoded_start != u32::MAX {
                            let kb = &self.decoded_keys[pair.key_decoded_start as usize..(pair.key_decoded_start + pair.key_decoded_len) as usize];
                            emit_escaped_utf8_string(kb, out);
                        } else {
                            out.extend_from_slice(&self.src[pair.key_raw_start as usize..(pair.key_raw_start + pair.key_raw_len) as usize]);
                        }
                        if compact {
                            out.push(b':');
                        } else {
                            out.extend_from_slice(b": ");
                        }
                        self.emit(pair.val_idx, indent, level + 1, sort_keys, sort_arrays, compact, out, cancel, checks)?;
                    }
                }
                if !compact {
                    out.push(b'\n');
                    push_indent(out, level * indent);
                }
                out.push(b'}');
            }
        }
        Ok(())
    }
}

#[inline]
fn emit_escaped_utf8_string(bytes: &[u8], out: &mut Vec<u8>) {
    static HEX: &[u8; 16] = b"0123456789abcdef";
    out.push(b'"');
    let mut start = 0usize;
    for (i, &b) in bytes.iter().enumerate() {
        let esc: Option<&[u8]> = match b {
            b'"' => Some(b"\\\""),
            b'\\' => Some(b"\\\\"),
            0x08 => Some(b"\\b"),
            0x0C => Some(b"\\f"),
            b'\n' => Some(b"\\n"),
            b'\r' => Some(b"\\r"),
            b'\t' => Some(b"\\t"),
            0x00..=0x1F => None,
            _ => continue,
        };
        if i > start {
            out.extend_from_slice(&bytes[start..i]);
        }
        if let Some(seq) = esc {
            out.extend_from_slice(seq);
        } else {
            out.extend_from_slice(&[b'\\', b'u', b'0', b'0', HEX[(b >> 4) as usize], HEX[(b & 0xF) as usize]]);
        }
        start = i + 1;
    }
    if start < bytes.len() {
        out.extend_from_slice(&bytes[start..]);
    }
    out.push(b'"');
}

#[inline(always)]
fn push_indent(out: &mut Vec<u8>, count: usize) {
    static SPACES: [u8; 64] = [b' '; 64];
    let mut rem = count;
    while rem >= 64 {
        out.extend_from_slice(&SPACES);
        rem -= 64;
    }
    if rem > 0 {
        out.extend_from_slice(&SPACES[..rem]);
    }
}

#[inline(always)]
fn parse_hex4(b: &[u8]) -> u16 {
    let mut v = 0u16;
    for &c in b {
        v = (v << 4)
            | match c {
                b'0'..=b'9' => (c - b'0') as u16,
                b'a'..=b'f' => (c - b'a' + 10) as u16,
                b'A'..=b'F' => (c - b'A' + 10) as u16,
                _ => 0,
            };
    }
    v
}

#[inline(always)]
fn fnv1a_64(bytes: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for &b in bytes {
        h ^= b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    h
}

fn line_col_at(src: &[u8], byte_offset: usize) -> (usize, usize) {
    let end = byte_offset.min(src.len());
    let mut line = 1usize;
    let mut last_nl = 0usize;
    for (i, &b) in src[..end].iter().enumerate() {
        if b == b'\n' {
            line += 1;
            last_nl = i + 1;
        }
    }
    let col = String::from_utf8_lossy(&src[last_nl..end]).chars().count() + 1;
    (line, col)
}

pub(crate) fn format_json_internal(
    src: &[u8],
    indent: usize,
    sort_keys: bool,
    sort_arrays: bool,
    compact: bool,
    cancel: *const u8,
) -> Result<(Vec<u8>, Vec<String>), Result<JsonError, i32>> {
    let mut parser = TapeParser::new(src, cancel, MAX_JSON_DEPTH);
    let root = parser.parse_value(0, true)?;
    parser.skip_ws();
    if parser.pos < src.len() {
        return Err(Ok(JsonError::syntax(parser.pos, "JSON 根节点后存在多余内容")));
    }
    let mut out = Vec::with_capacity(if compact { src.len() } else { src.len() + src.len() / 2 });
    let mut checks = 0usize;
    if let Err(c) = parser.emit(root, indent, 0, sort_keys, sort_arrays, compact, &mut out, cancel, &mut checks) {
        return Err(Err(c));
    }
    Ok((out, parser.duplicate_keys))
}

/// Binary output format on success (code=0):
/// [dup_count: u32 LE]
/// for each dup: [len: u32 LE][utf8 bytes]
/// [formatted_len: u32 LE][formatted utf8 bytes]
/// On error (code=1 syntax, code=2 resource_limit): JSON error metadata {"line":..,"col":..,"byte":..,"msg":..}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_json_format(
    ptr: *const u8,
    len: usize,
    indent: u32,
    sort_keys: u8,
    sort_arrays: u8,
    compact: u8,
    cancel: *const u8,
) -> XtBuf {
    let src = unsafe { input_slice(ptr, len) };
    match format_json_internal(src, indent as usize, sort_keys != 0, sort_arrays != 0, compact != 0, cancel) {
        Ok((formatted, dups)) => {
            let mut extra = 8 + formatted.len();
            for d in &dups { extra += 4 + d.len(); }
            let mut out = Vec::with_capacity(extra);
            out.extend_from_slice(&(dups.len() as u32).to_le_bytes());
            for d in &dups {
                out.extend_from_slice(&(d.len() as u32).to_le_bytes());
                out.extend_from_slice(d.as_bytes());
            }
            out.extend_from_slice(&(formatted.len() as u32).to_le_bytes());
            out.extend_from_slice(&formatted);
            XtBuf::ok(out)
        }
        Err(Err(_)) => XtBuf::cancelled(),
        Err(Ok(err)) => {
            let (line, col) = line_col_at(src, err.byte_offset);
            let payload = json!({
                "line": line,
                "col": col,
                "byte": err.byte_offset,
                "msg": err.message,
            })
            .to_string();
            XtBuf::err(if err.is_resource_limit { 2 } else { 1 }, payload)
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_json_validate(ptr: *const u8, len: usize, max_depth: u32) -> i32 {
    let src = unsafe { input_slice(ptr, len) };
    let mut parser = TapeParser::new(src, std::ptr::null(), max_depth as usize);
    if parser.parse_value(0, false).is_err() {
        return 0;
    }
    parser.skip_ws();
    if parser.pos == src.len() { 1 } else { 0 }
}

/// Fused JSON Structural Diff: formats both sides (parallel when >= 64 KB) + runs diff_aligned_bytes
/// entirely inside Rust in ONE FFI call!
/// Returns code=0 on success, code=-1 on cancel, code=2 to fall back to Swift for diagnostics/limits.
/// Binary output layout:
///   [identical: u8]
///   [l_dup_count: u32 LE][for each: len u32 + utf8]
///   [r_dup_count: u32 LE][for each: len u32 + utf8]
///   [l_fmt_len: u32 LE][l_fmt utf8]
///   [r_fmt_len: u32 LE][r_fmt utf8]
///   [diff_len: u32 LE][diff_aligned_bytes payload (0 bytes when identical=1)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_json_structural_diff(
    l_ptr: *const u8,
    l_len: usize,
    r_ptr: *const u8,
    r_len: usize,
    sort_arrays: u8,
    max_output_bytes: u64,
    max_lines: u32,
    max_lcs_cells: u64,
    cancel: *const u8,
) -> XtBuf {
    if is_cancelled(cancel) {
        return XtBuf::cancelled();
    }
    let l_raw = unsafe { input_slice(l_ptr, l_len) };
    let r_raw = unsafe { input_slice(r_ptr, r_len) };
    let sort_arr = sort_arrays != 0;

    // Trim ASCII whitespace on both sides; bail to Swift if either side is empty
    fn trim_ascii(b: &[u8]) -> &[u8] {
        let mut s = 0;
        let mut e = b.len();
        while s < e && b[s].is_ascii_whitespace() { s += 1; }
        while e > s && b[e - 1].is_ascii_whitespace() { e -= 1; }
        &b[s..e]
    }
    let l_src = trim_ascii(l_raw);
    let r_src = trim_ascii(r_raw);
    if l_src.is_empty() || r_src.is_empty() {
        return XtBuf::err(2, "empty_fallback");
    }

    let cancel_addr = cancel as usize;
    let (l_res, r_res) = if l_src.len() + r_src.len() >= 65_536 {
        std::thread::scope(|s| {
            let h = s.spawn(move || {
                format_json_internal(r_src, 2, true, sort_arr, false, cancel_addr as *const u8)
            });
            let left_r = format_json_internal(l_src, 2, true, sort_arr, false, cancel);
            let right_r = h.join().unwrap_or(Err(Err(-1)));
            (left_r, right_r)
        })
    } else {
        (
            format_json_internal(l_src, 2, true, sort_arr, false, cancel),
            format_json_internal(r_src, 2, true, sort_arr, false, cancel),
        )
    };

    let (l_fmt, l_dups) = match l_res {
        Ok(v) => v,
        Err(Err(_)) => return XtBuf::cancelled(),
        Err(Ok(_)) => return XtBuf::err(2, "syntax_fallback"),
    };
    let (r_fmt, r_dups) = match r_res {
        Ok(v) => v,
        Err(Err(_)) => return XtBuf::cancelled(),
        Err(Ok(_)) => return XtBuf::err(2, "syntax_fallback"),
    };

    let limit = max_output_bytes as usize;
    if limit > 0 && (l_fmt.len() > limit || r_fmt.len() > limit) {
        return XtBuf::err(2, "limit_fallback");
    }

    let identical = l_fmt == r_fmt;
    let diff_payload = if identical {
        Vec::new()
    } else {
        match crate::diff_engine::diff_aligned_bytes(&l_fmt, &r_fmt, max_lines as usize, max_lcs_cells as usize, cancel) {
            Ok(d) => d,
            Err(-1) => return XtBuf::cancelled(),
            Err(_) => return XtBuf::err(2, "diff_fallback"),
        }
    };

    let mut cap = 1 + 20 + l_fmt.len() + r_fmt.len() + diff_payload.len();
    for d in &l_dups { cap += 4 + d.len(); }
    for d in &r_dups { cap += 4 + d.len(); }
    let mut out = Vec::with_capacity(cap);
    out.push(if identical { 1 } else { 0 });
    out.extend_from_slice(&(l_dups.len() as u32).to_le_bytes());
    for d in &l_dups {
        out.extend_from_slice(&(d.len() as u32).to_le_bytes());
        out.extend_from_slice(d.as_bytes());
    }
    out.extend_from_slice(&(r_dups.len() as u32).to_le_bytes());
    for d in &r_dups {
        out.extend_from_slice(&(d.len() as u32).to_le_bytes());
        out.extend_from_slice(d.as_bytes());
    }
    out.extend_from_slice(&(l_fmt.len() as u32).to_le_bytes());
    out.extend_from_slice(&l_fmt);
    out.extend_from_slice(&(r_fmt.len() as u32).to_le_bytes());
    out.extend_from_slice(&r_fmt);
    out.extend_from_slice(&(diff_payload.len() as u32).to_le_bytes());
    out.extend_from_slice(&diff_payload);
    XtBuf::ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_sort_keys_and_duplicates() {
        let input = br#"{"b":1,"a":2,"b":3,"nested":{"z":true,"m":[3,1,2]}}"#;
        let (out, dups) = format_json_internal(input, 2, true, false, false, std::ptr::null()).unwrap();
        let text = String::from_utf8(out).unwrap();
        assert_eq!(dups, vec!["b".to_string()]);
        assert!(text.find("\"a\"").unwrap() < text.find("\"b\"").unwrap());
        assert!(text.find("\"m\"").unwrap() < text.find("\"z\"").unwrap());
    }
}
