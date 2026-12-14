;;; office-reader-vector.el --- Vector drawings (vectorcraft engine) -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-vector-mode' shows and edits vector drawings: .vectorcraft,
;; .ai, .eps, .cdr, .cmx, .dxf, .emf and .wmf, and SVG on request (Emacs's
;; own image mode stays the default for .svg; see
;; `office-reader-vector-svg-in-vector-mode' and `office-reader-vector-open-svg').
;; The drawing is rendered by the engine at the window's size, zoomed and
;; panned from Lisp; the selection is drawn over it.  In edit mode the mouse
;; goes to the engine's tools (`Session::pointer'), so the pen, the shape
;; tools and the selection tools work as in the engine's own app.  Keys, menus
;; and the context menu come from command-map/vector.eld.  The drawing opens
;; read-only; C-x C-q edits.
;;
;; DWG files are refused: converting them needs an external worker process,
;; which this package does not ship.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)
(require 'office-reader-formats)

(declare-function office-reader-vector-dyn-open "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-execute "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-commands "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-bounds "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-fit-view "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-render "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-tools "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-tool "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-select-tool "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-pointer "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-undo "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-redo "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-modified-p "office-reader-vector-dyn")
(declare-function office-reader-vector-dyn-save "office-reader-vector-dyn")
(declare-function office-reader-vector-panes-refresh "office-reader-vector-panes")

(defgroup office-reader-vector nil
  "Vector drawings."
  :group 'office-reader
  :prefix "office-reader-vector-")

(defconst office-reader-vector-extensions
  '("vectorcraft" "ai" "eps" "cdr" "cmx" "dxf" "emf" "wmf")
  "File name extensions that open in `office-reader-vector-mode'.")

(defconst office-reader-vector--regexp
  (concat "\\." (regexp-opt office-reader-vector-extensions) "\\'")
  "File name regexp of `office-reader-vector-extensions'.")

(defconst office-reader-vector--svg-regexp "\\.svgz?\\'"
  "File name regexp of SVG files.")

(defconst office-reader-vector--read-only-extensions '("cdr" "cmx" "emf" "wmf")
  "Extensions the engine reads but cannot write; Save asks for another format.")

(defcustom office-reader-vector-selection-color "#1a73e8"
  "Colour of the selection outline drawn over the drawing."
  :type 'color :group 'office-reader-vector)

(defcustom office-reader-vector-zoom-step 1.25
  "Factor one zoom command changes the zoom by."
  :type 'number :group 'office-reader-vector)

(defun office-reader-vector--set-svg-in-vector-mode (symbol value)
  "Set SYMBOL to VALUE and add or remove the SVG entry of `auto-mode-alist'."
  (set-default symbol value)
  (setq auto-mode-alist
        (assoc-delete-all office-reader-vector--svg-regexp auto-mode-alist))
  (when value
    (push (cons office-reader-vector--svg-regexp 'office-reader-vector-mode)
          auto-mode-alist)))

(defcustom office-reader-vector-svg-in-vector-mode nil
  "Open .svg files in `office-reader-vector-mode' when non-nil.
nil keeps Emacs's own SVG image mode; `office-reader-vector-open-svg' edits one
SVG file in this mode either way.  Set it with `setopt' or Customize."
  :type 'boolean :group 'office-reader-vector
  :set #'office-reader-vector--set-svg-in-vector-mode)

;;;; State

(defvar-local office-reader-vector--zoom nil
  "Pixels per point, or nil while the drawing is fitted to the window.")
(defvar-local office-reader-vector--center nil
  "Document point (X . Y) at the centre of the window while not fitted.")
(defvar-local office-reader-vector--view nil
  "The view last drawn: (ZOOM CX CY WIDTH HEIGHT), sizes in display pixels.")
(defvar-local office-reader-vector--tool "selection"
  "Id of the engine tool the mouse drives.")
(defvar-local office-reader-vector--tools nil
  "The engine's tools, as plists (:id :label :shortcut :icon).")

(defun office-reader-vector--json (string)
  "Parse the JSON STRING an engine call returned."
  (office-reader--parse-json string))

(defun office-reader-vector--params (params)
  "JSON text of the plist PARAMS; nil values are left out."
  (if params (apply #'office-reader-formats--params params) "{}"))

(defun office-reader-vector--exec (id &optional params)
  "Run engine command ID with PARAMS (a plist) and return its parsed result."
  (office-reader-vector--json
   (office-reader-vector-dyn-execute office-reader--doc id (office-reader-vector--params params))))

(defun office-reader-vector--inspect (&optional depth)
  "The engine's inspection of the drawing (selection, layers to DEPTH, history)."
  (office-reader-vector--exec "document.inspect" (list :depth (or depth 1))))

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql vector)) file _password)
  (office-reader-require-module 'vector)
  (office-reader-vector-dyn-open (expand-file-name file)))
(cl-defmethod office-reader-backend-page-count ((_ (eql vector)) _doc) 1)
(cl-defmethod office-reader-backend-page-size ((_ (eql vector)) doc _page)
  (pcase-let ((`(,x0 ,y0 ,x1 ,y1) (office-reader-vector-dyn-bounds doc)))
    (cons (- x1 x0) (- y1 y0))))
