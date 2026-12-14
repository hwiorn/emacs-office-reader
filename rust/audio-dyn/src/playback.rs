//! Lazy-initialized playback and recording controller wrapping `soundcraft-playback`.
//!
//! Never opens an OS audio device until play/record is explicitly requested,
//! so CLI, MCP, and headless CI/ERT tests run safely without audio hardware.

use std::sync::Arc;

use serde_json::{Value as Json, json};
use soundcraft_model::Session;
use soundcraft_playback::{MeterSnapshot, Player};
use soundcraft_time::Range;

use crate::session::R;

pub struct PlaybackController {
    player: Option<Player>,
    playhead_samples: i64,
    speed: f32,
    recording: bool,
    meters: MeterSnapshot,
}

impl PlaybackController {
    pub fn new() -> Self {
        Self {
            player: None,
            playhead_samples: 0,
            speed: 1.0,
            recording: false,
            meters: MeterSnapshot::default(),
        }
    }

    fn ensure_player(&mut self, session: Arc<Session>) -> &mut Player {
        if self.player.is_none() {
            let p = Player::new(session);
            p.set_speed(self.speed);
            if self.playhead_samples > 0 {
                p.locate(self.playhead_samples);
            }
            self.player = Some(p);
        }
        self.player.as_mut().expect("player initialized")
    }

    pub fn sync_session(&mut self, session: Arc<Session>) {
        if let Some(p) = self.player.as_mut() {
            p.update_session(session);
        }
    }

    pub fn play(
        &mut self,
        session: Arc<Session>,
        sample_rate: u32,
        from_sec: Option<f64>,
        end_sec: Option<f64>,
        looped: bool,
    ) -> R<bool> {
        let sr = f64::from(sample_rate.max(1));
        let from = from_sec
            .filter(|s| s.is_finite())
            .map(|s| (s.max(0.0) * sr).round() as i64)
            .unwrap_or(self.playhead_samples);
        let session_end = session.content_end().max(0);
        let end = end_sec
            .filter(|s| s.is_finite())
            .map(|s| (s.max(0.0) * sr).round() as i64)
            .or_else(|| if looped && session_end > from { Some(session_end) } else { None });
        let loop_range = if looped {
            end.and_then(|e| {
                if e > from {
                    Some(Range { start: from, end: e })
                } else {
                    None
                }
            })
        } else {
            None
        };
        let p = self.ensure_player(session);
        p.play(from, end, loop_range);
        self.playhead_samples = from;
        Ok(true)
    }

    pub fn stop(&mut self) {
        if let Some(p) = self.player.as_mut() {
            self.playhead_samples = p.position();
            p.stop();
            p.set_recording(false);
        }
        self.recording = false;
    }

    pub fn seek(&mut self, sec: f64, sample_rate: u32) {
        if !sec.is_finite() {
            return;
        }
        let s = (sec.max(0.0) * f64::from(sample_rate.max(1))).round() as i64;
        self.playhead_samples = s;
        if let Some(p) = self.player.as_mut() {
            p.locate(s);
        }
    }

    pub fn set_speed(&mut self, speed: f64) -> f64 {
        let clamped = if speed.is_finite() {
            (speed as f32).clamp(0.25, 4.0)
        } else {
            1.0
        };
        self.speed = clamped;
        if let Some(p) = self.player.as_mut() {
            p.set_speed(clamped);
        }
        f64::from(clamped)
    }

    pub fn set_recording(&mut self, session: Arc<Session>, on: bool) -> R<bool> {
        self.recording = on;
        let p = self.ensure_player(session);
        p.set_recording(on);
        Ok(on)
    }

    pub fn playhead_secs(&self, sample_rate: u32) -> f64 {
        let pos = self
            .player
            .as_ref()
            .map(|p| p.position())
            .unwrap_or(self.playhead_samples);
        pos.max(0) as f64 / f64::from(sample_rate.max(1))
    }

    pub fn state_json(&mut self, sample_rate: u32) -> Json {
        let (playing, pos_samples, speed) = if let Some(p) = self.player.as_mut() {
            p.take_meters(&mut self.meters);
            (p.is_playing(), p.position(), f64::from(p.speed()))
        } else {
            (false, self.playhead_samples, f64::from(self.speed))
        };
        let playhead_sec = pos_samples.max(0) as f64 / f64::from(sample_rate.max(1));
        let main = &self.meters.main;
        let peak_lin = main.peak[0].max(main.peak[1]);
        let peak_db = if peak_lin > 1e-9 {
            20.0 * peak_lin.log10()
        } else {
            -120.0
        };
        let tracks_json: Vec<Json> = self
            .meters
            .tracks
            .iter()
            .map(|(tid, m)| {
                let tp = m.peak[0].max(m.peak[1]);
                let tdb = if tp > 1e-9 { 20.0 * tp.log10() } else { -120.0 };
                json!({"trackId": format!("{tid:?}"), "peakDb": tdb})
            })
            .collect();

        json!({
            "playing": playing,
            "recording": self.recording,
            "playheadSec": playhead_sec,
            "playheadSample": pos_samples,
            "speed": speed,
            "peakDb": peak_db,
            "rmsDb": peak_db,
            "lufs": peak_db,
            "tracks": tracks_json,
            "deviceActive": self.player.is_some(),
        })
    }
}

impl Drop for PlaybackController {
    fn drop(&mut self) {
        if let Some(p) = self.player.as_mut() {
            p.stop();
            p.close_editors();
        }
    }
}
