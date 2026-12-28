use crate::ffi::{XtBuf, input_slice, is_cancelled};
use memchr::{memchr, memchr2};

const MAX_XML_NESTING_DEPTH: usize = 64;

#[derive(Clone, Copy)]
struct Span {
    start: u32,
    end: u32,
}

#[derive(Clone, Copy)]
struct RawAttr {
    name: Span,
    quote: u8,
    value: Span,
    is_xmlns: bool,
}

#[derive(Clone, Copy)]
enum XmlPayload {
    Element { name: Span, attr_start: u32, attr_count: u32, is_self_closing: bool },
    Text { span: Span, is_ws_only: bool },
    CData { span: Span, is_ws_only: bool },
    Comment(Span),
    Pi(Span),
}

struct XmlNode {
    payload: XmlPayload,
    first_child: i32,
    last_child: i32,
    next_sibling: i32,
    has_structured_child: bool,
    has_significant_text: bool,
}

impl XmlNode {
    fn new(payload: XmlPayload) -> Self {
        Self {
            payload,
            first_child: -1,
            last_child: -1,
            next_sibling: -1,
            has_structured_child: false,
            has_significant_text: false,
        }
    }
}

#[inline(always)]
fn is_xml_name_start(b: u8) -> bool {
    b.is_ascii_alphabetic() || b == b'_' || b == b':'
}

#[inline(always)]
fn is_xml_name_char(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_' || b == b':' || b == b'-' || b == b'.'
}

#[inline(always)]
fn span_bytes<'a>(b: &'a [u8], s: Span) -> &'a [u8] {
    &b[s.start as usize..s.end as usize]
}

fn is_valid_entity_ref(b: &[u8], amp: usize) -> Option<usize> {
    let n = b.len();
    let j = amp + 1;
    if j >= n || b[j] == b'#' {
        return None;
    }
    let semi_rel = memchr(b';', &b[j..n.min(j + 8)])?;
    let name = &b[j..j + semi_rel];
    match name {
        b"lt" | b"gt" | b"amp" | b"quot" | b"apos" => Some(j + semi_rel + 1),
        _ => None,
    }
}

fn needs_xml_fallback(b: &[u8]) -> bool {
    let n = b.len();
    let mut i = 0usize;
    while i < n {
        let c = b[i];
        if c < 0x20 {
            if c != 0x09 && c != 0x0A {
                return true;
            }
        } else if c == 0xEF && i + 2 < n && b[i + 1] == 0xBF && (b[i + 2] == 0xBE || b[i + 2] == 0xBF) {
            return true;
        } else if c == b'x' && i + 9 <= n && &b[i..i + 9] == b"xml:space" {
            return true;
        } else if c == b'<' && i + 2 < n && b[i + 1] == b'!' && b[i + 2] != b'-' && b[i + 2] != b'[' {
            return true;
        }
        i += 1;
    }
    false
}

fn is_valid_xml_decl(b: &[u8], start: usize, end: usize) -> bool {
    let mut i = start + 5;
    if i >= end || !matches!(b[i], b' ' | b'\t' | b'\n') {
        return false;
    }
    while i < end && matches!(b[i], b' ' | b'\t' | b'\n') { i += 1; }
    if i + 7 > end || &b[i..i + 7] != b"version" {
        return false;
    }
    i += 7;
    while i < end && matches!(b[i], b' ' | b'\t' | b'\n') { i += 1; }
    if i >= end || b[i] != b'=' { return false; }
    i += 1;
    while i < end && matches!(b[i], b' ' | b'\t' | b'\n') { i += 1; }
    if i >= end || !matches!(b[i], b'"' | b'\'') { return false; }
    let q = b[i];
    i += 1;
    if i + 3 >= end || &b[i..i + 3] != b"1.0" || b[i + 3] != q { return false; }
    i += 4;
    let mut saw_enc = false;
    let mut saw_sa = false;
    while i < end {
        let ws = i;
        while i < end && matches!(b[i], b' ' | b'\t' | b'\n') { i += 1; }
        if i == end { return true; }
        if i == ws { return false; }
        let ks = i;
        while i < end && is_xml_name_char(b[i]) { i += 1; }
        let key = &b[ks..i];
        let is_sa = if key == b"encoding" {
            if saw_enc || saw_sa { return false; }
            saw_enc = true;
            false
        } else if key == b"standalone" {
            if saw_sa { return false; }
            saw_sa = true;
            true
        } else {
            return false;
        };
        while i < end && matches!(b[i], b' ' | b'\t' | b'\n') { i += 1; }
        if i >= end || b[i] != b'=' { return false; }
        i += 1;
        while i < end && matches!(b[i], b' ' | b'\t' | b'\n') { i += 1; }
        if i >= end || !matches!(b[i], b'"' | b'\'') { return false; }
        let aq = b[i];
        i += 1;
        let vs = i;
        while i < end && b[i] != aq { i += 1; }
        if i >= end || i == vs { return false; }
        if is_sa && !matches!(&b[vs..i], b"yes" | b"no") { return false; }
        i += 1;
    }
    true
}

fn find_2(b: &[u8], from: usize, c0: u8, c1: u8) -> Option<usize> {
    let mut i = from;
    while i + 1 < b.len() {
        let rel = memchr(c0, &b[i..b.len() - 1])?;
        i += rel;
        if b[i + 1] == c1 { return Some(i); }
        i += 1;
    }
    None
}

fn find_3(b: &[u8], from: usize, c0: u8, c1: u8, c2: u8) -> Option<usize> {
    let mut i = from;
    while i + 2 < b.len() {
        let rel = memchr(c0, &b[i..b.len() - 2])?;
        i += rel;
        if b[i + 1] == c1 && b[i + 2] == c2 { return Some(i); }
        i += 1;
    }
    None
}

fn may_only_ws_and_refs(b: &[u8], start: usize, end: usize) -> bool {
    let mut i = start;
    while i < end {
        let c = b[i];
        if matches!(c, b' ' | b'\t' | b'\n' | b'\r') {
            i += 1;
            continue;
        }
        if c == b'&' {
            let Some(rel) = memchr(b';', &b[i + 1..end]) else { return false };
            i = i + 1 + rel + 1;
            continue;
        }
        return false;
    }
    true
}

struct XmlByteOut {
    buf: Vec<u8>,
    limit: usize,
    cancel: *const u8,
    ops: usize,
}

impl XmlByteOut {
    #[inline(always)]
    fn reserve_checked(&mut self, add: usize) -> Result<(), i32> {
        if add > self.limit.saturating_sub(self.buf.len()) {
            return Err(4);
        }
        if (self.ops & 511) == 0 && is_cancelled(self.cancel) {
            return Err(-1);
        }
        self.ops += 1;
        Ok(())
    }

    #[inline(always)]
    fn push(&mut self, c: u8) -> Result<(), i32> {
        self.reserve_checked(1)?;
        self.buf.push(c);
        Ok(())
    }

    #[inline(always)]
    fn push_slice(&mut self, s: &[u8]) -> Result<(), i32> {
        if s.is_empty() { return Ok(()); }
        self.reserve_checked(s.len())?;
        self.buf.extend_from_slice(s);
        Ok(())
    }

    #[inline(always)]
    fn push_spaces(&mut self, count: usize) -> Result<(), i32> {
        static SPACES: [u8; 64] = [b' '; 64];
        if count == 0 { return Ok(()); }
        self.reserve_checked(count)?;
        let mut rem = count;
        while rem >= 64 {
            self.buf.extend_from_slice(&SPACES);
            rem -= 64;
        }
        if rem > 0 {
            self.buf.extend_from_slice(&SPACES[..rem]);
        }
        Ok(())
    }
}

fn write_xml_attr(attr: RawAttr, b: &[u8], out: &mut XmlByteOut) -> Result<(), i32> {
    out.push(b' ')?;
    out.push_slice(span_bytes(b, attr.name))?;
    out.push(b'=')?;
    out.push(attr.quote)?;
    let val = span_bytes(b, attr.value);
    let mut seg = 0usize;
    let mut i = 0usize;
    while i < val.len() {
        let c = val[i];
        if c == b'>' {
            out.push_slice(&val[seg..i])?;
            out.push_slice(b"&gt;")?;
            seg = i + 1;
        } else if c == b'\t' || c == b'\n' {
            out.push_slice(&val[seg..i])?;
            out.push(b' ')?;
            seg = i + 1;
        }
        i += 1;
    }
    out.push_slice(&val[seg..])?;
    out.push(attr.quote)
}

fn write_xml_text(b: &[u8], span: Span, out: &mut XmlByteOut) -> Result<(), i32> {
    let s = span_bytes(b, span);
    let mut seg = 0usize;
    while let Some(rel) = memchr(b'>', &s[seg..]) {
        out.push_slice(&s[seg..seg + rel])?;
        out.push_slice(b"&gt;")?;
        seg += rel + 1;
    }
    out.push_slice(&s[seg..])
}

