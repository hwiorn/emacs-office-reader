//! Session wrapper bridging SoundCraft Engine, Playback, Analysis, Tiers, Render, and Encode.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use serde_json::{Value as Json, json};
use soundcraft_engine::{Engine, inspect};
use soundcraft_model::{ChannelFormat, Session, TrackKind};
use soundcraft_time::SampleRate;

use crate::analysis::{AnalysisCache, AnalysisParams};
use crate::encode::{RawPcmSpec, SourceKind};
use crate::playback::PlaybackController;
use crate::render::{RenderCache, ViewportOptions};
use crate::tiers::TierStore;

pub type R<T> = std::result::Result<T, String>;

const MAX_OPEN_FILE_BYTES: u64 = 512 * 1024 * 1024;

fn sniff_sample_rate(bytes: &[u8]) -> Option<u32> {
    if bytes.len() >= 28 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE" {
        let sr = u32::from_le_bytes([bytes[24], bytes[25], bytes[26], bytes[27]]);
        if (8000..=768_000).contains(&sr) {
            return Some(sr);
        }
    }
    if bytes.len() >= 22 && &bytes[0..4] == b"fLaC" {
        let sr = ((u32::from(bytes[18]) << 12)
            | (u32::from(bytes[19]) << 4)
            | (u32::from(bytes[20]) >> 4))
            & 0x000F_FFFF;
        if (8000..=768_000).contains(&sr) {
            return Some(sr);
        }
    }
    None
}

pub fn guard<T>(f: impl FnOnce() -> R<T>) -> R<T> {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(f)) {
        Ok(r) => r,
        Err(p) => {
            let msg = if let Some(s) = p.downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = p.downcast_ref::<String>() {
                s.clone()
            } else {
                "unexpected panic in audio-dyn".to_string()
            };
            Err(msg)
        }
    }
}

pub struct AsyncJobState {
    pub status: String,
    pub progress: f32,
    pub result: Option<Json>,
    pub error: Option<String>,
    pub cancel_flag: Arc<AtomicBool>,
}

pub struct AudioDoc {
    pub engine: Engine,
    pub source_path: Option<PathBuf>,
    pub source_kind: SourceKind,
    pub raw_spec: Option<RawPcmSpec>,
    pub playback: PlaybackController,
    pub render_cache: RenderCache,
    pub analysis: Arc<Mutex<AnalysisCache>>,
    pub tiers: TierStore,
    pub jobs: Arc<Mutex<HashMap<String, AsyncJobState>>>,
    next_job_seq: u64,
}

impl Drop for AudioDoc {
    fn drop(&mut self) {
        if let Ok(map) = self.jobs.lock() {
            for st in map.values() {
                st.cancel_flag.store(true, Ordering::Relaxed);
            }
        }
    }
}

impl AudioDoc {
    pub fn open(path: &str) -> R<Self> {
        let p = PathBuf::from(path);
        let meta = std::fs::metadata(&p)
            .map_err(|_| format!("audio file does not exist: {path}"))?;
        if meta.len() > MAX_OPEN_FILE_BYTES {
            return Err(format!(
                "audio file exceeds 512 MiB limit ({} bytes): {path}",
                meta.len()
            ));
        }
        let ext = p
            .extension()
            .and_then(|s| s.to_str())
            .map(|s| s.to_ascii_lowercase())
            .unwrap_or_default();

        let mut engine = Engine::default();
        let source_kind = SourceKind::from_ext(&ext);

        if ext == "scraft" {
            let bytes = std::fs::read(&p).map_err(|e| format!("failed to read {path}: {e}"))?;
            soundcraft_engine::io::open_session_bytes(&mut engine, path, &bytes)
                .map_err(|e| format!("failed to open .scraft session: {e}"))?;
            engine.path = Some(path.to_string());
            engine.mark_clean();
        } else {
            let bytes = std::fs::read(&p).map_err(|e| format!("failed to read {path}: {e}"))?;
            if let Some(native_sr) = sniff_sample_rate(&bytes) {
                if let Ok(sr) = SampleRate::new(native_sr) {
                    engine.session_mut().sample_rate = sr;
                }
            }
            let name = p
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or("audio")
                .to_string();
            soundcraft_engine::io::import_audio_bytes(
                &mut engine,
                &name,
                &bytes,
                Some(path),
                None,
                0,
            )
            .map_err(|e| format!("failed to import audio {path}: {e}"))?;
            engine.path = Some(path.to_string());
            engine.mark_clean();
        }

        let mut doc = Self::from_engine(engine, Some(p), source_kind, None);
        doc.tiers.sync_from_session(doc.engine.session());
        Ok(doc)
    }

