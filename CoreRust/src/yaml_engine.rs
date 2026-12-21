use crate::ffi::{XtBuf, input_slice, is_cancelled};
use icu_normalizer::ComposingNormalizer;
use saphyr_parser::{Event, Parser, ScalarStyle, Tag};
use serde_json::{Map, Value, json};
use std::collections::{HashMap, HashSet};

#[derive(Clone)]
enum YNode {
    Scalar { val: String, style: ScalarStyle, tag: Option<String>, anchor: Option<usize> },
    Alias(usize),
    Seq { items: Vec<YNode>, anchor: Option<usize> },
    Map { pairs: Vec<(YNode, YNode)>, anchor: Option<usize> },
}

fn nfc_normalize(s: &str) -> String {
    if s.is_ascii() {
        return s.to_string();
    }
    ComposingNormalizer::new_nfc().normalize(s).into_owned()
}

fn push_spaces(out: &mut String, n: usize) {
    for _ in 0..n {
        out.push(' ');
    }
}

fn needs_quoting(s: &str) -> bool {
    if s.is_empty() {
        return true;
    }
    let b = s.as_bytes();
    if b[0].is_ascii_whitespace() || b[b.len() - 1].is_ascii_whitespace() {
        return true;
    }
    if matches!(
        b[0],
        b'!' | b'&' | b'*' | b'{' | b'}' | b'[' | b']' | b',' | b'#' | b'|' | b'>' | b'\'' | b'"' | b'%' | b'@' | b'`' | b'?' | b'-' | b':'
    ) {
        if b.len() == 1 || (matches!(b[0], b'-' | b'?' | b':') && b[1].is_ascii_whitespace()) {
            return true;
        }
        if !matches!(b[0], b'-' | b'?' | b':') {
            return true;
        }
    }
    if s.contains(": ") || s.contains(" #") || s.contains('\n') || s.contains('\r') || s.contains('\t') {
        return true;
    }
    false
}

fn emit_scalar(out: &mut String, val: &str, style: ScalarStyle, indent: usize, level: usize) {
    match style {
        ScalarStyle::SingleQuoted => {
            out.push('\'');
            for c in val.chars() {
                if c == '\'' { out.push_str("''"); } else { out.push(c); }
            }
            out.push('\'');
        }
        ScalarStyle::DoubleQuoted => {
            if let Ok(q) = serde_json::to_string(val) {
                out.push_str(&q);
            } else {
                out.push('"');
                out.push_str(val);
                out.push('"');
            }
        }
        ScalarStyle::Literal | ScalarStyle::Folded => {
            let ch = if matches!(style, ScalarStyle::Literal) { '|' } else { '>' };
            out.push(ch);
            if !val.ends_with('\n') {
                out.push('-');
            }
            let body = val.strip_suffix('\n').unwrap_or(val);
            for line in body.split('\n') {
                out.push('\n');
                if !line.is_empty() {
                    push_spaces(out, (level + 1) * indent);
                    out.push_str(line);
                }
            }
        }
        ScalarStyle::Plain => {
            if needs_quoting(val) {
                if let Ok(q) = serde_json::to_string(val) {
                    out.push_str(&q);
                } else {
                    out.push_str(val);
                }
            } else {
                out.push_str(val);
            }
        }
    }
}

fn canonical_key_signature(node: &YNode) -> String {
    match node {
        YNode::Scalar { val, style, .. } => {
            // In YAML/Swift, scalar key equality uses canonical Unicode NFC
            let norm = nfc_normalize(val);
            if matches!(style, ScalarStyle::Plain) {
                format!("S:{}", norm)
            } else {
                format!("S:{}", norm)
            }
        }
        YNode::Alias(a) => format!("A:{}", a),
        YNode::Seq { items, .. } => {
            let mut s = String::from("[");
            for (i, item) in items.iter().enumerate() {
                if i > 0 { s.push(','); }
                s.push_str(&canonical_key_signature(item));
            }
            s.push(']');
            s
        }
        YNode::Map { pairs, .. } => {
            let mut s = String::from("{");
            for (i, (k, v)) in pairs.iter().enumerate() {
                if i > 0 { s.push(','); }
                s.push_str(&canonical_key_signature(k));
                s.push(':');
                s.push_str(&canonical_key_signature(v));
            }
            s.push('}');
            s
        }
    }
}

