//! Reading every container format, page order, decoding and rendering.

mod support;

use office_reader_comic_dyn::model::Comic;
use std::path::PathBuf;
use support::*;

const PAGES: [&str; 5] = ["page1.png", "page2.png", "page3.png", "page10.png", "page11.png"];

fn check_standard(comic: &mut Comic, label: &str) {
    assert_eq!(comic.page_count(), 5, "{label}");
    for (i, name) in PAGES.iter().enumerate() {
        assert_eq!(comic.page_name(i).unwrap(), *name, "{label}");
    }
    assert_eq!(comic.page_size(0).unwrap(), (40, 60), "{label}");
    assert_eq!(comic.page_size(2).unwrap(), (80, 60), "{label}");
    assert_eq!(comic.info().get("Title"), Some("Test Comic"), "{label}");
    assert!(comic.info().right_to_left(), "{label}");
    let png = comic.render(&[1], 1.0, 0, false).unwrap();
    let img = image::load_from_memory(&png).unwrap().to_rgb8();
    assert_eq!(img.dimensions(), (40, 60), "{label}");
    assert_eq!(img.get_pixel(20, 30).0, [40, 215, 128], "{label} page 2 colour");
    assert_eq!(img.get_pixel(1, 1).0, [255, 0, 0], "{label} marker");
}

fn open(path: &PathBuf) -> Comic {
    Comic::open(path, None).unwrap()
}

#[test]
fn cbz_reads_in_natural_order() {
    let dir = tmpdir("cbz");
    let path = dir.join("a.cbz");
    write_zip(&path, &standard_entries());
    check_standard(&mut open(&path), "cbz");
}

#[test]
fn cbt_reads() {
    let dir = tmpdir("cbt");
    let path = dir.join("a.cbt");
    write_tar(&path, &standard_entries());
    check_standard(&mut open(&path), "cbt");
}

#[test]
fn cb7_reads_solid_and_non_solid() {
    let dir = tmpdir("cb7");
    for solid in [false, true] {
        let path = dir.join(format!("a{solid}.cb7"));
        write_7z(&path, &standard_entries(), solid);
        check_standard(&mut open(&path), &format!("cb7 solid={solid}"));
    }
}

#[test]
fn cbr_reads_rar4_and_rar5_solid_and_not() {
    let dir = tmpdir("cbr");
    for (version, tag) in [(rars::ArchiveVersion::Rar29, "rar29"), (rars::ArchiveVersion::Rar50, "rar50")] {
        for solid in [false, true] {
            let path = dir.join(format!("{tag}-{solid}.cbr"));
            write_rar(&path, &standard_entries(), version, solid, None);
            check_standard(&mut open(&path), &format!("{tag} solid={solid}"));
        }
    }
}

#[test]
fn cba_reads_stored_ace() {
    let dir = tmpdir("cba");
    let path = dir.join("a.cba");
    write_ace(&path, &standard_entries());
    let mut comic = open(&path);
    check_standard(&mut comic, "cba");
    assert!(!comic.writable());
}

#[test]
fn folder_of_images_reads() {
    let dir = tmpdir("dir").join("book");
    std::fs::create_dir_all(dir.join("sub")).unwrap();
    for (name, data) in standard_entries() {
        if name.starts_with("__MACOSX") {
            continue;
        }
        let target = if name == "page10.png" { dir.join("sub").join(&name) } else { dir.join(&name) };
        std::fs::write(target, data).unwrap();
    }
    let mut comic = open(&dir);
    assert_eq!(comic.page_count(), 5);
    // Natural order puts the sub/ directory between its siblings by path.
    assert_eq!(comic.page_name(4).unwrap(), "sub/page10.png");
    assert!(!comic.writable());
    assert_eq!(comic.page_size(0).unwrap(), (40, 60));
}

#[test]
fn a_zip_labelled_cbr_is_read_as_a_zip() {
    let dir = tmpdir("mislabel");
    let path = dir.join("really-a-zip.cbr");
    write_zip(&path, &standard_entries());
    let mut comic = open(&path);
    check_standard(&mut comic, "mislabelled");
    assert!(comic.writable(), "a ZIP inside a .cbr can be saved back");
}