    pub fn open_raw(path: &str, opts: &Json) -> R<Self> {
        let p = PathBuf::from(path);
        let meta = std::fs::metadata(&p)
            .map_err(|_| format!("raw audio file does not exist: {path}"))?;
        if meta.len() > MAX_OPEN_FILE_BYTES {
            return Err(format!(
                "raw audio file exceeds 512 MiB limit ({} bytes): {path}",
                meta.len()
            ));
        }
        let spec = RawPcmSpec::from_json(opts);
        let sr = SampleRate::new(spec.sample_rate)
            .map_err(|e| format!("invalid raw sample rate {}: {e}", spec.sample_rate))?;
        let bytes = std::fs::read(&p).map_err(|e| format!("failed to read {path}: {e}"))?;
        let wav_bytes = crate::encode::raw_pcm_to_wav_bytes(&bytes, &spec)?;
        let mut engine = Engine::default();
        engine.session_mut().sample_rate = sr;
        let name = p
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("raw.pcm")
            .to_string();
        soundcraft_engine::io::import_audio_bytes(
            &mut engine,
            &name,
            &wav_bytes,
            Some(path),
            None,
            0,
        )
        .map_err(|e| format!("failed to import raw PCM {path}: {e}"))?;
        engine.path = Some(path.to_string());
        engine.mark_clean();

        let mut doc = Self::from_engine(engine, Some(p), SourceKind::RawPcm, Some(spec));
        doc.tiers.sync_from_session(doc.engine.session());
        Ok(doc)
    }

    pub fn new(sample_rate: u32, channels: u16) -> R<Self> {
        let mut sess = Session::default();
        sess.sample_rate = SampleRate::new(sample_rate).unwrap_or_default();
        let mut engine = Engine::new(sess);
        let fmt = if channels <= 1 {
            ChannelFormat::Mono
        } else {
            ChannelFormat::Stereo
        };
        let _ = engine.execute(
            "track.new",
            &json!({
                "kind": "audio",
                "format": format!("{fmt:?}").to_lowercase(),
                "name": "Track 1"
            }),
        );
        engine.mark_clean();
        Ok(Self::from_engine(engine, None, SourceKind::Scraft, None))
    }

    fn from_engine(
        engine: Engine,
        source_path: Option<PathBuf>,
        source_kind: SourceKind,
        raw_spec: Option<RawPcmSpec>,
    ) -> Self {
        Self {
            engine,
            source_path,
            source_kind,
            raw_spec,
            playback: PlaybackController::new(),
            render_cache: RenderCache::default(),
            analysis: Arc::new(Mutex::new(AnalysisCache::default())),
            tiers: TierStore::default(),
            jobs: Arc::new(Mutex::new(HashMap::new())),
            next_job_seq: 1,
        }
    }

    pub fn sample_rate(&self) -> u32 {
        self.engine.session().sample_rate.hz().max(1)
    }

    pub fn duration_samples(&self) -> u64 {
        self.engine.session().content_end().max(0) as u64
    }

    pub fn duration_secs(&self) -> f64 {
        self.duration_samples() as f64 / f64::from(self.sample_rate())
    }

    pub fn modified(&self) -> bool {
        self.engine.is_dirty()
    }

    pub fn source_read_only(&self) -> bool {
        matches!(self.source_kind, SourceKind::LossyOrContainer)
    }

