//! Runtime configuration (mirrors config.json).

use serde::{Deserialize, Deserializer};

/// Accept `"65132"` and a bare `65132` alike.
///
/// A version number is the most natural thing to type as a JSON number, and a
/// type error here is fatal: `Config::load` returns `Err`, `init_core` fails and
/// the whole backend never starts — for a value that is completely unambiguous.
///
/// A JSON number is rendered through its numeric value, not through Rust's
/// `Display`: the latter prints `71332.0` for `71332.0`, and a version code
/// that reached the upstream with a decimal point would be a version code
/// nobody asked for. JSON says `71332.0`, `1e3` and `71332` are the same
/// number, so an integral value is rendered as an integer and only a real
/// fraction keeps its decimal form.
fn stringish<'de, D>(deserializer: D) -> Result<String, D::Error>
where
    D: Deserializer<'de>,
{
    let value = serde_json::Value::deserialize(deserializer)?;
    Ok(match value {
        serde_json::Value::String(text) => text,
        serde_json::Value::Number(number) => {
            if let Some(integer) = number.as_i64() {
                integer.to_string()
            } else if let Some(integer) = number.as_u64() {
                integer.to_string()
            } else if let Some(float) = number.as_f64() {
                // The exact-integer range of an i64; beyond it the float is not
                // a version code anyway, so it keeps its own spelling.
                if float.is_finite() && float.fract() == 0.0 && float.abs() <= i64::MAX as f64 {
                    format!("{}", float as i64)
                } else {
                    serde_json::to_string(&number).unwrap_or_else(|_| number.to_string())
                }
            } else {
                number.to_string()
            }
        }
        serde_json::Value::Bool(flag) => flag.to_string(),
        serde_json::Value::Null => String::new(),
        other => {
            return Err(<D::Error as serde::de::Error>::custom(format!(
                "expected a string, got {other}"
            )))
        }
    })
}

#[derive(Debug, Clone, Deserialize, Default)]
pub struct AntiCrawler {
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub redirect_url: String,
}

/// Upstream identity: the parameters Fanqie changes now and then (app version,
/// user-agent) without changing any protocol.
///
/// These used to be hard-coded in `device/register.rs`, which meant every upstream
/// bump needed a release. They are **parameters**, not logic: when upstream
/// changes the signing algorithm or the registration flow this struct does not
/// help and a release is still required. Empty fields fall back to the values
/// that were hard-coded before, so an absent `upstream` section changes nothing.
///
/// Scope: **only the device-registration requests** read this. The book,
/// directory, search and video endpoints carry their own hard-coded
/// `version_code=65132&version_name=6.5.1.32...` query suffixes
/// (`endpoints/*.rs`), and generic upstream calls use
/// `upstream::client::DEFAULT_USER_AGENT`. Changing those still means code.
#[derive(Debug, Clone, Default)]
pub struct UpstreamIdentity {
    pub version_name: String,
    pub version_code: String,
    pub manifest_version_code: String,
    pub update_version_code: String,
    /// Optional override for the whole UA. `{manifest_version_code}` (or its
    /// alias `{version_code}`), `{os_version}` and `{device_type}` are
    /// substituted; empty keeps the built-in template.
    pub user_agent: String,
}

/// The upstream section must be a JSON **object**.
///
/// A derived `Deserialize` would accept a JSON array here: serde fills a
/// struct's fields positionally from a sequence, so `"upstream": [1, 2]`
/// silently became `version_name = "1"`, `version_code = "2"`. That identity
/// then went out to the upstream `device_register` endpoint looking like a
/// real - but wrong - app version, with nothing logged. `null` failed for the
/// opposite reason: `#[serde(default)]` only covers a *missing* field, not an
/// explicit `null`, so the whole backend refused to start over a section the
/// documentation calls "leave it out and you get the defaults".
///
/// So the section shape is checked here, explicitly: only an object (or an
/// explicit `null`, read as "not configured") is accepted, and every other
/// shape is a configuration error that stops `Config::load`.
impl<'de> Deserialize<'de> for UpstreamIdentity {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Fields {
            #[serde(default, deserialize_with = "stringish")]
            version_name: String,
            #[serde(default, deserialize_with = "stringish")]
            version_code: String,
            #[serde(default, deserialize_with = "stringish")]
            manifest_version_code: String,
            #[serde(default, deserialize_with = "stringish")]
            update_version_code: String,
            #[serde(default, deserialize_with = "stringish")]
            user_agent: String,
        }

        match serde_json::Value::deserialize(deserializer)? {
            serde_json::Value::Object(map) => {
                let fields: Fields = serde_json::from_value(serde_json::Value::Object(map))
                    .map_err(<D::Error as serde::de::Error>::custom)?;
                let identity = Self {
                    version_name: fields.version_name,
                    version_code: fields.version_code,
                    manifest_version_code: fields.manifest_version_code,
                    update_version_code: fields.update_version_code,
                    user_agent: fields.user_agent,
                };
                // Half a version is a configuration error, like the other
                // malformed shapes: the device would report two releases at
                // once. It is rejected here rather than warned about because
                // the warning would only be visible on Android - the desktop
                // build installs no logger, so the log macros are no-ops
                // there - and a silent identity is exactly what this section
                // must not produce.
                if let Some(note) = identity.partial_version_note() {
                    return Err(<D::Error as serde::de::Error>::custom(note));
                }
                Ok(identity)
            }
            // An explicit null means "not configured", the same as omitting the
            // section. `#[serde(default)]` cannot express this on its own.
            serde_json::Value::Null => Ok(Self::default()),
            other => Err(<D::Error as serde::de::Error>::custom(format!(
                "the upstream section must be a JSON object, got {other}"
            ))),
        }
    }
}

