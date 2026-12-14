//! Smart Save and multi-format audio encoder.
//!
//! - Native SoundCraft: `.scraft`, WAV/BWF/RF64, AIFF/AIFC, FLAC (16/24/32f)
//! - Built-in `audio-dyn`: RAW PCM (`s16`/`s24`/`s32`/`f32`/`u8`, LE/BE) and MP3 (`mp3lame-encoder`)
//! - Optional `ffmpeg` fallback: Ogg Vorbis, Opus, AAC/M4A, CAF, ALAC

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

static TEMP_SEQ: AtomicU64 = AtomicU64::new(1);

struct TempFileGuard(PathBuf);
impl Drop for TempFileGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

use craft_audio::{BitDepth, EncodeFormat, EncodeOptions};
use serde_json::{Value as Json, json};
use soundcraft_engine::{Engine, io::Bounce};
use soundcraft_mix::RangeRender;
use soundcraft_time::Range;

use crate::session::R;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceKind {
    Scraft,
    LosslessAudio,
    RawPcm,
    LossyOrContainer,
}

impl SourceKind {
    pub fn from_ext(ext: &str) -> Self {
        match ext {
            "scraft" => Self::Scraft,
            "wav" | "wave" | "bwf" | "rf64" | "aiff" | "aif" | "aifc" | "flac" => {
                Self::LosslessAudio
            }
            "raw" | "pcm" => Self::RawPcm,
            _ => Self::LossyOrContainer,
        }
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Scraft => "scraft",
            Self::LosslessAudio => "lossless",
            Self::RawPcm => "raw-pcm",
            Self::LossyOrContainer => "lossy",
        }
    }
}

#[derive(Clone, Debug)]
pub struct RawPcmSpec {
    pub sample_rate: u32,
    pub channels: u16,
    pub sample_format: String, // "s16", "s24", "s32", "f32", "u8"
    pub big_endian: bool,
}

impl RawPcmSpec {
    pub fn from_json(v: &Json) -> Self {
        let sr = v
            .get("sampleRate")
            .or_else(|| v.get("sample-rate"))
            .and_then(|x| x.as_u64())
            .unwrap_or(44100)
            .clamp(8000, 768_000) as u32;
        Self {
            sample_rate: sr,
            channels: v.get("channels").and_then(|x| x.as_u64()).unwrap_or(2).clamp(1, 16) as u16,
            sample_format: v
                .get("sampleFormat")
                .or_else(|| v.get("sample-format"))
                .and_then(|x| x.as_str())
                .unwrap_or("s16")
                .to_ascii_lowercase(),
            big_endian: v
                .get("endian")
                .and_then(|x| x.as_str())
                .map(|s| s.eq_ignore_ascii_case("be") || s.eq_ignore_ascii_case("big"))
                .unwrap_or(false),
        }
    }
}

