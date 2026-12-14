# Audio Engine Design (`office-reader-audio` / `SoundCraft`)

Date: 2026-12-14  
Status: Approved (Grill-me Interview Q1–Q14 settled)  
Engine: `storytold/soundcraft` (pure Rust DAW engine, pinned at `ccb07e4539fa38a63793b11e21ced3a2f914e5fe`)

## 1. Goal and Core Identity

Add an Audio viewing, analysis, annotation, editing, mixing, and scripting engine to `emacs-office-reader` backed by `storytold/soundcraft` via a Rust dynamic module (`rust/audio-dyn`).

The engine unifies three axes in a single phased hybrid architecture:

1. **Single-file fast waveform editing** (mhWaveEdit / Eko / Snd): open `.wav`/`.flac`/`.aiff`/`.mp3`/`.ogg`/`.m4a`/`.opus`/`.caf`/RAW directly, zoom/scrub, select by sample or zero-crossing, cut/copy/paste/trim/fade/normalize/DSP, unlimited copy-on-write Undo, and atomic Smart Save.
2. **Synchronized analysis & annotation** (Sonic Visualiser / WaveSurfer): multi-layer synchronized STFT spectrogram, F0 pitch contour, RMS/LUFS/power and formant curves, plus multi-tier time-instant/region/transcription annotations (Audacity labels `.txt`, Praat `.TextGrid`, `.srt`/`.vtt`, Org-mode tables) synced with SoundCraft markers.
3. **Multitrack / clip DAW, MIDI, and plugins** (Audacity / SoundCraft): multitrack sessions (`.scraft`), Shuffle/Slip/Spot/Grid edit modes, Smart/Selector/Grabber/Trim/Pencil/Zoom/Scrubber tools, playlists/comping, fades/crossfades, automation, mixer (inserts/sends/busses/aux/master/VCA/PDC), 30+ built-in DSP/AudioSuite effects, CLAP/VST3/AU headless plugin hosting, basic MIDI track display, and recording (punch-in/loop/monitoring).

## 2. Crate and Module Architecture

Follows the exact `photo-dyn` / `vector-dyn` external-engine pattern. `Makefile` discovers `rust/audio-dyn` automatically (`make module-audio` -> `lisp/office-reader-audio-dyn.{dylib,so}`).

### 2.1 Rust Layer (`rust/audio-dyn`)

- Depends on `emacs = "0.23"`, `office-common = { path = "../office-common" }`, `serde_json`, `rayon`, `rustfft`, `image` (PNG/RGBA), and headless `soundcraft` crates (strictly below `soundcraft-ui-egui`, so zero GUI/egui dependency):
  - `soundcraft-engine`, `soundcraft-mix`, `soundcraft-dsp`, `soundcraft-playback`, `soundcraft-model`, `soundcraft-time`, `soundcraft-midi`
  - `soundcraft-clap-host`, `soundcraft-vst3-host`, `soundcraft-au-host`
  - `craft-audio` (with `decode`, `lossless-encode`, `peaks`, `serde`) from `storytold/craft-libs` (`33da5638d0064983fb747f023e9b7e7e5aec3ada`)
- Note: carry `[profile.dev.package.symphonia-bundle-flac] overflow-checks = false` as in upstream `soundcraft/Cargo.toml`.

Internal modules of `rust/audio-dyn/src/`:

