use crate::ffi::{XtBuf, input_slice, is_cancelled};
use quick_xml::Reader;
use quick_xml::events::Event;

/// Ultra-fast zero-copy XML formatter & minifier using quick-xml
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_xml_format(
    ptr: *const u8,
    len: usize,
    indent: u32,
    minify: u8,
    cancel: *const u8,
) -> XtBuf {
    let bytes = unsafe { input_slice(ptr, len) };
    let Ok(src) = std::str::from_utf8(bytes) else {
        return XtBuf::err(1, "无效的 UTF-8 XML 输入");
    };
    if src.trim().is_empty() {
        return XtBuf::ok(Vec::new());
    }

    let mut reader = Reader::from_str(src);
    reader.config_mut().check_end_names = true;
    reader.config_mut().trim_text(false);

    let mut out = Vec::with_capacity(bytes.len() + bytes.len() / 4);
    let indent_n = indent as usize;
    let is_min = minify != 0;
    let mut depth = 0usize;
    let mut stack_has_children: Vec<bool> = Vec::with_capacity(32);
    let mut pending_text: Option<String> = None;
    let mut first_line = true;
    let mut step = 0usize;

    let write_nl_indent = |out: &mut Vec<u8>, d: usize, first: &mut bool| {
        if *first {
            *first = false;
        } else if !is_min {
            out.push(b'\n');
            for _ in 0..(d * indent_n) {
                out.push(b' ');
            }
        }
    };

    loop {
        step += 1;
        if (step & 511) == 0 && is_cancelled(cancel) {
            return XtBuf::cancelled();
        }
        match reader.read_event() {
            Ok(Event::Eof) => break,
            Ok(Event::Decl(e)) => {
                write_nl_indent(&mut out, depth, &mut first_line);
                out.extend_from_slice(b"<?");
                out.extend_from_slice(e.as_ref());
                out.extend_from_slice(b"?>");
            }
            Ok(Event::PI(e)) => {
                write_nl_indent(&mut out, depth, &mut first_line);
                out.extend_from_slice(b"<?");
                out.extend_from_slice(e.as_ref());
                out.extend_from_slice(b"?>");
            }
            Ok(Event::DocType(e)) => {
                write_nl_indent(&mut out, depth, &mut first_line);
                out.extend_from_slice(b"<!DOCTYPE ");
                out.extend_from_slice(e.as_ref());
                out.push(b'>');
            }
            Ok(Event::Comment(e)) => {
                if let Some(has) = stack_has_children.last_mut() { *has = true; }
                pending_text = None;
                write_nl_indent(&mut out, depth, &mut first_line);
                out.extend_from_slice(b"<!--");
                out.extend_from_slice(e.as_ref());
                out.extend_from_slice(b"-->");
            }
            Ok(Event::CData(e)) => {
                if let Some(has) = stack_has_children.last_mut() { *has = true; }
                pending_text = None;
                write_nl_indent(&mut out, depth, &mut first_line);
                out.extend_from_slice(b"<![CDATA[");
                out.extend_from_slice(e.as_ref());
                out.extend_from_slice(b"]]>");
            }
            Ok(Event::Start(e)) => {
                if let Some(has) = stack_has_children.last_mut() { *has = true; }
                if let Some(txt) = pending_text.take() {
                    let trimmed = txt.trim();
                    if !trimmed.is_empty() {
                        write_nl_indent(&mut out, depth, &mut first_line);
                        out.extend_from_slice(trimmed.as_bytes());
                    }
                }
                write_nl_indent(&mut out, depth, &mut first_line);
                out.push(b'<');
                out.extend_from_slice(e.as_ref());
                out.push(b'>');
                depth += 1;
                stack_has_children.push(false);
            }
            Ok(Event::Empty(e)) => {
                if let Some(has) = stack_has_children.last_mut() { *has = true; }
                pending_text = None;
                write_nl_indent(&mut out, depth, &mut first_line);
                out.push(b'<');
                out.extend_from_slice(e.as_ref());
                out.extend_from_slice(b"/>");
            }
            Ok(Event::Text(e)) => {
                let raw = std::str::from_utf8(e.as_ref()).unwrap_or("");
                if !raw.trim().is_empty() {
                    match &mut pending_text {
                        Some(p) => p.push_str(raw),
                        None => pending_text = Some(raw.to_string()),
                    }
                }
            }
            Ok(Event::End(e)) => {
                let had_children = stack_has_children.pop().unwrap_or(false);
                depth = depth.saturating_sub(1);
                if let Some(txt) = pending_text.take() {
                    let trimmed = txt.trim();
                    if !had_children {
                        out.extend_from_slice(trimmed.as_bytes());
                        out.extend_from_slice(b"</");
                        out.extend_from_slice(e.as_ref());
                        out.push(b'>');
                        continue;
                    } else if !trimmed.is_empty() {
                        write_nl_indent(&mut out, depth + 1, &mut first_line);
                        out.extend_from_slice(trimmed.as_bytes());
                    }
                }
                if had_children {
                    write_nl_indent(&mut out, depth, &mut first_line);
                }
                out.extend_from_slice(b"</");
                out.extend_from_slice(e.as_ref());
                out.push(b'>');
            }
            Err(_) => {
                let pos = reader.buffer_position() as usize;
                let msg = format!(r#"{{"byte":{},"msg":"XML 语法错误"}}"#, pos);
                return XtBuf::err(1, msg);
            }
        }
    }

    XtBuf::ok(out)
}

/// Fast single-pass byte SQL formatter
const SQL_CLAUSE_KEYWORDS: &[&[u8]] = &[
    b"SELECT", b"FROM", b"WHERE", b"GROUP", b"ORDER", b"HAVING", b"LIMIT", b"OFFSET",
    b"UNION", b"INTERSECT", b"EXCEPT", b"INSERT", b"UPDATE", b"DELETE", b"SET", b"VALUES",
    b"JOIN", b"LEFT", b"RIGHT", b"INNER", b"OUTER", b"FULL", b"CROSS", b"WITH",
];

const SQL_ALL_KEYWORDS: &[&[u8]] = &[
    b"SELECT", b"FROM", b"WHERE", b"JOIN", b"LEFT", b"RIGHT", b"INNER", b"OUTER", b"FULL",
    b"CROSS", b"WITH", b"RECURSIVE", b"AS", b"INSERT", b"INTO", b"UPDATE", b"DELETE",
    b"CREATE", b"ALTER", b"DROP", b"TABLE", b"INDEX", b"VIEW", b"GROUP", b"ORDER", b"BY",
    b"HAVING", b"LIMIT", b"OFFSET", b"VALUES", b"SET", b"AND", b"OR", b"NOT", b"NULL",
    b"IS", b"IN", b"CASE", b"WHEN", b"THEN", b"ELSE", b"END", b"UNION", b"ALL", b"DISTINCT",
    b"ON", b"USING", b"EXISTS", b"BETWEEN", b"LIKE", b"ILIKE", b"ASC", b"DESC", b"TRUNCATE",
    b"TRUE", b"FALSE", b"COUNT", b"SUM", b"AVG", b"MIN", b"MAX",
];

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_sql_format(
    ptr: *const u8,
    len: usize,
    indent: u32,
    uppercase: u8,
    compact: u8,
    cancel: *const u8,
) -> XtBuf {
    let b = unsafe { input_slice(ptr, len) };
    let n = b.len();
    let mut out = Vec::with_capacity(n + n / 3);
    let indent_n = indent as usize;
    let is_compact = compact != 0;
    let is_upper = uppercase != 0;
    let mut i = 0usize;
    let mut need_space = false;
    let mut paren_depth = 0usize;
    let mut at_line_start = true;
    let mut last_word_upper = [0u8; 16];
    let mut last_word_len = 0usize;

    let push_nl = |out: &mut Vec<u8>, depth: usize, at_start: &mut bool, need_sp: &mut bool| {
        if !*at_start {
            out.push(b'\n');
            for _ in 0..(depth * indent_n) {
                out.push(b' ');
            }
            *at_start = true;
            *need_sp = false;
        }
    };

    while i < n {
        if (i & 4095) == 0 && is_cancelled(cancel) {
            return XtBuf::cancelled();
        }
        let ch = b[i];
        // Whitespace
        if ch.is_ascii_whitespace() {
            if !at_line_start {
                need_space = true;
            }
            i += 1;
            continue;
        }
        // Line comment --
        if ch == b'-' && i + 1 < n && b[i + 1] == b'-' {
            if need_space { out.push(b' '); }
            let start = i;
            while i < n && b[i] != b'\n' { i += 1; }
            out.extend_from_slice(&b[start..i]);
            out.push(b'\n');
            at_line_start = true;
            need_space = false;
            continue;
        }
        // Block comment /* ... */
        if ch == b'/' && i + 1 < n && b[i + 1] == b'*' {
            if need_space { out.push(b' '); }
            let start = i;
            i += 2;
            while i + 1 < n && !(b[i] == b'*' && b[i + 1] == b'/') { i += 1; }
            i = (i + 2).min(n);
            out.extend_from_slice(&b[start..i]);
            at_line_start = false;
            need_space = true;
            continue;
        }
        // Quoted strings / identifiers ('...', "...", `...`)
        if ch == b'\'' || ch == b'"' || ch == b'`' {
            if need_space { out.push(b' '); }
            let start = i;
            let q = ch;
            i += 1;
            while i < n {
                if b[i] == q {
                    i += 1;
                    if i < n && b[i] == q {
                        i += 1;
                        continue;
                    }
                    break;
                }
                if b[i] == b'\\' && i + 1 < n {
                    i += 2;
                    continue;
                }
                i += 1;
            }
            out.extend_from_slice(&b[start..i]);
            at_line_start = false;
            need_space = true;
            last_word_len = 0;
            continue;
        }
        // Semicolon
        if ch == b';' {
            out.push(b';');
            if is_compact {
                need_space = true;
                at_line_start = false;
            } else {
                out.push(b'\n');
                at_line_start = true;
                need_space = false;
            }
            last_word_len = 0;
            i += 1;
            continue;
        }
        // Comma
        if ch == b',' {
            out.push(b',');
            need_space = true;
            at_line_start = false;
            last_word_len = 0;
            i += 1;
            continue;
        }
        // Parens
        if ch == b'(' {
            if need_space && last_word_len > 0 && matches!(&last_word_upper[..last_word_len], b"IN" | b"VALUES" | b"AS" | b"WHERE" | b"ON" | b"AND" | b"OR") {
                out.push(b' ');
            }
            out.push(b'(');
            paren_depth += 1;
            need_space = false;
            at_line_start = false;
            last_word_len = 0;
            i += 1;
            continue;
        }
        if ch == b')' {
            out.push(b')');
            paren_depth = paren_depth.saturating_sub(1);
            need_space = true;
            at_line_start = false;
            last_word_len = 0;
            i += 1;
            continue;
        }
        // Dot (table.col)
        if ch == b'.' {
            out.push(b'.');
            need_space = false;
            at_line_start = false;
            i += 1;
            continue;
        }
        // Word / keyword / prefixed string (E'...', U&'...', B'...', X'...')
        if ch.is_ascii_alphabetic() || ch == b'_' {
            let start = i;
            while i < n && (b[i].is_ascii_alphanumeric() || b[i] == b'_' || b[i] == b'$') {
                i += 1;
            }
            let word = &b[start..i];
            // Check PostgreSQL prefixed literal e.g. E'...'
            if i < n && b[i] == b'\'' && word.len() <= 2 {
                if need_space { out.push(b' '); }
                out.extend_from_slice(word);
                need_space = false;
                at_line_start = false;
                continue;
            }
            let mut up = [0u8; 16];
            let is_kw = if word.len() <= 16 {
                for (k, &wb) in word.iter().enumerate() {
                    up[k] = wb.to_ascii_uppercase();
                }
                let upper_slice = &up[..word.len()];
                SQL_ALL_KEYWORDS.contains(&upper_slice)
            } else {
                false
            };

            if is_kw {
                let upper_slice = &up[..word.len()];
                let is_clause = !is_compact
                    && paren_depth == 0
                    && SQL_CLAUSE_KEYWORDS.contains(&upper_slice)
                    && !(upper_slice == b"JOIN" && matches!(&last_word_upper[..last_word_len], b"LEFT" | b"RIGHT" | b"INNER" | b"OUTER" | b"FULL" | b"CROSS"))
                    && !(upper_slice == b"OUTER" && matches!(&last_word_upper[..last_word_len], b"LEFT" | b"RIGHT" | b"FULL"));

                if is_clause {
                    push_nl(&mut out, paren_depth, &mut at_line_start, &mut need_space);
                } else if !is_compact && paren_depth == 0 && (upper_slice == b"AND" || upper_slice == b"OR") {
                    push_nl(&mut out, paren_depth + 1, &mut at_line_start, &mut need_space);
                } else if need_space {
                    out.push(b' ');
                }
                if is_upper {
                    out.extend_from_slice(upper_slice);
                } else {
                    for &wb in word {
                        out.push(wb.to_ascii_lowercase());
                    }
                }
                last_word_upper[..word.len()].copy_from_slice(upper_slice);
                last_word_len = word.len();
            } else {
                if need_space { out.push(b' '); }
                out.extend_from_slice(word);
                last_word_len = 0;
            }
            at_line_start = false;
            need_space = true;
            continue;
        }
        // Numbers / Operators
        if need_space { out.push(b' '); }
        let start = i;
        if ch.is_ascii_digit() {
            while i < n && (b[i].is_ascii_alphanumeric() || b[i] == b'.') { i += 1; }
        } else {
            // multi-char operator >=, <=, <>, !=, ::, ||
            i += 1;
            if i < n && matches!((ch, b[i]), (b'<', b'=') | (b'>', b'=') | (b'<', b'>') | (b'!', b'=') | (b':', b':') | (b'|', b'|')) {
                i += 1;
            }
        }
        out.extend_from_slice(&b[start..i]);
        at_line_start = false;
        need_space = true;
        last_word_len = 0;
    }

    while out.last() == Some(&b'\n') || out.last() == Some(&b' ') {
        out.pop();
    }
    XtBuf::ok(out)
}
