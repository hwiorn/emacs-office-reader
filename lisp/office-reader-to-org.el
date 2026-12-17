;;; office-reader-to-org.el --- Convert office documents to Org mode via Weavon -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Export any structured document opened in `office-reader' (Word/ODT/RTF,
;; HWP/HWPX, PDF/AZW4, EPUB/MOBI/FB2, Deck/PPTX, Grid/XLSX/ODS, DjVu) into a
;; full-fidelity Org-mode (.org) document using Weavon
;; (https://github.com/weavon/weavon), a Pandoc 3.14-compatible converter in
;; pure Rust embedded as `office-reader-weavon-dyn' (with optional `weavon'
;; CLI fallback when the dynamic module is not installed).
;;
;; Live buffer state (including unsaved edits) is serialized to a temporary
;; native file (DOCX, PPTX, XLSX, EPUB, PDF, or HWP HTML) and converted through
;; Weavon's Pandoc AST -> Org writer with its standalone Org template.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-weavon)

(declare-function office-reader-require-module "office-reader")
(declare-function office-reader-module-path "office-reader")
(declare-function office-reader-formats--exec "office-reader-formats")
(declare-function office-reader-formats-parse-pages "office-reader-formats")
(declare-function office-reader-formats--write-text-with-options "office-reader-formats")
(declare-function office-reader-formats-save "office-reader-formats")
(declare-function office-reader-formats-pdf-extract "office-reader-formats")
(declare-function office-reader-formats-call-with-pdf "office-reader-formats")
(declare-function office-reader-page-count "office-reader-core")
(declare-function office-reader-pdf-dyn-save "office-reader-pdf-dyn")
(declare-function office-reader-azw4--extract "office-reader-azw4")
(defvar office-reader-azw4--source)
(declare-function office-reader-djvu-dyn-page-text "office-reader-djvu-dyn")
(declare-function office-reader-weavon-dyn-convert-string "office-reader-weavon-dyn")
(declare-function office-reader-weavon-dyn-convert-file "office-reader-weavon-dyn")
(declare-function office-reader-weavon-dyn-version "office-reader-weavon-dyn")

(defun office-reader-to-org-string (text from &optional standalone)
  "Convert string TEXT from format FROM to Org-mode text via Weavon.
When STANDALONE is non-nil (default nil), emit standalone Org metadata headers."
  (office-reader-weavon-convert-string text from "org" standalone))

(defun office-reader-to-org-file (file &optional from standalone)
  "Convert FILE from format FROM (nil to infer from extension) to Org via Weavon.
When STANDALONE is non-nil, emit standalone Org metadata headers."
  (office-reader-weavon-convert-file file from "org" standalone))

(defun office-reader-to-org-html (html &optional standalone)
  "Convert HTML string into Org-mode text via Weavon."
  (office-reader-to-org-string (or html "") "html" standalone))

;;;; Metadata helpers

(defun office-reader-to-org--parse-info (info)
  "Parse JSON or `key: value' lines from INFO string into a lowercase-key alist."
  (let ((text (string-trim (or info ""))))
    (cond
     ((string-empty-p text) nil)
     ((string-prefix-p "{" text)
      (condition-case nil
          (let ((obj (json-parse-string text :object-type 'alist :array-type 'list
                                        :null-object nil :false-object nil))
                pairs)
            (dolist (cell obj)
              (let ((k (downcase (format "%s" (car cell))))
                    (v (cdr cell)))
                (when (and (stringp v) (not (string-blank-p v)))
                  (push (cons k (string-trim v)) pairs))))
            (nreverse pairs))
        (error nil)))
     (t
      (let (pairs)
        (dolist (line (split-string text "\n" t))
          (when (string-match "\\`[ \t]*\\([^:]+\\):[ \t]*\\(.*\\)\\'" line)
            (let ((k (downcase (string-trim (match-string 1 line))))
                  (v (string-trim (match-string 2 line))))
              (unless (string-empty-p v)
                (push (cons k v) pairs)))))
        (nreverse pairs))))))

