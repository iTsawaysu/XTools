pub mod color_engine;
pub mod crypto_engine;
pub mod diff_engine;
pub mod emoji_engine;
pub mod ffi;
pub mod html_engine;
pub mod image_engine;
pub mod json_engine;
pub mod regex_engine;
pub mod text_stats;
pub mod xml_sql_engine;
pub mod yaml_engine;

#[unsafe(no_mangle)]
pub extern "C" fn xt_core_version() -> u32 {
    1
}