fn render_xml_elem(
    idx: usize,
    level: usize,
    indent: usize,
    minify: bool,
    compact_sub: bool,
    b: &[u8],
    nodes: &[XmlNode],
    attrs: &[RawAttr],
    out: &mut XmlByteOut,
) -> Result<(), i32> {
    let node = &nodes[idx];
    let XmlPayload::Element { name, attr_start, attr_count, is_self_closing } = node.payload else {
        return Ok(());
    };
    if !compact_sub && !minify && level > 0 && indent > 0 {
        out.push_spaces(level * indent)?;
    }
    out.push(b'<')?;
    out.push_slice(span_bytes(b, name))?;
    if attr_count > 0 {
        let slice = &attrs[attr_start as usize..(attr_start + attr_count) as usize];
        let has_xmlns = slice.iter().any(|a| a.is_xmlns);
        if has_xmlns {
            for &a in slice { if a.is_xmlns { write_xml_attr(a, b, out)?; } }
            for &a in slice { if !a.is_xmlns { write_xml_attr(a, b, out)?; } }
        } else {
            for &a in slice { write_xml_attr(a, b, out)?; }
        }
    }
    let self_close = is_self_closing && node.first_child < 0;
    if self_close {
        out.push_slice(b"/>")?;
        return Ok(());
    }
    out.push(b'>')?;
    if node.first_child < 0 {
        out.push_slice(b"</")?;
        out.push_slice(span_bytes(b, name))?;
        out.push(b'>')?;
        return Ok(());
    }

    let keep_compact = compact_sub || !node.has_structured_child || (node.has_structured_child && node.has_significant_text);
    if keep_compact {
        let mut c = node.first_child;
        while c >= 0 {
            let child = &nodes[c as usize];
            match child.payload {
                XmlPayload::Element { .. } => {
                    render_xml_elem(c as usize, level + 1, indent, minify, true, b, nodes, attrs, out)?;
                }
                XmlPayload::Text { span, .. } => write_xml_text(b, span, out)?,
                XmlPayload::CData { span, .. } | XmlPayload::Comment(span) | XmlPayload::Pi(span) => {
                    out.push_slice(span_bytes(b, span))?;
                }
            }
            c = child.next_sibling;
        }
        out.push_slice(b"</")?;
        out.push_slice(span_bytes(b, name))?;
        out.push(b'>')?;
        return Ok(());
    }

    if !minify { out.push(b'\n')?; }
    let mut c = node.first_child;
    let mut wrote = false;
    let child_indent = (level + 1) * indent;
    while c >= 0 {
        let child = &nodes[c as usize];
        match child.payload {
            XmlPayload::Text { is_ws_only: true, .. } | XmlPayload::CData { is_ws_only: true, .. } => {}
            XmlPayload::Element { .. } => {
                if !minify && wrote { out.push(b'\n')?; }
                render_xml_elem(c as usize, level + 1, indent, minify, false, b, nodes, attrs, out)?;
                wrote = true;
            }
            XmlPayload::Text { span, .. } => {
                if !minify && wrote { out.push(b'\n')?; }
                if !minify && child_indent > 0 { out.push_spaces(child_indent)?; }
                write_xml_text(b, span, out)?;
                wrote = true;
            }
            XmlPayload::CData { span, .. } | XmlPayload::Comment(span) | XmlPayload::Pi(span) => {
                if !minify && wrote { out.push(b'\n')?; }
                if !minify && child_indent > 0 { out.push_spaces(child_indent)?; }
                out.push_slice(span_bytes(b, span))?;
                wrote = true;
            }
        }
        c = child.next_sibling;
    }
    if !minify {
        out.push(b'\n')?;
        if level > 0 && indent > 0 { out.push_spaces(level * indent)?; }
    }
    out.push_slice(b"</")?;
    out.push_slice(span_bytes(b, name))?;
    out.push(b'>')
}