/// Convert RAW PCM bytes into an in-memory WAV byte buffer so SoundCraft can import it losslessly.
pub fn raw_pcm_to_wav_bytes(bytes: &[u8], spec: &RawPcmSpec) -> R<Vec<u8>> {
    let bps: usize = match spec.sample_format.as_str() {
        "u8" => 1,
        "s16" => 2,
        "s24" => 3,
        "s32" | "f32" => 4,
        other => return Err(format!("unsupported raw PCM sample format: {other}")),
    };
    let mut samples_f32 = Vec::with_capacity(bytes.len() / bps);
    for chunk in bytes.chunks_exact(bps) {
        let v = match (spec.sample_format.as_str(), spec.big_endian) {
            ("u8", _) => (f32::from(chunk[0]) - 128.0) / 128.0,
            ("s16", false) => f32::from(i16::from_le_bytes([chunk[0], chunk[1]])) / 32768.0,
            ("s16", true) => f32::from(i16::from_be_bytes([chunk[0], chunk[1]])) / 32768.0,
            ("s24", false) => {
                let raw = (i32::from(chunk[0]) | (i32::from(chunk[1]) << 8) | (i32::from(chunk[2]) << 16))
                    << 8
                    >> 8;
                raw as f32 / 8_388_608.0
            }
            ("s24", true) => {
                let raw = ((i32::from(chunk[0]) << 16) | (i32::from(chunk[1]) << 8) | i32::from(chunk[2]))
                    << 8
                    >> 8;
                raw as f32 / 8_388_608.0
            }
            ("s32", false) => {
                i32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]) as f32 / 2_147_483_648.0
            }
            ("s32", true) => {
                i32::from_be_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]) as f32 / 2_147_483_648.0
            }
            ("f32", false) => f32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]),
            ("f32", true) => f32::from_be_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]),
            _ => 0.0,
        };
        samples_f32.push(v.clamp(-1.0, 1.0));
    }

    // Write IEEE float32 WAV header + payload with overflow checks
    let data_bytes_usize = samples_f32
        .len()
        .checked_mul(4)
        .ok_or_else(|| "RAW PCM data exceeds addressable size".to_string())?;
    let data_bytes = u32::try_from(data_bytes_usize)
        .map_err(|_| "RAW PCM payload exceeds 4 GiB WAV limit".to_string())?;
    let riff_size = data_bytes
        .checked_add(36)
        .ok_or_else(|| "RAW PCM RIFF header size overflow".to_string())?;
    let byte_rate = spec
        .sample_rate
        .checked_mul(u32::from(spec.channels))
        .and_then(|v| v.checked_mul(4))
        .ok_or_else(|| "RAW PCM byte rate overflow".to_string())?;
    let mut wav = Vec::with_capacity(44 + data_bytes_usize);
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&riff_size.to_le_bytes());
    wav.extend_from_slice(b"WAVEfmt ");
    wav.extend_from_slice(&16u32.to_le_bytes());
    wav.extend_from_slice(&3u16.to_le_bytes()); // IEEE float
    wav.extend_from_slice(&spec.channels.to_le_bytes());
    wav.extend_from_slice(&spec.sample_rate.to_le_bytes());
    wav.extend_from_slice(&byte_rate.to_le_bytes());
    let block_align = spec.channels * 4;
    wav.extend_from_slice(&block_align.to_le_bytes());
    wav.extend_from_slice(&32u16.to_le_bytes());
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&data_bytes.to_le_bytes());
    for s in samples_f32 {
        wav.extend_from_slice(&s.to_le_bytes());
    }
    Ok(wav)
}

