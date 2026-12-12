;;; office-reader-deck-overlay.el --- What the deck draws over a slide  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The slide image is drawn by the engine; this file adds what the engine
;; leaves to the host:
;;
;; - comment markers at each comment's position, which are also hit targets
;;   (`office-reader-deck-overlay-comment-at') so the comment rows of the
;;   command map appear on right-click;
;; - external annotations (sidecar records located at "slide=N;rect=X,Y,W,H",
;;   in points) as highlights and notes, with their note as help-echo;
;; - guides, gridlines and rulers as view options.
;;
;; Everything is computed in reference pixels (`office-reader-deck--ref-width'
;; wide slide) and scaled to the image when the SVG is built.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-annotate)

(defvar office-reader-deck--ref-width)
(defvar office-reader-deck--px-per-pt)
(declare-function office-reader-deck--exec "office-reader-deck")
(declare-function office-reader-deck--current "office-reader-deck")
(declare-function office-reader-deck--redisplay "office-reader-deck")
(declare-function office-reader-deck--selected-ids "office-reader-deck")
(declare-function office-reader-deck--slide-shapes "office-reader-deck")
(declare-function office-reader-deck-dyn-shape-rect "office-reader-deck-dyn")

(defcustom office-reader-deck-comment-color "#f2b800"
  "Fill of the comment markers on a slide."
  :type 'color :group 'office-reader)

(defcustom office-reader-deck-guide-color "#d6336c"
  "Colour of the drawing guides."
  :type 'color :group 'office-reader)

(defcustom office-reader-deck-grid-spacing 12.0
  "Distance of the gridlines in points."
  :type 'number :group 'office-reader)

(defvar-local office-reader-deck--show-guides t
  "Non-nil when the slide's guides are drawn while editing.")
(defvar-local office-reader-deck--show-gridlines nil
  "Non-nil when gridlines are drawn while editing.")
(defvar-local office-reader-deck--show-rulers nil
  "Non-nil when rulers are drawn along the slide's top and left edges.")
