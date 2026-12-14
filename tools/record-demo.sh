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
(defvar demo-dir (getenv "DEMO_WORK"))
(defvar demo-idx 0)
(setq inhibit-startup-screen t
      use-dialog-box nil
      default-directory (file-name-as-directory demo-root)
      office-reader-label-language 'ko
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
        ;; 1. HWPX view + edit toggle
        (find-file (expand-file-name "test/fixtures/hwp/sample.hwpx" demo-root))
        (demo-snap "HWPX (rhwp) — Read-only View" 1.0)
        (read-only-mode -1)
        (demo-snap "HWPX (rhwp) — Live Edit Mode [EDIT]" 0.9)
        ;; 2. PDF Korean + forms
        (find-file (expand-file-name "test/fixtures/pdf/korean-hwp-form.pdf" demo-root))
        (demo-snap "PDF (pdfcraft) — Korean Rendering & Forms" 1.0)
        ;; 3. Word DOCX
        (find-file (expand-file-name "test/fixtures/word/sample.docx" demo-root))
        (demo-snap "DOCX (wordcraft) — High-Fidelity Page Layout" 1.0)
        ;; 4. Excel XLSX spreadsheet UI
        (find-file (expand-file-name "test/fixtures/grid/rich.xlsx" demo-root))
        (demo-snap "XLSX (gridcraft) — Native Spreadsheet UI" 1.0)
        ;; 5. PowerPoint PPTX single view -> deck layout
        (find-file (expand-file-name "test/fixtures/deck/rich.pptx" demo-root))
        (demo-snap "PPTX (deckcraft) — Full-Window Slide" 1.0)
        (when (fboundp 'office-reader-deck-toggle-layout)
          (office-reader-deck-toggle-layout)
          (demo-snap "PPTX (deckcraft) — Deck Layout (Thumbnails + Slide + Notes)" 1.0))
        ;; 6. EPUB Korean
        (delete-other-windows)
        (find-file (expand-file-name "test/fixtures/epub/epub3-ko.epub" demo-root))
        (demo-snap "EPUB (rbook) — Korean E-Book Reader" 1.0)
        ;; 7. Comic CBZ
        (find-file (expand-file-name "test/fixtures/comic/sample.cbz" demo-root))
        (demo-snap "Comic (CBZ) — Spread & Manga Reader" 1.0)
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