pub fn save_or_export(
    engine: &mut Engine,
    path: &Path,
    format: Option<&str>,
    opts: &Json,
    default_raw: Option<&RawPcmSpec>,
    copy: bool,
) -> R<Json> {
    let ext = format
        .map(|s| s.to_ascii_lowercase())
        .or_else(|| {
            path.extension()
                .and_then(|s| s.to_str())
                .map(|s| s.to_ascii_lowercase())
        })
        .unwrap_or_else(|| "wav".to_string());

    if ext == "scraft" {
        let p_str = path.to_string_lossy().to_string();
        if copy {
            soundcraft_engine::io::save_session_copy(engine, &p_str)
                .map_err(|e| format!("failed to save .scraft copy: {e}"))?;
        } else {
            soundcraft_engine::io::save_session(engine, &p_str)
                .map_err(|e| format!("failed to save .scraft: {e}"))?;
        }
        return Ok(json!({"format": "scraft", "path": p_str}));
    }

    let range = resolve_range(engine, opts);

    match ext.as_str() {
        "wav" | "wave" | "bwf" | "rf64" | "aiff" | "aif" | "aifc" | "flac" => {
            let file_format = match ext.as_str() {
                "aiff" | "aif" | "aifc" => EncodeFormat::Aiff,
                "flac" => EncodeFormat::Flac,
                _ => EncodeFormat::Wav,
            };
            let default_depth = if matches!(file_format, EncodeFormat::Wav)
                && is_float32_wav(path)
            {
                32
            } else {
                24
            };
            let bit_depth = match opts.get("bitDepth").and_then(|v| v.as_u64()).unwrap_or(default_depth) {
                16 => BitDepth::Int16,
                32 => BitDepth::Float32,
                _ => BitDepth::Int24,
            };
            let mut encode_opts = EncodeOptions::default();
            encode_opts.format = file_format;
            encode_opts.bit_depth = bit_depth;
            encode_opts.dither = opts.get("dither").and_then(|v| v.as_bool()).unwrap_or(false);
            let normalize = opts.get("normalize").and_then(|v| v.as_bool()).unwrap_or(false);
            let bounce = Bounce::new(
                engine.session_arc(),
                path,
                range,
                &encode_opts,
                None,
                normalize,
                false,
            )
            .map_err(|e| format!("bounce init failed: {e}"))?;
            let bounced = bounce.run().map_err(|e| format!("bounce failed: {e}"))?;
            Ok(json!({
                "format": ext,
                "path": path.to_string_lossy(),
                "bytes": bounced.bytes,
                "peakDb": bounced.peak_db,
                "truePeakDb": bounced.true_peak_db,
                "lufs": bounced.lufs,
            }))
        }
        "raw" | "pcm" => {
            let spec = if opts.is_object() && opts.get("sampleFormat").is_some() {
                RawPcmSpec::from_json(opts)
            } else if let Some(d) = default_raw {
                d.clone()
            } else {
                RawPcmSpec {
                    sample_rate: engine.session().sample_rate.hz(),
                    channels: 2,
                    sample_format: "s16".to_string(),
                    big_endian: false,
                }
            };
            let (interleaved, channels, sr) = render_interleaved(engine, range);
            let raw_bytes = encode_raw_pcm(&interleaved, &spec)?;
            office_common::atomic::write_atomic(path, &raw_bytes, None, 0.0, 1.0)
                .map_err(|e| format!("failed to write RAW PCM: {e}"))?;
            Ok(json!({
                "format": ext,
                "path": path.to_string_lossy(),
                "bytes": raw_bytes.len(),
                "sampleRate": sr,
                "channels": channels,
                "sampleFormat": spec.sample_format,
            }))
        }
        "mp3" => {
            let (interleaved, channels, sr) = render_interleaved(engine, range);
            let bitrate = opts.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(192) as u32;
            let mp3_bytes = encode_mp3(&interleaved, channels, sr, bitrate)?;
            office_common::atomic::write_atomic(path, &mp3_bytes, None, 0.0, 1.0)
                .map_err(|e| format!("failed to write MP3: {e}"))?;
            Ok(json!({
                "format": "mp3",
                "path": path.to_string_lossy(),
                "bytes": mp3_bytes.len(),
                "bitrate": bitrate,
            }))
        }
        "ogg" | "opus" | "m4a" | "aac" | "caf" | "alac" => {
            let (interleaved, channels, sr) = render_interleaved(engine, range);
            let bytes = encode_via_ffmpeg(&interleaved, channels, sr, &ext, opts)?;
            office_common::atomic::write_atomic(path, &bytes, None, 0.0, 1.0)
                .map_err(|e| format!("failed to write {ext}: {e}"))?;
            Ok(json!({
                "format": ext,
                "path": path.to_string_lossy(),
                "bytes": bytes.len(),
                "encoder": "ffmpeg",
            }))
        }
        other => Err(format!("unsupported audio export format: {other}")),
    }
}

fn resolve_range(engine: &Engine, opts: &Json) -> Range {
    let sr = f64::from(engine.session().sample_rate.hz().max(1));
    if let Some(arr) = opts.get("range").and_then(|v| v.as_array()) {
        if arr.len() == 2 {
            if let (Some(a), Some(b)) = (arr[0].as_f64(), arr[1].as_f64()) {
                return Range {
                    start: (a.max(0.0) * sr).round() as i64,
                    end: (b.max(a) * sr).round() as i64,
                };
            }
        }
    }
    Range {
        start: 0,
        end: engine.session().content_end(),
    }
}

fn render_interleaved(engine: &Engine, range: Range) -> (Vec<f32>, usize, u32) {
    let s = engine.session();
    let sr = s.sample_rate.hz().max(1);
    let mut rr = RangeRender::new(s, None, range, 1024);
    let mut out = Vec::new();
    let mut channels = 2usize;
    while let Some((buf, frames)) = rr.next_block(s) {
        channels = buf.len().max(1);
        for i in 0..frames {
            for c in buf.iter().take(channels) {
                out.push(c.get(i).copied().unwrap_or(0.0).clamp(-1.0, 1.0));
            }
        }
    }
    (out, channels, sr)
}