| Module | Responsibility |
|---|---|
| `lib.rs` | `#[emacs::module(name = "office-reader-audio-dyn", separator = "-")]`, panic-guarded FFI (`office_common::guard`), `user-ptr` `RefCell` session handle. |
| `session.rs` | Wraps `soundcraft-engine` session, source metadata (original file path/format, flat-file flag for Smart Save), dirty state, command execution, undo/redo, pointer tool dispatch, and MIDI/video pass-through preservation. |
| `playback.rs` | Wraps `soundcraft-playback` (CoreAudio/WASAPI/ALSA) with **lazy device initialization** and **headless/CI safe fallback**. Exposes play/pause/stop/seek/loop/scrub/speed-pitch, punch-in/loop recording, real-time playhead sample position, and atomic peak/RMS/LUFS meter snapshots. |
| `render.rs` | Unified viewport canvas renderer producing pixel-aligned RGBA/PNG stacks: Time Ruler + Audio Track Waveforms (multi-res peak cache) + MIDI Track piano-roll overview + STFT Spectrogram + F0 Pitch/Power/Formant overlays + Annotation Tiers + Selection + Playhead. Implements **tiered redraw**: caches the static RGBA base image and composites only the playhead vertical line + scrub marker during playback for low-overhead 15–30fps updates. |
| `analysis.rs` | Background analysis jobs via `office_common::job` (progress, cancel, non-polling Emacs wakeup): STFT spectrogram (Hann/Hamming/Blackman, linear/log/Mel frequency scale, configurable window/hop/colormap), F0 pitch estimation (YIN/MPM), RMS/LUFS/power envelope, and LPC formant tracking. |
| `tiers.rs` | Multi-tier annotation model (time instants, time regions, labeled transcription segments) bidirectionally synced with SoundCraft Memory Locations/markers. Parsers/writers for Audacity `.txt`, Praat `.TextGrid`, `.srt`, `.vtt`, and JSON/Org-table interchange. |
| `encode.rs` | Smart Save & multi-format exporter: SoundCraft native (`.scraft`, WAV/BWF/RF64, AIFF/AIFC, FLAC 16/24/32f), built-in Rust/crate encoders (RAW PCM `s16/s24/s32/f32/u8` LE/BE, MP3, Ogg Vorbis), and optional `ffmpeg` subprocess pipe fallback (AAC/M4A/Opus/CAF/ALAC) with atomic file replacement (`office_common::atomic`). |
| `plugins.rs` | Headless CLAP/VST3/AU plugin scanner, parameter schema serializer (mapped to `office-reader-params` JSON schema), preset load/save, and AudioSuite/insert binding. |
| `pcm_ffi.rs` | Snd-style raw PCM sample access: read/write `f32` channel sample slices for the active selection/track range, integrated with SoundCraft's copy-on-write Undo stack as a single undoable step. |

### 2.2 Emacs Lisp Layer (`lisp/`)

| File | Responsibility |
|---|---|
| `lisp/office-reader.el` | Register `'audio` format: `.scraft` claimed by default in `auto-mode-alist`; plain audio extensions (`.wav`, `.flac`, `.aiff`, `.aif`, `.mp3`, `.ogg`, `.opus`, `.m4a`, `.aac`, `.caf`, `.pcm`, `.raw`) controlled via opt-in `office-reader-audio-takeover-extensions` (matching `office-reader-photo-takeover-extensions`), plus `office-reader-audio-open`. |
| `lisp/office-reader-audio.el` | Major mode `office-reader-audio-mode`, `office-reader-backend-*` methods, unified viewport display, tiered playback timer (`office-reader-audio-playback-fps`), mouse pointer tools + first-class keyboard-centric Snd/Emacs/Evil commands, zero-crossing/sample/marker navigation, Snd-style Elisp PCM DSP helpers (`office-reader-audio-map-samples`), and Org-mode timestamp link/table helpers. |
| `lisp/office-reader-audio-panes.el` | Four toggleable right-side panes: (1) `Tracks/Mixer` (volume, pan, mute, solo, inserts/FX rack, presets), (2) `Layers/Analysis` (waveform/spectrogram/pitch/formant/MIDI visibility, FFT/colormap settings, live Peak/LUFS meters), (3) `Labels/Tiers` (markers, regions, transcription segments with click-jump and inline Emacs text editing), (4) `Info/Metadata` (sample rate, bit depth, channels, BWF/ID3/Vorbis tags, audio health). |
| `lisp/office-reader-audio-params.el` | `office-reader-params` integration for SoundCraft 30+ built-in DSP/AudioSuite effects and CLAP/VST3/AU headless plugins, with **real-time selection-loop audition** preview. |
| `lisp/office-reader-audio-process.el` | Headless batch pipeline (matching `office-reader-photo-process.el`) for directory/file-list normalize, trim, strip silence, resample, FX chains, and transcoding. |
| `lisp/office-reader-formats.el` | Save As (`save`) and Export (`export`) format entries for `.scraft`, WAV/BWF/RF64, AIFF, FLAC, RAW PCM, MP3, OGG, and optional `ffmpeg`-backed M4A/AAC/Opus/CAF, plus label/transcription exports (`.txt`, `.TextGrid`, `.srt`, `.vtt`, `.org`). |

### 2.3 Command Map, CLI, and MCP

- `command-map/engines/audio.json`: generated snapshot of `soundcraft-engine` commands + `audio-dyn` analysis/tier/plugin/transport commands.
- `command-map/audio.eld`: Korean/English labels, Emacs/macOS/CUA/Evil bindings, menu bar, header-line tool strip, Transient ribbon (`C-c .` / `?`), context menu, and Embark actions.
- `command-map/targets.eld`: add `audio` targets:
  - `:context (timeline track clip selection marker label-tier ruler mixer-strip plugin-slot)`
  - `:embark (office-audio office-audio-selection office-audio-track office-audio-clip office-audio-label)`
