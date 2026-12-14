//! Unified pixel-aligned viewport stack renderer with tiered playhead redraw.
//!
//! Stacks Time Ruler + Waveforms + MIDI overview + Spectrogram + Pitch/Power/Formant
//! + Annotation Tiers + Selection + Playhead into a single RGBA image, caching the
//! static base RGBA so playback frames only composite the playhead vertical line.

use image::{ImageBuffer, Rgba, RgbaImage};
use serde_json::Value as Json;
use soundcraft_engine::Engine;
use soundcraft_model::{ClipContent, TrackKind};

use crate::analysis::AnalysisCache;
use crate::session::R;
use crate::tiers::TierStore;

#[derive(Clone, Debug)]
pub struct ViewportOptions {
    pub start_sec: f64,
    pub end_sec: f64,
    pub width: u32,
    pub height: u32,
    pub dark: bool,
    pub show_waveform: bool,
    pub show_spectrogram: bool,
    pub show_pitch: bool,
    pub show_power: bool,
    pub show_formant: bool,
    pub show_midi: bool,
    pub show_tiers: bool,
    pub show_playhead: bool,
    pub colormap: String,
}

impl ViewportOptions {
    pub fn from_json(v: &Json, duration_secs: f64) -> Self {
        let safe_dur = if duration_secs.is_finite() && duration_secs > 0.0 {
            duration_secs
        } else {
            1.0
        };
        let start_sec = v
            .get("startSec")
            .and_then(|x| x.as_f64())
            .filter(|x| x.is_finite())
            .unwrap_or(0.0)
            .clamp(0.0, 1e9);
        let default_end = safe_dur.max(start_sec + 0.05);
        let end_sec = v
            .get("endSec")
            .and_then(|x| x.as_f64())
            .filter(|x| x.is_finite())
            .unwrap_or(default_end)
            .clamp(start_sec + 0.001, start_sec + 1e9);
        let width = v.get("width").and_then(|x| x.as_u64()).unwrap_or(960).clamp(64, 4096) as u32;
        let height = v.get("height").and_then(|x| x.as_u64()).unwrap_or(420).clamp(64, 4096) as u32;
        let dark = v.get("dark").and_then(|x| x.as_bool()).unwrap_or(true);
        let layers = v.get("layers");
        let lbool = |k: &str, def: bool| {
            layers
                .and_then(|l| l.get(k))
                .and_then(|x| x.as_bool())
                .unwrap_or(def)
        };
        Self {
            start_sec,
            end_sec,
            width,
            height,
            dark,
            show_waveform: lbool("waveform", true),
            show_spectrogram: lbool("spectrogram", false),
            show_pitch: lbool("pitch", false),
            show_power: lbool("power", false),
            show_formant: lbool("formant", false),
            show_midi: lbool("midi", true),
            show_tiers: lbool("tiers", true),
            show_playhead: v.get("showPlayhead").and_then(|x| x.as_bool()).unwrap_or(true),
            colormap: v
                .get("colormap")
                .and_then(|x| x.as_str())
                .unwrap_or("magma")
                .to_string(),
        }
    }
}

#[derive(Default)]
pub struct RenderCache {
    pub base_rgba: Option<RgbaImage>,
    pub start_sec: f64,
    pub end_sec: f64,
    pub dark: bool,
}

impl RenderCache {
    pub fn invalidate(&mut self) {
        self.base_rgba = None;
    }
}

