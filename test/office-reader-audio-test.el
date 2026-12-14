;;; office-reader-audio-test.el --- Tests for SoundCraft audio mode -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-audio)
(require 'office-reader-audio-panes)
(require 'office-reader-audio-params)
(require 'office-reader-audio-process)

(defun office-reader-audio-test--skip-without-module ()
  "Skip unless `office-reader-audio-dyn' is built."
  (condition-case nil
      (office-reader-require-module 'audio)
    (error
     (if (member "audio" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")))
         (ert-fail "audio module required but missing")
       (ert-skip "office-reader-audio-dyn not built")))))

(defun office-reader-audio-test--write-wav (file &optional freq)
  "Write a short 0.25s 44100Hz mono 16-bit PCM sine WAV to FILE."
  (let* ((sr 44100)
         (frames (/ sr 4))
         (f (or freq 440.0))
         (data-bytes (* frames 2))
         (u16 (lambda (n) (unibyte-string (logand n 255) (logand (ash n -8) 255))))
         (u32 (lambda (n) (unibyte-string (logand n 255) (logand (ash n -8) 255)
                                          (logand (ash n -16) 255) (logand (ash n -24) 255)))))
    (let ((coding-system-for-write 'no-conversion))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert "RIFF" (funcall u32 (+ 36 data-bytes)) "WAVEfmt "
                (funcall u32 16) (funcall u16 1) (funcall u16 1)
                (funcall u32 sr) (funcall u32 (* sr 2))
                (funcall u16 2) (funcall u16 16)
                "data" (funcall u32 data-bytes))
        (dotimes (i frames)
          (let* ((s (* 0.5 (sin (* 2.0 float-pi f (/ (float i) sr)))))
                 (v (round (* s 32767.0)))
                 (u (if (< v 0) (+ v 65536) v)))
            (insert (funcall u16 u))))
        (write-region nil nil file nil 'silent)))))

(ert-deftest office-reader-audio-registration-and-formats ()
  "Audio format is registered with .scraft default and opt-in takeover."
  (should (assq 'audio office-reader-formats))
  (should (office-reader-save-formats-for 'audio 'save))
  (should (office-reader-save-formats-for 'audio 'export)))

(ert-deftest office-reader-audio-end-to-end ()
  "Open WAV, analyze pitch, edit via Snd PCM FFI + undo, tiers Org, panes, Smart Save, batch."
  (office-reader-audio-test--skip-without-module)
  (let* ((dir (make-temp-file "office-reader-audio-test-" t))
         (wav (expand-file-name "tone.wav" dir))
         (mp3 (expand-file-name "tone.mp3" dir))
         (raw (expand-file-name "tone.raw" dir))
         (scraft (expand-file-name "tone.scraft" dir))
         (batch-out (expand-file-name "batch.wav" dir)))
    (unwind-protect
        (progn
          (office-reader-audio-test--write-wav wav 440.0)
          (let ((buf (find-file-noselect wav)))
            (unwind-protect
                (with-current-buffer buf
                  (office-reader-audio-mode)
                  (should (derived-mode-p 'office-reader-audio-mode))
                  (should (= (office-reader-audio-dyn-sample-rate office-reader--doc) 44100))
                  ;; Analysis
                  (let ((summary (office-reader-audio-analyze)))
                    (should (plist-get summary :hasSpectrogram))
                    (should (< (abs (- (plist-get summary :medianPitchHz) 440.0)) 20.0)))
                  ;; Snd-style Elisp PCM transform + undo
                  (let* ((before (office-reader-audio-read-samples 0 100 8))
                         (orig (car (car (plist-get before :samples)))))
                    (office-reader-audio-map-samples (lambda (_s _c _i) 0.0) 0 100 8 "Zero 8")
                    (let ((after (office-reader-audio-read-samples 0 100 8)))
                      (should (= (car (car (plist-get after :samples))) 0.0)))
                    (office-reader-backend-undo 'audio office-reader--doc)
                    (let ((undone (office-reader-audio-read-samples 0 100 8)))
                      (should (< (abs (- (car (car (plist-get undone :samples))) orig)) 1e-3))))
                  ;; Labels + Org round-trip
                  (office-reader-audio-add-label "A4 tone" "Speech")
                  (let ((org (office-reader-audio-export-tiers-org)))
                    (should (string-match-p "A4 tone" org)))
                  ;; Built-in plugins list
                  (should (>= (length (office-reader-audio-params-list-plugins nil)) 20))
                  ;; Multi-format save/export
                  (office-reader-audio-dyn-save office-reader--doc mp3 "mp3" "{}" t)
                  (office-reader-audio-dyn-save office-reader--doc raw "raw" "{}" t)
                  (office-reader-audio-dyn-save office-reader--doc scraft "scraft" "{}" t)
                  (should (> (file-attribute-size (file-attributes mp3)) 0))
                  (should (> (file-attribute-size (file-attributes raw)) 0))
                  (should (> (file-attribute-size (file-attributes scraft)) 0))
                  ;; Mode inheritance, page-count, outline, search, and 4 side panes
                  (should (derived-mode-p 'office-reader-mode))
                  (should (= office-reader--page-count 1))
                  (should (office-reader-backend-outline 'audio office-reader--doc))
                  (should (office-reader-backend-search 'audio office-reader--doc "A4" nil 10))
                  (should (buffer-live-p (office-reader-audio-panes-tracks)))
                  (should (buffer-live-p (office-reader-audio-panes-layers)))
                  (should (buffer-live-p (office-reader-audio-panes-labels)))
                  (should (buffer-live-p (office-reader-audio-panes-info)))
                  ;; Multi-tier Org round-trip preserves Tier column and | pipe
                  (office-reader-audio-add-label "A|B pipe" "TierTwo")
                  (let* ((org-txt (office-reader-audio-export-tiers-org))
                         (imp (office-reader-audio-import-tiers-org org-txt)))
                    (should (string-match-p "TierTwo" org-txt))
                    (should (>= (plist-get imp :imported) 2)))
                  ;; Smart Save rejects non-flat overwrite (tiers present), allows Save As to new file
                  (should-error (office-reader-backend-save 'audio office-reader--doc wav "wav")
                                :type 'user-error)
                  (let ((copy-scraft (expand-file-name "saved-as.scraft" dir)))
                    (office-reader-backend-save 'audio office-reader--doc copy-scraft "scraft")
                    (should (file-exists-p copy-scraft))))
              (when (buffer-live-p buf) (kill-buffer buf))))
          ;; Headerless RAW PCM open works without crashing
          (let ((raw-buf (office-reader-audio-open-raw raw 44100 1 "s16" "le")))
            (unwind-protect
                (with-current-buffer raw-buf
                  (should (derived-mode-p 'office-reader-audio-mode))
                  (should (> (office-reader-audio-dyn-duration office-reader--doc) 0.1)))
              (when (buffer-live-p raw-buf) (kill-buffer raw-buf))))
          ;; Headless batch normalize actually boosts -6dB sine toward -1dB (no false-green!)
          (let ((res (office-reader-audio-process-file wav batch-out '((:op "normalize" :params (:targetDb -1.0))))))
            (should (file-exists-p batch-out))
            (should (plist-get res :saved))
            (let* ((doc-in (office-reader-audio-dyn-open wav))
                   (doc-out (office-reader-audio-dyn-open batch-out))
                   (peak-in (apply #'max (mapcar #'abs (car (plist-get (office-reader-audio--json (office-reader-audio-dyn-read-samples doc-in 0 0 2000)) :samples)))))
                   (peak-out (apply #'max (mapcar #'abs (car (plist-get (office-reader-audio--json (office-reader-audio-dyn-read-samples doc-out 0 0 2000)) :samples))))))
              (should (> peak-out (+ peak-in 0.2))))))
      (delete-directory dir t))))

(provide 'office-reader-audio-test)
;;; office-reader-audio-test.el ends here
