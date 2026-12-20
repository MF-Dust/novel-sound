//! REST path matching. Port of `router.go` `matchRESTPath`.
//!
//! Every request must address an endpoint through its `/api/v1/...` path; the
//! legacy `?api=<name>` query form is not honored.

use super::{Params, INTERNAL_DEVICE_PIN_KEY};

pub struct RouteMatch {
    pub api: &'static str,
    pub params: Params,
}

fn set_query_alias(q: &mut Params, target: &str, alias: &str) {
    if !q.get_str(target).is_empty() {
        return;
    }
    let v = q.get_str(alias);
    if !v.is_empty() {
        q.set(target, v);
    }
}

pub fn match_rest_path(path: &str, query: &Params) -> Option<RouteMatch> {
    let path = path.strip_suffix('/').unwrap_or(path);
    let rest = path.strip_prefix("/api/v1/")?;
    let parts: Vec<&str> = rest.split('/').collect();
    if parts.is_empty() || parts[0].is_empty() {
        return None;
    }
    let tail = &parts[1..];
    match parts[0] {
        "chapters" => match_chapters(tail, query),
        "books" => match_books(tail, query),
        "novels" => match_novels(tail, query),
        "search" => match_search(tail, query),
        "category" => Some(RouteMatch {
            api: "category_front",
            params: query.clone(),
        }),
        "audio" => match_audio(tail, query),
        "authors" => match_authors(tail, query),
        "recommend" => match_recommend(tail, query),
        "rank" => match_rank(tail, query),
        "items" => match_items(tail, query),
        "comments" => match_comments(tail, query),
        "booklists" => Some(RouteMatch {
            api: "booklist",
            params: query.clone(),
        }),
        // 话题标签的论坛入口：书页走 `/books/:id/topic-tags`，论坛页没有书 ID，
        // 所以另开一条把 `forum_id` 放在 query 里的路由。
        "topic-tags" => Some(RouteMatch {
            api: "topic_tags",
            params: query.clone(),
        }),
        "fonts" => match_fonts(tail, query),
        "forum-id" => Some(RouteMatch {
            api: "forum_id",
            params: query.clone(),
        }),
        _ => None,
    }
}

fn match_chapters(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() {
        return None;
    }
    let mut p = q.clone();
    match parts[0] {
        "batch" => {
            p.set("api_type", "batch");
            return Some(RouteMatch {
                api: "content",
                params: p,
            });
        }
        "full" => {
            return Some(RouteMatch {
                api: "full",
                params: p,
            })
        }
        "infos" => return None,
        _ => {}
    }

    let id = parts[0];
    if parts.len() == 1 {
        p.set("item_ids", id);
        return Some(RouteMatch {
            api: "content",
            params: p,
        });
    }
    match parts[1] {
        "novel" => {
            p.set("item_ids", id);
            p.set("api_type", "novel");
            Some(RouteMatch {
                api: "content",
                params: p,
            })
        }
        "toutiao" => {
            p.set("item_ids", id);
            Some(RouteMatch {
                api: "toutiao",
                params: p,
            })
        }
        "timeline" => {
            p.set("item_id", id);
            Some(RouteMatch {
                api: "audio_timeline",
                params: p,
            })
        }
        // 听书与正文的同步映射（官方 AudioTimePointResponse）：
        // 按音频毫秒直出「第几段第几个字符」，是听书高亮的唯一数据源。
        //
        // 少了这一条，Dart 侧的 /chapters/{id}/timepoints 会 404 —— 高亮整片
        // 不亮，而且没有任何报错，看起来就像「这本书没有时间轴」。
        "timepoints" => {
            p.set("item_id", id);
            Some(RouteMatch {
                api: "audio_timepoint",
                params: p,
            })
        }
        "reviews" => {
            p.set("item_id", id);
            Some(RouteMatch {
                api: "idea_list",
                params: p,
            })
        }
        "paragraphs" => {
            if parts.len() >= 4 {
                p.set("item_id", id);
                p.set("para_index", parts[2]);
                match parts[3] {
                    "reviews" | "short-reviews" => Some(RouteMatch {
                        api: "idea_list",
                        params: p,
                    }),
                    _ => None,
                }
            } else {
                None
            }
        }
        _ => None,
    }
}