    /// True only when opened from a plain lossless file and still a flat single-track audio
    /// file with no extra tracks, inserts, sends, mixer changes, fades, markers, or tiers.
    pub fn is_flat_lossless_source(&self) -> bool {
        if !matches!(self.source_kind, SourceKind::LosslessAudio | SourceKind::RawPcm) {
            return false;
        }
        let s = self.engine.session();
        if !s.markers.is_empty() || self.tiers.tiers.iter().any(|t| !t.items.is_empty()) {
            return false;
        }
        let mut audio_tracks = Vec::new();
        for t in &s.tracks {
            match t.kind {
                TrackKind::Audio => audio_tracks.push(t),
                TrackKind::Master => {
                    if t.mixer.inserts.iter().any(|slot| slot.is_some())
                        || t.mixer.volume_db.abs() > 1e-4
                    {
                        return false;
                    }
                }
                _ => return false,
            }
        }
        if audio_tracks.len() != 1 {
            return false;
        }
        let t = audio_tracks[0];
        let has_inserts = t.mixer.inserts.iter().any(|slot| slot.is_some());
        let has_sends = t.mixer.sends.iter().any(|slot| slot.is_some());
        let mixer_changed =
            t.mixer.volume_db.abs() > 1e-4 || t.mixer.mute || t.mixer.solo;
        let clips = t.clips();
        let multi_or_faded = clips.len() > 1
            || clips
                .iter()
                .any(|c| c.fade_in.len > 0 || c.fade_out.len > 0);
        !(has_inserts || has_sends || mixer_changed || multi_or_faded)
    }

    pub fn inspect(&self) -> Json {
        let mut base = inspect::session(&self.engine, true);
        if let Some(obj) = base.as_object_mut() {
            obj.insert("durationSec".into(), json!(self.duration_secs()));
            obj.insert("sourceKind".into(), json!(self.source_kind.as_str()));
            obj.insert("sourceReadOnly".into(), json!(self.source_read_only()));
            obj.insert("flatLossless".into(), json!(self.is_flat_lossless_source()));
            obj.insert("canUndo".into(), json!(self.engine.can_undo()));
            obj.insert("canRedo".into(), json!(self.engine.can_redo()));
            obj.insert("tiers".into(), self.tiers.to_json());
            if let Ok(a) = self.analysis.lock() {
                obj.insert("analysisReady".into(), a.summary_json());
            }
        }
        base
    }

    pub fn commands(&self) -> Json {
        let mut list: Vec<Json> = soundcraft_engine::command_specs()
            .iter()
            .map(|spec| {
                let info = spec.info(&self.engine);
                json!({
                    "id": spec.id,
                    "label": spec.label,
                    "menu": spec.menu,
                    "shortcut": spec.shortcut,
                    "params": spec.params,
                    "enabled": info.enabled,
                })
            })
            .collect();

        // Append audio-dyn extension commands (avoiding duplicates with soundcraft_engine).
        let extra = [
            ("analysis.spectrogram", "Compute Spectrogram", "Analysis", true),
            ("analysis.pitch", "Compute Pitch Contour (F0)", "Analysis", true),
            ("analysis.power", "Compute Power / LUFS Curve", "Analysis", true),
            ("analysis.formant", "Compute Formant Tracks", "Analysis", true),
            ("tiers.add", "Add Label / Region", "Labels", true),
            ("tiers.export_org", "Export Labels to Org Table", "Labels", true),
            ("transport.loop", "Toggle Loop Playback", "Transport", true),
            ("plugins.scan", "Scan CLAP/VST3/AU Plugins", "Plugins", true),
            ("pcm.zero_crossing", "Snap to Zero Crossing", "Edit", true),
        ];
        for (id, label, menu, enabled) in extra {
            list.push(json!({
                "id": id,
                "label": label,
                "menu": [menu],
                "shortcut": null,
                "params": null,
                "enabled": enabled,
            }));
        }
        Json::Array(list)
    }

    pub fn execute(&mut self, id: &str, params: Json) -> R<Json> {
        let res = match id {
            "analysis.spectrogram" | "analysis.pitch" | "analysis.power" | "analysis.formant" => {
                self.run_analysis(&params)?
            }
            "plugins.scan" => self.list_plugins(true),
            "tiers.add" => self.tiers_op("add", &params)?,
            "tiers.export_org" => self.tiers_op("export_org", &params)?,
            "transport.play" => {
                let st = self.playback_state();
                if st["playing"].as_bool() == Some(true) {
                    self.stop();
                    json!({"playing": false})
                } else {
                    self.play(None, None, false)?;
                    json!({"playing": true})
                }
            }
            "transport.loop" => {
                let on = params.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                if on {
                    self.play(None, None, true)?;
                } else {
                    self.stop();
                }
                json!({"loop": on})
            }
            "pcm.zero_crossing" => {
                let t = params
                    .get("timeSec")
                    .and_then(|v| v.as_f64())
                    .unwrap_or_else(|| self.playback.playhead_secs(self.sample_rate()));
                let win = params.get("windowMs").and_then(|v| v.as_f64()).unwrap_or(20.0);
                let snapped = self.snap_zero_crossing(t, win);
                self.seek(snapped);
                json!({"timeSec": snapped})
            }
            _ => self
                .engine
                .execute(id, &params)
                .map_err(|e| format!("command `{id}` failed: {e}"))?,
        };
        self.playback.sync_session(self.engine.session_arc());
        self.render_cache.invalidate();
        self.tiers.sync_from_session(self.engine.session());
        Ok(res)
    }

