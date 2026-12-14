;;; office-reader-gesture.el --- Touch, click and gesture input for every viewer  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Taps, clicks, swipes, pinches and long presses for the viewers of
;; office-reader (see docs/specs/2026-12-13-gesture-design.md).
;;
;; The viewer keymaps get the gesture bindings when a buffer installs them
;; (`office-reader--install-keymap'), and only for keys a format has not bound
;; itself, so a format's own click, drag and wheel commands always win.  A
;; format whose own command consumes the press calls back into this file
;; (`office-reader-gesture-tap', `office-reader-gesture-press').
;;
;; What a gesture does to a page is decided by generic functions on the
;; format symbol: `office-reader-gesture-step' turns a page, the `-zoom'
;; functions zoom, `-scroll' pans.  The defaults serve the paged image
;; viewers; `office-reader-gesture-formats' specialises them.
;;
;; The core is not required here: `office-reader-core' loads this file, so
;; every function below runs only in buffers of a viewer.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(require 'touch-screen nil t)
(defvar touch-screen-current-tool nil)
(defvar touch-screen-aux-tool nil)
(defvar touch-screen-delay 0.7)
(defvar text-scale-mode)
(defvar text-scale-mode-amount)
(defvar text-scale-mode-step)
(defvar office-reader-format)
(defvar office-reader--doc)
(defvar office-reader--view-mode)
(defvar office-reader--selection-rects)
(defvar office-reader-min-scale)
(defvar office-reader-max-scale)
(defvar office-reader-display-function)

(declare-function office-reader-current-scale "office-reader-core")
(declare-function office-reader-set-scale "office-reader-core")
(declare-function office-reader-page-next "office-reader-core")
(declare-function office-reader-page-previous "office-reader-core")
(declare-function office-reader--window-overlay "office-reader-core")
(declare-function office-reader--center-overlay "office-reader-core")
(declare-function office-reader--compute-fit-scale "office-reader-core")
(declare-function office-reader-context-menu "office-reader-commands")
(declare-function touch-screen-handle-scroll "touch-screen")
(declare-function touch-screen-scroll "touch-screen")

(defgroup office-reader-gesture nil
  "Touch, click and gesture input of the office-reader viewers."
  :group 'office-reader
  :prefix "office-reader-gesture-")

;;;; Customization

(defcustom office-reader-gesture-enabled t
  "Non-nil makes taps, swipes, pinches and long presses act in the viewers."
  :type 'boolean)

(defcustom office-reader-gesture-zone-width 0.33
  "Fraction of the window width of each of the left and right tap zones."
  :type 'number)

(defcustom office-reader-gesture-zones
  '((left . previous) (middle . chrome) (right . next))
  "What a tap in each zone of a page does.
Each value is `previous' or `next' (the page; swapped for right-to-left
books), `chrome' (show or hide the tool strip and mode line), nil (nothing)
or a command called with the event."
  :type '(alist :key-type (choice (const left) (const middle) (const right))
                :value-type (choice (const previous) (const next) (const chrome)
                                    (const nil) function)))

(defcustom office-reader-gesture-format-settings nil
  "Per-format overrides of the gesture settings.
An alist from a format symbol (`pdf', `comic', `epub', `deck-show', ...) to a
plist of `:zones', `:zone-width', `:tap', `:swipe', `:pinch' and
`:double-tap', each shaped like the global setting it replaces."
  :type '(alist :key-type symbol :value-type plist))

(defcustom office-reader-gesture-swipe-threshold 80
  "Pixels a swipe must travel before it turns the page."
  :type 'integer)

(defcustom office-reader-gesture-wheel-threshold 120
  "Pixels of horizontal wheel or touchpad scrolling that turn the page once.
A wheel click without a pixel delta counts as
`office-reader-gesture-wheel-step'."
  :type 'integer)

