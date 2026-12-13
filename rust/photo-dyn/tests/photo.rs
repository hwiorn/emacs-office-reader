//! The engine behind the Emacs module: open, render, edit, undo, save and reopen.

use office_reader_photo_dyn::photo::Photo;
use serde_json::{Value, json};

fn temp(name: &str) -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!("photo-dyn-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    dir.join(name)
}

fn pixel(png: &[u8], x: u32, y: u32) -> [u8; 4] {
    let img = office_common::image::decode_png(png).unwrap();
    let i = ((y * img.width + x) * 4) as usize;
    [img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]]
}

/// 64x48 white image with a red 16x16 square on its own layer "Red square" and a hidden layer.
fn layered() -> Photo {
    let mut p = Photo::new(64, 48, "white").unwrap();
    p.execute("layer.new.layer", json!({"name": "Red square"})).unwrap();
    p.execute("tools.setColors", json!({"foreground": "#ff0000"})).unwrap();
    p.execute("select.rect", json!({"x": 8, "y": 8, "width": 16, "height": 16})).unwrap();
    p.execute("edit.fillForeground", json!({})).unwrap();
    p.execute("select.deselect", json!({})).unwrap();
    p.execute("layer.new.layer", json!({"name": "Hidden"})).unwrap();
    p.execute("layer.setProps", json!({"visible": false})).unwrap();
    p
}

#[test]
fn layered_document_renders_its_visible_layers() {
    let mut p = layered();
    let png = p.render_fit(64, false).unwrap();
    assert_eq!(pixel(&png, 12, 12), [255, 0, 0, 255], "inside the red square");
    assert_eq!(pixel(&png, 40, 30), [255, 255, 255, 255], "background");
}

#[test]
fn inspect_lists_layers_with_visibility_and_names() {
    let mut p = layered();
    let v = p.inspect().unwrap();
    let names: Vec<&str> = v["layers"].as_array().unwrap().iter().map(|l| l["name"].as_str().unwrap()).collect();
    assert_eq!(names, ["Hidden", "Red square", "Background"]);
    assert_eq!(v["layers"][0]["visible"], Value::Bool(false));
    assert_eq!(v["width"], 64);
    assert_eq!(v["modified"], Value::Bool(true));
}

#[test]
fn region_render_zooms_into_pixels() {
    let mut p = layered();
    let png = p.render_region(8.0, 8.0, 24.0, 24.0, 160, 160, false).unwrap();
    assert_eq!((pixel(&png, 2, 2), pixel(&png, 157, 157)), ([255, 0, 0, 255], [255, 0, 0, 255]));
    let png = p.render_region(24.0, 8.0, 40.0, 24.0, 32, 32, false).unwrap();
    assert_eq!(pixel(&png, 16, 16), [255, 255, 255, 255]);
}

#[test]
fn layer_thumbnail_is_the_layer_alone() {
    let mut p = layered();
    let v = p.inspect().unwrap();
    let id = v["layers"][1]["id"].as_u64().unwrap();
    let png = p.layer_thumbnail(id, 32, false).unwrap();
    let img = office_common::image::decode_png(&png).unwrap();
    assert_eq!((img.width, img.height), (16, 16));
    assert_eq!(pixel(&png, 8, 8), [255, 0, 0, 255]);
}

#[test]
fn execute_undo_redo_follow_history() {
    let mut p = Photo::new(32, 32, "white").unwrap();
    p.execute("edit.fillForeground", json!({})).unwrap();
    assert!(p.modified());
    let before = p.inspect().unwrap()["history"].as_array().unwrap().len();
    p.execute("select.all", json!({})).unwrap();
    let after = p.inspect().unwrap();
    assert_eq!(after["history"].as_array().unwrap().len(), before + 1);
    p.execute("edit.undo", json!({})).unwrap();
    let undone = p.inspect().unwrap();
    assert_eq!(undone["canRedo"], Value::Bool(true));
    p.execute("edit.redo", json!({})).unwrap();
    assert_eq!(p.inspect().unwrap()["canRedo"], Value::Bool(false));
}

