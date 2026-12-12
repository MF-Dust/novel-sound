// fqapi_core - the Rust native core for the fqapp Android client.
//
// NOTE: flutter_rust_bridge must be able to find its generated module
// declaration in this file; it is declared explicitly below so code generation
// is a no-op on lib.rs. Keep this file free of inner (`//!`) crate docs: the
// generator inserts its declaration as the first line, and an inner doc comment
// after an item is a compile error (E0753).
//
// Layering:
//   api       - flutter_rust_bridge surface (transport for the Flutter app)
//   reader    - FRB-exported DTO wrappers over fqapi-reader
//   server    - loopback HTTP adapter over hyper 1.x
//   desktop_* - desktop media proxy & async CDN range fetcher

pub(crate) mod ai_sync_dto;
pub mod api;
#[cfg(target_os = "android")]
mod core_log;
pub(crate) mod reader;
mod server;
pub(crate) mod storage_audio_dto;

mod frb_generated;

// 桌面播放器在 macOS 上也要能起本地回环服务，`fq_desktop_media_*` 才会被导出；
// 漏掉 macos 时 dylib 里没有这些符号，macOS 端 FFI 一调就崩（#489）。
#[cfg(any(
    target_os = "windows",
    target_os = "linux",
    target_os = "ios",
    target_os = "macos"
))]
mod desktop_fetch;
#[cfg(any(
    target_os = "windows",
    target_os = "linux",
    target_os = "ios",
    target_os = "macos"
))]
mod desktop_media;