pub fn render_viewport(
    engine: &Engine,
    tiers: &TierStore,
    analysis: &AnalysisCache,
    cache: &mut RenderCache,
    opts: &ViewportOptions,
    playhead_sec: f64,
) -> R<Vec<u8>> {
    let w = opts.width;
    let h = opts.height;
    let bg = if opts.dark {
        Rgba([18, 22, 28, 255])
    } else {
        Rgba([247, 248, 250, 255])
    };
    let mut img: RgbaImage = ImageBuffer::from_pixel(w, h, bg);

    let ruler_h = 22u32.min(h / 6);
    let tier_h = if opts.show_tiers && !tiers.tiers.is_empty() {
        36u32.min(h / 5)
    } else {
        0
    };
    let body_y0 = ruler_h;
    let body_h = h.saturating_sub(ruler_h + tier_h).max(1);

    draw_ruler(&mut img, w, ruler_h, opts.start_sec, opts.end_sec, opts.dark);

    let has_spec = opts.show_spectrogram && !analysis.spectrogram.is_empty();
    let spec_h = if has_spec {
        if opts.show_waveform {
            (body_h * 45) / 100
        } else {
            body_h
        }
    } else {
        0
    };
    let wave_h = body_h.saturating_sub(spec_h);

    // 1. Waveform + MIDI tracks
    if opts.show_waveform && wave_h > 4 {
        draw_tracks(
            &mut img,
            engine,
            body_y0,
            wave_h,
            opts.start_sec,
            opts.end_sec,
            opts.dark,
            opts.show_midi,
        );
    }

    // 2. Spectrogram + Pitch/Formant/Power overlays
    let overlay_y0 = if has_spec && spec_h > 4 { body_y0 + wave_h } else { body_y0 };
    let overlay_h = if has_spec && spec_h > 4 { spec_h } else { body_h };
    if has_spec && spec_h > 4 {
        draw_spectrogram(&mut img, analysis, overlay_y0, overlay_h, opts.start_sec, opts.end_sec, &opts.colormap);
    }
    if opts.show_pitch && !analysis.pitch_hz.is_empty() && overlay_h > 4 {
        draw_curve_overlay(
            &mut img,
            &analysis.pitch_hz,
            analysis.hop_secs,
            overlay_y0,
            overlay_h,
            opts.start_sec,
            opts.end_sec,
            50.0,
            1200.0,
            Rgba([80, 240, 255, 255]),
        );
    }
    if opts.show_formant && !analysis.formant_f1.is_empty() && overlay_h > 4 {
        draw_curve_overlay(
            &mut img,
            &analysis.formant_f1,
            analysis.hop_secs,
            overlay_y0,
            overlay_h,
            opts.start_sec,
            opts.end_sec,
            200.0,
            3500.0,
            Rgba([255, 210, 80, 255]),
        );
    }
    if opts.show_power && !analysis.rms_db.is_empty() && wave_h > 4 {
        draw_curve_overlay(
            &mut img,
            &analysis.rms_db,
            analysis.hop_secs,
            body_y0,
            wave_h,
            opts.start_sec,
            opts.end_sec,
            -72.0,
            0.0,
            Rgba([255, 160, 64, 220]),
        );
    }

    // 3. Selection highlight
    draw_selection(&mut img, engine, body_y0, body_h, opts.start_sec, opts.end_sec);

    // 4. Annotation tiers band
    if tier_h > 0 {
        draw_tiers(
            &mut img,
            tiers,
            body_y0 + body_h,
            tier_h,
            opts.start_sec,
            opts.end_sec,
            opts.dark,
        );
    }

    // Cache static base BEFORE playhead line for fast tiered playback redraw
    cache.base_rgba = Some(img.clone());
    cache.start_sec = opts.start_sec;
    cache.end_sec = opts.end_sec;
    cache.dark = opts.dark;

    if opts.show_playhead {
        draw_playhead(&mut img, playhead_sec, opts.start_sec, opts.end_sec);
    }

    encode_png(&img)
}

pub fn render_playhead_only(cache: &RenderCache, playhead_sec: f64) -> R<Vec<u8>> {
    let Some(base) = cache.base_rgba.as_ref() else {
        return Err("render cache empty; call render-viewport first".to_string());
    };
    let mut img = base.clone();
    draw_playhead(&mut img, playhead_sec, cache.start_sec, cache.end_sec);
    encode_png(&img)
}

fn encode_png(img: &RgbaImage) -> R<Vec<u8>> {
    let mut out = Vec::new();
    let encoder = image::codecs::png::PngEncoder::new(&mut out);
    image::ImageEncoder::write_image(
        encoder,
        img.as_raw(),
        img.width(),
        img.height(),
        image::ExtendedColorType::Rgba8,
    )
    .map_err(|e| format!("PNG encode failed: {e}"))?;
    Ok(out)
}

fn time_to_x(t: f64, start: f64, end: f64, w: u32) -> Option<u32> {
    if end <= start || t < start || t > end {
        return None;
    }
    let frac = (t - start) / (end - start);
    Some(((frac * f64::from(w - 1)).round() as u32).min(w - 1))
}

