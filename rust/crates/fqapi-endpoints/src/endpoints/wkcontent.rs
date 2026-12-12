//! `wkcontent` endpoint: audio speech text. Port of `wkcontent.go`.
//!
//! The upstream route and its fixed query bag are shared with the
//! `audio_text` timeline endpoint; see [`SpeechTextRequest`].

use futures::future::BoxFuture;
use serde_json::Value;

use crate::endpoints::base::{Upstream, UpstreamMode, UpstreamRequestSpec};
use crate::endpoints::speech_text::{SpeechTextRequest, WKCONTENT_UPDATE_VERSION_CODE};
use crate::endpoints::{Ctx, Params, Server};
use fqapi_upstream::error::{ApiError, ApiResult};

fn wkcontent_headers() -> Vec<(String, String)> {
    vec![
        ("User-Agent".to_string(), "com.cat.readall/15800 (Linux; U; Android 9; zh_CN; FRD-AL10; Build/HUAWEIFRD-AL10; Cronet/TTNetVersion:fc4cebd3 2024-12-10 QuicVersion:d9628e3d 2024-10-11)".to_string()),
        ("sdk-version".to_string(), "2".to_string()),
        ("passport-sdk-version".to_string(), "505317".to_string()),
        ("x-vc-bdturing-sdk-version".to_string(), "4.0.3.cn".to_string()),
        ("x-tt-request-tag".to_string(), "n=0;s=1;p=0".to_string()),
        ("x-ss-dp".to_string(), "6589".to_string()),
    ]
}

pub async fn fetch_wkcontent(
    ctx: &Ctx,
    item_ids: &str,
    genre: &str,
    tone_id: &str,
) -> ApiResult<Value> {
    let request = SpeechTextRequest {
        item_id: item_ids,
        genre,
        tone_id,
        update_version_code: WKCONTENT_UPDATE_VERSION_CODE,
    };
    Upstream::new(ctx.up.clone())
        .json(&UpstreamRequestSpec {
            mode: UpstreamMode::DeviceSigned,
            raw_url: Some(request.raw_url()),
            headers: wkcontent_headers(),
            ..Default::default()
        })
        .await
}

fn handle<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let item_ids = params.get_str("item_ids");
        if item_ids.is_empty() {
            return Err(ApiError::BadRequest("缺少item_ids参数".to_string()));
        }
        let genre = crate::endpoints::util::default_val(&params.get_str("genre"), "4");
        let tone_id = crate::endpoints::util::default_val(&params.get_str("tone_id"), "99");
        fetch_wkcontent(ctx, &item_ids, &genre, &tone_id).await
    })
}

pub fn register(s: &mut Server) {
    s.add_route("wkcontent", handle);
}