(cl-defmethod office-reader-backend-render-page ((_ (eql vector)) doc _page scale _rotation _invert)
  (pcase-let* ((`(,x0 ,y0 ,x1 ,y1) (office-reader-vector-dyn-bounds doc))
               (w (max 1 (round (* scale (- x1 x0)))))
               (h (max 1 (round (* scale (- y1 y0))))))
    (cons 'png (office-reader-vector-dyn-render doc w h scale (/ (+ x0 x1) 2.0) (/ (+ y0 y1) 2.0)))))
(cl-defmethod office-reader-backend-info ((_ (eql vector)) doc)
  (let ((info (office-reader-vector--json (office-reader-vector-dyn-execute doc "document.info" "{}"))))
    (pcase-let ((`(,x0 ,y0 ,x1 ,y1) (office-reader-vector-dyn-bounds doc)))
      (format "%s\nArtboard %.0f x %.0f pt\nColour mode %s"
              (or (plist-get (plist-get info :document) :title) "Vector drawing")
              (- x1 x0) (- y1 y0)
              (plist-get (plist-get info :document) :colorMode)))))
(cl-defmethod office-reader-backend-editable-p ((_ (eql vector)) _doc) t)
(cl-defmethod office-reader-backend-state ((_ (eql vector)) doc)
  (let ((inspected (office-reader-vector--json
                    (office-reader-vector-dyn-execute doc "document.inspect" "{\"depth\":0}"))))
    (list :collapsed (null (plist-get inspected :selection))
          :canUndo (and (plist-get inspected :history) t)
          :canRedo (and (plist-get inspected :redo) t)
          :pageCount 1)))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql vector)) _doc) nil)
(cl-defmethod office-reader-backend-modified-p ((_ (eql vector)) doc)
  (office-reader-vector-dyn-modified-p doc))
(cl-defmethod office-reader-backend-command-enabled ((_ (eql vector)) doc)
  (office-reader-enabled-table (office-reader-vector--json (office-reader-vector-dyn-commands doc))))
