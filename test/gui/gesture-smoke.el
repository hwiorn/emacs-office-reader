;;; gesture-smoke.el --- Real-GUI smoke check of the gestures  -*- lexical-binding: t; -*-

;; Run in a graphical Emacs (no batch, no stubs: real windows, real images,
;; real timers):
;;
;;   ORV_ROOT=$PWD ORV_LOG=/tmp/orv-gesture.log \
;;     /Applications/Emacs.app/Contents/MacOS/Emacs -Q -l $PWD/test/gui/gesture-smoke.el
;;
;; Give -l an absolute path.  Events are built as Emacs delivers them (real
;; window positions from `posn-at-x-y') and sent through each buffer's key
;; binding; the debounce, double-tap and long-press timers run for real.  The
;; script logs one OK/FAIL line per step to ORV_LOG and exits with status 0
;; when every step passed.

;;; Code:

(defvar orv-gui-root (or (getenv "ORV_ROOT") default-directory))
(defvar orv-gui-log (or (getenv "ORV_LOG") (expand-file-name "orv-gesture.log" temporary-file-directory)))
(defvar orv-gui-failures 0)

(setq debugger (lambda (&rest args)
                 (write-region (format "UNHANDLED %S\n" (cdr args)) nil orv-gui-log t 'silent)
                 (kill-emacs 2)))
(add-to-list 'load-path (expand-file-name "lisp" orv-gui-root))
(add-to-list 'load-path (expand-file-name "test" orv-gui-root))
(setq debug-on-error nil large-file-warning-threshold nil make-backup-files nil
      confirm-kill-processes nil)

(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-core)
(dolist (feature '(office-reader-hwp office-reader-pdf office-reader-word office-reader-grid
                   office-reader-deck office-reader-epub office-reader-comic office-reader-verify-util))
  (require feature))

(defun orv-gui-log (fmt &rest args)
  (write-region (concat (apply #'format fmt args) "\n") nil orv-gui-log t 'silent))

(defmacro orv-gui-step (name &rest body)
  "Run BODY; log NAME as OK or FAIL with the error."
  (declare (indent 1))
  `(condition-case err
       (progn ,@body (orv-gui-log "OK   %s" ,name))
     (error (setq orv-gui-failures (1+ orv-gui-failures))
            (orv-gui-log "FAIL %s: %S" ,name err))))

(defun orv-gui-check (condition what)
  (unless condition (error "%s" what)))

(defun orv-gui-open (format)
  "Show FORMAT's fixture, filling the frame, and return its buffer."
  (delete-other-windows)
  (let ((file (orv-copy format)))
    (find-file file)
    (redisplay t)
    (current-buffer)))

(defun orv-gui-posn (fx &optional fy)
  "A real position at fraction FX, FY of the selected window's text area."
  (posn-at-x-y (round (* fx (window-body-width nil t)))
               (round (* (or fy 0.5) (window-body-height nil t)))
               (selected-window)))

(defun orv-gui-send (event)
  (let ((command (key-binding (vector (car event)) t)))
    (unless command (error "No binding for %S" (car event)))
    (let ((last-command-event event))
      (funcall-interactively command event))
    (redisplay t)))

(defun orv-gui-wait (seconds)
  (sit-for seconds))

;;; PDF

(orv-gui-step "pdf: tap zones turn pages"
  (orv-gui-open 'pdf)
  (office-reader-goto-page 2)
  (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.9)))
  (orv-gui-check (= 2 (office-reader-current-page)) "right tap")
  (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.1)))
  (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.1)))
  (orv-gui-check (= 0 (office-reader-current-page)) "left taps"))

(orv-gui-step "pdf: a middle tap toggles the chrome after the double-tap time, a double tap fits"
  (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.5)))
  (orv-gui-check header-line-format "header kept while waiting")
  (orv-gui-wait 0.6)
  (orv-gui-check (null header-line-format) "chrome hidden")
  (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.5)))
  (orv-gui-wait 0.6)
  (orv-gui-check header-line-format "chrome shown again")
  (let ((before (office-reader-current-scale)))
    (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.5)))
    (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.5)))
    (orv-gui-check (/= before (office-reader-current-scale)) "double tap changed the fit")
    (orv-gui-check (null office-reader-gesture--pending-chrome) "no chrome toggle after a double tap")))