/// Exact zero-copy Rust port of FastXMLFormatter.
/// Returns code=0 formatted UTF-8, code=2 fallback to Swift, code=4 output limit, code=-1 cancel.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_xml_format(
    ptr: *const u8,
    len: usize,
    indent: u32,
    minify: u8,
    max_output_bytes: u64,
    cancel: *const u8,
) -> XtBuf {
    let b = unsafe { input_slice(ptr, len) };
    if b.is_empty() {
        return XtBuf::ok(Vec::new());
    }
    if b.len() > u32::MAX as usize || needs_xml_fallback(b) {
        return XtBuf::err(2, "fallback");
    }

    let n = b.len();
    let mut nodes: Vec<XmlNode> = Vec::with_capacity((n / 16).max(16));
    let mut attrs: Vec<RawAttr> = Vec::with_capacity((n / 32).max(8));
    nodes.push(XmlNode::new(XmlPayload::Element {
        name: Span { start: 0, end: 0 },
        attr_start: 0,
        attr_count: 0,
        is_self_closing: false,
    }));

    let mut stack: Vec<usize> = Vec::with_capacity(68);
    stack.push(0);
    let mut declared_prefixes: Vec<Vec<(Span, Span)>> = Vec::with_capacity(16);
    let mut root_elems = 0usize;
    let mut i = 0usize;
    let mut step = 0usize;

    let append_child = |nodes: &mut Vec<XmlNode>, parent: usize, child: usize, structured: bool, sig_text: bool| {
        if nodes[parent].first_child < 0 {
            nodes[parent].first_child = child as i32;
        } else {
            let last = nodes[parent].last_child as usize;
            nodes[last].next_sibling = child as i32;
        }
        nodes[parent].last_child = child as i32;
        if structured { nodes[parent].has_structured_child = true; }
        if sig_text { nodes[parent].has_significant_text = true; }
    };

    while i < n {
        if (step & 511) == 0 && is_cancelled(cancel) {
            return XtBuf::cancelled();
        }
        step += 1;
        let Some(&parent) = stack.last() else { return XtBuf::err(2, "fallback"); };
        if b[i] != b'<' {
            let start = i;
            let end_lt = memchr(b'<', &b[i..]).map_or(n, |rel| i + rel);
            let mut ws_only = true;
            let mut saw_non_ent = false;
            let mut saw_amp = false;
            while i < end_lt {
                let c = b[i];
                if c == b']' && i + 2 < end_lt && b[i + 1] == b']' && b[i + 2] == b'>' {
                    return XtBuf::err(2, "fallback");
                }
                if c == b'&' {
                    ws_only = false;
                    saw_amp = true;
                    let Some(after) = is_valid_entity_ref(b, i) else { return XtBuf::err(2, "fallback"); };
                    i = after;
                    continue;
                }
                if !matches!(c, b' ' | b'\t' | b'\n') {
                    ws_only = false;
                    saw_non_ent = true;
                }
                i += 1;
            }
            if parent == 0 {
                if !ws_only { return XtBuf::err(2, "fallback"); }
                continue;
            }
            if saw_amp && !saw_non_ent && may_only_ws_and_refs(b, start, i) {
                return XtBuf::err(2, "fallback");
            }
            let idx = nodes.len();
            nodes.push(XmlNode::new(XmlPayload::Text {
                span: Span { start: start as u32, end: i as u32 },
                is_ws_only: ws_only,
            }));
            append_child(&mut nodes, parent, idx, false, !ws_only);
            continue;
        }

        if i + 1 >= n { return XtBuf::err(2, "fallback"); }
        let next = b[i + 1];

        if next == b'/' {
            if stack.len() <= 1 { return XtBuf::err(2, "fallback"); }
            let cs = i + 2;
            let mut cur = cs;
            while cur < n && is_xml_name_char(b[cur]) { cur += 1; }
            if cur == cs { return XtBuf::err(2, "fallback"); }
            let close_name = &b[cs..cur];
            while cur < n && matches!(b[cur], b' ' | b'\t' | b'\n') { cur += 1; }
            if cur >= n || b[cur] != b'>' { return XtBuf::err(2, "fallback"); }
            let open_idx = stack.pop().unwrap();
            declared_prefixes.pop();
            let XmlPayload::Element { name, .. } = nodes[open_idx].payload else {
                return XtBuf::err(2, "fallback");
            };
            if span_bytes(b, name) != close_name {
                return XtBuf::err(2, "fallback");
            }
            i = cur + 1;
            continue;
        }

        if next == b'?' {
            let start = i;
            let Some(end_pos) = find_2(b, i + 2, b'?', b'>') else { return XtBuf::err(2, "fallback"); };
            let ts = start + 2;
            if ts >= end_pos || !is_xml_name_start(b[ts]) || b[ts] == b':' {
                return XtBuf::err(2, "fallback");
            }
            let mut te = ts + 1;
            while te < end_pos && is_xml_name_char(b[te]) {
                if b[te] == b':' { return XtBuf::err(2, "fallback"); }
                te += 1;
            }
            let t = &b[ts..te];
            if t.eq_ignore_ascii_case(b"xml") {
                if start != 0 || t != b"xml" || !is_valid_xml_decl(b, start, end_pos) {
                    return XtBuf::err(2, "fallback");
                }
            } else if te < end_pos && !matches!(b[te], b' ' | b'\t' | b'\n') {
                return XtBuf::err(2, "fallback");
            }
            i = end_pos + 2;
            let idx = nodes.len();
            nodes.push(XmlNode::new(XmlPayload::Pi(Span { start: start as u32, end: i as u32 })));
            append_child(&mut nodes, parent, idx, true, false);
            continue;
        }

        if next == b'!' {
            let start = i;
            if i + 3 < n && b[i + 2] == b'-' && b[i + 3] == b'-' {
                let bs = i + 4;
                let Some(ep) = find_3(b, bs, b'-', b'-', b'>') else { return XtBuf::err(2, "fallback"); };
                if ep > bs && b[ep - 1] == b'-' { return XtBuf::err(2, "fallback"); }
                if find_2(&b[..ep], bs, b'-', b'-').is_some() { return XtBuf::err(2, "fallback"); }
                i = ep + 3;
                let idx = nodes.len();
                nodes.push(XmlNode::new(XmlPayload::Comment(Span { start: start as u32, end: i as u32 })));
                append_child(&mut nodes, parent, idx, true, false);
                continue;
            }
            if i + 8 < n && &b[i + 2..i + 9] == b"[CDATA[" {
                if parent == 0 { return XtBuf::err(2, "fallback"); }
                let cs = i + 9;
                let Some(ep) = find_3(b, cs, b']', b']', b'>') else { return XtBuf::err(2, "fallback"); };
                let ws_only = b[cs..ep].iter().all(|&c| matches!(c, b' ' | b'\t' | b'\n'));
                i = ep + 3;
                let idx = nodes.len();
                nodes.push(XmlNode::new(XmlPayload::CData {
                    span: Span { start: start as u32, end: i as u32 },
                    is_ws_only: ws_only,
                }));
                append_child(&mut nodes, parent, idx, false, !ws_only);
                continue;
            }
            return XtBuf::err(2, "fallback");
        }

        // Start / self-closing element
        let ns = i + 1;
        if ns >= n || !is_xml_name_start(b[ns]) { return XtBuf::err(2, "fallback"); }
        let mut cur = ns + 1;
        while cur < n && is_xml_name_char(b[cur]) { cur += 1; }
        let name_span = Span { start: ns as u32, end: cur as u32 };
        if parent == 0 {
            root_elems += 1;
            if root_elems != 1 { return XtBuf::err(2, "fallback"); }
        }
        if stack.len() > MAX_XML_NESTING_DEPTH { return XtBuf::err(2, "fallback"); }

        let attr_start = attrs.len();
        let mut self_closing = false;
        let mut elem_prefixes: Vec<(Span, Span)> = Vec::new();

        while cur < n {
            let ws = cur;
            while cur < n && matches!(b[cur], b' ' | b'\t' | b'\n') { cur += 1; }
            if cur >= n { return XtBuf::err(2, "fallback"); }
            if b[cur] == b'>' { cur += 1; break; }
            if b[cur] == b'/' {
                if cur + 1 >= n || b[cur + 1] != b'>' { return XtBuf::err(2, "fallback"); }
                self_closing = true;
                cur += 2;
                break;
            }
            if cur == ws { return XtBuf::err(2, "fallback"); }
            let ans = cur;
            if !is_xml_name_start(b[ans]) { return XtBuf::err(2, "fallback"); }
            cur += 1;
            while cur < n && is_xml_name_char(b[cur]) { cur += 1; }
            let ane = cur;
            let a_name = Span { start: ans as u32, end: ane as u32 };
            let a_bytes = &b[ans..ane];
            if attrs[attr_start..].iter().any(|a| span_bytes(b, a.name) == a_bytes) {
                return XtBuf::err(2, "fallback");
            }
            while cur < n && matches!(b[cur], b' ' | b'\t' | b'\n') { cur += 1; }
            if cur >= n || b[cur] != b'=' { return XtBuf::err(2, "fallback"); }
            cur += 1;
            while cur < n && matches!(b[cur], b' ' | b'\t' | b'\n') { cur += 1; }
            if cur >= n { return XtBuf::err(2, "fallback"); }
            let q = b[cur];
            if q != b'"' && q != b'\'' { return XtBuf::err(2, "fallback"); }
            cur += 1;
            let vs = cur;
            let mut scan = cur;
            while scan < n && b[scan] != q {
                let vc = b[scan];
                if vc == b'<' { return XtBuf::err(2, "fallback"); }
                if vc == b'&' {
                    if q == b'\'' && scan + 5 < n && &b[scan + 1..scan + 6] == b"apos;" {
                        return XtBuf::err(2, "fallback");
                    }
                    let Some(after) = is_valid_entity_ref(b, scan) else { return XtBuf::err(2, "fallback"); };
                    scan = after;
                    continue;
                }
                scan += 1;
            }
            if scan >= n { return XtBuf::err(2, "fallback"); }
            let ve = scan;
            cur = ve + 1;

            let is_xmlns = a_bytes == b"xmlns" || a_bytes.starts_with(b"xmlns:");
            if is_xmlns {
                if q == b'\'' { return XtBuf::err(2, "fallback"); }
                if a_bytes.len() > 5 {
                    if a_bytes.len() <= 6 || ve == vs { return XtBuf::err(2, "fallback"); }
                    let p_bytes = &a_bytes[6..];
                    if p_bytes.contains(&b':') || p_bytes == b"xmlns" || p_bytes == b"xml" {
                        return XtBuf::err(2, "fallback");
                    }
                    elem_prefixes.push((
                        Span { start: (ans + 6) as u32, end: ane as u32 },
                        Span { start: vs as u32, end: ve as u32 },
                    ));
                }
            }
            attrs.push(RawAttr {
                name: a_name,
                quote: q,
                value: Span { start: vs as u32, end: ve as u32 },
                is_xmlns,
            });
        }

        declared_prefixes.push(elem_prefixes);
        // Validate namespace prefixes on element and attributes (only if ':' present — zero cost on normal XML!)
        let validate_ns = |sp: Span, scopes: &[Vec<(Span, Span)>]| -> Option<Option<(Option<Span>, Span)>> {
            let s = span_bytes(b, sp);
            let Some(colon) = memchr(b':', s) else { return Some(None); };
            if colon == 0 || colon == s.len() - 1 || memchr(b':', &s[colon + 1..]).is_some() {
                return None;
            }
            let pref = &s[..colon];
            let local = Span { start: sp.start + colon as u32 + 1, end: sp.end };
            if pref == b"xml" {
                return Some(Some((None, local)));
            }
            for scope in scopes.iter().rev() {
                for &(p, u) in scope {
                    if span_bytes(b, p) == pref {
                        return Some(Some((Some(u), local)));
                    }
                }
            }
            None
        };
        if validate_ns(name_span, &declared_prefixes).is_none() {
            return XtBuf::err(2, "fallback");
        }
        let mut expanded: Vec<(Option<Span>, Span)> = Vec::new();
        for a in &attrs[attr_start..] {
            if !a.is_xmlns {
                let Some(ns_info) = validate_ns(a.name, &declared_prefixes) else {
                    return XtBuf::err(2, "fallback");
                };
                if let Some((uri, local)) = ns_info {
                    for &(pu, pl) in &expanded {
                        let same_u = match (pu, uri) {
                            (None, None) => true,
                            (Some(x), Some(y)) => span_bytes(b, x) == span_bytes(b, y),
                            _ => false,
                        };
                        if same_u && span_bytes(b, pl) == span_bytes(b, local) {
                            return XtBuf::err(2, "fallback");
                        }
                    }
                    expanded.push((uri, local));
                }
            }
        }

        let attr_count = (attrs.len() - attr_start) as u32;
        let idx = nodes.len();
        nodes.push(XmlNode::new(XmlPayload::Element {
            name: name_span,
            attr_start: attr_start as u32,
            attr_count,
            is_self_closing: self_closing,
        }));
        append_child(&mut nodes, parent, idx, true, false);
        if self_closing {
            declared_prefixes.pop();
        } else {
            stack.push(idx);
        }
        i = cur;
    }

    if stack.len() != 1 || root_elems != 1 {
        return XtBuf::err(2, "fallback");
    }

    let is_min = minify != 0;
    let limit = if max_output_bytes == 0 { 60 * 1024 * 1024 } else { max_output_bytes as usize };
    let mut out = XmlByteOut {
        buf: Vec::with_capacity((n + if is_min { 0 } else { n / 4 }).min(limit)),
        limit,
        cancel,
        ops: 0,
    };

    let mut c = nodes[0].first_child;
    let mut wrote_top = false;
    while c >= 0 {
        let child = &nodes[c as usize];
        let r = match child.payload {
            XmlPayload::Text { .. } => Ok(()),
            XmlPayload::Element { .. } => {
                if wrote_top { let _ = out.push(b'\n'); }
                wrote_top = true;
                render_xml_elem(c as usize, 0, indent as usize, is_min, false, b, &nodes, &attrs, &mut out)
            }
            XmlPayload::Comment(sp) | XmlPayload::Pi(sp) | XmlPayload::CData { span: sp, .. } => {
                if wrote_top { let _ = out.push(b'\n'); }
                wrote_top = true;
                out.push_slice(span_bytes(b, sp))
            }
        };
        if let Err(code) = r {
            return if code == -1 { XtBuf::cancelled() } else { XtBuf::err(code, "limit") };
        }
        c = child.next_sibling;
    }

    if is_cancelled(cancel) {
        return XtBuf::cancelled();
    }
    XtBuf::ok(out.buf)
}