#[test]
fn non_archives_are_rejected_with_a_clear_message() {
    let dir = tmpdir("reject");
    let path = dir.join("a.cbz");
    std::fs::write(&path, b"this is not an archive").unwrap();
    let err = Comic::open(&path, None).err().unwrap();
    assert!(err.contains("not a supported comic archive"), "{err}");
}

#[test]
fn archive_without_pages_opens_empty() {
    let dir = tmpdir("empty");
    let path = dir.join("a.cbz");
    write_zip(&path, &[("readme.txt".to_string(), b"x".to_vec())]);
    assert_eq!(open(&path).page_count(), 0);
}

#[test]
fn every_image_format_decodes() {
    let dir = tmpdir("formats");
    let path = dir.join("a.cbz");
    write_zip(
        &path,
        &[
            ("1.jpg".into(), jpeg(30, 50, 1)),
            ("2.png".into(), png(30, 50, 2)),
            ("3.webp".into(), webp(30, 50, 3)),
            ("4.gif".into(), gif(30, 50, 4)),
            ("5.bmp".into(), bmp(30, 50, 5)),
            ("6.jxl".into(), JXL.to_vec()),
        ],
    );
    let mut comic = open(&path);
    assert_eq!(comic.page_count(), 6);
    for i in 0..5 {
        assert_eq!(comic.page_size(i).unwrap(), (30, 50), "page {i}");
        let out = image::load_from_memory(&comic.render(&[i], 0.5, 0, false).unwrap()).unwrap();
        assert_eq!((out.width(), out.height()), (15, 25), "page {i}");
    }
    let (w, h) = comic.page_size(5).unwrap();
    assert!(w > 0 && h > 0);
    let out = image::load_from_memory(&comic.render(&[5], 1.0, 0, false).unwrap()).unwrap();
    assert_eq!((out.width(), out.height()), (w, h));
}

#[test]
fn corrupt_image_reports_the_page_name() {
    let dir = tmpdir("corrupt");
    let path = dir.join("a.cbz");
    let mut bad = png(10, 10, 1);
    bad.truncate(40);
    write_zip(&path, &[("1.png".into(), bad)]);
    let mut comic = open(&path);
    let err = comic.render(&[0], 1.0, 0, false).unwrap_err();
    assert!(err.contains("1.png"), "{err}");
}

#[test]
fn spread_places_pages_side_by_side_at_equal_height() {
    let dir = tmpdir("spread");
    let path = dir.join("a.cbz");
    write_zip(&path, &standard_entries());
    let mut comic = open(&path);
    assert_eq!(comic.view_size(&[0, 1]).unwrap(), (80, 60));
    let out = image::load_from_memory(&comic.render(&[0, 1], 1.0, 0, false).unwrap()).unwrap().to_rgb8();
    assert_eq!(out.dimensions(), (80, 60));
    assert_eq!(out.get_pixel(41, 1).0, [255, 0, 0], "second page marker sits at x = 40");
    let manga = image::load_from_memory(&comic.render(&[1, 0], 1.0, 0, false).unwrap()).unwrap().to_rgb8();
    assert_eq!(manga.get_pixel(1, 1).0, [255, 0, 0]);
    assert_eq!(manga.get_pixel(21, 30).0, [40, 215, 128], "page 2 is now on the left");
}

#[test]
fn rotation_and_invert_apply_to_the_rendered_page() {
    let dir = tmpdir("rot");
    let path = dir.join("a.cbz");
    write_zip(&path, &standard_entries());
    let mut comic = open(&path);
    let r90 = image::load_from_memory(&comic.render(&[0], 1.0, 90, false).unwrap()).unwrap().to_rgb8();
    assert_eq!(r90.dimensions(), (60, 40));
    assert_eq!(r90.get_pixel(58, 1).0, [255, 0, 0], "top-left marker moves to the top-right");
    let inv = image::load_from_memory(&comic.render(&[0], 1.0, 0, true).unwrap()).unwrap().to_rgb8();
    assert_eq!(inv.get_pixel(1, 1).0, [0, 255, 255]);
}

