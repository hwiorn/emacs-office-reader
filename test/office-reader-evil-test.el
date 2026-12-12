;;; office-reader-evil-test.el --- Evil integration tests  -*- lexical-binding: t; -*-

;; Run with Evil installed (skipped otherwise): initial states, the state
;; switch on entering edit mode, visual state as an engine selection and the
;; d, c, y operators with a motion.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-word)

(defconst orev-test--fixtures
  (expand-file-name "fixtures/word/" (file-name-directory (or load-file-name buffer-file-name))))

(defmacro orev-test--visiting (&rest body)
  "Visit the Word fixture with Evil on, run BODY, clean up."
  (declare (indent 0))
  `(progn
     (unless (require 'evil nil t) (ert-skip "evil is not installed"))
     (unless (or (featurep 'office-reader-word-dyn) (office-reader-module-path 'word))
       (ert-skip "office-reader-word-dyn is not built"))
     (office-reader-require-module 'word)
     (delete-other-windows)
     (let* ((dir (make-temp-file "orev-test" t))
            (file (expand-file-name "sample.docx" dir))
            (large-file-warning-threshold nil)
            buf)
       (copy-file (expand-file-name "sample.docx" orev-test--fixtures) file)
       (setq buf (find-file file))
       (unwind-protect
           (with-current-buffer buf
             (evil-local-mode 1)
             ,@body)
         (when (buffer-live-p buf)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))
         (delete-other-windows)))))

(defun orev-test--text ()
  "The document text."
  (office-reader-backend-text 'word office-reader--doc))

(ert-deftest orev-view-mode-is-motion-state-and-edit-mode-is-normal-state ()
  (orev-test--visiting
    (should (eq evil-state 'motion))
    (office-reader-toggle-read-only 1)
    (should (eq evil-state 'normal))
    (office-reader-toggle-read-only -1)
    (should (eq evil-state 'motion))))

(ert-deftest orev-visual-state-is-an-engine-selection ()
  (orev-test--visiting
    (office-reader-toggle-read-only 1)
    (office-reader-run-command "caret.docStart")
    (should (plist-get office-reader--edit-state :collapsed))
    (evil-visual-state)
    (office-reader-run-command "caret.wordRight")
    (should-not (plist-get office-reader--edit-state :collapsed))
    (evil-normal-state)
    (should (plist-get office-reader--edit-state :collapsed))))

(ert-deftest orev-dw-cuts-a-word-and-yw-leaves-the-text ()
  (orev-test--visiting
    (office-reader-toggle-read-only 1)
    (office-reader-run-command "caret.docStart")
    (let* ((before (orev-test--text))
           (first (car (split-string before "[ \n]" t))))
      (execute-kbd-macro (kbd "y w"))
      (should (equal (orev-test--text) before))
      (office-reader-run-command "caret.docStart")
      (execute-kbd-macro (kbd "d w"))
      (let ((after (orev-test--text)))
        (should-not (string-prefix-p first after))
        (should (< (length after) (length before)))
        (should (<= (- (length before) (length after)) (1+ (length first))))
        (should (string-suffix-p (substring before (- (length before) 200)) after))))))

(ert-deftest orev-cw-cuts-and-enters-insert-state ()
  (orev-test--visiting
    (office-reader-toggle-read-only 1)
    (office-reader-run-command "caret.docStart")
    (execute-kbd-macro (kbd "c w"))
    (should (eq evil-state 'insert))))

(provide 'office-reader-evil-test)
;;; office-reader-evil-test.el ends here
