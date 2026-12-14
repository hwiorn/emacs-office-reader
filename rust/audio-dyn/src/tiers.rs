//! Multi-tier annotation and transcription store synced with SoundCraft markers.
//!
//! Supports Audacity labels (.txt), Praat (.TextGrid), SubRip (.srt), WebVTT (.vtt),
//! and Org-mode tables.

use serde::{Deserialize, Serialize};
use serde_json::{Value as Json, json};
use soundcraft_engine::Engine;
use soundcraft_model::Session;

use crate::session::R;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct TierItem {
    pub id: String,
    pub start_sec: f64,
    pub end_sec: Option<f64>,
    pub text: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct AnnotationTier {
    pub name: String,
    pub kind: String, // "region" | "instant" | "transcription"
    pub items: Vec<TierItem>,
}

#[derive(Default, Clone)]
pub struct TierStore {
    pub tiers: Vec<AnnotationTier>,
    next_id: u64,
}

impl TierStore {
    fn alloc_id(&mut self) -> String {
        let id = format!("lbl-{}", self.next_id);
        self.next_id += 1;
        id
    }

    fn ensure_tier(&mut self, name: &str, kind: &str) -> &mut AnnotationTier {
        if let Some(pos) = self.tiers.iter().position(|t| t.name == name) {
            return &mut self.tiers[pos];
        }
        self.tiers.push(AnnotationTier {
            name: name.to_string(),
            kind: kind.to_string(),
            items: Vec::new(),
        });
        self.tiers.last_mut().expect("tier pushed")
    }

    pub fn sync_from_session(&mut self, session: &Session) {
        let sr = f64::from(session.sample_rate.hz().max(1));
        if session.markers.is_empty() {
            if let Some(t) = self.tiers.iter_mut().find(|t| t.name == "Markers") {
                t.items.clear();
            }
            return;
        }
        let items: Vec<TierItem> = session
            .markers
            .iter()
            .map(|m| TierItem {
                id: format!("marker-{}", m.number),
                start_sec: m.start as f64 / sr,
                end_sec: (m.end > m.start).then(|| m.end as f64 / sr),
                text: m.name.clone(),
            })
            .collect();
        let tier = self.ensure_tier("Markers", "instant");
        tier.items = items;
    }

    pub fn to_json(&self) -> Json {
        json!(self.tiers)
    }

    pub fn handle_op(&mut self, op: &str, params: &Json, engine: &mut Engine) -> R<Json> {
        match op {
            "list" => Ok(self.to_json()),
            "add" => {
                let tier_name = params
                    .get("tier")
                    .and_then(|v| v.as_str())
                    .unwrap_or("Labels");
                let start_sec = params
                    .get("startSec")
                    .and_then(|v| v.as_f64())
                    .filter(|v| v.is_finite() && *v >= 0.0)
                    .ok_or_else(|| "tiers.add requires finite non-negative startSec".to_string())?;
                let end_sec = params
                    .get("endSec")
                    .and_then(|v| v.as_f64())
                    .filter(|v| v.is_finite() && *v >= start_sec);
                let text = params
                    .get("text")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let id = self.alloc_id();
                let kind = if end_sec.is_some() { "region" } else { "instant" };
                let item = TierItem {
                    id: id.clone(),
                    start_sec,
                    end_sec,
                    text: text.clone(),
                };
                let tier = self.ensure_tier(tier_name, kind);
                tier.items.push(item.clone());
                tier.items
                    .sort_by(|a, b| a.start_sec.total_cmp(&b.start_sec));

                // Mirror onto SoundCraft markers when adding to Markers tier
                if tier_name == "Markers" {
                    let sr = f64::from(engine.session().sample_rate.hz().max(1));
                    engine
                        .execute(
                            "markers.add",
                            &json!({
                                "name": text,
                                "at": (start_sec * sr).round() as i64
                            }),
                        )
                        .map_err(|e| format!("failed to add SoundCraft marker: {e}"))?;
                }
                Ok(json!(item))
            }
            "update" => {
                let id = params
                    .get("id")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| "tiers.update requires id".to_string())?;
                for tier in &mut self.tiers {
                    if let Some(pos) = tier.items.iter().position(|i| i.id == id) {
                        if let Some(t) = params.get("text").and_then(|v| v.as_str()) {
                            tier.items[pos].text = t.to_string();
                        }
                        if let Some(s) = params
                            .get("startSec")
                            .and_then(|v| v.as_f64())
                            .filter(|v| v.is_finite() && *v >= 0.0)
                        {
                            tier.items[pos].start_sec = s;
                        }
                        if let Some(e) = params.get("endSec") {
                            tier.items[pos].end_sec = e
                                .as_f64()
                                .filter(|v| v.is_finite() && *v >= tier.items[pos].start_sec);
                        }
                        let updated = tier.items[pos].clone();
                        tier.items
                            .sort_by(|a, b| a.start_sec.total_cmp(&b.start_sec));
                        return Ok(json!(updated));
                    }
                }
                Err(format!("label id not found: {id}"))
            }
            "delete" => {
                let id = params
                    .get("id")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| "tiers.delete requires id".to_string())?;
                let mut removed = false;
                for tier in &mut self.tiers {
                    let before = tier.items.len();
                    tier.items.retain(|i| i.id != id);
                    if tier.items.len() != before {
                        removed = true;
                    }
                }
                Ok(json!({"deleted": removed, "id": id}))
            }
            "import" => {
                let format = params
                    .get("format")
                    .and_then(|v| v.as_str())
                    .unwrap_or("audacity");
                let text = params
                    .get("content")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| "tiers.import requires content".to_string())?;
                let default_tier = params
                    .get("tier")
                    .and_then(|v| v.as_str())
                    .unwrap_or("Imported");
                let mut added = 0usize;
                if format == "org" {
                    let parsed_org = parse_org_table(text);
                    for (s, e, tier_col, label) in parsed_org {
                        let target_tier = if tier_col.is_empty() {
                            default_tier
                        } else {
                            tier_col.as_str()
                        };
                        let id = self.alloc_id();
                        let tier = self.ensure_tier(target_tier, "transcription");
                        tier.items.push(TierItem {
                            id,
                            start_sec: s,
                            end_sec: e,
                            text: label,
                        });
                        added += 1;
                    }
                    for t in &mut self.tiers {
                        t.items.sort_by(|a, b| a.start_sec.total_cmp(&b.start_sec));
                    }
                    return Ok(json!({"imported": added, "tier": default_tier}));
                }
                let parsed = match format {
                    "audacity" | "txt" => parse_audacity_labels(text),
                    "srt" => parse_srt(text),
                    "vtt" => parse_vtt(text),
                    "textgrid" | "TextGrid" => parse_textgrid(text),
                    other => return Err(format!("unsupported tier import format: {other}")),
                };
                for (s, e, label) in parsed {
                    let id = self.alloc_id();
                    let tier = self.ensure_tier(default_tier, "transcription");
                    tier.items.push(TierItem {
                        id,
                        start_sec: s,
                        end_sec: e,
                        text: label,
                    });
                    added += 1;
                }
                if let Some(t) = self.tiers.iter_mut().find(|t| t.name == default_tier) {
                    t.items.sort_by(|a, b| a.start_sec.total_cmp(&b.start_sec));
                }
                Ok(json!({"imported": added, "tier": default_tier}))
            }
            "export" | "export_org" => {
                let format = if op == "export_org" {
                    "org"
                } else {
                    params
                        .get("format")
                        .and_then(|v| v.as_str())
                        .unwrap_or("audacity")
                };
                let tier_filter = params.get("tier").and_then(|v| v.as_str());
                let items: Vec<(&str, &TierItem)> = self
                    .tiers
                    .iter()
                    .filter(|t| tier_filter.is_none() || tier_filter == Some(t.name.as_str()))
                    .flat_map(|t| t.items.iter().map(move |i| (t.name.as_str(), i)))
                    .collect();
                let content = match format {
                    "audacity" | "txt" => export_audacity_labels(&items),
                    "srt" => export_srt(&items),
                    "vtt" => export_vtt(&items),
                    "textgrid" | "TextGrid" => export_textgrid(&items),
                    "org" => export_org_table(&items),
                    other => return Err(format!("unsupported tier export format: {other}")),
                };
                Ok(json!({"format": format, "content": content, "count": items.len()}))
            }
            other => Err(format!("unknown tiers op: {other}")),
        }
    }
}