fn key_sort_nfc(node: &YNode) -> String {
    match node {
        YNode::Scalar { val, .. } => nfc_normalize(val),
        _ => canonical_key_signature(node),
    }
}

fn emit_node(node: &YNode, indent: usize, level: usize, sort_keys: bool, out: &mut String, anchor_names: &[String]) {
    match node {
        YNode::Scalar { val, style, tag, anchor } => {
            if let Some(a) = anchor {
                if let Some(name) = anchor_names.get(*a) {
                    out.push('&');
                    out.push_str(name);
                    out.push(' ');
                }
            }
            if let Some(t) = tag {
                out.push_str(t);
                out.push(' ');
            }
            emit_scalar(out, val, *style, indent, level);
        }
        YNode::Alias(a) => {
            out.push('*');
            if let Some(name) = anchor_names.get(*a) {
                out.push_str(name);
            } else {
                let _ = std::fmt::Write::write_fmt(out, format_args!("a{}", a));
            }
        }
        YNode::Seq { items, anchor } => {
            if items.is_empty() {
                if let Some(a) = anchor {
                    if let Some(name) = anchor_names.get(*a) {
                        out.push('&');
                        out.push_str(name);
                        out.push(' ');
                    }
                }
                out.push_str("[]");
                return;
            }
            if let Some(a) = anchor {
                if let Some(name) = anchor_names.get(*a) {
                    out.push('&');
                    out.push_str(name);
                    out.push('\n');
                    push_spaces(out, level * indent);
                }
            }
            for (idx, item) in items.iter().enumerate() {
                if idx > 0 {
                    out.push('\n');
                    push_spaces(out, level * indent);
                }
                out.push('-');
                match item {
                    YNode::Map { pairs, .. } if !pairs.is_empty() => {
                        out.push(' ');
                        emit_node(item, indent, level + 1, sort_keys, out, anchor_names);
                    }
                    YNode::Seq { items: inner, .. } if !inner.is_empty() => {
                        out.push('\n');
                        push_spaces(out, (level + 1) * indent);
                        emit_node(item, indent, level + 1, sort_keys, out, anchor_names);
                    }
                    _ => {
                        out.push(' ');
                        emit_node(item, indent, level + 1, sort_keys, out, anchor_names);
                    }
                }
            }
        }
        YNode::Map { pairs, anchor } => {
            if pairs.is_empty() {
                if let Some(a) = anchor {
                    if let Some(name) = anchor_names.get(*a) {
                        out.push('&');
                        out.push_str(name);
                        out.push(' ');
                    }
                }
                out.push_str("{}");
                return;
            }
            let mut order: Vec<usize> = (0..pairs.len()).collect();
            if sort_keys {
                let keys: Vec<String> = pairs.iter().map(|(k, _)| key_sort_nfc(k)).collect();
                order.sort_by(|&a, &b| keys[a].cmp(&keys[b]));
            }
            for (pos, &idx) in order.iter().enumerate() {
                let (k, v) = &pairs[idx];
                if pos > 0 {
                    out.push('\n');
                    push_spaces(out, level * indent);
                }
                emit_node(k, indent, level, sort_keys, out, anchor_names);
                out.push(':');
                match v {
                    YNode::Map { pairs: inner, .. } if !inner.is_empty() => {
                        out.push('\n');
                        push_spaces(out, (level + 1) * indent);
                        emit_node(v, indent, level + 1, sort_keys, out, anchor_names);
                    }
                    YNode::Seq { items: inner, .. } if !inner.is_empty() => {
                        // Standard YAML/LibYAML style: sequence under mapping key aligns '-' at mapping key level
                        out.push('\n');
                        push_spaces(out, level * indent);
                        emit_node(v, indent, level, sort_keys, out, anchor_names);
                    }
                    _ => {
                        out.push(' ');
                        emit_node(v, indent, level + 1, sort_keys, out, anchor_names);
                    }
                }
            }
        }
    }
}

