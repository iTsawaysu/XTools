use crate::ffi::{XtBuf, input_slice, is_cancelled};
use dom_smoothie::{Config, Readability};
use pulldown_cmark::{Alignment, CodeBlockKind, Event, HeadingLevel, Options, Parser, Tag, TagEnd};
use serde::Serialize;

#[derive(Serialize)]
struct ReadabilityOutput {
    title: String,
    content: String,
    excerpt: Option<String>,
    byline: Option<String>,
    site_name: Option<String>,
    lang: Option<String>,
}

/// Pure-Rust Mozilla Readability article extraction (replaces 827ms / ~95MB WKWebView!)
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_html_readability(
    html_ptr: *const u8,
    html_len: usize,
    url_ptr: *const u8,
    url_len: usize,
) -> XtBuf {
    let html_bytes = unsafe { input_slice(html_ptr, html_len) };
    let url_bytes = unsafe { input_slice(url_ptr, url_len) };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return XtBuf::err(1, "invalid_utf8");
    };
    let base_url = std::str::from_utf8(url_bytes).ok().filter(|s| !s.is_empty());

    let cfg = Config {
        char_threshold: 100,
        keep_classes: true,
        ..Default::default()
    };
    let mut readability = match Readability::new(html, base_url, Some(cfg)) {
        Ok(r) => r,
        Err(_) => return XtBuf::err(2, "readability_init_failed"),
    };
    let article = match readability.parse() {
        Ok(a) => a,
        Err(_) => return XtBuf::err(3, "article_not_found"),
    };
    let content = article.content.trim().to_string();
    if content.is_empty() {
        return XtBuf::err(3, "article_not_found");
    }
    let out = ReadabilityOutput {
        title: article.title,
        content,
        excerpt: article.excerpt,
        byline: article.byline,
        site_name: article.site_name,
        lang: article.lang,
    };
    match serde_json::to_string(&out) {
        Ok(json) => XtBuf::ok_string(json),
        Err(_) => XtBuf::err(4, "serialize_failed"),
    }
}

/// Fast zero-copy GFM Markdown parser using pulldown-cmark (replaces swift-cmark 402 KB!)
/// Emits compact JSON AST matching XTools's MarkdownBlock / MarkdownInline schema.
#[derive(Serialize)]
#[serde(tag = "t")]
enum MdBlock {
    #[serde(rename = "p")]
    Paragraph { c: Vec<MdInline> },
    #[serde(rename = "h")]
    Heading { l: u8, c: Vec<MdInline> },
    #[serde(rename = "q")]
    Blockquote { b: Vec<MdBlock> },
    #[serde(rename = "ul")]
    BulletList { tight: bool, items: Vec<Vec<MdBlock>> },
    #[serde(rename = "ol")]
    OrderedList { tight: bool, start: u64, items: Vec<Vec<MdBlock>> },
    #[serde(rename = "tl")]
    TaskList { tight: bool, items: Vec<MdTaskItem> },
    #[serde(rename = "code")]
    CodeBlock { info: Option<String>, text: String },
    #[serde(rename = "html")]
    HtmlBlock { text: String },
    #[serde(rename = "tbl")]
    Table { align: Vec<u8>, rows: Vec<Vec<Vec<MdInline>>> },
    #[serde(rename = "hr")]
    Rule,
}

#[derive(Serialize)]
struct MdTaskItem {
    checked: bool,
    b: Vec<MdBlock>,
}

#[derive(Serialize)]
#[serde(tag = "t")]
enum MdInline {
    #[serde(rename = "tx")]
    Text { v: String },
    #[serde(rename = "sb")]
    SoftBreak,
    #[serde(rename = "lb")]
    HardBreak,
    #[serde(rename = "cd")]
    Code { v: String },
    #[serde(rename = "ht")]
    Html { v: String },
    #[serde(rename = "em")]
    Em { c: Vec<MdInline> },
    #[serde(rename = "st")]
    Strong { c: Vec<MdInline> },
    #[serde(rename = "dl")]
    Strike { c: Vec<MdInline> },
    #[serde(rename = "lk")]
    Link { u: String, c: Vec<MdInline> },
    #[serde(rename = "im")]
    Image { u: String, c: Vec<MdInline> },
}

enum Container {
    Doc(Vec<MdBlock>),
    Blockquote(Vec<MdBlock>),
    List { ordered: Option<u64>, items: Vec<(Option<bool>, Vec<MdBlock>)> },
    ListItem { checked: Option<bool>, blocks: Vec<MdBlock> },
    Paragraph(Vec<MdInline>),
    Heading(u8, Vec<MdInline>),
    CodeBlock(Option<String>, String),
    HtmlBlock(String),
    Table { align: Vec<u8>, rows: Vec<Vec<Vec<MdInline>>> },
    TableRow(Vec<Vec<MdInline>>),
    TableCell(Vec<MdInline>),
    Em(Vec<MdInline>),
    Strong(Vec<MdInline>),
    Strike(Vec<MdInline>),
    Link(String, Vec<MdInline>),
    Image(String, Vec<MdInline>),
}