#[test]
fn commands_catalog_has_enabled_flags() {
    let p = layered();
    let commands = p.commands();
    let list = commands.as_array().unwrap();
    assert!(list.len() > 1000);
    let undo = list.iter().find(|c| c["id"] == "edit.undo").unwrap();
    assert_eq!(undo["enabled"], Value::Bool(true));
    let fresh = Photo::new(8, 8, "white").unwrap().commands();
    let undo = fresh.as_array().unwrap().iter().find(|c| c["id"] == "edit.undo").unwrap().clone();
    assert_eq!(undo["enabled"], Value::Bool(false));
}

#[test]
fn psd_round_trip_keeps_layers_and_pixels() {
    let mut p = layered();
    let path = temp("layers.psd");
    p.save(path.to_str().unwrap(), None, &json!({}), false).unwrap();
    assert!(!p.modified(), "saving marks the document clean");
    let mut q = Photo::open(path.to_str().unwrap()).unwrap();
    let v = q.inspect().unwrap();
    let names: Vec<&str> = v["layers"].as_array().unwrap().iter().map(|l| l["name"].as_str().unwrap()).collect();
    assert_eq!(names, ["Hidden", "Red square", "Background"]);
    assert_eq!(v["layers"][0]["visible"], Value::Bool(false));
    assert_eq!(v["modified"], Value::Bool(false));
    assert_eq!(pixel(&q.render_fit(64, false).unwrap(), 12, 12), [255, 0, 0, 255]);
}

#[test]
fn every_writable_format_round_trips() {
    let formats = ["psd", "psb", "pcraft", "ora", "tif", "png", "jpg", "webp", "gif", "bmp", "tga", "qoi", "ppm", "ico", "exr", "hdr"];
    for ext in formats {
        let mut p = layered();
        let path = temp(&format!("round.{ext}"));
        let warnings = p.save(path.to_str().unwrap(), None, &json!({"layers": true}), true);
        let warnings = warnings.unwrap_or_else(|e| panic!("saving {ext}: {e}"));
        let mut q = Photo::open(path.to_str().unwrap()).unwrap_or_else(|e| panic!("reopening {ext}: {e} (save warnings {warnings:?})"));
        let v = q.inspect().unwrap();
        assert_eq!((v["width"].as_u64(), v["height"].as_u64()), (Some(64), Some(48)), "{ext} size");
        let png = q.render_fit(64, false).unwrap();
        let red = pixel(&png, 12, 12);
        let lossy = matches!(ext, "jpg" | "gif");
        if lossy {
            assert!(red[0] > 200 && red[1] < 60 && red[2] < 60, "{ext}: red square came back {red:?}");
        } else {
            assert_eq!(red, [255, 0, 0, 255], "{ext}: red square");
        }
    }
}

#[test]
fn layered_formats_keep_layer_count() {
    for ext in ["psd", "psb", "pcraft", "ora"] {
        let mut p = layered();
        let path = temp(&format!("layers-count.{ext}"));
        p.save(path.to_str().unwrap(), None, &json!({}), true).unwrap();
        let mut q = Photo::open(path.to_str().unwrap()).unwrap();
        assert!(q.inspect().unwrap()["layers"].as_array().unwrap().len() >= 3, "{ext} keeps its layers");
    }
}

#[test]
fn saving_over_the_opened_file_keeps_it_current() {
    let mut p = layered();
    let path = temp("ro.psd");
    p.save(path.to_str().unwrap(), None, &json!({}), false).unwrap();
    let mut q = Photo::open(path.to_str().unwrap()).unwrap();
    assert!(!q.source_read_only());
    q.execute("select.all", json!({})).unwrap();
    q.save(path.to_str().unwrap(), None, &json!({}), false).unwrap();
}

#[test]
fn bad_command_and_bad_file_are_errors_not_panics() {
    let mut p = Photo::new(8, 8, "white").unwrap();
    assert!(p.execute("no.such.command", json!({})).is_err());
    assert!(Photo::open("/nonexistent/file.png").is_err());
    let junk = temp("junk.png");
    std::fs::write(&junk, b"not an image").unwrap();
    assert!(Photo::open(junk.to_str().unwrap()).is_err());
}

