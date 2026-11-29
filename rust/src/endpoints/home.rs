//! `homepage_recommend` and `ugc_stories` endpoints.
//! The `reading724Params` bag lives in `endpoints::base`; the wrapper below
//! only adapts it to `Params` for this module and `search`.

use futures::future::BoxFuture;
use serde_json::Value;

use crate::endpoints::base::{dragon_read_headers, Upstream, UpstreamMode, UpstreamRequestSpec};
use crate::endpoints::base::{HOST_FQNOVEL, HOST_FQNOVELA};
use crate::endpoints::session::{record_device_session, session_id_from_response};
use crate::endpoints::util::{default_val, raw_json};
use crate::endpoints::{Ctx, Params, Server, INTERNAL_DEVICE_PIN_KEY};
use crate::error::{ApiError, ApiResult};

const HOMEPAGE_RECOMMEND_PATH: &str = "/reading/bookapi/bookmall/tab/v";
const UGC_STORY_FEED_PATH: &str = "/reading/ugc/feed/cell_data/v";

/// Go's `reading724Params` (content_util.go), in `Params` form.
pub(crate) fn reading724_params() -> Params {
    Params::from_pairs(crate::endpoints::base::reading724_params())
}
/// 顶栏选中下标 `(tab_index, last_tab_index)`。
///
/// 上游按 `tab_index` 决定回哪个 tab 的 `cell_data`，只带 `tab_type` 不够：
/// 这里曾经把它写死成 `"0"`，于是任何分类都拿回推荐流的区块——客户端表现为
/// 「听书」里显示推荐榜/猜你喜欢。官方请求模型里 `tabIndex` / `lastTabIndex`
/// 是正式字段（J:rpc/model/BookstoreTabRequest.java:130,182），选中下标由
/// `m0.java:3091` 的 `setBookMallTabDataList(arrayList, i)` 维护。
///
/// 缺省时两者都退化成 "0"（老调用方只发 `tab_type`，与改动前一致）。
fn strip_indexes(params: &Params) -> (String, String) {
    let tab_index = default_val(&params.get_str("tab_index"), "0");
    let last_tab_index = default_val(&params.get_str("last_tab_index"), tab_index.as_str());
    (tab_index, last_tab_index)
}

fn homepage_recommend<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let client_template = default_val(&params.get_str("client_template"), "0");
        let tab_type = default_val(&params.get_str("tab_type"), "2");
        let offset = default_val(&params.get_str("offset"), "0");
        let (tab_index, last_tab_index) = strip_indexes(params);
        let session_id = params.get_str("session_id");

        let mut p = reading724_params();
        p.set("last_search_query_from_rec", "false");
        p.set("ClickedContent", "");
        p.set("client_template", client_template);
        p.set("last_tab_index", last_tab_index);
        p.set("screen_width_px", "1281");
        p.set("classic_tab_style", "v3");
        p.set("tab_type", tab_type);
        p.set("first_use_category_select", "false");
        p.set("last_session_video_tab_type", "0");
        p.set("current_name", "");
        p.set("disable_digg_stat", "false");
        p.set("ecom_refresh_type", "0");
        p.set("pad_column_cover", "0");
        p.set("last_tab_type", "0");
        p.set("req_rank_category_id", "0");
        p.set("video_tab_cold_start", "0");
        p.set("offset", offset);
        if !session_id.is_empty() {
            p.set("session_id", session_id.clone());
        }
        p.set("video_type_preferences_str", "[]");
        p.set("auth_aweme", "false");
        p.set("cold_start_is_double_gd", "false");
        p.set("page_entry_time", "0");
        p.set("cold_start_session", "1");
        p.set("tab_index", tab_index);
        p.set("lore_tab_style", "v5");
        p.set("device_level", "3");
        p.set("unlimited_short_series_change_type", "0");
        p.set("book_id", "0");
        p.set("ecom_impression_start_time", "0");
        p.set("enable_search_box_collapse", "false");
        p.set("landing_bottom_tab_type", "0");
        p.set("bottom_tab_type", "0");
        p.set("top_tab_extra", "");
        p.set("migration_top_tab_enable", "false");
        p.set("auth_backward", "true");
        p.set("pad_column_detail", "0");
        p.set("after_genre_preference_popup", "0");
        p.set("client_req_type", "1");
        p.set("req_rank_algo", "101");
        p.set("unlimited_short_series_next_offset", "0");
        p.set("normal_session_cnt_in_day", "6");
        p.set("cold_start_session_cnt_in_day", "2");
        p.set("sys_mini_window", "1");
        p.set("app_mini_window", "0");
        p.set("har_status", "0");
        p.set("cold_start_session_cnt_in_life", "2");
        p.set("charging", "0");
        p.set("normal_session_cnt_in_life", "6");
        p.set("is_power_save_mode", "0");
        p.set("app_dark_mode", "0");
        p.set("screen_brightness", "36");
        p.set("battery_pct", "10");
        p.set("down_speed", "51430");
        p.set("sys_dark_mode", "0");
        p.set("font_scale", "100");
        p.set("network_type", "4");
        p.set("current_volume", "0");

        let spec = UpstreamRequestSpec {
            mode: UpstreamMode::DeviceSigned,
            host: HOST_FQNOVEL.to_string(),
            path: HOMEPAGE_RECOMMEND_PATH.to_string(),
            params: p.to_pairs(),
            headers: dragon_read_headers(),
            pin_device: params.get_str(INTERNAL_DEVICE_PIN_KEY),
            ..Default::default()
        };

        let (raw, dev) = Upstream::new(ctx.up.clone()).raw_with_device(&spec).await?;
        if !dev.device_id.is_empty() {
            let opened = session_id_from_response(&raw);
            if !opened.is_empty() {
                record_device_session(&opened, &dev.device_id);
            }
            if !session_id.is_empty() {
                record_device_session(&session_id, &dev.device_id);
            }
        }
        raw_json(&raw)
    })
}