#[test]
fn region_crops_in_rotated_view_coordinates() {
    let dir = tmpdir("region");
    let path = dir.join("a.cbz");
    write_zip(&path, &standard_entries());
    let mut comic = open(&path);
    for (rotation, corner) in [(0, (0u32, 0u32)), (90, (39, 0)), (180, (39, 39)), (270, (0, 39))] {
        // View of the 40x60 page at scale 1 is 40x60 (rotation 0/180) or 60x40.
        let (vw, vh) = if rotation % 180 == 0 { (40.0, 60.0) } else { (60.0, 40.0) };
        let (rx, ry) = match rotation {
            0 => (0.0, 0.0),
            90 => (vw - 40.0, 0.0),
            180 => (vw - 40.0, vh - 40.0),
            _ => (0.0, vh - 40.0),
        };
        let png = comic.region(&[0], 1.0, rotation, false, (rx, ry, 40.0, 40.0)).unwrap();
        let img = image::load_from_memory(&png).unwrap().to_rgb8();
        assert_eq!(img.dimensions(), (40, 40), "rotation {rotation}");
        let (cx, cy) = match rotation {
            0 => (1, 1),
            90 => (38, 1),
            180 => (38, 38),
            _ => (1, 38),
        };
        assert_eq!(img.get_pixel(cx, cy).0, [255, 0, 0], "marker corner at rotation {rotation} ({corner:?})");
    }
    let zoomed = image::load_from_memory(&comic.region(&[0], 2.0, 0, false, (0.0, 0.0, 20.0, 20.0)).unwrap()).unwrap();
    assert_eq!((zoomed.width(), zoomed.height()), (20, 20));
}

#[test]
fn thumbnails_fit_the_edge() {
    let dir = tmpdir("thumb");
    let path = dir.join("a.cbz");
    write_zip(&path, &standard_entries());
    let mut comic = open(&path);
    let t = image::load_from_memory(&comic.thumbnail(2, 40).unwrap()).unwrap();
    assert_eq!((t.width(), t.height()), (40, 30));
    let small = image::load_from_memory(&comic.thumbnail(0, 500).unwrap()).unwrap();
    assert_eq!((small.width(), small.height()), (40, 60), "never upscaled");
}

#[test]
fn adjust_changes_rendered_pixels() {
    let dir = tmpdir("adjust");
    let path = dir.join("a.cbz");
    write_zip(&path, &standard_entries());
    let mut comic = open(&path);
    comic.set_adjust(office_reader_comic_dyn::pixels::Adjust { brightness: 0.0, contrast: 1.0, gamma: 2.0 });
    let img = image::load_from_memory(&comic.render(&[1], 1.0, 0, false).unwrap()).unwrap().to_rgb8();
    assert_ne!(img.get_pixel(20, 30).0, [40, 215, 128]);
    assert!(img.get_pixel(20, 30).0[0] > 40);
}

#[test]
fn cover_and_double_page_flags_come_from_comicinfo() {
    let dir = tmpdir("flags");
    let path = dir.join("a.cbz");
    write_zip(&path, &standard_entries());
    let comic = open(&path);
    let json = comic.to_json();
    assert_eq!(json["pages"][0]["type"], "FrontCover");
    assert_eq!(json["pages"][2]["double"], true);
    assert_eq!(json["pages"][1]["double"], false);
    assert_eq!(json["cover"], 0);
    assert_eq!(json["manga"], true);
}

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test/fixtures/comic").join(name)
}

#[test]
fn real_cbr_made_by_rar_reads_its_pages() {
    let mut comic = Comic::open(&fixture("testfile.rar3.cbr"), None).unwrap();
    assert_eq!(comic.to_json()["kind"], "cbr");
    assert_eq!(comic.page_count(), 2);
    assert_eq!(comic.page_name(0).unwrap(), "testfile.jpg");
    assert_eq!(comic.page_name(1).unwrap(), "testfile.png");
    for i in 0..2 {
        let (w, h) = comic.page_size(i).unwrap();
        assert!(w > 0 && h > 0);
        comic.render(&[i], 1.0, 0, false).unwrap();
    }
}

#[test]
fn real_ace_archives_made_by_winace_decode() {
    use office_reader_comic_dyn::container;
    for name in ["ace1-license.ace", "ace2-license.ace"] {
        let (mut c, entries, kind) = container::open(&fixture(name), None).unwrap();
        assert_eq!(kind, container::Kind::Ace);
        let license = entries.iter().position(|e| e.name == "LICENSE").unwrap();
        let text = String::from_utf8(c.read(license).unwrap()).unwrap();
        assert_eq!(text.len() as u64, entries[license].size, "{name}");
        assert!(text.to_lowercase().contains("licen"), "{name}");
    }
}
