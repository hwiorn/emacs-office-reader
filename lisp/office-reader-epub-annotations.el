;;; office-reader-epub-annotations.el --- Annotation styles and export for EPUB  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Marking the selection of an EPUB beyond a coloured highlight: underline,
;; squiggly underline and strikethrough, kept in the same sidecar file as
;; highlights (the record's `style' field) and drawn on the text as overlays by
;; `office-reader-epub--annotation-face'.  The annotations can be exported as
;; Markdown or Org text, in book order, each under its chapter.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-annotate)
(require 'office-reader-epub)
(require 'office-reader-epub-location)

(defun office-reader-epub--annotate-style (style color)
  "Mark the selection in STYLE and COLOR, in the sidecar file."
  (office-reader--require-doc)
  (let ((anchor (office-reader-annotation--require-selection)))
    (office-reader-annotation--add
     (office-reader-annotation-new 'highlight
                                   (office-reader-annotation-format-location (plist-get anchor :location))
                                   (plist-get anchor :quote) nil color style))))

(defmacro office-reader-epub--define-style-command (style doc)
  "Define the command marking the selection in STYLE; DOC describes it."
  `(defun ,(intern (format "office-reader-epub-annotate-%s" style)) (color)
     ,(format "%s\nWith a prefix argument, ask for the colour." doc)
     (interactive (list (if current-prefix-arg (office-reader-annotation--read-color)
                          office-reader-annotation-default-color)))
     (office-reader-epub--annotate-style ',style color)))

(office-reader-epub--define-style-command underline "Underline the selection.")
(office-reader-epub--define-style-command squiggly "Mark the selection with a wavy underline.")
(office-reader-epub--define-style-command strikethrough "Strike the selection through.")

;;;; Book order

(defun office-reader-epub--annotation-position (record)
  "Where RECORD starts in the book: (SPINE-INDEX . OFFSET), orphans last."
  (let* ((location (office-reader-annotation-location record))
         (cfi (plist-get location :cfi)))
    (or (and cfi (not (plist-get location :orphaned))
             (condition-case nil
                 (office-reader-epub-dyn-cfi-resolve
                  office-reader--doc (car (office-reader-epub--cfi-range cfi)))
               (rust-error nil)))
        (cons most-positive-fixnum 0))))

(defun office-reader-epub--annotations-in-book-order ()
  "The annotations of the book, in reading order."
  (cl-sort (copy-sequence (office-reader-annotation-records))
           (lambda (a b) (or (< (car a) (car b)) (and (= (car a) (car b)) (< (cdr a) (cdr b)))))
           :key #'office-reader-epub--annotation-position))

;;;; Export

(defun office-reader-epub--annotation-heading-text (record)
  "RECORD's style as a word: `highlight', `underline', `squiggly' or `strikethrough'."
  (symbol-name (office-reader-annotation-style record)))

(defun office-reader-epub--export-markdown (records)
  "Markdown text of RECORDS, grouped by chapter."
  (let ((out (list (format "# %s\n" (office-reader-epub--book-title))))
        chapter)
    (when-let* ((authors (office-reader-epub--book-authors)))
      (push (format "*%s*\n" authors) out))
    (dolist (record records)
      (let* ((index (car (office-reader-epub--annotation-position record)))
             (label (if (= index most-positive-fixnum) "Unplaced"
                      (office-reader-epub--chapter-label index))))
        (unless (equal label chapter)
          (setq chapter label)
          (push (format "## %s\n" label) out))
        (push (format "> %s\n" (replace-regexp-in-string "\n" "\n> " (plist-get record :quote))) out)
        (push (format "- Style: %s, colour: %s" (office-reader-epub--annotation-heading-text record)
                      (plist-get record :color))
              out)
        (unless (string-empty-p (plist-get record :note))
          (push (format "- Note: %s" (replace-regexp-in-string "\n" " " (plist-get record :note))) out))
        (push "" out)))
    (concat (string-join (nreverse out) "\n") "\n")))

(defun office-reader-epub--export-org (records)
  "Org text of RECORDS, grouped by chapter."
  (let ((out (list (format "#+TITLE: %s" (office-reader-epub--book-title))))
        chapter)
    (when-let* ((authors (office-reader-epub--book-authors)))
      (push (format "#+AUTHOR: %s\n" authors) out))
    (dolist (record records)
      (let* ((index (car (office-reader-epub--annotation-position record)))
             (label (if (= index most-positive-fixnum) "Unplaced"
                      (office-reader-epub--chapter-label index))))
        (unless (equal label chapter)
          (setq chapter label)
          (push (format "* %s" label) out))
        (push (format "#+BEGIN_QUOTE\n%s\n#+END_QUOTE" (plist-get record :quote)) out)
        (push (format "- Style :: %s (%s)" (office-reader-epub--annotation-heading-text record)
                      (plist-get record :color))
              out)
        (unless (string-empty-p (plist-get record :note))
          (push (format "- Note :: %s" (replace-regexp-in-string "\n" " " (plist-get record :note))) out))
        (push "" out)))
    (concat (string-join (nreverse out) "\n") "\n")))

(defun office-reader-epub-export-annotations (file)
  "Write the annotations of the book to FILE as Markdown (.md) or Org (.org) text."
  (interactive
   (progn (office-reader--require-doc)
          (list (read-file-name "Export annotations to: " nil nil nil
                                (concat (file-name-base (or buffer-file-name "annotations")) ".md")))))
  (office-reader--require-doc)
  (let ((records (office-reader-epub--annotations-in-book-order)))
    (unless records (user-error "This book has no annotations"))
    (let ((text (if (string-suffix-p ".org" file)
                    (office-reader-epub--export-org records)
                  (office-reader-epub--export-markdown records))))
      (with-temp-file file (insert text)))
    (message "Exported %d annotations to %s" (length records) (abbreviate-file-name file))
    file))

(provide 'office-reader-epub-annotations)
;;; office-reader-epub-annotations.el ends here
