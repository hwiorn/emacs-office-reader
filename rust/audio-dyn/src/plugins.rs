//! Headless plugin registry: SoundCraft built-in 30+ DSP + external CLAP/VST3/AU hosts.

use serde_json::{Value as Json, json};
use soundcraft_dsp::PluginInfo;

use crate::session::R;

fn plugin_info_json(info: &PluginInfo, format: &str) -> Json {
    let params: Vec<Json> = info
        .params
        .iter()
        .map(|p| {
            json!({
                "id": p.id,
                "name": p.name,
                "min": p.min,
                "max": p.max,
                "default": p.default,
                "unit": p.unit,
                "choices": p.choices,
            })
        })
        .collect();
    json!({
        "id": info.id,
        "name": info.name,
        "category": format!("{:?}", info.category),
        "format": format,
        "params": params,
    })
}

pub fn list_plugins(include_external: bool) -> Json {
    let mut out: Vec<Json> = soundcraft_dsp::plugins()
        .iter()
        .map(|info| plugin_info_json(info, "builtin"))
        .collect();

    if include_external {
        for d in soundcraft_clap_host::scan() {
            out.push(json!({
                "id": d.id,
                "name": d.name,
                "vendor": d.vendor,
                "category": format!("{:?}", d.category),
                "format": "clap",
            }));
        }
        for d in soundcraft_vst3_host::scan() {
            out.push(json!({
                "id": d.id,
                "name": d.name,
                "vendor": d.vendor,
                "category": format!("{:?}", d.category),
                "format": "vst3",
            }));
        }
        for d in soundcraft_au_host::scan() {
            out.push(json!({
                "id": d.id,
                "name": d.name,
                "vendor": d.vendor,
                "category": format!("{:?}", d.category),
                "format": "au",
            }));
        }
    }

    Json::Array(out)
}

pub fn plugin_params(plugin_id: &str) -> R<Json> {
    if let Some(info) = soundcraft_dsp::plugin_info(plugin_id) {
        return Ok(plugin_info_json(info, "builtin"));
    }
    if plugin_id.starts_with("clap:") {
        if let Some(info) = soundcraft_clap_host::plugin_info(plugin_id) {
            return Ok(plugin_info_json(info, "clap"));
        }
    }
    if plugin_id.starts_with("vst3:") {
        if let Some(info) = soundcraft_vst3_host::plugin_info(plugin_id) {
            return Ok(plugin_info_json(info, "vst3"));
        }
    }
    if plugin_id.starts_with("au:") {
        if let Some(info) = soundcraft_au_host::plugin_info(plugin_id) {
            return Ok(plugin_info_json(info, "au"));
        }
    }
    Err(format!("unknown plugin id: {plugin_id}"))
}
