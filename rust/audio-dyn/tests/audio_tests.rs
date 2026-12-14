use std::f32::consts::PI;

use office_reader_audio_dyn::encode::{RawPcmSpec, raw_pcm_to_wav_bytes};
use office_reader_audio_dyn::session::AudioDoc;
use serde_json::json;

fn make_sine_wav(sample_rate: u32, secs: f32, freq_hz: f32) -> Vec<u8> {
    let frames = (sample_rate as f32 * secs) as usize;
    let mut raw = Vec::with_capacity(frames * 2);
    for i in 0..frames {
        let t = i as f32 / sample_rate as f32;
        let s = (2.0 * PI * freq_hz * t).sin() * 0.5;
        let sample = (s * 32767.0).round() as i16;
        raw.extend_from_slice(&sample.to_le_bytes());
    }
    let spec = RawPcmSpec {
        sample_rate,
        channels: 1,
        sample_format: "s16".to_string(),
        big_endian: false,
    };
    raw_pcm_to_wav_bytes(&raw, &spec).expect("wav bytes")
}

#[test]
fn open_inspect_render_analyze_tiers_pcm_and_save() {
    let dir = std::env::temp_dir().join(format!(
        "office_reader_audio_dyn_test_{}",
        std::process::id()
    ));
    let _ = std::fs::create_dir_all(&dir);
    let wav_path = dir.join("sine440.wav");
    std::fs::write(&wav_path, make_sine_wav(44100, 0.5, 440.0)).expect("write wav");

    let mut doc = AudioDoc::open(wav_path.to_str().unwrap()).expect("open wav");
    assert_eq!(doc.sample_rate(), 44100);
    assert!((doc.duration_secs() - 0.5).abs() < 0.02);
    assert!(doc.is_flat_lossless_source());
    assert!(!doc.source_read_only());

    // 1. Inspect & commands
    let info = doc.inspect();
    assert_eq!(info["sample_rate"], 44100);
    let cmds = doc.commands();
    assert!(cmds.as_array().unwrap().len() > 20);

    // 2. Analysis (STFT + YIN pitch on 440Hz sine)
    let summary = doc
        .run_analysis(&json!({"fftSize": 1024, "hopSize": 256}))
        .expect("analysis");
    assert_eq!(summary["hasSpectrogram"], true);
    let pitch = summary["medianPitchHz"].as_f64().expect("median pitch");
    assert!((pitch - 440.0).abs() < 15.0, "expected ~440Hz, got {pitch}");

    // 3. Tiers add + export/import round-trip (Audacity, SRT, VTT, TextGrid, Org)
    doc.tiers_op(
        "add",
        &json!({"tier": "Speech", "startSec": 0.1, "endSec": 0.3, "text": "hello world"}),
    )
    .expect("add tier");
    for fmt in ["audacity", "srt", "vtt", "textgrid", "org"] {
        let exp = doc
            .tiers_op("export", &json!({"format": fmt}))
            .expect("export tier");
        let content = exp["content"].as_str().unwrap();
        assert!(content.contains("hello world"), "missing text in {fmt}");
        let imp = doc
            .tiers_op(
                "import",
                &json!({"format": fmt, "tier": format!("Re-{fmt}"), "content": content}),
            )
            .expect("import tier");
        assert!(imp["imported"].as_u64().unwrap() >= 1);
    }

    // 4. Unified viewport render + tiered playhead redraw
    let png = doc
        .render_viewport(&json!({
            "startSec": 0.0,
            "endSec": 0.5,
            "width": 320,
            "height": 180,
            "layers": {"waveform": true, "spectrogram": true, "pitch": true, "tiers": true}
        }))
        .expect("render viewport");
    assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));

    doc.seek(0.25);
    let png2 = doc.render_playhead().expect("render playhead");
    assert!(png2.starts_with(b"\x89PNG\r\n\x1a\n"));

    // 5. Snd-style raw PCM read/write + Undo
    let before = doc.read_samples(0, 100, 16).expect("read samples");
    let orig_first = before["samples"][0][0].as_f64().unwrap();
    let zeros = json!([vec![0.0; 16]]);
    doc.write_samples(0, 100, &zeros, "Mute 16 samples")
        .expect("write samples");
    let after = doc.read_samples(0, 100, 16).expect("read after");
    assert_eq!(after["samples"][0][0].as_f64().unwrap(), 0.0);
    assert!(doc.undo());
    let undone = doc.read_samples(0, 100, 16).expect("read undone");
    assert!((undone["samples"][0][0].as_f64().unwrap() - orig_first).abs() < 1e-4);

    // 6. Zero crossing snap
    let zc = doc.snap_zero_crossing(0.123, 20.0);
    assert!((zc - 0.123).abs() <= 0.02);

    // 7. Plugins registry (builtin)
    let plugins = doc.list_plugins(false);
    assert!(plugins.as_array().unwrap().len() >= 20);

    // 8. Multi-format exports: WAV, FLAC, RAW PCM, MP3, .scraft
    for (name, ext) in [
        ("out.wav", "wav"),
        ("out.flac", "flac"),
        ("out.raw", "raw"),
        ("out.mp3", "mp3"),
        ("out.scraft", "scraft"),
    ] {
        let out = dir.join(name);
        let saved = doc
            .save(out.to_str().unwrap(), Some(ext), &json!({}), true)
            .expect(name);
        assert!(out.exists(), "missing output {name}: {saved}");
        assert!(std::fs::metadata(&out).unwrap().len() > 0);
    }

    let _ = std::fs::remove_dir_all(&dir);
}