    pub fn undo(&mut self) -> bool {
        let ok = self.engine.undo();
        if ok {
            self.playback.sync_session(self.engine.session_arc());
            self.render_cache.invalidate();
            self.tiers.sync_from_session(self.engine.session());
        }
        ok
    }

    pub fn redo(&mut self) -> bool {
        let ok = self.engine.redo();
        if ok {
            self.playback.sync_session(self.engine.session_arc());
            self.render_cache.invalidate();
            self.tiers.sync_from_session(self.engine.session());
        }
        ok
    }

    pub fn undo_history(&self) -> Json {
        let labels: Vec<String> = self
            .engine
            .undo_history()
            .into_iter()
            .map(|s| s.to_string())
            .collect();
        json!(labels)
    }

    pub fn render_viewport(&mut self, opts: &Json) -> R<Vec<u8>> {
        let vo = ViewportOptions::from_json(opts, self.duration_secs());
        let playhead_sec = self.playback.playhead_secs(self.sample_rate());
        let analysis_guard = self.analysis.lock().map_err(|_| "analysis lock poisoned")?;
        crate::render::render_viewport(
            &self.engine,
            &self.tiers,
            &analysis_guard,
            &mut self.render_cache,
            &vo,
            playhead_sec,
        )
    }

    pub fn render_playhead(&mut self) -> R<Vec<u8>> {
        let playhead_sec = self.playback.playhead_secs(self.sample_rate());
        crate::render::render_playhead_only(&self.render_cache, playhead_sec)
    }

    pub fn render_overview(&mut self, width: u32, height: u32, dark: bool) -> R<Vec<u8>> {
        let vo = ViewportOptions {
            start_sec: 0.0,
            end_sec: self.duration_secs().max(0.01),
            width,
            height,
            dark,
            show_waveform: true,
            show_spectrogram: false,
            show_pitch: false,
            show_power: false,
            show_formant: false,
            show_midi: true,
            show_tiers: true,
            show_playhead: false,
            colormap: "magma".to_string(),
        };
        let analysis_guard = self.analysis.lock().map_err(|_| "analysis lock poisoned")?;
        let mut scratch = RenderCache::default();
        crate::render::render_viewport(
            &self.engine,
            &self.tiers,
            &analysis_guard,
            &mut scratch,
            &vo,
            0.0,
        )
    }

    pub fn play(&mut self, from_sec: Option<f64>, end_sec: Option<f64>, looped: bool) -> R<bool> {
        let sr = self.sample_rate();
        self.playback
            .play(self.engine.session_arc(), sr, from_sec, end_sec, looped)
    }

    pub fn stop(&mut self) {
        self.playback.stop();
    }

    pub fn seek(&mut self, sec: f64) -> f64 {
        let clamped = sec.clamp(0.0, self.duration_secs());
        self.playback.seek(clamped, self.sample_rate());
        clamped
    }

    pub fn set_speed(&mut self, speed: f64) -> f64 {
        self.playback.set_speed(speed)
    }

    pub fn set_recording(&mut self, on: bool) -> R<bool> {
        self.playback.set_recording(self.engine.session_arc(), on)
    }

    pub fn playback_state(&mut self) -> Json {
        self.playback.state_json(self.sample_rate())
    }

    pub fn run_analysis(&mut self, opts: &Json) -> R<Json> {
        let params = AnalysisParams::from_json(opts);
        let (mono, sr) = crate::analysis::render_mono_mix(&self.engine)?;
        let result = crate::analysis::compute_all(&mono, sr, &params, None);
        let summary = result.summary_json();
        if let Ok(mut cache) = self.analysis.lock() {
            *cache = result;
        }
        self.render_cache.invalidate();
        Ok(summary)
    }

