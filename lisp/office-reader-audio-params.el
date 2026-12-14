;;; office-reader-audio-params.el --- Plugin parameter forms and loop audition -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Integrates SoundCraft's 30+ built-in DSP/AudioSuite effects and headless
;; CLAP/VST3/AU plugins with parameter prompts, track/slot routing, and
;; real-time processed selection-loop audition (with revert on cancel).

;;; Code:

(require 'cl-lib)
(require 'office-reader-audio)

(defun office-reader-audio-params-list-plugins (&optional include-external)
  "Return parsed list of built-in (and optionally CLAP/VST3/AU) plugins."
  (office-reader-audio--json
   (office-reader-audio-dyn-plugins-list (office-reader-audio--doc) include-external)))

(defun office-reader-audio-params-schema (plugin-id)
  "Return parameter schema plist for PLUGIN-ID."
  (office-reader-audio--json
   (office-reader-audio-dyn-plugin-params (office-reader-audio--doc) plugin-id)))

(defun office-reader-audio-params--default-track ()
  "Return the name of the first audio track in the current session."
  (let ((tracks (plist-get office-reader-audio--info :tracks)))
    (or (cl-loop for tr in tracks
                 when (equal (plist-get tr :kind) "audio")
                 return (plist-get tr :name))
        (plist-get (car tracks) :name)
        "Track 1")))

;;;###autoload
(defun office-reader-audio-params-open-plugin (&optional include-external)
  "Choose a built-in or external (CLAP/VST3/AU) plugin, apply, and audition live."
  (interactive "P")
  (let* ((plugins (office-reader-audio-params-list-plugins include-external))
         (names (mapcar (lambda (p)
                          (cons (format "%s [%s]" (plist-get p :name) (plist-get p :format))
                                (plist-get p :id)))
                        plugins))
         (choice (completing-read "Audio plugin: " (mapcar #'car names) nil t))
         (plugin-id (cdr (assoc choice names)))
         (schema (office-reader-audio-params-schema plugin-id))
         (params (plist-get schema :params))
         (track (office-reader-audio-params--default-track))
         (values nil))
    (dolist (p params)
      (let* ((pid (plist-get p :id))
             (pname (plist-get p :name))
             (def (or (plist-get p :default) 0.0))
             (mn (plist-get p :min))
             (mx (plist-get p :max))
             (unit (or (plist-get p :unit) ""))
             (choices (plist-get p :choices))
             (val (if choices
                      (float (or (cl-position
                                  (completing-read (format "%s: " pname) choices nil t)
                                  choices :test #'equal)
                                 0))
                    (let ((n (float (read-number
                                     (format "%s (%s, %.2f..%.2f, default %.2f): "
                                             pname unit (or mn -1e6) (or mx 1e6) def)
                                     def))))
                      (when mn (setq n (max (float mn) n)))
                      (when mx (setq n (min (float mx) n)))
                      n))))
        (setq values (plist-put values (intern (concat ":" pid)) val))))
    ;; Apply insert first so audition plays the PROCESSED signal
    (office-reader-audio-dyn-execute
     (office-reader-audio--doc)
     "mix.insert"
     (office-reader-audio--serialize (list :track track :slot 0 :plugin plugin-id :params values)))
    (office-reader-audio--sync)
    (when (y-or-n-p "Audition processed selection loop? ")
      (let ((office-reader-audio--loop t))
        (office-reader-audio-play-selection))
      (let ((keep (y-or-n-p (format "Keep %s on %s? " plugin-id track))))
        (office-reader-audio-stop)
        (unless keep
          (office-reader-backend-undo 'audio office-reader--doc)
          (message "Reverted plugin %s" plugin-id))))))

(provide 'office-reader-audio-params)
;;; office-reader-audio-params.el ends here