fn push_inline(stack: &mut [Container], node: MdInline) {
    for c in stack.iter_mut().rev() {
        match c {
            Container::Paragraph(v)
            | Container::Heading(_, v)
            | Container::TableCell(v)
            | Container::Em(v)
            | Container::Strong(v)
            | Container::Strike(v)
            | Container::Link(_, v)
            | Container::Image(_, v) => {
                v.push(node);
                return;
            }
            Container::ListItem { blocks, .. } => {
                if let Some(MdBlock::Paragraph { c: p }) = blocks.last_mut() {
                    p.push(node);
                } else {
                    blocks.push(MdBlock::Paragraph { c: vec![node] });
                }
                return;
            }
            _ => {}
        }
    }
}

fn push_block(stack: &mut [Container], block: MdBlock) {
    for c in stack.iter_mut().rev() {
        match c {
            Container::Doc(v) | Container::Blockquote(v) | Container::ListItem { blocks: v, .. } => {
                v.push(block);
                return;
            }
            _ => {}
        }
    }
}

pub fn parse_markdown_to_json(md: &str, cancel: *const u8) -> Result<String, i32> {
    let mut opts = Options::empty();
    opts.insert(Options::ENABLE_TABLES);
    opts.insert(Options::ENABLE_STRIKETHROUGH);
    opts.insert(Options::ENABLE_TASKLISTS);

    let parser = Parser::new_ext(md, opts);
    let mut stack = vec![Container::Doc(Vec::new())];

    for (idx, ev) in parser.enumerate() {
        if (idx & 1023) == 0 && is_cancelled(cancel) {
            return Err(-1);
        }
        match ev {
            Event::Start(tag) => match tag {
                Tag::Paragraph => stack.push(Container::Paragraph(Vec::new())),
                Tag::Heading { level, .. } => {
                    let lvl = match level {
                        HeadingLevel::H1 => 1,
                        HeadingLevel::H2 => 2,
                        HeadingLevel::H3 => 3,
                        HeadingLevel::H4 => 4,
                        HeadingLevel::H5 => 5,
                        HeadingLevel::H6 => 6,
                    };
                    stack.push(Container::Heading(lvl, Vec::new()));
                }
                Tag::BlockQuote(_) => stack.push(Container::Blockquote(Vec::new())),
                Tag::CodeBlock(kind) => {
                    let info = match kind {
                        CodeBlockKind::Fenced(s) if !s.is_empty() => Some(s.into_string()),
                        _ => None,
                    };
                    stack.push(Container::CodeBlock(info, String::new()));
                }
                Tag::HtmlBlock => stack.push(Container::HtmlBlock(String::new())),
                Tag::List(start) => stack.push(Container::List { ordered: start, items: Vec::new() }),
                Tag::Item => stack.push(Container::ListItem { checked: None, blocks: Vec::new() }),
                Tag::Table(aligns) => {
                    let a = aligns
                        .into_iter()
                        .map(|al| match al {
                            Alignment::Left => 1,
                            Alignment::Center => 2,
                            Alignment::Right => 3,
                            Alignment::None => 0,
                        })
                        .collect();
                    stack.push(Container::Table { align: a, rows: Vec::new() });
                }
                Tag::TableHead | Tag::TableRow => stack.push(Container::TableRow(Vec::new())),
                Tag::TableCell => stack.push(Container::TableCell(Vec::new())),
                Tag::Emphasis => stack.push(Container::Em(Vec::new())),
                Tag::Strong => stack.push(Container::Strong(Vec::new())),
                Tag::Strikethrough => stack.push(Container::Strike(Vec::new())),
                Tag::Link { dest_url, .. } => stack.push(Container::Link(dest_url.into_string(), Vec::new())),
                Tag::Image { dest_url, .. } => stack.push(Container::Image(dest_url.into_string(), Vec::new())),
                _ => {}
            },
            Event::End(end_tag) => {
                if stack.len() <= 1 { continue; }
                let popped = stack.pop().unwrap();
                match (end_tag, popped) {
                    (TagEnd::Paragraph, Container::Paragraph(c)) => push_block(&mut stack, MdBlock::Paragraph { c }),
                    (TagEnd::Heading(_), Container::Heading(l, c)) => push_block(&mut stack, MdBlock::Heading { l, c }),
                    (TagEnd::BlockQuote(_), Container::Blockquote(b)) => push_block(&mut stack, MdBlock::Blockquote { b }),
                    (TagEnd::CodeBlock, Container::CodeBlock(info, text)) => push_block(&mut stack, MdBlock::CodeBlock { info, text }),
                    (TagEnd::HtmlBlock, Container::HtmlBlock(text)) => push_block(&mut stack, MdBlock::HtmlBlock { text }),
                    (TagEnd::Item, Container::ListItem { checked, blocks }) => {
                        if let Some(Container::List { items, .. }) = stack.last_mut() {
                            items.push((checked, blocks));
                        }
                    }
                    (TagEnd::List(_), Container::List { ordered, items }) => {
                        let is_task = items.iter().any(|(c, _)| c.is_some());
                        let block = if is_task {
                            MdBlock::TaskList {
                                tight: true,
                                items: items
                                    .into_iter()
                                    .map(|(ch, b)| MdTaskItem { checked: ch.unwrap_or(false), b })
                                    .collect(),
                            }
                        } else if let Some(start) = ordered {
                            MdBlock::OrderedList {
                                tight: true,
                                start,
                                items: items.into_iter().map(|(_, b)| b).collect(),
                            }
                        } else {
                            MdBlock::BulletList {
                                tight: true,
                                items: items.into_iter().map(|(_, b)| b).collect(),
                            }
                        };
                        push_block(&mut stack, block);
                    }
                    (TagEnd::TableCell, Container::TableCell(c)) => {
                        if let Some(Container::TableRow(row)) = stack.last_mut() {
                            row.push(c);
                        }
                    }
                    (TagEnd::TableHead | TagEnd::TableRow, Container::TableRow(row)) => {
                        if let Some(Container::Table { rows, .. }) = stack.last_mut() {
                            rows.push(row);
                        }
                    }
                    (TagEnd::Table, Container::Table { align, rows }) => {
                        push_block(&mut stack, MdBlock::Table { align, rows });
                    }
                    (TagEnd::Emphasis, Container::Em(c)) => push_inline(&mut stack, MdInline::Em { c }),
                    (TagEnd::Strong, Container::Strong(c)) => push_inline(&mut stack, MdInline::Strong { c }),
                    (TagEnd::Strikethrough, Container::Strike(c)) => push_inline(&mut stack, MdInline::Strike { c }),
                    (TagEnd::Link, Container::Link(u, c)) => push_inline(&mut stack, MdInline::Link { u, c }),
                    (TagEnd::Image, Container::Image(u, c)) => push_inline(&mut stack, MdInline::Image { u, c }),
                    (_, other) => stack.push(other),
                }
            }
            Event::Text(s) => match stack.last_mut() {
                Some(Container::CodeBlock(_, buf)) | Some(Container::HtmlBlock(buf)) => buf.push_str(&s),
                _ => push_inline(&mut stack, MdInline::Text { v: s.into_string() }),
            },
            Event::Code(s) => push_inline(&mut stack, MdInline::Code { v: s.into_string() }),
            Event::Html(s) | Event::InlineHtml(s) => match stack.last_mut() {
                Some(Container::HtmlBlock(buf)) => buf.push_str(&s),
                _ => push_inline(&mut stack, MdInline::Html { v: s.into_string() }),
            },
            Event::SoftBreak => push_inline(&mut stack, MdInline::SoftBreak),
            Event::HardBreak => push_inline(&mut stack, MdInline::HardBreak),
            Event::Rule => push_block(&mut stack, MdBlock::Rule),
            Event::TaskListMarker(checked) => {
                for c in stack.iter_mut().rev() {
                    if let Container::ListItem { checked: slot, .. } = c {
                        *slot = Some(checked);
                        break;
                    }
                }
            }
            _ => {}
        }
    }

    if let Some(Container::Doc(blocks)) = stack.into_iter().next() {
        serde_json::to_string(&blocks).map_err(|_| 1)
    } else {
        Ok("[]".to_string())
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_markdown_parse(ptr: *const u8, len: usize, cancel: *const u8) -> XtBuf {
    let bytes = unsafe { input_slice(ptr, len) };
    let Ok(md) = std::str::from_utf8(bytes) else {
        return XtBuf::err(1, "invalid_utf8");
    };
    match parse_markdown_to_json(md, cancel) {
        Ok(json) => XtBuf::ok_string(json),
        Err(-1) => XtBuf::cancelled(),
        Err(c) => XtBuf::err(c, "markdown_parse_failed"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_readability_extracts_article() {
        let html = "<!doctype html><html><head><title>Perf Guide</title></head><body><nav>Home</nav><article><h1>Main Heading</h1><p>This is a substantial paragraph with enough content to easily pass the Mozilla Readability character threshold for article extraction on macOS.</p><p>Second detailed paragraph explaining how local-first developer utilities eliminate WebKit overhead.</p></article><footer>Foot</footer></body></html>";
        let buf = unsafe { xt_html_readability(html.as_ptr(), html.len(), std::ptr::null(), 0) };
        assert_eq!(buf.code, 0);
        let s = unsafe { std::slice::from_raw_parts(buf.ptr, buf.len) };
        let v: serde_json::Value = serde_json::from_slice(s).unwrap();
        assert!(v["content"].as_str().unwrap().contains("substantial paragraph"));
        unsafe { crate::ffi::xt_buf_free(buf) };
    }
}
