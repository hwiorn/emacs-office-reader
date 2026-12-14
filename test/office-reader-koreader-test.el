;;; office-reader-koreader-test.el --- Tests for KOReader-style customizable gestures & region actions -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-koreader)
(require 'office-reader-verify-util)

(defconst orkr--fixtures
  (expand-file-name "fixtures" (file-name-directory (or load-file-name buffer-file-name))))

(ert-deftest orkr-9-zone-tap-classification-and-custom-elisp-callback ()
  (should (eq (office-reader-koreader-classify-tap-zone 10 10 300 300) 'top-left))
  (should (eq (office-reader-koreader-classify-tap-zone 150 10 300 300) 'top-center))
  (should (eq (office-reader-koreader-classify-tap-zone 290 10 300 300) 'top-right))
  (should (eq (office-reader-koreader-classify-tap-zone 150 150 300 300) 'middle-center))
  (should (eq (office-reader-koreader-classify-tap-zone 290 290 300 300) 'bottom-right))
  (let* ((seen-action nil)
         (seen-hook nil)
         (office-reader-tap-zone-actions
          `((top-left . ,(lambda (ctx) (setq seen-action (plist-get ctx :zone))))))
         (office-reader-tap-hook
          (list (lambda (ctx) (setq seen-hook (plist-get ctx :x))))))
    (should (eq (office-reader-koreader-dispatch-tap 15 20 300 300) 'top-left))
    (should (eq seen-action 'top-left))
    (should (= seen-hook 15))))

(ert-deftest orkr-4-edge-swipe-classification-and-custom-elisp-callback ()
  (should (eq (office-reader-koreader-classify-edge-swipe 10 200 10 100 1000 800) 'left-edge-up))
  (should (eq (office-reader-koreader-classify-edge-swipe 10 100 10 200 1000 800) 'left-edge-down))
  (should (eq (office-reader-koreader-classify-edge-swipe 980 200 980 100 1000 800) 'right-edge-up))
  (should (eq (office-reader-koreader-classify-edge-swipe 980 100 980 200 1000 800) 'right-edge-down))
  (should (eq (office-reader-koreader-classify-edge-swipe 300 10 200 10 1000 800) 'top-edge-left))
  (should (eq (office-reader-koreader-classify-edge-swipe 300 790 420 790 1000 800) 'bottom-edge-right))
  ;; Center drag is not an edge swipe
  (should-not (office-reader-koreader-classify-edge-swipe 500 400 500 300 1000 800))
  (let* ((got nil)
         (hooked nil)
         (office-reader-edge-swipe-actions
          `((left-edge-up . ,(lambda (ctx) (setq got (plist-get ctx :edge))))))
         (office-reader-edge-swipe-hook
          (list (lambda (ctx) (setq hooked (plist-get ctx :edge))))))
    (should (eq (office-reader-koreader-dispatch-edge-swipe 10 250 10 120 1000 800) 'left-edge-up))
    (should (eq got 'left-edge-up))
    (should (eq hooked 'left-edge-up))))

(ert-deftest orkr-selection-action-menu-runs-custom-elisp-action ()
  (let* ((captured nil)
         (hooked nil)
         (office-reader-selection-actions
          `(("Custom Elisp" . ,(lambda (ctx) (setq captured (plist-get ctx :text))))))
         (office-reader-selection-hook
          (list (lambda (ctx) (setq hooked (plist-get ctx :text))))))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _) "Custom Elisp")))
      (office-reader-selection-action-menu "Selected phrase"))
    (should (equal captured "Selected phrase"))
    (should (equal hooked "Selected phrase"))))

(ert-deftest orkr-zoom-to-region-and-capture-region-on-real-pdf ()
  (orv-require 'pdf)
  (skip-unless (and (fboundp 'zlib-available-p) (zlib-available-p)))
  (let ((file (expand-file-name "pdf/four-pages.pdf" orkr--fixtures))
        (out (make-temp-file "orkr-cap-" nil ".png")))
    (unwind-protect
        (orv-visiting file
          (cl-letf (((symbol-function 'window-inside-pixel-edges)
                     (lambda (&optional _win) '(0 0 1000 800))))
            (let ((before (office-reader-current-scale)))
              (office-reader-zoom-to-region '(50 50 250 250))
              (should (> (office-reader-current-scale) before))))
          (let* ((saved (office-reader-capture-region '(20 20 120 120) out))
                 (bytes (with-temp-buffer
                          (set-buffer-multibyte nil)
                          (insert-file-contents-literally saved)
                          (buffer-string)))
                 (full-size (office-reader--png-size
                             (cdr (office-reader--render-data
                                   (office-reader-current-page)
                                   (office-reader-current-scale)
                                   (office-reader-current-rotation)
                                   office-reader--dark-p
                                   (office-reader--backing-scale)))))
                 (crop-size (office-reader--png-size bytes)))
            (should (equal saved out))
            (should (equal (substring bytes 0 8) "\x89PNG\r\n\x1a\n"))
            ;; Cropped PNG must be strictly smaller than full page (no full-page pixel leakage)
            (should (< (car crop-size) (car full-size)))
            (should (< (cdr crop-size) (cdr full-size)))))
      (ignore-errors (delete-file out)))))

(ert-deftest orkr-invoke-uses-call-interactively-for-commands-and-ctx-for-lambdas ()
  (let ((called-arg :unset))
    (cl-letf (((symbol-function 'orkr--dummy-cmd)
               (lambda (&optional n) (interactive "p") (setq called-arg n))))
      (office-reader-koreader--invoke 'orkr--dummy-cmd '(:zone top-left))
      ;; Regular interactive command gets interactive arg (1), NOT the ctx plist!
      (should (equal called-arg 1)))
    (office-reader-koreader--invoke (lambda (ctx) (setq called-arg (plist-get ctx :zone)))
                                    '(:zone bottom-right))
    (should (eq called-arg 'bottom-right))))

(ert-deftest orkr-selection-menu-reads-backend-selection-text ()
  (orv-require 'pdf)
  (let ((file (expand-file-name "pdf/four-pages.pdf" orkr--fixtures))
        (seen nil))
    (orv-visiting file
      (let ((office-reader-selection-actions
             `(("Capture" . ,(lambda (ctx) (setq seen (plist-get ctx :text)))))))
        (cl-letf (((symbol-function 'office-reader-annotation-selection-text)
                   (lambda (_fmt _doc) "PDF Backend Selection"))
                  ((symbol-function 'completing-read)
                   (lambda (&rest _) "Capture")))
          (office-reader-selection-action-menu)
          (should (equal seen "PDF Backend Selection")))))))

(ert-deftest orkr-region-dispatch-supports-custom-elisp-default-action ()
  (let* ((seen-rect nil)
         (hook-rect nil)
         (office-reader-region-drag-default-action
          (lambda (ctx) (setq seen-rect (plist-get ctx :rect))))
         (office-reader-region-select-hook
          (list (lambda (ctx) (setq hook-rect (plist-get ctx :rect))))))
    (office-reader-koreader-dispatch-region '(10 20 110 220))
    (should (equal seen-rect '(10 20 110 220)))
    (should (equal hook-rect '(10 20 110 220)))))

(ert-deftest orkr-fast-edge-swipe-fires-without-pan-or-tap-misclassification ()
  (require 'office-reader-gesture)
  (let* ((win (selected-window))
         (fired nil)
         (panned nil)
         (office-reader-koreader-gestures t)
         (office-reader-edge-swipe-actions
          `((left-edge-up . ,(lambda (ctx) (setq fired (plist-get ctx :edge))))))
         (down (list 'down-mouse-1 (list win 1 '(10 . 250) 0)))
         (up (list 'drag-mouse-1 (list win 1 '(10 . 250) 0) (list win 1 '(10 . 120) 0))))
    (cl-letf (((symbol-function 'office-reader-gesture--touch-p) (lambda () t))
              ((symbol-function 'office-reader-gesture--active-p) (lambda (&optional _) t))
              ((symbol-function 'office-reader-gesture--format) (lambda () 'pdf))
              ((symbol-function 'office-reader-gesture-text-view-p) (lambda (_) nil))
              ((symbol-function 'window-body-width) (lambda (&rest _) 1000))
              ((symbol-function 'window-body-height) (lambda (&rest _) 800))
              ((symbol-function 'read-event) (lambda (&rest _) up))
              ((symbol-function 'office-reader-gesture--motion)
               (lambda (&rest _) (setq panned t))))
      (should (eq (office-reader-gesture-press down) t))
      (should (eq fired 'left-edge-up))
      (should-not panned))))

(provide 'office-reader-koreader-test)
;;; office-reader-koreader-test.el ends here