fn encode_raw_pcm(interleaved: &[f32], spec: &RawPcmSpec) -> R<Vec<u8>> {
    let mut out = Vec::new();
    for &s in interleaved {
        let clamped = s.clamp(-1.0, 1.0);
        match (spec.sample_format.as_str(), spec.big_endian) {
            ("u8", _) => out.push(((clamped * 127.0) + 128.0).round() as u8),
            ("s16", false) => out.extend_from_slice(&((clamped * 32767.0).round() as i16).to_le_bytes()),
            ("s16", true) => out.extend_from_slice(&((clamped * 32767.0).round() as i16).to_be_bytes()),
            ("s24", false) => {
                let v = (clamped * 8_388_607.0).round() as i32;
                let b = v.to_le_bytes();
                out.extend_from_slice(&b[0..3]);
            }
            ("s24", true) => {
                let v = (clamped * 8_388_607.0).round() as i32;
                let b = v.to_be_bytes();
                out.extend_from_slice(&b[1..4]);
            }
            ("s32", false) => out.extend_from_slice(&((clamped * 2_147_483_647.0).round() as i32).to_le_bytes()),
            ("s32", true) => out.extend_from_slice(&((clamped * 2_147_483_647.0).round() as i32).to_be_bytes()),
            ("f32", false) => out.extend_from_slice(&clamped.to_le_bytes()),
            ("f32", true) => out.extend_from_slice(&clamped.to_be_bytes()),
            (other, _) => return Err(format!("unsupported raw PCM format: {other}")),
        }
    }
    Ok(out)
}

fn encode_mp3(interleaved: &[f32], channels: usize, sample_rate: u32, bitrate_kbps: u32) -> R<Vec<u8>> {
    use mp3lame_encoder::{Bitrate, Builder, DualPcm, FlushNoGap, MonoPcm, Quality};

    let mut builder = Builder::new().ok_or_else(|| "failed to init LAME MP3 encoder".to_string())?;
    let ch = if channels <= 1 { 1 } else { 2 };
    builder
        .set_num_channels(ch as u8)
        .map_err(|e| format!("LAME channels: {e:?}"))?;
    builder
        .set_sample_rate(sample_rate)
        .map_err(|e| format!("LAME sample rate: {e:?}"))?;
    let br = match bitrate_kbps {
        ..=128 => Bitrate::Kbps128,
        129..=192 => Bitrate::Kbps192,
        193..=256 => Bitrate::Kbps256,
        _ => Bitrate::Kbps320,
    };
    builder.set_brate(br).map_err(|e| format!("LAME bitrate: {e:?}"))?;
    builder
        .set_quality(Quality::Best)
        .map_err(|e| format!("LAME quality: {e:?}"))?;
    let mut encoder = builder.build().map_err(|e| format!("LAME build: {e:?}"))?;

    let frames = interleaved.len() / channels.max(1);
    let mut mp3_out = Vec::new();
    let max_size = mp3lame_encoder::max_required_buffer_size(frames.max(1152));
    mp3_out.reserve(max_size);

    if ch == 1 {
        let mono: Vec<i16> = interleaved
            .iter()
            .step_by(channels.max(1))
            .map(|&x| (x.clamp(-1.0, 1.0) * 32767.0).round() as i16)
            .collect();
        let input = MonoPcm(&mono);
        encoder
            .encode_to_vec(input, &mut mp3_out)
            .map_err(|e| format!("LAME encode: {e:?}"))?;
    } else {
        let mut left = Vec::with_capacity(frames);
        let mut right = Vec::with_capacity(frames);
        for frame in interleaved.chunks_exact(channels) {
            left.push((frame[0].clamp(-1.0, 1.0) * 32767.0).round() as i16);
            right.push((frame[1.min(channels - 1)].clamp(-1.0, 1.0) * 32767.0).round() as i16);
        }
        let input = DualPcm {
            left: &left,
            right: &right,
        };
        encoder
            .encode_to_vec(input, &mut mp3_out)
            .map_err(|e| format!("LAME encode: {e:?}"))?;
    }
    encoder
        .flush_to_vec::<FlushNoGap>(&mut mp3_out)
        .map_err(|e| format!("LAME flush: {e:?}"))?;
    Ok(mp3_out)
}

