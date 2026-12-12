;;; office-reader-org-template-util.el --- Helpers of the Org template tests  -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org)
(require 'office-reader-org-template)

(defconst ort-test--fixtures
  (expand-file-name "fixtures/org-template/" (file-name-directory (or load-file-name buffer-file-name)))
  "Directory of the Org template fixtures.")

(defun ort-test--context (text &optional babel)
  "Template context of the Org TEXT; BABEL evaluates the named source blocks."
  (with-temp-buffer
    (insert text)
    (let ((org-inhibit-startup t)) (org-mode))
    (setq default-directory (file-name-as-directory temporary-file-directory))
    (office-reader-org-template-collect nil babel)))

(provide 'office-reader-org-template-util)
;;; office-reader-org-template-util.el ends here
