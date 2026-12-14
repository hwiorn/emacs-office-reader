//! Emacs dynamic module `office-reader-audio-dyn`: audio editing, analysis,
//! annotation, and multitrack mixing through the SoundCraft engine.
//!
//! Every defun is `office-reader-audio-dyn-NAME`. A document is a `user-ptr`
//! returned by `open`, `new`, or `open-raw`, one per buffer. Engine errors and
//! panics signal `rust-error` with a message.

pub mod analysis;
pub mod encode;
pub mod pcm_ffi;
pub mod playback;
pub mod plugins;
pub mod render;
pub mod session;
pub mod tiers;

use emacs::{Env, Result, Value, defun};
use serde_json::Value as Json;
use session::{AudioDoc, R, guard};

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "office-reader-audio-dyn", separator = "-")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

fn lisp_err<T>(r: R<T>) -> Result<T> {
    r.map_err(emacs::Error::msg)
}

fn with<T>(doc: &mut AudioDoc, f: impl FnOnce(&mut AudioDoc) -> R<T>) -> Result<T> {
    lisp_err(guard(|| f(doc)))
}

fn json_arg(text: &str) -> Result<Json> {
    if text.trim().is_empty() {
        return Ok(Json::Null);
    }
    serde_json::from_str(text)
        .map_err(|e| emacs::Error::msg(format!("invalid JSON parameters: {e}")))
}

fn to_text(v: &Json) -> R<String> {
    serde_json::to_string(v).map_err(|e| e.to_string())
}

fn pixels(n: i64, what: &str) -> Result<u32> {
    u32::try_from(n)
        .ok()
        .filter(|n| (1..=4096).contains(n))
        .ok_or_else(|| emacs::Error::msg(format!("invalid {what} {n} (expected 1..=4096)")))
}

fn num(env: &Env, v: Value<'_>) -> Result<f64> {
    let f: f64 = env.call("float", (v,))?.into_rust()?;
    if !f.is_finite() {
        return Err(emacs::Error::msg(format!("non-finite numeric argument: {f}")));
    }
    Ok(f)
}

/// Open an audio file (WAV, FLAC, AIFF, MP3, OGG, M4A, AAC, CAF, MP4/MOV) or `.scraft` project.
#[defun(user_ptr)]
fn open(path: String) -> Result<AudioDoc> {
    lisp_err(guard(|| AudioDoc::open(&path)))
}

/// Open a RAW PCM file with JSON options: {sampleRate, channels, sampleFormat, endian}.
#[defun(user_ptr)]
fn open_raw(path: String, options: String) -> Result<AudioDoc> {
    let opts = json_arg(&options)?;
    lisp_err(guard(|| AudioDoc::open_raw(&path, &opts)))
}

/// Create a new empty audio session with SAMPLE-RATE and CHANNELS (1 or 2).
#[defun(user_ptr)]
fn new(sample_rate: i64, channels: i64) -> Result<AudioDoc> {
    let sr = u32::try_from(sample_rate)
        .ok()
        .filter(|s| *s >= 8000)
        .ok_or_else(|| emacs::Error::msg(format!("invalid sample rate {sample_rate}")))?;
    let ch = u16::try_from(channels)
        .ok()
        .filter(|c| (1..=16).contains(c))
        .ok_or_else(|| emacs::Error::msg(format!("invalid channel count {channels}")))?;
    lisp_err(guard(|| AudioDoc::new(sr, ch)))
}

/// Return full session inspection JSON (tracks, clips, markers, tiers, selection, mixer, undo/redo, source info).
#[defun]
fn inspect(doc: &mut AudioDoc) -> Result<String> {
    with(doc, |d| to_text(&d.inspect()))
}

/// Return duration in seconds as a float.
#[defun]
fn duration(doc: &mut AudioDoc) -> Result<f64> {
    with(doc, |d| Ok(d.duration_secs()))
}

/// Return sample rate in Hz.
#[defun]
fn sample_rate(doc: &mut AudioDoc) -> Result<i64> {
    with(doc, |d| Ok(i64::from(d.sample_rate())))
}

/// Non-nil when DOC differs from its last saved state.
#[defun]
fn modified_p(doc: &mut AudioDoc) -> Result<bool> {
    with(doc, |d| Ok(d.modified()))
}

/// Non-nil when DOC was opened from a format that cannot be overwritten in-place (lossy/container).
#[defun]
fn source_read_only_p(doc: &mut AudioDoc) -> Result<bool> {
    with(doc, |d| Ok(d.source_read_only()))
}

/// Non-nil when DOC can be overwritten in-place as a flat single-track lossless file.
#[defun]
fn smart_save_flat_p(doc: &mut AudioDoc) -> Result<bool> {
    with(doc, |d| Ok(d.is_flat_lossless_source()))
}

