#!/bin/sh
# Capture a real live GUI Emacs demo of emacs-office-reader into assets/demo.gif.
# Runs screencapture directly from the calling terminal shell (so only the
# terminal needs macOS Screen Recording permission, not Emacs.app).
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="${1:-$ROOT/assets/demo.gif}"
EMACS_BIN="${OFFICE_READER_GUI_EMACS:-/opt/homebrew/opt/emacs-plus@31/Emacs.app/Contents/MacOS/Emacs}"
if [ ! -x "$EMACS_BIN" ]; then
  EMACS_BIN="/Applications/Emacs.app/Contents/MacOS/Emacs"
fi
[ -x "$EMACS_BIN" ] || { echo "record-demo: GUI Emacs not found" >&2; exit 1; }
command -v ffmpeg >/dev/null 2>&1 || { echo "record-demo: ffmpeg not found" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/demo.el" <<'ELISP'
(defvar demo-root (getenv "DEMO_ROOT"))
(defvar demo-samples (or (getenv "DEMO_SAMPLES")
                         "/Users/gglee/.omnia/profiles/agy/orn/.gemini/antigravity-cli/brain/b1756e9a-dea1-49a1-9d1d-57d289070239/scratch/demo-samples"))
(defvar demo-dir (getenv "DEMO_WORK"))
(defvar demo-idx 0)
(defun demo-pick (sample-name fallback-rel)
  (let ((cand (and demo-samples (expand-file-name sample-name demo-samples))))
    (if (and cand (file-exists-p cand))
        cand
      (expand-file-name fallback-rel demo-root))))
(setq inhibit-startup-screen t
      use-dialog-box nil
      default-directory (file-name-as-directory demo-root)
      office-reader-label-language 'en
      office-reader-root-directory demo-root
      office-reader-module-directory (expand-file-name "lisp" demo-root))
(tool-bar-mode -1)
(scroll-bar-mode -1)
(set-frame-size (selected-frame) 118 38)
(load-theme 'modus-vivendi t)
(add-to-list 'load-path (expand-file-name "lisp" demo-root))
(require 'office-reader)

(defun demo-snap (label &optional delay)
  (message "emacs-office-reader — %s" label)
  (redisplay t)
  (sit-for (or delay 0.8))
  (setq demo-idx (1+ demo-idx))
  (let ((req (expand-file-name "snap.req" demo-dir))
        (done (expand-file-name "snap.done" demo-dir)))
    (ignore-errors (delete-file done))
    (with-temp-file req
      (insert (format "%d %02d\n" (emacs-pid) demo-idx)))
    (let ((deadline (+ (float-time) 15.0)))
      (while (and (not (file-exists-p done)) (< (float-time) deadline))
        (sleep-for 0.05)))
    (unless (file-exists-p done)
      (error "Timed out waiting for shell screencapture of frame %02d" demo-idx))))

(defun demo-run ()
  (condition-case err
      (progn
        (redisplay t)
        (sit-for 0.8)
        ;; 1. HWPX real Korean official document + edit mode toggle
        (find-file (expand-file-name "test/fixtures/hwp/upstream/field-multipara-clickhere.hwpx" demo-root))
        (delete-other-windows)
        (when (fboundp 'office-reader-fit-width) (ignore-errors (office-reader-fit-width)))
        (demo-snap "HWPX (rhwp) — Korean Official Document [RO]" 1.0)
        (read-only-mode -1)
        (demo-snap "HWPX (rhwp) — Live Edit Mode [EDIT]" 0.9)
        ;; 2. PDF — Attention Is All You Need (fit width)
        (find-file (demo-pick "attention-is-all-you-need.pdf" "test/fixtures/pdf/korean-hwp-form.pdf"))
        (delete-other-windows)
        (when (fboundp 'office-reader-fit-width) (ignore-errors (office-reader-fit-width)))
        (demo-snap "PDF (pdfcraft) — Attention Is All You Need" 1.0)
        ;; 3. Word DOCX — Elsevier SoftwareX Academic Paper Template (fit width)
        (find-file (demo-pick "elsevier-paper.docx" "test/fixtures/word/sample.docx"))
        (delete-other-windows)
        (when (fboundp 'office-reader-fit-width) (ignore-errors (office-reader-fit-width)))
        (demo-snap "DOCX (wordcraft) — Elsevier Academic Paper" 1.2)
        ;; 4. Excel XLSX — Microsoft Financial Sample Workbook
        (find-file (demo-pick "microsoft-financial.xlsx" "test/fixtures/grid/rich.xlsx"))
        (delete-other-windows)
        (goto-char (point-min))
        (demo-snap "XLSX (gridcraft) — Microsoft Financial Sample" 1.0)
        ;; 5. PowerPoint PPTX single view -> deck layout (slide 3 diagram)
        (find-file (expand-file-name "test/fixtures/deck/rich.pptx" demo-root))
        (delete-other-windows)
        (demo-snap "PPTX (deckcraft) — Full-Window Slide" 1.0)
        (when (fboundp 'office-reader-deck-toggle-layout)
          (office-reader-deck-toggle-layout)
          (when (fboundp 'office-reader-goto-page) (ignore-errors (office-reader-goto-page 3)))
          (demo-snap "PPTX (deckcraft) — Deck Layout (Thumbnails + Slide + Notes)" 1.0))
        ;; 6. EPUB — Alice's Adventures in Wonderland (Chapter 1 text)
        (find-file (demo-pick "alice-in-wonderland.epub" "test/fixtures/epub/epub3-ko.epub"))
        (delete-other-windows)
        (when (fboundp 'office-reader-epub-next-chapter)
          (ignore-errors (office-reader-epub-next-chapter))
          (ignore-errors (office-reader-epub-next-chapter)))
        (demo-snap "EPUB (rbook) — Alice's Adventures in Wonderland" 1.0)
        ;; 7. Comic CBZ — Winsor McCay's Little Nemo (1905)
        (find-file (demo-pick "little-nemo-real.cbz" "test/fixtures/comic/sample.cbz"))
        (delete-other-windows)
        (when (fboundp 'office-reader-comic-toggle-double-page)
          (ignore-errors (office-reader-comic-toggle-double-page)))
        (demo-snap "Comic (CBZ) — Little Nemo in Slumberland (Spread)" 1.0)
        ;; 8. DjVu — In Flanders Fields (1921, poem page 7, fit width)
        (find-file (expand-file-name "test/fixtures/djvu/in-flanders-fields-1921.djvu" demo-root))
        (delete-other-windows)
        (when (fboundp 'office-reader-goto-page) (ignore-errors (office-reader-goto-page 7)))
        (when (fboundp 'office-reader-fit-width) (ignore-errors (office-reader-fit-width)))
        (demo-snap "DjVu (djvu-rs) — In Flanders Fields (1921)" 1.0)
        ;; 9. Vector — Dusk Poster artwork
        (find-file (expand-file-name "test/fixtures/vector/dusk-poster.vectorcraft" demo-root))
        (delete-other-windows)
        (demo-snap "Vector (vectorcraft) — Poster Artwork & Layers" 1.0)
        ;; 10. Audio — J.S. Bach Cello Suite No. 1 Prelude (Waveform + Spectrogram)
        (find-file (demo-pick "bach-cello-suite-1.ogg" "test/fixtures/audio/sample.scraft"))
        (unless (derived-mode-p 'office-reader-audio-mode)
          (office-reader-audio-mode))
        (delete-other-windows)
        (when (fboundp 'office-reader-audio-toggle-layer)
          (ignore-errors (office-reader-audio-toggle-layer "spectrogram")))
        (demo-snap "Audio (soundcraft) — J.S. Bach Cello Suite No. 1" 1.2)
        (with-temp-file (expand-file-name "all.done" demo-dir) (insert "ok\n"))
        (kill-emacs 0))
    (error
     (with-temp-file (expand-file-name "error.txt" demo-dir)
       (insert (format "%S\n" err)))
     (with-temp-file (expand-file-name "all.done" demo-dir) (insert "err\n"))
     (kill-emacs 1))))

(run-with-idle-timer 0.4 nil #'demo-run)
ELISP

(cd "$ROOT" && DEMO_ROOT="$ROOT" DEMO_WORK="$WORK" "$EMACS_BIN" -Q -l "$WORK/demo.el") &
EMACS_WRAP_PID=$!

WID=""
while [ ! -f "$WORK/all.done" ]; do
  if [ -f "$WORK/snap.req" ]; then
    read -r EPID IDX < "$WORK/snap.req"
    rm -f "$WORK/snap.req"
    if [ -z "$WID" ]; then
      WID=$(swift -e "import CoreGraphics; let pid = $EPID; let wins = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as! [[String: Any]]; for w in wins { if (w[kCGWindowOwnerPID as String] as? Int) == pid, let b = w[kCGWindowBounds as String] as? [String: Any], (b[\"Height\"] as? Double ?? 0) > 200 { print(w[kCGWindowNumber as String]!); break } }")
    fi
    if [ -z "$WID" ]; then
      echo "record-demo: could not find Emacs CGWindowID for pid $EPID" >&2
      break
    fi
    if ! screencapture -x -o -l "$WID" "$WORK/frame-$IDX.png"; then
      echo "record-demo: screencapture failed — grant Screen Recording permission to your terminal" >&2
      break
    fi
    touch "$WORK/snap.done"
  fi
  sleep 0.05
done

wait "$EMACS_WRAP_PID" || true

if [ -f "$WORK/error.txt" ]; then
  echo "record-demo error: $(cat "$WORK/error.txt")" >&2
  exit 1
fi
if [ ! -f "$WORK/frame-01.png" ]; then
  echo "record-demo: no frames captured" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"
ffmpeg -y -framerate 0.65 -i "$WORK/frame-%02d.png" \
  -vf "scale=1080:-1:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=192:stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=3" \
  -loop 0 "$OUT"
echo "record-demo: wrote $OUT ($(du -h "$OUT" | awk '{print $1}'))"
