;;; office-reader-org-export-test-util.el --- Helpers of the Org export tests  -*- lexical-binding: t; -*-

;; Shared by office-reader-org-export-test.el, -targets-test.el and
;; -controls-test.el.  Tests of a format skip when that module is not built,
;; unless OFFICE_READER_REQUIRE_MODULES lists it.

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'org)
(require 'office-reader)
(require 'office-reader-org-export)

(defconst ore-test--fixtures
  (expand-file-name "fixtures/org/" (file-name-directory (or load-file-name buffer-file-name))))

(defconst ore-test--fixtures-root
  (expand-file-name "../../../" ore-test--fixtures)
  "The root of the checkout.")

(defun ore-test--module (format)
  "Load FORMAT's module, or skip unless OFFICE_READER_REQUIRE_MODULES lists it."
  (let ((ready (or (featurep (office-reader-module-feature format))
                   (office-reader-module-path format))))
    (if (member (symbol-name format)
                (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip (format "office-reader-%s-dyn is not built" format))))
    (office-reader-require-module format)))

(defun ore-test--workdir ()
  "A fresh directory holding a copy of the fixtures; return its name."
  (let ((dir (make-temp-file "ore-test" t)))
    (copy-directory ore-test--fixtures dir nil t t)
    (file-name-as-directory dir)))

(defun ore-test--export (format &optional name)
  "Export the sample (or fixture NAME) to FORMAT in a scratch copy; return the file."
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name (or name "sample.org") dir)))
    (with-current-buffer (find-file-noselect org)
      (unwind-protect
          (office-reader-org-export-to-file format)
        (set-buffer-modified-p nil)
        (kill-buffer)))))

(defun ore-test--unzip (file member)
  "Contents of archive MEMBER of FILE, or skip when unzip is missing."
  (unless (executable-find "unzip") (ert-skip "unzip is missing"))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (call-process "unzip" nil t nil "-p" file member)
    (decode-coding-string (buffer-string) 'utf-8)))

(defun ore-test--unzip-list (file)
  "Member names of the archive FILE."
  (unless (executable-find "unzip") (ert-skip "unzip is missing"))
  (with-temp-buffer
    (call-process "unzip" nil t nil "-Z1" file)
    (split-string (buffer-string) "\n" t)))

(defun ore-test--count (regexp string)
  (let ((n 0) (start 0))
    (while (string-match regexp string start)
      (setq n (1+ n) start (match-end 0)))
    n))

(defun ore-test--head (file n)
  "The first N bytes of FILE as a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file nil 0 n)
    (buffer-string)))

(defun ore-test--lines (text)
  (split-string text "\n"))

(provide 'office-reader-org-export-test-util)
;;; office-reader-org-export-test-util.el ends here