- `office-reader-cli.el` and `office-reader-mcp.el`: inherit `info`, `structure` (tracks/markers/tiers), `render` (viewport PNG), `commands`, `exec`, `convert`, `query`, and `annotate` (label tiers) automatically through `office-reader-ops`.

## 3. Core Behavioral Contracts

### 3.1 Smart Save and Export Semantics

| Opened Source | Session State at `C-x C-s` | Behavior |
|---|---|---|
| `.scraft` | Any | Atomic save as `.scraft` project. |
| `.wav` / `.aiff` / `.flac` | Single audio track, flat (no unsaved multitrack/non-destructive FX graph) | Atomic overwrite in original lossless format. |
| `.wav` / `.aiff` / `.flac` | Multitrack tracks, MIDI, or non-destructive mixer/FX added | Prompt Save As (`.scraft` project to preserve structure, or Export/Bounce to flatten). |
| Lossy / container (`.mp3`, `.ogg`, `.m4a`, `.opus`, `.caf`, `.mp4`, `.mov`) | Any | Source is read-only for in-place overwrite; `C-x C-s` prompts Save As (`.scraft`, `.wav`, `.flac`, or explicit re-encode to `.mp3`/`.ogg`). |
| RAW PCM (`.raw`, `.pcm`) | Prompted import params (rate/ch/sample-fmt/endian) | Atomic write with matching RAW PCM parameters or Save As. |

### 3.2 Playback, Recording, and Tiered Redraw

- **Lazy device init**: Opening a file, inspecting, rendering, running DSP/analysis, or running CLI/MCP/ERT tests never requires an audio device. `soundcraft-playback` opens the OS audio stream only on `play`, `audition`, or `record`.
- **Tiered redraw**:
  - `render-viewport` renders and caches the static base RGBA buffer `(t0, t1, w, h, layers_mask, revision)`.
  - During playback, Emacs timer (`office-reader-audio-playback-fps`, default `20`, `0` disables canvas playhead updates for terminal/low-power setups) calls `render-playhead` which copies/blits only the playhead line onto the cached base image (or SVG overlay) and reads atomic meter/timecode state.
  - Auto-scroll / page-follow advances `(t0, t1)` when playhead crosses the right edge.

### 3.3 Keyboard-First (Snd/Emacs) + Pointer Parity

- Every pointer tool action (Smart, Selector, Grabber, Trim, Pencil, Zoom, Scrubber) has a first-class keyboard/Evil equivalent:
  - Transport: `SPC` play/pause, `S-SPC` play selection, `l` toggle loop, `r` record/punch-in, `[` / `]` speed/rate step.
  - Navigation & Selection: `h`/`l` or `C-b`/`C-f` step by grid/frame/sample, `z` snap to zero-crossing, `i`/`o` set selection In/Out, `m` drop marker, `M-n`/`M-p` jump marker/label, `+`/`-`/`=` zoom time & vertical amplitude.
  - Editing: `s` split/separate at playhead/selection, `x`/`d` delete/cut, `y`/`p` copy/paste, `f` fade in/out/crossfade, `u`/`C-r` undo/redo.
  - Snd-style Elisp scripting: `(office-reader-audio-read-samples track start len)` and `(office-reader-audio-write-samples track start vector label)` allow arbitrary Elisp DSP transforms as single undoable edits.

### 3.4 Org-Mode Integration

- Custom link `[[audio:/path/to/file.wav::01:23.5-01:45.0][Quote]]` opens the buffer at the exact range and optionally plays the selection.
- Export active label/transcription tier to an Org table (`| Start | End | Tier | Text |`) and import edits back into the live tier.

## 4. Parked Empirical Checks (to verify during implementation)

1. **Audio thread safety in Emacs `cdylib`**: Verify `soundcraft-playback` (`cpal`/CoreAudio on macOS, ALSA on Linux) cleanly starts, stops, and drops audio streams inside an Emacs dynamic module without main-thread deadlock or process-exit crash.
2. **Playhead redraw encoding benchmark**: Compare cached-RGBA PNG re-encode vs uncompressed PPM/BMP vs SVG `<image>` + `<line>` overlay in GUI Emacs at 20–30fps to pick the lowest-latency path.
3. **CLAP/VST3/AU headless stability**: Verify scanning and parameter enumeration of system plugins does not crash Emacs on malformed third-party plugins (isolate or guard panic/timeout).
