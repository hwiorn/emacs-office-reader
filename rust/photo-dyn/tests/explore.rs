use photocraft_engine::{Session, command_specs};
use serde_json::json;
#[test]
fn explore() {
    let out = std::env::var("EXPLORE_OUT").unwrap();
    let specs: Vec<_> = command_specs().iter().map(|c| json!({"id":c.id,"label":c.label,"menu":c.menu,"shortcut":c.shortcut,"params":c.params,"journal":c.journal})).collect();
    std::fs::write(format!("{out}/commands.json"), serde_json::to_string_pretty(&specs).unwrap()).unwrap();
    let mut s = Session::new();
    let r = s.execute("file.new", json!({"width": 320, "height": 200, "background": "white"})).unwrap();
    println!("file.new -> {r}");
    let r = s.execute("document.inspect", json!({})).unwrap();
    println!("inspect -> {r}");
    let r = s.execute("layer.new.layer", json!({"name":"Top"})).unwrap();
    println!("newlayer -> {r}");
    let r = s.execute("document.inspect", json!({})).unwrap();
    println!("inspect2 -> {r}");
}
