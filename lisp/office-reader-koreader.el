;;; office-reader-koreader.el --- KOReader-style customizable gestures, tap zones & region actions -*- lexical-binding: t; -*-

;; Copyright (C) 2026  emacs-office-reader contributors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Extensible Elisp gesture & region-action layer inspired by KOReader:
;; - 9-zone customizable tap grid (`office-reader-tap-zone-actions')
;; - 4-edge customizable swipe gestures (`office-reader-edge-swipe-actions')
;; - Automatic popup action menu after text selection (`office-reader-selection-popup',
;;   `office-reader-selection-actions')
;; - Drag-rectangle region selection (`office-reader-region-select') with
;;   built-in `zoom-to-region' and `capture-region', plus arbitrary user Elisp
;;   callbacks via `office-reader-region-drag-actions' and hooks.

;;; Code:

(require 'cl-lib)

(defvar office-reader-format)
(defvar office-reader--doc)
(defvar office-reader--view-mode)
(defvar office-reader--dark-p)
(defvar office-reader--fit-mode)

(declare-function office-reader--require-doc "office-reader-core")
(declare-function office-reader-current-page "office-reader-core")
(declare-function office-reader-current-scale "office-reader-core")
(declare-function office-reader-current-rotation "office-reader-core")
(declare-function office-reader--backing-scale "office-reader-core")
(declare-function office-reader--render-data "office-reader-core")
(declare-function office-reader--event-page-coords "office-reader-core")
(declare-function office-reader-set-scale "office-reader-core")
(declare-function office-reader-page-next "office-reader-core")
(declare-function office-reader-page-previous "office-reader-core")
(declare-function office-reader-zoom-in-quick "office-reader-core")
(declare-function office-reader-zoom-out-quick "office-reader-core")
(declare-function office-reader-rotate-cw "office-reader-core")
(declare-function office-reader-rotate-ccw "office-reader-core")
(declare-function office-reader-occur "office-reader-core")
(declare-function office-reader-toggle-tool-strip "office-reader-commands")
(declare-function office-reader-next-chapter "office-reader-reading")
(declare-function office-reader-previous-chapter "office-reader-reading")
(declare-function office-reader-pdf-reflow-mode "office-reader-reading")
(declare-function office-reader-trim-crop-png-to-svg "office-reader-reading")
(declare-function office-reader-annotate-highlight "office-reader-annotate")
(declare-function office-reader-annotate-note "office-reader-annotate")

;;;; Customization (all actions accept a command symbol or `(lambda (ctx) ...)')

(defgroup office-reader-koreader nil
  "KOReader-style customizable tap zones, edge swipes, and region actions."
  :group 'office-reader)

(defcustom office-reader-tap-zone-actions
  '((top-left      . office-reader-page-previous)
    (middle-left   . office-reader-page-previous)
    (bottom-left   . office-reader-page-previous)
    (top-center    . office-reader-toggle-tool-strip)
    (middle-center . office-reader-toggle-tool-strip)
    (bottom-center . office-reader-toggle-tool-strip)
    (top-right     . office-reader-page-next)
    (middle-right  . office-reader-page-next)
    (bottom-right  . office-reader-page-next))
  "Alist mapping 9 tap zones to an interactive command or `(lambda (ctx) ...)'.
Zones are symbols: `top-left', `top-center', `top-right', `middle-left',
`middle-center', `middle-right', `bottom-left', `bottom-center', `bottom-right'.
Set a zone's action to nil to disable it.  CTX is a plist with keys
`:zone', `:x', `:y', `:width', `:height', `:page', `:format', `:buffer', `:event'."
  :type '(alist :key-type symbol :value-type (choice (const nil) function))
  :group 'office-reader-koreader)

(defcustom office-reader-edge-margin-fraction 0.12
  "Outer fraction of window width/height treated as an edge-swipe strip."
  :type 'number
  :group 'office-reader-koreader)

(defcustom office-reader-edge-swipe-threshold 48
  "Minimum pixel travel along an edge to trigger an edge-swipe action."
  :type 'natnum
  :group 'office-reader-koreader)

(defcustom office-reader-edge-swipe-actions
  '((left-edge-up     . office-reader-zoom-in-quick)
    (left-edge-down   . office-reader-zoom-out-quick)
    (right-edge-up    . office-reader-previous-chapter)
    (right-edge-down  . office-reader-next-chapter)
    (top-edge-left    . office-reader-rotate-ccw)
    (top-edge-right   . office-reader-rotate-cw)
    (bottom-edge-left . office-reader-page-previous)
    (bottom-edge-right . office-reader-page-next))
  "Alist mapping edge-swipe gestures to a command or `(lambda (ctx) ...)'.
Keys: `left-edge-up', `left-edge-down', `right-edge-up', `right-edge-down',
`top-edge-left', `top-edge-right', `bottom-edge-left', `bottom-edge-right'."
  :type '(alist :key-type symbol :value-type (choice (const nil) function))
  :group 'office-reader-koreader)

(defcustom office-reader-selection-popup nil
  "When non-nil, show `office-reader-selection-actions' right after selecting text."
  :type 'boolean
  :group 'office-reader-koreader)

(defcustom office-reader-selection-actions
  '(("Copy text"       . office-reader-koreader--action-copy)
    ("Highlight"       . office-reader-koreader--action-highlight)
    ("Add note"        . office-reader-koreader--action-note)
    ("Search document" . office-reader-koreader--action-search)
    ("Dictionary"      . office-reader-koreader--action-dictionary))
  "Alist of `(LABEL . ACTION)' shown in the selection action popup.
ACTION is either an interactive command or `(lambda (ctx) ...)' where CTX
contains `:text', `:page', `:format', `:buffer'."
  :type '(alist :key-type string :value-type function)
  :group 'office-reader-koreader)

(defcustom office-reader-region-drag-default-action 'menu
  "Action run after dragging a rectangle with `office-reader-region-select'.
Either `menu' (prompt from `office-reader-region-drag-actions'), a symbol/function
accepting CTX `(:rect (x0 y0 x1 y1) :page PAGE :format FORMAT :buffer BUFFER)',
or an interactive command."
  :type '(choice (const :tag "Show action menu" menu)
                 (const :tag "Zoom to region" office-reader-zoom-to-region)
                 (const :tag "Capture region image" office-reader-capture-region)
                 function)
  :group 'office-reader-koreader)

(defcustom office-reader-region-drag-actions
  '(("Zoom to region"       . office-reader-zoom-to-region)
    ("Capture region image" . office-reader-capture-region))
  "Alist of `(LABEL . ACTION)' offered after dragging a page rectangle.
Each ACTION is a command or `(lambda (ctx) ...)' receiving CTX with
`:rect' (X0 Y0 X1 Y1), `:page', `:format', `:buffer'."
  :type '(alist :key-type string :value-type function)
  :group 'office-reader-koreader)

(defcustom office-reader-tap-hook nil
  "Hook run with one argument CTX whenever a tap-zone gesture fires."
  :type 'hook
  :group 'office-reader-koreader)

(defcustom office-reader-edge-swipe-hook nil
  "Hook run with one argument CTX whenever an edge-swipe gesture fires."
  :type 'hook
  :group 'office-reader-koreader)

(defcustom office-reader-region-select-hook nil
  "Hook run with one argument CTX whenever a page rectangle is dragged."
  :type 'hook
  :group 'office-reader-koreader)

(defcustom office-reader-selection-hook nil
  "Hook run with one argument CTX whenever text selection completes."
  :type 'hook
  :group 'office-reader-koreader)

;;;; Internal invocation helper

(defun office-reader-koreader--invoke (action ctx)
  "Invoke ACTION (interactive command or 1-arg function) with context CTX."
  (when action
    (cond
     ((and (symbolp action) (commandp action))
      (if (and (fboundp action)
               (let ((arity (func-arity action)))
                 (and (consp arity) (<= (car arity) 1)
                      (or (eq (cdr arity) 'many) (>= (cdr arity) 1))))
               (not (eq action 'office-reader-page-next))
               (not (eq action 'office-reader-page-previous))
               (not (eq action 'office-reader-toggle-tool-strip))
               (not (eq action 'office-reader-zoom-in-quick))
               (not (eq action 'office-reader-zoom-out-quick))
               (not (eq action 'office-reader-rotate-cw))
               (not (eq action 'office-reader-rotate-ccw))
               (not (eq action 'office-reader-next-chapter))
               (not (eq action 'office-reader-previous-chapter)))
          (funcall action ctx)
        (call-interactively action)))
     ((functionp action)
      (funcall action ctx)))))

(defun office-reader-koreader--choose-action (title actions &optional event)
  "Prompt for an entry from ACTIONS alist `(LABEL . FN)' with TITLE."
  (when actions
    (if (and event (display-popup-menus-p) (not noninteractive))
        (x-popup-menu event
                      (list title
                            (cons "" (mapcar (lambda (a) (cons (car a) (cdr a))) actions))))
      (let* ((choice (completing-read (concat title ": ")
                                      (mapcar #'car actions) nil t)))
        (cdr (assoc choice actions))))))

;;;; 9-Zone Tap Classification & Dispatch

(defun office-reader-koreader-classify-tap-zone (x y width height)
  "Return one of the 9 zone symbols for (X, Y) inside WIDTH x HEIGHT."
  (let* ((fx (/ (float (max 0 x)) (max 1.0 width)))
         (fy (/ (float (max 0 y)) (max 1.0 height)))
         (row (cond ((< fy (/ 1.0 3.0)) "top")
                    ((< fy (/ 2.0 3.0)) "middle")
                    (t "bottom")))
         (col (cond ((< fx (/ 1.0 3.0)) "left")
                    ((< fx (/ 2.0 3.0)) "center")
                    (t "right"))))
    (intern (concat row "-" col))))

(defun office-reader-koreader-dispatch-tap (x y width height &optional event)
  "Classify tap at (X, Y) in WIDTH x HEIGHT and run its configured Elisp action."
  (let* ((zone (office-reader-koreader-classify-tap-zone x y width height))
         (action (cdr (assq zone office-reader-tap-zone-actions)))
         (ctx (list :zone zone :x x :y y :width width :height height
                    :page (ignore-errors (office-reader-current-page))
                    :format office-reader-format
                    :buffer (current-buffer)
                    :event event)))
    (run-hook-with-args 'office-reader-tap-hook ctx)
    (when action
      (office-reader-koreader--invoke action ctx)
      zone)))

;;;; 4-Edge Swipe Classification & Dispatch

(defun office-reader-koreader-classify-edge-swipe (x0 y0 x1 y1 width height)
  "Return edge-swipe symbol for drag (X0,Y0)->(X1,Y1) in WIDTH x HEIGHT, or nil."
  (let* ((w (max 1.0 width))
         (h (max 1.0 height))
         (mx (* w office-reader-edge-margin-fraction))
         (my (* h office-reader-edge-margin-fraction))
         (dx (- x1 x0))
         (dy (- y1 y0))
         (thr office-reader-edge-swipe-threshold))
    (cond
     ((and (<= x0 mx) (>= (abs dy) thr) (> (abs dy) (abs dx)))
      (if (< dy 0) 'left-edge-up 'left-edge-down))
     ((and (>= x0 (- w mx)) (>= (abs dy) thr) (> (abs dy) (abs dx)))
      (if (< dy 0) 'right-edge-up 'right-edge-down))
     ((and (<= y0 my) (>= (abs dx) thr) (> (abs dx) (abs dy)))
      (if (< dx 0) 'top-edge-left 'top-edge-right))
     ((and (>= y0 (- h my)) (>= (abs dx) thr) (> (abs dx) (abs dy)))
      (if (< dx 0) 'bottom-edge-left 'bottom-edge-right)))))

(defun office-reader-koreader-dispatch-edge-swipe (x0 y0 x1 y1 width height)
  "Classify edge swipe (X0,Y0)->(X1,Y1) and run its configured Elisp action."
  (when-let* ((edge (office-reader-koreader-classify-edge-swipe x0 y0 x1 y1 width height)))
    (let* ((action (cdr (assq edge office-reader-edge-swipe-actions)))
           (ctx (list :edge edge :x0 x0 :y0 y0 :x1 x1 :y1 y1
                      :width width :height height
                      :page (ignore-errors (office-reader-current-page))
                      :format office-reader-format
                      :buffer (current-buffer))))
      (run-hook-with-args 'office-reader-edge-swipe-hook ctx)
      (when action
        (office-reader-koreader--invoke action ctx))
      edge)))

;;;; Selection Action Popup (KOReader-style)

(defun office-reader-koreader--action-copy (ctx)
  "Copy selected text from CTX to the kill ring."
  (let ((text (plist-get ctx :text)))
    (when (and (stringp text) (not (string-empty-p text)))
      (kill-new text)
      (message "Copied %d chars" (length text)))))

(defun office-reader-koreader--action-highlight (_ctx)
  "Highlight the current selection."
  (if (fboundp 'office-reader-annotate-highlight)
      (call-interactively #'office-reader-annotate-highlight)
    (user-error "Annotations are not available in this buffer")))

(defun office-reader-koreader--action-note (_ctx)
  "Add a note to the current selection."
  (if (fboundp 'office-reader-annotate-note)
      (call-interactively #'office-reader-annotate-note)
    (user-error "Annotations are not available in this buffer")))

(defun office-reader-koreader--action-search (ctx)
  "Search for the selected text in the current document."
  (let ((text (string-trim (or (plist-get ctx :text) ""))))
    (when (and (not (string-empty-p text)) (fboundp 'office-reader-occur))
      (office-reader-occur text))))

(defun office-reader-koreader--action-dictionary (ctx)
  "Look up the selected word/phrase in Emacs `dictionary-search'."
  (let ((text (string-trim (or (plist-get ctx :text) ""))))
    (unless (string-empty-p text)
      (if (fboundp 'dictionary-search)
          (dictionary-search text)
        (user-error "Dictionary is not available: %s" text)))))

;;;###autoload
(defun office-reader-selection-action-menu (&optional text event)
  "Show the customizable KOReader-style action menu for selected TEXT."
  (interactive)
  (let* ((sel (or text
                  (and (use-region-p)
                       (buffer-substring-no-properties (region-beginning) (region-end)))
                  ""))
         (ctx (list :text sel
                    :page (ignore-errors (office-reader-current-page))
                    :format office-reader-format
                    :buffer (current-buffer)
                    :event event)))
    (run-hook-with-args 'office-reader-selection-hook ctx)
    (when-let* ((fn (office-reader-koreader--choose-action
                     "Selection action" office-reader-selection-actions event)))
      (office-reader-koreader--invoke fn ctx))))

;;;; Region Drag Selection (Zoom-to-region & Capture-region + custom Elisp actions)

(defun office-reader-koreader--normalize-rect (p0 p1)
  "Return normalized rectangle (X0 Y0 X1 Y1) from two page points P0 and P1."
  (list (min (car p0) (car p1))
        (min (cdr p0) (cdr p1))
        (max (car p0) (car p1))
        (max (cdr p0) (cdr p1))))

;;;###autoload
(defun office-reader-zoom-to-region (rect-or-ctx)
  "Zoom the current page so RECT-OR-CTX (X0 Y0 X1 Y1) or CTX fills the window."
  (interactive)
  (office-reader--require-doc)
  (let* ((rect (if (and (listp rect-or-ctx) (plist-member rect-or-ctx :rect))
                   (plist-get rect-or-ctx :rect)
                 rect-or-ctx))
         (x0 (nth 0 rect)) (y0 (nth 1 rect))
         (x1 (nth 2 rect)) (y1 (nth 3 rect))
         (rw (max 10.0 (- (float x1) (float x0))))
         (rh (max 10.0 (- (float y1) (float y0))))
         (edges (window-inside-pixel-edges))
         (win-w (max 100.0 (- (nth 2 edges) (nth 0 edges) 16)))
         (win-h (max 100.0 (- (nth 3 edges) (nth 1 edges) 16)))
         (new-scale (min (/ win-w rw) (/ win-h rh))))
    (setq office-reader--fit-mode nil)
    (office-reader-set-scale new-scale)
    (let ((actual (office-reader-current-scale)))
      (set-window-vscroll nil (max 0 (round (* y0 actual))) t)
      (set-window-hscroll nil (max 0 (round (/ (* x0 actual) (max 1 (frame-char-width)))))))
    (message "Zoomed to region (%dx%d -> %.0f%%)" (round rw) (round rh)
             (* 100.0 (office-reader-current-scale)))))

;;;###autoload
(defun office-reader-capture-region (rect-or-ctx &optional file)
  "Capture page rectangle RECT-OR-CTX as an SVG-cropped image file and copy its path."
  (interactive)
  (office-reader--require-doc)
  (let* ((rect (if (and (listp rect-or-ctx) (plist-member rect-or-ctx :rect))
                   (plist-get rect-or-ctx :rect)
                 rect-or-ctx))
         (page (office-reader-current-page))
         (scale (office-reader-current-scale))
         (rot (office-reader-current-rotation))
         (backing (office-reader--backing-scale))
         (rendered (office-reader--render-data page scale rot office-reader--dark-p backing))
         (png (and (eq (car rendered) 'png) (cdr rendered)))
         (x0 (max 0 (round (* (nth 0 rect) scale backing))))
         (y0 (max 0 (round (* (nth 1 rect) scale backing))))
         (x1 (max (1+ x0) (round (* (nth 2 rect) scale backing))))
         (y1 (max (1+ y0) (round (* (nth 3 rect) scale backing))))
         (out (or file
                  (make-temp-file (format "office-reader-p%d-" (1+ page)) nil ".svg"))))
    (unless png
      (user-error "Region capture requires a PNG-rendered page"))
    (let* ((img (office-reader-trim-crop-png-to-svg png (vector x0 y0 x1 y1) backing))
           (svg-data (plist-get (cdr img) :data)))
      (with-temp-file out
        (set-buffer-multibyte nil)
        (insert svg-data))
      (kill-new out)
      (message "Captured region -> %s" out)
      out)))

(defun office-reader-koreader-dispatch-region (rect &optional event)
  "Run `office-reader-region-select-hook' and `office-reader-region-drag-default-action' for RECT."
  (let ((ctx (list :rect rect
                   :page (ignore-errors (office-reader-current-page))
                   :format office-reader-format
                   :buffer (current-buffer)
                   :event event)))
    (run-hook-with-args 'office-reader-region-select-hook ctx)
    (let ((action (if (eq office-reader-region-drag-default-action 'menu)
                      (office-reader-koreader--choose-action
                       "Region action" office-reader-region-drag-actions event)
                    office-reader-region-drag-default-action)))
      (when action
        (office-reader-koreader--invoke action ctx)))))

;;;###autoload
(defun office-reader-region-select (event)
  "Drag a rectangle on the page starting at mouse EVENT, then run region action."
  (interactive "e")
  (office-reader--require-doc)
  (let ((p0 (office-reader--event-page-coords event))
        (p1 nil)
        (last-ev event))
    (unless p0
      (user-error "Click inside the page image to drag a region"))
    (track-mouse
      (let (ev)
        (while (progn (setq ev (read-event))
                      (mouse-movement-p ev))
          (setq last-ev ev)
          (when-let* ((pt (office-reader--event-page-coords ev)))
            (setq p1 pt)))
        (when-let* ((pt (office-reader--event-page-coords ev)))
          (setq p1 pt last-ev ev))))
    (when (and p0 p1
               (or (>= (abs (- (car p1) (car p0))) 8)
                   (>= (abs (- (cdr p1) (cdr p0))) 8)))
      (office-reader-koreader-dispatch-region
       (office-reader-koreader--normalize-rect p0 p1)
       last-ev))))

(provide 'office-reader-koreader)
;;; office-reader-koreader.el ends here
