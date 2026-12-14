;;; office-reader-audio-process.el --- Headless batch audio pipeline -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Headless batch audio processing backed by `office-reader-audio-dyn-process-audio'
;; (mirroring `office-reader-photo-process.el').

;;; Code:

(require 'json)
(require 'office-reader)
(require 'office-reader-core)

(declare-function office-reader-audio-dyn-process-audio "office-reader-audio-dyn")

;;;###autoload
(defun office-reader-audio-process-file (input-file output-file ops)
  "Apply OPS (list of plists like `((:op \"normalize\" :params (:targetDb -1.0)))')
to INPUT-FILE and write OUTPUT-FILE headlessly.  Return parsed result plist."
  (office-reader-require-module 'audio)
  (let* ((json-ops (json-serialize (vconcat ops) :null-object nil :false-object :false))
         (res (office-reader-audio-dyn-process-audio
               (expand-file-name input-file)
               (expand-file-name output-file)
               json-ops)))
    (office-reader--parse-json res)))

(defun office-reader-audio-process--unique-out (file output-dir ext used)
  "Pick a non-clobbering output path for FILE inside OUTPUT-DIR with EXT."
  (let* ((base (file-name-base file))
         (src-ext (file-name-extension file))
         (first (expand-file-name (concat base "." ext) output-dir))
         (cand (if (or (member first used) (file-exists-p first))
                   (expand-file-name
                    (if src-ext (format "%s.%s.%s" base src-ext ext) (format "%s-1.%s" base ext))
                    output-dir)
                 first))
         (n 1))
    (while (or (member cand used) (file-exists-p cand))
      (setq cand (expand-file-name
                  (format "%s-%d.%s" (file-name-base cand) n ext)
                  output-dir)
            n (1+ n)))
    cand))

;;;###autoload
(defun office-reader-audio-process-directory (input-dir output-dir extension ops)
  "Batch-process all audio files in INPUT-DIR into OUTPUT-DIR with EXTENSION using OPS."
  (make-directory output-dir t)
  (let ((ext (string-remove-prefix "." extension))
        (used nil)
        (results nil))
    (dolist (file (directory-files input-dir t "\\.\\(?:wav\\|flac\\|aiff?\\|mp3\\|ogg\\|m4a\\)\\'" t))
      (let ((out (office-reader-audio-process--unique-out file output-dir ext used)))
        (push out used)
        (push (office-reader-audio-process-file file out ops) results)))
    (nreverse results)))

(provide 'office-reader-audio-process)
;;; office-reader-audio-process.el ends here