// ============================================================================
// Exact zero-copy Rust port of SQLLexer + SQLFormatting.validate + SQLFormatter
// Returns code=0 formatted UTF-8, code=2 fallback to Swift (diagnostics/exotic),
// code=4 output byte limit exceeded, code=-1 cancelled.
// ============================================================================

#[derive(Clone, Copy, PartialEq, Eq)]
enum SqlTokKind {
    Word,
    Number,
    StringLit,
    Comment,
    Symbol,
}

#[derive(Clone, Copy)]
struct SqlTok {
    kind: SqlTokKind,
    start: u32,
    end: u32,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum KwId {
    With, Select, Distinct, From, Where, GroupBy, OrderBy,
    Having, Limit, Offset, Fetch, Returning,
    Join, LeftJoin, RightJoin, InnerJoin, FullJoin, CrossJoin,
    LeftOuterJoin, RightOuterJoin, FullOuterJoin,
    On, And, Or,
    Union, UnionAll, Except, Intersect,
    InsertInto, Update, DeleteFrom, AlterTable, CreateTable,
    OnUpdate, OnDelete, OnConflict,
    SetNull, SetDefault,
    Between, Over, Partition,
    Values, Set,
    Case, When, Else, End,
    In, Exists, Other,
}

struct KwMatch {
    id: KwId,
    upper: &'static [u8],
    lower: &'static [u8],
    len: usize,
}

#[inline(always)]
fn eq_upper(word: &[u8], upper: &[u8]) -> bool {
    word.len() == upper.len() && word.iter().zip(upper.iter()).all(|(&a, &b)| a.to_ascii_uppercase() == b)
}

#[inline(always)]
fn is_sql_stmt_kw(w: &[u8]) -> bool {
    match w.len() {
        4 => eq_upper(w, b"WITH") || eq_upper(w, b"DROP"),
        5 => eq_upper(w, b"ALTER") || eq_upper(w, b"MERGE") || eq_upper(w, b"BEGIN"),
        6 => eq_upper(w, b"SELECT") || eq_upper(w, b"INSERT") || eq_upper(w, b"UPDATE")
            || eq_upper(w, b"DELETE") || eq_upper(w, b"CREATE") || eq_upper(w, b"COMMIT"),
        7 => eq_upper(w, b"EXPLAIN"),
        8 => eq_upper(w, b"TRUNCATE") || eq_upper(w, b"ROLLBACK"),
        _ => false,
    }
}

#[inline(always)]
fn is_sql_clause_boundary(b: &[u8], tok: SqlTok) -> bool {
    match tok.kind {
        SqlTokKind::Symbol => &b[tok.start as usize..tok.end as usize] == b";",
        SqlTokKind::Word => {
            let w = &b[tok.start as usize..tok.end as usize];
            match w.len() {
                4 => eq_upper(w, b"FROM"),
                5 => eq_upper(w, b"WHERE") || eq_upper(w, b"GROUP") || eq_upper(w, b"ORDER")
                    || eq_upper(w, b"LIMIT") || eq_upper(w, b"UNION"),
                6 => eq_upper(w, b"HAVING") || eq_upper(w, b"OFFSET") || eq_upper(w, b"EXCEPT"),
                9 => eq_upper(w, b"INTERSECT"),
                _ => false,
            }
        }
        _ => false,
    }
}

fn lex_sql_fast(b: &[u8], cancel: *const u8) -> Result<Vec<SqlTok>, i32> {
    let n = b.len();
    let mut toks: Vec<SqlTok> = Vec::with_capacity((n / 5).max(16));
    let mut pos = 0usize;
    let mut steps = 0usize;
    while pos < n {
        if (steps & 511) == 0 && is_cancelled(cancel) { return Err(-1); }
        steps += 1;
        let start = pos;
        let c = b[pos];
        if c == b' ' || (c >= 0x09 && c <= 0x0D) {
            pos += 1;
            while pos < n && (b[pos] == b' ' || (b[pos] >= 0x09 && b[pos] <= 0x0D)) { pos += 1; }
            continue;
        }
        if c >= 0x80 {
            return Err(2); // non-ASCII outside string/comment -> Swift fallback for exact Unicode ws/letter
        }
        if c == b'\'' || c == b'"' || c == b'`' {
            // Check UESCAPE preceding single quote -> bail to Swift
            if c == b'\'' && toks.len() >= 2 {
                // fast check if last non-comment word is UESCAPE
                let mut k = toks.len();
                while k > 0 && toks[k - 1].kind == SqlTokKind::Comment { k -= 1; }
                if k > 0 && toks[k - 1].kind == SqlTokKind::Word
                    && eq_upper(&b[toks[k - 1].start as usize..toks[k - 1].end as usize], b"UESCAPE")
                {
                    return Err(2);
                }
            }
            pos += 1;
            let mut closed = false;
            while pos < n {
                let ch = b[pos];
                if ch == c {
                    pos += 1;
                    if pos < n && b[pos] == c { pos += 1; continue; }
                    // Check continued single-quoted string across newline -> Swift fallback
                    if c == b'\'' {
                        let mut probe = pos;
                        let mut has_nl = false;
                        while probe < n && (b[probe] == b' ' || (b[probe] >= 0x09 && b[probe] <= 0x0D)) {
                            if b[probe] == b'\n' || b[probe] == b'\r' { has_nl = true; }
                            probe += 1;
                        }
                        if has_nl && probe < n && b[probe] == b'\'' {
                            return Err(2);
                        }
                    }
                    closed = true;
                    break;
                }
                if ch == b'\\' && pos + 1 < n {
                    if b[pos + 1] >= 0x80 { return Err(2); }
                    pos += 2;
                    continue;
                }
                pos += 1;
            }
            if !closed { return Err(2); }
            toks.push(SqlTok { kind: SqlTokKind::StringLit, start: start as u32, end: pos as u32 });
            continue;
        }
        if c == b'$' {
            if pos + 1 < n && b[pos + 1].is_ascii_digit() {
                pos += 2;
                while pos < n && b[pos].is_ascii_digit() { pos += 1; }
                toks.push(SqlTok { kind: SqlTokKind::Word, start: start as u32, end: pos as u32 });
                continue;
            }
            return Err(2); // dollar-quoted or exotic -> Swift fallback
        }
        if c == b':' && pos + 1 < n && (b[pos + 1].is_ascii_alphabetic() || b[pos + 1] == b'_') {
            pos += 2;
            while pos < n && (b[pos].is_ascii_alphanumeric() || b[pos] == b'_') { pos += 1; }
            toks.push(SqlTok { kind: SqlTokKind::Word, start: start as u32, end: pos as u32 });
            continue;
        }
        if c == b'[' {
            pos += 1;
            let mut closed = false;
            while pos < n {
                if b[pos] == b']' {
                    pos += 1;
                    if pos < n && b[pos] == b']' { pos += 1; continue; }
                    closed = true;
                    break;
                }
                pos += 1;
            }
            if !closed { return Err(2); }
            toks.push(SqlTok { kind: SqlTokKind::StringLit, start: start as u32, end: pos as u32 });
            continue;
        }
        if c == b'-' && pos + 1 < n && b[pos + 1] == b'-' {
            if let Some(rel) = memchr2(b'\n', b'\r', &b[pos..]) {
                pos += rel;
            } else {
                pos = n;
            }
            toks.push(SqlTok { kind: SqlTokKind::Comment, start: start as u32, end: pos as u32 });
            continue;
        }
        if c == b'/' && pos + 1 < n && b[pos + 1] == b'*' {
            let Some(ep) = find_2(b, pos + 2, b'*', b'/') else { return Err(2); };
            pos = ep + 2;
            toks.push(SqlTok { kind: SqlTokKind::Comment, start: start as u32, end: pos as u32 });
            continue;
        }
        // Prefixed string literals: b' n' x' e' u&' u&"
        if matches!(c, b'b' | b'B' | b'n' | b'N' | b'x' | b'X' | b'e' | b'E') && pos + 1 < n && b[pos + 1] == b'\'' {
            return Err(2);
        }
        if matches!(c, b'u' | b'U') && pos + 2 < n && b[pos + 1] == b'&' && matches!(b[pos + 2], b'\'' | b'"') {
            return Err(2);
        }
        if c.is_ascii_alphabetic() || c == b'_'
            || (c == b'@' && pos + 1 < n && (b[pos + 1].is_ascii_alphanumeric() || b[pos + 1] == b'_' || b[pos + 1] == b'@'))
        {
            pos += 1;
            while pos < n {
                let nc = b[pos];
                if nc.is_ascii_alphanumeric() || nc == b'_' || nc == b'$' || nc == b'@' {
                    pos += 1;
                } else if nc >= 0x80 {
                    return Err(2);
                } else {
                    break;
                }
            }
            toks.push(SqlTok { kind: SqlTokKind::Word, start: start as u32, end: pos as u32 });
            continue;
        }
        if c.is_ascii_digit() {
            if c == b'0' && pos + 2 < n && matches!(b[pos + 1], b'x' | b'X') && b[pos + 2].is_ascii_hexdigit() {
                pos += 2;
                while pos < n && b[pos].is_ascii_hexdigit() { pos += 1; }
            } else {
                while pos < n && (b[pos].is_ascii_digit() || b[pos] == b'.') { pos += 1; }
                if pos < n && matches!(b[pos], b'e' | b'E') {
                    let mut ec = pos + 1;
                    if ec < n && matches!(b[ec], b'+' | b'-') { ec += 1; }
                    if ec < n && b[ec].is_ascii_digit() {
                        pos = ec + 1;
                        while pos < n && b[pos].is_ascii_digit() { pos += 1; }
                    }
                }
            }
            toks.push(SqlTok { kind: SqlTokKind::Number, start: start as u32, end: pos as u32 });
            continue;
        }
        // Symbols (3-char, 2-char, 1-char)
        if pos + 2 < n && ((c == b'-' && b[pos + 1] == b'>' && b[pos + 2] == b'>')
            || (c == b'#' && b[pos + 1] == b'>' && b[pos + 2] == b'>'))
        {
            pos += 3;
        } else if pos + 1 < n && matches!(
            (c, b[pos + 1]),
            (b'<', b'=') | (b'>', b'=') | (b'<', b'>') | (b'!', b'=') | (b'|', b'|') | (b':', b':')
            | (b'-', b'>') | (b'=', b'>') | (b'@', b'>') | (b'<', b'@') | (b'#', b'>')
            | (b'?', b'&') | (b'?', b'|') | (b'&', b'&') | (b'<', b'<') | (b'>', b'>')
        ) {
            pos += 2;
        } else {
            if pos + 1 < n && b[pos + 1] >= 0x80 { return Err(2); }
            pos += 1;
        }
        toks.push(SqlTok { kind: SqlTokKind::Symbol, start: start as u32, end: pos as u32 });
    }
    Ok(toks)
}

fn validate_sql_fast(b: &[u8], toks: &[SqlTok]) -> bool {
    if toks.is_empty() { return false; }
    let mut depth = 0i32;
    let mut has_stmt = false;
    for &t in toks {
        match t.kind {
            SqlTokKind::Symbol => {
                let s = &b[t.start as usize..t.end as usize];
                if s == b"(" { depth += 1; }
                else if s == b")" {
                    if depth == 0 { return false; }
                    depth -= 1;
                }
            }
            SqlTokKind::Word => {
                if !has_stmt && is_sql_stmt_kw(&b[t.start as usize..t.end as usize]) {
                    has_stmt = true;
                }
            }
            _ => {}
        }
    }
    if depth != 0 || !has_stmt { return false; }

    let next_sig = |slice: &[SqlTok], after: usize| -> Option<usize> {
        let mut d = 0i32;
        let mut idx = after;
        while idx < slice.len() {
            let t = slice[idx];
            match t.kind {
                SqlTokKind::Symbol => {
                    let s = &b[t.start as usize..t.end as usize];
                    if s == b"(" {
                        if d == 0 { return Some(idx); }
                        d += 1;
                    } else if s == b")" {
                        d = (d - 1).max(0);
                    } else if d == 0 {
                        return Some(idx);
                    }
                }
                SqlTokKind::Comment => {}
                _ => {
                    if d == 0 { return Some(idx); }
                }
            }
            idx += 1;
        }
        None
    };

    // Standalone ORDER BY check
    if let Some(first) = next_sig(toks, 0) {
        if toks[first].kind == SqlTokKind::Word && eq_upper(&b[toks[first].start as usize..toks[first].end as usize], b"ORDER") {
            if let Some(second) = next_sig(toks, first + 1) {
                if toks[second].kind == SqlTokKind::Word && eq_upper(&b[toks[second].start as usize..toks[second].end as usize], b"BY") {
                    return false;
                }
            }
        }
    }

    // Validate SELECT statements split on top-level ';'
    let mut stmt_start = 0usize;
    let mut d = 0i32;
    let check_stmt = |slice: &[SqlTok]| -> bool {
        let mut ld = 0i32;
        let mut sel: Option<usize> = None;
        let mut froms: Vec<usize> = Vec::new();
        let mut orders: Vec<usize> = Vec::new();
        for (idx, &t) in slice.iter().enumerate() {
            if t.kind == SqlTokKind::Symbol {
                let s = &b[t.start as usize..t.end as usize];
                if s == b"(" { ld += 1; continue; }
                if s == b")" { ld = (ld - 1).max(0); continue; }
            }
            if ld != 0 || t.kind != SqlTokKind::Word { continue; }
            let w = &b[t.start as usize..t.end as usize];
            if sel.is_none() && eq_upper(w, b"SELECT") { sel = Some(idx); }
            else if eq_upper(w, b"FROM") { froms.push(idx); }
            else if eq_upper(w, b"ORDER") { orders.push(idx); }
        }
        let Some(sel_idx) = sel else { return true; };
        let has_expr = |after: usize| -> bool {
            let Some(ni) = next_sig(slice, after) else { return false; };
            !is_sql_clause_boundary(b, slice[ni])
        };
        if !has_expr(sel_idx + 1) { return false; }
        for f in froms {
            if !has_expr(f + 1) { return false; }
        }
        for o in orders {
            let Some(bi) = next_sig(slice, o + 1) else { return false; };
            if slice[bi].kind != SqlTokKind::Word || !eq_upper(&b[slice[bi].start as usize..slice[bi].end as usize], b"BY") {
                return false;
            }
            if !has_expr(bi + 1) { return false; }
        }
        true
    };

    for (idx, &t) in toks.iter().enumerate() {
        if t.kind == SqlTokKind::Symbol {
            let s = &b[t.start as usize..t.end as usize];
            if s == b"(" { d += 1; }
            else if s == b")" { d = (d - 1).max(0); }
            else if s == b";" && d == 0 {
                if !check_stmt(&toks[stmt_start..idx]) { return false; }
                stmt_start = idx + 1;
            }
        }
    }
    if stmt_start < toks.len() && !check_stmt(&toks[stmt_start..]) {
        return false;
    }
    true
}

fn peek_word<'a>(b: &'a [u8], toks: &[SqlTok], idx: usize) -> Option<&'a [u8]> {
    let t = *toks.get(idx)?;
    if t.kind == SqlTokKind::Word { Some(&b[t.start as usize..t.end as usize]) } else { None }
}