fn draw_ruler(img: &mut RgbaImage, w: u32, h: u32, start: f64, end: f64, dark: bool) {
    let bg = if dark {
        Rgba([28, 34, 42, 255])
    } else {
        Rgba([230, 234, 240, 255])
    };
    let tick = if dark {
        Rgba([140, 155, 175, 255])
    } else {
        Rgba([90, 100, 115, 255])
    };
    for y in 0..h {
        for x in 0..w {
            img.put_pixel(x, y, bg);
        }
    }
    if !start.is_finite() || !end.is_finite() || end <= start {
        return;
    }
    let span = (end - start).max(0.001);
    let step = nice_step(span / 10.0);
    let first = (start / step).ceil() * step;
    let mut t = first;
    let mut guard_ticks = 0usize;
    while t <= end && guard_ticks < 2000 {
        if let Some(x) = time_to_x(t, start, end, w) {
            for y in (h / 2)..h {
                img.put_pixel(x, y, tick);
            }
        }
        let next = t + step;
        if next <= t {
            break;
        }
        t = next;
        guard_ticks += 1;
    }
    for x in 0..w {
        img.put_pixel(x, h.saturating_sub(1), tick);
    }
}

fn nice_step(raw: f64) -> f64 {
    let p = 10.0_f64.powf(raw.log10().floor());
    let n = raw / p;
    let m = if n <= 1.0 {
        1.0
    } else if n <= 2.0 {
        2.0
    } else if n <= 5.0 {
        5.0
    } else {
        10.0
    };
    (m * p).max(0.001)
}

#[allow(clippy::too_many_arguments)]
fn draw_tracks(
    img: &mut RgbaImage,
    engine: &Engine,
    y0: u32,
    total_h: u32,
    start_sec: f64,
    end_sec: f64,
    dark: bool,
    show_midi: bool,
) {
    let s = engine.session();
    let sr = f64::from(s.sample_rate.hz().max(1));
    let visible: Vec<_> = s
        .tracks
        .iter()
        .filter(|t| {
            t.kind == TrackKind::Audio
                || (show_midi && matches!(t.kind, TrackKind::Midi | TrackKind::Instrument))
        })
        .collect();
    if visible.is_empty() {
        return;
    }

    let w = img.width();
    let lane_h = (total_h / visible.len() as u32).max(1);
    let grid_col = if dark {
        Rgba([42, 50, 62, 255])
    } else {
        Rgba([210, 215, 224, 255])
    };
    let wave_col = if dark {
        Rgba([78, 184, 255, 255])
    } else {
        Rgba([24, 110, 210, 255])
    };
    let midi_col = if dark {
        Rgba([140, 230, 120, 255])
    } else {
        Rgba([40, 150, 70, 255])
    };

    for (idx, track) in visible.iter().enumerate() {
        let ly0 = y0.saturating_add((idx as u32).saturating_mul(lane_h));
        if ly0 >= y0 + total_h {
            break;
        }
        let ly1 = (ly0 + lane_h).min(y0 + total_h);
        if ly1 <= ly0 + 1 {
            continue;
        }
        let mid_y = (ly0 + ly1) / 2;
        let half_h = ((ly1 - ly0) / 2).saturating_sub(1) as f32;

        // Center line & lane separator
        for x in 0..w {
            img.put_pixel(x, mid_y, grid_col);
            if ly1 > 0 {
                img.put_pixel(x, ly1 - 1, grid_col);
            }
        }

        for clip in track.clips() {
            let clip_start = clip.start as f64 / sr;
            let clip_end = (clip.start + clip.length) as f64 / sr;
            if clip_end < start_sec || clip_start > end_sec {
                continue;
            }
            match &clip.content {
                ClipContent::Audio { source, offset } => {
                    let Some(audio) = s.pool.get(*source) else {
                        continue;
                    };
                    let frames = audio.frames();
                    if frames == 0 {
                        continue;
                    }
                    let x_start = time_to_x(clip_start.max(start_sec), start_sec, end_sec, w)
                        .unwrap_or(0);
                    let x_end = time_to_x(clip_end.min(end_sec), start_sec, end_sec, w)
                        .unwrap_or(w - 1);
                    let samples_per_px = ((end_sec - start_sec) * sr / f64::from(w)).max(1.0);

                    for x in x_start..=x_end {
                        let t_sec = start_sec + (f64::from(x) / f64::from(w)) * (end_sec - start_sec);
                        let rel_sample = ((t_sec - clip_start) * sr).round() as i64 + *offset;
                        if rel_sample < 0 {
                            continue;
                        }
                        let s0 = (rel_sample as usize).min(frames.saturating_sub(1));
                        let s1 = ((rel_sample as f64 + samples_per_px).ceil() as usize).min(frames);
                        let (mut mn, mut mx) = (0.0_f32, 0.0_f32);
                        let step = ((s1.saturating_sub(s0)) / 64).max(1);
                        let ch_count = audio.buffer.channels.len().max(1);
                        let mut i = s0;
                        while i < s1 {
                            let mut sum = 0.0_f32;
                            for ch in &audio.buffer.channels {
                                sum += ch.get(i).copied().unwrap_or(0.0);
                            }
                            let v = (sum / ch_count as f32).clamp(-1.0, 1.0);
                            mn = mn.min(v);
                            mx = mx.max(v);
                            i += step;
                        }
                        let top = (mid_y as f32 - mx * half_h).clamp(ly0 as f32, (ly1 - 1) as f32) as u32;
                        let bot = (mid_y as f32 - mn * half_h).clamp(ly0 as f32, (ly1 - 1) as f32) as u32;
                        for y in top..=bot {
                            img.put_pixel(x, y, wave_col);
                        }
                    }
                }
                ClipContent::Midi { sequence } => {
                    let sec_per_tick = 60.0 / (120.0 * 960.0);
                    for note in &sequence.notes {
                        let n0 = clip_start + (note.start as f64) * sec_per_tick;
                        let n1 = n0 + (note.length.max(1) as f64) * sec_per_tick;
                        if n1 < start_sec || n0 > end_sec {
                            continue;
                        }
                        let x0 = time_to_x(n0.max(start_sec), start_sec, end_sec, w).unwrap_or(0);
                        let x1 = time_to_x(n1.min(end_sec), start_sec, end_sec, w).unwrap_or(w - 1);
                        let pitch_frac = 1.0 - (f32::from(note.pitch.clamp(24, 108) - 24) / 84.0);
                        let ny = (ly0 as f32 + pitch_frac * (ly1.saturating_sub(ly0 + 3)) as f32) as u32;
                        for x in x0..=x1 {
                            for dy in 0..3 {
                                let y = (ny + dy).min(ly1 - 1);
                                img.put_pixel(x, y, midi_col);
                            }
                        }
                    }
                }
                ClipContent::Video { .. } => {}
            }
        }
    }
}