(cl-defmethod office-reader-backend-execute ((_ (eql vector)) doc id params)
  (let ((result (office-reader-vector--json
                 (office-reader-vector-dyn-execute doc id (office-reader-vector--params params)))))
    (list :changedPages '(0) :pageCount 1 :result result)))
(cl-defmethod office-reader-backend-undo ((_ (eql vector)) doc)
  (office-reader-vector-dyn-undo doc)
  (list :changedPages '(0) :pageCount 1))
(cl-defmethod office-reader-backend-redo ((_ (eql vector)) doc)
  (office-reader-vector-dyn-redo doc)
  (list :changedPages '(0) :pageCount 1))
(cl-defmethod office-reader-backend-undo-history ((_ (eql vector)) doc)
  (let ((history (plist-get (office-reader-vector--json
                             (office-reader-vector-dyn-execute doc "document.inspect" "{\"depth\":0}"))
                            :history)))
    (reverse history)))

(defun office-reader-vector--save-format-name (file)
  "Engine save format of FILE from its extension, or signal for a read-only kind."
  (let ((ext (downcase (or (file-name-extension file) ""))))
    (cond ((member ext office-reader-vector--read-only-extensions)
           (user-error "The engine reads .%s but cannot write it; use Save As with another format" ext))
          ((member ext '("vectorcraft" "svg" "svgz" "ai" "eps" "dxf" "pdf")) ext)
          (t (user-error "Cannot save as .%s; use Save As" ext)))))

(cl-defmethod office-reader-backend-save-format ((_ (eql vector)) file)
  (office-reader-vector--save-format-name file))
(cl-defmethod office-reader-backend-save ((_ (eql vector)) doc file save-format)
  (office-reader-vector-dyn-save doc (expand-file-name file)
                                 (or save-format (office-reader-vector--save-format-name file)))
  (office-reader-vector--json (office-reader-vector-dyn-execute doc "document.setSaved" "{\"saved\":true}")))

;;;; Result handling

(defun office-reader-vector--apply-result (result)
  "Draw the drawing again after an engine command and return RESULT."
  (when office-reader--doc
    (set-buffer-modified-p (office-reader-vector-dyn-modified-p office-reader--doc))
    (office-reader-vector--redisplay)
    (when (fboundp 'office-reader-vector-panes-refresh)
      (office-reader-vector-panes-refresh)))
  result)

(defun office-reader-vector--sync ()
  "Redraw after a mouse step and update the modified flag."
  (office-reader-vector--apply-result nil))

;;;; Display

(defun office-reader-vector--window ()
  "A window showing this buffer, or the selected one."
  (or (get-buffer-window (current-buffer) t) (selected-window)))

(defun office-reader-vector--window-size (window)
  "Display pixel size (WIDTH . HEIGHT) of WINDOW's text area."
  (let ((edges (window-inside-pixel-edges window)))
    (cons (max 64 (- (nth 2 edges) (nth 0 edges) 4))
          (max 64 (- (nth 3 edges) (nth 1 edges) 4)))))

(defun office-reader-vector--resolve-view (width height)
  "The view (ZOOM CX CY) for a WIDTH x HEIGHT window, fitted unless zoomed."
  (if (and office-reader-vector--zoom office-reader-vector--center)
      (list office-reader-vector--zoom (car office-reader-vector--center)
            (cdr office-reader-vector--center))
    (pcase-let ((`(,z ,cx . ,cy) (office-reader-vector-dyn-fit-view office-reader--doc width height)))
      (list z cx cy))))

(defun office-reader-vector--overlay-svg (png width height backing view bounds)
  "SVG of PNG (WIDTH x HEIGHT display pixels) with the selection BOUNDS drawn.
BACKING is the render's scale over the display; VIEW is (ZOOM CX CY)."
  (pcase-let* ((`(,z ,cx ,cy) view)
               (x (+ (/ width 2.0) (* z (- (plist-get bounds :x) cx))))
               (y (+ (/ height 2.0) (* z (- (plist-get bounds :y) cy))))
               (w (* z (plist-get bounds :width)))
               (h (* z (plist-get bounds :height)))
               (color office-reader-vector-selection-color)
               (parts (list (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">"
                                    width height width height)
                            (format "<image x=\"0\" y=\"0\" width=\"%d\" height=\"%d\" xlink:href=\"data:image/png;base64,%s\"/>"
                                    width height (base64-encode-string png t))
                            (format "<rect class=\"selection\" x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"none\" stroke=\"%s\" stroke-width=\"1.5\"/>"
                                    x y w h color))))
    (ignore backing)
    (dolist (p (list (cons x y) (cons (+ x (/ w 2)) y) (cons (+ x w) y) (cons (+ x w) (+ y (/ h 2)))
                     (cons (+ x w) (+ y h)) (cons (+ x (/ w 2)) (+ y h)) (cons x (+ y h))
                     (cons x (+ y (/ h 2)))))
      (push (format "<rect x=\"%.1f\" y=\"%.1f\" width=\"6\" height=\"6\" fill=\"white\" stroke=\"%s\"/>"
                    (- (car p) 3) (- (cdr p) 3) color)
            parts))
    (concat (mapconcat #'identity (nreverse parts) "") "</svg>")))

(defun office-reader-vector--image-spec (png width height backing view bounds)
  "Image descriptor of PNG shown WIDTH x HEIGHT with the selection BOUNDS."
  (if (and bounds (image-type-available-p 'svg))
      (list 'image :type 'svg :ascent 'center
            :data (office-reader-vector--overlay-svg png width height backing view bounds))
    (list 'image :type 'png :ascent 'center :scale (/ 1.0 backing) :data png)))

(defun office-reader-vector--text-view ()
  "The drawing described as text, for frames that cannot show images."
  (concat (office-reader-backend-info 'vector office-reader--doc) "\n"))

(defun office-reader-vector--redisplay ()
  "Draw the drawing in the buffer at the window's size."
  (let ((inhibit-read-only t)
        (modified (buffer-modified-p)))
    (erase-buffer)
    (if (not (office-reader--can-display-images-p))
        (insert (office-reader-vector--text-view))
      (let* ((win (office-reader-vector--window))
             (backing (office-reader--backing-scale win))
             (size (office-reader-vector--window-size win))
             (view (office-reader-vector--resolve-view (car size) (cdr size)))
             (rw (round (* backing (car size))))
             (rh (round (* backing (cdr size))))
             (png (office-reader-vector-dyn-render office-reader--doc rw rh
                                                   (* backing (nth 0 view)) (nth 1 view) (nth 2 view)))
             (bounds (plist-get (office-reader-vector--inspect 0) :selectionBounds)))
        (setq office-reader-vector--view (list (nth 0 view) (nth 1 view) (nth 2 view)
                                               (car size) (cdr size)))
        (insert (propertize " " 'display
                            (office-reader-vector--image-spec png (car size) (cdr size) backing view
                                                              (and (not buffer-read-only) bounds))
                            'pointer 'arrow))))
    (goto-char (point-min))
    (set-buffer-modified-p modified)
    (force-mode-line-update)))

(defun office-reader-vector--window-size-change (_window)
  "Draw again after the window changed size."
  (when (and office-reader--doc (not office-reader-vector--zoom))
    (office-reader-vector--redisplay)))

(defun office-reader-vector--mode-line ()
  "Mode-line position: zoom, tool and read or edit state."
  (let ((z (car office-reader-vector--view)))
    (concat (format " %s " (or (plist-get (cl-find office-reader-vector--tool office-reader-vector--tools
                                           :key (lambda (tl) (plist-get tl :id)) :test #'equal)
                                  :label)
                       office-reader-vector--tool))
            (propertize (if office-reader-vector--zoom
                            (format "%d%%" (round (* 100 (or z 1))))
                          "fit")
                        'local-map (let ((map (make-sparse-keymap)))
                                     (define-key map [mode-line mouse-1] #'office-reader-vector-zoom-set)
                                     map)
                        'mouse-face 'mode-line-highlight
                        'help-echo "mouse-1: set the zoom")
            (format "[%s]" (if buffer-read-only "RO" "EDIT")))))

;;;; Zoom and pan

(defun office-reader-vector--materialize-view ()
  "Make the fitted view explicit so zoom and pan can change it."
  (unless (and office-reader-vector--zoom office-reader-vector--center)
    (unless office-reader-vector--view
      (office-reader-vector--redisplay))
    (setq office-reader-vector--zoom (nth 0 office-reader-vector--view)
          office-reader-vector--center (cons (nth 1 office-reader-vector--view)
                                             (nth 2 office-reader-vector--view)))))

(defun office-reader-vector--set-zoom (zoom)
  "Zoom to ZOOM pixels per point around the centre."
  (office-reader--require-doc)
  (office-reader-vector--materialize-view)
  (setq office-reader-vector--zoom (min 640.0 (max 0.01 zoom)))
  (office-reader-vector--redisplay))

(defun office-reader-vector-zoom-in ()
  "Zoom in."
  (interactive)
  (office-reader-vector--materialize-view)
  (office-reader-vector--set-zoom (* office-reader-vector--zoom office-reader-vector-zoom-step)))

(defun office-reader-vector-zoom-out ()
  "Zoom out."
  (interactive)
  (office-reader-vector--materialize-view)
  (office-reader-vector--set-zoom (/ office-reader-vector--zoom office-reader-vector-zoom-step)))

(defun office-reader-vector-zoom-fit ()
  "Fit the artboard to the window."
  (interactive)
  (office-reader--require-doc)
  (setq office-reader-vector--zoom nil office-reader-vector--center nil)
  (office-reader-vector--redisplay))

(defun office-reader-vector-zoom-actual ()
  "Show the drawing at 100%, one pixel per point."
  (interactive)
  (office-reader-vector--set-zoom 1.0))

(defun office-reader-vector-zoom-set (percent)
  "Zoom to PERCENT."
  (interactive (list (read-number "Zoom (%): " 100)))
  (office-reader-vector--set-zoom (/ percent 100.0)))

(defun office-reader-vector--pan (dx dy)
  "Move the view by DX, DY display pixels."
  (office-reader-vector--materialize-view)
  (setq office-reader-vector--center
        (cons (+ (car office-reader-vector--center) (/ dx office-reader-vector--zoom))
              (+ (cdr office-reader-vector--center) (/ dy office-reader-vector--zoom))))
  (office-reader-vector--redisplay))

(defun office-reader-vector-pan-left () "Pan left." (interactive) (office-reader-vector--pan -80 0))
(defun office-reader-vector-pan-right () "Pan right." (interactive) (office-reader-vector--pan 80 0))
(defun office-reader-vector-pan-up () "Pan up." (interactive) (office-reader-vector--pan 0 -80))
(defun office-reader-vector-pan-down () "Pan down." (interactive) (office-reader-vector--pan 0 80))

(defun office-reader-vector-mouse-wheel (event)
  "Scroll the view with the wheel EVENT; Shift scrolls sideways."
  (interactive "e")
  (let ((up (memq (event-basic-type event) '(wheel-up mouse-4)))
        (shift (memq 'shift (event-modifiers event))))
    (if shift
        (office-reader-vector--pan (if up -80 80) 0)
      (office-reader-vector--pan 0 (if up -80 80)))))

;;;; Mouse

(defun office-reader-vector--event-point (event)
  "Document point (X . Y) under mouse EVENT, or nil off the drawing."
  (let* ((posn (event-start event))
         (win (posn-window posn))
         (view office-reader-vector--view))
    (when (and (windowp win) view)
      (let ((origin (posn-x-y (posn-at-point (point-min) win)))
            (xy (posn-x-y posn)))
        (when (and origin xy)
          (pcase-let ((`(,z ,cx ,cy ,w ,h) view))
            (cons (+ cx (/ (- (car xy) (car origin) (/ w 2.0)) z))
                  (+ cy (/ (- (cdr xy) (cdr origin) (/ h 2.0)) z)))))))))

(defun office-reader-vector--event-pixels (event)
  "Display pixel position (X . Y) of mouse EVENT in its window."
  (posn-x-y (event-start event)))

(defun office-reader-vector--mods-string (mods)
  "MODS, the symbols `event-modifiers' gives, as the module expects."
  (mapconcat #'symbol-name (cl-remove-if-not (lambda (m) (memq m '(shift meta alt control super))) mods) " "))

(defun office-reader-vector-pointer (kind point &optional mods)
  "Send mouse step KIND at document POINT with MODS to the engine tool."
  (office-reader--require-doc)
  (let* ((zoom (or (car office-reader-vector--view) 1.0))
         (requests (office-reader-vector--json
                    (office-reader-vector-dyn-pointer office-reader--doc (symbol-name kind)
                                                      (float (car point)) (float (cdr point))
                                                      (office-reader-vector--mods-string mods) zoom))))
    (dolist (request requests)
      (pcase (plist-get request :kind)
        ("status" (message "%s" (plist-get request :text)))
        ("tool" (setq office-reader-vector--tool (plist-get request :id)))))
    (when-let* ((dialogs (cl-remove-if-not (lambda (r) (equal (plist-get r :kind) "dialog")) requests)))
      (run-hook-with-args 'office-reader-execute-functions "pointer" nil nil dialogs))
    requests))

(defun office-reader-vector--drag-pan (event)
  "Pan with the view while mouse EVENT's button is held."
  (let ((last (office-reader-vector--event-pixels event)) ev)
    (track-mouse
      (while (progn (setq ev (read-event)) (mouse-movement-p ev))
        (let ((now (office-reader-vector--event-pixels ev)))
          (when (and now last (not (input-pending-p)))
            (office-reader-vector--pan (- (car last) (car now)) (- (cdr last) (cdr now)))
            (setq last now)))))))

(defun office-reader-vector-mouse-down (event)
  "Press at EVENT: pan in read-only mode, else drive the active engine tool."
  (interactive "e")
  (cond
   (buffer-read-only (office-reader-vector--drag-pan event))
   ((equal office-reader-vector--tool "hand") (office-reader-vector--drag-pan event))
   ((equal office-reader-vector--tool "zoom")
   (if (memq 'shift (event-modifiers event))
        (office-reader-vector-zoom-out)
      (office-reader-vector-zoom-in)))
   (t (when-let* ((p (office-reader-vector--event-point event)))
        (let ((mods (event-modifiers event)) (last p) ev)
          (office-reader-vector-pointer 'down p mods)
          (track-mouse
            (while (progn (setq ev (read-event)) (mouse-movement-p ev))
              (when-let* ((q (office-reader-vector--event-point ev)))
                (setq last q)
                (office-reader-vector-pointer 'drag q mods)
                (unless (input-pending-p) (office-reader-vector--sync)))))
          (office-reader-vector-pointer
           'up (or (and (mouse-event-p ev) (office-reader-vector--event-point ev)) last) mods)
          (office-reader-vector--sync))))))

(defun office-reader-vector-mouse-double (event)
  "Double click at EVENT with the engine tool."
  (interactive "e")
  (when-let* ((p (and (not buffer-read-only) (office-reader-vector--event-point event))))
    (office-reader-vector-pointer 'double-click p (event-modifiers event))
    (office-reader-vector--sync)))

;;;; Context menu

(defun office-reader-vector--context-target ()
  "Context target: `object' while something is selected, else `canvas'."
  (if (and office-reader--doc (not buffer-read-only)
           (plist-get (office-reader-vector--inspect 0) :selection))
      'object
    'canvas))

(defun office-reader-vector-context-menu (&optional event)
  "Menu of the selection (or the canvas) at the mouse EVENT.
In edit mode a right click on an object selects it first."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (when-let* ((p (and event (not buffer-read-only) (office-reader-vector--event-point event))))
    (office-reader-vector-select-at p))
  (popup-menu (office-reader-commands-context-keymap 'vector (office-reader-vector--context-target))
              event))

(defun office-reader-vector-select-at (point)
  "Select the object under document POINT (X . Y) with the selection tool."
  (let ((tool office-reader-vector--tool))
    (unwind-protect
        (progn
          (office-reader-vector-select-tool "selection")
          (office-reader-vector-pointer 'down point nil)
          (office-reader-vector-pointer 'up point nil))
      (unless (equal tool "selection")
        (office-reader-vector-select-tool tool)))
    (office-reader-vector--sync)))

;;;; Tools

(defconst office-reader-vector-tool-ids
  '("selection" "directSelection" "groupSelection" "selectByPath" "magicWand" "lasso" "pen"
    "addAnchor" "deleteAnchor" "anchorPoint" "curvature" "type" "lineSegment" "arc" "spiral"
    "rectangle" "roundedRectangle" "ellipse" "polygon" "star" "paintbrush" "blobBrush" "pencil"
    "smooth" "pathEraser" "eraser" "scissors" "knife" "rotate" "reflect" "scale" "shear" "width"
    "warp" "freeTransform" "shapeBuilder" "livePaintBucket" "mesh" "gradient" "eyedropper"
    "measure" "blend" "symbolSprayer" "columnGraph" "artboard" "slice" "hand" "zoom")
  "Engine tools that have a command and a row in command-map/vector.eld.")

(defun office-reader-vector--load-tools ()
  "Fetch the engine's tool list into `office-reader-vector--tools'."
  (setq office-reader-vector--tools
        (office-reader-vector--json (office-reader-vector-dyn-tools office-reader--doc))))

(defun office-reader-vector-select-tool (id)
  "Make the engine tool ID drive the mouse."
  (office-reader--require-doc)
  (office-reader-vector-dyn-select-tool office-reader--doc id (or (car office-reader-vector--view) 1.0))
  (setq office-reader-vector--tool id)
  (force-mode-line-update)
  (message "Tool: %s" id))

(defun office-reader-vector-tool ()
  "Choose any engine tool by name."
  (interactive)
  (office-reader--require-doc)
  (unless office-reader-vector--tools (office-reader-vector--load-tools))
  (let* ((choices (mapcar (lambda (tl) (cons (format "%s%s" (plist-get tl :label)
                                                       (if (plist-get tl :shortcut)
                                                           (format " (%s)" (plist-get tl :shortcut)) ""))
                                             (plist-get tl :id)))
                          office-reader-vector--tools))
         (id (cdr (assoc (completing-read "Tool: " choices nil t) choices))))
    (when (and buffer-read-only (not (member id '("hand" "zoom"))))
      (office-reader-toggle-read-only 1))
    (office-reader-vector-select-tool id)))

(dolist (id office-reader-vector-tool-ids)
  (defalias (intern (format "office-reader-vector-tool-%s" id))
    (lambda ()
      (interactive)
      (when (and buffer-read-only (not (member id '("hand" "zoom"))))
        (user-error "Read-only drawing; press C-x C-q to edit"))
      (office-reader-vector-select-tool id))
    (format "Use the engine's %s tool." id)))

;;;; Edit, undo, files

(defun office-reader-vector-undo ()
  "Undo the last edit."
  (interactive)
  (office-reader--require-editing)
  (unless (office-reader-vector-dyn-undo office-reader--doc)
    (user-error "No further undo information"))
  (office-reader-vector--sync))

(defun office-reader-vector-redo ()
  "Redo the last undone edit."
  (interactive)
  (office-reader--require-editing)
  (unless (office-reader-vector-dyn-redo office-reader--doc)
    (user-error "No further redo information"))
  (office-reader-vector--sync))

(defun office-reader-vector--revert-buffer (_ignore-auto noconfirm)
  "Reload the drawing from disk."
  (when (office-reader--confirm-revert noconfirm)
    (office-reader-vector--load)))

(defun office-reader-vector--load ()
  "Open the visited file and draw it."
  (let ((file (buffer-file-name)))
    (unless (and file (file-exists-p file))
      (user-error "Buffer is not visiting an existing file"))
    (when (string-match-p "\\.dwg\\'" file)
      (user-error "DWG needs an external conversion worker, which office-reader does not ship"))
    (setq office-reader--doc (office-reader-backend-open 'vector file nil)
          office-reader--page-count 1
          office-reader-vector--zoom nil
          office-reader-vector--center nil
          office-reader-vector--view nil
          office-reader-vector--tool "selection")
    (office-reader-vector--load-tools)
    (setq buffer-read-only t)
    (set-buffer-modified-p nil)
    (office-reader--install-keymap)
    (office-reader-vector--redisplay)))

(defun office-reader-vector--after-read-only ()
  "Draw again, with or without the selection, when edit mode changed."
  (when office-reader--doc
    (unless buffer-read-only
      (office-reader-vector-dyn-select-tool office-reader--doc office-reader-vector--tool
                                            (or (car office-reader-vector--view) 1.0)))
    (office-reader-vector--redisplay)))

;;;###autoload
(defun office-reader-vector-open-svg (file)
  "Open the SVG FILE in `office-reader-vector-mode' to edit it.
Without a prefix argument and in an SVG buffer, FILE defaults to its file."
  (interactive
   (list (read-file-name "SVG file: " nil
                         (and (buffer-file-name)
                              (string-match-p office-reader-vector--svg-regexp (buffer-file-name))
                              (buffer-file-name))
                         t nil
                         (lambda (f) (or (file-directory-p f)
                                         (string-match-p office-reader-vector--svg-regexp f))))))
  (let ((auto-mode-alist (cons (cons office-reader-vector--svg-regexp 'office-reader-vector-mode)
                               auto-mode-alist)))
    (find-file (expand-file-name file))))

;;;; Mode

(defvar-keymap office-reader-vector-view-base-map
  :doc "Bindings of every vector view keymap besides the command map's."
  "<down-mouse-1>" #'office-reader-vector-mouse-down
  "<mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "<down-mouse-3>" #'office-reader-vector-context-menu
  "<mouse-3>" #'ignore
  "<wheel-down>" #'office-reader-vector-mouse-wheel
  "<wheel-up>" #'office-reader-vector-mouse-wheel
  "<mouse-4>" #'office-reader-vector-mouse-wheel
  "<mouse-5>" #'office-reader-vector-mouse-wheel
  "<left>" #'office-reader-vector-pan-left
  "<right>" #'office-reader-vector-pan-right
  "<up>" #'office-reader-vector-pan-up
  "<down>" #'office-reader-vector-pan-down
  "C-<wheel-up>" #'office-reader-vector-zoom-in
  "C-<wheel-down>" #'office-reader-vector-zoom-out
  "+" #'office-reader-vector-zoom-in
  "-" #'office-reader-vector-zoom-out
  "0" #'office-reader-vector-zoom-fit
  "1" #'office-reader-vector-zoom-actual)

(defvar-keymap office-reader-vector-edit-base-map
  :doc "Bindings of every vector edit keymap: the mouse goes to the engine tool."
  "<remap> <self-insert-command>" #'ignore
  "<remap> <newline>" #'ignore
  "<remap> <delete-char>" #'ignore
  "<remap> <delete-backward-char>" #'ignore
  "<down-mouse-3>" #'office-reader-vector-context-menu
  "<mouse-3>" #'ignore
  "<remap> <undo>" #'office-reader-vector-undo
  "<remap> <undo-only>" #'office-reader-vector-undo
  "<remap> <advertised-undo>" #'office-reader-vector-undo
  "<remap> <undo-redo>" #'office-reader-vector-redo
  "C-x C-s" #'save-buffer
  "<down-mouse-1>" #'office-reader-vector-mouse-down
  "<mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "<double-down-mouse-1>" #'ignore
  "<double-mouse-1>" #'office-reader-vector-mouse-double
  "<wheel-down>" #'office-reader-vector-mouse-wheel
  "<wheel-up>" #'office-reader-vector-mouse-wheel
  "C-<wheel-up>" #'office-reader-vector-zoom-in
  "C-<wheel-down>" #'office-reader-vector-zoom-out)

(defvar-keymap office-reader-vector-edit-map
  :doc "User bindings for vector edit mode; they take precedence over generated keys.")

(set-keymap-parent office-reader-mode-map nil)

;;;###autoload
(define-derived-mode office-reader-vector-mode office-reader-mode "Vector"
  "Major mode for vector drawings (.vectorcraft .ai .eps .cdr .cmx .dxf .emf .wmf).
Opens read-only; \\[office-reader-toggle-read-only] edits with the mouse and
the engine's tools.  Keys, menus and the context menu come from
command-map/vector.eld; `office-reader-vector-mode-map' and
`office-reader-vector-edit-map' hold user bindings that win over them."
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'vector)))
    (set-keymap-parent view office-reader-vector-view-base-map)
    (set-keymap-parent edit office-reader-vector-edit-base-map)
    (setq office-reader-format 'vector
          office-reader--view-map (make-composed-keymap office-reader-vector-mode-map view)
          office-reader--edit-map (make-composed-keymap office-reader-vector-edit-map edit)
          office-reader--view-mode 'vector
          buffer-undo-list t
          office-reader-apply-result-function #'office-reader-vector--apply-result))
  (setq-local revert-buffer-function #'office-reader-vector--revert-buffer)
  (setq-local office-reader-context-target-function #'office-reader-vector--context-target)
  (setq-local mode-line-position '((:eval (office-reader-vector--mode-line))))
  (add-hook 'read-only-mode-hook #'office-reader-vector--after-read-only 90 t)
  (add-hook 'window-size-change-functions #'office-reader-vector--window-size-change nil t)
  (office-reader-require-module 'vector)
  (when (buffer-file-name)
    (office-reader-vector--load)))

(defun office-reader-vector-download-module ()
  "Download the prebuilt vector module."
  (interactive)
  (office-reader-download-module 'vector))

(defun office-reader-vector-build-module ()
  "Build the vector module from source."
  (interactive)
  (office-reader-build-module 'vector))

;; Save As and Export run the format picker.
(dolist (id '("file.saveAs" "file.saveCopy"))
  (setf (alist-get id (alist-get 'vector office-reader-engine-overrides) nil nil #'equal)
        #'office-reader-save-as))
(dolist (id '("document.export" "document.exportPdf" "document.exportEps" "document.exportDxf"
              "document.exportForWeb" "document.exportForScreens"))
  (setf (alist-get id (alist-get 'vector office-reader-engine-overrides) nil nil #'equal)
        #'office-reader-export))
(setf (alist-get "file.save" (alist-get 'vector office-reader-engine-overrides) nil nil #'equal)
      #'save-buffer)

(require 'office-reader-vector-formats)
(require 'office-reader-vector-panes)

(provide 'office-reader-vector)
;;; office-reader-vector.el ends here
