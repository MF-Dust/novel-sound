//! 官方字体包列表与阅读字号数据。
//!
//! 静态证据（官方 7.4.3.32，`com.dragon.read.rpc.model`）：
//! - `GET /reading/reader/font/get_font_types/v:version/`
//!   → `GetReaderFontTypesResponse.data: List<ReaderFontTypeData>`，
//!   `GetReaderFontTypesRequest{fontOrderKey, requireVariableFonts}`。
//! - `GET /reading/reader/font/get/`
//!   → `GetReaderFontResponse.data: FontData{fontSize}`，
//!   `GetReaderFontRequest{fontSize}`。
//!
//! `v:version` 是官方客户端字面发出的路径段，不是占位符（与
//! `/reading/bookapi/search/rank_list/v:version/` 同一约定）。

use futures::future::BoxFuture;
use serde_json::Value;

use crate::endpoints::base::{
    dragon_read_headers, reading724_params, Upstream, UpstreamMode, UpstreamRequestSpec,
    HOST_FQNOVEL,
};
use crate::endpoints::util::{default_val, set_param};
use crate::endpoints::{Ctx, Params, Server};
use crate::error::{ApiError, ApiResult};

const FONT_TYPES_PATH: &str = "/reading/reader/font/get_font_types/v:version/";
const FONT_DATA_PATH: &str = "/reading/reader/font/get/";

/// `fontOrderKey` 的最长长度。官方取值是短标识串，超长的一律拒绝而不是转发。
const FONT_ORDER_KEY_MAX_LEN: usize = 64;

/// 字体包列表（可下载字体）。
///
/// 返回体原样透传：`data[]` 的每一项是 `ReaderFontTypeData`，客户端需要的
/// `readerFontId`/`fontTitle`/`fontFamily`/`fileUrl`/`fontPic`/`fontVipType`
/// 等字段都在里面。这里不裁剪字段 —— 字体列表的 UI 直接吃上游结构。
fn font_types<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let font_order_key = params.get_str("font_order_key");
        if font_order_key.len() > FONT_ORDER_KEY_MAX_LEN {
            return Err(ApiError::BadRequest("font_order_key 过长".to_string()));
        }
        let require_variable_fonts = default_val(&params.get_str("require_variable_fonts"), "true");

        let mut query = reading724_params();
        if !font_order_key.is_empty() {
            set_param(&mut query, "fontOrderKey", &font_order_key);
        }
        set_param(&mut query, "requireVariableFonts", &require_variable_fonts);

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: FONT_TYPES_PATH.to_string(),
                params: query,
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

/// 阅读字号数据（官方按当前字号回一个 `FontData`）。
fn font_data<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let raw = params.get_str("font_size");
        let font_size = if raw.is_empty() {
            0
        } else {
            raw.parse::<i64>()
                .map_err(|_| ApiError::BadRequest("font_size 必须是整数".to_string()))?
        };
        if !(0..=512).contains(&font_size) {
            return Err(ApiError::BadRequest(
                "font_size 超出允许范围 (0-512)".to_string(),
            ));
        }

        let mut query = reading724_params();
        set_param(&mut query, "fontSize", font_size.to_string());

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: FONT_DATA_PATH.to_string(),
                params: query,
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

pub fn register(s: &mut Server) {
    s.add_route("font_types", font_types);
    s.add_route("font_data", font_data);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_version_segment_stays_literal() {
        // `v:version` 是官方客户端字面发出的路径段。上游 URL 构造只做拼接，
        // 一旦有人把它当占位符替换掉，字体包列表会整片 404。
        let url = crate::endpoints::util::build_upstream_url(
            HOST_FQNOVEL,
            FONT_TYPES_PATH,
            &[("a".to_string(), "b".to_string())],
        );
        assert!(url.contains("/reading/reader/font/get_font_types/v:version/?a=b"));
    }
}
