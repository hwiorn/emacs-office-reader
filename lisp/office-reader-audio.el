;;; office-reader-audio.el --- Audio view, analysis, and edit mode (SoundCraft) -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-audio-mode' views, analyses, annotates, edits, mixes, and scripts
;; audio files and `.scraft' projects via the SoundCraft engine (`office-reader-audio-dyn').
;;
;; Three unified axes:
;; 1. Single-file fast waveform editing (mhWaveEdit / Eko / Snd) with Smart Save
;; 2. Synchronized analysis (STFT spectrogram, F0 pitch, power, formants) and
;;    multi-tier labels/transcriptions (Sonic Visualiser / WaveSurfer / Org-mode)
;; 3. Multitrack / clip DAW, MIDI overview, 30+ built-in DSP, and CLAP/VST3/AU
;;    headless plugins (Audacity / SoundCraft)
;;
;; Both mouse pointer tools and keyboard-centric Snd/Emacs/Evil workflows are
;; first-class.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)
(require 'office-reader-params)
(require 'office-reader-results)

(declare-function office-reader-audio-dyn-open "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-open-raw "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-new "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-inspect "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-duration "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-sample-rate "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-modified-p "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-source-read-only-p "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-smart-save-flat-p "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-commands "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-execute "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-undo "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-redo "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-undo-history "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-render-viewport "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-render-playhead "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-render-overview "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-play "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-stop "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-seek "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-set-speed "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-playback-state "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-record "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-analyze "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-analyze-async "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-job-poll "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-job-cancel "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-snap-zero-crossing "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-tiers-op "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-plugins-list "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-plugin-params "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-read-samples "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-write-samples "office-reader-audio-dyn")
(declare-function office-reader-audio-dyn-save "office-reader-audio-dyn")
(declare-function office-reader-audio-panes-refresh "office-reader-audio-panes")
(declare-function office-reader-audio-panes-kill "office-reader-audio-panes")
(declare-function office-reader-audio-panes-tracks "office-reader-audio-panes")
(declare-function office-reader-audio-panes-layers "office-reader-audio-panes")
(declare-function office-reader-audio-panes-labels "office-reader-audio-panes")
(declare-function office-reader-audio-panes-info "office-reader-audio-panes")
(declare-function office-reader-audio-params-open-plugin "office-reader-audio-params")
(declare-function office-reader-save-as "office-reader-formats")
(declare-function office-reader-export "office-reader-formats")

(defgroup office-reader-audio nil
  "Audio (SoundCraft) mode of office-reader."
  :group 'office-reader
  :prefix "office-reader-audio-")

(defcustom office-reader-audio-dark t
  "Non-nil renders the audio timeline canvas in dark theme."
  :type 'boolean)

(defcustom office-reader-audio-playback-fps 20
  "Frames per second for tiered playhead redraw during playback (0 disables canvas updates)."
  :type 'integer)

(defcustom office-reader-audio-colormap "magma"
  "Spectrogram colormap name (`magma' or `gray')."
  :type '(choice (const "magma") (const "gray")))

(defcustom office-reader-audio-zero-crossing-ms 20.0
  "Search window in milliseconds for zero-crossing snapping."
  :type 'number)

(defcustom office-reader-audio-zoom-factor 1.5
  "Multiplier for horizontal timeline zoom commands."
  :type 'number)

(defconst office-reader-audio--tools
  '(smart selector grabber trim pencil zoom scrubber)
  "Pointer tools mirrored from SoundCraft.")

;;;; Buffer-local state

(defvar-local office-reader-audio--info nil "Last parsed `inspect' plist.")
(defvar-local office-reader-audio--duration 0.0 "Total duration in seconds.")
(defvar-local office-reader-audio--start-sec 0.0 "Viewport left edge in seconds.")
(defvar-local office-reader-audio--end-sec 1.0 "Viewport right edge in seconds.")
(defvar-local office-reader-audio--dark t "Active dark theme flag.")
(defvar-local office-reader-audio--tool 'smart "Active pointer tool.")
(defvar-local office-reader-audio--loop nil "Non-nil when loop playback is enabled.")
(defvar-local office-reader-audio--sel-in nil "Keyboard selection In mark in seconds.")
(defvar-local office-reader-audio--sel-out nil "Keyboard selection Out mark in seconds.")
(defvar-local office-reader-audio--layers
  '(:waveform t :spectrogram nil :pitch nil :power nil :formant nil :midi t :tiers t)
  "Active visualization layers in the unified viewport stack.")
(defvar-local office-reader-audio--timer nil "Playback refresh timer.")
(defvar-local office-reader-audio--analysis-timer nil "Async analysis polling timer.")
(defvar-local office-reader-audio--analysis-job-id nil "Active Rust async analysis job ID.")
(defvar-local office-reader-audio--source-file nil "Original visited file path for Smart Save vs Save As.")
(defvar-local office-reader-audio--playback-state nil "Last playback/meter plist.")
(defvar office-reader-audio--skip-auto-open nil "Dynamic flag preventing `office-reader-audio-mode' from calling `dyn-open' during `open-raw'.")
(defvar-local office-reader-audio--tracks-buffer nil)
(defvar-local office-reader-audio--layers-buffer nil)
(defvar-local office-reader-audio--labels-buffer nil)
(defvar-local office-reader-audio--info-buffer nil)
(defvar-local office-reader-audio--source nil "Audio buffer owning a side pane.")

;;;; Engine helpers

(defun office-reader-audio--doc ()
  "Return the audio document handle of the current buffer, or signal."
  (or office-reader--doc (user-error "No audio document in this buffer")))

(defun office-reader-audio--json (string)
  "Parse engine JSON STRING into Lisp plist/list."
  (office-reader--parse-json string))

(defun office-reader-audio--serialize (plist)
  "Serialize PLIST into a JSON string."
  (if plist
      (json-serialize plist :null-object nil :false-object :false)
    "{}"))

(defun office-reader-audio--bool (val)
  "Convert Lisp boolean VAL for `json-serialize'."
  (if val t :false))

(defun office-reader-audio--refresh-info ()
  "Reload session metadata and duration from the Rust module."
  (let ((doc (office-reader-audio--doc)))
    (setq office-reader-audio--info (office-reader-audio--json (office-reader-audio-dyn-inspect doc))
          office-reader-audio--duration (max 0.01 (office-reader-audio-dyn-duration doc)))
    (when (<= office-reader-audio--end-sec office-reader-audio--start-sec)
      (setq office-reader-audio--start-sec 0.0
            office-reader-audio--end-sec office-reader-audio--duration))))

(defun office-reader-audio--viewport-options (&optional width height)
  "Build JSON options plist for `render-viewport'."
  (let* ((w (or width (max 320 (- (window-body-width nil t) 16))))
         (h (or height (max 220 (- (window-body-height nil t) 32))))
         (l office-reader-audio--layers))
    (list :startSec (float office-reader-audio--start-sec)
          :endSec (float office-reader-audio--end-sec)
          :width w
          :height h
          :dark (office-reader-audio--bool office-reader-audio--dark)
          :colormap office-reader-audio-colormap
          :showPlayhead t
          :layers (list :waveform (office-reader-audio--bool (plist-get l :waveform))
                        :spectrogram (office-reader-audio--bool (plist-get l :spectrogram))
                        :pitch (office-reader-audio--bool (plist-get l :pitch))
                        :power (office-reader-audio--bool (plist-get l :power))
                        :formant (office-reader-audio--bool (plist-get l :formant))
                        :midi (office-reader-audio--bool (plist-get l :midi))
                        :tiers (office-reader-audio--bool (plist-get l :tiers))))))

(defun office-reader-audio--draw-png (png)
  "Display PNG unibyte bytes in the current audio buffer."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (if (display-graphic-p)
        (insert-image (create-image png 'png t :scale 1.0))
      (insert (format "Audio [%s] %.2fs @ %dHz (GUI required for waveform canvas)\n"
                      (or (file-name-nondirectory (or buffer-file-name "")) "untitled")
                      office-reader-audio--duration
                      (office-reader-audio-dyn-sample-rate office-reader--doc))))
    (goto-char (point-min))))

(defun office-reader-audio--redisplay ()
  "Render full unified viewport stack and update buffer display."
  (when office-reader--doc
    (let ((png (office-reader-audio-dyn-render-viewport
                office-reader--doc
                (office-reader-audio--serialize (office-reader-audio--viewport-options)))))
      (office-reader-audio--draw-png png)
      (office-reader-audio--update-header))))

(defun office-reader-audio--update-header ()
  "Update header-line with timecode, playback state, tool, and live peak/LUFS."
  (let* ((st office-reader-audio--playback-state)
         (pos (or (plist-get st :playheadSec) 0.0))
         (playing (plist-get st :playing))
         (rec (plist-get st :recording))
         (speed (or (plist-get st :speed) 1.0))
         (peak (or (plist-get st :peakDb) -120.0))
         (mode (if buffer-read-only "VIEW" "EDIT")))
    (setq header-line-format
          (format " [%s] %s %.3fs / %.3fs | %.2fx | Peak %.1f dB | Tool: %s | Loop: %s "
                  mode
                  (cond (rec "REC") (playing "PLAY") (t "STOP"))
                  pos office-reader-audio--duration speed peak
                  office-reader-audio--tool
                  (if office-reader-audio--loop "ON" "OFF")))))

(defun office-reader-audio--refresh-panes ()
  "Refresh any open audio side panes."
  (when (or (buffer-live-p office-reader-audio--tracks-buffer)
            (buffer-live-p office-reader-audio--layers-buffer)
            (buffer-live-p office-reader-audio--labels-buffer)
            (buffer-live-p office-reader-audio--info-buffer))
    (require 'office-reader-audio-panes)
    (office-reader-audio-panes-refresh (current-buffer))))

(defun office-reader-audio--sync ()
  "Synchronize Emacs buffer, modified flag, viewport, and panes after engine mutation."
  (when office-reader--doc
    (office-reader-audio--refresh-info)
    (set-buffer-modified-p (office-reader-audio-dyn-modified-p office-reader--doc))
    (office-reader-audio--redisplay)
    (office-reader-audio--refresh-panes)
    (force-mode-line-update)))

;;;; Playback timer (tiered redraw)

(defun office-reader-audio--stop-timer ()
  "Cancel active playback refresh timer."
  (when (timerp office-reader-audio--timer)
    (cancel-timer office-reader-audio--timer))
  (setq office-reader-audio--timer nil))

(defun office-reader-audio--playback-tick (buf)
  "Timer tick in BUF: fetch playback state and run fast tiered playhead redraw."
  (if (not (buffer-live-p buf))
      (dolist (tm timer-list)
        (when (and (eq (timer--function tm) #'office-reader-audio--playback-tick)
                   (equal (timer--args tm) (list buf)))
          (cancel-timer tm)))
    (with-current-buffer buf
      (when office-reader--doc
        (let* ((st (office-reader-audio--json (office-reader-audio-dyn-playback-state office-reader--doc)))
               (pos (or (plist-get st :playheadSec) 0.0)))
          (setq office-reader-audio--playback-state st)
          (if (not (plist-get st :playing))
              (progn
                (office-reader-audio--stop-timer)
                (office-reader-audio--update-header))
            ;; Page-follow when playhead crosses right viewport edge
            (when (and (> pos office-reader-audio--end-sec)
                       (< pos office-reader-audio--duration))
              (let ((span (- office-reader-audio--end-sec office-reader-audio--start-sec)))
                (setq office-reader-audio--start-sec pos
                      office-reader-audio--end-sec (min office-reader-audio--duration (+ pos span))))
              (office-reader-audio--redisplay))
            (when (and (> office-reader-audio-playback-fps 0) (display-graphic-p))
              (condition-case err
                  (office-reader-audio--draw-png
                   (office-reader-audio-dyn-render-playhead office-reader--doc))
                (error (message "office-reader-audio: playhead render failed: %s" (error-message-string err)))))
            (office-reader-audio--update-header)
            (office-reader-audio--refresh-panes)))))))

(defun office-reader-audio--start-timer ()
  "Start tiered playback timer according to `office-reader-audio-playback-fps'."
  (office-reader-audio--stop-timer)
  (let ((interval (if (> office-reader-audio-playback-fps 0)
                      (/ 1.0 (float office-reader-audio-playback-fps))
                    0.25)))
    (setq office-reader-audio--timer
          (run-with-timer interval interval #'office-reader-audio--playback-tick (current-buffer)))))

;;;; Interactive commands (Transport, Navigation, Selection, Editing, Analysis)

(defun office-reader-audio-play-toggle ()
  "Toggle audio playback."
  (interactive)
  (let* ((doc (office-reader-audio--doc))
         (st (office-reader-audio--json (office-reader-audio-dyn-playback-state doc))))
    (if (plist-get st :playing)
        (progn
          (office-reader-audio-dyn-stop doc)
          (office-reader-audio--stop-timer)
          (setq office-reader-audio--playback-state
                (office-reader-audio--json (office-reader-audio-dyn-playback-state doc)))
          (office-reader-audio--update-header))
      (office-reader-audio-dyn-play doc nil nil office-reader-audio--loop)
      (office-reader-audio--start-timer))))

(defun office-reader-audio-play-selection ()
  "Play active keyboard In/Out selection (or current viewport)."
  (interactive)
  (let ((doc (office-reader-audio--doc))
        (a (or office-reader-audio--sel-in office-reader-audio--start-sec))
        (b (or office-reader-audio--sel-out office-reader-audio--end-sec)))
    (office-reader-audio-dyn-play doc a b office-reader-audio--loop)
    (office-reader-audio--start-timer)))

(defun office-reader-audio-stop ()
  "Stop playback and recording."
  (interactive)
  (when office-reader--doc
    (office-reader-audio-dyn-stop office-reader--doc)
    (office-reader-audio--stop-timer)
    (setq office-reader-audio--playback-state
          (office-reader-audio--json (office-reader-audio-dyn-playback-state office-reader--doc)))
    (office-reader-audio--redisplay)))

(defun office-reader-audio-toggle-loop ()
  "Toggle loop playback."
  (interactive)
  (setq office-reader-audio--loop (not office-reader-audio--loop))
  (office-reader-audio--update-header)
  (message "Audio loop: %s" (if office-reader-audio--loop "ON" "OFF")))

(defun office-reader-audio-record-toggle ()
  "Toggle recording on armed tracks."
  (interactive)
  (let* ((doc (office-reader-audio--doc))
         (st (office-reader-audio--json (office-reader-audio-dyn-playback-state doc)))
         (next (not (plist-get st :recording))))
    (office-reader-audio-dyn-record doc next)
    (when next (office-reader-audio--start-timer))
    (office-reader-audio--update-header)))

(defun office-reader-audio-seek (sec)
  "Seek playhead to SEC seconds."
  (interactive "nSeek to seconds: ")
  (let ((pos (office-reader-audio-dyn-seek (office-reader-audio--doc) (float sec))))
    (setq office-reader-audio--playback-state
          (office-reader-audio--json (office-reader-audio-dyn-playback-state office-reader--doc)))
    (office-reader-audio--redisplay)
    pos))

(defun office-reader-audio-step-forward (&optional delta)
  "Step playhead forward by DELTA seconds (default 5% of viewport)."
  (interactive)
  (let* ((st (office-reader-audio--json (office-reader-audio-dyn-playback-state (office-reader-audio--doc))))
         (pos (or (plist-get st :playheadSec) 0.0))
         (step (or delta (* 0.05 (- office-reader-audio--end-sec office-reader-audio--start-sec)))))
    (office-reader-audio-seek (+ pos step))))

(defun office-reader-audio-step-backward (&optional delta)
  "Step playhead backward by DELTA seconds (default 5% of viewport)."
  (interactive)
  (let* ((st (office-reader-audio--json (office-reader-audio-dyn-playback-state (office-reader-audio--doc))))
         (pos (or (plist-get st :playheadSec) 0.0))
         (step (or delta (* 0.05 (- office-reader-audio--end-sec office-reader-audio--start-sec)))))
    (office-reader-audio-seek (max 0.0 (- pos step)))))

(defun office-reader-audio-snap-zero-crossing ()
  "Snap current playhead to nearest zero-crossing."
  (interactive)
  (let* ((doc (office-reader-audio--doc))
         (st (office-reader-audio--json (office-reader-audio-dyn-playback-state doc)))
         (pos (or (plist-get st :playheadSec) 0.0))
         (snapped (office-reader-audio-dyn-snap-zero-crossing doc pos office-reader-audio-zero-crossing-ms)))
    (office-reader-audio-seek snapped)
    (message "Snapped to zero-crossing: %.6fs" snapped)))

(defun office-reader-audio-set-in ()
  "Set selection In mark at current playhead."
  (interactive)
  (let* ((st (office-reader-audio--json (office-reader-audio-dyn-playback-state (office-reader-audio--doc))))
         (pos (or (plist-get st :playheadSec) 0.0)))
    (setq office-reader-audio--sel-in pos)
    (office-reader-audio--apply-selection)
    (message "Selection In: %.4fs" pos)))

(defun office-reader-audio-set-out ()
  "Set selection Out mark at current playhead."
  (interactive)
  (let* ((st (office-reader-audio--json (office-reader-audio-dyn-playback-state (office-reader-audio--doc))))
         (pos (or (plist-get st :playheadSec) 0.0)))
    (setq office-reader-audio--sel-out pos)
    (office-reader-audio--apply-selection)
    (message "Selection Out: %.4fs" pos)))

(defun office-reader-audio--apply-selection ()
  "Push In/Out selection to SoundCraft engine when both marks are set."
  (when (and office-reader-audio--sel-in office-reader-audio--sel-out)
    (let* ((sr (float (office-reader-audio-dyn-sample-rate office-reader--doc)))
           (a (min office-reader-audio--sel-in office-reader-audio--sel-out))
           (b (max office-reader-audio--sel-in office-reader-audio--sel-out)))
      (office-reader-audio-dyn-execute
       office-reader--doc "edit.select"
       (office-reader-audio--serialize (list :start (round (* a sr)) :end (round (* b sr)))))
      (office-reader-audio--redisplay))))

(defun office-reader-audio-set-speed (speed)
  "Set playback SPEED multiplier (0.25..4.0)."
  (interactive "nPlayback speed (0.25-4.0): ")
  (let ((sp (office-reader-audio-dyn-set-speed (office-reader-audio--doc) (float speed))))
    (setq office-reader-audio--playback-state
          (office-reader-audio--json (office-reader-audio-dyn-playback-state office-reader--doc)))
    (office-reader-audio--update-header)
    (message "Playback speed: %.2fx" sp)
    sp))

(defun office-reader-audio-speed-down ()
  "Decrease playback speed by 10%."
  (interactive)
  (let ((cur (or (plist-get office-reader-audio--playback-state :speed) 1.0)))
    (office-reader-audio-set-speed (max 0.25 (- cur 0.1)))))

(defun office-reader-audio-speed-up ()
  "Increase playback speed by 10%."
  (interactive)
  (let ((cur (or (plist-get office-reader-audio--playback-state :speed) 1.0)))
    (office-reader-audio-set-speed (min 4.0 (+ cur 0.1)))))

(defun office-reader-audio-jump-label (direction)
  "Jump playhead to next (DIRECTION > 0) or previous (DIRECTION < 0) label/marker."
  (let* ((st (office-reader-audio--json (office-reader-audio-dyn-playback-state (office-reader-audio--doc))))
         (pos (or (plist-get st :playheadSec) 0.0))
         (times (sort (cl-loop for tier in (plist-get office-reader-audio--info :tiers)
                               append (mapcar (lambda (it) (or (plist-get it :start_sec) 0.0))
                                              (plist-get tier :items)))
                      #'<))
         (target (if (> direction 0)
                     (cl-find-if (lambda (t0) (> t0 (+ pos 0.001))) times)
                   (car (last (cl-remove-if-not (lambda (t0) (< t0 (- pos 0.001))) times))))))
    (if target
        (office-reader-audio-seek target)
      (message "No %s label/marker" (if (> direction 0) "next" "previous")))))

(defun office-reader-audio-next-label ()
  "Jump to the next marker or label."
  (interactive)
  (office-reader-audio-jump-label 1))

(defun office-reader-audio-prev-label ()
  "Jump to the previous marker or label."
  (interactive)
  (office-reader-audio-jump-label -1))

;;;; Mouse pointer tool dispatch

(defun office-reader-audio--event-sec (event)
  "Convert mouse EVENT x-position over the viewport canvas to seconds."
  (let* ((posn (event-start event))
         (xy (posn-object-x-y posn))
         (w (max 1 (float (or (car (posn-object-width-height posn))
                              (window-body-width nil t)))))
         (frac (if xy (min 1.0 (max 0.0 (/ (float (car xy)) w))) 0.0)))
    (+ office-reader-audio--start-sec
       (* frac (- office-reader-audio--end-sec office-reader-audio--start-sec)))))

(defun office-reader-audio-mouse-down (event)
  "Handle mouse click EVENT in the audio viewport according to active tool."
  (interactive "e")
  (when office-reader--doc
    (let ((sec (office-reader-audio--event-sec event)))
      (pcase office-reader-audio--tool
        ('zoom (office-reader-audio-seek sec) (office-reader-audio-zoom-in))
        ('scrubber (office-reader-audio-seek sec)
                   (office-reader-audio-dyn-play office-reader--doc sec (+ sec 0.15) nil))
        (_ (office-reader-audio-seek sec))))))

(defun office-reader-audio-mouse-drag (event)
  "Handle mouse drag EVENT in the audio viewport to select or zoom range."
  (interactive "e")
  (when office-reader--doc
    (let* ((t0 (office-reader-audio--event-sec (list 'mouse-1 (event-start event))))
           (t1 (office-reader-audio--event-sec (list 'mouse-1 (event-end event))))
           (a (min t0 t1))
           (b (max t0 t1)))
      (when (> (- b a) 0.001)
        (if (eq office-reader-audio--tool 'zoom)
            (progn
              (setq office-reader-audio--start-sec a
                    office-reader-audio--end-sec b)
              (office-reader-audio--redisplay))
          (setq office-reader-audio--sel-in a
                office-reader-audio--sel-out b)
          (office-reader-audio--apply-selection))))))

(defun office-reader-audio-zoom-in ()
  "Zoom in around viewport center."
  (interactive)
  (let* ((mid (/ (+ office-reader-audio--start-sec office-reader-audio--end-sec) 2.0))
         (half (/ (- office-reader-audio--end-sec office-reader-audio--start-sec)
                  (* 2.0 office-reader-audio-zoom-factor))))
    (setq office-reader-audio--start-sec (max 0.0 (- mid half))
          office-reader-audio--end-sec (min office-reader-audio--duration (+ mid half)))
    (office-reader-audio--redisplay)))

(defun office-reader-audio-zoom-out ()
  "Zoom out around viewport center."
  (interactive)
  (let* ((mid (/ (+ office-reader-audio--start-sec office-reader-audio--end-sec) 2.0))
         (half (* (/ (- office-reader-audio--end-sec office-reader-audio--start-sec) 2.0)
                  office-reader-audio-zoom-factor)))
    (setq office-reader-audio--start-sec (max 0.0 (- mid half))
          office-reader-audio--end-sec (min office-reader-audio--duration (+ mid half)))
    (office-reader-audio--redisplay)))

(defun office-reader-audio-zoom-fit ()
  "Fit full audio duration into the viewport."
  (interactive)
  (setq office-reader-audio--start-sec 0.0
        office-reader-audio--end-sec office-reader-audio--duration)
  (office-reader-audio--redisplay))

(defun office-reader-audio-toggle-layer (layer)
  "Toggle visualization LAYER (`:waveform', `:spectrogram', `:pitch', `:power', `:formant', `:midi', `:tiers')."
  (interactive
   (list (intern (concat ":" (completing-read "Layer: "
                                              '("waveform" "spectrogram" "pitch" "power" "formant" "midi" "tiers")
                                              nil t)))))
  (let ((next (not (plist-get office-reader-audio--layers layer))))
    (setq office-reader-audio--layers (plist-put (copy-sequence office-reader-audio--layers) layer next))
    (when (and next (memq layer '(:spectrogram :pitch :power :formant)))
      (office-reader-audio-analyze))
    (office-reader-audio--redisplay)
    (office-reader-audio--refresh-panes)))

(defun office-reader-audio-analyze (&optional async)
  "Run STFT spectrogram, F0 pitch, power, and formant analysis (background when ASYNC)."
  (interactive "P")
  (let ((doc (office-reader-audio--doc)))
    (if async
        (progn
          (when (timerp office-reader-audio--analysis-timer)
            (cancel-timer office-reader-audio--analysis-timer)
            (setq office-reader-audio--analysis-timer nil))
          (when office-reader-audio--analysis-job-id
            (office-reader-audio-dyn-job-cancel doc office-reader-audio--analysis-job-id))
          (let ((job-id (office-reader-audio-dyn-analyze-async doc "{}")))
            (setq office-reader-audio--analysis-job-id job-id)
            (message "Audio analysis started (%s)..." job-id)
            (let ((tm nil))
              (setq tm
                    (run-with-timer
                     0.2 0.2
                     (lambda (buf id)
                       (if (not (buffer-live-p buf))
                           (when (timerp tm) (cancel-timer tm))
                         (with-current-buffer buf
                           (if (not office-reader--doc)
                               (when (timerp tm) (cancel-timer tm))
                             (let ((st (office-reader-audio--json
                                        (office-reader-audio-dyn-job-poll office-reader--doc id))))
                               (unless (equal (plist-get st :status) "running")
                                 (when (timerp tm) (cancel-timer tm))
                                 (when (eq office-reader-audio--analysis-timer tm)
                                   (setq office-reader-audio--analysis-timer nil))
                                 (when (equal office-reader-audio--analysis-job-id id)
                                   (setq office-reader-audio--analysis-job-id nil))
                                 (office-reader-audio--redisplay)
                                 (office-reader-audio--refresh-panes)
                                 (message "Audio analysis %s" (plist-get st :status))))))))
                     (current-buffer) job-id))
              (setq office-reader-audio--analysis-timer tm))))
      (let ((res (office-reader-audio--json (office-reader-audio-dyn-analyze doc "{}"))))
        (office-reader-audio--redisplay)
        (office-reader-audio--refresh-panes)
        res))))

(defun office-reader-audio-add-label (text &optional tier)
  "Add a label or region TEXT on TIER at current selection or playhead."
  (interactive "sLabel text: ")
  (let* ((doc (office-reader-audio--doc))
         (st (office-reader-audio--json (office-reader-audio-dyn-playback-state doc)))
         (pos (or (plist-get st :playheadSec) 0.0))
         (start (or office-reader-audio--sel-in pos))
         (end office-reader-audio--sel-out)
         (params (append (list :tier (or tier "Labels") :startSec (float start) :text text)
                         (when (and end (> end start)) (list :endSec (float end))))))
    (office-reader-audio-dyn-tiers-op doc "add" (office-reader-audio--serialize params))
    (office-reader-audio--redisplay)
    (office-reader-audio--refresh-panes)))

(defun office-reader-audio-select-tool (tool)
  "Select pointer TOOL from `office-reader-audio--tools'."
  (interactive
   (list (intern (completing-read "Tool: " (mapcar #'symbol-name office-reader-audio--tools) nil t))))
  (setq office-reader-audio--tool tool)
  (office-reader-audio--update-header))

;;;; Snd-style raw PCM Elisp scripting API

(defun office-reader-audio-read-samples (track-index start-sample frame-count)
  "Read raw f32 PCM samples from TRACK-INDEX starting at START-SAMPLE for FRAME-COUNT frames."
  (office-reader-audio--json
   (office-reader-audio-dyn-read-samples (office-reader-audio--doc) track-index start-sample frame-count)))

(defun office-reader-audio-write-samples (track-index start-sample channels &optional label)
  "Write CHANNELS (list of float lists) onto TRACK-INDEX at START-SAMPLE as one undo step."
  (let* ((vec (vconcat (mapcar #'vconcat channels)))
         (res (office-reader-audio--json
               (office-reader-audio-dyn-write-samples
                (office-reader-audio--doc) track-index start-sample
                (json-serialize vec) (or label "Elisp PCM Edit")))))
    (office-reader-audio--sync)
    res))

(defun office-reader-audio-map-samples (fn &optional track-index start-sample frame-count label)
  "Apply Elisp function FN (taking SAMPLE CHANNEL-INDEX FRAME-INDEX) over PCM samples."
  (let* ((ti (or track-index 0))
         (sr (float (office-reader-audio-dyn-sample-rate (office-reader-audio--doc))))
         (start (or start-sample (round (* (or office-reader-audio--sel-in 0.0) sr))))
         (end (if frame-count (+ start frame-count)
                (round (* (or office-reader-audio--sel-out office-reader-audio--duration) sr))))
         (count (max 1 (- end start)))
         (data (office-reader-audio-read-samples ti start count))
         (chans (plist-get data :samples))
         (out (cl-loop for ch in chans
                       for c from 0
                       collect (cl-loop for s in ch
                                        for i from 0
                                        collect (float (funcall fn s c i))))))
    (office-reader-audio-write-samples ti start out (or label "Elisp Map Samples"))))

;;;; Org-mode integration

(defun office-reader-audio-export-tiers-org ()
  "Export active annotation tiers as an Org-mode table into a new buffer."
  (interactive)
  (let* ((res (office-reader-audio--json
               (office-reader-audio-dyn-tiers-op (office-reader-audio--doc) "export_org" "{}")))
         (content (or (plist-get res :content) ""))
         (buf (get-buffer-create "*Audio Tiers (Org)*")))
    (with-current-buffer buf
      (erase-buffer)
      (insert content)
      (when (fboundp 'org-mode) (org-mode)))
    (when (called-interactively-p 'interactive)
      (pop-to-buffer buf))
    content))

(defun office-reader-audio-import-tiers-org (org-text &optional tier-name)
  "Import an Org-mode timestamp table ORG-TEXT into TIER-NAME."
  (interactive
   (list (if (use-region-p)
             (buffer-substring-no-properties (region-beginning) (region-end))
           (read-string "Org table text: "))
         nil))
  (let ((res (office-reader-audio--json
              (office-reader-audio-dyn-tiers-op
               (office-reader-audio--doc) "import"
               (office-reader-audio--serialize
                (list :format "org" :tier (or tier-name "Org") :content org-text))))))
    (office-reader-audio--redisplay)
    (office-reader-audio--refresh-panes)
    res))

(defun office-reader-audio--parse-timestamp (str)
  "Parse seconds from STR in `SS.s', `MM:SS.s', or `HH:MM:SS.s' form."
  (let ((parts (split-string (string-trim str) ":")))
    (pcase (length parts)
      (1 (float (string-to-number (car parts))))
      (2 (+ (* 60.0 (string-to-number (nth 0 parts)))
            (string-to-number (nth 1 parts))))
      (_ (+ (* 3600.0 (string-to-number (nth 0 parts)))
            (* 60.0 (string-to-number (nth 1 parts)))
            (string-to-number (nth 2 parts)))))))

(defun office-reader-audio-org-open (link)
  "Open Org `audio:' LINK of the form PATH[::START[-END]]."
  (let* ((parts (split-string link "::"))
         (file (car parts))
         (span (cadr parts)))
    (office-reader-audio-open file)
    (when span
      (let* ((bounds (split-string span "-"))
             (a (office-reader-audio--parse-timestamp (car bounds)))
             (b (when (cadr bounds) (office-reader-audio--parse-timestamp (cadr bounds)))))
        (setq office-reader-audio--sel-in a
              office-reader-audio--sel-out b)
        (office-reader-audio-seek a)
        (office-reader-audio--apply-selection)))))

(defun office-reader-audio-org-store-link ()
  "Store an Org `audio:' link for the current `office-reader-audio-mode' buffer."
  (when (and (derived-mode-p 'office-reader-audio-mode) buffer-file-name)
    (let* ((st (or office-reader-audio--playback-state
                   (and office-reader--doc
                        (office-reader-audio--json (office-reader-audio-dyn-playback-state office-reader--doc)))))
           (pos (or office-reader-audio--sel-in (plist-get st :playheadSec) 0.0))
           (end office-reader-audio--sel-out)
           (span (if (and end (> end pos))
                     (format "::%.3f-%.3f" pos end)
                   (format "::%.3f" pos)))
           (link (concat "audio:" (expand-file-name buffer-file-name) span)))
      (when (fboundp 'org-link-store-props)
        (org-link-store-props
         :type "audio"
         :link link
         :description (format "%s (%.2fs)" (file-name-nondirectory buffer-file-name) pos)))
      link)))

(with-eval-after-load 'ol
  (when (fboundp 'org-link-set-parameters)
    (org-link-set-parameters "audio"
                             :follow #'office-reader-audio-org-open
                             :store #'office-reader-audio-org-store-link)))

;;;; Backend protocol (`office-reader-backend-*')

(cl-defmethod office-reader-backend-open ((_ (eql audio)) file _password)
  (office-reader-require-module 'audio)
  (office-reader-audio-dyn-open (expand-file-name file)))
(cl-defmethod office-reader-backend-page-count ((_ (eql audio)) _doc) 1)
(cl-defmethod office-reader-backend-page-size ((_ (eql audio)) _doc _page) '(960 . 420))
(cl-defmethod office-reader-backend-render-page ((_ (eql audio)) doc _page scale _rotation invert)
  (let ((w (max 320 (round (* 960 scale))))
        (h (max 180 (round (* 420 scale)))))
    (cons 'png (office-reader-audio-dyn-render-overview doc w h invert))))
(cl-defmethod office-reader-backend-text ((_ (eql audio)) doc)
  (let ((res (office-reader-audio--json (office-reader-audio-dyn-tiers-op doc "export_org" "{}"))))
    (or (plist-get res :content) "")))
(cl-defmethod office-reader-backend-info ((_ (eql audio)) doc)
  (with-temp-buffer
    (insert (office-reader-audio-dyn-inspect doc))
    (json-pretty-print-buffer)
    (buffer-string)))
(cl-defmethod office-reader-backend-editable-p ((_ (eql audio)) _doc) t)
(cl-defmethod office-reader-backend-state ((_ (eql audio)) doc)
  (let ((info (office-reader-audio--json (office-reader-audio-dyn-inspect doc))))
    (list :collapsed (null (plist-get info :selection))
          :canUndo (and (plist-get info :canUndo) t)
          :canRedo (and (plist-get info :canRedo) t)
          :pageCount 1)))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql audio)) _doc) nil)
(cl-defmethod office-reader-backend-outline ((_ (eql audio)) doc)
  (let ((info (office-reader-audio--json (office-reader-audio-dyn-inspect doc)))
        out)
    (dolist (tr (plist-get info :tracks))
      (push (list 1 (format "Track: %s (%s)" (or (plist-get tr :name) "Track")
                            (or (plist-get tr :kind) "audio"))
                  0)
            out))
    (dolist (tier (plist-get info :tiers))
      (push (list 1 (format "Tier: %s" (or (plist-get tier :name) "Labels")) 0) out)
      (dolist (it (plist-get tier :items))
        (push (list 2 (format "%.3fs %s" (or (plist-get it :start_sec) 0.0)
                              (or (plist-get it :text) ""))
                    0)
              out)))
    (nreverse out)))
(cl-defmethod office-reader-backend-search ((_ (eql audio)) doc query case-sensitive limit)
  (let ((info (office-reader-audio--json (office-reader-audio-dyn-inspect doc)))
        (case-fold-search (not case-sensitive))
        (cap (or limit 200))
        matches)
    (dolist (tier (plist-get info :tiers))
      (dolist (it (plist-get tier :items))
        (let ((txt (or (plist-get it :text) "")))
          (when (and (< (length matches) cap) (string-match-p (regexp-quote query) txt))
            (push (list 0 txt (format "[%s %.3fs] %s" (plist-get tier :name)
                                      (or (plist-get it :start_sec) 0.0) txt))
                  matches)))))
    (nreverse matches)))
(cl-defmethod office-reader-backend-execute ((_ (eql audio)) doc id params)
  (let ((res (office-reader-audio--json
              (office-reader-audio-dyn-execute doc id (office-reader-audio--serialize params)))))
    (when (eq doc office-reader--doc)
      (office-reader-audio--sync))
    (list :result res)))
(cl-defmethod office-reader-backend-command-enabled ((_ (eql audio)) doc)
  (office-reader-enabled-table (office-reader-audio--json (office-reader-audio-dyn-commands doc))))
(cl-defmethod office-reader-backend-undo ((_ (eql audio)) doc)
  (office-reader-audio-dyn-undo doc)
  (office-reader-audio--sync)
  (office-reader-backend-state 'audio doc))
(cl-defmethod office-reader-backend-redo ((_ (eql audio)) doc)
  (office-reader-audio-dyn-redo doc)
  (office-reader-audio--sync)
  (office-reader-backend-state 'audio doc))
(cl-defmethod office-reader-backend-undo-history ((_ (eql audio)) doc)
  (office-reader-audio--json (office-reader-audio-dyn-undo-history doc)))
(cl-defmethod office-reader-backend-modified-p ((_ (eql audio)) doc)
  (office-reader-audio-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save-format ((_ (eql audio)) file)
  (downcase (or (file-name-extension file) "scraft")))
(cl-defmethod office-reader-backend-save ((_ (eql audio)) doc file save-format)
  (let* ((orig (or office-reader-audio--source-file buffer-file-name ""))
         (same-file (and (not (string-empty-p orig))
                         (equal (file-truename file) (file-truename orig)))))
    (when (and same-file (office-reader-audio-dyn-source-read-only-p doc))
      (user-error "office-reader: %s is a lossy/container source; use Save As (C-x C-w) as .scraft, .wav, .flac or .mp3"
                  (file-name-nondirectory file)))
    (when (and same-file
               (not (string-suffix-p ".scraft" (downcase file)))
               (not (office-reader-audio-dyn-smart-save-flat-p doc)))
      (user-error "office-reader: multitrack/FX edits cannot overwrite flat %s; Save As .scraft or Export"
                  (file-name-nondirectory file)))
    (office-reader-audio-dyn-save doc (expand-file-name file) save-format "{}" nil)
    (setq office-reader-audio--source-file (expand-file-name file))
    (office-reader-audio--sync)))

;;;; Major mode & entry points

(defvar-keymap office-reader-audio-mode-map
  :doc "Keymap for `office-reader-audio-mode'."
  "SPC"            #'office-reader-audio-play-toggle
  "S-SPC"          #'office-reader-audio-play-selection
  "s"              #'office-reader-audio-stop
  "l"              #'office-reader-audio-toggle-loop
  "r"              #'office-reader-audio-record-toggle
  "["              #'office-reader-audio-speed-down
  "]"              #'office-reader-audio-speed-up
  "i"              #'office-reader-audio-set-in
  "o"              #'office-reader-audio-set-out
  "z"              #'office-reader-audio-snap-zero-crossing
  "m"              #'office-reader-audio-add-label
  "M-n"            #'office-reader-audio-next-label
  "M-p"            #'office-reader-audio-prev-label
  "+"              #'office-reader-audio-zoom-in
  "-"              #'office-reader-audio-zoom-out
  "="              #'office-reader-audio-zoom-fit
  "f"              #'office-reader-audio-step-forward
  "b"              #'office-reader-audio-step-backward
  "<mouse-1>"      #'office-reader-audio-mouse-down
  "<drag-mouse-1>" #'office-reader-audio-mouse-drag
  "C-c C-a"        #'office-reader-audio-analyze
  "C-c C-t"        #'office-reader-audio-select-tool
  "C-c C-l"        #'office-reader-audio-toggle-layer
  "C-c C-o"        #'office-reader-audio-export-tiers-org
  "C-c C-p"        #'office-reader-audio-params-open-plugin
  "C-c 1"          #'office-reader-audio-panes-tracks
  "C-c 2"          #'office-reader-audio-panes-layers
  "C-c 3"          #'office-reader-audio-panes-labels
  "C-c 4"          #'office-reader-audio-panes-info
  "C-x C-q"        #'office-reader-toggle-read-only)

;;;###autoload
(define-derived-mode office-reader-audio-mode office-reader-mode "Audio"
  "Major mode for viewing, analyzing, annotating, and editing audio via SoundCraft."
  (setq-local office-reader-format 'audio
              office-reader--format 'audio
              office-reader--page-count 1
              office-reader--cache (office-reader--cache-create)
              office-reader-audio--dark office-reader-audio-dark
              office-reader-context-target-function (lambda () 'timeline)
              buffer-read-only t)
  (add-hook 'kill-buffer-hook #'office-reader-audio--cleanup nil t)
  (require 'office-reader-commands)
  (let* ((maps (office-reader-commands-setup-buffer 'audio))
         (view (make-composed-keymap (list office-reader-audio-mode-map (car maps))))
         (edit (make-composed-keymap (list office-reader-audio-mode-map (cdr maps)))))
    (setq-local office-reader--view-keymap view
                office-reader--edit-keymap edit))
  (office-reader--install-keymap)
  (when (and buffer-file-name (not office-reader-audio--skip-auto-open))
    (office-reader-require-module 'audio)
    (setq office-reader-audio--source-file (expand-file-name buffer-file-name)
          office-reader--doc (office-reader-audio-dyn-open (expand-file-name buffer-file-name)))
    (office-reader-audio--refresh-info)
    (setq office-reader-audio--start-sec 0.0
          office-reader-audio--end-sec office-reader-audio--duration)
    (office-reader-audio--redisplay)))

(defun office-reader-audio--cleanup ()
  "Stop playback/timers, cancel background analysis jobs, and close side panes."
  (office-reader-audio--stop-timer)
  (when (timerp office-reader-audio--analysis-timer)
    (cancel-timer office-reader-audio--analysis-timer)
    (setq office-reader-audio--analysis-timer nil))
  (when (and office-reader--doc office-reader-audio--analysis-job-id)
    (ignore-errors
      (office-reader-audio-dyn-job-cancel office-reader--doc office-reader-audio--analysis-job-id))
    (setq office-reader-audio--analysis-job-id nil))
  (when office-reader--doc
    (ignore-errors (office-reader-audio-dyn-stop office-reader--doc)))
  (when (fboundp 'office-reader-audio-panes-kill)
    (ignore-errors (office-reader-audio-panes-kill (current-buffer)))))

;;;###autoload
(defun office-reader-audio-open (file)
  "Open audio FILE in `office-reader-audio-mode'."
  (interactive "fAudio file: ")
  (let ((buf (find-file-noselect (expand-file-name file))))
    (with-current-buffer buf
      (unless (derived-mode-p 'office-reader-audio-mode)
        (office-reader-audio-mode)))
    (switch-to-buffer buf)))

;;;###autoload
(defun office-reader-audio-open-raw (file sample-rate channels sample-format &optional endian)
  "Open RAW PCM FILE with explicit SAMPLE-RATE, CHANNELS, SAMPLE-FORMAT, and ENDIAN."
  (interactive
   (list (read-file-name "RAW PCM file: ")
         (read-number "Sample rate (Hz): " 44100)
         (read-number "Channels: " 2)
         (completing-read "Sample format: " '("s16" "s24" "s32" "f32" "u8") nil t nil nil "s16")
         (completing-read "Endianness: " '("le" "be") nil t nil nil "le")))
  (office-reader-require-module 'audio)
  (let ((buf (generate-new-buffer (file-name-nondirectory file))))
    (with-current-buffer buf
      (let ((office-reader-audio--skip-auto-open t))
        (setq buffer-file-name (expand-file-name file))
        (office-reader-audio-mode))
      (setq office-reader-audio--source-file (expand-file-name file)
            office-reader--doc
            (office-reader-audio-dyn-open-raw
             (expand-file-name file)
             (office-reader-audio--serialize
              (list :sampleRate sample-rate
                    :channels channels
                    :sampleFormat sample-format
                    :endian (or endian "le")))))
      (office-reader-audio--refresh-info)
      (setq office-reader-audio--start-sec 0.0
            office-reader-audio--end-sec office-reader-audio--duration)
      (office-reader-audio--redisplay))
    (switch-to-buffer buf)))

;;;###autoload
(defun office-reader-audio-new (&optional sample-rate channels)
  "Create a new empty audio session buffer."
  (interactive)
  (office-reader-require-module 'audio)
  (let ((buf (generate-new-buffer "*untitled.scraft*")))
    (with-current-buffer buf
      (office-reader-audio-mode)
      (setq office-reader--doc (office-reader-audio-dyn-new (or sample-rate 48000) (or channels 2)))
      (office-reader-audio--refresh-info)
      (office-reader-audio--redisplay))
    (switch-to-buffer buf)))

(provide 'office-reader-audio)
;;; office-reader-audio.el ends here
