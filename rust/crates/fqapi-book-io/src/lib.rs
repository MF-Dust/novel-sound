pub mod archive_util;
pub mod cover;
pub mod epub;
pub mod export;
pub mod store;
pub mod txt;

pub use archive_util::*;
pub use cover::{
    COVER_JPEG_QUALITY, MAX_COVER_ALPHA_SCAN_PIXELS, MAX_COVER_DOCUMENT_BYTES,
    MAX_COVER_IMAGE_EDGE, MAX_COVER_RESOURCE_BYTES,
};
pub use epub::{MAX_EPUB_ENTRIES, MAX_EXPANDED_EPUB_BYTES};
pub use export::{assemble_txt_export_file, export_chapter_body, export_file_name};
pub use store::{
    delete_imported_book, import_local_book_from_bytes, is_local_book_id, list_imported_books,
    load_imported_book, read_imported_chapter, ImportedBookDto, ImportedChapterDto,
    MAX_BOOK_FILE_BYTES, MAX_IMPORTED_CHAPTERS,
};
#[cfg(test)]
pub use store::import_local_book_from_path;
pub use txt::{decode_txt_bytes, split_title_and_author};

#[cfg(test)]
mod tests {
    use std::fs;
    use std::io::{Cursor, Write};
    use std::path::PathBuf;
    use std::time::{SystemTime, UNIX_EPOCH};

    use encoding_rs::GB18030;
    use image::{ImageBuffer, ImageFormat, Rgb, Rgba};
    use zip::write::SimpleFileOptions;
    use zip::CompressionMethod;
    use zip::ZipWriter;

    use super::*;