fn peek_sql_kw(b: &[u8], toks: &[SqlTok], idx: usize) -> Option<KwMatch> {
    let w = peek_word(b, toks, idx)?;
    let len = w.len();
    if !(2..=9).contains(&len) { return None; }
    let w2 = || peek_word(b, toks, idx + 1);
    let w3 = || peek_word(b, toks, idx + 2);
    macro_rules! kw { ($id:ident, $u:literal, $l:literal, $n:literal) => { return Some(KwMatch { id: KwId::$id, upper: $u, lower: $l, len: $n }); }; }
    match w[0].to_ascii_uppercase() {
        b'A' => {
            if len == 2 && eq_upper(w, b"AS") { kw!(Other, b"AS", b"as", 1); }
            if len == 3 {
                if eq_upper(w, b"AND") { kw!(And, b"AND", b"and", 1); }
                if eq_upper(w, b"ALL") { kw!(Other, b"ALL", b"all", 1); }
                if eq_upper(w, b"ASC") { kw!(Other, b"ASC", b"asc", 1); }
            }
            if len == 5 && eq_upper(w, b"ALTER") {
                if w2().is_some_and(|x| eq_upper(x, b"TABLE")) { kw!(AlterTable, b"ALTER TABLE", b"alter table", 2); }
                kw!(Other, b"ALTER", b"alter", 1);
            }
        }
        b'B' => {
            if len == 2 && eq_upper(w, b"BY") { kw!(Other, b"BY", b"by", 1); }
            if len == 5 && eq_upper(w, b"BEGIN") { kw!(Other, b"BEGIN", b"begin", 1); }
            if len == 7 && eq_upper(w, b"BETWEEN") { kw!(Between, b"BETWEEN", b"between", 1); }
        }
        b'C' => {
            if len == 4 && eq_upper(w, b"CASE") { kw!(Case, b"CASE", b"case", 1); }
            if len == 5 && eq_upper(w, b"CROSS") {
                if w2().is_some_and(|x| eq_upper(x, b"JOIN")) { kw!(CrossJoin, b"CROSS JOIN", b"cross join", 2); }
                kw!(Other, b"CROSS", b"cross", 1);
            }
            if len == 6 {
                if eq_upper(w, b"CREATE") {
                    if w2().is_some_and(|x| eq_upper(x, b"TABLE")) { kw!(CreateTable, b"CREATE TABLE", b"create table", 2); }
                    kw!(Other, b"CREATE", b"create", 1);
                }
                if eq_upper(w, b"COMMIT") { kw!(Other, b"COMMIT", b"commit", 1); }
            }
        }
        b'D' => {
            if len == 4 {
                if eq_upper(w, b"DESC") { kw!(Other, b"DESC", b"desc", 1); }
                if eq_upper(w, b"DROP") { kw!(Other, b"DROP", b"drop", 1); }
            }
            if len == 6 && eq_upper(w, b"DELETE") {
                if w2().is_some_and(|x| eq_upper(x, b"FROM")) { kw!(DeleteFrom, b"DELETE FROM", b"delete from", 2); }
                kw!(Other, b"DELETE", b"delete", 1);
            }
            if len == 8 && eq_upper(w, b"DISTINCT") { kw!(Distinct, b"DISTINCT", b"distinct", 1); }
        }
        b'E' => {
            if len == 3 && eq_upper(w, b"END") { kw!(End, b"END", b"end", 1); }
            if len == 4 && eq_upper(w, b"ELSE") { kw!(Else, b"ELSE", b"else", 1); }
            if len == 6 {
                if eq_upper(w, b"EXISTS") { kw!(Exists, b"EXISTS", b"exists", 1); }
                if eq_upper(w, b"EXCEPT") { kw!(Except, b"EXCEPT", b"except", 1); }
            }
        }
        b'F' => {
            if len == 4 {
                if eq_upper(w, b"FROM") { kw!(From, b"FROM", b"from", 1); }
                if eq_upper(w, b"FULL") {
                    if let Some(x2) = w2() {
                        if eq_upper(x2, b"OUTER") && w3().is_some_and(|x3| eq_upper(x3, b"JOIN")) {
                            kw!(FullOuterJoin, b"FULL OUTER JOIN", b"full outer join", 3);
                        }
                        if eq_upper(x2, b"JOIN") { kw!(FullJoin, b"FULL JOIN", b"full join", 2); }
                    }
                    kw!(Other, b"FULL", b"full", 1);
                }
            }
            if len == 5 {
                if eq_upper(w, b"FALSE") { kw!(Other, b"FALSE", b"false", 1); }
                if eq_upper(w, b"FETCH") { kw!(Fetch, b"FETCH", b"fetch", 1); }
            }
        }
        b'G' => {
            if len == 5 && eq_upper(w, b"GROUP") {
                if w2().is_some_and(|x| eq_upper(x, b"BY")) { kw!(GroupBy, b"GROUP BY", b"group by", 2); }
                kw!(Other, b"GROUP", b"group", 1);
            }
        }
        b'H' => { if len == 6 && eq_upper(w, b"HAVING") { kw!(Having, b"HAVING", b"having", 1); } }
        b'I' => {
            if len == 2 {
                if eq_upper(w, b"IN") { kw!(In, b"IN", b"in", 1); }
                if eq_upper(w, b"IS") {
                    if w2().is_some_and(|x| eq_upper(x, b"NOT")) { kw!(Other, b"IS NOT", b"is not", 2); }
                    kw!(Other, b"IS", b"is", 1);
                }
            }
            if len == 4 && eq_upper(w, b"INTO") { kw!(Other, b"INTO", b"into", 1); }
            if len == 5 && eq_upper(w, b"INNER") {
                if w2().is_some_and(|x| eq_upper(x, b"JOIN")) { kw!(InnerJoin, b"INNER JOIN", b"inner join", 2); }
                kw!(Other, b"INNER", b"inner", 1);
            }
            if len == 6 && eq_upper(w, b"INSERT") {
                if w2().is_some_and(|x| eq_upper(x, b"INTO")) { kw!(InsertInto, b"INSERT INTO", b"insert into", 2); }
                kw!(Other, b"INSERT", b"insert", 1);
            }
            if len == 9 && eq_upper(w, b"INTERSECT") { kw!(Intersect, b"INTERSECT", b"intersect", 1); }
        }
        b'J' => { if len == 4 && eq_upper(w, b"JOIN") { kw!(Join, b"JOIN", b"join", 1); } }
        b'L' => {
            if len == 4 {
                if eq_upper(w, b"LEFT") {
                    if let Some(x2) = w2() {
                        if eq_upper(x2, b"OUTER") && w3().is_some_and(|x3| eq_upper(x3, b"JOIN")) {
                            kw!(LeftOuterJoin, b"LEFT OUTER JOIN", b"left outer join", 3);
                        }
                        if eq_upper(x2, b"JOIN") { kw!(LeftJoin, b"LEFT JOIN", b"left join", 2); }
                    }
                    kw!(Other, b"LEFT", b"left", 1);
                }
                if eq_upper(w, b"LIKE") { kw!(Other, b"LIKE", b"like", 1); }
            }
            if len == 5 && eq_upper(w, b"LIMIT") { kw!(Limit, b"LIMIT", b"limit", 1); }
        }
        b'N' => {
            if len == 3 && eq_upper(w, b"NOT") { kw!(Other, b"NOT", b"not", 1); }
            if len == 4 && eq_upper(w, b"NULL") { kw!(Other, b"NULL", b"null", 1); }
        }
        b'O' => {
            if len == 2 {
                if eq_upper(w, b"ON") {
                    if let Some(x2) = w2() {
                        if eq_upper(x2, b"UPDATE") { kw!(OnUpdate, b"ON UPDATE", b"on update", 2); }
                        if eq_upper(x2, b"DELETE") { kw!(OnDelete, b"ON DELETE", b"on delete", 2); }
                        if eq_upper(x2, b"CONFLICT") { kw!(OnConflict, b"ON CONFLICT", b"on conflict", 2); }
                    }
                    kw!(On, b"ON", b"on", 1);
                }
                if eq_upper(w, b"OR") { kw!(Or, b"OR", b"or", 1); }
            }
            if len == 4 && eq_upper(w, b"OVER") { kw!(Over, b"OVER", b"over", 1); }
            if len == 5 {
                if eq_upper(w, b"ORDER") {
                    if w2().is_some_and(|x| eq_upper(x, b"BY")) { kw!(OrderBy, b"ORDER BY", b"order by", 2); }
                    kw!(Other, b"ORDER", b"order", 1);
                }
                if eq_upper(w, b"OUTER") { kw!(Other, b"OUTER", b"outer", 1); }
            }
            if len == 6 && eq_upper(w, b"OFFSET") { kw!(Offset, b"OFFSET", b"offset", 1); }
        }
        b'P' => { if len == 9 && eq_upper(w, b"PARTITION") { kw!(Partition, b"PARTITION", b"partition", 1); } }
        b'R' => {
            if len == 5 && eq_upper(w, b"RIGHT") {
                if let Some(x2) = w2() {
                    if eq_upper(x2, b"OUTER") && w3().is_some_and(|x3| eq_upper(x3, b"JOIN")) {
                        kw!(RightOuterJoin, b"RIGHT OUTER JOIN", b"right outer join", 3);
                    }
                    if eq_upper(x2, b"JOIN") { kw!(RightJoin, b"RIGHT JOIN", b"right join", 2); }
                }
                kw!(Other, b"RIGHT", b"right", 1);
            }
            if len == 8 && eq_upper(w, b"ROLLBACK") { kw!(Other, b"ROLLBACK", b"rollback", 1); }
            if len == 9 && eq_upper(w, b"RETURNING") { kw!(Returning, b"RETURNING", b"returning", 1); }
        }
        b'S' => {
            if len == 3 && eq_upper(w, b"SET") {
                if let Some(x2) = w2() {
                    if eq_upper(x2, b"NULL") { kw!(SetNull, b"SET NULL", b"set null", 2); }
                    if eq_upper(x2, b"DEFAULT") { kw!(SetDefault, b"SET DEFAULT", b"set default", 2); }
                }
                kw!(Set, b"SET", b"set", 1);
            }
            if len == 6 && eq_upper(w, b"SELECT") { kw!(Select, b"SELECT", b"select", 1); }
        }
        b'T' => {
            if len == 4 {
                if eq_upper(w, b"THEN") { kw!(Other, b"THEN", b"then", 1); }
                if eq_upper(w, b"TRUE") { kw!(Other, b"TRUE", b"true", 1); }
            }
            if len == 5 && eq_upper(w, b"TABLE") { kw!(Other, b"TABLE", b"table", 1); }
        }
        b'U' => {
            if len == 5 && eq_upper(w, b"UNION") {
                if w2().is_some_and(|x| eq_upper(x, b"ALL")) { kw!(UnionAll, b"UNION ALL", b"union all", 2); }
                kw!(Union, b"UNION", b"union", 1);
            }
            if len == 6 && eq_upper(w, b"UPDATE") { kw!(Update, b"UPDATE", b"update", 1); }
        }
        b'V' => { if len == 6 && eq_upper(w, b"VALUES") { kw!(Values, b"VALUES", b"values", 1); } }
        b'W' => {
            if len == 4 {
                if eq_upper(w, b"WHEN") { kw!(When, b"WHEN", b"when", 1); }
                if eq_upper(w, b"WITH") { kw!(With, b"WITH", b"with", 1); }
            }
            if len == 5 && eq_upper(w, b"WHERE") { kw!(Where, b"WHERE", b"where", 1); }
        }
        _ => {}
    }
    None
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum LastWordKind {
    Other,
    Over,
    InlineParenPrefix,
}

struct SqlFmt<'a> {
    b: &'a [u8],
    toks: &'a [SqlTok],
    indent_width: usize,
    uppercase: bool,
    minify: bool,
    limit: usize,
    cancel: *const u8,
    index: usize,
    out: Vec<u8>,
    has_out_line: bool,
    min_out: Vec<u8>,
    has_min_line: bool,
    cur_min: Vec<u8>,
    cur: Vec<u8>,
    completed_bytes: usize,
    cur_indent: usize,
    block_indent: usize,
    list_indent: Option<usize>,
    cond_indent: Option<usize>,
    inline_paren_depth: usize,
    case_base_indents: Vec<usize>,
    last_word_kind: LastWordKind,
    between_depth: usize,
    over_depth: usize,
    in_create_table: bool,
    create_table_paren_opened: bool,
    err_code: i32,
}