fn parse_audacity_labels(text: &str) -> Vec<(f64, Option<f64>, String)> {
    let mut out = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let cols: Vec<&str> = trimmed.split('\t').collect();
        if cols.len() >= 2 {
            if let Ok(s) = cols[0].trim().parse::<f64>() {
                let e = cols[1].trim().parse::<f64>().ok().filter(|v| *v > s);
                let lbl = cols.get(2).map(|x| x.trim()).unwrap_or("").to_string();
                out.push((s, e, lbl));
            }
        }
    }
    out
}

fn export_audacity_labels(items: &[(&str, &TierItem)]) -> String {
    let mut s = String::new();
    for (_, it) in items {
        let end = it.end_sec.unwrap_or(it.start_sec);
        s.push_str(&format!("{:.6}\t{:.6}\t{}\n", it.start_sec, end, it.text));
    }
    s
}

fn fmt_srt_time(sec: f64, sep: char) -> String {
    let total_ms = (sec.max(0.0) * 1000.0).round() as u64;
    let h = total_ms / 3_600_000;
    let m = (total_ms % 3_600_000) / 60_000;
    let s = (total_ms % 60_000) / 1000;
    let ms = total_ms % 1000;
    format!("{h:02}:{m:02}:{s:02}{sep}{ms:03}")
}

