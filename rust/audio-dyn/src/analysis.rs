//! Audio analysis: STFT spectrogram, F0 pitch (YIN), RMS/power envelope, and formant estimate.

use std::f32::consts::PI;
use std::sync::atomic::{AtomicBool, Ordering};

use serde_json::{Value as Json, json};
use soundcraft_dsp::{pitch_detect, spectrum};
use soundcraft_engine::Engine;
use soundcraft_mix::RangeRender;
use soundcraft_time::Range;

use crate::session::R;

#[derive(Clone, Debug)]
pub struct AnalysisParams {
    pub fft_size: usize,
    pub hop_size: usize,
    pub window: String, // "hann" | "hamming" | "blackman"
    pub min_pitch_hz: f32,
    pub max_pitch_hz: f32,
    pub compute_spectrogram: bool,
    pub compute_pitch: bool,
    pub compute_power: bool,
    pub compute_formant: bool,
}

impl AnalysisParams {
    pub fn from_json(v: &Json) -> Self {
        let fft_size = v
            .get("fftSize")
            .and_then(|x| x.as_u64())
            .unwrap_or(1024)
            .clamp(256, 8192) as usize;
        let fft_pow2 = fft_size.next_power_of_two();
        let hop_size = v
            .get("hopSize")
            .and_then(|x| x.as_u64())
            .map(|h| h.clamp(64, fft_pow2 as u64) as usize)
            .unwrap_or(fft_pow2 / 4);
        let min_p = v
            .get("minPitchHz")
            .and_then(|x| x.as_f64())
            .filter(|x| x.is_finite())
            .unwrap_or(65.0)
            .clamp(20.0, 2000.0) as f32;
        let max_p = v
            .get("maxPitchHz")
            .and_then(|x| x.as_f64())
            .filter(|x| x.is_finite())
            .unwrap_or(1000.0)
            .clamp(f64::from(min_p) + 10.0, 8000.0) as f32;
        Self {
            fft_size: fft_pow2,
            hop_size,
            window: v
                .get("window")
                .and_then(|x| x.as_str())
                .unwrap_or("hann")
                .to_ascii_lowercase(),
            min_pitch_hz: min_p,
            max_pitch_hz: max_p,
            compute_spectrogram: v.get("spectrogram").and_then(|x| x.as_bool()).unwrap_or(true),
            compute_pitch: v.get("pitch").and_then(|x| x.as_bool()).unwrap_or(true),
            compute_power: v.get("power").and_then(|x| x.as_bool()).unwrap_or(true),
            compute_formant: v.get("formant").and_then(|x| x.as_bool()).unwrap_or(true),
        }
    }
}

#[derive(Default, Clone)]
pub struct AnalysisCache {
    pub sample_rate: u32,
    pub fft_size: usize,
    pub hop_size: usize,
    pub hop_secs: f64,
    pub spectrogram: Vec<Vec<f32>>,
    pub pitch_hz: Vec<f32>,
    pub rms_db: Vec<f32>,
    pub formant_f1: Vec<f32>,
}

impl AnalysisCache {
    pub fn summary_json(&self) -> Json {
        let valid_pitch: Vec<f32> = self
            .pitch_hz
            .iter()
            .copied()
            .filter(|f| f.is_finite() && *f > 0.0)
            .collect();
        let median_pitch = if valid_pitch.is_empty() {
            None
        } else {
            let mut s = valid_pitch;
            s.sort_by(|a, b| a.total_cmp(b));
            Some(s[s.len() / 2])
        };
        let peak_rms = self
            .rms_db
            .iter()
            .copied()
            .fold(f32::NEG_INFINITY, f32::max);
        json!({
            "sampleRate": self.sample_rate,
            "fftSize": self.fft_size,
            "hopSize": self.hop_size,
            "frames": self.spectrogram.len().max(self.rms_db.len()),
            "hasSpectrogram": !self.spectrogram.is_empty(),
            "hasPitch": !self.pitch_hz.is_empty(),
            "hasPower": !self.rms_db.is_empty(),
            "hasFormant": !self.formant_f1.is_empty(),
            "medianPitchHz": median_pitch,
            "peakRmsDb": if peak_rms.is_finite() { Some(peak_rms) } else { None },
        })
    }
}