    fn temp_dir(name: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("fqapi_book_io_{name}_{nanos}"));
        fs::create_dir_all(&dir).expect("create temp dir");
        dir
    }

    fn build_synthetic_epub(
        cover_entry: Option<(&str, &str, Vec<u8>, bool)>,
        extra_chapters: &[(&str, &str)],
    ) -> Vec<u8> {
        let mut cursor = Cursor::new(Vec::new());
        {
            let mut zip = ZipWriter::new(&mut cursor);
            let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
            let deflated =
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);

            zip.start_file("mimetype", stored).unwrap();
            zip.write_all(b"application/epub+zip").unwrap();

            zip.start_file("META-INF/container.xml", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>"#,
            )
            .unwrap();

            let mut manifest_items = String::new();
            let mut spine_items = String::new();
            let mut meta_cover = String::new();

            if let Some((href, media_type, bytes, use_cover_prop)) = cover_entry {
                let prop_attr = if use_cover_prop {
                    r#" properties="cover-image""#
                } else {
                    ""
                };
                manifest_items.push_str(&format!(
                    r#"    <item id="cover-img" href="{href}" media-type="{media_type}"{prop_attr}/>"#
                ));
                manifest_items.push('\n');
                if !use_cover_prop {
                    meta_cover.push_str(r#"    <meta name="cover" content="cover-img"/>"#);
                    meta_cover.push('\n');
                }
                let entry_path = format!("OEBPS/{href}");
                zip.start_file(&entry_path, deflated).unwrap();
                zip.write_all(&bytes).unwrap();
            }

            for (idx, (href, html)) in extra_chapters.iter().enumerate() {
                let id = format!("chap_{idx}");
                manifest_items.push_str(&format!(
                    r#"    <item id="{id}" href="{href}" media-type="application/xhtml+xml"/>"#
                ));
                manifest_items.push('\n');
                spine_items.push_str(&format!(r#"    <itemref idref="{id}"/>"#));
                spine_items.push('\n');
                let entry_path = format!("OEBPS/{href}");
                zip.start_file(&entry_path, deflated).unwrap();
                zip.write_all(html.as_bytes()).unwrap();
            }

            let opf = format!(
                r#"<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>测试EPUB书名</dc:title>
    <dc:creator>测试作者</dc:creator>
{meta_cover}  </metadata>
  <manifest>
{manifest_items}  </manifest>
  <spine>
{spine_items}  </spine>
</package>"#
            );
            zip.start_file("OEBPS/content.opf", deflated).unwrap();
            zip.write_all(opf.as_bytes()).unwrap();
            zip.finish().unwrap();
        }
        cursor.into_inner()
    }

    fn png_rgba_bytes(transparent: bool) -> Vec<u8> {
        let alpha = if transparent { 128 } else { 255 };
        let img = ImageBuffer::from_fn(4, 4, |x, y| {
            if transparent && x == 1 && y == 1 {
                Rgba([255u8, 0, 0, alpha])
            } else {
                Rgba([20u8, 120, 220, 255])
            }
        });
        let mut out = Cursor::new(Vec::new());
        image::DynamicImage::ImageRgba8(img)
            .write_to(&mut out, ImageFormat::Png)
            .unwrap();
        out.into_inner()
    }

    fn jpeg_rgb_bytes() -> Vec<u8> {
        let img = ImageBuffer::from_fn(4, 4, |_, _| Rgb([10u8, 180, 90]));
        let mut out = Cursor::new(Vec::new());
        image::DynamicImage::ImageRgb8(img)
            .write_to(&mut out, ImageFormat::Jpeg)
            .unwrap();
        out.into_inner()
    }

    #[test]
    fn txt_picker_bytes_decode_utf_boms() {
        let text = "正文😀";
        let marked = format!("\u{feff}{text}");
        let le: Vec<_> = marked.encode_utf16().flat_map(u16::to_le_bytes).collect();
        let be: Vec<_> = marked.encode_utf16().flat_map(u16::to_be_bytes).collect();
        for bytes in [marked.as_bytes(), &le, &be] {
            assert_eq!(decode_txt_bytes(bytes), text);
        }
    }

    #[test]
    fn txt_import_utf8_and_gb18030_heading_split_and_title_author() {
        let root = temp_dir("txt");
        let root_str = root.to_str().unwrap();

        let (title, author) =
            split_title_and_author("《诡秘之主》（精校版） 作者：爱潜水的乌贼", "");
        assert_eq!(title, "《诡秘之主》");
        assert_eq!(author, "爱潜水的乌贼");

        let (title2, author2) = split_title_and_author("Demo Book [完结] by SomeAuthor", "");
        assert_eq!(title2, "Demo Book");
        assert_eq!(author2, "SomeAuthor");

        let raw_txt = "序言\n这是序言正文。\n第1章 标题\n\n第1章 标题\n第一段内容。\n第2章 后续\n第二段内容。\n";
        let (gb_bytes, _, had_err) = GB18030.encode(raw_txt);
        assert!(!had_err);

        let book_gb = import_local_book_from_bytes(
            root_str,
            "测试小说（全本） 作者：张三.txt",
            &gb_bytes,
            None,
            None,
        )
        .expect("gb18030 txt import");
        assert_eq!(book_gb.title, "测试小说");
        assert_eq!(book_gb.author, "张三");
        assert_eq!(book_gb.format, "txt");
        // The title-only "第1章 标题" TOC entry should be dropped, leaving 3 chapters.
        assert_eq!(book_gb.chapters.len(), 3);
        assert_eq!(book_gb.chapters[0].title, "序言");
        assert_eq!(book_gb.chapters[1].title, "第1章 标题");
        assert_eq!(book_gb.chapters[2].title, "第2章 后续");

        let ch1 = read_imported_chapter(root_str, &book_gb.id, &book_gb.chapters[1].item_id)
            .expect("read chapter");
        assert!(ch1.contains("第一段内容。"));

        let book_utf8 = import_local_book_from_bytes(
            root_str,
            "纯正UTF8.txt",
            "第一段正文\n第二段正文".as_bytes(),
            None,
            None,
        )
        .expect("utf8 txt import");
        assert_eq!(book_utf8.chapters.len(), 1);
        assert_eq!(book_utf8.chapters[0].title, "正文");

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn epub_import_covers_png_jpg_svg_and_crud() {
        let root = temp_dir("epub");
        let root_str = root.to_str().unwrap();

        let chapters = [
            (
                "nav.xhtml",
                r#"<html xmlns="http://www.w3.org/1999/xhtml"><body><nav><h1>目录</h1></nav></body></html>"#,
            ),
            (
                "stub.xhtml",
                r#"<html xmlns="http://www.w3.org/1999/xhtml"><body><h1>序</h1></body></html>"#,
            ),
            (
                "ch1.xhtml",
                r#"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ignored</title></head><body><h1>第1章 起航</h1><script>bad()</script><p>海风&amp;浪花</p><p>第二段&nbsp;内容</p></body></html>"#,
            ),
        ];

        // 1. Transparent PNG -> stored as cover.png
        let epub_png = build_synthetic_epub(
            Some(("images/cover.png", "image/png", png_rgba_bytes(true), true)),
            &chapters,
        );
        let book_png =
            import_local_book_from_bytes(root_str, "png_book.epub", &epub_png, None, None)
                .expect("png epub");
        assert_eq!(book_png.cover_file.as_deref(), Some("cover.png"));
        assert!(PathBuf::from(&book_png.directory)
            .join("cover.png")
            .is_file());
        assert_eq!(book_png.chapters.len(), 1);
        assert_eq!(book_png.chapters[0].title, "第1章 起航");
        let ch_text =
            read_imported_chapter(root_str, &book_png.id, &book_png.chapters[0].item_id).unwrap();
        assert_eq!(ch_text, "第1章 起航\n\n海风&浪花\n\n第二段 内容");

        // 2. Opaque PNG or JPEG -> stored as cover.jpg
        let epub_jpg = build_synthetic_epub(
            Some(("images/cover.jpg", "image/jpeg", jpeg_rgb_bytes(), false)),
            &chapters,
        );
        let book_jpg =
            import_local_book_from_bytes(root_str, "jpg_book.epub", &epub_jpg, None, None)
                .expect("jpg epub");
        assert_eq!(book_jpg.cover_file.as_deref(), Some("cover.jpg"));
        assert!(PathBuf::from(&book_jpg.directory)
            .join("cover.jpg")
            .is_file());

        // 3. SVG cover -> stored as cover.svg verbatim
        let svg_bytes = br#"<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100"><rect width="100" height="100"/></svg>"#.to_vec();
        let epub_svg = build_synthetic_epub(
            Some(("images/cover.svg", "image/svg+xml", svg_bytes.clone(), true)),
            &chapters,
        );
        let book_svg =
            import_local_book_from_bytes(root_str, "svg_book.epub", &epub_svg, None, None)
                .expect("svg epub");
        assert_eq!(book_svg.cover_file.as_deref(), Some("cover.svg"));
        assert_eq!(
            fs::read(PathBuf::from(&book_svg.directory).join("cover.svg")).unwrap(),
            svg_bytes
        );

        // List / load / delete
        let listed = list_imported_books(root_str).expect("list");
        assert_eq!(listed.len(), 3);
        let loaded = load_imported_book(root_str, &book_png.id)
            .unwrap()
            .expect("load");
        assert_eq!(loaded.id, book_png.id);
        assert!(delete_imported_book(root_str, &book_png.id).unwrap());
        assert!(load_imported_book(root_str, &book_png.id)
            .unwrap()
            .is_none());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn rejects_zip_bomb_and_path_traversal() {
        let root = temp_dir("security");
        let root_str = root.to_str().unwrap();

        // > 4000 entries rejected
        let mut cur = Cursor::new(Vec::new());
        {
            let mut zip = ZipWriter::new(&mut cur);
            let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
            for i in 0..=MAX_EPUB_ENTRIES {
                zip.start_file(format!("f_{i}.txt"), opts).unwrap();
            }
            zip.finish().unwrap();
        }
        let err =
            import_local_book_from_bytes(root_str, "many.epub", &cur.into_inner(), None, None)
                .unwrap_err();
        assert!(err.contains("超出支持范围"));

        // > 64 MiB expanded size in ZIP central directory rejected before reading entries.
        let small_epub = build_synthetic_epub(
            None,
            &[(
                "ch1.xhtml",
                "<html><body><h1>C1</h1><p>Body</p></body></html>",
            )],
        );
        let mut patched_epub = small_epub;
        let cd_pos = patched_epub
            .windows(4)
            .rposition(|w| w == [0x50, 0x4b, 0x01, 0x02])
            .expect("central directory header");
        let huge_size = (MAX_EXPANDED_EPUB_BYTES as u32) + 1024;
        patched_epub[cd_pos + 24..cd_pos + 28].copy_from_slice(&huge_size.to_le_bytes());
        let err_size =
            import_local_book_from_bytes(root_str, "bomb.epub", &patched_epub, None, None)
                .unwrap_err();
        assert!(
            err_size.contains("64 MB") || err_size.contains("压缩比例"),
            "unexpected error: {err_size}"
        );

        // > 32 MiB source byte length rejected.
        let err_32mb = import_local_book_from_bytes(
            root_str,
            "huge.txt",
            b"hello",
            None,
            Some((MAX_BOOK_FILE_BYTES as u64) + 1),
        )
        .unwrap_err();
        assert!(err_32mb.contains("32 MB"));

        // import_local_book_from_path works and preserves original_name.
        let src_path = root.join("raw_upload.bin");
        fs::write(&src_path, "第一章 起点\n一段正文内容。").unwrap();
        let imported_from_path = import_local_book_from_path(
            root_str,
            src_path.to_str().unwrap(),
            Some("路径导入测试 作者：李四.txt"),
        )
        .expect("import from path");
        assert_eq!(imported_from_path.title, "路径导入测试");
        assert_eq!(imported_from_path.author, "李四");

        // Path traversal in book_id and chapter manifest rejected
        assert!(load_imported_book(root_str, "../escape").unwrap().is_none());
        assert!(read_imported_chapter(root_str, "../escape", "c0").is_err());
        assert!(!delete_imported_book(root_str, "../escape").unwrap());

        let evil_id = "local_12345_abcd";
        let evil_dir = root.join(evil_id);
        fs::create_dir_all(&evil_dir).unwrap();
        fs::write(
            evil_dir.join("book.json"),
            r#"{"id":"local_12345_abcd","title":"X","author":"","format":"txt","addedAt":1,"cover":null,"chapters":[{"id":"c1","title":"t","file":"chapter_../../etc/passwd.txt"}]}"#,
        )
        .unwrap();
        assert!(load_imported_book(root_str, evil_id).unwrap().is_none());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn export_chapter_body_and_assemble_txt_file() {
        let root = temp_dir("export");
        let out_path = root.join("exported.txt");

        let raw_plain = "第1章 开始\n\u{200B}\n  正文第一段  \n正文第二段\n";
        let body = export_chapter_body(raw_plain, "第1章 开始").expect("body");
        assert_eq!(body, "正文第一段\n正文第二段");

        let cache_v2 = "\u{001E}fqapp:chapter:2\n{\"version\":2,\"illustrationsChecked\":true,\"paragraphIdsChecked\":true,\"timelineChecked\":true,\"paragraphParserRevision\":2,\"legacyText\":\"第2章 标题\\n缓存第一段\\n\\u200B\",\"blocks\":[{\"type\":\"text\",\"text\":\"第2章 标题\"},{\"type\":\"text\",\"text\":\"\\u200B\"},{\"type\":\"text\",\"text\":\"缓存第一段\"}]}";
        let body_v2 = export_chapter_body(cache_v2, "第2章 标题").expect("v2 body");
        assert_eq!(body_v2, "缓存第一段");

        let chapters = vec![
            ("第1章 开始".to_string(), raw_plain.to_string()),
            ("第2章 空章".to_string(), "\u{200B}\u{FEFF}".to_string()),
        ];
        let (completed, failed) =
            assemble_txt_export_file(&chapters, out_path.to_str().unwrap()).expect("assemble");
        assert_eq!(completed, 2);
        assert_eq!(failed, 1);

        let content = fs::read_to_string(&out_path).unwrap();
        assert_eq!(
            content,
            "# 第1章 开始\n正文第一段\n正文第二段\n\n# 第2章 空章\n\n"
        );

        let _ = fs::remove_dir_all(&root);
    }
}