(defcustom office-reader-gesture-wheel-step 40
  "Pixels one horizontal wheel click counts for."
  :type 'integer)

(defcustom office-reader-gesture-tap-max-move 12
  "Pixels a finger may move and still count as a tap."
  :type 'integer)

(defcustom office-reader-gesture-double-tap-delay 0.3
  "Seconds a tap that toggles the chrome waits for a second tap.
A second tap or a double click toggles the fit instead."
  :type 'number)

(defcustom office-reader-gesture-fit-cycle '(fit-page fit-width)
  "Zooms a double tap cycles through.
Each is `fit-page', `fit-width', `fit-height' or `actual'."
  :type '(repeat (choice (const fit-page) (const fit-width) (const fit-height) (const actual))))

(defcustom office-reader-gesture-pinch-debounce 0.18
  "Seconds without a pinch event after which the page is rendered at the new zoom."
  :type 'number)

(defcustom office-reader-gesture-touch-select nil
  "Non-nil lets a touch drag select text where a mouse drag does.
Nil makes a one-finger drag on a PDF pan and swipe, like on the other viewers."
  :type 'boolean)

(defconst office-reader-gesture--format-defaults
  '((grid :tap nil :swipe nil :double-tap nil)
    (photo :tap nil :swipe nil)
    (vector :tap nil :swipe nil)
    (deck :double-tap nil))
  "Built-in per-format settings; `office-reader-gesture-format-settings' wins.")

;;;; Settings

(defun office-reader-gesture--format ()
  "Format symbol the gestures of this buffer belong to, or nil."
  (cond ((derived-mode-p 'office-reader-deck-show-mode) 'deck-show)
        (office-reader-format)
        ((derived-mode-p 'image-mode) 'image)
        ((derived-mode-p 'image-dired-thumbnail-mode) 'image-dired-thumbs)))

(defun office-reader-gesture--setting (key)
  "Setting KEY of this buffer's format: user override, built-in, then global."
  (let* ((format (office-reader-gesture--format))
         (user (alist-get format office-reader-gesture-format-settings))
         (builtin (alist-get format office-reader-gesture--format-defaults)))
    (cond ((plist-member user key) (plist-get user key))
          ((plist-member builtin key) (plist-get builtin key))
          (t (pcase key
               (:zones office-reader-gesture-zones)
               (:zone-width office-reader-gesture-zone-width)
               (_ t))))))

(defun office-reader-gesture--active-p (&optional feature)
  "Non-nil when gestures act in this buffer: enabled, read-only, FEATURE allowed."
  (and office-reader-gesture-enabled
       (office-reader-gesture--format)
       buffer-read-only
       (or (null feature) (office-reader-gesture--setting feature))))

(defun office-reader-gesture--touch-p ()
  "Non-nil while the event being handled comes from a finger on the screen."
  touch-screen-current-tool)

;;;; Generic operations

(cl-defgeneric office-reader-gesture-step (format n)
  "Turn N pages (negative: back) in the reading order of FORMAT."
  (ignore format)
  (if (> n 0) (office-reader-page-next n) (office-reader-page-previous (- n))))

(cl-defgeneric office-reader-gesture-rtl-p (_format)
  "Non-nil when the document of FORMAT reads right to left."
  nil)

(cl-defgeneric office-reader-gesture-selection-p (_format)
  "Non-nil when text is selected: a tap then ends the selection, not a page."
  (or (use-region-p) office-reader--selection-rects))

(cl-defgeneric office-reader-gesture-text-view-p (_format)
  "Non-nil when the buffer shows text instead of a page image."
  (eq office-reader--view-mode 'text))

(cl-defgeneric office-reader-gesture-zoom-base (format)
  "The zoom value a pinch starts from, in the unit of FORMAT."
  (ignore format)
  (if (office-reader-gesture-text-view-p format)
      (if text-scale-mode text-scale-mode-amount 0)
    (office-reader-current-scale)))

(defun office-reader-gesture--clamp-scale (base ratio)
  "BASE zoomed by RATIO, within the core's scale limits."
  (max office-reader-min-scale (min office-reader-max-scale (* base ratio))))

(defun office-reader-gesture--text-steps (ratio)
  "Whole text-scale steps a pinch by RATIO amounts to."
  (round (/ (log ratio) (log (if (boundp 'text-scale-mode-step) text-scale-mode-step 1.2)))))

(cl-defgeneric office-reader-gesture-zoom-preview (format window ratio state)
  "Show the page of WINDOW zoomed by RATIO without rendering it again.
STATE is the plist of the running pinch (`:base', `:image', anchor)."
  (ignore format)
  (if (office-reader-gesture-text-view-p format)
      (with-selected-window window
        (text-scale-set (+ (plist-get state :base) (office-reader-gesture--text-steps ratio))))
    (office-reader-gesture--preview-image window ratio state)))

(cl-defgeneric office-reader-gesture-zoom (format window ratio state)
  "Zoom the page of WINDOW by RATIO for good; STATE is the running pinch."
  (ignore format)
  (with-selected-window window
    (if (office-reader-gesture-text-view-p format)
        (text-scale-set (+ (plist-get state :base) (office-reader-gesture--text-steps ratio)))
      (let ((target (office-reader-gesture--clamp-scale (plist-get state :base) ratio)))
        (office-reader-set-scale target)
        (office-reader-gesture--anchor window (/ target (plist-get state :base)) state)))))

(cl-defgeneric office-reader-gesture-toggle-fit (format)
  "Step the zoom of the page through `office-reader-gesture-fit-cycle'."
  (ignore format)
  (let* ((scales (mapcar (lambda (fit)
                           (if (eq fit 'actual) 1.0 (office-reader--compute-fit-scale fit)))
                         office-reader-gesture-fit-cycle))
         (current (office-reader-current-scale))
         (at (cl-position-if (lambda (s) (< (abs (- s current)) (* 0.01 s))) scales)))
    (office-reader-set-scale (nth (if at (mod (1+ at) (length scales)) 0) scales))))

(cl-defgeneric office-reader-gesture-scroll (format window dx dy)
  "Move the content of WINDOW by the finger motion DX DY in pixels.
Return a cons (MOVED-X . MOVED-Y) telling which axes could move."
  (ignore format)
  (with-selected-window window
    (cons (office-reader-gesture--hscroll (- dx))
          (office-reader-gesture--vscroll (- dy)))))

;;;; Scrolling and zooming a page image

(defun office-reader-gesture--page-image (window)
  "The image shown in WINDOW, or nil."
  (let ((display (and (office-reader-gesture--overlay window)
                      (overlay-get (office-reader-gesture--overlay window) 'display))))
    (and (eq (car-safe display) 'image) display)))

(defun office-reader-gesture--overlay (window)
  "The display overlay of WINDOW, or nil when it has none yet."
  (let ((ov (window-parameter window 'office-reader-overlay)))
    (and (overlayp ov) (eq (overlay-buffer ov) (window-buffer window)) ov)))

(defun office-reader-gesture--limit (window axis)
  "Pixels the page image of WINDOW can scroll along AXIS, `x' or `y'.
Zero when WINDOW shows no page image."
  (if-let* ((image (office-reader-gesture--page-image window)))
      (let ((size (image-size image t (window-frame window))))
        (max 0 (if (eq axis 'x)
                   (- (car size) (window-body-width window t))
                 (- (cdr size) (window-body-height window t)))))
    0))

(defun office-reader-gesture--overflow-x-p (window)
  "Non-nil when the page image is wider than WINDOW or scrolled sideways."
  (or (> (window-hscroll window) 0)
      (> (office-reader-gesture--limit window 'x) 0)))

(defun office-reader-gesture--vscroll (pixels)
  "Scroll the selected window down by PIXELS within its image; non-nil when it moved."
  (let* ((window (selected-window))
         (before (window-vscroll window t))
         (target (max 0 (min (office-reader-gesture--limit window 'y) (+ before pixels)))))
    (and (/= before target)
         (/= before (set-window-vscroll window target t)))))

(defvar-local office-reader-gesture--hscroll-rest 0.0
  "Pixels of sideways motion not yet worth a whole column.")

(defun office-reader-gesture--hscroll (pixels)
  "Scroll the selected window right by PIXELS in whole columns.
Return non-nil when it moved."
  (let* ((window (selected-window))
         (width (frame-char-width))
         (total (+ pixels office-reader-gesture--hscroll-rest))
         (columns (truncate (/ total width)))
         (before (window-hscroll window))
         (target (max 0 (min (ceiling (/ (office-reader-gesture--limit window 'x) (float width)))
                             (+ before columns)))))
    (setq office-reader-gesture--hscroll-rest (- total (* columns width)))
    (and (/= before target)
         (/= before (set-window-hscroll window target)))))

(defun office-reader-gesture--anchor (window ratio state)
  "Scroll WINDOW so the point under the pinch centre stays after zooming by RATIO."
  (when (and (plist-get state :cx) (plist-get state :vs0))
    (with-selected-window window
      (set-window-vscroll nil (max 0 (round (- (* ratio (+ (plist-get state :cy) (plist-get state :vs0)))
                                               (plist-get state :cy))))
                          t)
      (when (office-reader-gesture--overflow-x-p window)
        (set-window-hscroll nil (max 0 (round (/ (- (* ratio (+ (plist-get state :cx) (plist-get state :hs0)))
                                                    (plist-get state :cx))
                                                 (frame-char-width)))))))))

(defun office-reader-gesture--preview-image (window ratio state)
  "Show the image of WINDOW scaled by RATIO through the image's :scale."
  (when-let* ((original (plist-get state :image))
              (overlay (office-reader-gesture--overlay window)))
    (let* ((effective (/ (office-reader-gesture--clamp-scale (plist-get state :base) ratio)
                         (plist-get state :base)))
           (copy (cons 'image (copy-sequence (cdr original)))))
      (setf (image-property copy :scale) (* effective (or (image-property original :scale) 1.0)))
      (overlay-put overlay 'display copy)
      (with-current-buffer (window-buffer window)
        (office-reader--center-overlay overlay copy window))
      (office-reader-gesture--anchor window effective state))))

;;;; Chrome

(defvar-local office-reader-gesture--chrome nil
  "The header line, mode line and tab line saved while the chrome is hidden.")

(defun office-reader-gesture-toggle-chrome ()
  "Hide or show the tool strip, mode line and tab line of the viewer."
  (interactive)
  (if office-reader-gesture--chrome
      (progn (setq header-line-format (nth 0 office-reader-gesture--chrome)
                   mode-line-format (nth 1 office-reader-gesture--chrome)
                   tab-line-format (nth 2 office-reader-gesture--chrome)
                   office-reader-gesture--chrome nil))
    (setq office-reader-gesture--chrome (list header-line-format mode-line-format tab-line-format)
          header-line-format nil
          mode-line-format nil
          tab-line-format nil))
  (force-mode-line-update t))

;;;; Taps and clicks

(defvar-local office-reader-gesture--pending-chrome nil
  "Timer of a chrome toggle that waits for a possible second tap.")

(defvar-local office-reader-gesture--last-tap nil
  "Time and position (TIME X . Y) of the last tap that started a chrome toggle.")

(defun office-reader-gesture--zone (event)
  "Zone of mouse EVENT on its window: `left', `middle' or `right'.
Nil off the page area."
  (let* ((posn (event-start event))
         (window (posn-window posn))
         (xy (posn-x-y posn)))
    (when (and (windowp window) xy (null (posn-area posn)))
      (let ((fraction (/ (float (car xy)) (max 1 (window-body-width window t))))
            (width (office-reader-gesture--setting :zone-width)))
        (cond ((< fraction width) 'left)
              ((> fraction (- 1.0 width)) 'right)
              (t 'middle))))))

(defun office-reader-gesture--rtl-p ()
  "Non-nil when this buffer's document reads right to left."
  (office-reader-gesture-rtl-p (office-reader-gesture--format)))

(defun office-reader-gesture--zone-action (zone)
  "The action of ZONE, with `previous' and `next' swapped in a right-to-left book."
  (let ((action (alist-get zone (office-reader-gesture--setting :zones))))
    (if (and (memq zone '(left right)) (memq action '(previous next))
             (office-reader-gesture--rtl-p))
        (if (eq action 'next) 'previous 'next)
      action)))

(defun office-reader-gesture--turn (n)
  "Turn N pages in the reading order."
  (office-reader-gesture-step (office-reader-gesture--format) n))

(defun office-reader-gesture--cancel-chrome ()
  "Cancel a chrome toggle waiting for a second tap; non-nil when there was one."
  (when (timerp office-reader-gesture--pending-chrome)
    (cancel-timer office-reader-gesture--pending-chrome)
    (setq office-reader-gesture--pending-chrome nil)
    t))

(defun office-reader-gesture--chrome-later (buffer)
  "Toggle the chrome of BUFFER once the time for a second tap has passed."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq office-reader-gesture--pending-chrome nil)
      (office-reader-gesture-toggle-chrome))))

(defun office-reader-gesture--second-tap-p (event)
  "Non-nil when EVENT is the second tap of a double tap on a waiting chrome toggle."
  (let ((xy (posn-x-y (event-start event))))
    (and office-reader-gesture--last-tap xy
         (< (- (float-time) (car office-reader-gesture--last-tap))
            office-reader-gesture-double-tap-delay)
         (<= (abs (- (car xy) (cadr office-reader-gesture--last-tap)))
             office-reader-gesture-tap-max-move)
         (<= (abs (- (cdr xy) (cddr office-reader-gesture--last-tap)))
             office-reader-gesture-tap-max-move))))

(defun office-reader-gesture-tap (event)
  "Act on the tap or click at EVENT on a page: turn it, or toggle the chrome.
A format's own click action (a link, a form field) runs before this."
  (interactive "e")
  (when (and (office-reader-gesture--active-p :tap)
             (not (office-reader-gesture-selection-p (office-reader-gesture--format))))
    (if (and (bound-and-true-p office-reader-koreader-gestures)
             (fboundp 'office-reader-koreader-dispatch-tap)
             (posn-x-y (event-start event))
             (null (posn-area (event-start event))))
        (let* ((posn (event-start event))
               (win (posn-window posn))
               (xy (posn-x-y posn)))
          (office-reader-koreader-dispatch-tap
           (car xy) (cdr xy)
           (window-body-width win t) (window-body-height win t) event))
      (if (and (office-reader-gesture--cancel-chrome)
               (or (office-reader-gesture--second-tap-p event)
                   (progn (office-reader-gesture-toggle-chrome) nil)))
          (office-reader-gesture-double-tap event)
        (when-let* ((zone (office-reader-gesture--zone event))
                    (action (office-reader-gesture--zone-action zone)))
          (pcase action
            ('previous (office-reader-gesture--turn -1))
            ('next (office-reader-gesture--turn 1))
            ('chrome
             (let ((xy (posn-x-y (event-start event))))
               (setq office-reader-gesture--last-tap (cons (float-time) xy)))
             (setq office-reader-gesture--pending-chrome
                   (run-at-time office-reader-gesture-double-tap-delay nil
                                #'office-reader-gesture--chrome-later (current-buffer))))
            ((pred functionp) (funcall-interactively action event))))))))

(defun office-reader-gesture-double-tap (event)
  "Toggle the fit of the page for the double tap or double click at EVENT."
  (interactive "e")
  (when (and (office-reader-gesture--active-p :double-tap)
             (office-reader-gesture--zone event))
    (office-reader-gesture--cancel-chrome)
    (office-reader-gesture-toggle-fit (office-reader-gesture--format))))

;;;; Swipes

(cl-defstruct (office-reader-gesture--swipe (:constructor office-reader-gesture--swipe-new)
                                            (:copier nil))
  "Motion of one finger or one wheel sequence."
  (key nil) (time 0.0) (sx 0.0) (sy 0.0) (bx 0.0) (by 0.0) (turned nil))

(defvar-local office-reader-gesture--swipe nil
  "The `office-reader-gesture--swipe' of the sequence in progress.")

(defconst office-reader-gesture--sequence-gap 0.5
  "Seconds without events that end a swipe or wheel sequence.")

(defun office-reader-gesture--swipe-for (key)
  "The swipe state for the sequence KEY.
A new one starts when KEY changed or the events paused."
  (let ((now (float-time)))
    (unless (and office-reader-gesture--swipe
                 (equal key (office-reader-gesture--swipe-key office-reader-gesture--swipe))
                 (< (- now (office-reader-gesture--swipe-time office-reader-gesture--swipe))
                    office-reader-gesture--sequence-gap))
      (setq office-reader-gesture--swipe (office-reader-gesture--swipe-new :key key)))
    (setf (office-reader-gesture--swipe-time office-reader-gesture--swipe) now)
    office-reader-gesture--swipe))

(defun office-reader-gesture--forward-sign ()
  "-1 when moving content to the left reads forward, else 1.
Content moves left in a left-to-right book."
  (if (office-reader-gesture--rtl-p) 1 -1))

(defun office-reader-gesture--maybe-turn (swipe window)
  "Turn the page once when SWIPE, a motion in WINDOW, travelled far enough."
  (unless (office-reader-gesture--swipe-turned swipe)
    (let ((sx (office-reader-gesture--swipe-sx swipe))
          (by (office-reader-gesture--swipe-by swipe))
          (threshold office-reader-gesture-swipe-threshold))
      (cond ((and (>= (abs sx) threshold)
                  (> (abs sx) (* 1.5 (abs (office-reader-gesture--swipe-sy swipe))))
                  (not (office-reader-gesture--overflow-x-p window)))
             (setf (office-reader-gesture--swipe-turned swipe) t)
             (office-reader-gesture--turn (if (= (cl-signum sx) (office-reader-gesture--forward-sign)) 1 -1)))
            ((>= (abs by) threshold)
             (setf (office-reader-gesture--swipe-turned swipe) t)
             (office-reader-gesture--turn (if (< by 0) 1 -1)))))))

(defun office-reader-gesture--motion (swipe window dx dy)
  "Apply the finger motion DX DY of SWIPE to WINDOW.
Pan the page, and note in SWIPE what the page refused to move."
  (if (office-reader-gesture-text-view-p (office-reader-gesture--format))
      (progn (cl-incf (office-reader-gesture--swipe-sx swipe) dx)
             (cl-incf (office-reader-gesture--swipe-sy swipe) dy)
             (when touch-screen-current-tool
               (with-selected-window window (touch-screen-handle-scroll 0 dy))))
    (let ((moved (office-reader-gesture-scroll (office-reader-gesture--format) window dx dy)))
      (unless (car moved) (cl-incf (office-reader-gesture--swipe-sx swipe) dx))
      (cl-incf (office-reader-gesture--swipe-sy swipe) dy)
      (unless (cdr moved) (cl-incf (office-reader-gesture--swipe-by swipe) dy)))))

(defun office-reader-gesture-touch-scroll (event)
  "Pan or swipe with a one-finger drag, the `touchscreen-scroll' EVENT."
  (interactive "e")
  (pcase-let* ((`(,_ ,window ,dx ,dy) event)
               (buffer (and (windowp window) (window-buffer window))))
    (when buffer
      (with-current-buffer buffer
        (if (not (office-reader-gesture--active-p :swipe))
            (touch-screen-scroll event)
          (let ((swipe (office-reader-gesture--swipe-for
                        (and touch-screen-current-tool (car touch-screen-current-tool)))))
            (office-reader-gesture--motion swipe window dx dy)
            (office-reader-gesture--maybe-turn swipe window)))))))

(defun office-reader-gesture-wheel-horizontal (event)
  "Turn the page with enough sideways wheel or touchpad scrolling at EVENT."
  (interactive "e")
  (let ((window (posn-window (event-start event))))
    (with-current-buffer (window-buffer window)
      (when (and (office-reader-gesture--active-p) (not (office-reader-gesture--setting :swipe)))
        (let ((delta (nth 4 event)))
          (office-reader-gesture-scroll
           (office-reader-gesture--format) window
           (* (if (eq (event-basic-type event) 'wheel-right) -1 1)
              (if (consp delta) (abs (car delta)) office-reader-gesture-wheel-step))
           0)))
      (when (office-reader-gesture--active-p :swipe)
        (let* ((right (eq (event-basic-type event) 'wheel-right))
               (delta (nth 4 event))
               (amount (if (and (consp delta) (numberp (car delta)) (/= (car delta) 0))
                           (abs (car delta))
                         office-reader-gesture-wheel-step))
               (swipe (office-reader-gesture--swipe-for 'wheel)))
          (cl-incf (office-reader-gesture--swipe-sx swipe) (if right amount (- amount)))
          (if (office-reader-gesture--overflow-x-p window)
              (office-reader-gesture-scroll (office-reader-gesture--format) window
                                            (if right (- amount) amount) 0)
            (unless (office-reader-gesture--swipe-turned swipe)
              (when (>= (abs (office-reader-gesture--swipe-sx swipe))
                        office-reader-gesture-wheel-threshold)
                (setf (office-reader-gesture--swipe-turned swipe) t)
                (office-reader-gesture--turn
                 (if (eq right (< (office-reader-gesture--forward-sign) 0)) 1 -1))))))))))

(defvar-local office-reader-gesture--held nil
  "Non-nil once a long press opened the context menu for the touch in progress.")

(defvar-local office-reader-gesture--hold-timer nil
  "Timer that opens the context menu when a finger rests on the page.")

;;;; Touch drags in formats whose own command takes the press

(defun office-reader-gesture-press (event)
  "Follow the touch press EVENT of a format that binds `down-mouse-1' in view mode.
Return nil when EVENT is not a touch the gestures take (mouse, edit mode, text
selection by touch).  Otherwise the press has been followed to its end: return
`tap' for a tap, which the caller treats as a click, and t for a pan, a
swipe or a long press, which are done."
  (when (and (office-reader-gesture--touch-p) (office-reader-gesture--active-p :swipe)
             (not office-reader-gesture-touch-select)
             (not (office-reader-gesture-text-view-p (office-reader-gesture--format))))
    (let* ((window (posn-window (event-start event)))
           (swipe (office-reader-gesture--swipe-new))
           (last (posn-x-y (event-start event)))
           (start last)
           (moved nil)
           ev)
      (let* ((w (max 1.0 (window-body-width window t)))
             (h (max 1.0 (window-body-height window t)))
             (efrac (or (bound-and-true-p office-reader-edge-margin-fraction) 0.12))
             (edge-start-p
              (and (bound-and-true-p office-reader-koreader-gestures)
                   start
                   (or (<= (car start) (* w efrac))
                       (>= (car start) (- w (* w efrac)))
                       (<= (cdr start) (* h efrac))
                       (>= (cdr start) (- h (* h efrac)))))))
        (setq office-reader-gesture--held nil)
        (track-mouse
          (while (progn (setq ev (read-event)) (mouse-movement-p ev))
            (when-let* ((xy (posn-x-y (event-start ev))))
              (unless (or moved (< (max (abs (- (car xy) (car start))) (abs (- (cdr xy) (cdr start))))
                                   office-reader-gesture-tap-max-move))
                (setq moved t))
              (when (and moved (not edge-start-p))
                (office-reader-gesture--motion swipe window (- (car xy) (car last)) (- (cdr xy) (cdr last))))
              (setq last xy))))
        (when-let* ((xy (and (mouse-event-p ev) (posn-x-y (event-end ev)))))
          (unless (or moved (< (max (abs (- (car xy) (car start))) (abs (- (cdr xy) (cdr start))))
                               office-reader-gesture-tap-max-move))
            (setq moved t))
          (when (and moved (not edge-start-p))
            (office-reader-gesture--motion swipe window (- (car xy) (car last)) (- (cdr xy) (cdr last))))
          (setq last xy))
        (cond (office-reader-gesture--held t)
              ((not moved) 'tap)
              ((and (bound-and-true-p office-reader-koreader-gestures)
                    (fboundp 'office-reader-koreader-dispatch-edge-swipe)
                    start last
                    (office-reader-koreader-dispatch-edge-swipe
                     (car start) (cdr start) (car last) (cdr last) w h))
               t)
              (t (office-reader-gesture--maybe-turn swipe window) t))))))

;;;; Long press

(defun office-reader-gesture-long-press (event)
  "Open the context menu at the long press EVENT, `(touchscreen-hold POSN)'."
  (interactive "e")
  (let* ((posn (cadr event))
         (window (posn-window posn)))
    (when (and (windowp window) (window-live-p window))
      (with-current-buffer (window-buffer window)
        (when (and office-reader-gesture-enabled (office-reader-gesture--format))
          (setq office-reader-gesture--held t)
          (when-let* ((command (key-binding [down-mouse-3] t)))
            (funcall-interactively command (list 'down-mouse-3 posn))))))))

(defun office-reader-gesture--hold-fire (buffer tool posn)
  "Open the context menu of BUFFER when the touch TOOL still rests at POSN."
  (when (and (buffer-live-p buffer) touch-screen-current-tool
             (eq (car touch-screen-current-tool) (car tool))
             (let ((now (nth 2 touch-screen-current-tool)) (then (nth 9 touch-screen-current-tool)))
               (or (null now) (null then)
                   (< (max (abs (- (car now) (car then))) (abs (- (cdr now) (cdr then))))
                      office-reader-gesture-tap-max-move))))
    (with-current-buffer buffer
      (setq office-reader-gesture--hold-timer nil)
      (office-reader-gesture-long-press (list 'touchscreen-hold posn)))))

(defun office-reader-gesture--arm-hold ()
  "Before a touch press that a format's own command follows: arm the long press."
  (when (and office-reader-gesture-enabled touch-screen-current-tool
             (eq (car-safe last-command-event) 'down-mouse-1))
    (when (timerp office-reader-gesture--hold-timer)
      (cancel-timer office-reader-gesture--hold-timer))
    (setq office-reader-gesture--held nil
          office-reader-gesture--hold-timer
          (run-at-time touch-screen-delay nil #'office-reader-gesture--hold-fire
                       (current-buffer) (copy-sequence touch-screen-current-tool)
                       (event-start last-command-event)))))

;;;; Pinch

(defvar-local office-reader-gesture--pinch nil
  "Plist of the pinch in progress.
Keys: `:key' `:origin' `:base' `:cx' `:cy' `:vs0' `:hs0' `:image' `:ratio'
`:timer' and `:window'.")

(defun office-reader-gesture--pinch-begin (window key scale posn)
  "Start a pinch in WINDOW identified by KEY whose first event has SCALE at POSN."
  (let* ((format (office-reader-gesture--format))
         (xy (or (posn-x-y posn) (cons 0 0))))
    (setq office-reader-gesture--pinch
          (list :key key :origin scale :window window :ratio 1.0 :timer nil
                :base (office-reader-gesture-zoom-base format)
                :image (office-reader-gesture--page-image window)
                :cx (car xy) :cy (cdr xy)
                :vs0 (window-vscroll window t)
                :hs0 (* (window-hscroll window) (frame-char-width))))))

(defun office-reader-gesture--pinch-commit (buffer)
  "Render the pinch of BUFFER at the zoom it reached."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* ((state office-reader-gesture--pinch)
                  (window (plist-get state :window)))
        (setf (plist-get state :timer) nil)
        (when (window-live-p window)
          (office-reader-gesture-zoom (office-reader-gesture--format) window
                                      (plist-get state :ratio) state))
        (setq office-reader-gesture--pinch
              (if (eq (plist-get state :key) 'touchpad)
                  nil
                (plist-put (plist-put state :origin (* (plist-get state :origin) (plist-get state :ratio)))
                           :base (office-reader-gesture-zoom-base (office-reader-gesture--format)))))))))

(defun office-reader-gesture--pinch-event (window key scale posn first pan-x pan-y)
  "Apply one pinch event: SCALE since the sequence began, centred at POSN.
KEY names the sequence; FIRST is non-nil for the first event of a sequence.
PAN-X and PAN-Y are the centre's motion in pixels."
  (with-current-buffer (window-buffer window)
    (when (and (office-reader-gesture--active-p :pinch) (> scale 0))
      (when (or first (not (eq key (plist-get office-reader-gesture--pinch :key))))
        (when (timerp (plist-get office-reader-gesture--pinch :timer))
          (cancel-timer (plist-get office-reader-gesture--pinch :timer)))
        (office-reader-gesture--pinch-begin window key scale posn))
      (let* ((state office-reader-gesture--pinch)
             (ratio (/ scale (plist-get state :origin)))
             (format (office-reader-gesture--format)))
        (when (timerp (plist-get state :timer)) (cancel-timer (plist-get state :timer)))
        (plist-put state :ratio ratio)
        (if (plist-get state :image)
            (setq state (plist-put (plist-put state :vs0 (- (plist-get state :vs0) (/ pan-y ratio)))
                                   :hs0 (- (plist-get state :hs0) (/ pan-x ratio))))
          (unless (and (zerop pan-x) (zerop pan-y))
            (office-reader-gesture-scroll format window pan-x pan-y)))
        (office-reader-gesture-zoom-preview format window ratio state)
        (plist-put state :timer
                   (run-at-time office-reader-gesture-pinch-debounce nil
                                #'office-reader-gesture--pinch-commit (current-buffer)))
        (setq office-reader-gesture--pinch state)))))

(defun office-reader-gesture-pinch (event)
  "Zoom for the touchpad pinch EVENT, `(pinch POSITION DX DY SCALE ANGLE)'."
  (interactive "e")
  (pcase-let* ((`(,_ ,posn ,dx ,dy ,scale ,angle) event)
               (window (posn-window posn)))
    (when (and (windowp window) (window-live-p window))
      (let ((first (and (zerop dx) (zerop dy) (zerop angle))))
        (office-reader-gesture--pinch-event
         window 'touchpad scale posn first
         (* dx (window-body-width window t)) (* dy (window-body-height window t)))))))

(defun office-reader-gesture-touch-pinch (event)
  "Zoom for the two-finger touchscreen EVENT.
EVENT is `(touchscreen-pinch POSN SCALE DX DY RATIO-DIFF)'."
  (interactive "e")
  (pcase-let* ((`(,_ ,posn ,scale ,dx ,dy . ,_) event)
               (window (posn-window posn)))
    (when (and (windowp window) (window-live-p window))
      (office-reader-gesture--pinch-event window (and (boundp 'touch-screen-aux-tool) touch-screen-aux-tool)
                                          scale posn nil dx dy))))

;;;; Installation

(defconst office-reader-gesture--pointer-bindings
  '(("<pinch>" . office-reader-gesture-pinch)
    ("<touchscreen-pinch>" . office-reader-gesture-touch-pinch)
    ("<touchscreen-hold>" . office-reader-gesture-long-press))
  "Bindings in view and edit keymaps: nothing else binds these events.")

(defconst office-reader-gesture--view-bindings
  '(("<mouse-1>" . office-reader-gesture-tap)
    ("<double-mouse-1>" . office-reader-gesture-double-tap)
    ("<wheel-left>" . office-reader-gesture-wheel-horizontal)
    ("<wheel-right>" . office-reader-gesture-wheel-horizontal)
    ("<touchscreen-scroll>" . office-reader-gesture-touch-scroll))
  "Bindings that only view keymaps get.")

(defun office-reader-gesture-install-map (map &optional edit)
  "Bind the gestures in MAP for the keys it does not bind itself.
With EDIT, only the pinch and long press, which edit mode shares with view mode.
A plain `ignore' on mouse-1 does not count as a binding."
  (dolist (binding (append office-reader-gesture--pointer-bindings
                           (unless edit office-reader-gesture--view-bindings)))
    (let ((bound (keymap-lookup map (car binding))))
      (when (or (null bound) (and (equal (car binding) "<mouse-1>") (eq bound 'ignore)))
        (keymap-set map (car binding) (cdr binding))))))

(provide 'office-reader-gesture)
(require 'office-reader-gesture-formats)
;;; office-reader-gesture.el ends here