fn match_books(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() {
        return None;
    }
    let id = parts[0];
    if id == "batch" {
        return None;
    }
    let mut p = q.clone();
    p.set("book_id", id);

    if parts.len() == 1 {
        return Some(RouteMatch {
            api: "book_detail_legacy",
            params: p,
        });
    }
    match parts[1] {
        "directory" => {
            if parts.len() >= 3 {
                match parts[2] {
                    "novel" => {
                        p.set("api_type", "novel");
                        return Some(RouteMatch {
                            api: "directory",
                            params: p,
                        });
                    }
                    "fanqie" => {
                        return Some(RouteMatch {
                            api: "book",
                            params: p,
                        })
                    }
                    _ => {}
                }
            }
            Some(RouteMatch {
                api: "directory",
                params: p,
            })
        }
        "detail" | "tones" => Some(RouteMatch {
            api: match parts[1] {
                "detail" => "book_detail_legacy",
                _ => "tones",
            },
            params: p,
        }),
        "comments" => Some(RouteMatch {
            api: "book_comments_legacy",
            params: p,
        }),
        "share" => Some(RouteMatch {
            api: "book_share",
            params: p,
        }),
        "reviews" => Some(RouteMatch {
            api: "book_reviews",
            params: p,
        }),
        "chapters" => {
            if parts.len() >= 3 && parts[2] == "summary" {
                Some(RouteMatch {
                    api: "chapter_summary",
                    params: p,
                })
            } else {
                None
            }
        }
        "related" => Some(RouteMatch {
            api: "related",
            params: p,
        }),
        "strategy" => Some(RouteMatch {
            api: "reader_strategy",
            params: p,
        }),
        "topic-tags" => Some(RouteMatch {
            api: "topic_tags",
            params: p,
        }),
        // 粉丝榜／人气榜：`/api/v1/books/:id/fan-rank`（列表）与
        // `/api/v1/books/:id/fan-rank/tabs`（页签）。榜单是「这本书的粉丝」，
        // 所以 `book_id` 从路径取。
        "fan-rank" => match_fan_rank(parts, p),
        _ => None,
    }
}

fn match_fan_rank(parts: &[&str], p: Params) -> Option<RouteMatch> {
    if parts.len() == 2 {
        return Some(RouteMatch {
            api: "fan_rank_list",
            params: p,
        });
    }
    if parts.len() == 3 && parts[2] == "tabs" {
        return Some(RouteMatch {
            api: "fan_rank_tabs",
            params: p,
        });
    }
    None
}

fn match_novels(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() {
        return None;
    }
    let mut p = q.clone();
    p.set("post_id", parts[0]);
    Some(RouteMatch {
        api: "novel_detail",
        params: p,
    })
}

fn match_search(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    let mut p = q.clone();
    if parts.is_empty() {
        return Some(RouteMatch {
            api: "search",
            params: p,
        });
    }
    match parts[0] {
        "fanqie" => {
            p.set("search_type", "fanqie");
            set_query_alias(&mut p, "query", "q");
            Some(RouteMatch {
                api: "search",
                params: p,
            })
        }
        "suggest" => {
            set_query_alias(&mut p, "keyword", "q");
            Some(RouteMatch {
                api: "search_predict",
                params: p,
            })
        }
        "hot" => Some(RouteMatch {
            api: "hot_search",
            params: p,
        }),
        "cue" => Some(RouteMatch {
            api: "search_cue",
            params: p,
        }),
        _ => None,
    }
}

fn match_audio(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() {
        return None;
    }
    let mut p = q.clone();
    if parts[0] == "play" {
        return Some(RouteMatch {
            api: "audio_play",
            params: p,
        });
    }
    if parts[0] == "wkcontent" && parts.len() >= 2 {
        p.set("item_ids", parts[1]);
        return Some(RouteMatch {
            api: "wkcontent",
            params: p,
        });
    }
    if parts[0] == "books" && parts.len() >= 2 {
        p.set("book_id", parts[1]);
        if parts.len() == 2 {
            return Some(RouteMatch {
                api: "audio_book_detail",
                params: p,
            });
        }
        if parts.len() >= 4 && parts[2] == "chapters" {
            p.set("chapter_id", parts[3]);
            return Some(RouteMatch {
                api: "audio_chapter_info",
                params: p,
            });
        }
    }
    None
}

