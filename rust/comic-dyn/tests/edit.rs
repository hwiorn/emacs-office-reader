//! Editing, undo/redo and saving for the writable formats; refusal for the rest.

mod support;

use office_reader_comic_dyn::model::Comic;
use std::path::{Path, PathBuf};
use support::*;

fn standard(dir: &Path, name: &str) -> PathBuf {
    let path = dir.join(name);
    let entries = standard_entries();
    match name.rsplit('.').next().unwrap() {
        "cbz" => write_zip(&path, &entries),
        "cbt" => write_tar(&path, &entries),
        "cb7" => write_7z(&path, &entries, false),
        other => panic!("no writer for {other}"),
    }
    path
}

fn names(c: &Comic) -> Vec<String> {
    (0..c.page_count()).map(|i| c.page_name(i).unwrap().to_string()).collect()
}

fn marker_colours(c: &mut Comic) -> Vec<[u8; 3]> {
    (0..c.page_count())
        .map(|i| image::load_from_memory(&c.render(&[i], 1.0, 0, false).unwrap()).unwrap().to_rgb8().get_pixel(20, 30).0)
        .collect()
}

const WRITABLE: [&str; 3] = ["cbz", "cbt", "cb7"];

#[test]
fn reorder_delete_save_reopen_for_every_writable_format() {
    for ext in WRITABLE {
        let dir = tmpdir(&format!("reorder-{ext}"));
        let path = standard(&dir, &format!("a.{ext}"));
        let mut c = Comic::open(&path, None).unwrap();
        let before = marker_colours(&mut c);
        assert!(!c.modified());
        c.move_page(4, 0).unwrap();
        c.delete_page(2).unwrap();
        assert!(c.modified());
        let expect: Vec<_> = [4usize, 0, 2, 3].iter().map(|&i| before[i]).collect();
        assert_eq!(marker_colours(&mut c), expect, "{ext} in memory");
        c.save().unwrap();
        assert!(!c.modified());
        let mut again = Comic::open(&path, None).unwrap();
        assert_eq!(again.page_count(), 4, "{ext}");
        assert_eq!(marker_colours(&mut again), expect, "{ext} reopened");
        // Pages were renamed so that natural order is the new order.
        let n = names(&again);
        let mut sorted = n.clone();
        sorted.sort_by(|a, b| office_reader_comic_dyn::natural::natural_cmp(a, b));
        assert_eq!(n, sorted, "{ext}");
        assert_eq!(again.info().get("Title"), Some("Test Comic"), "{ext}");
    }
}

#[test]
fn comicinfo_page_indices_follow_reordering() {
    let dir = tmpdir("indices");
    let path = standard(&dir, "a.cbz");
    let mut c = Comic::open(&path, None).unwrap();
    // FrontCover is page 0, DoublePage is page 2 (page3.png, the 80 px wide one).
    c.move_page(2, 0).unwrap();
    c.save().unwrap();
    let again = Comic::open(&path, None).unwrap();
    let json = again.to_json();
    assert_eq!(json["pages"][0]["double"], true);
    assert_eq!(json["pages"][1]["type"], "FrontCover");
    assert_eq!(json["cover"], 1);
}

#[test]
fn cbz_save_keeps_untouched_entries_byte_for_byte() {
    let dir = tmpdir("raw");
    let path = standard(&dir, "a.cbz");
    let raw = |p: &Path, name: &str| {
        let mut z = zip::ZipArchive::new(std::fs::File::open(p).unwrap()).unwrap();
        let f = z.by_name(name).unwrap();
        (f.crc32(), f.compressed_size(), f.size(), f.compression())
    };
    let before = raw(&path, "page2.png");
    let mut c = Comic::open(&path, None).unwrap();
    c.delete_page(0).unwrap();
    c.save().unwrap();
    // page2.png keeps its name because the order is still natural.
    assert_eq!(raw(&path, "page2.png"), before);
}

