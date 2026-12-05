//! The fanqiesdk speech-text route shared by `wkcontent` and
//! `audio_text::timeline`.
//!
//! Both endpoints ask the same upstream for the spoken text of one chapter and
//! send the same captured fixed query bag. They differ in three ways that are
//! part of each route's upstream contract, so the builder keeps all three:
//!
//! * `update_version_code`: the two ports were captured from different builds
//!   (`15800` vs `158004`);
//! * the header set: `wkcontent` sends the `com.cat.readall` app headers, the
//!   timeline endpoint the dragon read headers;
//! * the query form: `wkcontent` concatenates the captured suffix verbatim,
//!   while the timeline endpoint signs the bag sorted and escaped like every
//!   other reading endpoint.

use crate::endpoints::util::{go_query_escape, set_param};

pub(crate) const AUDIO_SPEECH_TEXT_HOST: &str = "https://api-sinfonlinea.fanqiesdk.com";
pub(crate) const AUDIO_SPEECH_TEXT_PATH: &str = "/api/novel/audio/speech/text/v1/";

/// `update_version_code` sent by the `wkcontent` port.
pub(crate) const WKCONTENT_UPDATE_VERSION_CODE: &str = "15800";
/// `update_version_code` sent by the `audio_text` timeline port.
pub(crate) const TIMELINE_UPDATE_VERSION_CODE: &str = "158004";

/// The fixed parameters after `item_id` / `genre` / `tone_id`, in the captured
/// order. `update_version_code` is a placeholder here: its value is the one
/// thing the two ports disagree on, so it comes from the request.
const FIXED_QUERY: &[(&str, &str)] = &[
    ("device_platform", "android"),
    ("os", "android"),
    ("ssmix", "a"),
    ("aid", "6589"),
    ("app_name", "gold_browser"),
    ("version_code", "150800"),
    ("version_name", "15.8.0"),
    ("manifest_version_code", "15800"),
    ("update_version_code", ""),
    ("ab_group", "94569,102754"),
    ("ab_feature", "94563,102749"),
    ("resolution", "1080*1920"),
    ("dpi", "480"),
    ("device_type", "FRD-AL10"),
    ("device_brand", "honor"),
    ("language", "zh"),
    ("os_api", "28"),
    ("os_version", "9"),
    ("ac", "wifi"),
    ("current_launch_mode", "enter_launch"),
    ("pass_through", "update64"),
    ("recommend_switch", "true"),
    ("current_launch_mode_hot", "enter_launch"),
    ("is_db", "0"),
    ("today_first_launch_mode", "enter_launch"),
    ("dq_param", "1"),
    ("isTTWebViewHeifSupport", "0"),
    ("plugin", "0"),
    ("openlive_plugin_status", "0"),
    ("client_vid", "13599182,15697199,13812938"),
    ("rom_version", "28"),
    ("iid", "{install_id}"),
    ("device_id", "{device_id}"),
];

/// One speech-text request: the chapter plus the build-specific
/// `update_version_code`.
pub(crate) struct SpeechTextRequest<'a> {
    pub item_id: &'a str,
    pub genre: &'a str,
    pub tone_id: &'a str,
    pub update_version_code: &'a str,
}

impl SpeechTextRequest<'_> {
    /// [FIXED_QUERY] with the request's `update_version_code` filled in.
    fn fixed(&self) -> impl Iterator<Item = (&'static str, &str)> + '_ {
        FIXED_QUERY.iter().map(move |(key, value)| {
            let value = if *key == "update_version_code" {
                self.update_version_code
            } else {
                *value
            };
            (*key, value)
        })
    }

    /// The ordered query bag, for endpoints that go through
    /// `build_upstream_url` (sorted and escaped).
    pub(crate) fn params(&self) -> Vec<(String, String)> {
        let mut params: Vec<(String, String)> = Vec::new();
        set_param(&mut params, "item_id", self.item_id);
        set_param(&mut params, "genre", self.genre);
        set_param(&mut params, "tone_id", self.tone_id);
        for (key, value) in self.fixed() {
            set_param(&mut params, key, value);
        }
        params
    }

    /// The unencoded URL the `wkcontent` port sends: the three dynamic values
    /// are escaped, the captured suffix is appended verbatim.
    pub(crate) fn raw_url(&self) -> String {
        let mut url = format!(
            "{AUDIO_SPEECH_TEXT_HOST}{AUDIO_SPEECH_TEXT_PATH}?item_id={}&genre={}&tone_id={}",
            go_query_escape(self.item_id),
            go_query_escape(self.genre),
            go_query_escape(self.tone_id),
        );
        for (key, value) in self.fixed() {
            url.push('&');
            url.push_str(key);
            url.push('=');
            url.push_str(value);
        }
        url
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request() -> SpeechTextRequest<'static> {
        SpeechTextRequest {
            item_id: "7276663560427471412",
            genre: "4",
            tone_id: "99",
            update_version_code: WKCONTENT_UPDATE_VERSION_CODE,
        }
    }

    #[test]
    fn raw_url_keeps_the_captured_suffix_verbatim() {
        let url = request().raw_url();
        assert!(url.starts_with(
            "https://api-sinfonlinea.fanqiesdk.com/api/novel/audio/speech/text/v1/\
             ?item_id=7276663560427471412&genre=4&tone_id=99&device_platform=android&os=android&ssmix=a&aid=6589&app_name=gold_browser&"
        ));
        // Unescaped separators `,` and `*` are what the wkcontent port sends.
        assert!(url.contains("&ab_group=94569,102754&"));
        assert!(url.contains("&resolution=1080*1920&"));
        assert!(url.ends_with("&iid={install_id}&device_id={device_id}"));
        assert!(url.contains("&update_version_code=15800&"));
    }

    #[test]
    fn params_carry_the_same_bag_with_order_kept() {
        let params = request().params();
        let keys: Vec<&str> = params.iter().map(|(k, _)| k.as_str()).collect();
        assert_eq!(keys[..3], ["item_id", "genre", "tone_id"]);
        // 33 captured fixed parameters plus the three dynamic ones.
        assert_eq!(keys.len(), 36, "every captured parameter must survive");
        assert_eq!(keys[3], "device_platform");
        assert_eq!(keys[keys.len() - 1], "device_id");
        assert_eq!(
            params
                .iter()
                .find(|(k, _)| k == "update_version_code")
                .map(|(_, v)| v.as_str()),
            Some(WKCONTENT_UPDATE_VERSION_CODE)
        );
    }

    #[test]
    fn timeline_build_sends_its_own_update_version_code() {
        let params = SpeechTextRequest {
            update_version_code: TIMELINE_UPDATE_VERSION_CODE,
            ..request()
        }
        .params();
        assert_eq!(
            params
                .iter()
                .find(|(k, _)| k == "update_version_code")
                .map(|(_, v)| v.as_str()),
            Some("158004")
        );
    }
}
