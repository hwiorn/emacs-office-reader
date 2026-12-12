;;; office-reader-hwp-util.el --- Helpers of the HWP tests  -*- lexical-binding: t; -*-

;; Fixtures and a visiting macro the HWP test files share.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-hwp)

(defconst orh-test--fixtures
  (expand-file-name "fixtures/hwp/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orh-test--require-module ()
  "Load the HWP module, or skip unless OFFICE_READER_REQUIRE_MODULES lists hwp."
  (let ((ready (or (featurep 'office-reader-hwp-dyn) (office-reader-module-path 'hwp))))
    (if (member "hwp" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                    "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-hwp-dyn is not built")))
    (office-reader-require-module 'hwp)))

(defun orh-test--copy (name &optional new-name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "orh-test" t)))
    (copy-file (expand-file-name name orh-test--fixtures)
               (expand-file-name (or new-name name) dir))
    (expand-file-name (or new-name name) dir)))

(defmacro orh-test--visiting (file &rest body)
  "Visit FILE with `find-file' in a selected window, run BODY, kill the buffer."
  (declare (indent 1))
  `(let* ((large-file-warning-threshold nil) ; never wait at the large-file prompt
          (buf (find-file ,file)))
     (unwind-protect
         (with-current-buffer buf ,@body)
       (with-current-buffer buf (set-buffer-modified-p nil))
       (kill-buffer buf))))

(defun orh-test--text ()
  "Plain text of the current buffer's document."
  (office-reader-backend-text 'hwp office-reader--doc))

(provide 'office-reader-hwp-util)
;;; office-reader-hwp-util.el ends here
