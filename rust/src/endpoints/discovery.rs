//! 官方书单（UGC 书单）、粉丝榜／人气榜与话题标签。
//!
//! 静态证据（官方 7.4.3.32，dex 字符串表 + `com.dragon.read.rpc.model`）：
//!
//! | 上游路径 | 请求模型 | 响应模型 |
//! |---|---|---|
//! | `GET /reading/ugc/booklist/get/v` | `GetCreatorBookListRequest{genre, pageIndex, pageCount}` | `GetBookListResponse.data: GetBookListRespData{bookList[], totalCount, ...}` |
//! | `GET /reading/ugc/fan_rank/tab/v` | `GetFanRankTabRequest{rankType, isPrevious, sourceType}` | `GetFanRankTabResponse.data: FanRankTabData{tabInfo[], rankData{}}` |
//! | `GET /reading/ugc/fan_rank/list/v` | `GetFanRankListRequest{bookId, offset, count, fanRankType, fanRankPos, loadDirection, optionalFanRankTypes, newReaderCover, sourceType, userId}` | `GetFanRankListResponse.data: FanRankListData` |
//! | `GET /reading/ugc/topic_tag/get/v` | `GetTopicTagRequest{bookId, forumId, contentType, postType, tagTopicId, topicTitle, topicContent, needRecommendTag, sourcePage}` | `GetTopicTagResponse.data: GetTopicTagData` |
//!
//! 枚举字段（`FanRankType` / `FanRankPosition` / `FanRankLoadDirection` /
//! `UgcRelativeType` / `PostType` / `SourcePageType`）的数值映射在 `<clinit>`
//! 里，JADX 反汇编取不到（`body_status: not_available`），所以这里一律按
//! **上游原值**转发调用方给的值，不在本地枚举里猜序数：猜错会静默换成另一个
//! 榜单类型，比让调用方显式给出数字更糟。缺省值只用 0 / false 这类中性值。

use futures::future::BoxFuture;
use serde_json::Value;

use crate::endpoints::base::{
    dragon_read_headers, reading724_params, Upstream, UpstreamMode, UpstreamRequestSpec,
    HOST_FQNOVEL,
};
use crate::endpoints::util::{default_val, set_param};
use crate::endpoints::{Ctx, Params, Server};
use crate::error::{ApiError, ApiResult};

const BOOKLIST_PATH: &str = "/reading/ugc/booklist/get/v";
const FAN_RANK_TAB_PATH: &str = "/reading/ugc/fan_rank/tab/v";
const FAN_RANK_LIST_PATH: &str = "/reading/ugc/fan_rank/list/v";
const TOPIC_TAG_PATH: &str = "/reading/ugc/topic_tag/get/v";

/// 上游 `pageCount` 的硬上限。官方一页 20 条，超出这个量级只会拖慢首屏。
const BOOKLIST_PAGE_COUNT_MAX: i64 = 50;
/// 上游 `count` 的硬上限（粉丝榜一页）。
const FAN_RANK_COUNT_MAX: i64 = 50;
/// 分页偏移量的硬上限，挡住把上游当无限翻页器的调用。
const OFFSET_MAX: i64 = 100_000;

fn parse_int(params: &Params, key: &str, default: i64, min: i64, max: i64) -> ApiResult<i64> {
    let raw = params.get_str(key);
    if raw.is_empty() {
        return Ok(default);
    }
    let value = raw
        .parse::<i64>()
        .map_err(|_| ApiError::BadRequest(format!("{key} 必须是整数")))?;
    if value < min || value > max {
        return Err(ApiError::BadRequest(format!(
            "{key} 超出允许范围 ({min}-{max})"
        )));
    }
    Ok(value)
}

fn parse_bool(params: &Params, key: &str, default: bool) -> ApiResult<bool> {
    match params.get_str(key).as_str() {
        "" => Ok(default),
        "true" | "1" => Ok(true),
        "false" | "0" => Ok(false),
        _ => Err(ApiError::BadRequest(format!("{key} 只能是 true 或 false"))),
    }
}

/// 官方书单：`/api/v1/booklists?genre=&page_index=&page_count=`。
fn booklist<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let genre = parse_int(params, "genre", 0, 0, 64)?;
        let page_index = parse_int(params, "page_index", 0, 0, OFFSET_MAX)?;
        let page_count = parse_int(params, "page_count", 20, 1, BOOKLIST_PAGE_COUNT_MAX)?;

        let mut query = reading724_params();
        set_param(&mut query, "genre", genre.to_string());
        set_param(&mut query, "pageIndex", page_index.to_string());
        set_param(&mut query, "pageCount", page_count.to_string());

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: BOOKLIST_PATH.to_string(),
                params: query,
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

/// 粉丝榜／人气榜的榜单页签：`/api/v1/books/:id/fan-rank/tabs?rank_type=`。
fn fan_rank_tabs<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let rank_type = parse_int(params, "rank_type", 0, 0, 32)?;
        let is_previous = parse_bool(params, "is_previous", false)?;

        let mut query = reading724_params();
        set_param(&mut query, "rankType", rank_type.to_string());
        set_param(
            &mut query,
            "isPrevious",
            if is_previous { "true" } else { "false" },
        );
        set_param(&mut query, "sourceType", "0");

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: FAN_RANK_TAB_PATH.to_string(),
                params: query,
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

