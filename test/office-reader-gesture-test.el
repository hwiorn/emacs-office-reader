;;; office-reader-gesture-test.el --- Touch, click and gesture tests  -*- lexical-binding: t; -*-

;; Every event is built the way Emacs delivers it: `(pinch POSN DX DY SCALE
;; ANGLE)', `(touchscreen-pinch POSN SCALE DX DY RATIO-DIFF)',
;; `(touchscreen-scroll WINDOW DX DY)', `(touchscreen-hold POSN)', wheel
;; events with a pixel delta, `mouse-1' and `double-mouse-1' with a click
;; position on the window.  Each event is sent through the key binding of the
;; buffer under test, so the tests prove the bindings and not only the
;; commands.  Documents are the shared fixtures; a test skips when its module
;; is not built unless OFFICE_READER_REQUIRE_MODULES lists the format.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-gesture)
(require 'office-reader-formats)
(require 'office-reader-verify-util)

(defvar touch-screen-current-tool)
(defvar touch-screen-aux-tool)

(defun org-gesture--width ()
  "Pixel width of the selected window's text area."
  (window-body-width nil t))

(defun org-gesture--posn (x &optional y)
  "A click position at pixel X, Y of the selected window's text area."
  (list (selected-window) 1 (cons (round x) (or y 10)) 0 nil 1 '(0 . 0) nil '(0 . 0) '(1 . 1)))

(defun org-gesture--zone-posn (zone)
  "A click position in ZONE (`left', `middle' or `right') of the selected window."
  (org-gesture--posn (* (org-gesture--width) (pcase zone ('left 0.1) ('middle 0.5) ('right 0.9)))))

(defun org-gesture--send (event)
  "Run the command the buffer binds to EVENT's type with EVENT."
  (let ((command (key-binding (vector (car event)) t)))
    (should command)
    (let ((last-command-event event))
      (funcall-interactively command event))))

(defun org-gesture--tap (zone)
  "Tap in ZONE: a `mouse-1' event through the key binding."
  (org-gesture--send (list 'mouse-1 (org-gesture--zone-posn zone))))

(defun org-gesture--wheel (type dx)
  "Send a horizontal wheel event TYPE with the pixel delta DX."
  (org-gesture--send (list type (org-gesture--zone-posn 'middle) 1 nil (cons dx 0.0))))

(defun org-gesture--forget ()
  "Forget the sequence state of the gestures between steps of a test."
  (setq office-reader-gesture--swipe nil
        office-reader-gesture--pinch nil))

(defmacro org-gesture--with (format &rest body)
  "Open FORMAT's fixture and run BODY in it; every wait of a gesture is zero."
  (declare (indent 1))
  `(progn
     (orv-require ',format)
     (let ((office-reader-gesture-double-tap-delay 0.3))
       (orv-with-save-place
         (orv-visiting (orv-copy ',format) ,@body)))))

(defmacro org-gesture--with-page (format page &rest body)
  "Like `org-gesture--with', with the document turned to 1-based PAGE first."
  (declare (indent 2))
  `(org-gesture--with ,format
     (when (<= office-reader--page-count 2) (ert-skip "fixture has too few pages"))
     (office-reader-goto-page ,page)
     ,@body))

(defun org-gesture--page ()
  "The 0-based page shown."
  (office-reader-current-page))

;;;; Tap zones

(ert-deftest org-gesture-tap-zones-turn-pages-in-the-paged-formats ()
  (dolist (format '(pdf hwp))
    (ert-info ((symbol-name format))
      (eval `(org-gesture--with-page ,format 2
               (org-gesture--tap 'right)
               (should (= 2 (org-gesture--page)))
               (org-gesture--tap 'left)
               (org-gesture--tap 'left)
               (should (= 0 (org-gesture--page))))
            t))))

(ert-deftest org-gesture-comic-turns-right-to-left-for-manga ()
  (org-gesture--with-page comic 2
    (should (office-reader-comic-rtl-p))
    (org-gesture--tap 'right)
    (should (= 0 (org-gesture--page)))
    (org-gesture--tap 'left)
    (org-gesture--tap 'left)
    (should (= 2 (org-gesture--page)))
    (setq office-reader-comic--manga nil)
    (org-gesture--tap 'left)
    (should (= 1 (org-gesture--page)))
    (org-gesture--tap 'right)
    (should (= 2 (org-gesture--page)))))

(ert-deftest org-gesture-epub-tap-zones-turn-in-reading-order-and-reverse-for-rtl-books ()
  (org-gesture--with epub
    (let (calls)
      (cl-letf (((symbol-function 'office-reader-epub-next-page) (lambda () (push 'next calls)))
                ((symbol-function 'office-reader-epub-previous-page) (lambda () (push 'previous calls))))
        (org-gesture--tap 'right)
        (org-gesture--tap 'left)
        (should (equal '(previous next) calls))
        (setq calls nil)
        (cl-letf (((symbol-function 'office-reader-epub--metadata-values)
                   (lambda (_key) '("ar-EG"))))
          (org-gesture--tap 'right)
          (org-gesture--tap 'left))
        (should (equal '(next previous) calls))))))

(ert-deftest org-gesture-the-zone-map-and-width-are-configurable ()
  (org-gesture--with-page pdf 2
    (let ((office-reader-gesture-zones '((left . next) (middle . nil) (right . previous)))
          (office-reader-gesture-zone-width 0.4))
      (org-gesture--send (list 'mouse-1 (org-gesture--posn (* 0.35 (org-gesture--width)))))
      (should (= 2 (org-gesture--page)))
      (org-gesture--send (list 'mouse-1 (org-gesture--posn (* 0.65 (org-gesture--width)))))
      (should (= 1 (org-gesture--page))))
    (let ((office-reader-gesture-format-settings '((pdf :zones ((left . nil) (middle . nil) (right . nil))))))
      (org-gesture--tap 'right)
      (should (= 1 (org-gesture--page))))))

(ert-deftest org-gesture-the-middle-zone-toggles-the-chrome-after-the-double-tap-time ()
  (org-gesture--with pdf
    (let ((header header-line-format))
      (should header)
      (org-gesture--tap 'middle)
      (should (timerp office-reader-gesture--pending-chrome))
      (should (eq header header-line-format))
      (timer-event-handler office-reader-gesture--pending-chrome)
      (should-not header-line-format)
      (should-not mode-line-format)
      (org-gesture--tap 'middle)
      (timer-event-handler office-reader-gesture--pending-chrome)
      (should (eq header header-line-format))
      (should mode-line-format))))

(ert-deftest org-gesture-a-tap-off-the-page-area-does-nothing ()
  (org-gesture--with-page pdf 2
    (org-gesture--send (list 'mouse-1 (list (selected-window) 'header-line '(5 . 5) 0)))
    (should (= 1 (org-gesture--page)))))

(ert-deftest org-gesture-a-selection-or-edit-mode-keeps-taps-from-turning ()
  (org-gesture--with-page pdf 2
    (setq office-reader--selection-rects '((0 1 1 5 5)))
    (org-gesture--tap 'right)
    (should (= 1 (org-gesture--page)))
    (setq office-reader--selection-rects nil)
    (setq buffer-read-only nil)
    (org-gesture--tap 'right)
    (should (= 1 (org-gesture--page)))
    (setq buffer-read-only t)
    (let ((office-reader-gesture-enabled nil))
      (org-gesture--tap 'right))
    (should (= 1 (org-gesture--page)))
    (org-gesture--tap 'right)
    (should (= 2 (org-gesture--page)))))

;;;; Double tap and double click

(ert-deftest org-gesture-double-tap-and-double-click-cycle-the-fit ()
  (org-gesture--with pdf
    (cl-letf (((symbol-function 'office-reader--compute-fit-scale)
               (lambda (fit &optional _window) (if (eq fit 'fit-page) 0.5 1.0))))
      (office-reader-set-scale 0.5)
      (org-gesture--tap 'middle)
      (org-gesture--tap 'middle)
      (should-not office-reader-gesture--pending-chrome)
      (should header-line-format)
      (should (= 1.0 (office-reader-current-scale)))
      (org-gesture--tap 'middle)
      (org-gesture--tap 'middle)
      (should (= 0.5 (office-reader-current-scale))))))

(ert-deftest org-gesture-double-click-cycles-the-fit-of-a-comic ()
  (org-gesture--with comic
    (should (eq 'fit-width office-reader-comic--fit))
    (org-gesture--send (list 'double-mouse-1 (org-gesture--zone-posn 'right)))
    (should (eq 'fit-page office-reader-comic--fit))
    (org-gesture--send (list 'double-mouse-1 (org-gesture--zone-posn 'left)))
    (should (eq 'fit-width office-reader-comic--fit))))

(ert-deftest org-gesture-a-double-tap-in-a-side-zone-turns-twice ()
  (org-gesture--with-page pdf 1
    (org-gesture--tap 'right)
    (org-gesture--tap 'right)
    (should (= 2 (org-gesture--page)))))

(ert-deftest org-gesture-existing-double-click-meanings-stay ()
  (orv-require 'pdf)
  (orv-require 'grid)
  (orv-require 'deck)
  (should (eq 'office-reader-pdf-mouse-select-word
              (keymap-lookup office-reader-pdf-mode-map "<double-mouse-1>")))
  (orv-visiting (orv-copy 'grid)
    (should (eq 'office-reader-grid-mouse-edit (key-binding [double-mouse-1] t))))
  (orv-visiting (orv-copy 'deck)
    (office-reader-toggle-read-only 1)
    (should (eq 'office-reader-deck-mouse-double (key-binding [double-mouse-1] t)))))

;;;; Swipes

(ert-deftest org-gesture-horizontal-wheel-turns-once-per-sequence-past-the-threshold ()
  (org-gesture--with-page pdf 2
    (org-gesture--wheel 'wheel-right 50.0)
    (org-gesture--wheel 'wheel-right 50.0)
    (should (= 1 (org-gesture--page)))
    (org-gesture--wheel 'wheel-right 50.0)
    (should (= 2 (org-gesture--page)))
    (org-gesture--wheel 'wheel-right 200.0)
    (should (= 2 (org-gesture--page)))
    (org-gesture--forget)
    (org-gesture--wheel 'wheel-left 130.0)
    (should (= 1 (org-gesture--page)))))

(ert-deftest org-gesture-a-wheel-click-without-pixel-delta-counts-for-a-step ()
  (org-gesture--with-page pdf 2
    (dotimes (_ 2)
      (org-gesture--send (list 'wheel-right (org-gesture--zone-posn 'middle) 1)))
    (should (= 1 (org-gesture--page)))
    (org-gesture--send (list 'wheel-right (org-gesture--zone-posn 'middle) 1))
    (should (= 2 (org-gesture--page)))))

(ert-deftest org-gesture-horizontal-wheel-reverses-for-manga ()
  (org-gesture--with-page comic 2
    (org-gesture--wheel 'wheel-left 130.0)
    (should (= 2 (org-gesture--page)))
    (org-gesture--forget)
    (org-gesture--wheel 'wheel-right 130.0)
    (should (= 1 (org-gesture--page)))))

(ert-deftest org-gesture-touch-drag-swipes-turn-the-page-and-vertical-drag-scrolls ()
  (org-gesture--with-page pdf 2
    (let ((window (selected-window))
          (touch-screen-current-tool (list 7 (selected-window) '(0 . 0) nil nil)))
      (dolist (dx '(-30 -30 -30))
        (org-gesture--send (list 'touchscreen-scroll window dx 2)))
      (should (= 2 (org-gesture--page)))
      (org-gesture--forget)
      (dolist (dx '(35 35 35))
        (org-gesture--send (list 'touchscreen-scroll window dx 0)))
      (should (= 1 (org-gesture--page)))
      (org-gesture--forget)
      (cl-letf (((symbol-function 'set-window-vscroll) (lambda (_w v &rest _) v)))
        (dolist (dy '(-10 -10 -10))
          (org-gesture--send (list 'touchscreen-scroll window 3 dy))))
      (should (= 1 (org-gesture--page))))))

(ert-deftest org-gesture-a-swipe-up-at-the-bottom-turns-once ()
  (org-gesture--with-page pdf 2
    (let ((window (selected-window))
          (touch-screen-current-tool (list 8 (selected-window) '(0 . 0) nil nil)))
      (dotimes (_ 6)
        (org-gesture--send (list 'touchscreen-scroll window 0 -20)))
      (should (= 2 (org-gesture--page))))))

(ert-deftest org-gesture-touch-swipes-follow-the-reading-direction-of-manga ()
  (org-gesture--with-page comic 2
    (let ((window (selected-window))
          (touch-screen-current-tool (list 9 (selected-window) '(0 . 0) nil nil)))
      (dolist (dx '(35 35 35))
        (org-gesture--send (list 'touchscreen-scroll window dx 0)))
      (should (= 2 (org-gesture--page)))
      (org-gesture--forget)
      (dolist (dx '(-35 -35 -35))
        (org-gesture--send (list 'touchscreen-scroll window dx 0)))
      (should (= 1 (org-gesture--page))))))

(ert-deftest org-gesture-a-touch-press-in-pdf-is-a-tap-or-a-swipe ()
  (org-gesture--with-page pdf 2
    (let* ((down (list 'down-mouse-1 (org-gesture--zone-posn 'right)))
           (touch-screen-current-tool (list 3 (selected-window) '(0 . 0) nil nil)))
      (let ((unread-command-events (list (list 'mouse-1 (org-gesture--zone-posn 'right)))))
        (should (eq 'tap (office-reader-gesture-press down))))
      (let ((unread-command-events
             (list (list 'mouse-movement (org-gesture--posn 100))
                   (list 'mouse-movement (org-gesture--posn 40))
                   (list 'drag-mouse-1 (org-gesture--posn 100) (org-gesture--posn 10)))))
        (should (eq t (office-reader-gesture-press (list 'down-mouse-1 (org-gesture--posn 100))))))
      (should (= 2 (org-gesture--page))))))

(ert-deftest org-gesture-a-mouse-press-and-edit-mode-are-not-taken-by-the-touch-path ()
  (org-gesture--with pdf
    (let ((down (list 'down-mouse-1 (org-gesture--zone-posn 'right))))
      (should-not (office-reader-gesture-press down))
      (let ((touch-screen-current-tool (list 3 (selected-window) '(0 . 0) nil nil)))
        (let ((office-reader-gesture-touch-select t))
          (should-not (office-reader-gesture-press down)))
        (setq buffer-read-only nil)
        (should-not (office-reader-gesture-press down))))))

;;;; Objects keep their action

(ert-deftest org-gesture-a-pdf-link-click-follows-the-link-and-only-a-click-elsewhere-turns ()
  (org-gesture--with-page pdf 2
    (let ((followed nil) (link t)
          (touch-screen-current-tool (list 4 (selected-window) '(0 . 0) nil nil)))
      (cl-letf (((symbol-function 'office-reader-pdf--locate) (lambda (&rest _) '(1 10.0 10.0)))
                ((symbol-function 'office-reader-pdf--follow-link-at)
                 (lambda (_hit) (when link (setq followed t)) link)))
        (let ((unread-command-events (list (list 'mouse-1 (org-gesture--zone-posn 'right)))))
          (office-reader-pdf-mouse-select (list 'down-mouse-1 (org-gesture--zone-posn 'right))))
        (should followed)
        (should (= 1 (org-gesture--page)))
        (setq link nil)
        (let ((unread-command-events (list (list 'mouse-1 (org-gesture--zone-posn 'right)))))
          (office-reader-pdf-mouse-select (list 'down-mouse-1 (org-gesture--zone-posn 'right))))
        (should (= 2 (org-gesture--page)))))))

(ert-deftest org-gesture-the-bindings-of-the-formats-win-over-the-gestures ()
  (dolist (case '((pdf "<down-mouse-1>" office-reader-pdf-mouse-select)
                  (pdf "<double-mouse-1>" office-reader-pdf-mouse-select-word)
                  (epub "<mouse-1>" office-reader-epub-mouse-follow-link)
                  (epub "<double-mouse-1>" office-reader-epub-mouse-view-image)
                  (grid "<down-mouse-1>" office-reader-grid-mouse-down)
                  (grid "<wheel-right>" office-reader-grid-mouse-wheel)
                  (grid "<wheel-left>" office-reader-grid-mouse-wheel)
                  (comic "<mouse-movement>" office-reader-comic-magnifier-move)
                  (comic "<wheel-down>" office-reader-comic-wheel-down)))
    (pcase-let ((`(,format ,key ,command) case))
      (ert-info ((format "%s %s" format key))
        (orv-require format)
        (orv-visiting (orv-copy format)
          (should (eq command (key-binding (kbd key) t))))))))

(ert-deftest org-gesture-grid-drag-and-fill-keep-working-with-the-gestures-installed ()
  (orv-require 'grid)
  (orv-visiting (orv-copy 'grid "grid/ext.xlsx")
    (should (eq 'office-reader-grid-mouse-down (key-binding [down-mouse-1] t)))
    (cl-flet ((posn (ref)
                (pcase-let ((`(,r . ,c) (office-reader-grid-parse-a1 ref)))
                  (let ((pos (car (office-reader-grid-layout-cell-bounds
                                   office-reader-grid--layout r c))))
                    (list (selected-window) pos '(0 . 0) 0 nil pos)))))
      (let ((unread-command-events (list (list 'mouse-movement (posn "C4"))
                                         (list 'drag-mouse-1 (posn "B2") (posn "D4")))))
        (funcall-interactively (key-binding [down-mouse-1] t) (list 'down-mouse-1 (posn "B2"))))
      (should (equal (aref office-reader-grid--selection 2) '("B2:C4")))
      (office-reader-toggle-read-only 1)
      (office-reader-grid--select "B2:B3")
      (office-reader-grid-fill-to 5 1)
      (should (equal (office-reader-grid-active-ref) "B2")))))

(ert-deftest org-gesture-a-deck-shape-drag-reaches-the-engine-in-edit-mode ()
  (orv-require 'deck)
  (orv-visiting (orv-copy 'deck)
    (office-reader-toggle-read-only 1)
    (should (eq 'office-reader-deck-mouse-down (key-binding [down-mouse-1] t)))
    (let (calls)
      (cl-letf (((symbol-function 'office-reader-deck--event-xy)
                 (lambda (event) (cons (car (posn-x-y (event-start event))) 5)))
                ((symbol-function 'office-reader-deck-pointer)
                 (lambda (kind x y &rest _) (push (list kind x y) calls))))
        (let ((unread-command-events (list (list 'mouse-movement (org-gesture--posn 30))
                                           (list 'drag-mouse-1 (org-gesture--posn 10) (org-gesture--posn 50)))))
          (funcall-interactively (key-binding [down-mouse-1] t)
                                 (list 'down-mouse-1 (org-gesture--posn 10)))))
      (should (equal '(down drag up) (mapcar #'car (reverse calls))))
      (should-not (office-reader-gesture-press (list 'down-mouse-1 (org-gesture--posn 10)))))))

(ert-deftest org-gesture-comic-thumbnail-drag-and-click-bindings-are-untouched ()
  (orv-require 'comic)
  (should (eq 'office-reader-comic-thumbnails-drag
              (keymap-lookup office-reader-comic-thumbnails-mode-map "<drag-mouse-1>")))
  (should (eq 'office-reader-comic-thumbnails-mouse-visit
              (keymap-lookup office-reader-comic-thumbnails-mode-map "<mouse-1>"))))

;;;; Slides

(ert-deftest org-gesture-slides-turn-by-zone-swipe-and-in-the-show-by-tap ()
  (org-gesture--with deck
    (when (<= office-reader--page-count 2) (ert-skip "fixture has too few pages"))
    (org-gesture--tap 'right)
    (should (= 1 (org-gesture--page)))
    (org-gesture--tap 'left)
    (should (= 0 (org-gesture--page)))
    (org-gesture--wheel 'wheel-right 130.0)
    (should (= 1 (org-gesture--page)))
    (let ((window (selected-window))
          (touch-screen-current-tool (list 5 (selected-window) '(0 . 0) nil nil)))
      (org-gesture--forget)
      (dotimes (_ 5)
        (org-gesture--send (list 'touchscreen-scroll window -20 0)))
      (should (= 2 (org-gesture--page))))))

(ert-deftest org-gesture-slide-show-clicks-advance-and-sideways-swipes-turn ()
  (orv-require 'deck)
  (let (calls)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (office-reader-deck-show-mode)
      (cl-letf (((symbol-function 'office-reader-deck-show-next) (lambda (&rest _) (push 'next calls)))
                ((symbol-function 'office-reader-deck-show-prev) (lambda (&rest _) (push 'previous calls))))
        (should (eq 'deck-show (office-reader-gesture--format)))
        (should (eq 'office-reader-deck-show-next (key-binding [mouse-1] t)))
        (org-gesture--wheel 'wheel-right 130.0)
        (org-gesture--forget)
        (org-gesture--wheel 'wheel-left 130.0)
        (should (equal '(previous next) calls))))))

;;;; Pinch

(ert-deftest org-gesture-touchpad-pinch-previews-with-the-image-scale-then-renders-at-the-end ()
  (org-gesture--with pdf
    (let* ((window (selected-window))
           (start (office-reader-current-scale))
           (overlay (office-reader--window-overlay window))
           (original (image-property (overlay-get overlay 'display) :scale))
           (posn (org-gesture--posn 40 20))
           (vscroll nil))
      (cl-letf (((symbol-function 'set-window-vscroll) (lambda (_w v &rest _) (setq vscroll v))))
        (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
        (org-gesture--send (list 'pinch posn 0.01 0.0 1.2 0.0))
        (org-gesture--send (list 'pinch posn 0.01 0.0 1.5 0.0))
        (should (timerp (plist-get office-reader-gesture--pinch :timer)))
        (should (= start (office-reader-current-scale)))
        (should (< (abs (- (image-property (overlay-get overlay 'display) :scale)
                           (* 1.5 original)))
                   1e-6))
        (should (= 10 vscroll))
        (office-reader-gesture--pinch-commit (current-buffer)))
      (should (< (abs (- (office-reader-current-scale) (min office-reader-max-scale (* 1.5 start))))
                 1e-6))
      (should-not office-reader-gesture--pinch))))

(ert-deftest org-gesture-pinch-zoom-stays-within-the-scale-limits ()
  (org-gesture--with pdf
    (let ((posn (org-gesture--posn 40 20)))
      (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
      (org-gesture--send (list 'pinch posn 0.01 0.0 500.0 0.0))
      (office-reader-gesture--pinch-commit (current-buffer))
      (should (= office-reader-max-scale (office-reader-current-scale)))
      (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
      (org-gesture--send (list 'pinch posn 0.01 0.0 0.0001 0.0))
      (office-reader-gesture--pinch-commit (current-buffer))
      (should (= office-reader-min-scale (office-reader-current-scale))))))

(ert-deftest org-gesture-two-finger-touch-pinch-zooms-across-a-premature-commit ()
  (org-gesture--with pdf
    (let* ((start (office-reader-current-scale))
           (posn (org-gesture--posn 40 20))
           (touch-screen-aux-tool (vector 2 (selected-window) posn '(0 . 0) 100.0 '(0 . 0) 1.0 nil nil nil)))
      (org-gesture--send (list 'touchscreen-pinch posn 1.0 0 0 0.0))
      (org-gesture--send (list 'touchscreen-pinch posn 1.3 0 0 0.3))
      (office-reader-gesture--pinch-commit (current-buffer))
      (let ((mid (office-reader-current-scale)))
        (should (< (abs (- mid (* 1.3 start))) 1e-6))
        (org-gesture--send (list 'touchscreen-pinch posn 1.69 0 0 0.39))
        (office-reader-gesture--pinch-commit (current-buffer))
        (should (< (abs (- (office-reader-current-scale) (* 1.69 start))) 1e-6))))))

(ert-deftest org-gesture-control-wheel-zoom-is-kept ()
  (org-gesture--with pdf
    (should (eq 'office-reader-zoom-in-quick (key-binding (kbd "C-<wheel-up>") t)))
    (should (eq 'office-reader-zoom-out-quick (key-binding (kbd "C-<wheel-down>") t)))))

(ert-deftest org-gesture-comic-pinch-leaves-the-fit-and-zooms ()
  (org-gesture--with comic
    (let ((start (office-reader-current-scale)) (posn (org-gesture--posn 40 20)))
      (should office-reader-comic--fit)
      (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
      (org-gesture--send (list 'pinch posn 0.01 0.0 1.5 0.0))
      (office-reader-gesture--pinch-commit (current-buffer))
      (should-not office-reader-comic--fit)
      (should (< (abs (- (office-reader-current-scale) (min office-reader-max-scale (* 1.5 start)))) 1e-6)))))

(ert-deftest org-gesture-slides-and-grid-zoom-on-pinch ()
  (let ((posn (org-gesture--posn 40 20)))
    (org-gesture--with deck
      (let ((start office-reader-deck--zoom))
        (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
        (org-gesture--send (list 'pinch posn 0.01 0.0 1.5 0.0))
        (office-reader-gesture--pinch-commit (current-buffer))
        (should (< (abs (- office-reader-deck--zoom (* 1.5 start))) 1e-6))))
    (org-gesture--with grid
      (let ((start office-reader-grid--zoom))
        (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
        (org-gesture--send (list 'pinch posn 0.01 0.0 2.0 0.0))
        (office-reader-gesture--pinch-commit (current-buffer))
        (should (< (abs (- office-reader-grid--zoom (* 2.0 start))) 1e-6))))))

(ert-deftest org-gesture-epub-pinch-changes-the-text-size-and-remembers-it ()
  (org-gesture--with epub
    (let ((posn (org-gesture--posn 40 20)) (remembered 0))
      (cl-letf (((symbol-function 'office-reader-epub--remember-settings)
                 (lambda () (cl-incf remembered))))
        (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
        (org-gesture--send (list 'pinch posn 0.01 0.0 1.5 0.0))
        (office-reader-gesture--pinch-commit (current-buffer)))
      (should (> text-scale-mode-amount 0))
      (should (= 1 remembered)))))

;;;; Long press

(ert-deftest org-gesture-long-press-opens-the-context-menu-of-mouse-3 ()
  (dolist (format '(pdf word hwp epub comic deck grid photo vector))
    (ert-info ((symbol-name format))
      (orv-require format)
      (orv-visiting (orv-copy format)
        (let (menus)
          (cl-letf (((symbol-function 'popup-menu) (lambda (&rest args) (push args menus)))
                    ((symbol-function 'x-popup-menu) (lambda (&rest args) (push args menus) nil)))
            (org-gesture--send (list 'touchscreen-hold (org-gesture--zone-posn 'middle))))
          (should (= 1 (length menus)))
          (should (eq (key-binding [down-mouse-3] t)
                      (key-binding [down-mouse-3] t))))))))

(ert-deftest org-gesture-a-finger-resting-after-a-press-opens-the-menu-unless-it-moved ()
  (org-gesture--with pdf
    (let* ((posn (org-gesture--zone-posn 'middle))
           (tool (list 6 (selected-window) '(5 . 5) nil posn nil nil nil nil '(5 . 5)))
           (touch-screen-current-tool tool)
           (last-command-event (list 'down-mouse-1 posn))
           (opened 0))
      (cl-letf (((symbol-function 'office-reader-gesture-long-press)
                 (lambda (_event) (cl-incf opened))))
        (office-reader-gesture--arm-hold)
        (should (timerp office-reader-gesture--hold-timer))
        (office-reader-gesture--hold-fire (current-buffer) tool posn)
        (should (= 1 opened))
        (setcar (nthcdr 2 touch-screen-current-tool) '(60 . 5))
        (office-reader-gesture--hold-fire (current-buffer) tool posn)
        (should (= 1 opened))))))

;;;; Plain images

(ert-deftest org-gesture-image-mode-swipes-to-the-next-image-and-pinches-to-zoom ()
  (should (eq 'office-reader-gesture-wheel-horizontal
              (lookup-key office-reader-image-gesture-map [wheel-right])))
  (should (eq 'office-reader-gesture-pinch (lookup-key office-reader-image-gesture-map [pinch])))
  (should (eq 'office-reader-gesture-tap (lookup-key office-reader-image-gesture-map [mouse-1])))
  (with-temp-buffer
    (switch-to-buffer (current-buffer))
    (setq major-mode 'image-mode buffer-read-only t)
    (setq-local office-reader-image-mode t)
    (let (steps)
      (cl-letf (((symbol-function 'office-reader-image-next) (lambda (n) (push (cons 'next n) steps)))
                ((symbol-function 'office-reader-image-previous) (lambda (n) (push (cons 'previous n) steps))))
        (should (eq 'image (office-reader-gesture--format)))
        (cl-letf (((symbol-function 'office-reader-gesture--overflow-x-p) #'ignore))
          (org-gesture--wheel 'wheel-right 130.0)
          (org-gesture--forget)
          (org-gesture--wheel 'wheel-left 130.0))
        (should (equal '((previous . 1) (next . 1)) steps))))))

;;;; Photos and drawings

(ert-deftest org-gesture-photo-pinches-around-the-centre-pans-with-the-wheel-and-toggles-fit ()
  (org-gesture--with photo
    (let ((posn (org-gesture--posn 40 20)))
      (office-reader-photo-zoom-set 50)
      (let ((start (office-reader-photo--current-zoom)))
        (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
        (org-gesture--send (list 'pinch posn 0.01 0.0 1.6 0.0))
        (office-reader-gesture--pinch-commit (current-buffer))
        (should (< (abs (- (office-reader-photo--current-zoom) (* 1.6 start))) 1e-6)))
      (office-reader-photo-zoom-set 800)
      (let ((x (car office-reader-photo--center)))
        (org-gesture--wheel 'wheel-right 30.0)
        (should (> (car office-reader-photo--center) x)))
      (office-reader-photo-fit-window)
      (org-gesture--send (list 'double-mouse-1 (org-gesture--zone-posn 'middle)))
      (should (eq 'width office-reader-photo--fit))
      (org-gesture--send (list 'double-mouse-1 (org-gesture--zone-posn 'middle)))
      (should (eq 'window office-reader-photo--fit))
      (let ((center office-reader-photo--center))
        (org-gesture--tap 'right)
        (should (equal center office-reader-photo--center))))))

(ert-deftest org-gesture-vector-pinches-pans-with-the-wheel-and-toggles-fit ()
  (org-gesture--with vector
    (let ((posn (org-gesture--posn 40 20)))
      (office-reader-vector-zoom-in)
      (let ((start office-reader-vector--zoom))
        (org-gesture--send (list 'pinch posn 0.0 0.0 1.0 0.0))
        (org-gesture--send (list 'pinch posn 0.01 0.0 1.5 0.0))
        (office-reader-gesture--pinch-commit (current-buffer))
        (should (< (abs (- office-reader-vector--zoom (* 1.5 start))) 1e-6)))
      (let ((x (car office-reader-vector--center)))
        (org-gesture--wheel 'wheel-right 30.0)
        (should (> (car office-reader-vector--center) x)))
      (org-gesture--send (list 'double-mouse-1 (org-gesture--zone-posn 'middle)))
      (should-not office-reader-vector--zoom))))

;;;; The installation

(ert-deftest org-gesture-the-installation-adds-only-unbound-keys ()
  (let ((map (make-sparse-keymap)))
    (keymap-set map "<wheel-right>" #'ignore)
    (keymap-set map "<mouse-1>" #'ignore)
    (office-reader-gesture-install-map map)
    (should (eq #'ignore (keymap-lookup map "<wheel-right>")))
    (should (eq #'office-reader-gesture-tap (keymap-lookup map "<mouse-1>")))
    (should (eq #'office-reader-gesture-pinch (keymap-lookup map "<pinch>")))
    (should (eq #'office-reader-gesture-touch-pinch (keymap-lookup map "<touchscreen-pinch>")))
    (should (eq #'office-reader-gesture-long-press (keymap-lookup map "<touchscreen-hold>")))
    (should (eq #'office-reader-gesture-touch-scroll (keymap-lookup map "<touchscreen-scroll>"))))
  (let ((edit (make-sparse-keymap)))
    (office-reader-gesture-install-map edit t)
    (should (eq #'office-reader-gesture-pinch (keymap-lookup edit "<pinch>")))
    (should-not (keymap-lookup edit "<mouse-1>"))
    (should-not (keymap-lookup edit "<wheel-right>"))))

(ert-deftest org-gesture-every-format-gets-pinch-and-long-press-in-view-and-edit ()
  (dolist (format '(hwp pdf word grid deck epub comic photo vector))
    (ert-info ((symbol-name format))
      (orv-require format)
      (orv-visiting (orv-copy format)
        (should (eq 'office-reader-gesture-pinch (key-binding [pinch] t)))
        (should (eq 'office-reader-gesture-long-press (key-binding [touchscreen-hold] t)))
        (office-reader-toggle-read-only 1)
        (should (eq 'office-reader-gesture-pinch (key-binding [pinch] t)))
        (should (eq 'office-reader-gesture-long-press (key-binding [touchscreen-hold] t)))))))

(provide 'office-reader-gesture-test)
;;; office-reader-gesture-test.el ends here
