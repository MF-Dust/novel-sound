use std::collections::HashMap;
use std::io::Cursor;
use std::sync::LazyLock;

use image::codecs::jpeg::JpegEncoder;
use image::imageops::FilterType;
use image::{DynamicImage, GenericImageView, ImageFormat};
use regex::Regex;
use roxmltree::Node;

use crate::epub::{decode_xml_bytes, resolve_archive_href, EpubArchive, ManifestItem};

pub const MAX_COVER_RESOURCE_BYTES: usize = 8 * 1024 * 1024;
pub const MAX_COVER_DOCUMENT_BYTES: usize = 1024 * 1024;
pub const MAX_COVER_IMAGE_EDGE: u32 = 1600;
pub const MAX_COVER_ALPHA_SCAN_PIXELS: usize = 512 * 1000;
pub const COVER_JPEG_QUALITY: u8 = 90;

static RE_COVER_HINT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)(?:^|[/_.~\-])(cover|frontcover|titlepage|title-page)(?:$|[/_.~\-])")
        .expect("valid cover hint regex")
});

static RE_COVER_REFERENCE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?i)(?:src|href)\s*=\s*["']([^"']+)["']"#).expect("valid cover ref regex")
});

static RE_COVER_CSS_URL: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?i)url\(\s*["']?([^"')]+)["']?\s*\)"#).expect("valid cover css url regex")
});

static RE_SVG: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)<svg[\s>]").expect("valid svg regex"));

#[derive(Debug, Clone)]
pub(crate) struct ParsedBookCover {
    pub bytes: Vec<u8>,
    pub extension: String,
}

/// Best-effort cover extraction matching Dart `_extractEpubCover` discovery order.
pub(crate) fn extract_epub_cover(
    opf_elements: &[Node<'_, '_>],
    manifest_order: &[String],
    manifest: &HashMap<String, ManifestItem>,
    base_directory: &str,
    archive: &mut EpubArchive<'_>,
) -> Option<ParsedBookCover> {
    let href = find_cover_href(
        opf_elements,
        manifest_order,
        manifest,
        base_directory,
        archive,
    )?;
    load_cover_artwork(&href, base_directory, archive)
}

fn find_cover_href(
    opf_elements: &[Node<'_, '_>],
    manifest_order: &[String],
    manifest: &HashMap<String, ManifestItem>,
    base_directory: &str,
    archive: &EpubArchive<'_>,
) -> Option<String> {
    let candidate = |raw_value: Option<&str>| -> Option<String> {
        let value = raw_value?.trim();
        if value.is_empty() {
            return None;
        }
        let lookup_id = value.strip_prefix('#').unwrap_or(value);
        if let Some(by_id) = manifest.get(lookup_id) {
            let path = resolve_archive_href(base_directory, &by_id.href);
            if !path.is_empty() && archive.contains(&path) {
                return Some(path);
            }
        }
        if value.starts_with('#') {
            return None;
        }
        [
            resolve_archive_href("", value),
            resolve_archive_href(base_directory, value),
        ]
        .into_iter()
        .find(|path| !path.is_empty() && archive.contains(path))
    };

    let hinted = |id: &str, href: &str| -> bool {
        RE_COVER_HINT.is_match(id) || RE_COVER_HINT.is_match(href)
    };

    // 1. EPUB 3 `properties="cover-image"` on manifest item.
    for id in manifest_order {
        let Some(item) = manifest.get(id) else {
            continue;
        };
        if !item.properties.iter().any(|p| p == "cover-image") {
            continue;
        }
        if let Some(found) = candidate(Some(&item.href)) {
            return Some(found);
        }
    }

    // 2. Metadata `<meta property="cover-image" ...>` optionally refining an id.
    for meta in opf_elements
        .iter()
        .filter(|e| e.tag_name().name() == "meta")
    {
        let property = meta
            .attribute("property")
            .map(|s| s.trim().to_ascii_lowercase())
            .unwrap_or_default();
        if property != "cover-image" {
            continue;
        }
        let text = element_inner_text(*meta);
        let text_trimmed = text.trim();
        let fallback = if text_trimmed.is_empty() {
            meta.attribute("content")
        } else {
            Some(text_trimmed)
        };
        if let Some(found) = candidate(meta.attribute("refines")).or_else(|| candidate(fallback)) {
            return Some(found);
        }
    }

    // 3. EPUB 2 `<meta name="cover" content="...">` (only first entry is trusted).
    for meta in opf_elements
        .iter()
        .filter(|e| e.tag_name().name() == "meta")
    {
        let name = meta
            .attribute("name")
            .map(|s| s.trim().to_ascii_lowercase())
            .unwrap_or_default();
        if name != "cover" {
            continue;
        }
        if let Some(found) = candidate(meta.attribute("content")) {
            return Some(found);
        }
        break;
    }

    // 4. EPUB 2 `<reference type="cover" href="...">` (only first entry is trusted).
    for reference in opf_elements
        .iter()
        .filter(|e| e.tag_name().name() == "reference")
    {
        let ref_type = reference
            .attribute("type")
            .map(|s| s.trim().to_ascii_lowercase())
            .unwrap_or_default();
        if ref_type != "cover" {
            continue;
        }
        if let Some(found) = candidate(reference.attribute("href")) {
            return Some(found);
        }
        break;
    }

    // 5. Image manifest items whose id or href carries a cover hint.
    for id in manifest_order {
        let Some(item) = manifest.get(id) else {
            continue;
        };
        if !is_image_media_type(&item.media_type) || !hinted(id, &item.href) {
            continue;
        }
        if let Some(found) = candidate(Some(&item.href)) {
            return Some(found);
        }
    }

    // 6. Cover document items (XHTML / HTML / SVG) whose id or href carries a cover hint.
    for id in manifest_order {
        let Some(item) = manifest.get(id) else {
            continue;
        };
        if !is_cover_document_media_type(&item.media_type) || !hinted(id, &item.href) {
            continue;
        }
        if let Some(found) = candidate(Some(&item.href)) {
            return Some(found);
        }
    }

    None
}

