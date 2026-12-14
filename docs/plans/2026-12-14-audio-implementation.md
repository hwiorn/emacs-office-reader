# Audio Engine Implementation Plan (`office-reader-audio`)

Design spec: [2026-12-14-audio-design.md](file:///Users/gglee/emacs-office-reader/docs/specs/2026-12-14-audio-design.md)  
Reference patterns: `rust/photo-dyn/`, `rust/vector-dyn/`, `lisp/office-reader-photo*.el`, `lisp/office-reader-vector*.el`, `command-map/photo.eld`.

Every slice follows TDD (failing Rust/ERT test first -> minimal implementation -> green `make test`) and ends with a runnable vertical verification.

## Slice 1 — `rust/audio-dyn` Skeleton, SoundCraft Pin, and Headless Open/Inspect/Waveform Render

- **Rust**:
  - Create `rust/audio-dyn/Cargo.toml` pinning `storytold/soundcraft` (`ccb07e4539fa38a63793b11e21ced3a2f914e5fe`) and `storytold/craft-libs` (`33da5638d0064983fb747f023e9b7e7e5aec3ada`), plus `[profile.dev.package.symphonia-bundle-flac] overflow-checks = false`.
  - Implement `src/lib.rs`, `src/session.rs`, `src/render.rs` (minimal time ruler + multi-res waveform PNG renderer).
  - Export FFI: `open`, `new`, `inspect`, `commands`, `execute`, `undo`, `redo`, `modified-p`, `render-viewport`, `duration`.
- **Fixtures & Tests**:
  - Add synthetic WAV/FLAC fixtures in `test/fixtures/audio/` (generated deterministically in test/fixture script).
  - Rust unit tests: open WAV/FLAC, inspect tracks/sample rate, render non-empty PNG, execute cut/gain, undo/redo.
- **Done when**: `make module-audio` builds cleanly and `cargo test --release --manifest-path rust/audio-dyn/Cargo.toml` passes.

## Slice 2 — `office-reader-audio-mode`, Opt-in Registration, and Smart Save / Multi-Format Encode

- **Rust**:
  - Implement `src/encode.rs`: Smart Save logic (`.scraft`, atomic overwrite for flat WAV/AIFF/FLAC, read-only guard for lossy), built-in RAW PCM (`s16/s24/s32/f32/u8`, LE/BE) + MP3 + Ogg Vorbis encoders, optional `ffmpeg` pipe fallback for AAC/M4A/Opus/CAF.
- **Elisp**:
  - Register `'audio` in `lisp/office-reader.el` (`.scraft` default, `office-reader-audio-takeover-extensions` opt-in, `office-reader-audio-open`).
  - Register save/export formats in `lisp/office-reader-formats.el`.
  - Implement `lisp/office-reader-audio.el`: `office-reader-audio-mode`, `office-reader-backend-*` methods, read-only view + `C-x C-q` edit mode, zoom/pan/scroll, keyboard zero-crossing & In/Out selection.
- **Tests**:
  - `test/office-reader-audio-test.el`: open fixture, render, edit, Smart Save round-trip (WAV/FLAC/RAW/MP3/OGG/`.scraft`), reopen verification.
- **Done when**: `make test-elisp` and `make test-rust` pass with `OFFICE_READER_REQUIRE_MODULES=audio`.

## Slice 3 — Playback, Recording, and Tiered Playhead Redraw

- **Rust**:
  - Implement `src/playback.rs` wrapping `soundcraft-playback` with lazy device init + headless/CI safe fallback.
  - Export FFI: `play`, `pause`, `stop`, `seek`, `set-loop`, `set-speed`, `record-start`, `record-stop`, `playback-state` (playhead sample, playing/recording flags, peak/RMS/LUFS meter values).
  - Add tiered redraw in `src/render.rs`: cached static base RGBA + fast `render-playhead` overlay.
  - Benchmark PNG re-encode vs PPM/SVG overlay latency (Parked Check #2) and verify `cdylib` audio stream teardown (Parked Check #1).
- **Elisp**:
  - Wire Emacs playback timer (`office-reader-audio-playback-fps`), auto-scroll/page-follow, header-line timecode/meter, and transport commands (`SPC`, `S-SPC`, `l`, `r`, `[`/`]`).
- **Tests**:
  - Headless playback-state / seek / loop / tiered-render tests in Rust and ERT (must pass with no audio hardware attached).

## Slice 4 — Async Analysis (Spectrogram, F0 Pitch, Power/Formant) and Annotation Tiers

- **Rust**:
  - Implement `src/analysis.rs` using `office_common::job` worker threads: STFT spectrogram (linear/log/Mel, colormaps), F0 pitch (YIN/MPM), RMS/LUFS/power, LPC formant curves.
  - Implement `src/tiers.rs`: multi-tier instants/regions/transcriptions, SoundCraft marker sync, Audacity `.txt` / Praat `.TextGrid` / `.srt` / `.vtt` import & export.
  - Extend `src/render.rs` to stack waveform + MIDI overview + spectrogram + pitch/power/formant + label tiers with 1px time-axis alignment.
- **Elisp**:
  - Async job progress/refresh wiring (`office-reader-jobs`), layer visibility toggles, tier navigation/editing, and Org-mode timestamp links (`[[audio:file::start-end]]`) + Org table round-trip.
- **Tests**:
  - Sine/chirp fixture tests verifying expected peak frequency in spectrogram and F0 pitch accuracy, plus `.txt`/`.TextGrid`/`.srt`/`.vtt`/Org round-trip ERT tests.

## Slice 5 — 4 Toggleable Side Panes, Pointer Tools, and `office-reader-params` + Loop Audition

- **Elisp**:
  - Implement `lisp/office-reader-audio-panes.el`: `Tracks/Mixer`, `Layers/Analysis`, `Labels/Tiers`, `Info/Metadata`.
  - Implement `lisp/office-reader-audio-params.el`: live parameter forms for SoundCraft 30+ built-in DSP/AudioSuite effects with selection-loop audition.
  - Wire mouse pointer tools (Smart/Selector/Grabber/Trim/Pencil/Zoom/Scrubber) in `office-reader-audio.el` with full keyboard/Evil parity.
- **Tests**:
  - Pane creation/refresh/inline-label-edit ERT tests and parameter form execution tests.

## Slice 6 — Headless CLAP/VST3/AU Plugin Hosting and MIDI Track Display

- **Rust**:
  - Implement `src/plugins.rs` wrapping `soundcraft-clap-host`, `soundcraft-vst3-host`, `soundcraft-au-host` (safe scan, parameter schema JSON, preset/state persistence, insert & AudioSuite execution).
  - Render basic MIDI note/velocity overview in `src/render.rs` for MIDI/instrument tracks; preserve video tracks pass-through on `.scraft` save.
- **Elisp**:
  - Expose plugin browser/insert commands in `Tracks/Mixer` pane and render plugin parameter forms via `office-reader-audio-params.el`.
- **Tests**:
  - Rust & ERT tests for plugin registry schema, MIDI track inspection/render, and `.scraft` round-trip preservation.

## Slice 7 — Snd-Style Raw PCM Elisp FFI and Headless Batch Pipeline

- **Rust**:
  - Implement `src/pcm_ffi.rs`: `read-samples` / `write-samples` (`f32` channel slices) integrated as a single undoable SoundCraft step.
- **Elisp**:
  - Add `office-reader-audio-map-samples` and helper combinators in `lisp/office-reader-audio.el`.
  - Implement `lisp/office-reader-audio-process.el` for headless batch processing (normalize, trim, strip silence, resample, FX chain, transcode).
- **Tests**:
  - ERT test applying an Elisp gain/invert/fade lambda over a selection via `read-samples`/`write-samples`, verifying sample values and `undo` restoration; batch CLI test.

## Slice 8 — Command Map SSOT, CLI/MCP Integration, and Documentation

- **Command Map**:
  - Generate `command-map/engines/audio.json`.
  - Author `command-map/audio.eld` (Emacs/macOS/CUA/Evil/menu/strip/context/Embark, Korean & English labels) and extend `command-map/targets.eld`.
  - Run `make command-map-docs` to generate `docs/command-map/audio.org`.
- **Verification**:
  - `make test-command-map`, `make test-elisp`, `make test-rust`, CLI (`tools/office-reader info/render/exec/convert/query`) and MCP (`tools/office-reader mcp`) smoke tests.
  - Update `README.org`, `docs/save-formats.md`, and `ATTRIBUTION`.