impl UpstreamIdentity {
    const DEFAULT_VERSION_NAME: &str = "6.5.1.32";
    const DEFAULT_VERSION_CODE: &str = "65132";

    /// Fill empty fields with the pre-externalisation defaults, and keep the
    /// version fields consistent with each other.
    ///
    /// The three `*_version_code` fields are three views of one upstream
    /// release, so filling each one independently produced self-contradicting
    /// identities: setting only `version_code` left the registration header
    /// carrying the new code next to the old manifest and update codes, and
    /// the user agent ended up describing a version the body did not.
    ///
    /// The rule is therefore: an explicitly configured code always wins, and a
    /// code that was left out follows `version_code` (the field that names the
    /// release) rather than jumping back to the built-in default. Configuring
    /// nothing still yields exactly the pre-externalisation constants.
    pub fn resolved(&self) -> Self {
        let trimmed = |value: &str| value.trim().to_string();
        let configured = |value: &str| !value.trim().is_empty();

        let version_code = if configured(&self.version_code) {
            trimmed(&self.version_code)
        } else {
            Self::DEFAULT_VERSION_CODE.to_string()
        };
        // The codes follow `version_code` unless they were set explicitly, so
        // one release number moves all of them together.
        let code_or_follow = |value: &str| {
            if configured(value) {
                trimmed(value)
            } else {
                version_code.clone()
            }
        };

        Self {
            version_name: if configured(&self.version_name) {
                trimmed(&self.version_name)
            } else {
                Self::DEFAULT_VERSION_NAME.to_string()
            },
            version_code: version_code.clone(),
            manifest_version_code: code_or_follow(&self.manifest_version_code),
            update_version_code: code_or_follow(&self.update_version_code),
            user_agent: trimmed(&self.user_agent),
        }
    }

    /// Warns about a version that was only half configured.
    ///
    /// `version_name` (`7.1.3.32`) and `version_code` (`71332`) are two
    /// spellings of one release, but there is no rule that derives one from
    /// the other: dropping the dots happens to hold for most of the pairs in
    /// this codebase (`6.5.1.32` -> `65132`), but not for all of them
    /// (`15.8.0` -> `150800`). Deriving one would mean guessing, and a
    /// guessed version number is an upstream identity that looks right and is
    /// wrong.
    ///
    /// So nothing is derived. What this reports is the case the user can act
    /// on: they changed one of the two spellings and left the other at the
    /// previous release, which makes the device describe two versions at once.
    pub fn partial_version_note(&self) -> Option<String> {
        let has_name = !self.version_name.trim().is_empty();
        let has_code = !self.version_code.trim().is_empty();
        match (has_name, has_code) {
            (true, false) => Some(
                "the upstream section sets version_name but not version_code; \
                 they are two spellings of the same release and must be set together"
                    .to_string(),
            ),
            (false, true) => Some(
                "the upstream section sets version_code but not version_name; \
                 they are two spellings of the same release and must be set together"
                    .to_string(),
            ),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Deserialize, Default)]
pub struct NetworkProxy {
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub url: String,
}

#[derive(Debug, Clone, Deserialize, Default)]
pub struct Config {
    #[serde(default)]
    pub network_proxy: NetworkProxy,
    #[serde(default)]
    pub zwsm: String,
    #[serde(default)]
    pub anti_crawler: AntiCrawler,
    #[serde(default)]
    pub upstream: UpstreamIdentity,
    /// 从官方客户端读出来的真实设备身份，用于读取账号级数据。
    #[serde(default)]
    pub external_device: Option<ExternalDevice>,
}

impl Config {
    pub fn load(path: &str) -> Result<Self, String> {
        let data = std::fs::read(path).map_err(|e| format!("read config {path}: {e}"))?;
        let cfg: Self =
            serde_json::from_slice(&data).map_err(|e| format!("parse config {path}: {e}"))?;
        if let Some(ext) = &cfg.external_device {
            store_external_device(ext.clone());
        }
        Ok(cfg)
    }
}

/// 官方客户端的真实设备身份。
///
/// 番茄的书架与分组数据按 device 分区：随机生成的池内设备只能看到自己那份
/// 空数据，账号真实的书架（以及「看完的」这类分组）只挂在用户自己设备的
/// device_id 下。三项缺一不可 —— 官方客户端里 `device_id` 与 `install_id`
/// 是两个不同的值。
#[derive(Debug, Clone, Default, serde::Serialize, serde::Deserialize)]
pub struct ExternalDevice {
    pub device_id: String,
    #[serde(default)]
    pub install_id: String,
    #[serde(default)]
    pub openudid: String,
    #[serde(default)]
    pub cdid: String,
}

static EXTERNAL_DEVICE: std::sync::OnceLock<ExternalDevice> = std::sync::OnceLock::new();

fn store_external_device(ext: ExternalDevice) {
    let _ = EXTERNAL_DEVICE.set(ext);
}

/// 当前配置的外部设备身份（未配置时为 None）。
pub fn external_device() -> Option<&'static ExternalDevice> {
    EXTERNAL_DEVICE.get()
}
