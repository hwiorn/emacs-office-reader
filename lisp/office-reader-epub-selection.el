;;; office-reader-epub-selection.el --- Actions on the selected text of an EPUB  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; What the selection menu of an EPUB offers beyond highlighting and notes
;; (office-reader-epub-annotations.el, office-reader-annotate.el), dictionary
;; lookup (office-reader-epub-reading.el) and reading aloud (office-reader-epub.el):
;; copy the text, copy it with a citation (quote, author, title, chapter and
;; location), search the book for it and print it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'lpr)
(require 'office-reader-core)
(require 'office-reader-print)
(require 'office-reader-epub)
(require 'office-reader-epub-location)
(require 'office-reader-epub-search)
(require 'office-reader-epub-layout)

(defun office-reader-epub--selected-text ()
  "The selected text without properties, white space tidied; signal without a selection."
  (unless (use-region-p)
    (user-error "Select some text first"))
  (substring-no-properties
   (string-trim (office-reader-epub--unwrap (buffer-substring (region-beginning) (region-end))))))

(defun office-reader-epub-copy ()
  "Copy the selected text."
  (interactive)
  (office-reader--require-doc)
  (let ((text (office-reader-epub--selected-text)))
    (kill-new text)
    (deactivate-mark)
    (message "Copied %d characters" (length text))))

(defun office-reader-epub-citation (text)
  "TEXT as a quotation followed by its source: author, title, chapter and location."
  (let* ((index (office-reader-epub--chapter-at (region-beginning)))
         (loc (office-reader-epub--location-number (region-beginning))))
    (format "“%s”\n— %s%s, %s, location %d"
            (office-reader-epub--flatten text)
            (if-let* ((authors (office-reader-epub--book-authors))) (concat authors ", ") "")
            (office-reader-epub--book-title)
            (office-reader-epub--chapter-label index)
            (car loc))))

(defun office-reader-epub-copy-citation ()
  "Copy the selected text as a quotation with its source."
  (interactive)
  (office-reader--require-doc)
  (let ((citation (office-reader-epub-citation (office-reader-epub--selected-text))))
    (kill-new citation)
    (deactivate-mark)
    (message "Copied the quotation with its citation")))

(defun office-reader-epub-search-selection ()
  "Search the whole book for the selected text."
  (interactive)
  (office-reader--require-doc)
  (office-reader-epub-search-book (office-reader-epub--selected-text)))

(defun office-reader-epub-print-selection (&optional copies)
  "Print the selected text, COPIES times (default 1), with `lpr-region'."
  (interactive (list (read-number "Copies: " 1)))
  (office-reader--require-doc)
  (let ((text (office-reader-epub--selected-text))
        (lpr-switches (append (if (listp lpr-switches) lpr-switches (list lpr-switches))
                              (office-reader-print--copies-switches (max 1 (truncate (or copies 1)))))))
    (with-temp-buffer
      (insert text "\n")
      (lpr-region (point-min) (point-max)))
    (deactivate-mark)
    (message "Sent the selection to %s" (office-reader-print--target-name))))

(provide 'office-reader-epub-selection)
;;; office-reader-epub-selection.el ends here