fn draw_spectrogram(
    img: &mut RgbaImage,
    analysis: &AnalysisCache,
    y0: u32,
    h: u32,
    start_sec: f64,
    end_sec: f64,
    colormap: &str,
) {
    let cols = analysis.spectrogram.len();
    if cols == 0 || analysis.hop_secs <= 0.0 {
        return;
    }
    let w = img.width();
    for x in 0..w {
        let t = start_sec + (f64::from(x) / f64::from(w)) * (end_sec - start_sec);
        let col_idx = ((t / analysis.hop_secs).floor() as isize).clamp(0, (cols - 1) as isize) as usize;
        let bins = &analysis.spectrogram[col_idx];
        if bins.is_empty() {
            continue;
        }
        for dy in 0..h {
            let freq_frac = 1.0 - (dy as f32 / h.max(1) as f32);
            let bin = ((freq_frac * (bins.len() - 1) as f32).round() as usize).min(bins.len() - 1);
            let db = bins[bin];
            let norm = ((db + 90.0) / 90.0).clamp(0.0, 1.0);
            img.put_pixel(x, y0 + dy, color_map(norm, colormap));
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_curve_overlay(
    img: &mut RgbaImage,
    values: &[f32],
    hop_secs: f64,
    y0: u32,
    h: u32,
    start_sec: f64,
    end_sec: f64,
    min_val: f32,
    max_val: f32,
    color: Rgba<u8>,
) {
    if values.is_empty() || hop_secs <= 0.0 || max_val <= min_val {
        return;
    }
    let w = img.width();
    for x in 0..w {
        let t = start_sec + (f64::from(x) / f64::from(w)) * (end_sec - start_sec);
        let idx = ((t / hop_secs).floor() as isize).clamp(0, (values.len() - 1) as isize) as usize;
        let val = values[idx];
        if !val.is_finite() || val < min_val {
            continue;
        }
        let frac = ((val - min_val) / (max_val - min_val)).clamp(0.0, 1.0);
        let y = y0 + ((1.0 - frac) * (h.saturating_sub(1)) as f32).round() as u32;
        img.put_pixel(x, y.min(y0 + h - 1), color);
        if y > y0 {
            img.put_pixel(x, y - 1, color);
        }
    }
}

fn draw_selection(img: &mut RgbaImage, engine: &Engine, y0: u32, h: u32, start_sec: f64, end_sec: f64) {
    let s = engine.session();
    let range = s.edit.selection;
    if range.end <= range.start {
        return;
    }
    let sr = f64::from(s.sample_rate.hz().max(1));
    let s0 = range.start as f64 / sr;
    let s1 = range.end as f64 / sr;
    if s1 <= start_sec || s0 >= end_sec {
        return;
    }
    let w = img.width();
    let x0 = time_to_x(s0.max(start_sec), start_sec, end_sec, w).unwrap_or(0);
    let x1 = time_to_x(s1.min(end_sec), start_sec, end_sec, w).unwrap_or(w - 1);
    for y in y0..(y0 + h) {
        for x in x0..=x1 {
            let p = img.get_pixel(x, y).0;
            let blended = Rgba([
                ((u16::from(p[0]) * 3 + 26) / 4) as u8,
                ((u16::from(p[1]) * 3 + 115) / 4) as u8,
                ((u16::from(p[2]) * 3 + 232) / 4) as u8,
                255,
            ]);
            img.put_pixel(x, y, blended);
        }
    }
}

fn draw_tiers(
    img: &mut RgbaImage,
    tiers: &TierStore,
    y0: u32,
    h: u32,
    start_sec: f64,
    end_sec: f64,
    dark: bool,
) {
    let w = img.width();
    let bg = if dark {
        Rgba([24, 28, 36, 255])
    } else {
        Rgba([238, 241, 246, 255])
    };
    let border = Rgba([235, 175, 52, 255]);
    let fill = if dark {
        Rgba([58, 48, 28, 255])
    } else {
        Rgba([252, 236, 194, 255])
    };
    for y in y0..(y0 + h) {
        for x in 0..w {
            img.put_pixel(x, y, bg);
        }
    }
    for tier in &tiers.tiers {
        for item in &tier.items {
            let t0 = item.start_sec;
            let t1 = item.end_sec.unwrap_or(t0);
            if t1 < start_sec || t0 > end_sec {
                continue;
            }
            let x0 = time_to_x(t0.max(start_sec), start_sec, end_sec, w).unwrap_or(0);
            let x1 = time_to_x(t1.min(end_sec), start_sec, end_sec, w).unwrap_or(x0);
            for y in (y0 + 3)..(y0 + h.saturating_sub(3)) {
                for x in x0..=x1 {
                    img.put_pixel(x, y, fill);
                }
                img.put_pixel(x0, y, border);
                img.put_pixel(x1, y, border);
            }
        }
    }
}

fn draw_playhead(img: &mut RgbaImage, playhead_sec: f64, start_sec: f64, end_sec: f64) {
    let w = img.width();
    let h = img.height();
    if let Some(x) = time_to_x(playhead_sec, start_sec, end_sec, w) {
        let col = Rgba([255, 72, 72, 255]);
        for y in 0..h {
            img.put_pixel(x, y, col);
            if x + 1 < w {
                img.put_pixel(x + 1, y, col);
            }
        }
    }
}

fn color_map(t: f32, name: &str) -> Rgba<u8> {
    let v = t.clamp(0.0, 1.0);
    match name {
        "gray" | "grey" => {
            let g = (v * 255.0) as u8;
            Rgba([g, g, g, 255])
        }
        _ => {
            // Magma-inspired perceptually uniform gradient
            let r = (255.0 * (v * 1.4).min(1.0).powf(0.85)) as u8;
            let g = (255.0 * (v.powf(1.8))) as u8;
            let b = (255.0 * (0.15 + 0.85 * (1.0 - (v - 0.45).abs() * 1.8).max(0.0))) as u8;
            Rgba([r, g, b, 255])
        }
    }
}
