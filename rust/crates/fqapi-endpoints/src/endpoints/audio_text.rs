//! 听书文本同步端点：字幕时间轴与朗读位置映射。
//!
//! 两个端点服务于「边听边读」：
//! * `timeline`  —— 播报文本 + 起始毫秒，给字幕面板用；
//! * `timepoint` —— 音频毫秒 → 正文段落/字符偏移，给正文朗读高亮用。
//!
//! 它们的共同点是都以音频时间为基准去对齐文本，且都需要真实的 `tone_id`
//! 才返回内容，所以放在一起。

use futures::future::BoxFuture;
use serde_json::Value;

use crate::endpoints::base::{
    dragon_read_headers, reading724_params, Upstream, UpstreamMode, UpstreamRequestSpec,
    HOST_FQNOVEL,
};
use crate::endpoints::speech_text::{
    SpeechTextRequest, AUDIO_SPEECH_TEXT_HOST, AUDIO_SPEECH_TEXT_PATH, TIMELINE_UPDATE_VERSION_CODE,
};
use crate::endpoints::util::{cache_bypass, default_val, json_code_i64, set_param};
use crate::endpoints::{Ctx, Params};
use fqapi_upstream::error::{ApiError, ApiResult};

pub(crate) fn handle_timeline<'a>(
    ctx: &'a Ctx,
    params: &'a Params,
) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let item_id = default_val(&params.get_str("item_id"), &params.get_str("item_ids"));
        if item_id.is_empty() {
            return Err(ApiError::BadRequest("缺少item_id参数".to_string()));
        }
        let genre = default_val(&params.get_str("genre"), "4");
        let tone_id = default_val(&params.get_str("tone_id"), "99");

        let request = SpeechTextRequest {
            item_id: &item_id,
            genre: &genre,
            tone_id: &tone_id,
            update_version_code: TIMELINE_UPDATE_VERSION_CODE,
        };
        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: AUDIO_SPEECH_TEXT_HOST.to_string(),
                path: AUDIO_SPEECH_TEXT_PATH.to_string(),
                params: request.params(),
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

/// Audio time points: GET → `/reading/reader/audio/timepoint/`.
///
/// Mirrors the official `AudioTimePointRequest` (`ro4/f.java` `$GET
/// /reading/reader/audio/timepoint/`). The answer is the mapping that makes
/// listen-along highlighting possible without any text matching: each entry
/// carries `start_para` / `start_para_off` / `end_para` / `end_para_off`
/// (paragraph index plus character offset inside it) against an audio window
/// `start_time` / `end_time` in milliseconds.
///
/// `req_type` selects which timeline is asked for (`AudioTimePointReqType`):
/// 1 = tts (智能朗读), 2 = audio (真人讲书), 3 = para_match_audio,
/// 4 = para_match_text, 5 = local book tts.
///
/// Measured against the live upstream (2026-10), **3 is the one that answers
/// with usable offsets**: 1 replies `101049 TTS_MAY_HASNT_PRODUCT` for books
/// without generated speech, 2 replies `101002 NOVEL_DATA_GET_ERROR`, and 4
/// answers `code:0` but with every offset zero and `positionV2: null`. Only 3
/// carries the paragraph ranges the reader needs, so it is the default here.
const AUDIO_TIMEPOINT_PATH: &str = "/reading/reader/audio/timepoint/";

async fn fetch_timepoint(
    ctx: &Ctx,
    book_id: &str,
    item_id: &str,
    tone_id: &str,
    req_type: &str,
) -> ApiResult<Value> {
    let mut p = reading724_params();
    set_param(&mut p, "book_id", book_id);
    set_param(&mut p, "item_id", item_id);
    set_param(&mut p, "tone_id", tone_id);
    set_param(&mut p, "req_type", req_type);

    Upstream::new(ctx.up.clone())
        .json(&UpstreamRequestSpec {
            mode: UpstreamMode::DeviceSigned,
            host: HOST_FQNOVEL.to_string(),
            path: AUDIO_TIMEPOINT_PATH.to_string(),
            params: p,
            headers: dragon_read_headers(),
            ..Default::default()
        })
        .await
}

fn non_empty_str_field(v: &Value, keys: &[&str]) -> bool {
    let Some(obj) = v.as_object() else {
        return false;
    };
    keys.iter().any(|k| {
        obj.get(*k)
            .and_then(|val| val.as_str())
            .is_some_and(|s| !s.trim().is_empty())
    })
}