    pub fn start_analysis_job(&mut self, opts: &Json) -> R<String> {
        let params = AnalysisParams::from_json(opts);
        let (mono, sr) = crate::analysis::render_mono_mix(&self.engine)?;
        let job_id = format!("audio-analysis-{}", self.next_job_seq);
        self.next_job_seq += 1;
        let cancel_flag = Arc::new(AtomicBool::new(false));

        {
            let mut map = self.jobs.lock().map_err(|_| "jobs lock poisoned")?;
            if map.len() > 16 {
                map.retain(|_, v| v.status == "running");
            }
            map.insert(
                job_id.clone(),
                AsyncJobState {
                    status: "running".to_string(),
                    progress: 0.0,
                    result: None,
                    error: None,
                    cancel_flag: Arc::clone(&cancel_flag),
                },
            );
        }

        let jobs_arc = Arc::clone(&self.jobs);
        let cache_arc = Arc::clone(&self.analysis);
        let id_clone = job_id.clone();

        std::thread::spawn(move || {
            let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                crate::analysis::compute_all(&mono, sr, &params, Some(&cancel_flag))
            }));
            match outcome {
                Ok(computed) => {
                    if cancel_flag.load(Ordering::Relaxed) {
                        return;
                    }
                    let summary = computed.summary_json();
                    if let Ok(mut cache) = cache_arc.lock() {
                        *cache = computed;
                    }
                    if let Ok(mut map) = jobs_arc.lock() {
                        if let Some(st) = map.get_mut(&id_clone) {
                            if !st.cancel_flag.load(Ordering::Relaxed) {
                                st.status = "done".to_string();
                                st.progress = 1.0;
                                st.result = Some(summary);
                            }
                        }
                    }
                }
                Err(_) => {
                    if let Ok(mut map) = jobs_arc.lock() {
                        if let Some(st) = map.get_mut(&id_clone) {
                            st.status = "error".to_string();
                            st.error = Some("analysis worker panicked".to_string());
                        }
                    }
                }
            }
        });

        Ok(job_id)
    }

    pub fn poll_job(&mut self, job_id: &str) -> Json {
        if let Ok(map) = self.jobs.lock() {
            if let Some(st) = map.get(job_id) {
                if st.status == "done" {
                    self.render_cache.invalidate();
                }
                return json!({
                    "id": job_id,
                    "status": st.status,
                    "progress": st.progress,
                    "result": st.result,
                    "error": st.error,
                });
            }
        }
        json!({"id": job_id, "status": "unknown"})
    }

    pub fn cancel_job(&self, job_id: &str) -> bool {
        if let Ok(mut map) = self.jobs.lock() {
            if let Some(st) = map.get_mut(job_id) {
                st.cancel_flag.store(true, Ordering::Relaxed);
                st.status = "cancelled".to_string();
                return true;
            }
        }
        false
    }

    pub fn snap_zero_crossing(&self, time_sec: f64, window_ms: f64) -> f64 {
        let sr = self.sample_rate();
        let Ok((mono, _)) = crate::analysis::render_mono_mix(&self.engine) else {
            return time_sec;
        };
        if mono.is_empty() {
            return time_sec;
        }
        let target = ((time_sec * f64::from(sr)).round() as isize)
            .clamp(0, mono.len().saturating_sub(1) as isize) as usize;
        let radius = ((window_ms / 1000.0) * f64::from(sr)).round() as usize;
        let lo = target.saturating_sub(radius);
        let hi = (target + radius).min(mono.len().saturating_sub(1));

        let mut best_idx = target;
        let mut best_dist = usize::MAX;
        for i in lo..hi {
            if (mono[i] <= 0.0 && mono[i + 1] >= 0.0) || (mono[i] >= 0.0 && mono[i + 1] <= 0.0) {
                let d = i.abs_diff(target);
                if d < best_dist {
                    best_dist = d;
                    best_idx = i;
                }
            }
        }
        best_idx as f64 / f64::from(sr)
    }

    pub fn tiers_op(&mut self, op: &str, params: &Json) -> R<Json> {
        let res = self.tiers.handle_op(op, params, &mut self.engine)?;
        self.render_cache.invalidate();
        Ok(res)
    }

    pub fn list_plugins(&self, include_external: bool) -> Json {
        crate::plugins::list_plugins(include_external)
    }

    pub fn plugin_params(&self, plugin_id: &str) -> R<Json> {
        crate::plugins::plugin_params(plugin_id)
    }

    pub fn read_samples(&self, track_index: usize, start: u64, len: usize) -> R<Json> {
        crate::pcm_ffi::read_samples(&self.engine, track_index, start, len)
    }

    pub fn write_samples(
        &mut self,
        track_index: usize,
        start: u64,
        data: &Json,
        label: &str,
    ) -> R<Json> {
        let res = crate::pcm_ffi::write_samples(&mut self.engine, track_index, start, data, label)?;
        self.playback.sync_session(self.engine.session_arc());
        self.render_cache.invalidate();
        Ok(res)
    }

    pub fn save(&mut self, path: &str, format: Option<&str>, opts: &Json, copy: bool) -> R<Json> {
        let res = crate::encode::save_or_export(
            &mut self.engine,
            Path::new(path),
            format,
            opts,
            self.raw_spec.as_ref(),
            copy,
        )?;
        if !copy {
            self.source_path = Some(PathBuf::from(path));
            let ext = format
                .map(|s| s.to_ascii_lowercase())
                .or_else(|| {
                    Path::new(path)
                        .extension()
                        .and_then(|s| s.to_str())
                        .map(|s| s.to_ascii_lowercase())
                })
                .unwrap_or_default();
            self.source_kind = SourceKind::from_ext(&ext);
            if !matches!(self.source_kind, SourceKind::RawPcm) {
                self.raw_spec = None;
            }
            self.engine.path = Some(path.to_string());
            self.engine.mark_clean();
        }
        Ok(res)
    }
}