fn parse_hms_time(s: &str) -> Option<f64> {
    let norm = s.trim().replace(',', ".");
    let parts: Vec<&str> = norm.split(':').collect();
    match parts.len() {
        3 => {
            let h: f64 = parts[0].parse().ok()?;
            let m: f64 = parts[1].parse().ok()?;
            let sec: f64 = parts[2].parse().ok()?;
            Some(h * 3600.0 + m * 60.0 + sec)
        }
        2 => {
            let m: f64 = parts[0].parse().ok()?;
            let sec: f64 = parts[1].parse().ok()?;
            Some(m * 60.0 + sec)
        }
        _ => norm.parse().ok(),
    }
}

fn parse_srt(text: &str) -> Vec<(f64, Option<f64>, String)> {
    let mut out = Vec::new();
    let lines: Vec<&str> = text.lines().collect();
    let mut i = 0;
    while i < lines.len() {
        if let Some((a, b)) = lines[i].split_once("-->") {
            if let (Some(s), Some(e)) = (parse_hms_time(a), parse_hms_time(b)) {
                i += 1;
                let mut body = Vec::new();
                while i < lines.len() && !lines[i].trim().is_empty() {
                    body.push(lines[i].trim());
                    i += 1;
                }
                out.push((s, Some(e), body.join(" ")));
                continue;
            }
        }
        i += 1;
    }
    out
}

fn parse_vtt(text: &str) -> Vec<(f64, Option<f64>, String)> {
    parse_srt(text)
}

fn export_srt(items: &[(&str, &TierItem)]) -> String {
    let mut s = String::new();
    for (idx, (_, it)) in items.iter().enumerate() {
        let end = it.end_sec.unwrap_or(it.start_sec + 1.0);
        s.push_str(&format!(
            "{}\n{} --> {}\n{}\n\n",
            idx + 1,
            fmt_srt_time(it.start_sec, ','),
            fmt_srt_time(end, ','),
            it.text
        ));
    }
    s
}

