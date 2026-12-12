;;; office-reader-verify-position-test.el --- Last reading position in every format  -*- lexical-binding: t; -*-

;;; Commentary:

;; User-visible check: open a document, move to a non-initial position, kill
;; the buffer, reopen it, and land on the same position again.  The second
;; half of each test replays an Emacs restart: the save-place alist is written
;; to its file, dropped from memory, and read back by the normal find-file
;; path.

;;; Code:

(require 'office-reader-verify-util)
(require 'saveplace)

(defun orv-position--round-trip (format &optional restart)
  "Move, kill, reopen FORMAT; return (BEFORE . AFTER).
RESTART is nil, t (real reload of the save-place file) or `raw' (file read
with `read', skipping `save-place--normalize-alist')."
  (orv-require format)
  (let ((file (orv-copy format)) before)
    (orv-with-save-place
      (orv-visiting file
        (orv-goto format)
        (setq before (orv-where format)))
      (when restart (orv-emacs-restart (eq restart 'raw)))
      (orv-visiting file
        (cons before (orv-where format))))))

;; Formats whose position survives through `office-reader-saveplace-mode'.
;; Grid (sheet and cell) and EPUB (scroll offset inside the chapter) do not:
;; the saveplace record only carries the generic page number.
(defconst orv-position--saveplace-gaps '()
  "Formats with a known gap in the save-place record.")

(dolist (format '(hwp pdf word deck grid epub))
  (let ((gap (memq format orv-position--saveplace-gaps)))
    (eval
     `(progn
        (ert-deftest ,(intern (format "orv-position/%s/should-return-to-last-position-after-kill-and-reopen" format)) ()
          ,@(when gap '(:expected-result :failed))
          (let ((r (orv-position--round-trip ',format)))
            (when-let* ((want (alist-get ',format orv-where-expected)))
              (should (equal want (car r))))
            (should (equal (car r) (cdr r)))))
        (ert-deftest ,(intern (format "orv-position/%s/should-return-to-last-position-from-saved-place-file" format)) ()
          ,@(when gap '(:expected-result :failed))
          (let ((r (orv-position--round-trip ',format 'raw)))
            (should (equal (car r) (cdr r)))))
        ;; Positions live in `office-reader-places-file', not in
        ;; `save-place-alist', whose records Emacs reads as file names.
        (ert-deftest ,(intern (format "orv-position/%s/should-reload-place-file-through-find-file-after-emacs-restart" format)) ()
          (let ((r (orv-position--round-trip ',format t)))
            (should (equal (car r) (cdr r))))))
     t)))

(ert-deftest orv-position/epub/should-return-to-scroll-offset-through-its-own-places-file ()
  (orv-require 'epub)
  (let ((file (orv-copy 'epub)) before)
    (let* ((office-reader-epub-places-file
            (expand-file-name "p.eld" (make-temp-file "orv-ep" t))))
      (orv-visiting file
        (orv-goto 'epub)
        (setq before (orv-where 'epub)))
      (orv-visiting file
        (should (equal before (orv-where 'epub)))
        (should (> (plist-get (orv-where 'epub) :spine) 1))))))

(ert-deftest orv-position/pdf/should-return-to-zoom-and-rotation-with-the-page ()
  (orv-require 'pdf)
  (let ((file (orv-copy 'pdf)) before)
    (orv-with-save-place
      (orv-visiting file
        (office-reader-goto-page 3)
        (office-reader-set-scale 1.75)
        (office-reader-set-rotation 90)
        (setq before (list (office-reader-current-page) (office-reader-current-scale)
                           (office-reader-current-rotation))))
      (orv-emacs-restart 'raw)
      (orv-visiting file
        (should (equal before (list (office-reader-current-page) (office-reader-current-scale)
                                    (office-reader-current-rotation))))))))

(dolist (format '(hwp word))
  (eval
   `(ert-deftest ,(intern (format "orv-position/%s/should-return-caret-to-its-page-after-kill-and-reopen" format)) ()
      ,@(when (eq format 'word) '(:expected-result :failed))
      (orv-require ',format)
      (let ((file (orv-copy ',format)) caret-page)
        (orv-with-save-place
          (orv-visiting file
            (office-reader-toggle-read-only)
            (office-reader-caret-document-end)
            (setq caret-page (plist-get (plist-get office-reader--edit-state :caret) :page))
            (should (> caret-page 0))
            (office-reader-toggle-read-only))
          (orv-visiting file
            (office-reader-toggle-read-only)
            (should (equal caret-page
                           (plist-get (plist-get office-reader--edit-state :caret) :page)))))))
   t))


(dolist (format '(hwp pdf word deck grid epub))
  (eval
   `(ert-deftest ,(intern (format "orv-open/%s/should-run-every-mode-hook-without-error" format)) ()
      "Opening must not stop the mode hooks (annotations, remembered places, ...)."
      (orv-require ',format)
      (let ((file (orv-copy ',format)))
        (with-current-buffer (messages-buffer)
          (let ((inhibit-read-only t)) (erase-buffer)))
        (orv-visiting file
          (should office-reader-annotations-mode))
        (with-current-buffer (messages-buffer)
          (should-not (string-search "File mode specification error" (buffer-string))))))
   t))

(provide 'office-reader-verify-position-test)
;;; office-reader-verify-position-test.el ends here