(defun office-reader-to-org--default-title ()
  "Fallback document title derived from `buffer-file-name' or `buffer-name'."
  (if buffer-file-name
      (file-name-base buffer-file-name)
    (replace-regexp-in-string "\\`\\*\\|\\*\\'" "" (buffer-name))))

(defun office-reader-to-org--info-header ()
  "Build an Org metadata header from `office-reader-backend-info' of the buffer."
  (let* ((info (ignore-errors (office-reader-backend-info office-reader-format office-reader--doc)))
         (pairs (office-reader-to-org--parse-info info))
         (title (or (cdr (assoc "title" pairs)) (office-reader-to-org--default-title)))
         (author (or (cdr (assoc "author" pairs)) (cdr (assoc "creator" pairs))))
         (date (or (cdr (assoc "date" pairs)) (cdr (assoc "created" pairs))))
         (lang (cdr (assoc "language" pairs)))
         (lines (list (format "#+TITLE: %s" (replace-regexp-in-string "[\r\n]+" " " title)))))
    (when (and (stringp author) (not (string-blank-p author)))
      (push (format "#+AUTHOR: %s" (replace-regexp-in-string "[\r\n]+" " " author)) lines))
    (when (and (stringp date) (not (string-blank-p date)))
      (push (format "#+DATE: %s" (replace-regexp-in-string "[\r\n]+" " " date)) lines))
    (when (and (stringp lang) (not (string-blank-p lang)))
      (push (format "#+LANGUAGE: %s" (replace-regexp-in-string "[\r\n]+" " " lang)) lines))
    (concat (mapconcat #'identity (nreverse lines) "\n") "\n\n")))

(defun office-reader-to-org--ensure-header (org-text)
  "Ensure ORG-TEXT starts with a `#+title:'/`#+TITLE:' keyword and ends with a newline."
  (let* ((body (string-trim-right (or org-text "")))
         (case-fold-search t)
         (has-title (string-match-p "^#\\+title:" body))
         (full (if has-title
                   body
                 (concat (office-reader-to-org--info-header) (string-trim-left body)))))
    (if (string-empty-p full)
        (office-reader-to-org--info-header)
      (concat full "\n"))))

;;;; Per-format document converters (backed by Weavon)

(defun office-reader-to-org--with-temp-file (ext fn)
  "Create a temporary file with extension EXT, call FN with its path, and clean up."
  (let ((tmp (make-temp-file "office-reader-weavon-" nil (concat "." ext))))
    (unwind-protect
        (funcall fn tmp)
      (when (file-exists-p tmp)
        (delete-file tmp)))))

(defun office-reader-to-org--word ()
  "Convert the current Word buffer to Org via Weavon's DOCX reader."
  (office-reader-to-org--with-temp-file "docx"
    (lambda (tmp)
      (office-reader-backend-save 'word office-reader--doc tmp nil)
      (office-reader-to-org--ensure-header
       (office-reader-to-org-file tmp "docx" t)))))

(defun office-reader-to-org--hwp ()
  "Convert the current HWP/HWPX buffer to Org via HWP HTML export + Weavon."
  (office-reader-to-org--with-temp-file "html"
    (lambda (tmp)
      (office-reader-formats--exec 'hwp "file:export-html" :path tmp)
      (office-reader-to-org--ensure-header
       (office-reader-to-org-file tmp "html" t)))))

(defun office-reader-to-org--epub ()
  "Convert the current EPUB buffer to Org via Weavon's EPUB reader."
  (office-reader-to-org--with-temp-file "epub"
    (lambda (tmp)
      (office-reader-backend-save 'epub office-reader--doc tmp nil)
      (office-reader-to-org--ensure-header
       (office-reader-to-org-file tmp "epub" t)))))

(defun office-reader-to-org--deck ()
  "Convert the current presentation buffer to Org via Weavon's PPTX reader."
  (office-reader-to-org--with-temp-file "pptx"
    (lambda (tmp)
      (office-reader-backend-save 'deck office-reader--doc tmp nil)
      (office-reader-to-org--ensure-header
       (office-reader-to-org-file tmp "pptx" t)))))

(defun office-reader-to-org--grid ()
  "Convert the current spreadsheet buffer to Org via Weavon's XLSX reader."
  (office-reader-to-org--with-temp-file "xlsx"
    (lambda (tmp)
      (office-reader-backend-save 'grid office-reader--doc tmp "xlsx")
      (office-reader-to-org--ensure-header
       (office-reader-to-org-file tmp "xlsx" t)))))

(defun office-reader-to-org--pdf (options)
  "Convert the current PDF/AZW4 buffer to Org via Weavon's layout-aware PDF reader.
Respects `:pages' in OPTIONS when specified."
  (let* ((spec (plist-get options :pages))
         (has-spec (and (stringp spec) (not (string-blank-p spec))))
         (pages (when has-spec
                  (office-reader-formats-parse-pages spec (office-reader-page-count)))))
    (office-reader-to-org--with-temp-file "pdf"
      (lambda (full-pdf)
        (if (bound-and-true-p office-reader-azw4--source)
            (office-reader-azw4--extract office-reader-azw4--source full-pdf)
          (office-reader-pdf-dyn-save office-reader--doc full-pdf nil))
        (if pages
            (office-reader-to-org--with-temp-file "pdf"
              (lambda (sub-pdf)
                (office-reader-formats-pdf-extract full-pdf sub-pdf pages)
                (office-reader-to-org--ensure-header
                 (office-reader-to-org-file sub-pdf "pdf" t))))
          (office-reader-to-org--ensure-header
           (office-reader-to-org-file full-pdf "pdf" t)))))))

(defun office-reader-to-org--djvu (options)
  "Convert the current DjVu buffer's OCR text layer to Org via Weavon.
Respects `:pages' in OPTIONS."
  (let* ((total (office-reader-page-count))
         (pages (office-reader-formats-parse-pages (plist-get options :pages) total))
         (sections
          (mapcar (lambda (n)
                    (let ((txt (string-trim (or (office-reader-djvu-dyn-page-text office-reader--doc (1- n)) ""))))
                      (if (string-empty-p txt)
                          (format "# Page %d\n" n)
                        (format "# Page %d\n\n%s\n" n txt))))
                  pages))
         (md (mapconcat #'identity sections "\n")))
    (office-reader-to-org--ensure-header
     (office-reader-to-org-string md "markdown" nil))))

;;;; Public entry points

(defun office-reader-to-org-buffer (&optional options)
  "Convert the current `office-reader' document buffer into an Org-mode string.
OPTIONS is an optional plist (e.g. `(:pages \"1-3\")' for PDF/DjVu)."
  (office-reader--require-doc)
  (pcase office-reader-format
    ('word (office-reader-to-org--word))
    ('hwp  (office-reader-to-org--hwp))
    ('epub (office-reader-to-org--epub))
    ('deck (office-reader-to-org--deck))
    ('grid (office-reader-to-org--grid))
    ('pdf  (office-reader-to-org--pdf options))
    ('djvu (office-reader-to-org--djvu options))
    (other (user-error "office-reader: Org conversion is not supported for format `%s'" other))))

(defun office-reader-to-org-write (file &optional options)
  "Write the current `office-reader' document as an Org-mode file to FILE.
OPTIONS follows `office-reader-formats' text/page options.  Return `(list FILE)'."
  (let ((org-text (office-reader-to-org-buffer options)))
    (office-reader-formats--write-text-with-options org-text file options)))

;;;###autoload
(defun office-reader-export-to-org (&optional file)
  "Export the current `office-reader' document to an Org-mode FILE via Weavon."
  (interactive)
  (office-reader--require-doc)
  (let* ((id (intern (format "%s-org" office-reader-format)))
         (default-name (if buffer-file-name
                           (concat (file-name-sans-extension buffer-file-name) ".org")
                         "document.org"))
         (target (or file (read-file-name "Export to Org file: " nil nil nil
                                          (file-name-nondirectory default-name)))))
    (require 'office-reader-formats)
    (let ((written (office-reader-formats-save id target nil)))
      (when (called-interactively-p 'any)
        (message "Exported Org document to %s" (car written)))
      written)))

(provide 'office-reader-to-org)
;;; office-reader-to-org.el ends here