#[derive(Clone, Copy)]
struct NodeShape {
    height: usize,
    nodes: usize,
    hash_bytes: usize,
}

enum BuildFrame {
    Seq { items: Vec<YNode>, anchor: Option<usize>, shape: NodeShape },
    Map {
        pairs: Vec<(YNode, YNode)>,
        seen_keys: HashSet<String>,
        pending_key: Option<(YNode, usize, usize)>,
        children: usize,
        anchor: Option<usize>,
        shape: NodeShape,
    },
}

const MAX_YAML_DEPTH: usize = 64;
const MAX_YAML_KEY_NODES: usize = 1_000_000;
const DEFAULT_MAX_OUTPUT_BYTES: usize = 60 * 1024 * 1024;

fn tag_hash_bytes(tag: &Option<std::borrow::Cow<'_, Tag>>) -> usize {
    match tag {
        None => 0,
        Some(t) => {
            let len = t.handle.len() + t.suffix.len();
            len.max(32)
        }
    }
}

fn parse_yaml_int(val: &str) -> Option<i64> {
    if val.is_empty() {
        return None;
    }
    let (neg, rest) = if let Some(s) = val.strip_prefix('-') {
        (true, s)
    } else if let Some(s) = val.strip_prefix('+') {
        (false, s)
    } else {
        (false, val)
    };
    if rest.is_empty() {
        return None;
    }
    let parsed = if let Some(hex) = rest.strip_prefix("0x").or_else(|| rest.strip_prefix("0X")) {
        if hex.is_empty() { return None; }
        i64::from_str_radix(hex, 16).ok()?
    } else if let Some(oct) = rest.strip_prefix("0o").or_else(|| rest.strip_prefix("0O")) {
        if oct.is_empty() { return None; }
        i64::from_str_radix(oct, 8).ok()?
    } else if rest.len() > 1 && rest.starts_with('0') && rest.bytes().all(|b| (b'0'..=b'7').contains(&b)) {
        i64::from_str_radix(&rest[1..], 8).ok()?
    } else if rest.len() > 1 && rest.starts_with('0') {
        return None;
    } else {
        rest.parse::<i64>().ok()?
    };
    if neg { parsed.checked_neg() } else { Some(parsed) }
}

