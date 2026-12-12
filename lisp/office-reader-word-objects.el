;;; office-reader-word-objects.el --- Objects, context targets and mouse gestures of Word pages  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; What the pointer or the caret is on, beyond text: pictures, shapes, text
;; boxes, charts, equations, fields, notes, comments, tracked changes and
;; misspellings (the targets the context menu and Embark offer), and the page
;; gestures wordcraft's editor has for them: selecting an object and dragging
;; it, dragging a table border or a table's selection area, and cropping a
;; picture.  Every gesture ends in one engine command, so it is one undo step.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-word-panes)

(declare-function office-reader-word--call "office-reader-word")
(declare-function office-reader-word--paragraph "office-reader-word")
(declare-function office-reader-word--state "office-reader-word")
(declare-function office-reader-word-dyn-hit "office-reader-word-dyn")
(declare-function office-reader-word-dyn-page-size "office-reader-word-dyn")
(declare-function office-reader-word-dyn-set-selection "office-reader-word-dyn")
(declare-function office-reader-word-dyn-object-at "office-reader-word-dyn")
(declare-function office-reader-word-dyn-selected-object "office-reader-word-dyn")
(declare-function office-reader-word-dyn-press-target "office-reader-word-dyn")

(defconst office-reader-word-objects--obj-char ?￼
  "The character that stands for an object in a paragraph's text.")

(defconst office-reader-word-objects-reach 4.0
  "How many points either side of a table border or object edge a press still grabs it.")

(defconst office-reader-word-objects--edge-reach 8.0
  "How near a picture's edge a press must be to crop from it, in points.")

(defconst office-reader-word-objects--kind-targets
  '(("picture" . picture) ("shape" . shape) ("textBox" . text-box) ("chart" . chart)
    ("canvas" . shape) ("group" . shape))
  "Context target of each kind of object the engine reports.")

;;;; Positions

(defun office-reader-word--pos-plist (pos)
  "The engine's JSON position of the position vector POS."
  (list :story (if (aref pos 0) (list :part (aref pos 0)) "body")
        :path (aref pos 1) :off (aref pos 2)))

(defun office-reader-word-objects--same-paragraph-p (a b)
  "Non-nil when position vectors A and B are in the same paragraph."
  (and (equal (aref a 0) (aref b 0)) (equal (aref a 1) (aref b 1))))

(defun office-reader-word-objects--within-p (pos from to)
  "Non-nil when position vector POS lies from FROM to TO (vectors), ends included."
  (and (office-reader-word-objects--same-paragraph-p pos from)
       (office-reader-word-objects--same-paragraph-p pos to)
       (<= (aref from 2) (aref pos 2) (aref to 2))))

;;;; Targets at a position

