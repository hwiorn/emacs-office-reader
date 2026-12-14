;;; office-reader-photo.el --- Image view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-photo-mode' shows and edits images and layered documents
;; (PSD, PSB, ORA, `.pcraft', layered TIFF; XCF, KRA and PDN read-only) with
;; the photocraft engine (module `office-reader-photo-dyn').  Plain PNG, JPEG,
;; WebP, GIF and BMP files keep opening in `image-mode';
;; \\[office-reader-photo-open] opens any image here, and
;; `office-reader-photo-takeover-extensions' lists extensions this mode
;; always takes.
;;
;; - View: the module renders just the part of the image the window shows
;;   (zoom, pan, fit, rotate, dark desk), so a large image costs no more than
;;   a small one.  Wheel scrolls, C-wheel zooms; the hand tool pans.
;; - Edit mode (\\[office-reader-toggle-read-only]): the tool strip's tools turn
;;   mouse drags into engine commands: rectangular and elliptical marquee,
;;   lasso, magic wand, crop (RET applies it), brush and eraser strokes, paint
;;   bucket, eyedropper and move.  Adjustments, filters and the rest of the
;;   engine's commands (`command-map/photo.eld') open forms with live preview.
;; - Panes: layers (\\[office-reader-photo-layers-panel]), properties and
;;   histogram.
;;
;; Engine commands run through `office-reader-execute'; after any command that
;; changes the image the view, the panes and the modified flag follow.
;; `office-reader-photo-process-image' (office-reader-photo-process.el) runs
;; the same engine headlessly for the comic viewer.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)
(require 'office-reader-params)
(require 'office-reader-photo-params)
(require 'office-reader-results)

(declare-function office-reader-photo-dyn-open "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-new "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-warnings "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-source-read-only-p "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-size "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-inspect "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-execute "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-commands "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-undo "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-redo "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-modified-p "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-render-region "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-render-fit "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-layer-thumbnail "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-histogram "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-save "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-encode "office-reader-photo-dyn")
(declare-function office-reader-photo-panes-refresh "office-reader-photo-panes")
(declare-function office-reader-photo-panes-kill "office-reader-photo-panes")
(declare-function office-reader-photo-panes-show-layout "office-reader-photo-panes")
(declare-function office-reader-photo-panes-layers "office-reader-photo-panes")
(declare-function office-reader-photo-panes-properties "office-reader-photo-panes")
(declare-function office-reader-photo-panes-histogram "office-reader-photo-panes")
(declare-function office-reader-print "office-reader-print")
(declare-function office-reader-print-preview "office-reader-print")
(declare-function office-reader-save-as "office-reader-formats")
(declare-function office-reader-export "office-reader-formats")

(defgroup office-reader-photo nil
  "Image (photocraft) mode of office-reader."
  :group 'office-reader
  :prefix "office-reader-photo-")

(defcustom office-reader-photo-zoom-step 1.25
  "Factor one zoom step changes the image size by."
  :type 'number)

(defcustom office-reader-photo-initial-fit 'window
  "How an image is first scaled: `window' fits it in the window, `width' fits its
width, `actual' shows it at 100%."
  :type '(choice (const :tag "Fit in window" window)
                 (const :tag "Fit width" width)
                 (const :tag "Actual pixels" actual)))

(defcustom office-reader-photo-dark nil
  "Non-nil draws the desk and the transparency checkerboard dark."
  :type 'boolean)

(defcustom office-reader-photo-selection-color "#1a73e8"
  "Colour of crop frames and lasso outlines."
  :type 'color)

(defcustom office-reader-photo-brush-size 20
  "Diameter in image pixels of brush and eraser strokes."
  :type 'integer)

(defcustom office-reader-photo-wand-tolerance 32
  "Tolerance (0-255) of the magic wand and the paint bucket."
  :type 'integer)

(defcustom office-reader-photo-scroll-step 80
  "Pixels one wheel notch or scroll key moves the view."
  :type 'integer)

(defcustom office-reader-photo-max-zoom 64.0
  "Largest zoom factor (screen pixels per image pixel)."
  :type 'number)

(defconst office-reader-photo--tools
  '(pan zoom move marquee ellipse lasso wand crop brush eraser bucket eyedropper)
  "The pointer tools.")

;;;; Buffer state

(defvar-local office-reader-photo--info nil "Plist of the engine's `document.inspect'.")
(defvar-local office-reader-photo--size nil "Image size (WIDTH . HEIGHT) in pixels.")
(defvar-local office-reader-photo--zoom 1.0 "Screen pixels per image pixel.")
(defvar-local office-reader-photo--fit 'window "`window', `width' or nil (explicit zoom).")
(defvar-local office-reader-photo--center nil "Image point (X . Y) at the centre of the view.")
(defvar-local office-reader-photo--rotation 0 "View rotation in degrees clockwise.")
(defvar-local office-reader-photo--dark nil "Non-nil while the desk is dark.")
(defvar-local office-reader-photo--tool 'pan "The active pointer tool.")
(defvar-local office-reader-photo--crop nil "Crop frame (X0 Y0 X1 Y1) in image pixels, or nil.")
(defvar-local office-reader-photo--drag-shape nil "Overlay shapes of the drag in progress.")
(defvar-local office-reader-photo--view nil "Plist (:width :height :zoom :x0 :y0) of the last view drawn.")
(defvar-local office-reader-photo--foreground "#000000" "Foreground colour set from Emacs.")
(defvar-local office-reader-photo--layers-buffer nil "Layers pane of this image.")
(defvar-local office-reader-photo--properties-buffer nil "Properties pane of this image.")
(defvar-local office-reader-photo--histogram-buffer nil "Histogram pane of this image.")
(defvar-local office-reader-photo--source nil "Image buffer of a pane.")
(defvar-local office-reader-photo--thumbs nil "Layer thumbnails by (ID . REVISION).")

;;;; Engine glue

(defun office-reader-photo--doc ()
  "The image of the current buffer; signal when there is none."
  (or office-reader--doc (user-error "No image in this buffer")))

(defun office-reader-photo--json (string)
  "Parse the engine JSON STRING into Lisp data."
  (office-reader--parse-json string))

(defun office-reader-photo--exec (id &optional params)
  "Run engine command ID with PARAMS (a plist) and return its parsed result.
Unlike `office-reader-execute' this does not refresh the buffer."
  (office-reader-photo--json
   (office-reader-photo-dyn-execute (office-reader-photo--doc) id
                                    (if params (json-serialize params) "{}"))))

(defun office-reader-photo--refresh-info ()
  "Read the engine's description of the image into `office-reader-photo--info'."
  (setq office-reader-photo--info
        (office-reader-photo--json (office-reader-photo-dyn-inspect (office-reader-photo--doc)))
        office-reader-photo--size (office-reader-photo-dyn-size office-reader--doc)))

(defun office-reader-photo--info (key)
  "Value of KEY in the engine's description of the image."
  (plist-get office-reader-photo--info key))

(defun office-reader-photo--layers ()
  "The layers of the image, top first, as plists."
  (office-reader-photo--info :layers))

(defun office-reader-photo--active-layer ()
  "Plist of the active layer, or nil."
  (let ((id (office-reader-photo--info :activeLayer)))
    (cl-find id (office-reader-photo--layers) :key (lambda (l) (plist-get l :id)))))

(defun office-reader-photo--sync ()
  "Follow the engine after a change: description, modified flag, view and panes."
  (when office-reader--doc
    (office-reader-photo--refresh-info)
    (set-buffer-modified-p (office-reader-photo-dyn-modified-p office-reader--doc))
    (office-reader-photo--redisplay)
    (office-reader-photo--refresh-panes)
    (force-mode-line-update)))

(defun office-reader-photo--apply-result (result)
  "Apply RESULT of an engine command run from the command map."
  (when-let* ((text (and (consp result) (plist-get result :text))))
    (kill-new text))
  (office-reader-photo--sync)
  result)

(defun office-reader-photo--refresh-panes ()
  "Redraw the open panes of this image."
  (when (or (buffer-live-p office-reader-photo--layers-buffer)
            (buffer-live-p office-reader-photo--properties-buffer)
            (buffer-live-p office-reader-photo--histogram-buffer))
    (require 'office-reader-photo-panes)
    (office-reader-photo-panes-refresh (current-buffer))))

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql photo)) file _password)
  (office-reader-photo-dyn-open (expand-file-name file)))
(cl-defmethod office-reader-backend-page-count ((_ (eql photo)) _doc) 1)
(cl-defmethod office-reader-backend-page-size ((_ (eql photo)) doc _page)
  (office-reader-photo-dyn-size doc))
(cl-defmethod office-reader-backend-render-page ((_ (eql photo)) doc _page scale rotation invert)
  (let* ((size (office-reader-photo-dyn-size doc))
         (png (office-reader-photo-dyn-render-region
               doc 0 0 (car size) (cdr size)
               (max 1 (round (* scale (car size)))) (max 1 (round (* scale (cdr size))))
               (mod rotation 360) invert "")))
    (cons 'png png)))
(cl-defmethod office-reader-backend-text ((_ (eql photo)) _doc) "")
(cl-defmethod office-reader-backend-info ((_ (eql photo)) doc)
  (with-temp-buffer
    (insert (office-reader-photo-dyn-inspect doc))
    (json-pretty-print-buffer)
    (buffer-string)))
(cl-defmethod office-reader-backend-editable-p ((_ (eql photo)) _doc) t)
(cl-defmethod office-reader-backend-state ((_ (eql photo)) _doc)
  (list :collapsed (not (office-reader-photo--info :hasSelection))
        :canUndo (and (office-reader-photo--info :canUndo) t)
        :canRedo (and (office-reader-photo--info :canRedo) t)
        :pageCount 1))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql photo)) _doc) nil)
(cl-defmethod office-reader-backend-execute ((_ (eql photo)) doc id params)
  (list :result (office-reader-photo--json
                 (office-reader-photo-dyn-execute doc id (if params (json-serialize params) "{}")))))
(cl-defmethod office-reader-backend-command-enabled ((_ (eql photo)) doc)
  (office-reader-enabled-table (office-reader-photo--json (office-reader-photo-dyn-commands doc))))
(cl-defmethod office-reader-backend-undo ((_ (eql photo)) doc)
  (office-reader-photo-dyn-undo doc)
  (office-reader-photo--sync)
  (office-reader-backend-state 'photo doc))
(cl-defmethod office-reader-backend-redo ((_ (eql photo)) doc)
  (office-reader-photo-dyn-redo doc)
  (office-reader-photo--sync)
  (office-reader-backend-state 'photo doc))
(cl-defmethod office-reader-backend-undo-history ((_ (eql photo)) _doc)
  "Labels of the history steps, most recent first."
  (reverse (office-reader-photo--info :history)))
(cl-defmethod office-reader-backend-modified-p ((_ (eql photo)) doc)
  (office-reader-photo-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql photo)) doc file save-format)
  (let ((source (or office-reader--save-source-file buffer-file-name "")))
    (when (and (office-reader-photo-dyn-source-read-only-p doc)
               (not (string-empty-p source))
               (equal (file-truename file) (file-truename source)))
      (user-error "office-reader: %s is read-only in this format; save with C-x C-w as .psd or .pcraft"
                  (file-name-nondirectory file))))
  (let ((warnings (office-reader-photo--json
                   (office-reader-photo-dyn-save doc (expand-file-name file) save-format "{}" nil))))
    (when warnings
      (message "office-reader: saved with notes: %s" (string-join warnings "; ")))
    (office-reader-photo--sync)))
(cl-defmethod office-reader-backend-save-format ((_ (eql photo)) file)
  (let ((ext (downcase (or (file-name-extension file) ""))))
    (if (member ext '("xcf" "kra" "pdn")) "psd" ext)))

;;;; View geometry

(defun office-reader-photo--window ()
  "The window showing this buffer, preferring the selected one."
  (or (get-buffer-window (current-buffer) t) (get-buffer-window (current-buffer) 'visible)))

(defun office-reader-photo--viewport (&optional window)
  "Size (WIDTH . HEIGHT) in screen pixels of WINDOW's image area, unrotated."
  (when-let* ((win (or window (office-reader-photo--window))))
    (let* ((edges (window-inside-pixel-edges win))
           (w (max 16 (- (nth 2 edges) (nth 0 edges))))
           (h (max 16 (- (nth 3 edges) (nth 1 edges) (* 2 (frame-char-height (window-frame win)))))))
      (if (memq (mod office-reader-photo--rotation 360) '(90 270))
          (cons h w)
        (cons w h)))))

(defun office-reader-photo--fit-zoom (viewport)
  "Zoom that makes the image fit VIEWPORT as `office-reader-photo--fit' says."
  (let* ((size (or office-reader-photo--size '(1 . 1)))
         (zw (/ (float (car viewport)) (max 1 (car size))))
         (zh (/ (float (cdr viewport)) (max 1 (cdr size)))))
    (pcase office-reader-photo--fit
      ('width zw)
      (_ (min zw zh)))))

(defun office-reader-photo--effective-zoom (viewport)
  "The zoom in force for VIEWPORT."
  (let ((zoom (if office-reader-photo--fit
                  (office-reader-photo--fit-zoom viewport)
                office-reader-photo--zoom)))
    (max (/ 1.0 4096) (min zoom office-reader-photo-max-zoom))))

(defun office-reader-photo--clamp-center (viewport zoom)
  "Keep the view centre where the image still shows in VIEWPORT at ZOOM."
  (let* ((size office-reader-photo--size)
         (half-w (/ (car viewport) 2.0 zoom))
         (half-h (/ (cdr viewport) 2.0 zoom))
         (cx (car office-reader-photo--center))
         (cy (cdr office-reader-photo--center)))
    (setq cx (if (>= (* 2 half-w) (car size))
                 (/ (car size) 2.0)
               (max half-w (min (- (car size) half-w) cx)))
          cy (if (>= (* 2 half-h) (cdr size))
                 (/ (cdr size) 2.0)
               (max half-h (min (- (cdr size) half-h) cy))))
    (setq office-reader-photo--center (cons cx cy))))

(defun office-reader-photo--view-rect (viewport zoom)
  "Image rectangle (X0 Y0 X1 Y1) that VIEWPORT shows at ZOOM."
  (unless office-reader-photo--center
    (setq office-reader-photo--center (cons (/ (car office-reader-photo--size) 2.0)
                                            (/ (cdr office-reader-photo--size) 2.0))))
  (office-reader-photo--clamp-center viewport zoom)
  (let ((cx (car office-reader-photo--center)) (cy (cdr office-reader-photo--center))
        (hw (/ (car viewport) 2.0 zoom)) (hh (/ (cdr viewport) 2.0 zoom)))
    (list (- cx hw) (- cy hh) (+ cx hw) (+ cy hh))))

(defun office-reader-photo--unrotate (x y lw lh)
  "Logical (unrotated) view point of the point X, Y on the rotated picture of LW x LH."
  (pcase (mod office-reader-photo--rotation 360)
    (90 (cons y (- lh x)))
    (180 (cons (- lw x) (- lh y)))
    (270 (cons (- lw y) x))
    (_ (cons x y))))

(defun office-reader-photo--raster-point (sx sy &optional view)
  "Image point (X . Y) of the point SX, SY of the rendered (rotated) raster of VIEW.
VIEW is a plist like `office-reader-photo--view'; SX and SY are in raster pixels."
  (let* ((view (or view office-reader-photo--view))
         (l (office-reader-photo--unrotate sx sy (plist-get view :width) (plist-get view :height)))
         (zoom (* (plist-get view :zoom) (plist-get view :backing))))
    (cons (+ (plist-get view :x0) (/ (car l) zoom))
          (+ (plist-get view :y0) (/ (cdr l) zoom)))))

(defun office-reader-photo--point-at (event)
  "Image point (X . Y) under mouse EVENT, in pixels, or nil off the picture."
  (let* ((posn (event-start event))
         (win (posn-window posn)))
    (when (and (windowp win) office-reader-photo--view)
      (let* ((origin (posn-x-y (posn-at-point (point-min) win)))
             (xy (posn-x-y posn)))
        (when (and origin xy)
          (let ((backing (plist-get office-reader-photo--view :backing)))
            (office-reader-photo--raster-point (* (- (car xy) (car origin)) backing)
                                               (* (- (cdr xy) (cdr origin)) backing))))))))

;;;; Overlays and drawing

(defun office-reader-photo--box-rect (box)
  "The corners [X0 Y0 X1 Y1] of BOX, the engine's (X Y WIDTH HEIGHT) bounds."
  (vector (float (nth 0 box)) (float (nth 1 box))
          (float (+ (nth 0 box) (nth 2 box))) (float (+ (nth 1 box) (nth 3 box)))))

(defun office-reader-photo--selection-shapes ()
  "Overlay shape of the engine's selection bounds."
  (when-let* ((b (office-reader-photo--info :selectionBounds)))
    (list (list :rect (office-reader-photo--box-rect b) :dash t))))

(defun office-reader-photo--overlay-json (&optional extra)
  "JSON text of the overlay shapes: selection, crop frame, and EXTRA."
  (let ((shapes (append (office-reader-photo--selection-shapes)
                        (when office-reader-photo--crop
                          (list (list :rect (vconcat (mapcar #'float office-reader-photo--crop))
                                      :handles t :color office-reader-photo-selection-color)))
                        extra)))
    (if shapes (json-serialize (vconcat shapes)) "")))

(defun office-reader-photo--render (&optional extra viewport)
  "PNG of the current view with the overlays and EXTRA shapes, or nil without a window.
VIEWPORT overrides the window's size (for tests)."
  (when-let* ((viewport (or viewport (office-reader-photo--viewport))))
    (let* ((backing (if (office-reader--can-display-images-p)
                        (office-reader--backing-scale (office-reader-photo--window))
                      1.0))
           (pw (round (* backing (car viewport))))
           (ph (round (* backing (cdr viewport))))
           (zoom (* backing (office-reader-photo--effective-zoom viewport)))
           (rect (office-reader-photo--view-rect (cons pw ph) zoom)))
      (setq office-reader-photo--view (list :width pw :height ph :zoom (/ zoom backing)
                                            :x0 (nth 0 rect) :y0 (nth 1 rect) :backing backing))
      (office-reader-photo-dyn-render-region
       (office-reader-photo--doc) (nth 0 rect) (nth 1 rect) (nth 2 rect) (nth 3 rect)
       pw ph office-reader-photo--rotation office-reader-photo--dark
       (office-reader-photo--overlay-json extra)))))

(defun office-reader-photo--insert-image (png)
  "Replace the buffer text with the image PNG."
  (let ((inhibit-read-only t) (modified (buffer-modified-p))
        (backing (or (plist-get office-reader-photo--view :backing) 1.0)))
    (erase-buffer)
    (insert (propertize " " 'display (list 'image :type 'png :data png :ascent 'center
                                           :scale (/ 1.0 backing))
                        'pointer 'arrow))
    (goto-char (point-min))
    (set-buffer-modified-p modified)))

(defun office-reader-photo--redisplay (&optional extra)
  "Draw the view again, with EXTRA overlay shapes."
  (when (and office-reader--doc (office-reader--can-display-images-p)
             (office-reader-photo--window))
    (when-let* ((png (office-reader-photo--render extra)))
      (office-reader-photo--insert-image png)
      (dolist (win (get-buffer-window-list (current-buffer) nil t))
        (set-window-start win (point-min))
        (set-window-vscroll win 0 t)
        (set-window-hscroll win 0)))))

(defun office-reader-photo--mode-line ()
  "Mode-line text: zoom, rotation, tool and state."
  (let* ((viewport (office-reader-photo--viewport))
         (zoom (and viewport office-reader-photo--size
                    (office-reader-photo--effective-zoom viewport))))
    (concat (when office-reader-photo--size
              (format " %dx%d" (car office-reader-photo--size) (cdr office-reader-photo--size)))
            (when zoom
              (propertize (format " %d%%" (round (* 100 zoom)))
                          'mouse-face 'mode-line-highlight 'help-echo "mouse-1: fit on screen"
                          'local-map (let ((map (make-sparse-keymap)))
                                       (define-key map [mode-line mouse-1] #'office-reader-photo-fit-window)
                                       map)))
            (unless (zerop office-reader-photo--rotation)
              (format " r%d" office-reader-photo--rotation))
            (format " [%s]" (if buffer-read-only "RO" (format "EDIT:%s" office-reader-photo--tool)))
            (when (and office-reader--doc (office-reader-photo-dyn-source-read-only-p office-reader--doc))
              " [SRC-RO]"))))

;;;; Zoom and pan

(defun office-reader-photo--require-view ()
  "Signal unless the buffer has an image."
  (office-reader-photo--doc)
  (unless office-reader-photo--size (office-reader-photo--refresh-info)))

(defun office-reader-photo--set-zoom (zoom &optional about)
  "Show the image at ZOOM; keep the image point ABOUT (X . Y) where it is, else the centre."
  (office-reader-photo--require-view)
  (let* ((viewport (or (office-reader-photo--viewport) '(800 . 600)))
         (old (office-reader-photo--effective-zoom viewport))
         (new (max (/ 1.0 4096) (min zoom office-reader-photo-max-zoom)))
         (view office-reader-photo--view))
    (when (and about view office-reader-photo--center)
      ;; The point ABOUT keeps its distance from the centre, scaled by old/new.
      (let ((cx (car office-reader-photo--center)) (cy (cdr office-reader-photo--center)))
        (setq office-reader-photo--center
              (cons (+ (car about) (* (- cx (car about)) (/ old new)))
                    (+ (cdr about) (* (- cy (cdr about)) (/ old new)))))))
    (setq office-reader-photo--fit nil office-reader-photo--zoom new)
    (office-reader-photo--redisplay)
    (force-mode-line-update)
    (message "%d%%" (round (* 100 new)))))

(defun office-reader-photo--current-zoom ()
  "The zoom now in force."
  (office-reader-photo--effective-zoom (or (office-reader-photo--viewport) '(800 . 600))))

(defun office-reader-photo-zoom-in (&optional about)
  "Zoom in one step, around the image point ABOUT."
  (interactive)
  (office-reader-photo--set-zoom (* (office-reader-photo--current-zoom) office-reader-photo-zoom-step)
                                 about))

(defun office-reader-photo-zoom-out (&optional about)
  "Zoom out one step, around the image point ABOUT."
  (interactive)
  (office-reader-photo--set-zoom (/ (office-reader-photo--current-zoom) office-reader-photo-zoom-step)
                                 about))

(defun office-reader-photo-zoom-reset ()
  "Show the image at 100%."
  (interactive)
  (office-reader-photo--set-zoom 1.0))

(defun office-reader-photo-zoom-set (percent)
  "Show the image at PERCENT of its size."
  (interactive (list (read-number "Zoom (%): " (round (* 100 (office-reader-photo--current-zoom))))))
  (unless (> percent 0) (user-error "Zoom must be positive"))
  (office-reader-photo--set-zoom (/ percent 100.0)))

(defun office-reader-photo-fit-window ()
  "Fit the whole image in the window."
  (interactive)
  (office-reader-photo--require-view)
  (setq office-reader-photo--fit 'window office-reader-photo--center nil)
  (office-reader-photo--redisplay)
  (force-mode-line-update))

(defun office-reader-photo-fit-width ()
  "Fit the image's width to the window."
  (interactive)
  (office-reader-photo--require-view)
  (setq office-reader-photo--fit 'width office-reader-photo--center nil)
  (office-reader-photo--redisplay)
  (force-mode-line-update))

(defun office-reader-photo--pan (dx dy)
  "Move the view DX, DY screen pixels (of the unrotated view)."
  (office-reader-photo--require-view)
  (let ((zoom (office-reader-photo--current-zoom)))
    (unless office-reader-photo--center
      (setq office-reader-photo--center (cons (/ (car office-reader-photo--size) 2.0)
                                              (/ (cdr office-reader-photo--size) 2.0))))
    (setq office-reader-photo--zoom zoom office-reader-photo--fit nil
          office-reader-photo--center (cons (+ (car office-reader-photo--center) (/ dx zoom))
                                            (+ (cdr office-reader-photo--center) (/ dy zoom))))
    (office-reader-photo--redisplay)))

(defun office-reader-photo-scroll-line-down (&optional n)
  "Scroll the view down by N steps."
  (interactive "p")
  (office-reader-photo--pan 0 (* (or n 1) office-reader-photo-scroll-step)))

(defun office-reader-photo-scroll-line-up (&optional n)
  "Scroll the view up by N steps."
  (interactive "p")
  (office-reader-photo--pan 0 (* (- (or n 1)) office-reader-photo-scroll-step)))

(defun office-reader-photo-scroll-left (&optional n)
  "Scroll the view left by N steps."
  (interactive "p")
  (office-reader-photo--pan (* (- (or n 1)) office-reader-photo-scroll-step) 0))

(defun office-reader-photo-scroll-right (&optional n)
  "Scroll the view right by N steps."
  (interactive "p")
  (office-reader-photo--pan (* (or n 1) office-reader-photo-scroll-step) 0))

(defun office-reader-photo-scroll-down-page ()
  "Scroll the view down by a screenful."
  (interactive)
  (office-reader-photo--pan 0 (* 0.9 (cdr (or (office-reader-photo--viewport) '(0 . 600))))))

(defun office-reader-photo-scroll-up-page ()
  "Scroll the view up by a screenful."
  (interactive)
  (office-reader-photo--pan 0 (* -0.9 (cdr (or (office-reader-photo--viewport) '(0 . 600))))))

(defun office-reader-photo-center-image ()
  "Put the middle of the image at the middle of the view."
  (interactive)
  (office-reader-photo--require-view)
  (setq office-reader-photo--center nil)
  (office-reader-photo--redisplay))

(defun office-reader-photo--rotate-view (degrees)
  "Turn the view DEGREES clockwise."
  (office-reader-photo--require-view)
  (setq office-reader-photo--rotation (mod (+ office-reader-photo--rotation degrees) 360))
  (office-reader-photo--redisplay)
  (force-mode-line-update))

(defun office-reader-photo-rotate-view-right ()
  "Turn the view a quarter turn clockwise (the image itself is not changed)."
  (interactive)
  (office-reader-photo--rotate-view 90))

(defun office-reader-photo-rotate-view-left ()
  "Turn the view a quarter turn counter-clockwise."
  (interactive)
  (office-reader-photo--rotate-view -90))

(defun office-reader-photo-rotate-view-reset ()
  "Turn the view back upright."
  (interactive)
  (office-reader-photo--rotate-view (- office-reader-photo--rotation)))

(defun office-reader-photo-toggle-dark ()
  "Switch the desk and the checkerboard between light and dark."
  (interactive)
  (setq office-reader-photo--dark (not office-reader-photo--dark))
  (office-reader-photo--redisplay)
  (office-reader-photo--refresh-panes))

(defun office-reader-photo--wheel (event)
  "Scroll by the wheel EVENT: C zooms around the pointer, S scrolls sideways."
  (interactive "e")
  (let* ((mods (event-modifiers event))
         (up (memq (event-basic-type event) '(wheel-up mouse-4)))
         (left (memq (event-basic-type event) '(wheel-left mouse-6)))
         (right (memq (event-basic-type event) '(wheel-right mouse-7))))
    (cond ((memq 'control mods)
           (let ((at (office-reader-photo--point-at event)))
             (if up (office-reader-photo-zoom-in at) (office-reader-photo-zoom-out at))))
          ((or left right (memq 'shift mods))
           (office-reader-photo--pan (* (if (or left up) -1 1) office-reader-photo-scroll-step) 0))
          (t (office-reader-photo--pan 0 (* (if up -1 1) office-reader-photo-scroll-step))))))

(defun office-reader-photo--window-change (&rest _)
  "Draw the picture again when the window's size changed."
  (when (and office-reader--doc (derived-mode-p 'office-reader-photo-mode))
    (let ((viewport (office-reader-photo--viewport)))
      (when (and viewport (not (equal viewport (plist-get office-reader-photo--view :viewport))))
        (office-reader-photo--redisplay)
        (setq office-reader-photo--view
              (plist-put office-reader-photo--view :viewport viewport))))))

;;;; Tools

(defun office-reader-photo--set-tool (tool)
  "Make TOOL the active pointer tool."
  (unless (memq tool office-reader-photo--tools) (error "No tool %s" tool))
  (unless (memq tool '(pan zoom)) (office-reader--require-editing))
  (unless (eq tool 'crop) (setq office-reader-photo--crop nil))
  (setq office-reader-photo--tool tool)
  (office-reader-photo--redisplay)
  (force-mode-line-update)
  (message "%s tool" tool))

(dolist (tool office-reader-photo--tools)
  (defalias (intern (format "office-reader-photo-tool-%s" tool))
    (lambda () (interactive) (office-reader-photo--set-tool tool))
    (format "Use the %s tool." tool)))

(defun office-reader-photo--image-point (xy)
  "Whole image pixel (X . Y) for the image point XY."
  (cons (floor (car xy)) (floor (cdr xy))))

(defun office-reader-photo--clip-point (xy)
  "The point XY moved inside the image."
  (cons (max 0.0 (min (float (car office-reader-photo--size)) (car xy)))
        (max 0.0 (min (float (cdr office-reader-photo--size)) (cdr xy)))))

(defun office-reader-photo--rect-from (a b)
  "Rectangle (X0 Y0 X1 Y1) spanned by points A and B, as whole pixels inside the image."
  (let ((a (office-reader-photo--clip-point a)) (b (office-reader-photo--clip-point b)))
    (list (floor (min (car a) (car b))) (floor (min (cdr a) (cdr b)))
          (ceiling (max (car a) (car b))) (ceiling (max (cdr a) (cdr b))))))

(defun office-reader-photo--drag (event on-move on-done)
  "Follow the mouse from EVENT's press until release.
ON-MOVE is called with each image point (X . Y), ON-DONE with the last one."
  (let ((last (office-reader-photo--point-at event)) ev)
    (when last
      (funcall on-move last)
      (track-mouse
        (while (progn (setq ev (read-event))
                      (mouse-movement-p ev))
          (when-let* (((not (input-pending-p)))
                      (p (office-reader-photo--point-at ev)))
            (setq last p)
            (funcall on-move p))))
      (when-let* ((p (and (mouse-event-p ev) (office-reader-photo--point-at ev))))
        (setq last p))
      (funcall on-done last))))

(defun office-reader-photo--stroke-size ()
  "Brush diameter in image pixels."
  (max 1 office-reader-photo-brush-size))

(defun office-reader-photo-mouse-down (event)
  "Press at EVENT: the active tool decides what a click or a drag does."
  (interactive "e")
  (office-reader-photo--require-view)
  (let ((tool (if buffer-read-only (if (eq office-reader-photo--tool 'zoom) 'zoom 'pan)
                office-reader-photo--tool))
        (start (office-reader-photo--point-at event)))
    (when start
      (pcase tool
        ('pan (office-reader-photo--drag-pan event))
        ('zoom (if (memq 'shift (event-modifiers event))
                   (office-reader-photo-zoom-out start)
                 (office-reader-photo--drag-zoom event start)))
        ('move (office-reader-photo--drag-move event start))
        ((or 'marquee 'ellipse) (office-reader-photo--drag-marquee event start (eq tool 'ellipse)))
        ('lasso (office-reader-photo--drag-lasso event))
        ('wand (office-reader-photo--click-wand start (office-reader-photo--select-mode event)))
        ('crop (office-reader-photo--drag-crop event start))
        ((or 'brush 'eraser) (office-reader-photo--drag-stroke event (eq tool 'eraser)))
        ('bucket (office-reader-photo--click-bucket start))
        ('eyedropper (office-reader-photo--pick-color start))))))

(defun office-reader-photo--select-mode (event)
  "Selection mode for EVENT: shift adds, meta subtracts."
  (let ((mods (event-modifiers event)))
    (cond ((memq 'shift mods) "add") ((memq 'meta mods) "subtract") (t "replace"))))

(defun office-reader-photo--click-wand (point mode)
  "Select the area of similar colour at the image POINT in MODE."
  (let ((p (office-reader-photo--image-point point)))
    (office-reader-execute "select.magicWand"
                           (list :x (car p) :y (cdr p)
                                 :tolerance office-reader-photo-wand-tolerance :mode mode))))

(defun office-reader-photo--click-bucket (point)
  "Fill the area of similar colour at the image POINT with the foreground colour."
  (let ((p (office-reader-photo--image-point point)))
    (office-reader-execute "paint.bucket"
                           (list :x (car p) :y (cdr p)
                                 :tolerance office-reader-photo-wand-tolerance
                                 :color office-reader-photo--foreground))))

(defun office-reader-photo--drag-pan (event)
  "Pan by dragging from EVENT."
  (let* ((posn (event-start event)) (last (posn-x-y posn)) ev)
    (track-mouse
      (while (progn (setq ev (read-event)) (mouse-movement-p ev))
        (when-let* (((not (input-pending-p)))
                    (now (posn-x-y (event-start ev)))
                    ((consp now)))
          (let* ((backing (or (plist-get office-reader-photo--view :backing) 1.0))
                 (l0 (office-reader-photo--unrotate (car last) (cdr last) 0 0))
                 (l1 (office-reader-photo--unrotate (car now) (cdr now) 0 0)))
            ;; `unrotate' with a zero size only gives the direction of the motion.
            (office-reader-photo--pan (* backing (- (car l0) (car l1)))
                                      (* backing (- (cdr l0) (cdr l1)))))
          (setq last now))))))

(defun office-reader-photo--drag-zoom (event start)
  "Zoom into the rectangle dragged from EVENT, or one step at START for a click."
  (let ((end start))
    (office-reader-photo--drag
     event
     (lambda (p) (setq end p)
       (office-reader-photo--redisplay
        (list (list :rect (vconcat (mapcar #'float (list (car start) (cdr start) (car end) (cdr end))))
                    :dash t))))
     (lambda (p) (setq end p)))
    (if (< (max (abs (- (car end) (car start))) (abs (- (cdr end) (cdr start)))) 4)
        (office-reader-photo-zoom-in start)
      (let* ((viewport (office-reader-photo--viewport))
             (w (abs (- (car end) (car start)))) (h (abs (- (cdr end) (cdr start)))))
        (setq office-reader-photo--center (cons (/ (+ (car start) (car end)) 2.0)
                                                (/ (+ (cdr start) (cdr end)) 2.0)))
        (office-reader-photo--set-zoom (min (/ (car viewport) w) (/ (cdr viewport) h)))))))

(defun office-reader-photo--drag-move (event start)
  "Move the active layer by the distance dragged from EVENT at START."
  (office-reader-photo--drag
   event
   (lambda (p) (office-reader-photo--redisplay
                (list (list :poly (vector (vector (car start) (cdr start)) (vector (car p) (cdr p)))
                            :color office-reader-photo-selection-color))))
   (lambda (p) (office-reader-photo--finish-move start p))))

(defun office-reader-photo--finish-move (start end)
  "Move the active layer by the distance from START to END."
  (let ((dx (round (- (car end) (car start)))) (dy (round (- (cdr end) (cdr start)))))
    (if (and (zerop dx) (zerop dy))
        (office-reader-photo--redisplay)
      (office-reader-execute "layer.translate" (list :dx dx :dy dy)))))

(defun office-reader-photo--drag-marquee (event start ellipse)
  "Select the rectangle (or ellipse) dragged from EVENT at START."
  (let ((mode (office-reader-photo--select-mode event)))
    (office-reader-photo--drag
     event
     (lambda (p) (office-reader-photo--redisplay
                  (list (list :rect (vconcat (mapcar #'float (office-reader-photo--rect-from start p)))
                              :ellipse (and ellipse t) :dash t))))
     (lambda (p) (office-reader-photo--finish-marquee start p ellipse mode)))))

(defun office-reader-photo--finish-marquee (start end ellipse mode)
  "Select the rectangle (or ELLIPSE) from START to END in MODE; a click clears the selection."
  (let ((r (office-reader-photo--rect-from start end)))
    (if (or (< (- (nth 2 r) (nth 0 r)) 2) (< (- (nth 3 r) (nth 1 r)) 2))
        (if (equal mode "replace")
            (office-reader-execute "select.deselect")
          (office-reader-photo--redisplay))
      (office-reader-execute "select.rect"
                             (list :x (nth 0 r) :y (nth 1 r)
                                   :width (- (nth 2 r) (nth 0 r)) :height (- (nth 3 r) (nth 1 r))
                                   :ellipse (if ellipse t :false) :mode mode)))))

(defun office-reader-photo--drag-lasso (event)
  "Select the outline dragged from EVENT."
  (let (points (mode (office-reader-photo--select-mode event)))
    (office-reader-photo--drag
     event
     (lambda (p) (push (vector (car p) (cdr p)) points)
       (office-reader-photo--redisplay
        (list (list :poly (vconcat (reverse points)) :closed t :dash t))))
     (lambda (_) (office-reader-photo--finish-lasso (reverse points) mode)))))

(defun office-reader-photo--finish-lasso (points mode)
  "Select the outline POINTS (vectors [X Y] in image pixels) in MODE."
  (if (< (length points) 3)
      (office-reader-photo--redisplay)
    (office-reader-execute "select.lasso"
                           (list :points (vconcat (mapcar (lambda (p) (vector (round (aref p 0)) (round (aref p 1))))
                                                          points))
                                 :mode mode))))

(defun office-reader-photo--drag-crop (event start)
  "Draw the crop frame by dragging from EVENT at START."
  (office-reader-photo--drag
   event
   (lambda (p) (setq office-reader-photo--crop (office-reader-photo--rect-from start p))
     (office-reader-photo--redisplay))
   (lambda (p) (office-reader-photo--finish-crop start p))))

(defun office-reader-photo--finish-crop (start end)
  "Keep the frame from START to END as the crop frame."
  (let ((r (office-reader-photo--rect-from start end)))
    (if (or (< (- (nth 2 r) (nth 0 r)) 2) (< (- (nth 3 r) (nth 1 r)) 2))
        (setq office-reader-photo--crop nil)
      (setq office-reader-photo--crop r)
      (message "Crop %dx%d: RET applies, ESC cancels"
               (- (nth 2 r) (nth 0 r)) (- (nth 3 r) (nth 1 r))))
    (office-reader-photo--redisplay)))

(defun office-reader-photo--drag-stroke (event erase)
  "Paint (or ERASE) along the path dragged from EVENT."
  (let (points)
    (office-reader-photo--drag
     event
     (lambda (p) (push (vector (round (car p)) (round (cdr p))) points)
       (office-reader-photo--redisplay
        (list (list :poly (vconcat (reverse points)) :color (if erase "#ff5555" office-reader-photo--foreground)))))
     (lambda (_) (office-reader-photo--finish-stroke (reverse points) erase)))))

(defun office-reader-photo--finish-stroke (path erase)
  "Paint (or ERASE) the stroke PATH, a list of vectors [X Y] in image pixels."
  (when (= (length path) 1) (setq path (list (car path) (car path))))
  (office-reader-execute "paint.stroke"
                         (append (list :points (vconcat path)
                                       :size (office-reader-photo--stroke-size)
                                       :color office-reader-photo--foreground)
                                 (when erase (list :mode "clear")))))

(defun office-reader-photo--pick-color (point)
  "Make the colour of the pixel at POINT the foreground colour."
  (let* ((p (office-reader-photo--image-point point))
         (rgba (office-reader-photo--exec "document.pixel" (list :x (car p) :y (cdr p))))
         (rgb (mapcar (lambda (v) (round (* 255 (if (> v 1) (/ v 255.0) v)))) (seq-take rgba 3)))
         (hex (apply #'format "#%02x%02x%02x" rgb)))
    (setq office-reader-photo--foreground hex)
    (office-reader-execute "tools.setColors" (list :foreground hex))
    (message "Foreground %s" hex)))

(defun office-reader-photo-apply-crop ()
  "Crop the image to the frame drawn with the crop tool."
  (interactive)
  (office-reader--require-editing)
  (unless office-reader-photo--crop (user-error "Draw a crop frame first (crop tool, drag)"))
  (pcase-let ((`(,x0 ,y0 ,x1 ,y1) office-reader-photo--crop))
    (setq office-reader-photo--crop nil)
    (office-reader-execute "image.crop" (list :x x0 :y y0 :width (- x1 x0) :height (- y1 y0)))
    (setq office-reader-photo--center nil)
    (office-reader-photo--redisplay)))

(defun office-reader-photo-cancel-tool ()
  "Drop the crop frame and any selection in progress."
  (interactive)
  (setq office-reader-photo--crop nil)
  (office-reader-photo--redisplay))

;;;; Commands of the command map

(defun office-reader-photo-open (file)
  "Open the image FILE for viewing and editing in `office-reader-photo-mode'."
  (interactive "fImage file: ")
  (let* ((file (expand-file-name file))
         (existing (find-buffer-visiting file)))
    (when (and existing (not (eq (buffer-local-value 'major-mode existing)
                                 'office-reader-photo-mode)))
      (kill-buffer existing))
    (let ((auto-mode-alist (cons (cons (concat "\\`" (regexp-quote file) "\\'")
                                       #'office-reader-photo-mode)
                                 auto-mode-alist)))
      (find-file file))))

(defun office-reader-photo-edit-in-photo-mode ()
  "Reopen the image of this buffer in `office-reader-photo-mode'."
  (interactive)
  (unless buffer-file-name (user-error "This buffer visits no image file"))
  (let ((file buffer-file-name))
    (when (derived-mode-p 'office-reader-photo-mode)
      (user-error "Already in photo mode"))
    (office-reader-photo-open file)))

(defun office-reader-photo-copy-image ()
  "Put the image on the kill ring as a PNG file path and in the clipboard when possible."
  (interactive)
  (let* ((png (office-reader-photo-dyn-encode (office-reader-photo--doc) "png" "{}"))
         (file (make-temp-file "office-reader-photo-" nil ".png")))
    (let ((coding-system-for-write 'no-conversion))
      (with-temp-file file (set-buffer-multibyte nil) (insert png)))
    (kill-new file)
    (when (and (display-graphic-p) (fboundp 'gui-set-selection))
      (ignore-errors (gui-set-selection 'CLIPBOARD file)))
    (message "PNG written to %s (on the kill ring)" file)))

(defun office-reader-photo-undo-history ()
  "Undo back to a step chosen from the engine's history."
  (interactive)
  (office-reader-undo-history))

(defun office-reader-photo-layers-panel ()
  "Show or hide the layers pane of this image."
  (interactive)
  (require 'office-reader-photo-panes)
  (office-reader-photo-panes-layers))

(defun office-reader-photo-properties-pane ()
  "Show the properties pane of this image."
  (interactive)
  (require 'office-reader-photo-panes)
  (office-reader-photo-panes-properties))

(defun office-reader-photo-histogram-panel ()
  "Show the histogram pane of this image."
  (interactive)
  (require 'office-reader-photo-panes)
  (office-reader-photo-panes-histogram))

(defun office-reader-photo-show-layout ()
  "Show the image with its layers, properties and histogram panes around it."
  (interactive)
  (require 'office-reader-photo-panes)
  (office-reader-photo-panes-show-layout))

(defun office-reader-photo-document-info ()
  "Show the engine's description of the image."
  (interactive)
  (office-reader-document-info))

(defun office-reader-photo-revert ()
  "Reload the image from its file, discarding unsaved edits after confirmation."
  (interactive)
  (revert-buffer nil (not (buffer-modified-p))))

(defun office-reader-photo-run-command ()
  "Run any engine command by its id or label, asking for its parameters."
  (interactive)
  (office-reader--require-doc)
  (let* ((commands (office-reader-photo--json (office-reader-photo-dyn-commands office-reader--doc)))
         (choices (mapcar (lambda (c)
                            (cons (format "%s  %s%s" (plist-get c :id) (plist-get c :label)
                                          (if (plist-get c :enabled) "" "  (disabled now)"))
                                  (plist-get c :id)))
                          commands))
         (id (cdr (assoc (completing-read "Engine command: " choices nil t) choices))))
    (office-reader-photo--run-engine-command id)))

;;;; Parameter forms

(defconst office-reader-photo--form-ids
  (rx bos (or "image.adjustments." "filter." "select.modify." "image.imageSize" "image.canvasSize"
              "image.rotation." "image.crop" "edit.fill" "edit.stroke" "layer.setProps"
              "layer.renameLayer" "layer.layerStyle." "tools.setBrush" "paint.pencil"
              "layer.new.layer" "layer.new.group"))
  "Engine commands that always open a form, so their values can be set before they run.")

(defconst office-reader-photo--bare-ids
  '("image.adjustments.invert" "image.adjustments.desaturate" "image.adjustments.equalize"
    "filter.lastFilter" "filter.blur.blur" "filter.blur.blurMore" "filter.blur.average"
    "filter.sharpen.sharpen" "filter.sharpen.sharpenMore" "filter.sharpen.sharpenEdges"
    "filter.noise.despeckle" "filter.stylize.emboss" "filter.stylize.findEdges"
    "filter.stylize.solarize")
  "Commands in `office-reader-photo--form-ids' that need no values.")

(defun office-reader-photo--schema (id)
  "The parameter schema of engine command ID."
  (office-reader-commands-schema 'photo id))

(defun office-reader-photo--form-wanted-p (id schema)
  "Non-nil when running ID with SCHEMA should open a form."
  (let ((form (office-reader-photo-params-form-schema schema)))
    (and (plist-get form :fields)
         (or (cl-some (lambda (f) (plist-get f :required)) (plist-get form :fields))
             (and (string-match-p office-reader-photo--form-ids id)
                  (not (member id office-reader-photo--bare-ids)))))))

(defun office-reader-photo--run-engine-command (id)
  "Run engine command ID: open a form for the values it needs, else run it."
  (let* ((schema (office-reader-photo--schema id))
         (label (or (alist-get 'label (gethash id (office-reader-commands--engine-index 'photo))) id)))
    (when (and buffer-read-only (office-reader-commands--mutating-p 'photo id))
      (user-error "%s: read-only image; press C-x C-q to edit" id))
    (if (office-reader-photo--form-wanted-p id schema)
        (office-reader-results-open-form
         'photo id nil label (office-reader-photo-params-form-schema schema)
         (office-reader-photo-params-defaults schema))
      (condition-case err
          (office-reader-execute id nil)
        (user-error
         (if-let* ((asked (office-reader-params-require-missing schema (cadr err))))
             (office-reader-results-open-form 'photo id nil label asked)
           (signal (car err) (cdr err))))))))

(defun office-reader-photo--install-overrides ()
  "Route every engine command of the photo map through `office-reader-photo--run-engine-command'."
  (let ((table (office-reader-commands-table 'photo)))
    (dolist (entry (plist-get table :entries))
      (let ((id (plist-get entry :id)))
        (unless (or (string-prefix-p "ui." id)
                    (alist-get id (alist-get 'photo office-reader-engine-overrides) nil nil #'equal))
          (setf (alist-get id (alist-get 'photo office-reader-engine-overrides) nil nil #'equal)
                (let ((id id))
                  (lambda () (interactive) (office-reader-photo--run-engine-command id)))))))
    (setf (alist-get "file.revert" (alist-get 'photo office-reader-engine-overrides) nil nil #'equal)
          #'office-reader-photo-revert
          (alist-get "file.close" (alist-get 'photo office-reader-engine-overrides) nil nil #'equal)
          #'kill-current-buffer)))

;;;; Loading

(defun office-reader-photo--load ()
  "Open the visited image and show it."
  (let ((file (buffer-file-name)))
    (unless (and file (file-exists-p file))
      (user-error "Buffer is not visiting an existing file"))
    (setq office-reader--doc (office-reader-photo-dyn-open (file-truename file))
          office-reader--cache (office-reader--cache-create)
          office-reader--edit-state nil
          office-reader--selection-rects nil
          office-reader-photo--crop nil
          office-reader-photo--thumbs (make-hash-table :test #'equal)
          office-reader-photo--center nil
          office-reader-photo--fit (if (eq office-reader-photo-initial-fit 'actual) nil
                                     office-reader-photo-initial-fit)
          office-reader-photo--zoom 1.0
          office-reader--page-count 1)
    (setq buffer-read-only t)
    (office-reader-photo--refresh-info)
    (when-let* ((notes (office-reader-photo--json (office-reader-photo-dyn-warnings office-reader--doc))))
      (message "office-reader: %s: %s" (file-name-nondirectory file) (string-join notes "; ")))
    (set-buffer-modified-p nil)
    (office-reader--install-keymap)
    (office-reader-photo--redisplay)
    (office-reader-photo--refresh-panes)))

(defun office-reader-photo--revert-buffer (_ignore-auto noconfirm)
  "Reload the image from disk."
  (when (office-reader--confirm-revert noconfirm)
    (office-reader-photo--load)))

(defun office-reader-photo--after-read-only ()
  "Follow the read-only switch: tools, overlays and panes."
  (when office-reader--doc
    (when buffer-read-only
      (setq office-reader-photo--crop nil))
    (office-reader-photo--redisplay)
    (office-reader-photo--refresh-panes)
    (force-mode-line-update)))

(defun office-reader-photo--dark-changed ()
  "Draw again after the global dark view was switched."
  (setq office-reader-photo--dark (or office-reader--dark-p office-reader-photo-dark))
  (office-reader-photo--redisplay))

(defun office-reader-photo--context-target ()
  "Right-click target at point: `selection' inside the selection bounds, else `canvas'."
  (let* ((event last-input-event)
         (p (and (mouse-event-p event) (ignore-errors (office-reader-photo--point-at event))))
         (b (office-reader-photo--info :selectionBounds)))
    (if (and p b (>= (car p) (nth 0 b)) (< (car p) (+ (nth 0 b) (nth 2 b)))
             (>= (cdr p) (nth 1 b)) (< (cdr p) (+ (nth 1 b) (nth 3 b))))
        'selection
      'canvas)))

;;;; Mode

(defvar-keymap office-reader-photo-view-base-map
  :doc "Bindings of the read-only view that the command map does not give."
  "<wheel-up>" #'office-reader-photo--wheel
  "<wheel-down>" #'office-reader-photo--wheel
  "<wheel-left>" #'office-reader-photo--wheel
  "<wheel-right>" #'office-reader-photo--wheel
  "C-<wheel-up>" #'office-reader-photo--wheel
  "C-<wheel-down>" #'office-reader-photo--wheel
  "S-<wheel-up>" #'office-reader-photo--wheel
  "S-<wheel-down>" #'office-reader-photo--wheel
  "<mouse-4>" #'office-reader-photo--wheel
  "<mouse-5>" #'office-reader-photo--wheel
  "<down-mouse-1>" #'office-reader-photo-mouse-down
  "S-<down-mouse-1>" #'office-reader-photo-mouse-down
  "<mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "<down-mouse-3>" #'office-reader-context-menu
  "<up>" #'office-reader-photo-scroll-line-up
  "<down>" #'office-reader-photo-scroll-line-down
  "<left>" #'office-reader-photo-scroll-left
  "<right>" #'office-reader-photo-scroll-right)

(defvar-keymap office-reader-photo-edit-base-map
  :doc "Bindings of edit mode that the command map does not give."
  :parent office-reader-photo-view-base-map
  "M-<down-mouse-1>" #'office-reader-photo-mouse-down)

(defvar office-reader-photo-mode-map (make-sparse-keymap)
  "Keymap of `office-reader-photo-mode'; the command map fills the others.")

(defvar office-reader-photo-edit-map (make-sparse-keymap)
  "Keymap the user may add to in edit mode.")

(defun office-reader-photo--prepare-keymaps (view edit)
  "Give the command map's VIEW and EDIT keymaps the base bindings as parents."
  (unless (keymap-parent view) (set-keymap-parent view office-reader-photo-view-base-map))
  (unless (keymap-parent edit) (set-keymap-parent edit office-reader-photo-edit-base-map)))

(define-derived-mode office-reader-photo-mode office-reader-mode "Photo"
  "Major mode for images and layered documents (photocraft engine).

Read-only view: zoom, pan, fit and rotate the picture.  \\[office-reader-toggle-read-only]
switches to editing: the tools of the tool strip turn mouse drags into engine commands.

\\{office-reader-photo-mode-map}"
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'photo)))
    (office-reader-photo--prepare-keymaps view edit)
    (setq office-reader-format 'photo
          office-reader--view-map (make-composed-keymap office-reader-photo-mode-map view)
          office-reader--edit-map (make-composed-keymap office-reader-photo-edit-map edit)
          office-reader--view-mode 'photo
          office-reader-photo--dark (or office-reader-photo-dark office-reader--dark-p)
          buffer-undo-list t
          cursor-type nil
          truncate-lines t))
  (setq-local revert-buffer-function #'office-reader-photo--revert-buffer
              office-reader-apply-result-function #'office-reader-photo--apply-result
              mode-line-position '((:eval (office-reader-photo--mode-line)))
              office-reader-context-target-function #'office-reader-photo--context-target)
  (add-hook 'read-only-mode-hook #'office-reader-photo--after-read-only 90 t)
  (add-hook 'window-size-change-functions #'office-reader-photo--window-change nil t)
  (add-hook 'window-buffer-change-functions #'office-reader-photo--window-change nil t)
  (add-hook 'kill-buffer-hook
            (lambda ()
              (require 'office-reader-photo-panes)
              (office-reader-photo-panes-kill (current-buffer)))
            nil t)
  (add-hook 'office-reader-dark-mode-hook #'office-reader-photo--dark-changed nil t)
  (office-reader-require-module 'photo)
  (office-reader-photo--install-overrides)
  (when (buffer-file-name)
    (office-reader-photo--load)))

(defun office-reader-photo-download-module ()
  "Download the prebuilt photo module."
  (interactive)
  (office-reader-download-module 'photo))

(defun office-reader-photo-build-module ()
  "Build the photo module from source."
  (interactive)
  (office-reader-build-module 'photo))

(provide 'office-reader-photo)
;;; office-reader-photo.el ends here