(defvar-local office-reader-deck--decorations nil
  "Decorations of the slide last drawn: plists as `office-reader-page-decoration-functions'.
Those of a comment also carry :comment, the comment's index on the slide.")

(defvar-local office-reader-deck--comment-index nil
  "Index on the shown slide of the comment last pointed at or chosen in the comments pane.")
(defvar-local office-reader-deck--click-point nil
  "Reference point (X . Y) of the last right-click on the slide, where a new comment goes.")

(defconst office-reader-deck-overlay--marker-size '(26.0 . 22.0)
  "Width and height in reference pixels of a comment marker.")

;;;; Decorations: comments and annotations

(defun office-reader-deck-overlay--pt (n)
  "N points as reference pixels."
  (* n office-reader-deck--px-per-pt))

(defun office-reader-deck-overlay-comment-decoration (comment index)
  "Decoration of COMMENT (a plist from `comment.list'), number INDEX on its slide."
  (let ((replies (length (plist-get comment :replies)))
        (resolved (plist-get comment :resolved)))
    (list :bounds (list :x (office-reader-deck-overlay--pt (or (plist-get comment :x) 0))
                        :y (office-reader-deck-overlay--pt (or (plist-get comment :y) 0))
                        :width (car office-reader-deck-overlay--marker-size)
                        :height (cdr office-reader-deck-overlay--marker-size))
          :color (if resolved "#9aa0a6" office-reader-deck-comment-color)
          :opacity 0.95 :marker t :comment index
          :note (format "%s%s: %s%s" (or (plist-get comment :author) "")
                        (if resolved " (resolved)" "")
                        (or (plist-get comment :text) "")
                        (if (> replies 0) (format " [+%d]" replies) "")))))

(defun office-reader-deck-overlay-annotation-decorations (slide records)
  "Decorations of external RECORDS located on SLIDE (0-based).
A record at \"slide=N;rect=X,Y,W,H\" (points) is a highlight over that
rectangle; without a rect it is a marker at the slide's top-left corner."
  (let ((out nil) (n 0))
    (dolist (r records)
      (let ((loc (office-reader-annotation-location r)))
        (when (and (eql (plist-get loc :slide) (1+ slide)) (not (plist-get loc :orphaned)))
          (let ((color (office-reader-annotation-color r))
                (note (unless (string-empty-p (or (plist-get r :note) "")) (plist-get r :note))))
            (if (plist-get loc :rects)
                (cl-loop for (x y w h) in (plist-get loc :rects)
                         for first = t then nil
                         do (push (list :bounds (list :x (office-reader-deck-overlay--pt x)
                                                      :y (office-reader-deck-overlay--pt y)
                                                      :width (office-reader-deck-overlay--pt w)
                                                      :height (office-reader-deck-overlay--pt h))
                                        :color color :opacity office-reader-annotation-opacity
                                        :underline (equal (plist-get r :kind) "note")
                                        :note (and first note) :id (plist-get r :id))
                                  out))
              (push (list :bounds (list :x (+ 4.0 (* n 22.0)) :y 4.0 :width 18.0 :height 18.0)
                          :color color :opacity 0.9 :marker t
                          :note (or note (plist-get r :quote)) :id (plist-get r :id))
                    out)
              (setq n (1+ n)))))))
    (nreverse out)))

(defun office-reader-deck-overlay--decorations (slide)
  "Decorations for SLIDE (0-based): its comments, then the external annotations."
  (append
   (cl-loop for c in (office-reader-deck--exec "comment.list" (list :slide slide))
            for i from 0
            collect (office-reader-deck-overlay-comment-decoration c i))
   (and (bound-and-true-p office-reader-annotations-mode)
        (fboundp 'office-reader-annotation-records)
        (office-reader-deck-overlay-annotation-decorations
         slide (office-reader-annotation-records)))))

(defun office-reader-deck-overlay-comment-at (decorations xy)
  "Index of the comment among DECORATIONS under reference point XY (X . Y), or nil."
  (cl-loop for d in decorations
           for index = (plist-get d :comment)
           for b = (plist-get d :bounds)
           when (and index
                     (<= (plist-get b :x) (car xy) (+ (plist-get b :x) (plist-get b :width)))
                     (<= (plist-get b :y) (cdr xy) (+ (plist-get b :y) (plist-get b :height))))
           return index))

(defun office-reader-deck-overlay-comment-index-at (xy)
  "Index of the comment marker drawn at reference point XY on the shown slide, or nil."
  (office-reader-deck-overlay-comment-at office-reader-deck--decorations xy))

;;;; Guides, gridlines, rulers

(defun office-reader-deck-overlay--line (x1 y1 x2 y2 color width &optional dash opacity)
  "SVG line from (X1,Y1) to (X2,Y2) in COLOR, WIDTH pixels wide."
  (format "<line x1=\"%.1f\" y1=\"%.1f\" x2=\"%.1f\" y2=\"%.1f\" stroke=\"%s\" stroke-width=\"%.1f\"%s%s/>"
          x1 y1 x2 y2 color width
          (if dash (format " stroke-dasharray=\"%s\"" dash) "")
          (if opacity (format " stroke-opacity=\"%.2f\"" opacity) "")))

(defun office-reader-deck-overlay-grid-svg (width height f spacing)
  "SVG of gridlines every SPACING points over a slide WIDTH x HEIGHT points.
F converts points to image pixels."
  (concat
   (cl-loop for x = spacing then (+ x spacing) while (< x width)
            concat (office-reader-deck-overlay--line (* f x) 0 (* f x) (* f height)
                                                     "#808080" 0.6 "1 3" 0.7))
   (cl-loop for y = spacing then (+ y spacing) while (< y height)
            concat (office-reader-deck-overlay--line 0 (* f y) (* f width) (* f y)
                                                     "#808080" 0.6 "1 3" 0.7))))

(defun office-reader-deck-overlay-guides-svg (guides width height f)
  "SVG of GUIDES (plists :vertical :pos in points) over a WIDTH x HEIGHT slide.
F converts points to image pixels."
  (mapconcat
   (lambda (g)
     (let ((pos (* f (or (plist-get g :pos) 0))))
       (if (plist-get g :vertical)
           (office-reader-deck-overlay--line pos 0 pos (* f height)
                                             office-reader-deck-guide-color 1.0 "6 3")
         (office-reader-deck-overlay--line 0 pos (* f width) pos
                                           office-reader-deck-guide-color 1.0 "6 3"))))
   guides ""))

(defun office-reader-deck-overlay-rulers-svg (width height f)
  "SVG of rulers along the top and left edges of a WIDTH x HEIGHT point slide.
Ticks are every 1/8 inch (9 points), numbered every inch.  F converts points
to image pixels."
  (let ((thick 14.0) (parts nil))
    (push (format "<rect x=\"0\" y=\"0\" width=\"%.1f\" height=\"%.1f\" fill=\"#f1f1f1\" fill-opacity=\"0.9\"/>"
                  (* f width) thick)
          parts)
    (push (format "<rect x=\"0\" y=\"0\" width=\"%.1f\" height=\"%.1f\" fill=\"#f1f1f1\" fill-opacity=\"0.9\"/>"
                  thick (* f height))
          parts)
    (cl-loop for i from 0 for pt = 0.0 then (+ pt 9.0) while (<= pt width)
             do (let* ((inch (zerop (% i 8))) (len (cond (inch thick) ((zerop (% i 4)) 8.0) (t 5.0))))
                  (push (office-reader-deck-overlay--line (* f pt) (- thick len) (* f pt) thick
                                                          "#555555" 0.8)
                        parts)
                  (when (and inch (> i 0))
                    (push (format "<text x=\"%.1f\" y=\"9\" font-size=\"8\" fill=\"#333333\">%d</text>"
                                  (+ (* f pt) 2) (/ i 8))
                          parts))))
    (cl-loop for i from 0 for pt = 0.0 then (+ pt 9.0) while (<= pt height)
             do (let* ((inch (zerop (% i 8))) (len (cond (inch thick) ((zerop (% i 4)) 8.0) (t 5.0))))
                  (push (office-reader-deck-overlay--line (- thick len) (* f pt) thick (* f pt)
                                                          "#555555" 0.8)
                        parts)
                  (when (and inch (> i 0))
                    (push (format "<text x=\"1\" y=\"%.1f\" font-size=\"8\" fill=\"#333333\">%d</text>"
                                  (+ (* f pt) 9) (/ i 8))
                          parts))))
    (apply #'concat (nreverse parts))))

(defun office-reader-deck-overlay--layers (slide-size)
  "Function (F) giving the view-option layers for a slide of SLIDE-SIZE (W . H) points.
F converts reference pixels to image pixels.  Nil when no layer is on."
  (when (or office-reader-deck--show-guides office-reader-deck--show-gridlines
            office-reader-deck--show-rulers)
    (let ((guides (and office-reader-deck--show-guides
                       (office-reader-deck--exec "guide.list")))
          (pt-w (car slide-size)) (pt-h (cdr slide-size)))
      (lambda (f)
        (let ((k (* f office-reader-deck--px-per-pt)))
          (concat
           (and office-reader-deck--show-gridlines
                (office-reader-deck-overlay-grid-svg pt-w pt-h k office-reader-deck-grid-spacing))
           (and guides (office-reader-deck-overlay-guides-svg guides pt-w pt-h k))
           (and office-reader-deck--show-rulers
                (office-reader-deck-overlay-rulers-svg pt-w pt-h k))))))))

;;;; Annotation anchors

(defun office-reader-deck-overlay--selection-anchor ()
  "Anchor (:location :quote) of the selected shapes of the shown slide, in slide points.
The location is `slide=N' with one `rect=X,Y,W,H' per selected shape; with
nothing selected it is the slide alone."
  (let* ((slide (office-reader-deck--current))
         (ids (office-reader-deck--selected-ids))
         (shapes (office-reader-deck--slide-shapes slide))
         (rects (delq nil (mapcar (lambda (id)
                                    (when-let* ((r (office-reader-deck-dyn-shape-rect
                                                    office-reader--doc id office-reader-deck--ref-width)))
                                      (mapcar (lambda (v) (/ v office-reader-deck--px-per-pt)) r)))
                                  ids))))
    (list :location (append (list :slide (1+ slide)) (and rects (list :rects rects)))
          :quote (mapconcat (lambda (id)
                              (or (plist-get (cl-find id shapes :key (lambda (s) (plist-get s :id))) :text)
                                  ""))
                            ids " "))))

(cl-defmethod office-reader-annotation-selection ((_ (eql deck)) _doc)
  (office-reader-deck-overlay--selection-anchor))

(cl-defmethod office-reader-annotation-goto-location ((_ (eql deck)) location)
  (office-reader-goto-page (or (plist-get location :slide) 1)))

(define-advice office-reader-annotation--refresh (:after () office-reader-deck-redraw)
  "Redraw a deck, which keeps no page cache, with the changed annotations."
  (when (and (derived-mode-p 'office-reader-deck-mode) office-reader--doc)
    (office-reader-deck--redisplay)))

;;;; Moving guides

(defun office-reader-deck-overlay-guide-at (guides xy)
  "Index in GUIDES (plists :vertical :pos in points) of the guide near reference point XY.
Within 4 reference pixels of the line counts; nil when none is."
  (cl-loop for g in guides
           for i from 0
           for at = (* (or (plist-get g :pos) 0) office-reader-deck--px-per-pt)
           when (< (abs (- at (if (plist-get g :vertical) (car xy) (cdr xy)))) 4.0)
           return i))

(defun office-reader-deck-overlay-drag-guide (index guide xy)
  "Move guide INDEX (the plist GUIDE) to reference point XY with `guide.move'."
  (office-reader-execute
   "guide.move"
   (list :index index
         :pos (/ (if (plist-get guide :vertical) (car xy) (cdr xy)) office-reader-deck--px-per-pt))))

;;;; View options

(defun office-reader-deck-overlay--toggle (variable name)
  "Flip VARIABLE, redraw and say whether NAME is now on."
  (set variable (not (symbol-value variable)))
  (office-reader-deck--redisplay)
  (message "%s %s" name (if (symbol-value variable) "on" "off")))

(defun office-reader-deck-toggle-guides ()
  "Show or hide the slide's drawing guides."
  (interactive)
  (office-reader-deck-overlay--toggle 'office-reader-deck--show-guides "Guides"))

(defun office-reader-deck-toggle-gridlines ()
  "Show or hide gridlines over the slide."
  (interactive)
  (office-reader-deck-overlay--toggle 'office-reader-deck--show-gridlines "Gridlines"))

(defun office-reader-deck-toggle-rulers ()
  "Show or hide the rulers along the slide's top and left edges."
  (interactive)
  (office-reader-deck-overlay--toggle 'office-reader-deck--show-rulers "Rulers"))

(provide 'office-reader-deck-overlay)
;;; office-reader-deck-overlay.el ends here