fn load_cover_artwork(
    href: &str,
    base_directory: &str,
    archive: &mut EpubArchive<'_>,
) -> Option<ParsedBookCover> {
    let bytes = archive.read_capped_bytes(href, MAX_COVER_RESOURCE_BYTES)?;
    if bytes.is_empty() {
        return None;
    }
    if let Some(raster) = encode_raster_cover(&bytes) {
        return Some(raster);
    }

    let directory = match href.rfind('/') {
        Some(pos) => &href[..pos],
        None => base_directory,
    };
    for reference in cover_references(&bytes) {
        let path = resolve_archive_href(directory, &reference);
        if path.is_empty() || path == href {
            continue;
        }
        let Some(nested) = archive.read_capped_bytes(&path, MAX_COVER_RESOURCE_BYTES) else {
            continue;
        };
        if nested.is_empty() {
            continue;
        }
        if let Some(image) = encode_raster_cover(&nested) {
            return Some(image);
        }
    }

    if looks_like_svg(&bytes) {
        return Some(ParsedBookCover {
            bytes,
            extension: "svg".to_string(),
        });
    }
    None
}

fn encode_raster_cover(bytes: &[u8]) -> Option<ParsedBookCover> {
    raster_format(bytes)?;
    let decoded = image::load_from_memory(bytes).ok()?;
    let (w, h) = (decoded.width(), decoded.height());
    let scaled = if w > MAX_COVER_IMAGE_EDGE || h > MAX_COVER_IMAGE_EDGE {
        decoded.resize(
            MAX_COVER_IMAGE_EDGE,
            MAX_COVER_IMAGE_EDGE,
            FilterType::Triangle,
        )
    } else {
        decoded
    };

    if has_transparent_pixel(&scaled) {
        let mut out = Cursor::new(Vec::new());
        scaled.write_to(&mut out, ImageFormat::Png).ok()?;
        return Some(ParsedBookCover {
            bytes: out.into_inner(),
            extension: "png".to_string(),
        });
    }

    let rgb = scaled.to_rgb8();
    let mut out = Vec::new();
    let encoder = JpegEncoder::new_with_quality(&mut out, COVER_JPEG_QUALITY);
    rgb.write_with_encoder(encoder).ok()?;
    Some(ParsedBookCover {
        bytes: out,
        extension: "jpg".to_string(),
    })
}

fn has_transparent_pixel(image: &DynamicImage) -> bool {
    if !image.color().has_alpha() {
        return false;
    }
    let width = image.width() as usize;
    let height = image.height() as usize;
    let total = width.saturating_mul(height);
    if total == 0 {
        return false;
    }
    let step = if total <= MAX_COVER_ALPHA_SCAN_PIXELS {
        1
    } else {
        total.div_ceil(MAX_COVER_ALPHA_SCAN_PIXELS)
    };

    if let Some(rgba) = image.as_rgba8() {
        let raw = rgba.as_raw();
        for index in (0..total).step_by(step) {
            if raw[index * 4 + 3] < 255 {
                return true;
            }
        }
        return false;
    }

    for index in (0..total).step_by(step) {
        let x = (index % width) as u32;
        let y = (index / width) as u32;
        if image.get_pixel(x, y).0[3] < 255 {
            return true;
        }
    }
    false
}

fn raster_format(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(&[0x89, 0x50, 0x4E, 0x47]) {
        return Some("png");
    }
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Some("jpg");
    }
    if bytes.starts_with(&[0x47, 0x49, 0x46, 0x38]) {
        return Some("gif");
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return Some("webp");
    }
    None
}

fn cover_references(bytes: &[u8]) -> Vec<String> {
    if bytes.len() > MAX_COVER_DOCUMENT_BYTES {
        return Vec::new();
    }
    let source = decode_xml_bytes(bytes);
    let mut refs = Vec::new();
    for pattern in [&*RE_COVER_REFERENCE, &*RE_COVER_CSS_URL] {
        for caps in pattern.captures_iter(&source) {
            if let Some(m) = caps.get(1) {
                let value = m.as_str();
                if !value.is_empty() {
                    refs.push(value.to_string());
                }
            }
        }
    }
    refs
}

fn looks_like_svg(bytes: &[u8]) -> bool {
    if bytes.len() > MAX_COVER_DOCUMENT_BYTES {
        return false;
    }
    let head_len = bytes.len().min(2048);
    let head = decode_xml_bytes(&bytes[..head_len]);
    RE_SVG.is_match(&head)
}

fn is_image_media_type(media_type: &str) -> bool {
    media_type.trim().to_ascii_lowercase().starts_with("image/")
}

fn is_cover_document_media_type(media_type: &str) -> bool {
    let value = media_type
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    matches!(
        value.as_str(),
        "application/xhtml+xml" | "text/html" | "image/svg+xml"
    )
}

pub(crate) fn element_inner_text(node: Node<'_, '_>) -> String {
    node.descendants()
        .filter(|n| n.is_text())
        .filter_map(|n| n.text())
        .collect()
}