/// Headless batch processing pipeline (used by `office-reader-audio-process.el`).
pub fn process_audio(input_path: &str, output_path: &str, ops: &Json) -> R<Json> {
    let mut doc = AudioDoc::open(input_path)?;
    let mut applied = Vec::new();
    let total_samples = doc.duration_samples() as i64;
    if let Some(arr) = ops.as_array() {
        for step in arr {
            let op = step
                .get("op")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "batch op missing `op` field".to_string())?;
            let params = step.get("params").cloned().unwrap_or(Json::Null);
            match op {
                "normalize" => {
                    let target_db = params
                        .get("targetDb")
                        .and_then(|v| v.as_f64())
                        .filter(|v| v.is_finite())
                        .unwrap_or(-1.0);
                    let (mono, _) = crate::analysis::render_mono_mix(&doc.engine)?;
                    let peak = mono.iter().fold(0.0_f32, |m, &s| m.max(s.abs()));
                    if peak > 1e-6 {
                        let target_lin = 10.0_f32.powf((target_db as f32) / 20.0);
                        let scale = target_lin / peak;
                        let data = doc.read_samples(0, 0, doc.duration_samples() as usize)?;
                        if let Some(chans) = data.get("samples").and_then(|v| v.as_array()) {
                            let scaled: Vec<Vec<f32>> = chans
                                .iter()
                                .map(|c| {
                                    c.as_array()
                                        .map(|vals| {
                                            vals.iter()
                                                .map(|v| ((v.as_f64().unwrap_or(0.0) as f32) * scale).clamp(-1.0, 1.0))
                                                .collect()
                                        })
                                        .unwrap_or_default()
                                })
                                .collect();
                            doc.write_samples(0, 0, &json!(scaled), "Batch Normalize")?;
                        }
                    }
                    applied.push("normalize");
                }
                "trim" => {
                    let start = params.get("startSec").and_then(|v| v.as_f64()).unwrap_or(0.0);
                    let end = params
                        .get("endSec")
                        .and_then(|v| v.as_f64())
                        .unwrap_or_else(|| doc.duration_secs());
                    let sr = f64::from(doc.sample_rate());
                    let s0 = (start.max(0.0) * sr).round() as i64;
                    let s1 = ((end.max(start) * sr).round() as i64).min(total_samples);
                    doc.execute("edit.select", json!({"start": s0, "end": s1}))?;
                    doc.execute("edit.trim_to_selection", json!({}))?;
                    applied.push("trim");
                }
                "strip_silence" => {
                    doc.execute("edit.select", json!({"start": 0, "end": total_samples}))?;
                    doc.execute("edit.strip_silence", params)?;
                    applied.push("strip_silence");
                }
                cmd => {
                    doc.execute(cmd, params)?;
                    applied.push("command");
                }
            }
        }
    }
    let saved = doc.save(output_path, None, &json!({}), true)?;
    Ok(json!({
        "input": input_path,
        "output": output_path,
        "applied": applied,
        "saved": saved,
    }))
}