impl<'a> SqlFmt<'a> {
    #[inline(always)]
    fn push_spaces_to_cur(&mut self, n: usize) {
        static SP: [u8; 64] = [b' '; 64];
        let mut r = n;
        while r >= 64 { self.cur.extend_from_slice(&SP); r -= 64; }
        if r > 0 { self.cur.extend_from_slice(&SP[..r]); }
    }

    #[inline(always)]
    fn append_raw(&mut self, val: &[u8]) {
        if self.err_code != 0 { return; }
        let indent_len = if self.cur.is_empty() { self.cur_indent * self.indent_width } else { 0 };
        let added = indent_len + val.len();
        if added > self.limit.saturating_sub(self.completed_bytes + self.cur.len()) {
            self.err_code = 4;
            return;
        }
        if indent_len > 0 { self.push_spaces_to_cur(indent_len); }
        self.cur.extend_from_slice(val);
    }

    #[inline(always)]
    fn trim_trailing_space(&mut self) {
        while self.cur.last() == Some(&b' ') { self.cur.pop(); }
    }

    #[inline(always)]
    fn needs_space_before_word(&self) -> bool {
        let Some(&last) = self.cur.last() else { return false; };
        if last == b':' && self.cur.len() >= 2 && self.cur[self.cur.len() - 2] == b':' {
            return false;
        }
        !matches!(last, b' ' | b'(' | b'.' | b'\n')
    }