fn parse_yaml_docs(
    src: &str,
    check_expansion: bool,
    allow_multi_doc: bool,
    check_output_upper_bound: bool,
    max_key_bytes: usize,
    max_output_bytes: usize,
    indent: usize,
    cancel: *const u8,
) -> Result<(Vec<YNode>, bool, bool), (i32, String)> {
    let mut parser = Parser::new_from_str(src);
    let mut stack: Vec<BuildFrame> = Vec::with_capacity(16);
    let mut docs: Vec<YNode> = Vec::new();
    let mut has_anchors = false;
    let mut has_aliases = false;
    let mut anchor_shape: HashMap<usize, NodeShape> = HashMap::new();
    let mut defined_anchors: HashSet<usize> = HashSet::new();
    let mut mapping_key_nodes: usize = 0;
    let mut mapping_key_bytes: usize = 0;
    let mut expanded_tag_bytes: usize = 0;
    let clamped_indent = indent.clamp(2, 9);
    let mut output_upper_bound: usize = src.len();
    let mut step = 0usize;
    let key_bytes_cap = if max_key_bytes == 0 { DEFAULT_MAX_OUTPUT_BYTES } else { max_key_bytes };
    let out_bytes_cap = if max_output_bytes == 0 { DEFAULT_MAX_OUTPUT_BYTES } else { max_output_bytes };

    for ev_res in parser.by_ref() {
        step += 1;
        if (step & 511) == 0 && is_cancelled(cancel) {
            return Err((-1, String::new()));
        }
        let (ev, span) = match ev_res {
            Ok(pair) => pair,
            Err(e) => {
                let mark = e.marker();
                let payload = json!({
                    "line": mark.line(),
                    "col": mark.col() + 1,
                    "msg": e.info(),
                })
                .to_string();
                return Err((1, payload));
            }
        };
        let line = span.start.line();
        let col = span.start.col() + 1;
        let mut completed: Option<(Option<usize>, NodeShape)> = None;

        match ev {
            Event::StreamStart | Event::StreamEnd | Event::DocumentEnd | Event::Nothing => {}
            Event::DocumentStart(_) => {
                anchor_shape.clear();
                defined_anchors.clear();
                output_upper_bound = output_upper_bound.saturating_add(16);
            }
            Event::SequenceStart(anchor, tag) => {
                if stack.len() >= MAX_YAML_DEPTH {
                    return Err((4, "嵌套或别名引用深度超过 64 层处理上限".to_string()));
                }
                let a = if anchor > 0 { has_anchors = true; Some(anchor) } else { None };
                let tb = tag_hash_bytes(&tag);
                expanded_tag_bytes = expanded_tag_bytes.saturating_add(tb);
                output_upper_bound = output_upper_bound.saturating_add(tb);
                stack.push(BuildFrame::Seq {
                    items: Vec::new(),
                    anchor: a,
                    shape: NodeShape { height: 1, nodes: 1, hash_bytes: tb.max(32) },
                });
            }
            Event::MappingStart(anchor, tag) => {
                if stack.len() >= MAX_YAML_DEPTH {
                    return Err((4, "嵌套或别名引用深度超过 64 层处理上限".to_string()));
                }
                let a = if anchor > 0 { has_anchors = true; Some(anchor) } else { None };
                let tb = tag_hash_bytes(&tag);
                expanded_tag_bytes = expanded_tag_bytes.saturating_add(tb);
                output_upper_bound = output_upper_bound.saturating_add(tb);
                stack.push(BuildFrame::Map {
                    pairs: Vec::new(),
                    seen_keys: HashSet::new(),
                    pending_key: None,
                    children: 0,
                    anchor: a,
                    shape: NodeShape { height: 1, nodes: 1, hash_bytes: tb.max(32) },
                });
            }
            Event::SequenceEnd | Event::MappingEnd => {
                let Some(frame) = stack.pop() else { continue };
                let (node, a, shape) = match frame {
                    BuildFrame::Seq { items, anchor, shape } => (YNode::Seq { items, anchor }, anchor, shape),
                    BuildFrame::Map { pairs, anchor, shape, .. } => (YNode::Map { pairs, anchor }, anchor, shape),
                };
                if let Some(id) = a {
                    defined_anchors.insert(id);
                }
                attach_node(&mut stack, &mut docs, node, line, col)?;
                completed = Some((a, shape));
            }
            Event::Scalar(val, style, anchor, tag) => {
                let a = if anchor > 0 {
                    has_anchors = true;
                    defined_anchors.insert(anchor);
                    Some(anchor)
                } else {
                    None
                };
                let tb = tag_hash_bytes(&tag);
                expanded_tag_bytes = expanded_tag_bytes.saturating_add(tb);
                let val_len = val.len();
                output_upper_bound = output_upper_bound.saturating_add(tb);
                let t = tag.map(|td| format!("!{}", td.suffix));
                let node = YNode::Scalar { val: val.into_owned(), style, tag: t, anchor: a };
                attach_node(&mut stack, &mut docs, node, line, col)?;
                completed = Some((a, NodeShape { height: 0, nodes: 1, hash_bytes: val_len.saturating_add(tb.max(32)) }));
            }
            Event::Alias(anchor) => {
                has_aliases = true;
                if !defined_anchors.contains(&anchor) {
                    let payload = json!({"line": line, "col": col, "msg": "found undefined alias"}).to_string();
                    return Err((1, payload));
                }
                let sh = anchor_shape
                    .get(&anchor)
                    .copied()
                    .unwrap_or(NodeShape { height: 0, nodes: 1, hash_bytes: 32 });
                attach_node(&mut stack, &mut docs, YNode::Alias(anchor), line, col)?;
                completed = Some((None, sh));
            }
        }

        if expanded_tag_bytes > out_bytes_cap {
            return Err((4, "标签展开成本超过处理容量上限".to_string()));
        }
        output_upper_bound = output_upper_bound.saturating_add(16 + (stack.len() + 1) * clamped_indent);
        if check_output_upper_bound && output_upper_bound > out_bytes_cap {
            return Err((4, "预计序列化结果超过处理容量上限".to_string()));
        }

        if let Some((anc, sh)) = completed {
            if check_expansion && (sh.nodes > MAX_YAML_KEY_NODES || sh.hash_bytes > key_bytes_cap) {
                return Err((4, "值展开成本超过处理容量上限".to_string()));
            }
            if sh.height + stack.len() > MAX_YAML_DEPTH {
                return Err((4, "嵌套或别名引用深度超过 64 层处理上限".to_string()));
            }
            if let Some(a) = anc {
                anchor_shape.insert(a, sh);
            }
            if let Some(parent) = stack.last_mut() {
                match parent {
                    BuildFrame::Seq { shape, .. } => {
                        shape.height = shape.height.max(sh.height + 1);
                        shape.nodes = (shape.nodes.saturating_add(sh.nodes)).min(MAX_YAML_KEY_NODES + 1);
                        shape.hash_bytes = (shape.hash_bytes.saturating_add(sh.hash_bytes)).min(key_bytes_cap + 1);
                    }
                    BuildFrame::Map { children, shape, .. } => {
                        // attach_node already incremented `children` for this node (1-based after push):
                        // odd `children` means this node was just attached as a KEY!
                        if *children % 2 == 1 {
                            if sh.nodes > MAX_YAML_KEY_NODES.saturating_sub(mapping_key_nodes)
                                || sh.hash_bytes > key_bytes_cap.saturating_sub(mapping_key_bytes)
                            {
                                return Err((4, "映射键累计解析成本超过处理容量上限".to_string()));
                            }
                            mapping_key_nodes = mapping_key_nodes.saturating_add(sh.nodes);
                            mapping_key_bytes = mapping_key_bytes.saturating_add(sh.hash_bytes);
                        }
                        shape.height = shape.height.max(sh.height + 1);
                        shape.nodes = (shape.nodes.saturating_add(sh.nodes)).min(MAX_YAML_KEY_NODES + 1);
                        shape.hash_bytes = (shape.hash_bytes.saturating_add(sh.hash_bytes)).min(key_bytes_cap + 1);
                    }
                }
            }
        }
    }

    if !allow_multi_doc && docs.len() > 1 {
        let payload = json!({"line": 1, "col": 1, "msg": "只允许包含一个 YAML 文档"}).to_string();
        return Err((1, payload));
    }
    Ok((docs, has_anchors, has_aliases))
}