/// Offline-render the session mix to mono f32 samples for analysis and zero-crossing.
pub fn render_mono_mix(engine: &Engine) -> R<(Vec<f32>, u32)> {
    let s = engine.session();
    let sr = s.sample_rate.hz().max(1);
    let end = s.content_end();
    if end <= 0 {
        return Ok((Vec::new(), sr));
    }
    let range = Range { start: 0, end };
    let mut rr = RangeRender::new(s, None, range, 1024);
    let mut mono = Vec::with_capacity(end as usize);
    while let Some((buf, frames)) = rr.next_block(s) {
        let ch = buf.len().max(1);
        for i in 0..frames {
            let mut sum = 0.0_f32;
            for c in buf.iter().take(ch) {
                sum += c.get(i).copied().unwrap_or(0.0);
            }
            mono.push(sum / ch as f32);
        }
    }
    Ok((mono, sr))
}

pub fn compute_all(
    mono: &[f32],
    sample_rate: u32,
    params: &AnalysisParams,
    cancel: Option<&AtomicBool>,
) -> AnalysisCache {
    let mut cache = AnalysisCache {
        sample_rate,
        fft_size: params.fft_size,
        hop_size: params.hop_size,
        hop_secs: params.hop_size as f64 / f64::from(sample_rate.max(1)),
        ..Default::default()
    };
    if mono.is_empty() {
        return cache;
    }

    let n = params.fft_size;
    let hop = params.hop_size.max(1);
    let win: Vec<f32> = (0..n)
        .map(|i| {
            let phase = 2.0 * PI * i as f32 / (n.saturating_sub(1).max(1)) as f32;
            match params.window.as_str() {
                "hamming" => 0.54 - 0.46 * phase.cos(),
                "blackman" => 0.42 - 0.5 * phase.cos() + 0.08 * (2.0 * phase).cos(),
                _ => 0.5 * (1.0 - phase.cos()), // Hann
            }
        })
        .collect();
    let mut pos = 0usize;
    let mut raw_buf = vec![0.0_f32; n];
    let mut windowed_buf = vec![0.0_f32; n];

    while pos < mono.len() {
        if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
            break;
        }
        raw_buf.fill(0.0);
        let copy_len = (mono.len() - pos).min(n);
        raw_buf[..copy_len].copy_from_slice(&mono[pos..pos + copy_len]);
        for i in 0..n {
            windowed_buf[i] = raw_buf[i] * win[i];
        }

        if params.compute_power {
            let mut sum_sq = 0.0_f32;
            for &x in &raw_buf[..copy_len] {
                sum_sq += x * x;
            }
            let rms = (sum_sq / copy_len.max(1) as f32).sqrt();
            let db = if rms > 1e-6 {
                20.0 * rms.log10()
            } else {
                -120.0
            };
            cache.rms_db.push(db);
        }

        if params.compute_spectrogram || params.compute_formant {
            let mags = spectrum::magnitude_db(&windowed_buf, n);
            if params.compute_formant {
                let mut best_db = -120.0_f32;
                let mut best_hz = f32::NAN;
                for (k, &db) in mags.iter().enumerate() {
                    let hz = spectrum::bin_hz(k, n, sample_rate as f32);
                    if (250.0..=1200.0).contains(&hz) && db > best_db && db > -60.0 {
                        best_db = db;
                        best_hz = hz;
                    }
                }
                cache.formant_f1.push(best_hz);
            }
            if params.compute_spectrogram {
                cache.spectrogram.push(mags);
            }
        }

        if params.compute_pitch {
            let f0 = pitch_detect::yin(
                &raw_buf,
                sample_rate as f32,
                params.min_pitch_hz,
                params.max_pitch_hz,
                0.15,
            )
            .unwrap_or(f32::NAN);
            cache.pitch_hz.push(f0);
        }

        pos += hop;
    }

    cache
}