fn gradient_png() -> Vec<u8> {
    let (w, h) = (40u32, 30u32);
    let mut px = Vec::new();
    for y in 0..h {
        for x in 0..w {
            px.extend_from_slice(&[(x * 6) as u8, (y * 8) as u8, 100, 255]);
        }
    }
    office_common::image::encode_png(&office_common::image::Rgba::new(w, h, px).unwrap()).unwrap()
}

#[test]
fn process_image_rotates_crops_and_adjusts() {
    use office_reader_photo_dyn::photo::process_image;
    let src = gradient_png();
    let out = process_image(&src, "png", &json!([{"op": "rotate", "degrees": 90}])).unwrap();
    let img = office_common::image::decode_png(&out).unwrap();
    assert_eq!((img.width, img.height), (30, 40), "rotated a quarter turn");
    let out = process_image(&src, "png", &json!([{"op": "flip", "axis": "horizontal"}])).unwrap();
    let img = office_common::image::decode_png(&out).unwrap();
    assert_eq!(&img.pixels[0..3], &[39 * 6, 0, 100], "the first pixel of a flipped row is the old last one");
    let out = process_image(&src, "png", &json!([{"op": "flip", "axis": "vertical"}])).unwrap();
    assert_eq!(&office_common::image::decode_png(&out).unwrap().pixels[0..3], &[0, 29 * 8, 100]);
    assert!(process_image(&src, "png", &json!([{"op": "flip"}])).is_err());
    let out = process_image(&src, "png", &json!([{"op": "crop", "x": 10, "y": 5, "width": 20, "height": 10}])).unwrap();
    let img = office_common::image::decode_png(&out).unwrap();
    assert_eq!((img.width, img.height), (20, 10));
    assert_eq!(&img.pixels[0..3], &[60, 40, 100], "the crop starts at source pixel 10,5");
    let out = process_image(&src, "png", &json!([{"op": "brightness-contrast", "brightness": 100, "contrast": 0}])).unwrap();
    let img = office_common::image::decode_png(&out).unwrap();
    assert!(img.pixels[2] > 100, "brighter blue: {}", img.pixels[2]);
    let out = process_image(&src, "png", &json!([{"op": "levels", "inBlack": 0, "inWhite": 128, "gamma": 1.0}])).unwrap();
    let img = office_common::image::decode_png(&out).unwrap();
    assert!(img.pixels[2] > 190, "levels stretched the blue: {}", img.pixels[2]);
    let out = process_image(&src, "png", &json!([{"op": "curves", "points": [[0, 255], [255, 0]]}])).unwrap();
    assert_eq!(office_common::image::decode_png(&out).unwrap().pixels[2], 155, "inverted curve");
    for op in [json!({"op": "sharpen", "amount": 100, "radius": 1.0, "threshold": 0}), json!({"op": "auto-levels"}), json!({"op": "rotate", "degrees": 12})] {
        process_image(&src, "png", &json!([op])).unwrap();
    }
}

#[test]
fn process_image_names_what_is_wrong() {
    use office_reader_photo_dyn::photo::process_image;
    let src = gradient_png();
    let e = process_image(&src, "png", &json!([{"op": "frobnicate"}])).unwrap_err();
    assert!(e.contains("unknown operation frobnicate"), "{e}");
    let e = process_image(&src, "png", &json!([{"op": "crop", "x": 1, "y": 2, "height": 3}])).unwrap_err();
    assert!(e.contains("crop") && e.contains("width"), "{e}");
    assert!(process_image(b"junk", "png", &json!([])).is_err());
}

#[test]
fn process_image_keeps_the_format() {
    use office_reader_photo_dyn::photo::process_image;
    let jpg = process_image(&gradient_png(), "png", &json!([])).unwrap();
    let src = Photo::open_bytes("a.png", &jpg).unwrap().encode("jpg", &json!({"quality": 80})).unwrap();
    assert_eq!(&src[..2], &[0xff, 0xd8], "JPEG magic");
    let out = process_image(&src, "jpg", &json!([{"op": "rotate", "degrees": 180}])).unwrap();
    assert_eq!(&out[..2], &[0xff, 0xd8], "still a JPEG");
}