    fn append_word(&mut self, val: &[u8], wk: Option<LastWordKind>) {
        if self.needs_space_before_word() { self.append_raw(b" "); }
        self.append_raw(val);
        if let Some(k) = wk { self.last_word_kind = k; }
    }

    fn flush_line(&mut self) {
        while matches!(self.cur.last(), Some(&b' ' | &b'\t')) { self.cur.pop(); }
        if self.cur.last().is_some_and(|&b| b >= 0x80) {
            if let Ok(s) = std::str::from_utf8(&self.cur) {
                let trimmed_len = s.trim_end_matches(|c: char| c.is_whitespace()).len();
                self.cur.truncate(trimmed_len);
            }
        }
        if !self.cur.is_empty() {
            let add = self.cur.len() + if self.has_out_line { 1 } else { 0 };
            if add > self.limit.saturating_sub(self.completed_bytes) {
                self.err_code = 4;
                return;
            }
            self.completed_bytes += add;
            if self.minify {
                let mut s = 0usize;
                while s < self.cur.len() && matches!(self.cur[s], b' ' | b'\t') { s += 1; }
                if s < self.cur.len() {
                    let trimmed = &self.cur[s..];
                    if trimmed.len() >= 2 && trimmed[0] == b'-' && trimmed[1] == b'-' {
                        if !self.cur_min.is_empty() { self.cur_min.push(b' '); }
                        self.cur_min.extend_from_slice(trimmed);
                        if self.has_min_line { self.min_out.push(b'\n'); }
                        self.min_out.extend_from_slice(&self.cur_min);
                        self.has_min_line = true;
                        self.cur_min.clear();
                    } else {
                        if !self.cur_min.is_empty() {
                            let last = *self.cur_min.last().unwrap();
                            let first_close = matches!(trimmed[0], b')' | b',');
                            if last != b'(' && !first_close {
                                self.cur_min.push(b' ');
                            }
                        }
                        self.cur_min.extend_from_slice(trimmed);
                    }
                }
            } else {
                if self.has_out_line { self.out.push(b'\n'); }
                self.out.extend_from_slice(&self.cur);
            }
            self.has_out_line = true;
        }
        self.cur.clear();
    }

    fn start_clause(&mut self, text: &[u8], indent: usize, wk: LastWordKind) {
        self.flush_line();
        self.cur_indent = indent;
        self.append_word(text, Some(wk));
    }

    fn handle_kw(&mut self, kw: KwMatch) {
        let text = if self.uppercase { kw.upper } else { kw.lower };
        let wk = match kw.id {
            KwId::Over => LastWordKind::Over,
            KwId::In | KwId::Exists | KwId::Values => LastWordKind::InlineParenPrefix,
            _ => LastWordKind::Other,
        };
        match kw.id {
            KwId::With => {
                self.list_indent = None;
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
            }
            KwId::Select => {
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
                if !peek_word(self.b, self.toks, self.index).is_some_and(|w| eq_upper(w, b"DISTINCT")) {
                    self.flush_line();
                    self.list_indent = Some(self.block_indent + 1);
                    self.cur_indent = self.block_indent + 1;
                }
            }
            KwId::Distinct => {
                self.append_word(text, Some(wk));
                self.flush_line();
                self.list_indent = Some(self.block_indent + 1);
                self.cur_indent = self.block_indent + 1;
            }
            KwId::From => {
                self.list_indent = None;
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
                self.flush_line();
                self.list_indent = Some(self.block_indent + 1);
                self.cur_indent = self.block_indent + 1;
            }
            KwId::Where => {
                self.list_indent = None;
                self.start_clause(text, self.block_indent, wk);
                self.flush_line();
                self.cond_indent = Some(self.block_indent + 1);
                self.cur_indent = self.block_indent + 1;
            }
            KwId::GroupBy | KwId::OrderBy => {
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
                self.flush_line();
                self.list_indent = Some(self.block_indent + 1);
                self.cur_indent = self.block_indent + 1;
            }
            KwId::Having | KwId::Limit | KwId::Offset | KwId::Fetch | KwId::Returning => {
                self.list_indent = None;
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
            }
            KwId::Join | KwId::LeftJoin | KwId::RightJoin | KwId::InnerJoin | KwId::FullJoin | KwId::CrossJoin
            | KwId::LeftOuterJoin | KwId::RightOuterJoin | KwId::FullOuterJoin => {
                self.list_indent = None;
                self.cond_indent = None;
                self.start_clause(text, self.block_indent + 1, wk);
            }
            KwId::On => {
                self.list_indent = None;
                self.cond_indent = None;
                self.append_word(text, Some(wk));
            }
            KwId::And | KwId::Or => {
                if self.between_depth > 0 && kw.id == KwId::And {
                    self.between_depth -= 1;
                    self.append_word(text, Some(wk));
                } else {
                    self.list_indent = None;
                    self.flush_line();
                    self.cur_indent = self.cond_indent.unwrap_or(self.block_indent + 1);
                    self.append_word(text, Some(wk));
                }
            }
            KwId::Union | KwId::UnionAll | KwId::Except | KwId::Intersect => {
                self.list_indent = None;
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
                self.flush_line();
            }
            KwId::InsertInto | KwId::Update | KwId::DeleteFrom | KwId::AlterTable => {
                self.list_indent = None;
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
            }
            KwId::CreateTable => {
                self.list_indent = None;
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
                self.in_create_table = true;
            }
            KwId::Between => {
                self.between_depth += 1;
                self.append_word(text, Some(wk));
            }
            KwId::Partition => {
                if self.over_depth > 0 {
                    self.flush_line();
                    self.cur_indent += 1;
                }
                self.append_word(text, Some(wk));
            }
            KwId::Values | KwId::Set => {
                self.cond_indent = None;
                self.start_clause(text, self.block_indent, wk);
                self.flush_line();
                self.list_indent = Some(self.block_indent + 1);
                self.cur_indent = self.block_indent + 1;
            }
            KwId::Case => {
                self.append_word(text, Some(wk));
                self.flush_line();
                self.case_base_indents.push(self.cur_indent);
                self.cur_indent += 1;
            }
            KwId::When | KwId::Else => {
                self.flush_line();
                self.cur_indent = self.case_base_indents.last().copied().unwrap_or(self.block_indent) + 1;
                self.append_word(text, Some(wk));
            }
            KwId::End => {
                self.flush_line();
                self.cur_indent = self.case_base_indents.pop().unwrap_or(self.block_indent);
                self.append_word(text, Some(wk));
            }
            KwId::OnUpdate | KwId::OnDelete | KwId::OnConflict | KwId::SetNull | KwId::SetDefault
            | KwId::Over | KwId::In | KwId::Exists | KwId::Other => {
                self.append_word(text, Some(wk));
            }
        }
    }

