#ifndef XTOOLS_CORE_H
#define XTOOLS_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t *ptr;
    size_t len;
    size_t cap;
    int32_t code;
} XtBuf;

typedef struct {
    size_t characters;
    size_t non_whitespace;
    size_t words;
    size_t lines;
    size_t sentences;
    size_t bytes;
    int32_t status;
} XtTextStats;

uint32_t xt_core_version(void);
void xt_buf_free(XtBuf buf);
void xt_cancel_set(uint8_t *flag);

// JSON
XtBuf xt_json_format(
    const uint8_t *ptr, size_t len,
    uint32_t indent, uint8_t sort_keys, uint8_t sort_arrays, uint8_t compact,
    const uint8_t *cancel
);
int32_t xt_json_validate(const uint8_t *ptr, size_t len, uint32_t max_depth);
XtBuf xt_json_structural_diff(
    const uint8_t *l_ptr, size_t l_len,
    const uint8_t *r_ptr, size_t r_len,
    uint8_t sort_arrays,
    uint64_t max_output_bytes,
    uint32_t max_lines,
    uint64_t max_lcs_cells,
    const uint8_t *cancel
);

// YAML
XtBuf xt_yaml_validate(
    const uint8_t *ptr, size_t len,
    uint8_t check_expansion,
    uint64_t max_key_bytes,
    uint64_t max_output_bytes,
    uint32_t indent,
    const uint8_t *cancel
);
XtBuf xt_yaml_format(
    const uint8_t *ptr, size_t len,
    uint32_t indent, uint8_t sort_keys,
    uint8_t allow_multi_doc,
    uint64_t max_key_bytes,
    uint64_t max_output_bytes,
    const uint8_t *cancel
);
XtBuf xt_yaml_to_json(const uint8_t *ptr, size_t len, const uint8_t *cancel);

// XML & SQL
XtBuf xt_xml_format(
    const uint8_t *ptr, size_t len,
    uint32_t indent, uint8_t minify, uint64_t max_output_bytes,
    const uint8_t *cancel
);
XtBuf xt_sql_format(
    const uint8_t *ptr, size_t len,
    uint32_t indent, uint8_t uppercase, uint8_t compact, uint64_t max_output_bytes,
    const uint8_t *cancel
);

// Diff
XtBuf xt_diff_lines(
    const uint8_t *left_ptr, size_t left_len,
    const uint8_t *right_ptr, size_t right_len,
    uint8_t ignore_ws, uint8_t ignore_case,
    const uint8_t *cancel
);
XtBuf xt_diff_aligned_fast(
    const uint8_t *left_ptr, size_t left_len,
    const uint8_t *right_ptr, size_t right_len,
    uint32_t max_lines, uint64_t max_lcs_cells,
    const uint8_t *cancel
);

// HTML Readability & Markdown
XtBuf xt_html_readability(
    const uint8_t *html_ptr, size_t html_len,
    const uint8_t *url_ptr, size_t url_len
);
XtBuf xt_markdown_parse(const uint8_t *ptr, size_t len, const uint8_t *cancel);

// Regex (Hybrid DFA; code=2 delegates to ICU)
XtBuf xt_regex_analyze(
    const uint8_t *pat_ptr, size_t pat_len,
    const uint8_t *flags_ptr, size_t flags_len,
    const uint8_t *text_ptr, size_t text_len,
    uint32_t max_matches, uint32_t max_captures,
    const uint8_t *cancel
);

// Crypto & Base64
int32_t xt_hash_all_parallel(
    const uint8_t *ptr, size_t len,
    const uint8_t *cancel,
    uint8_t *out_292
);
void xt_sha3_512(const uint8_t *ptr, size_t len, uint8_t *out_64);
void xt_sha224(const uint8_t *ptr, size_t len, uint8_t *out_28);
void xt_ripemd160(const uint8_t *ptr, size_t len, uint8_t *out_20);
XtBuf xt_base64_encode(const uint8_t *ptr, size_t len, uint8_t url_safe);
XtBuf xt_base64_decode(const uint8_t *ptr, size_t len, uint8_t url_safe);
XtBuf xt_strip_ascii_whitespace(const uint8_t *ptr, size_t len);

// CSS Color
XtBuf xt_color_format_all(double x, double y, double z, double alpha);

// Text Statistics (UAX #29)
typedef uint8_t (*XtCancelCallback)(void *ctx);
XtTextStats xt_text_stats(const uint8_t *ptr, size_t len, const uint8_t *cancel);
XtTextStats xt_text_stats_cancellable(const uint8_t *ptr, size_t len, XtCancelCallback cb, void *ctx);

// Image NEON SIMD
int32_t xt_image_has_transparency_rgba8(const uint8_t *ptr, size_t pixel_count, uint8_t alpha_offset);
void xt_image_grayscale_rgba8(const uint8_t *src_ptr, uint8_t *dst_ptr, size_t pixel_count);

// Emoji zero-copy mmap search
XtBuf xt_emoji_search_mmap(
    const uint8_t *cat_ptr, size_t cat_len,
    const uint8_t *query_ptr, size_t query_len,
    uint32_t limit
);

#ifdef __cplusplus
}
#endif

#endif
