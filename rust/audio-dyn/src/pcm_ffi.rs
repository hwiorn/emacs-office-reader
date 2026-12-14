//! Snd-style raw PCM sample FFI: read and write `f32` channel slices from Elisp
//! as single undoable steps on SoundCraft's copy-on-write session.

use std::sync::Arc;

use craft_audio::AudioBuffer;
use serde_json::{Value as Json, json};
use soundcraft_engine::Engine;
use soundcraft_model::{ClipContent, SourceAudio, TrackKind};

use crate::session::R;

const MAX_FFI_FRAMES: usize = 10_000_000;

pub fn read_samples(engine: &Engine, track_index: usize, start: u64, len: usize) -> R<Json> {
    if len > MAX_FFI_FRAMES {
        return Err(format!(
            "read-samples frame_count {len} exceeds maximum {MAX_FFI_FRAMES}"
        ));
    }
    let s = engine.session();
    let audio_tracks: Vec<_> = s
        .tracks
        .iter()
        .filter(|t| t.kind == TrackKind::Audio)
        .collect();
    let track = audio_tracks
        .get(track_index)
        .ok_or_else(|| format!("audio track index {track_index} out of range"))?;

    let start_i64 = i64::try_from(start).unwrap_or(i64::MAX);
    let clips = track.clips();
    let clip = clips
        .iter()
        .find(|c| start_i64 >= c.start && start_i64 < c.start.saturating_add(c.length))
        .ok_or_else(|| format!("no audio clip at sample {start} on track {track_index}"))?;
    let ClipContent::Audio { source, offset } = &clip.content else {
        return Err("track clip is not audio".to_string());
    };
    let audio = s
        .pool
        .get(*source)
        .ok_or_else(|| "audio source data not loaded".to_string())?;

    let ch_count = audio.buffer.channels.len();
    let total = audio.frames();
    let local_start = start_i64.saturating_sub(clip.start).max(0) as usize;
    let clip_rem = clip.length.saturating_sub(start_i64.saturating_sub(clip.start)).max(0) as usize;
    if len > clip_rem {
        return Err(format!(
            "selection length {len} crosses clip boundary ({clip_rem} samples remaining)"
        ));
    }
    let src_start = local_start
        .checked_add((*offset).max(0) as usize)
        .ok_or_else(|| "sample offset overflow".to_string())?;
    let actual_len = len.min(total.saturating_sub(src_start));

    let mut channels = Vec::with_capacity(ch_count);
    for ch in &audio.buffer.channels {
        let end = (src_start + actual_len).min(ch.len());
        let slice = if src_start < end {
            ch[src_start..end].to_vec()
        } else {
            Vec::new()
        };
        channels.push(slice);
    }

    Ok(json!({
        "sampleRate": s.sample_rate.hz(),
        "channels": ch_count,
        "startSample": start,
        "frames": actual_len,
        "samples": channels,
    }))
}