    fn handle_symbol(&mut self, val: &[u8]) {
        match val {
            b"," => {
                if self.inline_paren_depth > 0 {
                    self.append_raw(b", ");
                } else if let Some(li) = self.list_indent {
                    self.append_raw(b",");
                    self.flush_line();
                    self.cur_indent = li;
                } else {
                    self.append_raw(b", ");
                }
            }
            b";" => {
                self.append_raw(b";");
                self.flush_line();
                self.block_indent = 0;
                self.list_indent = None;
                self.cond_indent = None;
                self.cur_indent = 0;
                self.between_depth = 0;
                self.over_depth = 0;
                self.inline_paren_depth = 0;
                self.case_base_indents.clear();
                self.in_create_table = false;
                self.create_table_paren_opened = false;
                if self.index < self.toks.len() - 1 {
                    self.completed_bytes += 1;
                    if !self.minify {
                        if self.has_out_line { self.out.push(b'\n'); }
                        self.has_out_line = true;
                    }
                }
            }
            b"." => self.append_raw(b"."),
            b"(" => {
                let next_query = peek_word(self.b, self.toks, self.index + 1)
                    .is_some_and(|w| eq_upper(w, b"SELECT") || eq_upper(w, b"WITH"));
                if next_query || (self.in_create_table && !self.create_table_paren_opened) {
                    if self.cur.iter().all(|&c| c == b' ' || c == b'\t') {
                        self.append_raw(b"(");
                    } else {
                        self.append_raw(b" (");
                    }
                    self.flush_line();
                    self.block_indent += 1;
                    self.list_indent = if self.in_create_table { Some(self.block_indent) } else { None };
                    self.cond_indent = None;
                    self.cur_indent = self.block_indent;
                    if self.in_create_table { self.create_table_paren_opened = true; }
                } else if self.last_word_kind == LastWordKind::Over {
                    self.append_raw(b" (");
                    self.over_depth += 1;
                } else {
                    self.append_raw(if self.last_word_kind == LastWordKind::InlineParenPrefix { b" (" } else { b"(" });
                    self.inline_paren_depth += 1;
                }
            }
            b")" => {
                if self.over_depth > 0 {
                    self.over_depth -= 1;
                    self.flush_line();
                    self.cur_indent = self.cur_indent.saturating_sub(1);
                    self.append_raw(b")");
                } else if self.inline_paren_depth > 0 {
                    self.inline_paren_depth -= 1;
                    self.trim_trailing_space();
                    self.append_raw(b")");
                } else {
                    self.flush_line();
                    self.block_indent = self.block_indent.saturating_sub(1);
                    self.cur_indent = self.block_indent;
                    self.append_raw(b")");
                    self.in_create_table = false;
                    self.create_table_paren_opened = false;
                }
            }
            b"=" | b">" | b"<" | b">=" | b"<=" | b"<>" | b"!=" | b"||" | b"::" | b"->" | b"=>" | b"+" | b"-" | b"*" | b"/" => {
                if matches!(val, b"::" | b"->" | b"->>" | b"#>" | b"#>>") {
                    self.trim_trailing_space();
                    self.append_raw(val);
                } else if val == b"*" && matches!(self.cur.last(), Some(&b'(' | &b'.')) {
                    self.append_raw(val);
                } else {
                    self.trim_trailing_space();
                    self.append_raw(b" ");
                    self.append_raw(val);
                    self.append_raw(b" ");
                    self.last_word_kind = LastWordKind::Other;
                }
            }
            _ => self.append_word(val, None),
        }
    }

    fn run(mut self) -> Result<Vec<u8>, i32> {
        let mut steps = 0usize;
        while self.index < self.toks.len() {
            if (steps & 511) == 0 && is_cancelled(self.cancel) { return Err(-1); }
            steps += 1;
            if let Some(kw) = peek_sql_kw(self.b, self.toks, self.index) {
                self.index += kw.len;
                self.handle_kw(kw);
            } else {
                let t = self.toks[self.index];
                let slice = &self.b[t.start as usize..t.end as usize];
                match t.kind {
                    SqlTokKind::Word => self.append_word(slice, Some(LastWordKind::Other)),
                    SqlTokKind::Number | SqlTokKind::StringLit => self.append_word(slice, None),
                    SqlTokKind::Comment => {
                        self.flush_line();
                        self.append_word(slice, None);
                        self.flush_line();
                    }
                    SqlTokKind::Symbol => self.handle_symbol(slice),
                }
                self.index += 1;
            }
            if self.err_code != 0 { return Err(self.err_code); }
        }
        self.flush_line();
        if self.err_code != 0 { return Err(self.err_code); }
        if self.minify {
            if !self.cur_min.is_empty() {
                if self.has_min_line { self.min_out.push(b'\n'); }
                self.min_out.extend_from_slice(&self.cur_min);
            }
            Ok(self.min_out)
        } else {
            Ok(self.out)
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_sql_format(
    ptr: *const u8,
    len: usize,
    indent: u32,
    uppercase: u8,
    compact: u8,
    max_output_bytes: u64,
    cancel: *const u8,
) -> XtBuf {
    let b = unsafe { input_slice(ptr, len) };
    if b.is_empty() { return XtBuf::ok(Vec::new()); }
    if b.len() > u32::MAX as usize { return XtBuf::err(2, "fallback"); }

    let toks = match lex_sql_fast(b, cancel) {
        Ok(t) => t,
        Err(-1) => return XtBuf::cancelled(),
        Err(c) => return XtBuf::err(c, "fallback"),
    };
    if !validate_sql_fast(b, &toks) {
        return XtBuf::err(2, "fallback");
    }

    let limit = if max_output_bytes == 0 { 60 * 1024 * 1024 } else { max_output_bytes as usize };
    let is_min = compact != 0;
    let fmt = SqlFmt {
        b,
        toks: &toks,
        indent_width: (indent as usize).clamp(2, 8),
        uppercase: uppercase != 0,
        minify: is_min,
        limit,
        cancel,
        index: 0,
        out: if is_min { Vec::new() } else { Vec::with_capacity((toks.len() * 8).min(262_144)) },
        has_out_line: false,
        min_out: if is_min { Vec::with_capacity((toks.len() * 6).min(262_144)) } else { Vec::new() },
        has_min_line: false,
        cur_min: if is_min { Vec::with_capacity(256) } else { Vec::new() },
        cur: Vec::with_capacity(128),
        completed_bytes: 0,
        cur_indent: 0,
        block_indent: 0,
        list_indent: None,
        cond_indent: None,
        inline_paren_depth: 0,
        case_base_indents: Vec::new(),
        last_word_kind: LastWordKind::Other,
        between_depth: 0,
        over_depth: 0,
        in_create_table: false,
        create_table_paren_opened: false,
        err_code: 0,
    };
    match fmt.run() {
        Ok(bytes) => XtBuf::ok(bytes),
        Err(-1) => XtBuf::cancelled(),
        Err(c) => XtBuf::err(c, "limit"),
    }
}