#[test]
fn insert_replace_cover_metadata_and_flags() {
    for ext in WRITABLE {
        let dir = tmpdir(&format!("ops-{ext}"));
        let path = standard(&dir, &format!("a.{ext}"));
        let extra_a = dir.join("zz-new.jpg");
        std::fs::write(&extra_a, jpeg(40, 60, 7)).unwrap();
        let extra_b = dir.join("repl.png");
        std::fs::write(&extra_b, png(40, 60, 9)).unwrap();
        let mut c = Comic::open(&path, None).unwrap();
        assert_eq!(c.insert_pages(1, &[extra_a.clone()]).unwrap(), 1);
        assert_eq!(c.page_count(), 6);
        c.replace_page(0, &extra_b).unwrap();
        c.set_cover(3).unwrap();
        c.set_field("Title", "Edited").unwrap();
        c.set_field("Series", "").unwrap();
        c.set_manga(false).unwrap();
        c.set_double_page(1, true).unwrap();
        c.save().unwrap();
        let mut a = Comic::open(&path, None).unwrap();
        assert_eq!(a.page_count(), 6, "{ext}");
        let j = a.to_json();
        assert_eq!(j["fields"]["Title"], "Edited", "{ext}");
        assert!(j["fields"].get("Series").is_none(), "{ext}");
        assert_eq!(j["manga"], false, "{ext}");
        assert_eq!(j["pages"][3]["type"], "FrontCover", "{ext}");
        assert_eq!(j["pages"][0]["type"], serde_json::Value::Null, "{ext}: cover moved off page 0");
        assert_eq!(j["pages"][1]["double"], true, "{ext}");
        let colours = marker_colours(&mut a);
        assert_eq!(colours[0], [(9u8).wrapping_mul(40), 255 - (9u8).wrapping_mul(40), 128], "{ext} replaced page");
        assert_eq!(a.page_size(1).unwrap(), (40, 60), "{ext} inserted jpeg");
    }
}

#[test]
fn unreadable_insert_is_refused_and_changes_nothing() {
    let dir = tmpdir("badinsert");
    let path = standard(&dir, "a.cbz");
    let bad = dir.join("x.png");
    std::fs::write(&bad, b"not an image").unwrap();
    let text = dir.join("x.txt");
    std::fs::write(&text, b"hi").unwrap();
    let mut c = Comic::open(&path, None).unwrap();
    assert!(c.insert_pages(0, &[bad]).is_err());
    assert!(c.insert_pages(0, &[text]).unwrap_err().contains("not a supported image"));
    assert!(!c.modified());
    assert_eq!(c.page_count(), 5);
}

#[test]
fn undo_and_redo_restore_pages_and_metadata_and_the_modified_flag() {
    let dir = tmpdir("undo");
    let path = standard(&dir, "a.cbz");
    let mut c = Comic::open(&path, None).unwrap();
    let original = names(&c);
    c.delete_page(0).unwrap();
    c.set_field("Title", "T2").unwrap();
    assert_eq!(c.undo_labels(), ["Edit metadata", "Delete page"]);
    assert_eq!(c.undo().unwrap(), "Edit metadata");
    assert_eq!(c.info().get("Title"), Some("Test Comic"));
    assert_eq!(c.undo().unwrap(), "Delete page");
    assert_eq!(names(&c), original);
    assert!(!c.modified(), "undone back to the opened state");
    assert!(c.undo().is_err());
    c.redo().unwrap();
    assert_eq!(c.page_count(), 4);
    assert!(c.modified());
    c.redo().unwrap();
    assert_eq!(c.info().get("Title"), Some("T2"));
    assert!(c.redo().is_err());
    // A new edit drops the redo history.
    c.undo().unwrap();
    c.set_manga(false).unwrap();
    assert!(!c.can_redo());
}

#[test]
fn modified_flag_follows_saves() {
    let dir = tmpdir("modflag");
    let path = standard(&dir, "a.cbz");
    let mut c = Comic::open(&path, None).unwrap();
    c.set_manga(false).unwrap();
    c.save().unwrap();
    assert!(!c.modified());
    c.undo().unwrap();
    assert!(c.modified(), "undoing past the saved state is a change");
}

#[test]
fn cannot_delete_the_last_page() {
    let dir = tmpdir("lastpage");
    let path = dir.join("a.cbz");
    write_zip(&path, &[("1.png".into(), png(10, 10, 1))]);
    let mut c = Comic::open(&path, None).unwrap();
    assert!(c.delete_page(0).unwrap_err().contains("only page"));
}

#[test]
fn comic_without_comicinfo_gets_one_when_metadata_is_set() {
    let dir = tmpdir("newinfo");
    let path = dir.join("a.cbz");
    write_zip(&path, &[("1.png".into(), png(10, 10, 1)), ("2.png".into(), png(10, 10, 2))]);
    let mut c = Comic::open(&path, None).unwrap();
    c.set_field("Title", "Fresh").unwrap();
    c.save().unwrap();
    assert_eq!(Comic::open(&path, None).unwrap().info().get("Title"), Some("Fresh"));
}