pub fn write_samples(
    engine: &mut Engine,
    track_index: usize,
    start: u64,
    data: &Json,
    label: &str,
) -> R<Json> {
    let ch_arrays = data
        .as_array()
        .ok_or_else(|| "write-samples expects JSON array of channel float arrays".to_string())?;
    if ch_arrays.is_empty() {
        return Err("write-samples received empty channel array".to_string());
    }
    let mut parsed: Vec<Vec<f32>> = Vec::with_capacity(ch_arrays.len());
    for arr in ch_arrays {
        let vals = arr
            .as_array()
            .ok_or_else(|| "write-samples channel entry must be an array".to_string())?;
        if vals.len() > MAX_FFI_FRAMES {
            return Err(format!(
                "write-samples frame count {} exceeds maximum {MAX_FFI_FRAMES}",
                vals.len()
            ));
        }
        let mut ch = Vec::with_capacity(vals.len());
        for v in vals {
            let f = v
                .as_f64()
                .filter(|x| x.is_finite())
                .ok_or_else(|| "write-samples encountered non-numeric or non-finite sample".to_string())?;
            ch.push(f as f32);
        }
        parsed.push(ch);
    }
    let write_len = parsed[0].len();

    let prev = engine.session_arc();
    let mut next = (*prev).clone();

    let audio_track_pos = next
        .tracks
        .iter()
        .enumerate()
        .filter(|(_, t)| t.kind == TrackKind::Audio)
        .nth(track_index)
        .map(|(idx, _)| idx)
        .ok_or_else(|| format!("audio track index {track_index} out of range"))?;

    let start_i64 = i64::try_from(start).unwrap_or(i64::MAX);
    let (clip_idx, clip_pos, clip_len, source_id, clip_offset) = {
        let clips = next.tracks[audio_track_pos].clips();
        let idx = clips
            .iter()
            .position(|c| start_i64 >= c.start && start_i64 < c.start.saturating_add(c.length))
            .ok_or_else(|| format!("no audio clip at sample {start} on track {track_index}"))?;
        let clip = clips
            .get(idx)
            .ok_or_else(|| format!("audio track {track_index} has no clips"))?;
        match &clip.content {
            ClipContent::Audio { source, offset } => {
                (idx, clip.start, clip.length, *source, (*offset).max(0) as usize)
            }
            _ => return Err("track clip is not audio".to_string()),
        }
    };
    let clip_rem = clip_len.saturating_sub(start_i64.saturating_sub(clip_pos)).max(0) as usize;
    if write_len > clip_rem {
        return Err(format!(
            "selection length {write_len} crosses clip boundary ({clip_rem} samples remaining)"
        ));
    }

    let old_audio = next
        .pool
        .get(source_id)
        .ok_or_else(|| "audio source data not loaded".to_string())?;
    let total_frames = old_audio.frames();
    let local_start = start_i64.saturating_sub(clip_pos).max(0) as usize;
    let dst_start = local_start
        .checked_add(clip_offset)
        .ok_or_else(|| "write-samples offset overflow".to_string())?;
    let end_frame = dst_start.saturating_add(write_len).min(total_frames);

    let mut new_channels: Vec<Vec<f32>> = old_audio
        .buffer
        .channels
        .iter()
        .enumerate()
        .map(|(c, old_ch)| {
            let mut v = old_ch.clone();
            if let Some(src_ch) = parsed.get(c).or_else(|| parsed.first()) {
                for (k, frame_idx) in (dst_start..end_frame).enumerate() {
                    if let Some(&val) = src_ch.get(k) {
                        if frame_idx < v.len() {
                            v[frame_idx] = val.clamp(-1.0, 1.0);
                        }
                    }
                }
            }
            v
        })
        .collect();

    let new_buf = AudioBuffer {
        sample_rate: next.sample_rate.hz(),
        channels: std::mem::take(&mut new_channels),
    };
    // Clone-on-write when multiple clips share `source_id`.
    let shared_count = next.clips_using(source_id).count();
    if shared_count > 1 {
        let next_raw = next
            .sources
            .iter()
            .map(|s| s.id.0)
            .max()
            .unwrap_or(0)
            .saturating_add(1);
        let new_id = soundcraft_model::SourceId(next_raw);
        if let Some(meta) = next.sources.iter().find(|s| s.id == source_id).cloned() {
            let mut cloned = meta;
            cloned.id = new_id;
            next.sources.push(cloned);
        }
        next.pool.insert(new_id, Arc::new(SourceAudio::new(new_buf)));
        if let Some(pl) = next.tracks[audio_track_pos].playlist_mut() {
            if let Some(clip) = pl.clips.iter_mut().nth(clip_idx) {
                if let ClipContent::Audio { ref mut source, .. } = clip.content {
                    *source = new_id;
                }
            }
        }
    } else {
        next.pool
            .insert(source_id, Arc::new(SourceAudio::new(new_buf)));
    }

    let step_label = if label.trim().is_empty() {
        "Elisp PCM Edit"
    } else {
        label
    };
    *engine.session_mut() = next;
    engine.push_undo(step_label, prev);

    Ok(json!({
        "writtenFrames": end_frame.saturating_sub(dst_start),
        "startSample": start,
        "label": step_label,
    }))
}
