;;; office-reader-audio-panes.el --- Interactive side panes for audio mode -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Four toggleable interactive right-side panes for `office-reader-audio-mode':
;; 1. Tracks/Mixer    (volume, mute, solo, plugin insert buttons)
;; 2. Layers/Analysis (clickable layer visibility toggles + live Peak/RMS/LUFS meters)
;; 3. Labels/Tiers    (click-jump, inline Edit, Delete, and +Add Label buttons)
;; 4. Info/Metadata   (sample rate, duration, tracks/clips count, source kind, Smart Save state)

;;; Code:

(require 'cl-lib)
(require 'office-reader-audio)

(defun office-reader-audio-panes--show (slot buf-sym name render-fn)
  "Display side pane NAME in SLOT bound to BUF-SYM using RENDER-FN."
  (let* ((source (current-buffer))
         (existing (symbol-value buf-sym))
         (buf (if (buffer-live-p existing) existing (generate-new-buffer name))))
    (set buf-sym buf)
    (with-current-buffer buf
      (special-mode)
      (setq-local office-reader-audio--source source)
      (funcall render-fn source))
    (display-buffer-in-side-window buf `((side . right) (slot . ,slot) (window-width . 0.30)))
    buf))

(defun office-reader-audio-panes--render-tracks (source)
  "Render interactive Tracks/Mixer pane for SOURCE."
  (let ((inhibit-read-only t)
        (info (buffer-local-value 'office-reader-audio--info source)))
    (erase-buffer)
    (insert "Tracks & Mixer\n==============\n\n")
    (dolist (tr (plist-get info :tracks))
      (let* ((name (or (plist-get tr :name) "Track"))
             (kind (or (plist-get tr :kind) "audio"))
             (mixer (plist-get tr :mixer))
             (vol (or (plist-get mixer :volume_db) 0.0))
             (mute (plist-get mixer :mute))
             (solo (plist-get mixer :solo)))
        (insert (format "  %-14s [%-5s] %5.1f dB " name kind vol))
        (insert-text-button
         (if mute "[M*]" "[M ]")
         'action (lambda (_b)
                   (when (buffer-live-p source)
                     (with-current-buffer source
                       (office-reader-backend-execute
                        'audio office-reader--doc "mix.mute"
                        (list :track name :mute (office-reader-audio--bool (not mute)))))))
         'follow-link t)
        (insert " ")
        (insert-text-button
         (if solo "[S*]" "[S ]")
         'action (lambda (_b)
                   (when (buffer-live-p source)
                     (with-current-buffer source
                       (office-reader-backend-execute
                        'audio office-reader--doc "mix.solo"
                        (list :track name :solo (office-reader-audio--bool (not solo)))))))
         'follow-link t)
        (insert " ")
        (insert-text-button
         "[-3]"
         'action (lambda (_b)
                   (when (buffer-live-p source)
                     (with-current-buffer source
                       (office-reader-backend-execute
                        'audio office-reader--doc "mix.volume"
                        (list :track name :db (- vol 3.0))))))
         'follow-link t)
        (insert-text-button
         "[+3]"
         'action (lambda (_b)
                   (when (buffer-live-p source)
                     (with-current-buffer source
                       (office-reader-backend-execute
                        'audio office-reader--doc "mix.volume"
                        (list :track name :db (+ vol 3.0))))))
         'follow-link t)
        (insert "\n")))
    (goto-char (point-min))))

(defun office-reader-audio-panes--render-layers (source)
  "Render interactive Layers/Analysis pane for SOURCE."
  (let ((inhibit-read-only t)
        (layers (buffer-local-value 'office-reader-audio--layers source))
        (st (buffer-local-value 'office-reader-audio--playback-state source)))
    (erase-buffer)
    (insert "Layers & Analysis\n=================\n\n")
    (dolist (k '(:waveform :spectrogram :pitch :power :formant :midi :tiers))
      (let ((layer k))
        (insert "  ")
        (insert-text-button
         (format "[%s] %s" (if (plist-get layers layer) "x" " ") (substring (symbol-name layer) 1))
         'action (lambda (_b)
                   (when (buffer-live-p source)
                     (with-current-buffer source
                       (office-reader-audio-toggle-layer layer))))
         'follow-link t)
        (insert "\n")))
    (insert "\nLive Meters\n-----------\n")
    (insert (format "  Peak : %.1f dB\n" (or (plist-get st :peakDb) -120.0)))
    (insert (format "  RMS  : %.1f dB\n" (or (plist-get st :rmsDb) -120.0)))
    (insert (format "  LUFS : %.1f LUFS\n" (or (plist-get st :lufs) -120.0)))
    (goto-char (point-min))))

(defun office-reader-audio-panes--render-labels (source)
  "Render interactive Labels/Tiers pane for SOURCE (jump, inline Edit, Delete, +Add)."
  (let ((inhibit-read-only t)
        (info (buffer-local-value 'office-reader-audio--info source)))
    (erase-buffer)
    (insert "Labels & Transcription Tiers\n============================\n")
    (insert-text-button
     "[+ Add Label]"
     'action (lambda (_b)
               (when (buffer-live-p source)
                 (with-current-buffer source
                   (call-interactively #'office-reader-audio-add-label))))
     'follow-link t)
    (insert "  ")
    (insert-text-button
     "[Export Org]"
     'action (lambda (_b)
               (when (buffer-live-p source)
                 (with-current-buffer source
                   (call-interactively #'office-reader-audio-export-tiers-org))))
     'follow-link t)
    (insert "\n\n")
    (dolist (tier (plist-get info :tiers))
      (insert (format "* %s (%s)\n" (plist-get tier :name) (plist-get tier :kind)))
      (dolist (it (plist-get tier :items))
        (let ((id (plist-get it :id))
              (start (or (plist-get it :start_sec) 0.0))
              (end (plist-get it :end_sec))
              (txt (or (plist-get it :text) "")))
          (insert-text-button
           (format "  %.3fs%s  %s"
                   start (if end (format "-%.3fs" end) "") txt)
           'action (lambda (_btn)
                     (when (buffer-live-p source)
                       (with-current-buffer source
                         (office-reader-audio-seek start))))
           'follow-link t)
          (insert " ")
          (insert-text-button
           "[Edit]"
           'action (lambda (_btn)
                     (when (buffer-live-p source)
                       (let ((next (read-string "Label text: " txt)))
                         (with-current-buffer source
                           (office-reader-audio-dyn-tiers-op
                            office-reader--doc "update"
                            (office-reader-audio--serialize (list :id id :text next)))
                           (office-reader-audio--sync)))))
           'follow-link t)
          (insert " ")
          (insert-text-button
           "[Del]"
           'action (lambda (_btn)
                     (when (buffer-live-p source)
                       (with-current-buffer source
                         (office-reader-audio-dyn-tiers-op
                          office-reader--doc "delete"
                          (office-reader-audio--serialize (list :id id)))
                         (office-reader-audio--sync))))
           'follow-link t)
          (insert "\n"))))
    (goto-char (point-min))))

(defun office-reader-audio-panes--render-info (source)
  "Render Info/Metadata pane for SOURCE."
  (let* ((inhibit-read-only t)
         (info (buffer-local-value 'office-reader-audio--info source))
         (tracks (plist-get info :tracks)))
    (erase-buffer)
    (insert "Audio Info & Metadata\n=====================\n\n")
    (insert (format "  Sample Rate : %s Hz\n" (or (plist-get info :sample_rate) "-")))
    (insert (format "  Duration    : %.3f s\n" (or (plist-get info :durationSec) 0.0)))
    (insert (format "  Tracks      : %d\n" (length tracks)))
    (insert (format "  Source Kind : %s\n" (or (plist-get info :sourceKind) "-")))
    (insert (format "  Read-Only   : %s\n" (if (plist-get info :sourceReadOnly) "yes" "no")))
    (insert (format "  Flat Save   : %s\n" (if (plist-get info :flatLossless) "yes" "no")))
    (goto-char (point-min))))

;;;###autoload
(defun office-reader-audio-panes-tracks ()
  "Open or refresh the Tracks/Mixer side pane."
  (interactive)
  (office-reader-audio-panes--show 0 'office-reader-audio--tracks-buffer
                                   "*Audio Tracks/Mixer*"
                                   #'office-reader-audio-panes--render-tracks))

;;;###autoload
(defun office-reader-audio-panes-layers ()
  "Open or refresh the Layers/Analysis side pane."
  (interactive)
  (office-reader-audio-panes--show 1 'office-reader-audio--layers-buffer
                                   "*Audio Layers/Analysis*"
                                   #'office-reader-audio-panes--render-layers))

;;;###autoload
(defun office-reader-audio-panes-labels ()
  "Open or refresh the Labels/Tiers side pane."
  (interactive)
  (office-reader-audio-panes--show 2 'office-reader-audio--labels-buffer
                                   "*Audio Labels/Tiers*"
                                   #'office-reader-audio-panes--render-labels))

;;;###autoload
(defun office-reader-audio-panes-info ()
  "Open or refresh the Info/Metadata side pane."
  (interactive)
  (office-reader-audio-panes--show 3 'office-reader-audio--info-buffer
                                   "*Audio Info*"
                                   #'office-reader-audio-panes--render-info))

(defun office-reader-audio-panes-refresh (source)
  "Refresh all live side panes attached to SOURCE."
  (with-current-buffer source
    (dolist (spec `((,office-reader-audio--tracks-buffer . ,#'office-reader-audio-panes--render-tracks)
                    (,office-reader-audio--layers-buffer . ,#'office-reader-audio-panes--render-layers)
                    (,office-reader-audio--labels-buffer . ,#'office-reader-audio-panes--render-labels)
                    (,office-reader-audio--info-buffer   . ,#'office-reader-audio-panes--render-info)))
      (when (buffer-live-p (car spec))
        (with-current-buffer (car spec)
          (funcall (cdr spec) source))))))

(defun office-reader-audio-panes-kill (source)
  "Kill all side panes attached to SOURCE."
  (with-current-buffer source
    (dolist (b (list office-reader-audio--tracks-buffer
                     office-reader-audio--layers-buffer
                     office-reader-audio--labels-buffer
                     office-reader-audio--info-buffer))
      (when (buffer-live-p b)
        (kill-buffer b)))))

(provide 'office-reader-audio-panes)
;;; office-reader-audio-panes.el ends here
