//! The engine catalogue the command map is built from.

use office_reader_photo_dyn::photo::{catalog_dump, is_mutating};

/// `PHOTO_CATALOG_DUMP=/tmp/photo.json cargo test --test catalog -- --ignored dump` writes the
/// dump `tools/import-engine-catalog.el` turns into `command-map/engines/photo.json`.
#[test]
#[ignore = "writes a file; run by hand when the engine revision changes"]
fn dump() {
    let path = std::env::var("PHOTO_CATALOG_DUMP").expect("PHOTO_CATALOG_DUMP names the output file");
    std::fs::write(path, serde_json::to_string_pretty(&catalog_dump()).unwrap()).unwrap();
}

#[test]
fn catalog_lists_every_command_once_with_its_shape() {
    let dump = catalog_dump();
    let list = dump.as_array().unwrap();
    assert!(list.len() > 1000, "{} commands", list.len());
    let mut ids: Vec<&str> = list.iter().map(|c| c["id"].as_str().unwrap()).collect();
    ids.sort_unstable();
    ids.dedup();
    assert_eq!(ids.len(), list.len(), "ids are unique");
    let undo = list.iter().find(|c| c["id"] == "edit.undo").unwrap();
    assert_eq!(undo["shortcut"], "Cmd+Z");
    assert_eq!(undo["mutates"], true, "undo changes the pixels, so it is an edit-mode command");
}

#[test]
fn mutating_follows_the_engine_journal_but_not_selections_or_queries() {
    assert!(is_mutating("image.adjustments.levels", true));
    assert!(is_mutating("layer.setProps", true));
    assert!(!is_mutating("select.rect", true), "a selection is a history step, not an edit");
    assert!(!is_mutating("layer.select", true));
    assert!(!is_mutating("document.inspect", false));
    assert!(!is_mutating("file.export.presets.list", true));
}