fn export_vtt(items: &[(&str, &TierItem)]) -> String {
    let mut s = String::from("WEBVTT\n\n");
    for (_, it) in items {
        let end = it.end_sec.unwrap_or(it.start_sec + 1.0);
        s.push_str(&format!(
            "{} --> {}\n{}\n\n",
            fmt_srt_time(it.start_sec, '.'),
            fmt_srt_time(end, '.'),
            it.text
        ));
    }
    s
}

fn parse_textgrid(text: &str) -> Vec<(f64, Option<f64>, String)> {
    let mut out = Vec::new();
    let (mut xmin, mut xmax) = (None, None);
    for line in text.lines() {
        let t = line.trim();
        if let Some(rest) = t.strip_prefix("xmin =") {
            xmin = rest.trim().parse::<f64>().ok();
        } else if let Some(rest) = t.strip_prefix("xmax =") {
            xmax = rest.trim().parse::<f64>().ok();
        } else if let Some(rest) = t.strip_prefix("text =") {
            let lbl = rest.trim().trim_matches('"').to_string();
            if let (Some(s), Some(e)) = (xmin.take(), xmax.take()) {
                if !lbl.is_empty() {
                    out.push((s, Some(e), lbl));
                }
            }
        }
    }
    out
}

fn export_textgrid(items: &[(&str, &TierItem)]) -> String {
    let xmax = items
        .iter()
        .map(|(_, i)| i.end_sec.unwrap_or(i.start_sec))
        .fold(0.0_f64, f64::max);
    let mut s = format!(
        "File type = \"ooTextFile\"\nObject class = \"TextGrid\"\n\nxmin = 0\nxmax = {xmax:.6}\ntiers? <exists>\nsize = 1\nitem []:\n    item [1]:\n        class = \"IntervalTier\"\n        name = \"Labels\"\n        xmin = 0\n        xmax = {xmax:.6}\n        intervals: size = {}\n",
        items.len()
    );
    for (idx, (_, it)) in items.iter().enumerate() {
        let end = it.end_sec.unwrap_or(it.start_sec);
        let escaped = it.text.replace('"', "\"\"");
        s.push_str(&format!(
            "        intervals [{}]:\n            xmin = {:.6}\n            xmax = {:.6}\n            text = \"{}\"\n",
            idx + 1,
            it.start_sec,
            end,
            escaped
        ));
    }
    s
}

fn parse_org_table(text: &str) -> Vec<(f64, Option<f64>, String, String)> {
    let mut out = Vec::new();
    for line in text.lines() {
        let t = line.trim();
        if !t.starts_with('|') || t.starts_with("|-") {
            continue;
        }
        let cols: Vec<&str> = t.split('|').map(|c| c.trim()).filter(|c| !c.is_empty()).collect();
        if cols.len() >= 4 {
            if let Some(s) = parse_hms_time(cols[0]).filter(|v| v.is_finite() && *v >= 0.0) {
                let e = parse_hms_time(cols[1]).filter(|v| v.is_finite() && *v >= s);
                let tier = cols[2].to_string();
                let lbl = cols[3].replace("\\vert", "|");
                out.push((s, e, tier, lbl));
            }
        } else if cols.len() == 3 {
            if let Some(s) = parse_hms_time(cols[0]).filter(|v| v.is_finite() && *v >= 0.0) {
                let e = parse_hms_time(cols[1]).filter(|v| v.is_finite() && *v >= s);
                let lbl = cols[2].replace("\\vert", "|");
                out.push((s, e, String::new(), lbl));
            }
        }
    }
    out
}

fn export_org_table(items: &[(&str, &TierItem)]) -> String {
    let mut s = String::from("| Start | End | Tier | Text |\n|-------+-----+------+------|\n");
    for (tier, it) in items {
        let end = it.end_sec.unwrap_or(it.start_sec);
        s.push_str(&format!(
            "| {:.3} | {:.3} | {} | {} |\n",
            it.start_sec,
            end,
            tier,
            it.text.replace('|', "\\vert")
        ));
    }
    s
}