/// Return every command spec (SoundCraft + audio-dyn extensions) as JSON array string.
#[defun]
fn commands(doc: &mut AudioDoc) -> Result<String> {
    with(doc, |d| to_text(&d.commands()))
}

/// Execute command ID with JSON PARAMS; return JSON result string.
#[defun]
fn execute(doc: &mut AudioDoc, id: String, params: String) -> Result<String> {
    let params = json_arg(&params)?;
    with(doc, |d| to_text(&d.execute(&id, params)?))
}

/// Undo one step; returns non-nil if undone.
#[defun]
fn undo(doc: &mut AudioDoc) -> Result<bool> {
    with(doc, |d| Ok(d.undo()))
}

/// Redo one step; returns non-nil if redone.
#[defun]
fn redo(doc: &mut AudioDoc) -> Result<bool> {
    with(doc, |d| Ok(d.redo()))
}

/// Return undo history labels as JSON array string (most recent first).
#[defun]
fn undo_history(doc: &mut AudioDoc) -> Result<String> {
    with(doc, |d| to_text(&d.undo_history()))
}

/// Render unified viewport stack (waveform, MIDI, spectrogram, pitch/power/formant, tiers, selection, playhead) as PNG.
/// OPTIONS is JSON: {startSec, endSec, width, height, dark, layers:{waveform,spectrogram,pitch,power,formant,midi,tiers}, colormap, showPlayhead}.
#[defun]
fn render_viewport(doc: &mut AudioDoc, options: String) -> Result<Vec<u8>> {
    let opts = json_arg(&options)?;
    with(doc, |d| d.render_viewport(&opts))
}

/// Fast tiered redraw: composite only playhead/scrub line onto cached base RGBA and return PNG.
#[defun]
fn render_playhead(doc: &mut AudioDoc) -> Result<Vec<u8>> {
    with(doc, |d| d.render_playhead())
}

/// Render full-file overview PNG fitted to WIDTH x HEIGHT.
#[defun]
fn render_overview(doc: &mut AudioDoc, width: i64, height: i64, dark: Value<'_>) -> Result<Vec<u8>> {
    let w = pixels(width, "width")?;
    let h = pixels(height, "height")?;
    let dark = dark.is_not_nil();
    with(doc, |d| d.render_overview(w, h, dark))
}

/// Start playback from FROM-SEC (nil = current playhead), optionally up to END-SEC, LOOPED non-nil.
#[defun]
fn play<'e>(
    env: &'e Env,
    doc: &mut AudioDoc,
    from_sec: Value<'e>,
    end_sec: Value<'e>,
    looped: Value<'e>,
) -> Result<bool> {
    let from = if from_sec.is_not_nil() {
        Some(num(env, from_sec)?)
    } else {
        None
    };
    let end = if end_sec.is_not_nil() {
        Some(num(env, end_sec)?)
    } else {
        None
    };
    let lp = looped.is_not_nil();
    with(doc, |d| d.play(from, end, lp))
}

/// Stop playback and recording.
#[defun]
fn stop(doc: &mut AudioDoc) -> Result<bool> {
    with(doc, |d| {
        d.stop();
        Ok(true)
    })
}

/// Seek playhead to SEC seconds.
#[defun]
fn seek<'e>(env: &'e Env, doc: &mut AudioDoc, sec: Value<'e>) -> Result<f64> {
    let s = num(env, sec)?;
    with(doc, |d| Ok(d.seek(s)))
}

/// Set playback speed multiplier (0.25..4.0).
#[defun]
fn set_speed<'e>(env: &'e Env, doc: &mut AudioDoc, speed: Value<'e>) -> Result<f64> {
    let sp = num(env, speed)?;
    with(doc, |d| Ok(d.set_speed(sp)))
}

/// Return JSON playback & live meter snapshot: {playing, recording, playheadSec, speed, peakDb, rmsDb, lufs, tracks:[...]}.
#[defun]
fn playback_state(doc: &mut AudioDoc) -> Result<String> {
    with(doc, |d| to_text(&d.playback_state()))
}

/// Start or stop recording (ARM non-nil starts, nil stops).
#[defun]
fn record(doc: &mut AudioDoc, arm: Value<'_>) -> Result<bool> {
    let on = arm.is_not_nil();
    with(doc, |d| d.set_recording(on))
}

/// Compute analysis (spectrogram, pitch, power, formant) synchronously or via JSON options and return summary JSON.
#[defun]
fn analyze(doc: &mut AudioDoc, options: String) -> Result<String> {
    let opts = json_arg(&options)?;
    with(doc, |d| to_text(&d.run_analysis(&opts)?))
}

