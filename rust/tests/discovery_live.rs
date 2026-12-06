//! 新增在线服务的真实上游冒烟测试。
//!
//! 默认不跑（`#[ignore]`），只在联调时显式触发：
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test discovery_live -- --ignored --nocapture
//! ```
//!
//! 离线契约测试只能证明「路由与参数名与 REA 观察到的实现一致」；这条链路验证
//! 的另一半是服务端是否真的接受这些参数。**注意**：这里断言的是「拿到的是
//! 业务 JSON」，不是「拿到的是成功码」—— 上游对未登录/无权限的请求回
//! `code != 0`，那同样证明端点路径、host、签名和参数名都是对的。

mod common;

use common::{build_server, pool_json, TempDir};
use fqapi_core::endpoints::Params;

fn pairs(values: &[(&str, &str)]) -> Params {
    Params::from_pairs(
        values
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect(),
    )
}

async fn call(name: &str, values: &[(&str, &str)]) -> serde_json::Value {
    let dir = TempDir::new(&format!("discovery-live-{name}"));
    let srv = build_server(&dir, None, &[], &[], &pool_json(1)).await;
    let handler = srv.handler(name).unwrap_or_else(|| panic!("route {name}"));
    handler(&srv.ctx, &pairs(values))
        .await
        .unwrap_or_else(|e| panic!("{name}: upstream call failed: {e}"))
}

/// 官方字体包列表：真实返回 `data[]`，每项带下载地址。
#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_font_types_returns_downloadable_fonts() {
    let value = call("font_types", &[]).await;
    assert_eq!(value["code"], 0, "font types must succeed: {value}");
    let fonts = value["data"].as_array().expect("data[]");
    assert!(!fonts.is_empty(), "the official list is never empty");
    let first = &fonts[0];
    for key in ["font_title", "file_url", "font_family", "reader_font_id"] {
        assert!(
            !first[key].is_null(),
            "font entry is missing {key}: {first}"
        );
    }
    println!("fonts: {} entries, first = {}", fonts.len(), first["font_title"]);
}

/// 话题标签：真实返回分类标签与筛选标签。
#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_topic_tags_returns_tags() {
    let value = call("topic_tags", &[("book_id", "6883748331202284558")]).await;
    assert_eq!(value["code"], 0, "topic tags must succeed: {value}");
    let tags = value["data"]["topic_tags"]
        .as_array()
        .or_else(|| value["data"]["category_tags"].as_array())
        .expect("tag list");
    assert!(!tags.is_empty(), "tags are never empty for a real book");
    println!("tags: {}", tags.len());
}

/// 粉丝榜页签：真实返回这本书可用的榜单。
#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_fan_rank_tabs_lists_the_boards() {
    let value = call(
        "fan_rank_tabs",
        &[("book_id", "6883748331202284558"), ("rank_type", "0")],
    )
    .await;
    assert_eq!(value["code"], 0, "fan rank tabs must succeed: {value}");
    let tabs = value["data"]["tab_info"].as_array().expect("tab_info[]");
    assert!(!tabs.is_empty(), "a real book always has fan rank boards");
    for tab in tabs {
        assert!(!tab["title"].as_str().unwrap_or("").is_empty());
        assert!(tab["rank_type"].as_i64().is_some());
    }
    println!("fan rank tabs: {}", tabs.len());
}

/// 粉丝榜列表：**当前上游恒回 101003**（页签接口同一本书是正常的）。这里钉住
/// 现状：路径与签名都到了上游，拿到的是业务错误码而不是 404/传输失败。
#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_fan_rank_list_reaches_the_upstream() {
    let value = call(
        "fan_rank_list",
        &[("book_id", "7628458509469764632"), ("rank_type", "4")],
    )
    .await;
    assert!(
        value.get("code").is_some(),
        "the upstream must answer with a business envelope, got {value}"
    );
    println!("fan rank list: code={} message={}", value["code"], value["message"]);
}

/// 书单：未登录时上游回业务错误码，但只要拿到业务 JSON 就说明路径与签名正确。
#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_booklist_reaches_the_upstream() {
    let value = call("booklist", &[("genre", "0"), ("page_count", "3")]).await;
    assert!(
        value.get("code").is_some(),
        "the upstream must answer with a business envelope, got {value}"
    );
    println!("booklist: code={} message={}", value["code"], value["message"]);
}