fn attach_node(
    stack: &mut Vec<BuildFrame>,
    docs: &mut Vec<YNode>,
    node: YNode,
    line: usize,
    col: usize,
) -> Result<(), (i32, String)> {
    if let Some(top) = stack.last_mut() {
        match top {
            BuildFrame::Seq { items, .. } => items.push(node),
            BuildFrame::Map { pairs, seen_keys, pending_key, children, .. } => {
                *children += 1;
                if let Some((k, k_line, k_col)) = pending_key.take() {
                    let sig = canonical_key_signature(&k);
                    if !seen_keys.insert(sig) {
                        let payload = json!({"line": k_line, "col": k_col, "msg": "duplicate key"}).to_string();
                        return Err((1, payload));
                    }
                    pairs.push((k, node));
                } else {
                    *pending_key = Some((node, line, col));
                }
            }
        }
    } else {
        docs.push(node);
    }
    Ok(())
}

fn ynode_to_json(node: &YNode, anchors: &HashMap<usize, YNode>, depth: usize) -> Result<Value, i32> {
    if depth > 64 {
        return Err(4);
    }
    match node {
        YNode::Scalar { val, style, .. } => {
            if matches!(style, ScalarStyle::Plain) {
                Ok(match val.as_str() {
                    "null" | "~" | "" => Value::Null,
                    "true" | "True" | "TRUE" => Value::Bool(true),
                    "false" | "False" | "FALSE" => Value::Bool(false),
                    _ => {
                        if let Some(i) = parse_yaml_int(val) {
                            Value::Number(i.into())
                        } else if let Ok(f) = val.parse::<f64>() {
                            serde_json::Number::from_f64(f).map(Value::Number).unwrap_or_else(|| Value::String(val.clone()))
                        } else {
                            Value::String(val.clone())
                        }
                    }
                })
            } else {
                Ok(Value::String(val.clone()))
            }
        }
        YNode::Alias(id) => match anchors.get(id) {
            Some(n) => ynode_to_json(n, anchors, depth + 1),
            None => Ok(Value::Null),
        },
        YNode::Seq { items, .. } => {
            let mut arr = Vec::with_capacity(items.len());
            for i in items {
                arr.push(ynode_to_json(i, anchors, depth + 1)?);
            }
            Ok(Value::Array(arr))
        }
        YNode::Map { pairs, .. } => {
            let mut m = Map::new();
            let mut explicit_keys = HashSet::new();
            let mut merge_values: Vec<Value> = Vec::new();
            for (k, v) in pairs {
                let ks = match k {
                    YNode::Scalar { val, .. } => val.clone(),
                    _ => ynode_to_json(k, anchors, depth + 1)?.to_string(),
                };
                if ks == "<<" && matches!(k, YNode::Scalar { style: ScalarStyle::Plain, .. }) {
                    merge_values.push(ynode_to_json(v, anchors, depth + 1)?);
                    continue;
                }
                explicit_keys.insert(ks.clone());
                m.insert(ks, ynode_to_json(v, anchors, depth + 1)?);
            }
            for mv in merge_values {
                match mv {
                    Value::Object(merged) => {
                        for (mk, val) in merged {
                            if !explicit_keys.contains(&mk) {
                                m.entry(mk).or_insert(val);
                            }
                        }
                    }
                    Value::Array(list) => {
                        for item in list {
                            if let Value::Object(merged) = item {
                                for (mk, val) in merged {
                                    if !explicit_keys.contains(&mk) {
                                        m.entry(mk).or_insert(val);
                                    }
                                }
                            }
                        }
                    }
                    _ => {}
                }
            }
            Ok(Value::Object(m))
        }
    }
}