/// Returns `true` when a `req_type=2` timepoint payload indicates that
/// type 2 is unavailable/empty/missing novel mapping and should fall back
/// to `req_type=3` (remembered per `book_id` in `CacheStore::timepoints_fallback`).
pub(crate) fn should_fallback_timepoint_type2(val: &Value, audio_item_id: &str) -> bool {
    if let Some(code) = json_code_i64(val, "code") {
        if matches!(code, 101002 | 1301008) {
            return true;
        }
        if code != 0 {
            return false;
        }
    }

    let Some(match_obj) = val
        .get("para_match_data")
        .or_else(|| val.get("data"))
        .and_then(|v| v.as_object())
    else {
        return true;
    };

    if let Some(by_audio) = match_obj
        .get("audio_para_match_data")
        .and_then(|v| v.as_object())
    {
        if by_audio.is_empty() {
            return true;
        }
        let chosen_key = if !audio_item_id.is_empty() && by_audio.contains_key(audio_item_id) {
            audio_item_id
        } else {
            let Some(first) = by_audio.keys().next() else {
                return true;
            };
            first.as_str()
        };
        let Some(points) = by_audio.get(chosen_key).and_then(|v| v.as_array()) else {
            return true;
        };
        if points.is_empty() {
            return true;
        }
        let has_item_ids_alias = match_obj
            .get("item_ids")
            .and_then(|v| v.as_object())
            .and_then(|m| m.get(chosen_key))
            .and_then(|v| v.as_object())
            .is_some_and(|per_audio| {
                per_audio
                    .values()
                    .any(|v| v.as_str().is_some_and(|s| !s.trim().is_empty()))
            });
        let has_point_novel_id = points
            .iter()
            .any(|p| non_empty_str_field(p, &["novel_item_id", "item_id"]));
        return !(has_item_ids_alias || has_point_novel_id);
    }

    let Some(flat) = match_obj
        .get("time_points")
        .or_else(|| match_obj.get("timePoints"))
        .and_then(|v| v.as_array())
    else {
        return true;
    };
    if flat.is_empty() {
        return true;
    }
    !flat
        .iter()
        .any(|p| non_empty_str_field(p, &["novel_item_id", "item_id"]))
}

pub(crate) fn handle_timepoint<'a>(
    ctx: &'a Ctx,
    params: &'a Params,
) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        let item_id = default_val(&params.get_str("item_id"), &params.get_str("chapter_id"));
        if book_id.is_empty() || item_id.is_empty() {
            return Err(ApiError::BadRequest(
                "缺少参数: book_id / item_id 均为必填".to_string(),
            ));
        }
        let tone_id = default_val(&params.get_str("tone_id"), "0");
        let req_type = default_val(&params.get_str("req_type"), "3");
        let bypass = cache_bypass(params);

        if req_type != "2" {
            return fetch_timepoint(ctx, &book_id, &item_id, &tone_id, &req_type).await;
        }

        if !bypass && ctx.cache().timepoints_fallback.contains(&book_id) {
            return fetch_timepoint(ctx, &book_id, &item_id, &tone_id, "3").await;
        }

        let val = fetch_timepoint(ctx, &book_id, &item_id, &tone_id, "2").await?;
        if should_fallback_timepoint_type2(&val, &item_id) {
            ctx.cache().timepoints_fallback.insert(book_id);
            return fetch_timepoint(ctx, &params.get_str("book_id"), &item_id, &tone_id, "3").await;
        }
        Ok(val)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn timepoint_type2_fallback_detection() {
        // 101002 / 1301008 -> fall back
        assert!(should_fallback_timepoint_type2(
            &json!({"code": 101002, "message": "NOVEL_DATA_GET_ERROR"}),
            "100"
        ));
        assert!(should_fallback_timepoint_type2(
            &json!({"code": 1301008}),
            "100"
        ));
        // Other non-zero upstream errors (e.g. 429/500-equivalent) must not poison fallback
        assert!(!should_fallback_timepoint_type2(
            &json!({"code": 101003}),
            "100"
        ));
        // Empty flat points -> fall back
        assert!(should_fallback_timepoint_type2(
            &json!({"code": 0, "data": {"time_points": []}}),
            "100"
        ));
        // Flat points without novel_item_id -> fall back
        assert!(should_fallback_timepoint_type2(
            &json!({"code": 0, "data": {"time_points": [{"start_time": 100}]}}),
            "100"
        ));
        // Valid mapping with novel_item_id -> keep type 2
        assert!(!should_fallback_timepoint_type2(
            &json!({
                "code": 0,
                "para_match_data": {
                    "audio_para_match_data": {
                        "100": [{"start_time": 0, "start_para": 0, "start_para_off": 0}]
                    },
                    "item_ids": {
                        "100": {"0": "200"}
                    }
                }
            }),
            "100"
        ));
    }
}