(orv-gui-step "pdf: touchpad pinch previews then renders once around the centre"
  (office-reader-set-scale 1.0)
  (redisplay t)
  (let* ((start (office-reader-current-scale))
         (window (selected-window))
         (overlay (window-parameter window 'office-reader-overlay))
         (posn (orv-gui-posn 0.5 0.5))
         (shown (image-property (overlay-get overlay 'display) :scale)))
    (orv-gui-send (list 'pinch posn 0.0 0.0 1.0 0.0))
    (orv-gui-send (list 'pinch posn 0.01 0.0 1.4 0.0))
    (orv-gui-send (list 'pinch posn 0.01 0.0 1.8 0.0))
    (orv-gui-check (= start (office-reader-current-scale)) "no render yet")
    (orv-gui-check (< (abs (- (image-property (overlay-get overlay 'display) :scale) (* 1.8 shown))) 1e-6)
                   "preview scale")
    (orv-gui-wait 0.5)
    (orv-gui-check (< (abs (- (office-reader-current-scale) (* 1.8 start))) 1e-6)
                   (format "rendered scale %s" (office-reader-current-scale)))
    (orv-gui-log "     vscroll %s hscroll %s image %S window %S"
                 (window-vscroll nil t) (window-hscroll)
                 (image-size (overlay-get overlay 'display) t) (window-body-size nil t))))

(orv-gui-step "pdf: one-finger touch drag pans a zoomed page and turns once at the edge"
  (office-reader-set-scale 2.0)
  (set-window-vscroll nil 0 t)
  (redisplay t)
  (let ((window (selected-window))
        (touch-screen-current-tool (list 11 (selected-window) '(0 . 0) nil nil))
        (page (office-reader-current-page)))
    (dotimes (_ 3) (orv-gui-send (list 'touchscreen-scroll window 0 -40)))
    (orv-gui-check (> (window-vscroll nil t) 0) "vertical pan moved")
    (orv-gui-check (= page (office-reader-current-page)) "no turn while it can scroll")
    (dotimes (_ 80) (orv-gui-send (list 'touchscreen-scroll window 0 -40)))
    (orv-gui-log "     vscroll at the bottom %s page %s" (window-vscroll nil t) (office-reader-current-page))
    (orv-gui-check (= (1+ page) (office-reader-current-page)) "one turn at the edge")))

(orv-gui-step "pdf: horizontal touchpad scroll turns the page of a fitted page"
  (office-reader-fit-page)
  (office-reader-goto-page 2)
  (setq office-reader-gesture--swipe nil)
  (orv-gui-send (list 'wheel-right (orv-gui-posn 0.5) 1 nil '(70.0 . 0.0)))
  (orv-gui-send (list 'wheel-right (orv-gui-posn 0.5) 1 nil '(70.0 . 0.0)))
  (orv-gui-check (= 2 (office-reader-current-page)) "turned forward"))

(orv-gui-step "pdf: long press opens the context menu"
  (let (menus)
    (cl-letf (((symbol-function 'popup-menu) (lambda (&rest args) (push args menus))))
      (orv-gui-send (list 'touchscreen-hold (orv-gui-posn 0.5))))
    (orv-gui-check (= 1 (length menus)) "menu")))

;;; Comic, EPUB, slides, spreadsheet

(orv-gui-step "comic: manga reverses the zones"
  (orv-gui-open 'comic)
  (office-reader-goto-page 2)
  (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.9)))
  (orv-gui-check (= 0 (office-reader-current-page)) "right tap goes back in a manga")
  (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.1)))
  (orv-gui-check (= 1 (office-reader-current-page)) "left tap goes on"))

(orv-gui-step "comic: pinch leaves the fit"
  (let ((posn (orv-gui-posn 0.5)))
    (orv-gui-send (list 'pinch posn 0.0 0.0 1.0 0.0))
    (orv-gui-send (list 'pinch posn 0.01 0.0 1.5 0.0))
    (orv-gui-wait 0.5)
    (orv-gui-check (null office-reader-comic--fit) "fit dropped")))

(orv-gui-step "epub: taps turn, pinch resizes the text"
  (orv-gui-open 'epub)
  (let ((start (window-start)) (posn (orv-gui-posn 0.5)))
    (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.9)))
    (redisplay t)
    (orv-gui-check (or (/= start (window-start)) (/= 0 (office-reader-epub--chapter-at))) "page turned")
    (orv-gui-send (list 'pinch posn 0.0 0.0 1.0 0.0))
    (orv-gui-send (list 'pinch posn 0.01 0.0 1.5 0.0))
    (orv-gui-wait 0.5)
    (orv-gui-check (and (bound-and-true-p text-scale-mode) (> text-scale-mode-amount 0)) "text larger")))

(orv-gui-step "deck: zones, swipe and pinch"
  (orv-gui-open 'deck)
  (orv-gui-send (list 'mouse-1 (orv-gui-posn 0.9)))
  (orv-gui-check (= 1 (office-reader-current-page)) "next slide")
  (setq office-reader-gesture--swipe nil)
  (orv-gui-send (list 'wheel-right (orv-gui-posn 0.5) 1 nil '(130.0 . 0.0)))
  (orv-gui-check (= 2 (office-reader-current-page)) "swipe forward")
  (let ((posn (orv-gui-posn 0.5)) (start office-reader-deck--zoom))
    (orv-gui-send (list 'pinch posn 0.0 0.0 1.0 0.0))
    (orv-gui-send (list 'pinch posn 0.01 0.0 1.5 0.0))
    (orv-gui-wait 0.5)
    (orv-gui-check (< (abs (- office-reader-deck--zoom (* 1.5 start))) 1e-6) "slide zoom")))

(orv-gui-step "grid: pinch scales, horizontal wheel keeps panning, double click keeps its binding"
  (orv-gui-open 'grid)
  (let ((posn (orv-gui-posn 0.5)) (start office-reader-grid--zoom))
    (orv-gui-check (eq 'office-reader-grid-mouse-wheel (key-binding [wheel-right] t)) "grid wheel")
    (orv-gui-check (eq 'office-reader-grid-mouse-edit (key-binding [double-mouse-1] t)) "double click")
    (orv-gui-send (list 'pinch posn 0.0 0.0 1.0 0.0))
    (orv-gui-send (list 'pinch posn 0.01 0.0 2.0 0.0))
    (orv-gui-wait 0.5)
    (orv-gui-check (< (abs (- office-reader-grid--zoom (* 2.0 start))) 1e-6) "grid zoom")))

(orv-gui-log "%s" (if (zerop orv-gui-failures) "ALL OK" (format "%d FAILED" orv-gui-failures)))
(kill-emacs (if (zerop orv-gui-failures) 0 1))

;;; gesture-smoke.el ends here
