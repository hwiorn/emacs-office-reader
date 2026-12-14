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

;;;###autoload
(defun office-reader-audio-process-directory (input-dir output-dir extension ops)
  "Batch-process all audio files in INPUT-DIR into OUTPUT-DIR with EXTENSION using OPS."
  (make-directory output-dir t)
  (let (results)
    (dolist (file (directory-files input-dir t "\\.\\(?:wav\\|flac\\|aiff?\\|mp3\\|ogg\\|m4a\\)\\'" t))
      (let ((out (expand-file-name
                  (concat (file-name-base file) "." (string-remove-prefix "." extension))
                  output-dir)))
        (push (office-reader-audio-process-file file out ops) results)))
    (nreverse results)))

(provide 'office-reader-audio-process)
;;; office-reader-audio-process.el ends here