fn ugc_stories<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let raw_offset = params.get_str("offset");
        let offset = if raw_offset.is_empty() {
            0
        } else {
            raw_offset
                .parse::<u64>()
                .map_err(|_| ApiError::BadRequest("offset必须是非负整数".to_string()))?
        };

        let mut p = Params::new();
        p.set("offset", offset.to_string());
        p.set("tab_type_new", "8");
        p.set("aid", "1967");
        let session_id = params.get_str("session_id");
        if !session_id.is_empty() {
            p.set("session_id", session_id);
        }

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::NoSign,
                host: HOST_FQNOVELA.to_string(),
                path: UGC_STORY_FEED_PATH.to_string(),
                params: p.to_pairs(),
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

pub fn register(s: &mut Server) {
    s.add_route("homepage_recommend", homepage_recommend);
    s.add_route("ugc_stories", ugc_stories);
}

#[cfg(test)]
mod tests {
    use super::strip_indexes;
    use crate::endpoints::Params;

    fn params(pairs: &[(&str, &str)]) -> Params {
        Params::from_pairs(
            pairs
                .iter()
                .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
                .collect(),
        )
    }

    #[test]
    fn audio_tab_reports_its_own_index() {
        // 「听书」在本地六分类里是第 5 项。以前这里写死 "0"，上游就回推荐流
        // 的区块，「听书」里画出推荐榜——真机复现过的那条路径。
        let (tab_index, last_tab_index) =
            strip_indexes(&params(&[("tab_type", "5"), ("tab_index", "5")]));
        assert_eq!(tab_index, "5");
        assert_eq!(last_tab_index, "5", "没带 last 时跟上当前下标");
    }

    #[test]
    fn the_previous_index_is_forwarded_as_sent() {
        let (tab_index, last_tab_index) = strip_indexes(&params(&[
            ("tab_type", "5"),
            ("tab_index", "5"),
            ("last_tab_index", "0"),
        ]));
        assert_eq!(tab_index, "5");
        assert_eq!(last_tab_index, "0");
    }

    #[test]
    fn legacy_callers_still_land_on_the_first_tab() {
        let (tab_index, last_tab_index) = strip_indexes(&params(&[("tab_type", "2")]));
        assert_eq!(tab_index, "0");
        assert_eq!(last_tab_index, "0");
    }
}
