;;; office-reader-image-dired-ui-view-test.el --- Tests for gestures in the image-dired display buffer -*- lexical-binding: t; -*-

;;; Commentary:

;; The events go through the key bindings of the display buffer, in the window
;; that shows it.  Images are 1x1 PNGs for the tests that need none of image-dired's
;; thumbnails; documents are the shared fixtures.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-gesture)
(require 'office-reader-image-dired-ui-source-test)
(require 'office-reader-image-dired-ui-pages-test)

(defun ordiv--window ()
  "The window showing the display buffer; one is made when batch Emacs did not."
  (let ((buffer (get-buffer image-dired-display-image-buffer)))
    (or (get-buffer-window buffer)
        (let ((window (split-window nil nil 'below)))
          (set-window-buffer window buffer)
          window))))

(defun ordiv--posn (window x)
  "A click position at pixel X of WINDOW."
  (list window 1 (cons (round x) 10) 0 nil 1 '(0 . 0) nil '(0 . 0) '(1 . 1)))

(defun ordiv--send (event)
  "Run the command of the display buffer for EVENT's type with EVENT."
  (with-current-buffer image-dired-display-image-buffer
    (let ((command (key-binding (vector (car event)) t)))
      (should command)
      (let ((last-command-event event))
        (funcall-interactively command event)))))

(defun ordiv--forget ()
  "Forget the swipe and pinch state of the display buffer."
  (with-current-buffer image-dired-display-image-buffer
    (setq office-reader-gesture--swipe nil office-reader-gesture--pinch nil)))

(defun ordiv--source-name ()
  "Name of the file the display buffer shows."
  (file-name-nondirectory
   (buffer-local-value 'office-reader-image-dired--source (get-buffer image-dired-display-image-buffer))))

(defmacro ordiv-with-documents (&rest body)
  "Run BODY with the display buffer showing the first of two documents."
  (declare (indent 0))
  `(progn
     (orv-require 'pdf)
     (ordiu-with-thumbs (dir "pdf/four-pages.pdf" "pdf/multipage4.pdf")
       (ordiu--show "four-pages.pdf")
       (let* ((window (ordiv--window))
              (width (window-body-width window t)))
         (ignore width)
         (ordiv--forget)
         ,@body))))

(ert-deftest ordiv-the-display-buffer-has-the-gesture-bindings ()
  (ordiv-with-documents
    (with-current-buffer image-dired-display-image-buffer
      (should (eq (office-reader-gesture--format) 'image))
      (should (office-reader-gesture--active-p :swipe))
      (dolist (key '([mouse-1] [double-mouse-1] [touchscreen-scroll] [wheel-left] [wheel-right]
                     [pinch] [touchscreen-pinch] [touchscreen-hold]))
        (should (key-binding key t))))))

(ert-deftest ordiv-a-swipe-turns-pages-and-goes-to-the-next-file-past-the-last-page ()
  (ordiv-with-documents
    (ordiv--send (list 'touchscreen-scroll window -120 0))
    (should (= (ordip--page) 1))
    (ordiv--forget)
    (ordiv--send (list 'touchscreen-scroll window 120 0))
    (should (= (ordip--page) 0))
    (should (equal (ordiv--source-name) "four-pages.pdf"))
    (ordiv--forget)
    (with-current-buffer image-dired-display-image-buffer (office-reader-image-dired-view-last-page))
    (ordiv--send (list 'touchscreen-scroll window -120 0))
    (should (equal (ordiv--source-name) "multipage4.pdf"))
    (should (= (ordip--page) 0))))

(ert-deftest ordiv-the-tap-zones-turn-pages ()
  (ordiv-with-documents
    (ordiv--send (list 'mouse-1 (ordiv--posn window (* width 0.9))))
    (should (= (ordip--page) 1))
    (ordiv--forget)
    (ordiv--send (list 'mouse-1 (ordiv--posn window (* width 0.9))))
    (should (= (ordip--page) 2))
    (ordiv--send (list 'mouse-1 (ordiv--posn window (* width 0.1))))
    (should (= (ordip--page) 1))))

(ert-deftest ordiv-the-sideways-wheel-turns-pages ()
  (ordiv-with-documents
    (ordiv--send (list 'wheel-right (ordiv--posn window 50) 1 nil (cons 130.0 0.0)))
    (should (= (ordip--page) 1))
    (ordiv--forget)
    (ordiv--send (list 'wheel-left (ordiv--posn window 50) 1 nil (cons 130.0 0.0)))
    (should (= (ordip--page) 0))))

(ert-deftest ordiv-a-pinch-zooms-and-a-double-tap-toggles-the-fit ()
  (ordiv-with-documents
    (let (zooms fits)
      (cl-letf (((symbol-function 'image-increase-size) (lambda (ratio &rest _) (push ratio zooms)))
                ((symbol-function 'office-reader-image-fit) (lambda (&optional mode) (push mode fits))))
        (let ((posn (ordiv--posn window 40)))
          (ordiv--send (list 'pinch posn 0.0 0.0 1.0 0.0))
          (ordiv--send (list 'pinch posn 0.01 0.0 1.5 0.0))
          (office-reader-gesture--pinch-commit (get-buffer image-dired-display-image-buffer)))
        (should (= (length zooms) 1))
        (should (< (abs (- (car zooms) 1.5)) 1e-6))
        (ordiv--send (list 'double-mouse-1 (ordiv--posn window (* width 0.5))))
        (should (equal fits '(page)))))))

(ert-deftest ordiv-a-swipe-on-an-image-goes-to-the-next-file ()
  (ordiv-with-documents
    (with-current-buffer image-dired-display-image-buffer
      (setq office-reader-image-dired--pages nil)
      (office-reader-image-dired-view-mode 1)
      (should-not office-reader-image-gesture-step-function))
    (ordiv--forget)
    (ordiv--send (list 'touchscreen-scroll window -120 0))
    (should (equal (ordiv--source-name) "multipage4.pdf"))))

(provide 'office-reader-image-dired-ui-view-test)
;;; office-reader-image-dired-ui-view-test.el ends here