#[test]
fn view_past_the_canvas_shows_the_desk() {
    let mut p = layered();
    // x from -32 to 96 shows 32 desk pixels left of the canvas at 1:1.
    let png = p.render_region(-32.0, 0.0, 96.0, 48.0, 128, 48, false).unwrap();
    assert_eq!(pixel(&png, 10, 10), [0xb8, 0xb8, 0xb8, 255], "desk");
    assert_eq!(pixel(&png, 32 + 12, 12), [255, 0, 0, 255], "the red square starts 32 pixels in");
    let dark = p.render_region(-32.0, 0.0, 96.0, 48.0, 128, 48, true).unwrap();
    assert_eq!(pixel(&dark, 10, 10), [0x1e, 0x1e, 0x1e, 255]);
    let nothing = p.render_region(500.0, 500.0, 600.0, 600.0, 10, 10, false).unwrap();
    assert_eq!(pixel(&nothing, 5, 5), [0xb8, 0xb8, 0xb8, 255], "a view that misses the canvas is all desk");
}

#[test]
fn view_rotation_turns_the_picture_clockwise() {
    use office_reader_photo_dyn::photo::View;
    let mut p = layered();
    let view = View { rect: (0.0, 0.0, 64.0, 48.0), size: (64, 48), dark: false, rotation: 90 };
    let png = p.render_view(view, &json!(null)).unwrap();
    let img = office_common::image::decode_png(&png).unwrap();
    assert_eq!((img.width, img.height), (48, 64));
    // The red square at x 8..24, y 8..24 of the unrotated view lands at nx = 48-1-y, ny = x.
    assert_eq!(pixel(&png, 48 - 1 - 12, 12), [255, 0, 0, 255]);
    assert_eq!(pixel(&png, 4, 60), [255, 255, 255, 255]);
    assert!(p.render_view(View { rotation: 45, ..view }, &json!(null)).is_err());
}

#[test]
fn overlays_draw_over_a_cached_picture() {
    use office_reader_photo_dyn::photo::View;
    let mut p = layered();
    let view = View { rect: (0.0, 0.0, 64.0, 48.0), size: (128, 96), dark: false, rotation: 0 };
    let plain = p.render_view(view, &json!(null)).unwrap();
    let rect = json!([{"rect": [20.0, 30.0, 40.0, 40.0], "color": "#00ff00"}]);
    let with = p.render_view(view, &rect).unwrap();
    assert_eq!(pixel(&plain, 40, 60), [255, 255, 255, 255]);
    assert_eq!(pixel(&with, 40, 60), [0, 255, 0, 255], "left edge of the rectangle at 2x");
    let again = p.render_view(view, &json!(null)).unwrap();
    assert_eq!(plain, again, "overlays do not stay in the cached picture");
    let ants = p.render_view(view, &json!([{"poly": [[0, 10], [60, 10]], "dash": true}, {"cross": [30, 40], "size": 4, "color": "#ff00ff"}, {"rect": [2, 2, 20, 20], "ellipse": true, "handles": true}])).unwrap();
    assert_ne!(ants, plain);
    assert!(p.render_view(view, &json!([{"circle": 3}])).is_err());
}

#[test]
fn an_edit_drops_the_cached_picture() {
    use office_reader_photo_dyn::photo::View;
    let mut p = layered();
    let view = View { rect: (0.0, 0.0, 64.0, 48.0), size: (64, 48), dark: false, rotation: 0 };
    assert_eq!(pixel(&p.render_view(view, &json!(null)).unwrap(), 12, 12), [255, 0, 0, 255]);
    // Undo the hidden layer's visibility, the layer, the deselect and the fill.
    for _ in 0..4 {
        p.execute("edit.undo", json!({})).unwrap();
    }
    assert_eq!(pixel(&p.render_view(view, &json!(null)).unwrap(), 12, 12), [255, 255, 255, 255], "undo shows at once");
}
