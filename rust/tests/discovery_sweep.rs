//! 真实上游参数扫描（联调工具，默认不跑）：
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test discovery_sweep -- --ignored --nocapture --test-threads=1
//! ```
//!
//! 用途：REA 能给出请求模型的字段名，但 Kotlin 枚举的数值序数在 `<clinit>`
//! 里，静态分析取不到。这个测试把候选组合打到真实上游，用返回码反推哪个组合
//! 被接受，结论再写回实现。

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

const BOOK: &str = "7628458509469764632";

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn sweep_fan_rank_list() {
    let dir = TempDir::new("sweep-fan-rank");
    let srv = build_server(&dir, None, &[], &[], &pool_json(1)).await;
    let h = srv.handler("fan_rank_list").expect("route");

    let combos: Vec<(&str, Vec<(&str, &str)>)> = vec![
        ("minimal", vec![("book_id", BOOK), ("rank_type", "4")]),
        (
            "with count",
            vec![("book_id", BOOK), ("rank_type", "4"), ("count", "10")],
        ),
        (
            "new_reader_cover",
            vec![
                ("book_id", BOOK),
                ("rank_type", "4"),
                ("new_reader_cover", "true"),
            ],
        ),
        (
            "pos=1",
            vec![
                ("book_id", BOOK),
                ("rank_type", "4"),
                ("fan_rank_pos", "1"),
            ],
        ),
        (
            "dir=1",
            vec![
                ("book_id", BOOK),
                ("rank_type", "4"),
                ("load_direction", "1"),
            ],
        ),
        (
            "source=1",
            vec![("book_id", BOOK), ("rank_type", "4"), ("source_type", "1")],
        ),
        (
            "with user_id",
            vec![("book_id", BOOK), ("rank_type", "4"), ("user_id", "0")],
        ),
        (
            "optional types",
            vec![
                ("book_id", BOOK),
                ("rank_type", "4"),
                ("optional_fan_rank_types", "4,5,6"),
            ],
        ),
    ];

    for (label, p) in combos {
        match h(&srv.ctx, &pairs(&p)).await {
            Ok(v) => println!(
                "{label:18} => code={} msg={}",
                v["code"],
                v["message"].as_str().unwrap_or("")
            ),
            Err(e) => println!("{label:18} => ERR {e}"),
        }
    }
}

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn sweep_fan_rank_tabs_vs_list() {
    let dir = TempDir::new("sweep-tabs-list");
    let srv = build_server(&dir, None, &[], &[], &pool_json(1)).await;
    for name in ["fan_rank_tabs", "fan_rank_list"] {
        let h = srv.handler(name).expect("route");
        let p = pairs(&[("book_id", BOOK), ("rank_type", "4")]);
        match h(&srv.ctx, &p).await {
            Ok(v) => println!("{name} => code={} keys={}", v["code"], v["data"].is_null()),
            Err(e) => println!("{name} => ERR {e}"),
        }
    }
}