(defun office-reader-word-objects--instr-target (instr)
  "The context target of a field with code INSTR."
  (let ((code (upcase (string-trim (or instr "")))))
    (cond ((string-prefix-p "TOC" code) 'toc)
          ((string-match-p "\\`\\(CITATION\\|BIBLIOGRAPHY\\|ADDIN\\)" code) 'citation)
          ((string-match-p "\\`SEQ" code) 'caption)
          (t 'field))))

(defun office-reader-word-objects--object-target (object)
  "The context target of the paragraph OBJECT plist, or nil."
  (pcase (plist-get object :type)
    ("equation" 'equation)
    ((or "field" "fieldStart") (office-reader-word-objects--instr-target (plist-get object :instr)))
    ("image" 'picture)
    ("graphic" 'chart)
    ("group" 'shape)
    ("shape" (if (plist-get object :story) 'text-box 'shape))
    ("noteRef" (if (equal (plist-get object :kind) "endnote") 'endnote 'footnote))
    ("bookmarkStart" 'bookmark)
    (_ nil)))

(defun office-reader-word-objects--paragraph-targets (doc pos)
  "Targets of the objects of the paragraph of POS that the caret is on or beside."
  (let* ((para (plist-get (office-reader-word--paragraph doc pos) :paragraph))
         (text (or (plist-get para :text) ""))
         (objects (plist-get para :objects))
         (at (aref pos 2))
         (seen 0)
         (open-comments nil)
         (targets nil))
    (cl-loop for i from 0 below (length text)
             when (eq (aref text i) office-reader-word-objects--obj-char)
             do (let ((object (nth seen objects)))
                  (setq seen (1+ seen))
                  (pcase (plist-get object :type)
                    ("commentStart" (push (cons (plist-get object :id) i) open-comments))
                    ("commentEnd"
                     (when-let* ((start (alist-get (plist-get object :id) open-comments)))
                       (when (and (<= start at) (<= at (1+ i)))
                         (push 'comment targets))))
                    (_ (when (or (= i at) (= (1+ i) at))
                         (when-let* ((target (office-reader-word-objects--object-target object)))
                           (push target targets)))))))
    (when (equal (plist-get (plist-get (office-reader-word--paragraph doc pos) :resolved) :style)
                 "Caption")
      (push 'caption targets))
    (delete-dups (nreverse targets))))

(defun office-reader-word-objects--range-target-p (items pos)
  "Non-nil when POS lies within one of ITEMS, plists with `:start' and `:end' positions."
  (cl-some (lambda (item)
             (office-reader-word-objects--within-p
              pos (office-reader-word--pos-vector (plist-get item :start))
              (office-reader-word--pos-vector (plist-get item :end))))
           items))

(defun office-reader-word-objects-targets (doc pos)
  "Context targets of what lies at or around POS of DOC, nearest first."
  (let ((targets (office-reader-word-objects--paragraph-targets doc pos)))
    (when (office-reader-word-objects--range-target-p
           (office-reader-word--call doc "review.changes") pos)
      (push 'revision targets))
    (when (office-reader-word-objects--range-target-p
           (office-reader-word--call doc "review.issues") pos)
      (push 'spelling-error targets))
    (delete-dups targets)))

(defun office-reader-word-objects-object-targets (object)
  "Context targets of OBJECT, a plist from `office-reader-word-dyn-object-at'."
  (when-let* ((target (cdr (assoc (plist-get object :kind) office-reader-word-objects--kind-targets))))
    (list target)))

(defun office-reader-word-objects-select (object)
  "Select OBJECT, a plist from `office-reader-word-dyn-object-at', in the document."
  (let* ((pos (plist-get object :pos))
         (after (vector (aref pos 0) (aref pos 1) (1+ (aref pos 2)))))
    (office-reader-word-dyn-set-selection office-reader--doc pos after)
    (office-reader--apply-result (office-reader-word--state office-reader--doc))))

;;;; Gestures

(defun office-reader-word-objects--release (event page)
  "Read mouse events up to the release; return (X Y MOVED PAGE EVENT) in page points.
X and Y are the last page point the pointer was over on PAGE, MOVED says it left the
press, EVENT is the release (it carries the modifiers)."
  (let ((start (office-reader--event-page-coords event))
        (last nil) (ev nil) (moved nil))
    (track-mouse
      (while (progn (setq ev (read-event)) (mouse-movement-p ev))
        (when-let* ((xy (office-reader--event-page-coords ev)))
          (setq last xy moved (or moved (> (abs (- (car xy) (car start))) 1.5)
                                  (> (abs (- (cdr xy) (cdr start))) 1.5))))))
    (when-let* ((xy (and (consp ev) (office-reader--event-page-coords ev))))
      (setq last xy moved (or moved (> (abs (- (car xy) (car start))) 1.5)
                              (> (abs (- (cdr xy) (cdr start))) 1.5))))
    (list (car (or last start)) (cdr (or last start)) moved page ev)))

(defun office-reader-word-objects--modifier (ev modifier)
  "Non-nil when MODIFIER is held in the event EV."
  (and (consp ev) (memq modifier (event-modifiers ev)) t))

(defun office-reader-word-objects--table-drag (id start release)
  "Run the table mouse command ID for a press at START ((X . Y)) ending at RELEASE."
  (pcase-let ((`(,x ,y ,_moved ,page ,ev) release))
    (office-reader-execute
     id (append (list :page page :x (car start) :y (cdr start) :toX x :toY y
                      :reach office-reader-word-objects-reach)
                (and (office-reader-word-objects--modifier ev 'shift) (list :shift t))
                (and (office-reader-word-objects--modifier ev 'control) (list :ctrl t))))))

(defun office-reader-word-objects--drop-position (page x y)
  "The position vector under page point (X Y) of PAGE, or nil."
  (office-reader-word-dyn-hit office-reader--doc page (float x) (float y)
                              (round (car (office-reader-word-dyn-page-size office-reader--doc page)))))

(defun office-reader-word-objects--move (object start release)
  "Move OBJECT, pressed at START, to where RELEASE let go of it."
  (pcase-let ((`(,x ,y ,_moved ,page ,_ev) release))
    (if (plist-get object :floating)
        (office-reader-execute
         "arrange.bounds" (list :page page
                                :x (+ (plist-get object :x) (- x (car start)))
                                :y (+ (plist-get object :y) (- y (cdr start)))))
      (when-let* ((to (office-reader-word-objects--drop-position page x y)))
        (office-reader-execute "arrange.bounds" (list :to (office-reader-word--pos-plist to)))))))

(defvar-local office-reader-word-objects--cropping nil
  "Non-nil while pressing on the edges of a picture crops it.")

(defun office-reader-word-objects--image-of (object)
  "The paragraph object plist of the picture OBJECT."
  (let* ((pos (plist-get object :pos))
         (para (plist-get (office-reader-word--paragraph office-reader--doc pos) :paragraph))
         (index (cl-count office-reader-word-objects--obj-char (substring (plist-get para :text) 0 (aref pos 2)))))
    (nth index (plist-get para :objects))))

(defun office-reader-word-objects--edge (object x y)
  "The side(s) of OBJECT near page point (X Y): a list of left, right, top, bottom."
  (let ((near office-reader-word-objects--edge-reach)
        (left (plist-get object :x)) (top (plist-get object :y)))
    (delq nil (list (and (<= (abs (- x left)) near) 'left)
                    (and (<= (abs (- x (+ left (plist-get object :w)))) near) 'right)
                    (and (<= (abs (- y top)) near) 'top)
                    (and (<= (abs (- y (+ top (plist-get object :h)))) near) 'bottom)))))

(defun office-reader-word-objects-crop-params (object image edges x y)
  "The `picture.crop' parameters for dragging EDGES of picture OBJECT to page point (X Y).
IMAGE is the picture's paragraph object, whose `:crop' holds the fractions cropped now."
  (pcase-let* ((`(,l ,top ,r ,b) (mapcar #'float (plist-get image :crop)))
               (w (plist-get object :w)) (h (plist-get object :h))
               (src-w (/ w (max 0.05 (- 1.0 l r)))) (src-h (/ h (max 0.05 (- 1.0 top b))))
               (px (plist-get object :x)) (py (plist-get object :y)))
    (when (memq 'left edges) (setq l (+ l (/ (- x px) src-w))))
    (when (memq 'right edges) (setq r (+ r (/ (- (+ px w) x) src-w))))
    (when (memq 'top edges) (setq top (+ top (/ (- y py) src-h))))
    (when (memq 'bottom edges) (setq b (+ b (/ (- (+ py h) y) src-h))))
    (let ((clamp (lambda (v) (max 0.0 (min 0.95 v)))))
      (setq l (funcall clamp l) r (funcall clamp r) top (funcall clamp top) b (funcall clamp b)))
    (list :left l :top top :right r :bottom b
          :width (* src-w (- 1.0 l r)) :height (* src-h (- 1.0 top b)))))

(defun office-reader-word-objects--crop (object edges release)
  "Crop picture OBJECT from its EDGES to where RELEASE let go."
  (pcase-let ((`(,x ,y . ,_) release))
    (office-reader-execute
     "picture.crop"
     (office-reader-word-objects-crop-params
      object (office-reader-word-objects--image-of object) edges x y))))

(defun office-reader-word-objects--press-object (event object)
  "Handle a press with EVENT on OBJECT: select it, and move or crop it by dragging."
  (let* ((page (office-reader-current-page (posn-window (event-start event))))
         (start (office-reader--event-page-coords event))
         (selected (office-reader-word-dyn-selected-object office-reader--doc))
         (cropping (and office-reader-word-objects--cropping selected
                        (equal (plist-get selected :kind) "picture")
                        (equal (plist-get selected :pos) (plist-get object :pos))
                        (office-reader-word-objects--edge object (car start) (cdr start))))
         (release (office-reader-word-objects--release event page)))
    (office-reader-word-objects-select object)
    (cond ((not (nth 2 release)))
          (cropping (office-reader-word-objects--crop object cropping release))
          (t (office-reader-word-objects--move object start release)))))

(defun office-reader-word-mouse-down (event)
  "Press at EVENT: grab a table border or selection area or an object, else place the caret."
  (interactive "e")
  (office-reader--require-editing)
  (let* ((xy (office-reader--event-page-coords event))
         (page (and xy (office-reader-current-page (posn-window (event-start event)))))
         (press (and xy (office-reader-word-dyn-press-target
                         office-reader--doc page (float (car xy)) (float (cdr xy))
                         office-reader-word-objects-reach))))
    (pcase (plist-get press :type)
      ("object" (office-reader-word-objects--press-object event (plist-get press :object)))
      ("border" (office-reader-word-objects--table-drag
                 "table.resizeDrag" xy (office-reader-word-objects--release event page)))
      ("spot" (let ((release (office-reader-word-objects--release event page)))
                (office-reader-word-objects--table-drag
                 (if (and (nth 2 release) (equal (plist-get press :detail) "handle"))
                     "table.moveDrag" "table.selectAt")
                 xy release)))
      (_ (office-reader-mouse-set-caret event)))))

(defun office-reader-word-crop-picture ()
  "Toggle cropping: while on, dragging an edge of the selected picture crops it."
  (interactive)
  (office-reader--require-editing)
  (unless (equal (plist-get (office-reader-word-dyn-selected-object office-reader--doc) :kind) "picture")
    (unless office-reader-word-objects--cropping
      (user-error "Select a picture to crop")))
  (setq office-reader-word-objects--cropping (not office-reader-word-objects--cropping))
  (message "Crop %s" (if office-reader-word-objects--cropping "on: drag a picture edge" "off"))
  (office-reader--redisplay))

(defun office-reader-word-objects-decorations (page)
  "Handles on PAGE around the selected object: squares at its corners and edge midpoints."
  (when-let* ((object (and (office-reader-editing-p)
                           (office-reader-word-dyn-selected-object office-reader--doc)))
              ((eql page (plist-get object :page))))
    (let* ((x (plist-get object :x)) (y (plist-get object :y))
           (w (plist-get object :w)) (h (plist-get object :h))
           (size 6.0)
           (color (if office-reader-word-objects--cropping "#000000" "#ffffff")))
      (cl-loop for (hx hy) in `((0.0 0.0) (0.5 0.0) (1.0 0.0) (0.0 0.5) (1.0 0.5)
                                (0.0 1.0) (0.5 1.0) (1.0 1.0))
               collect (list :bounds (list :x (- (+ x (* hx w)) (/ size 2)) :y (- (+ y (* hy h)) (/ size 2))
                                           :width size :height size)
                             :color color :marker t :opacity 1.0)))))

(provide 'office-reader-word-objects)
;;; office-reader-word-objects.el ends here
