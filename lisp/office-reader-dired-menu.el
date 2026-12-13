;;; office-reader-dired-menu.el --- Transient and context menus of office-reader-dired-mode -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-dired-menu' (`; ?') is a transient menu of the commands of
;; `office-reader-dired-mode'; `office-reader-dired-context-menu' adds the
;; same actions to the dired context menu (`context-menu-mode', right
;; click), for the file under the pointer.

;;; Code:

(require 'transient)
(require 'dired)
(require 'office-reader-dired)

;;;###autoload
(transient-define-prefix office-reader-dired-menu ()
  "Office documents, comics and images in dired."
  [["Look"
    ("v" "Preview on/off" office-reader-dired-preview-toggle)
    ("n" "Next page" office-reader-dired-preview-next-page :transient t)
    ("p" "Previous page" office-reader-dired-preview-previous-page :transient t)
    ("i" "Info" office-reader-dired-info)
    ("c" "Columns on/off" office-reader-dired-toggle-columns)
    ("l" "Lock files on/off" office-reader-dired-toggle-lock-files)]
   ["Marked files"
    ("s" "Convert / save as" office-reader-dired-convert)
    ("e" "Export pages as images" office-reader-dired-export-images)
    ("P" "Print" office-reader-dired-print)
    ("T" "Extract text" office-reader-dired-extract-text)
    ("/" "Search text" office-reader-dired-search)]
   ["PDF and Org"
    ("m" "Merge PDFs" office-reader-dired-merge-pdfs)
    ("x" "Extract pages" office-reader-dired-extract-pages)
    ("o" "Org export" office-reader-dired-org-export)
    ("t" "Template merge" office-reader-dired-template-merge)]
   ["Open"
    ("a" "Open with sidecars" office-reader-dired-open-with-sidecars)
    ("O" "Open (C-u: external)" office-reader-dired-open)]])

(defconst office-reader-dired--context-items
  '((office-reader-dired-preview-toggle "Preview")
    (office-reader-dired-info "Info")
    (office-reader-dired-convert "Convert / save as...")
    (office-reader-dired-export-images "Export pages as images")
    (office-reader-dired-print "Print...")
    (office-reader-dired-search "Search text...")
    (office-reader-dired-open "Open in office-reader"))
  "Context menu entries: (COMMAND LABEL).")

;;;###autoload
(defun office-reader-dired-context-menu (menu click)
  "Add the office-reader actions to the context MENU for the file at CLICK."
  (when (and (bound-and-true-p office-reader-dired-mode) (derived-mode-p 'dired-mode))
    (save-excursion
      (mouse-set-point click)
      (when-let* ((file (dired-get-filename nil t))
                  ((office-reader-preview-previewable-p file)))
        (define-key menu [office-reader-dired-separator] menu-bar-separator)
        (dolist (item (reverse office-reader-dired--context-items))
          (define-key menu (vector (car item))
                      `(menu-item ,(cadr item) ,(car item) :help "office-reader"))))))
  menu)

(provide 'office-reader-dired-menu)
;;; office-reader-dired-menu.el ends here