fn match_authors(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() {
        return None;
    }
    let mut p = q.clone();
    p.set("author_id", parts[0]);
    if parts.len() == 1 {
        return Some(RouteMatch {
            api: "author_info",
            params: p,
        });
    }
    if parts[1] == "bookshelf" {
        return Some(RouteMatch {
            api: "author_bookshelf",
            params: p,
        });
    }
    None
}

/// 官方字体包与字号数据。
///
/// - `/api/v1/fonts`：可下载字体包列表（`reader/font/get_font_types`）。
/// - `/api/v1/fonts/:font_size`：官方按字号回的 `FontData`（`reader/font/get`）。
fn match_fonts(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    let mut p = q.clone();
    if parts.is_empty() {
        return Some(RouteMatch {
            api: "font_types",
            params: p,
        });
    }
    if parts.len() != 1 || !parts[0].bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    p.set("font_size", parts[0]);
    Some(RouteMatch {
        api: "font_data",
        params: p,
    })
}

fn match_recommend(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() || parts[0] == "homepage" {
        return Some(RouteMatch {
            api: "homepage_recommend",
            params: q.clone(),
        });
    }
    if parts[0] == "ugc-stories" {
        return Some(RouteMatch {
            api: "ugc_stories",
            params: q.clone(),
        });
    }
    if parts[0] == "read-progress" {
        return Some(RouteMatch {
            api: "read_progress_recommend",
            params: q.clone(),
        });
    }
    None
}

fn match_rank(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() {
        return None;
    }
    let mut p = q.clone();
    p.set("rank_id", parts[0]);
    Some(RouteMatch {
        api: "rank_data",
        params: p,
    })
}

fn match_items(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() {
        return None;
    }
    let mut p = q.clone();
    p.set("item_ids", parts[0]);
    Some(RouteMatch {
        api: "item_info",
        params: p,
    })
}

fn match_comments(parts: &[&str], q: &Params) -> Option<RouteMatch> {
    if parts.is_empty() {
        return None;
    }
    if parts[0] == "config" {
        if parts.len() == 1 {
            return Some(RouteMatch {
                api: "comment_user_config",
                params: q.clone(),
            });
        }
        if parts.len() == 2 && parts[1] == "set" {
            return Some(RouteMatch {
                api: "comment_user_config_set",
                params: q.clone(),
            });
        }
        return None;
    }
    if parts.len() < 2 {
        return None;
    }
    let mut p = q.clone();
    p.set("comment_id", parts[0]);
    if parts[1] == "replies" {
        return Some(RouteMatch {
            api: "comment_replies",
            params: p,
        });
    }
    None
}

/// Router-level device pinning helper (see `device_session.go`).
pub async fn pin_from_session(
    q: &mut Params,
    pool: &fqapi_upstream::device::DevicePool,
) -> Option<String> {
    let session_id = q.get_str("session_id");
    let pin = super::session::device_key_from_session(&session_id, pool).await?;
    q.set(INTERNAL_DEVICE_PIN_KEY, pin.clone());
    Some(pin)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_reading_link_routes() {
        let q = Params::new();
        let strategy = match_rest_path("/api/v1/books/12345/strategy", &q).expect("strategy route");
        assert_eq!(strategy.api, "reader_strategy");
        assert_eq!(strategy.params.get_str("book_id"), "12345");

        let rq = Params::parse("landing_tab_type=16");
        let rec =
            match_rest_path("/api/v1/recommend/read-progress", &rq).expect("read-progress route");
        assert_eq!(rec.api, "read_progress_recommend");
        assert_eq!(rec.params.get_str("landing_tab_type"), "16");

        let cq = Params::parse("book_id=12345&comment_source=1501");
        let cfg = match_rest_path("/api/v1/comments/config", &cq).expect("comments config route");
        assert_eq!(cfg.api, "comment_user_config");
        assert_eq!(cfg.params.get_str("book_id"), "12345");
        assert_eq!(cfg.params.get_str("comment_source"), "1501");

        let sq = Params::parse(r#"config={"1":1}"#);
        let cfg_set =
            match_rest_path("/api/v1/comments/config/set", &sq).expect("comments config set route");
        assert_eq!(cfg_set.api, "comment_user_config_set");
        assert_eq!(cfg_set.params.get_str("config"), r#"{"1":1}"#);
    }
}