fn collect_anchors(node: &YNode, map: &mut HashMap<usize, YNode>) {
    match node {
        YNode::Scalar { anchor: Some(a), .. } => { map.insert(*a, node.clone()); }
        YNode::Seq { items, anchor } => {
            if let Some(a) = anchor { map.insert(*a, node.clone()); }
            for i in items { collect_anchors(i, map); }
        }
        YNode::Map { pairs, anchor } => {
            if let Some(a) = anchor { map.insert(*a, node.clone()); }
            for (k, v) in pairs { collect_anchors(k, map); collect_anchors(v, map); }
        }
        _ => {}
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_yaml_format(
    ptr: *const u8,
    len: usize,
    indent: u32,
    sort_keys: u8,
    allow_multi_doc: u8,
    max_key_bytes: u64,
    max_output_bytes: u64,
    cancel: *const u8,
) -> XtBuf {
    let bytes = unsafe { input_slice(ptr, len) };
    let Ok(src) = std::str::from_utf8(bytes) else {
        return XtBuf::err(1, r#"{"line":1,"col":1,"msg":"无效 UTF-8"}"#);
    };
    if src.trim().is_empty() {
        return XtBuf::ok(Vec::new());
    }
    let eff_indent = if indent == 0 { 2 } else { indent as usize };
    match parse_yaml_docs(
        src,
        false,
        allow_multi_doc != 0,
        true,
        max_key_bytes as usize,
        max_output_bytes as usize,
        eff_indent,
        cancel,
    ) {
        Ok((docs, has_anchors, has_aliases)) => {
            if docs.is_empty() {
                return XtBuf::ok(Vec::new());
            }
            if has_anchors || has_aliases {
                if sort_keys != 0 {
                    return XtBuf::err(3, "当前无法在保留锚点与别名的同时对键排序");
                }
                return XtBuf::err(5, "preserve_anchors");
            }
            let mut out = String::with_capacity(src.len() + 64);
            let anchor_names: Vec<String> = Vec::new();
            let out_cap = if max_output_bytes == 0 { DEFAULT_MAX_OUTPUT_BYTES } else { max_output_bytes as usize };
            for (idx, doc) in docs.iter().enumerate() {
                if idx > 0 {
                    out.push_str("\n---\n");
                }
                emit_node(doc, eff_indent, 0, sort_keys != 0, &mut out, &anchor_names);
                if out.len() > out_cap {
                    return XtBuf::err(4, "格式化结果超过处理容量上限");
                }
            }
            XtBuf::ok_string(out)
        }
        Err((-1, _)) => XtBuf::cancelled(),
        Err((code, msg)) => XtBuf::err(code, msg),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_yaml_validate(
    ptr: *const u8,
    len: usize,
    check_expansion: u8,
    max_key_bytes: u64,
    max_output_bytes: u64,
    indent: u32,
    cancel: *const u8,
) -> XtBuf {
    let bytes = unsafe { input_slice(ptr, len) };
    let Ok(src) = std::str::from_utf8(bytes) else {
        return XtBuf::err(1, r#"{"line":1,"col":1,"msg":"无效 UTF-8"}"#);
    };
    if src.trim().is_empty() {
        return XtBuf::ok(vec![0, 0]);
    }
    match parse_yaml_docs(
        src,
        check_expansion != 0,
        false,
        false,
        max_key_bytes as usize,
        max_output_bytes as usize,
        indent.max(2) as usize,
        cancel,
    ) {
        Ok((_, has_anchors, has_aliases)) => XtBuf::ok(vec![if has_anchors { 1 } else { 0 }, if has_aliases { 1 } else { 0 }]),
        Err((-1, _)) => XtBuf::cancelled(),
        Err((code, msg)) => XtBuf::err(code, msg),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_yaml_to_json(ptr: *const u8, len: usize, cancel: *const u8) -> XtBuf {
    let bytes = unsafe { input_slice(ptr, len) };
    let Ok(src) = std::str::from_utf8(bytes) else {
        return XtBuf::err(1, r#"{"line":1,"col":1,"msg":"无效 UTF-8"}"#);
    };
    match parse_yaml_docs(src, true, false, false, DEFAULT_MAX_OUTPUT_BYTES, DEFAULT_MAX_OUTPUT_BYTES, 2, cancel) {
        Ok((mut docs, _, _)) => {
            let Some(root) = docs.pop() else {
                return XtBuf::ok_string("null".to_string());
            };
            let mut anchors = HashMap::new();
            collect_anchors(&root, &mut anchors);
            match ynode_to_json(&root, &anchors, 0) {
                Ok(val) => match serde_json::to_string(&val) {
                    Ok(s) => XtBuf::ok_string(s),
                    Err(_) => XtBuf::err(1, r#"{"line":1,"col":1,"msg":"序列化失败"}"#),
                },
                Err(4) => XtBuf::err(4, "depth_exceeded"),
                Err(c) => XtBuf::err(c, r#"{"line":1,"col":1,"msg":"解析失败"}"#),
            }
        }
        Err((-1, _)) => XtBuf::cancelled(),
        Err((code, msg)) => XtBuf::err(code, msg),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_yaml_merge_keys_and_override() {
        let yaml = "defaults: &def\n  image: alpine\n  restart: always\nservices:\n  web:\n    <<: *def\n    image: nginx\n";
        let buf = unsafe { xt_yaml_to_json(yaml.as_ptr(), yaml.len(), std::ptr::null()) };
        assert_eq!(buf.code, 0);
        let s = unsafe { std::slice::from_raw_parts(buf.ptr, buf.len) };
        let v: Value = serde_json::from_slice(s).unwrap();
        assert_eq!(v["services"]["web"]["image"], "nginx");
        assert_eq!(v["services"]["web"]["restart"], "always");
        unsafe { crate::ffi::xt_buf_free(buf) };
    }
}