/// 粉丝榜／人气榜列表：`/api/v1/books/:id/fan-rank?rank_type=&offset=&count=`。
///
/// `bookId` 必填：榜单是「这本书的粉丝」，没有书就没有榜。
///
/// **实测现状（2026-12，官方 7.4.3.32 参数）**：同一本书上
/// `/reading/ugc/fan_rank/tab/v` 正常返回榜单页签，但
/// `/reading/ugc/fan_rank/list/v` 对任何 `rank_type` / `fan_rank_pos` /
/// `load_direction` / `source_type` / `count` 组合都回
/// `101003 操作失败，请稍后再试`（直连上游则是 200 空 body）。这说明参数名与
/// 路径都已到达上游，缺的是这条 RPC 要求的某些上下文（大概率是登录态或
/// `GetFanRankListRequest` 里未暴露的客户端字段）。响应原样透传，让调用方
/// 看到上游的真实错误码，不把失败伪装成空榜单。
fn fan_rank_list<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        if book_id.is_empty() {
            return Err(ApiError::BadRequest("缺少 book_id 参数".to_string()));
        }
        let rank_type = parse_int(params, "rank_type", 0, 0, 32)?;
        let offset = parse_int(params, "offset", 0, 0, OFFSET_MAX)?;
        let count = parse_int(params, "count", 20, 1, FAN_RANK_COUNT_MAX)?;
        let new_reader_cover = parse_bool(params, "new_reader_cover", false)?;

        let mut query = reading724_params();
        set_param(&mut query, "bookId", &book_id);
        set_param(&mut query, "fanRankType", rank_type.to_string());
        set_param(&mut query, "offset", offset.to_string());
        set_param(&mut query, "count", count.to_string());
        // `fanRankPos` / `loadDirection` / `sourceType` 是上游枚举，序数在 Kotlin
        // `<clinit>` 里，静态分析取不到。三者都能被调用方覆盖，缺省值只用 0
        // 这个中性值：实测这三个字段都不是 101003 的原因（全部组合扫过）。
        set_param(
            &mut query,
            "fanRankPos",
            default_val(&params.get_str("fan_rank_pos"), "0"),
        );
        set_param(
            &mut query,
            "loadDirection",
            default_val(&params.get_str("load_direction"), "0"),
        );
        set_param(
            &mut query,
            "sourceType",
            default_val(&params.get_str("source_type"), "0"),
        );
        set_param(
            &mut query,
            "newReaderCover",
            if new_reader_cover { "true" } else { "false" },
        );
        let user_id = params.get_str("user_id");
        if !user_id.is_empty() {
            set_param(&mut query, "userId", &user_id);
        }
        let optional_types = params.get_str("optional_fan_rank_types");
        if !optional_types.is_empty() {
            set_param(&mut query, "optionalFanRankTypes", &optional_types);
        }

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: FAN_RANK_LIST_PATH.to_string(),
                params: query,
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

/// 话题标签：`/api/v1/books/:id/topic-tags`，或按帖子
/// `/api/v1/forums/:id/topic-tags`。
///
/// 官方请求模型里 `bookId` 与 `forumId` 至少给一个；都不给时上游回的是一份
/// 泛化标签，对发布器没有意义，所以这里直接拒绝。
fn topic_tags<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        let forum_id = params.get_str("forum_id");
        if book_id.is_empty() && forum_id.is_empty() {
            return Err(ApiError::BadRequest(
                "缺少 book_id 或 forum_id 参数".to_string(),
            ));
        }
        let need_recommend_tag = parse_bool(params, "need_recommend_tag", true)?;

        let mut query = reading724_params();
        if !book_id.is_empty() {
            set_param(&mut query, "bookId", &book_id);
        }
        if !forum_id.is_empty() {
            set_param(&mut query, "forumId", &forum_id);
        }
        // `contentType` / `postType` 是枚举原值，调用方不传就保持 0。
        set_param(
            &mut query,
            "contentType",
            default_val(&params.get_str("content_type"), "0"),
        );
        set_param(
            &mut query,
            "postType",
            default_val(&params.get_str("post_type"), "0"),
        );
        set_param(&mut query, "sourcePage", "0");
        set_param(
            &mut query,
            "needRecommendTag",
            if need_recommend_tag { "true" } else { "false" },
        );
        for key in ["tag_topic_id", "topic_title", "topic_content"] {
            let value = params.get_str(key);
            if !value.is_empty() {
                let upstream_key = match key {
                    "tag_topic_id" => "tagTopicId",
                    "topic_title" => "topicTitle",
                    _ => "topicContent",
                };
                set_param(&mut query, upstream_key, &value);
            }
        }

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: TOPIC_TAG_PATH.to_string(),
                params: query,
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

pub fn register(s: &mut Server) {
    s.add_route("booklist", booklist);
    s.add_route("fan_rank_tabs", fan_rank_tabs);
    s.add_route("fan_rank_list", fan_rank_list);
    s.add_route("topic_tags", topic_tags);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn params(pairs: &[(&str, &str)]) -> Params {
        Params::from_pairs(
            pairs
                .iter()
                .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
                .collect(),
        )
    }

    #[test]
    fn integer_bounds_reject_instead_of_clamping() {
        // 夹紧会把「翻到第 20 万页」变成一个静默返回第一页的请求。
        assert!(parse_int(&params(&[("offset", "100001")]), "offset", 0, 0, OFFSET_MAX).is_err());
        assert!(parse_int(&params(&[("offset", "-1")]), "offset", 0, 0, OFFSET_MAX).is_err());
        assert!(parse_int(&params(&[("count", "0")]), "count", 20, 1, 50).is_err());
        assert!(parse_int(&params(&[("count", "x")]), "count", 20, 1, 50).is_err());
        assert_eq!(parse_int(&params(&[]), "count", 20, 1, 50).unwrap(), 20);
    }

    #[test]
    fn booleans_accept_only_the_two_spellings() {
        assert!(parse_bool(&params(&[("x", "yes")]), "x", false).is_err());
        assert!(parse_bool(&params(&[("x", "1")]), "x", false).unwrap());
        assert!(!parse_bool(&params(&[("x", "0")]), "x", true).unwrap());
    }
}
