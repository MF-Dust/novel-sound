//! HTML cleanup shared by the content / full / toutiao endpoints.

use std::sync::LazyLock;

use regex::Regex;

static CONTENT_STRIP_PATTERNS: LazyLock<Vec<Regex>> = LazyLock::new(|| {
    [
        r#"<p class="pictureDesc" group-id="\d+" idx="\d+">"#,
        r"</body>|</html>|</div>",
        r#"<p class="picture" group-id="\d+">"#,
        r#"<div data-fanqie-type="image" source="user">"#,
        r"(?s)<head>.*</h1>",
        r"(?s)<!DOCTYPE.*<html>",
        r"(?s)<\?xml.*\?>",
        r#"<p idx="\d+">"#,
        r"(?s)<header>.*</header>",
        r"<article>|</article>",
        r"<footer>|</footer>",
        r"(?s)<tt_keyword.*keyword_ad>",
        r"<p>",
    ]
    .iter()
    .map(|p| Regex::new(p).expect("strip pattern"))
    .collect()
});

static AMP_X_RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"&amp;x").unwrap());

static FULL_BR: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)<\s*br\s*/?>").unwrap());
static FULL_OPEN_P: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)<\s*p[^>]*>").unwrap());
static FULL_CLOSE_P: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)<\s*/p\s*>").unwrap());
static FULL_ANY_TAG: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"<[^>]*>").unwrap());
static FULL_MULTI_NL: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\n{2,}").unwrap());

#[derive(Clone, Copy)]
pub struct FullContentProcessor {
    br: &'static Regex,
    open_p: &'static Regex,
    close_p: &'static Regex,
    any_tag: &'static Regex,
    multi_nl: &'static Regex,
}

impl Default for FullContentProcessor {
    fn default() -> Self {
        Self::new()
    }
}

impl FullContentProcessor {
    pub fn new() -> Self {
        FullContentProcessor {
            br: &FULL_BR,
            open_p: &FULL_OPEN_P,
            close_p: &FULL_CLOSE_P,
            any_tag: &FULL_ANY_TAG,
            multi_nl: &FULL_MULTI_NL,
        }
    }

    /// Converts br/p tags to newlines, strips remaining tags, applies the
    /// shared strip patterns, collapses repeated newlines, and trims.
    pub fn process(&self, content: &str) -> String {
        let c = self.br.replace_all(content, "\n");
        let c = self.open_p.replace_all(&c, "\n");
        let c = self.close_p.replace_all(&c, "\n");
        let c = self.any_tag.replace_all(&c, "");
        let mut c = c.into_owned();
        for re in CONTENT_STRIP_PATTERNS.iter() {
            c = re.replace_all(&c, "").into_owned();
        }
        c = AMP_X_RE.replace_all(&c, "&x").into_owned();
        c = self.multi_nl.replace_all(&c, "\n").into_owned();
        c.trim().to_string()
    }
}