#[test]
fn unknown_files_and_comicinfo_markup_survive_a_save() {
    let dir = tmpdir("preserve");
    let path = dir.join("a.cbz");
    let mut entries = standard_entries();
    entries.push(("notes/readme.txt".into(), b"keep me".to_vec()));
    let info_at = entries.iter().position(|(n, _)| n == "ComicInfo.xml").unwrap();
    entries[info_at].1 = br#"<ComicInfo><Title>T</Title><Custom><Inner a="1"/></Custom></ComicInfo>"#.to_vec();
    write_zip(&path, &entries);
    let mut c = Comic::open(&path, None).unwrap();
    c.set_field("Series", "S").unwrap();
    c.save().unwrap();
    let mut z = zip::ZipArchive::new(std::fs::File::open(&path).unwrap()).unwrap();
    let mut text = String::new();
    std::io::Read::read_to_string(&mut z.by_name("notes/readme.txt").unwrap(), &mut text).unwrap();
    assert_eq!(text, "keep me");
    let mut xml = String::new();
    std::io::Read::read_to_string(&mut z.by_name("ComicInfo.xml").unwrap(), &mut xml).unwrap();
    assert!(xml.contains(r#"<Custom><Inner a="1"/></Custom>"#), "{xml}");
    assert!(xml.contains("<Series>S</Series>"), "{xml}");
}

#[test]
fn read_only_formats_edit_in_memory_but_refuse_in_place_saves() {
    let dir = tmpdir("readonly");
    let rar = dir.join("a.cbr");
    write_rar(&rar, &standard_entries(), rars::ArchiveVersion::Rar29, false, None);
    let ace = dir.join("a.cba");
    write_ace(&ace, &standard_entries());
    for (path, label) in [(rar, "cbr"), (ace, "cba")] {
        let mut c = Comic::open(&path, None).unwrap();
        c.move_page(0, 1).unwrap();
        c.set_field("Title", "Edited").unwrap();
        c.transform_page(0, 90, None).unwrap();
        assert!(c.modified(), "{label}");
        let err = c.save().unwrap_err();
        assert!(err.contains("read-only") && err.contains(".cbz"), "{err}");
        assert!(c.modified(), "{label}: a refused save keeps the edits");
        let copy = dir.join(format!("copy-{label}.cbz"));
        c.save_as(&copy).unwrap();
        let again = Comic::open(&copy, None).unwrap();
        assert_eq!(again.info().get("Title"), Some("Edited"), "{label}");
        assert_eq!(again.page_count(), 5, "{label}");
        let mut again = again;
        assert_eq!(again.page_size(0).unwrap(), (60, 40), "{label}: the turned page moved to the front");
    }
}

#[test]
fn save_as_cbz_cb7_and_cbt_from_read_only_and_writable_sources() {
    let dir = tmpdir("saveas");
    let rar = dir.join("a.cbr");
    write_rar(&rar, &standard_entries(), rars::ArchiveVersion::Rar50, true, None);
    let cba = dir.join("a.cba");
    write_ace(&cba, &standard_entries());
    let cbz = standard(&dir, "src.cbz");
    for (src, ext) in [(&rar, "cbz"), (&rar, "cb7"), (&rar, "cbt"), (&cba, "cbz"), (&cbz, "cb7"), (&cbz, "cbt")] {
        let mut c = Comic::open(src, None).unwrap();
        let target = dir.join(format!("out-{}-{ext}.{ext}", src.extension().unwrap().to_string_lossy()));
        let expect = marker_colours(&mut c);
        c.save_as(&target).unwrap();
        assert_eq!(c.path(), target);
        assert!(c.writable(), "{ext}");
        let mut again = Comic::open(&target, None).unwrap();
        assert_eq!(marker_colours(&mut again), expect, "{} -> {ext}", src.display());
        assert_eq!(again.info().get("Title"), Some("Test Comic"));
        // The copy is editable and saves in place.
        again.set_manga(false).unwrap();
        again.save().unwrap();
        assert!(!Comic::open(&target, None).unwrap().info().right_to_left());
    }
}

#[test]
fn save_as_rejects_unwritable_extensions() {
    let dir = tmpdir("saveas-bad");
    let path = standard(&dir, "a.cbz");
    let mut c = Comic::open(&path, None).unwrap();
    for bad in ["x.cbr", "x.cba", "x.rar", "x.pdf"] {
        let err = c.save_as(&dir.join(bad)).unwrap_err();
        assert!(err.contains(".cbz") && err.contains(".cb7") && err.contains(".cbt"), "{err}");
    }
    assert_eq!(c.path(), path);
}

#[test]
fn failed_save_leaves_no_target_and_no_temporary_file() {
    let dir = tmpdir("atomic");
    let book = dir.join("book");
    std::fs::create_dir_all(&book).unwrap();
    std::fs::write(book.join("1.png"), png(10, 10, 1)).unwrap();
    std::fs::write(book.join("2.png"), png(10, 10, 2)).unwrap();
    let mut c = Comic::open(&book, None).unwrap();
    // The second page vanishes after opening, so the write fails midway.
    std::fs::remove_file(book.join("2.png")).unwrap();
    let out = dir.join("out");
    std::fs::create_dir_all(&out).unwrap();
    let target = out.join("never.cbz");
    let err = c.save_as(&target).unwrap_err();
    assert!(err.contains("2.png"), "{err}");
    assert!(!target.exists());
    assert_eq!(std::fs::read_dir(&out).unwrap().count(), 0, "temporary file removed");
    assert_eq!(c.path(), book, "a failed Save as keeps the document where it was");
    assert!(!c.writable());
}

#[test]
fn encrypted_archives_ask_for_a_password() {
    let dir = tmpdir("password");
    // ZIP (AES)
    let zip_path = dir.join("a.cbz");
    {
        use std::io::Write;
        let mut zw = zip::ZipWriter::new(std::fs::File::create(&zip_path).unwrap());
        let opts = zip::write::SimpleFileOptions::default().with_aes_encryption(zip::AesMode::Aes256, "secret");
        zw.start_file("1.png", opts).unwrap();
        zw.write_all(&png(10, 10, 1)).unwrap();
        zw.finish().unwrap();
    }
    // RAR 5
    let rar_path = dir.join("a.cbr");
    write_rar(&rar_path, &standard_entries(), rars::ArchiveVersion::Rar50, false, Some(b"secret"));
    for path in [&zip_path, &rar_path] {
        let err = Comic::open(path, None).err().unwrap();
        assert!(err.starts_with("password required"), "{}: {err}", path.display());
        let err = Comic::open(path, Some("wrong")).err().unwrap();
        assert!(err.starts_with("wrong password"), "{}: {err}", path.display());
        let mut c = Comic::open(path, Some("secret")).unwrap();
        assert!(c.page_count() >= 1);
        c.render(&[0], 1.0, 0, false).unwrap();
    }
}

#[test]
fn rotating_and_cropping_a_page_rewrites_its_pixels_and_undoes() {
    for ext in WRITABLE {
        let dir = tmpdir(&format!("transform-{ext}"));
        let path = standard(&dir, &format!("a.{ext}"));
        let mut c = Comic::open(&path, None).unwrap();
        assert_eq!(c.page_size(0).unwrap(), (40, 60));
        c.transform_page(0, 90, None).unwrap();
        assert_eq!(c.page_size(0).unwrap(), (60, 40), "{ext}: a quarter turn swaps the sides");
        let turned = image::load_from_memory(&c.render(&[0], 1.0, 0, false).unwrap()).unwrap().to_rgb8();
        assert_eq!(turned.get_pixel(58, 1).0, [255, 0, 0], "{ext}: the top-left marker is now top-right");
        c.transform_page(0, 0, Some((10, 5, 30, 20))).unwrap();
        assert_eq!(c.page_size(0).unwrap(), (30, 20), "{ext}: cropped");
        assert!(c.transform_page(0, 0, Some((10, 5, 300, 20))).is_err(), "{ext}: crop beyond the page");
        assert!(c.transform_page(0, 45, None).is_err(), "{ext}: only quarter turns");
        c.save().unwrap();
        let mut again = Comic::open(&path, None).unwrap();
        assert_eq!(again.page_size(0).unwrap(), (30, 20), "{ext}: saved");
        c.undo().unwrap();
        c.undo().unwrap();
        assert_eq!(c.page_size(0).unwrap(), (40, 60), "{ext}: undo restores");
    }
}
