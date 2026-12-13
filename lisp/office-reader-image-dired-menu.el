;;; office-reader-image-dired-menu.el --- Transient menu of the image-dired thumbnail buffer -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-image-dired-menu' (`; ?', or on `C-c o ?') lists the document
;; actions of the thumbnail buffer, for the thumbnail at point or the marked
;; thumbnails.

;;; Code:

(require 'transient)
(require 'office-reader-image-dired-thumbs)

;;;###autoload
(transient-define-prefix office-reader-image-dired-menu ()
  "Office documents in the image-dired thumbnail buffer."
  [["Look"
    ("v" "Preview" office-reader-image-dired-thumbs-preview)
    ("i" "Info" office-reader-image-dired-thumbs-info)]
   ["Marked thumbnails"
    ("s" "Convert / save as" office-reader-image-dired-thumbs-convert)
    ("e" "Export pages as images" office-reader-image-dired-thumbs-export-images)
    ("P" "Print" office-reader-image-dired-thumbs-print)
    ("T" "Extract text" office-reader-image-dired-thumbs-extract-text)]
   ["Org"
    ("o" "Org export" office-reader-image-dired-thumbs-org-export)
    ("t" "Template merge" office-reader-image-dired-thumbs-template-merge)]
   ["Open"
    ("O" "Open in office-reader" office-reader-image-dired-thumbs-open)
    ("E" "Open externally" office-reader-image-dired-thumbs-open-external)]])

(provide 'office-reader-image-dired-menu)
;;; office-reader-image-dired-menu.el ends here