/// Start async background analysis job via office-common::job; returns job id string.
#[defun]
fn analyze_async(doc: &mut AudioDoc, options: String) -> Result<String> {
    let opts = json_arg(&options)?;
    with(doc, |d| d.start_analysis_job(&opts))
}

/// Poll async job status JSON by JOB-ID.
#[defun]
fn job_poll(doc: &mut AudioDoc, job_id: String) -> Result<String> {
    with(doc, |d| to_text(&d.poll_job(&job_id)))
}

/// Cancel async job by JOB-ID.
#[defun]
fn job_cancel(doc: &mut AudioDoc, job_id: String) -> Result<bool> {
    with(doc, |d| Ok(d.cancel_job(&job_id)))
}

/// Snap TIME-SEC to nearest zero-crossing within WINDOW-MS on active track.
#[defun]
fn snap_zero_crossing<'e>(
    env: &'e Env,
    doc: &mut AudioDoc,
    time_sec: Value<'e>,
    window_ms: Value<'e>,
) -> Result<f64> {
    let t = num(env, time_sec)?;
    let w = if window_ms.is_not_nil() {
        num(env, window_ms)?
    } else {
        20.0
    };
    with(doc, |d| Ok(d.snap_zero_crossing(t, w)))
}

/// Manage annotation tiers: list/add/update/delete/import/export (Audacity txt, TextGrid, SRT, VTT, Org).
#[defun]
fn tiers_op(doc: &mut AudioDoc, op: String, params: String) -> Result<String> {
    let params = json_arg(&params)?;
    with(doc, |d| to_text(&d.tiers_op(&op, &params)?))
}

/// Scan and list built-in DSP + external CLAP/VST3/AU plugins with parameter schemas as JSON.
#[defun]
fn plugins_list(doc: &mut AudioDoc, include_external: Value<'_>) -> Result<String> {
    let ext = include_external.is_not_nil();
    with(doc, |d| to_text(&d.list_plugins(ext)))
}

/// Return parameter schema JSON for a single plugin ID (built-in, clap:, vst3:, au:).
#[defun]
fn plugin_params(doc: &mut AudioDoc, plugin_id: String) -> Result<String> {
    with(doc, |d| to_text(&d.plugin_params(&plugin_id)?))
}

/// Snd-style raw PCM read: return JSON {sampleRate, channels, startSample, frames, samples:[[f32...], ...]}.
#[defun]
fn read_samples(
    doc: &mut AudioDoc,
    track_index: i64,
    start_sample: i64,
    frame_count: i64,
) -> Result<String> {
    let ti = usize::try_from(track_index)
        .map_err(|_| emacs::Error::msg(format!("invalid track index {track_index}")))?;
    let start = u64::try_from(start_sample)
        .map_err(|_| emacs::Error::msg(format!("invalid start sample {start_sample}")))?;
    let len = usize::try_from(frame_count)
        .map_err(|_| emacs::Error::msg(format!("invalid frame count {frame_count}")))?;
    with(doc, |d| to_text(&d.read_samples(ti, start, len)?))
}

/// Snd-style raw PCM write: replace frames on TRACK-INDEX starting at START-SAMPLE with JSON [[f32...], ...].
/// Pushes a single undoable step onto SoundCraft's undo stack.
#[defun]
fn write_samples(
    doc: &mut AudioDoc,
    track_index: i64,
    start_sample: i64,
    channels_json: String,
    label: String,
) -> Result<String> {
    let ti = usize::try_from(track_index)
        .map_err(|_| emacs::Error::msg(format!("invalid track index {track_index}")))?;
    let start = u64::try_from(start_sample)
        .map_err(|_| emacs::Error::msg(format!("invalid start sample {start_sample}")))?;
    let data = json_arg(&channels_json)?;
    with(doc, |d| to_text(&d.write_samples(ti, start, &data, &label)?))
}

/// Save or export DOC to PATH in FORMAT (nil = infer from extension).
/// OPTIONS JSON: {bitDepth, bitrate, sampleFormat, endian, dither, normalize, range:[startSec,endSec]}.
/// COPY non-nil keeps DOC's original path and modified state.
#[defun]
fn save(
    doc: &mut AudioDoc,
    path: String,
    format: Option<String>,
    options: String,
    copy: Value<'_>,
) -> Result<String> {
    let opts = json_arg(&options)?;
    let copy = copy.is_not_nil();
    with(doc, |d| to_text(&d.save(&path, format.as_deref(), &opts, copy)?))
}

/// Headless batch processor: apply OPS JSON array to INPUT-PATH and write OUTPUT-PATH.
#[defun]
fn process_audio(input_path: String, output_path: String, ops: String) -> Result<String> {
    let ops = json_arg(&ops)?;
    lisp_err(guard(|| session::process_audio(&input_path, &output_path, &ops)))
        .and_then(|v| lisp_err(to_text(&v)))
}