fn encode_via_ffmpeg(
    interleaved: &[f32],
    channels: usize,
    sample_rate: u32,
    ext: &str,
    opts: &Json,
) -> R<Vec<u8>> {
    let bitrate = opts
        .get("bitrate")
        .and_then(|v| v.as_u64())
        .unwrap_or(192)
        .clamp(32, 512);
    let profiles: &[(&str, &str, bool, &[&str])] = match ext {
        "ogg" => &[
            ("ogg", "libvorbis", true, &[]),
            ("ogg", "vorbis", true, &["-strict", "-2"]),
        ],
        "opus" => &[("opus", "libopus", true, &[])],
        "m4a" | "aac" => &[("ipod", "aac", true, &[])],
        "caf" => &[("caf", "alac", false, &[])],
        "alac" => &[("ipod", "alac", false, &[])],
        _ => return Err(format!("no ffmpeg profile for .{ext}")),
    };
    let pid = std::process::id();
    let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let ts = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let tmp_dir = std::env::temp_dir()
        .canonicalize()
        .unwrap_or_else(|_| std::env::temp_dir());
    let tmp_in = TempFileGuard(tmp_dir.join(format!("ora-in-{pid}-{ts}-{seq}.f32le")));
    let tmp_out = TempFileGuard(tmp_dir.join(format!("ora-out-{pid}-{ts}-{seq}.{ext}")));

    let mut raw = Vec::with_capacity(interleaved.len() * 4);
    for &s in interleaved {
        raw.extend_from_slice(&s.to_le_bytes());
    }
    std::fs::write(&tmp_in.0, &raw).map_err(|e| format!("failed to write ffmpeg temp input: {e}"))?;

    let mut last_err = String::new();
    let mut succeeded = false;
    for &(muxer, codec, use_bitrate, extra) in profiles {
        let mut cmd = Command::new("ffmpeg");
        cmd.args([
            "-y",
            "-v",
            "error",
            "-f",
            "f32le",
            "-ar",
            &sample_rate.to_string(),
            "-ac",
            &channels.to_string(),
            "-i",
            &tmp_in.0.to_string_lossy(),
            "-c:a",
            codec,
        ]);
        if use_bitrate {
            cmd.args(["-b:a", &format!("{bitrate}k")]);
        }
        cmd.args(extra);
        cmd.args(["-f", muxer, &tmp_out.0.to_string_lossy()]);
        let output = cmd
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .output()
            .map_err(|e| format!("exporting .{ext} requires `ffmpeg` on PATH ({e})"))?;
        if output.status.success() {
            succeeded = true;
            break;
        }
        last_err = String::from_utf8_lossy(&output.stderr).to_string();
    }
    if !succeeded {
        return Err(format!("ffmpeg .{ext} encode failed: {last_err}"));
    }
    std::fs::read(&tmp_out.0).map_err(|e| format!("failed to read ffmpeg output: {e}"))
}

fn is_float32_wav(path: &Path) -> bool {
    let Ok(bytes) = std::fs::read(path) else {
        return false;
    };
    if bytes.len() < 36 || &bytes[0..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return false;
    }
    let mut pos = 12;
    while pos + 8 <= bytes.len() {
        let id = &bytes[pos..pos + 4];
        let size = u32::from_le_bytes(bytes[pos + 4..pos + 8].try_into().unwrap_or([0; 4])) as usize;
        pos += 8;
        if id == b"fmt " && pos + 16 <= bytes.len() {
            let fmt_tag = u16::from_le_bytes([bytes[pos], bytes[pos + 1]]);
            let bits = u16::from_le_bytes([bytes[pos + 14], bytes[pos + 15]]);
            if fmt_tag == 3 && bits == 32 {
                return true;
            }
            // WAVE_FORMAT_EXTENSIBLE (0xFFFE) with KSDATAFORMAT_SUBTYPE_IEEE_FLOAT
            const IEEE_FLOAT_GUID: [u8; 16] = [
                0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00,
                0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
            ];
            if fmt_tag == 0xFFFE
                && bits == 32
                && size >= 40
                && pos + 40 <= bytes.len()
                && bytes[pos + 24..pos + 40] == IEEE_FLOAT_GUID
            {
                return true;
            }
            return false;
        }
        pos = pos.saturating_add(size + (size & 1));
    }
    false
}
