;;; office-reader-photo-panes.el --- Layers, properties and histogram panes of photo mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Side panes of an image buffer:
;;
;; - Layers: one line per layer, top first, with a thumbnail, the eye, name,
;;   opacity and blend mode.  RET selects, SPC toggles visibility, o sets the
;;   opacity, b the blend mode, r renames, n adds, d deletes, D duplicates and
;;   M-<up> / M-<down> reorder.  A click on the eye toggles it.
;; - Properties: size, mode, resolution, selection, the active layer and the
;;   history steps.
;; - Histogram: the red, green, blue and luminosity histograms of the
;;   flattened image.
;;
;; Every pane acts on its source image buffer through the engine commands of
;; command-map/photo.eld, so edits made here are history steps like any other.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)

(defvar office-reader-photo--source)
(defvar office-reader-photo--layers-buffer)
(defvar office-reader-photo--properties-buffer)
(defvar office-reader-photo--histogram-buffer)
(defvar office-reader-photo--thumbs)
(defvar office-reader-photo--dark)
(defvar office-reader-photo--info)
(declare-function office-reader-photo--layers "office-reader-photo")
(declare-function office-reader-photo--active-layer "office-reader-photo")
(declare-function office-reader-photo--info "office-reader-photo")
(declare-function office-reader-photo--sync "office-reader-photo")
(declare-function office-reader-photo--json "office-reader-photo")
(declare-function office-reader-photo-dyn-layer-thumbnail "office-reader-photo-dyn")
(declare-function office-reader-photo-dyn-histogram "office-reader-photo-dyn")

(defgroup office-reader-photo-panes nil
  "Panes of photo mode."
  :group 'office-reader-photo
  :prefix "office-reader-photo-panes-")

(defcustom office-reader-photo-panes-width 38
  "Width in columns of the side panes."
  :type 'integer)

(defcustom office-reader-photo-panes-thumbnail-size 32
  "Side in pixels of layer thumbnails."
  :type 'integer)

(defconst office-reader-photo-panes--blend-modes
  '("Normal" "Dissolve" "Darken" "Multiply" "ColorBurn" "LinearBurn" "DarkerColor" "Lighten" "Screen"
    "ColorDodge" "LinearDodge" "LighterColor" "Overlay" "SoftLight" "HardLight" "VividLight"
    "LinearLight" "PinLight" "HardMix" "Difference" "Exclusion" "Subtract" "Divide" "Hue"
    "Saturation" "Color" "Luminosity")
  "Blend modes offered by the layers pane.")

;;;; Source helpers

(defun office-reader-photo-panes--source ()
  "The image buffer a pane acts on."
  (let ((buffer (or office-reader-photo--source (current-buffer))))
    (unless (buffer-live-p buffer) (user-error "The image of this pane was closed"))
    buffer))

(defmacro office-reader-photo-panes--in-source (&rest body)
  "Run BODY in the image buffer of the current pane."
  (declare (indent 0))
  `(with-current-buffer (office-reader-photo-panes--source) ,@body))

(defun office-reader-photo-panes--layer-at-point ()
  "Plist of the layer on the current line."
  (let ((id (get-text-property (line-beginning-position) 'office-reader-layer)))
    (unless id (user-error "No layer on this line"))
    (office-reader-photo-panes--in-source
      (or (cl-find id (office-reader-photo--layers) :key (lambda (l) (plist-get l :id)))
          (user-error "The layer is gone")))))

(defun office-reader-photo-panes--run (id &rest params)
  "Run engine command ID with PARAMS in the source image."
  (office-reader-photo-panes--in-source
    (office-reader-execute id params)))

;;;; Layers pane

(defvar-keymap office-reader-photo-layers-mode-map
  :doc "Keymap of the layers pane."
  "RET" #'office-reader-photo-layers-select
  "<mouse-1>" #'office-reader-photo-layers-click
  "SPC" #'office-reader-photo-layers-toggle-visible
  "o" #'office-reader-photo-layers-set-opacity
  "b" #'office-reader-photo-layers-set-blend
  "r" #'office-reader-photo-layers-rename
  "n" #'office-reader-photo-layers-new
  "d" #'office-reader-photo-layers-delete
  "D" #'office-reader-photo-layers-duplicate
  "M-<up>" #'office-reader-photo-layers-raise
  "M-<down>" #'office-reader-photo-layers-lower
  "g" #'office-reader-photo-layers-refresh
  "n" #'office-reader-photo-layers-new
  "q" #'quit-window)

(define-derived-mode office-reader-photo-layers-mode special-mode "Layers"
  "Layers of an image: select, show, hide, rename, reorder, add and delete."
  (setq-local truncate-lines t
              cursor-type nil
              header-line-format " Layers   RET select  SPC eye  o opacity  b blend  r rename  n new  d delete  M-up/down order"))

(defun office-reader-photo-panes--thumbnail (layer)
  "Display string of LAYER's thumbnail, or a blank of the same width."
  (let ((size office-reader-photo-panes-thumbnail-size))
    (if (and (display-images-p) (not noninteractive))
        (let* ((id (plist-get layer :id))
               (key (cons id (office-reader-photo-panes--in-source
                               (list (office-reader-photo--info :revision) office-reader-photo--dark))))
               (png (office-reader-photo-panes--in-source
                      (or (gethash key office-reader-photo--thumbs)
                          (puthash key
                                   (condition-case nil
                                       (office-reader-photo-dyn-layer-thumbnail
                                        office-reader--doc id size office-reader-photo--dark)
                                     (error nil))
                                   office-reader-photo--thumbs)))))
          (if png
              (propertize " " 'display (list 'image :type 'png :data png :ascent 'center))
            "  "))
      "")))

(defun office-reader-photo-layers--line (layer)
  "The text line of LAYER."
  (let* ((visible (plist-get layer :visible))
         (active (plist-get layer :selected))
         (line (concat (office-reader-photo-panes--thumbnail layer)
                       " "
                       (propertize (if visible "◉" "○") 'office-reader-eye t
                                   'mouse-face 'highlight 'help-echo "toggle visibility")
                       " "
                       (propertize (format "%s" (plist-get layer :name))
                                   'face (if active 'bold 'default))
                       (propertize (format "  %d%%" (round (* 100 (or (plist-get layer :opacity) 1))))
                                   'face 'shadow)
                       (unless (equal (plist-get layer :blend) "Normal")
                         (propertize (format " %s" (plist-get layer :blend)) 'face 'shadow))
                       (when (equal (plist-get layer :kind) "Group") " [group]")
                       (when (plist-get layer :hasMask) " [mask]")
                       (when (plist-get layer :clipped) " [clip]"))))
    (propertize (concat line "\n") 'office-reader-layer (plist-get layer :id)
                'line-prefix (if active (propertize "▶ " 'face 'bold) "  "))))

(defun office-reader-photo-panes--draw-layers (source)
  "Redraw the layers pane showing SOURCE's layers."
  (when (buffer-live-p office-reader-photo--layers-buffer)
    (let* ((pane office-reader-photo--layers-buffer)
           (layers (with-current-buffer source (office-reader-photo--layers)))
           (current (with-current-buffer pane
                      (get-text-property (line-beginning-position) 'office-reader-layer))))
      (with-current-buffer pane
        (let ((inhibit-read-only t))
          (setq office-reader-photo--source source)
          (erase-buffer)
          (dolist (layer layers) (insert (with-current-buffer source
                                           (office-reader-photo-layers--line layer))))
          (goto-char (point-min))
          (when current
            (when-let* ((pos (text-property-any (point-min) (point-max) 'office-reader-layer current)))
              (goto-char pos))))))))

(defun office-reader-photo-layers-refresh ()
  "Redraw the layers pane."
  (interactive)
  (office-reader-photo-panes--draw-layers (office-reader-photo-panes--source)))

(defun office-reader-photo-layers-select ()
  "Make the layer on this line the active one."
  (interactive)
  (office-reader-photo-panes--run "layer.select" :layer (plist-get (office-reader-photo-panes--layer-at-point) :id)))

(defun office-reader-photo-layers-click (event)
  "Select the layer clicked, or toggle its visibility when the eye was clicked."
  (interactive "e")
  (let* ((pos (posn-point (event-start event)))
         (eye (and pos (get-text-property pos 'office-reader-eye))))
    (when pos (goto-char pos))
    (if eye
        (office-reader-photo-layers-toggle-visible)
      (office-reader-photo-layers-select))))

(defun office-reader-photo-layers-toggle-visible ()
  "Show or hide the layer on this line."
  (interactive)
  (let ((layer (office-reader-photo-panes--layer-at-point)))
    (office-reader-photo-panes--in-source (office-reader--require-editing))
    (office-reader-photo-panes--run "layer.setProps" :layer (plist-get layer :id)
                                    :visible (if (plist-get layer :visible) :false t))))

(defun office-reader-photo-layers-set-opacity (percent)
  "Set the opacity of the layer on this line to PERCENT."
  (interactive (list (read-number "Opacity (%): "
                                  (round (* 100 (or (plist-get (office-reader-photo-panes--layer-at-point) :opacity) 1))))))
  (unless (<= 0 percent 100) (user-error "Opacity is 0 to 100"))
  (office-reader-photo-panes--run "layer.setProps" :layer (plist-get (office-reader-photo-panes--layer-at-point) :id)
                                  :opacity (/ percent 100.0)))

(defun office-reader-photo-layers-set-blend (mode)
  "Set the blend MODE of the layer on this line."
  (interactive (list (completing-read "Blend mode: " office-reader-photo-panes--blend-modes nil t
                                      (plist-get (office-reader-photo-panes--layer-at-point) :blend))))
  (office-reader-photo-panes--run "layer.setProps" :layer (plist-get (office-reader-photo-panes--layer-at-point) :id)
                                  :blend mode))

(defun office-reader-photo-layers-rename (name)
  "Rename the layer on this line to NAME."
  (interactive (list (read-string "Layer name: " (plist-get (office-reader-photo-panes--layer-at-point) :name))))
  (office-reader-photo-panes--run "layer.renameLayer" :layer (plist-get (office-reader-photo-panes--layer-at-point) :id)
                                  :name name))

(defun office-reader-photo-layers-new ()
  "Add a layer above the active one."
  (interactive)
  (office-reader-photo-panes--run "layer.new.layer"))

(defun office-reader-photo-layers-delete ()
  "Delete the layer on this line."
  (interactive)
  (let ((layer (office-reader-photo-panes--layer-at-point)))
    (when (yes-or-no-p (format "Delete layer %s? " (plist-get layer :name)))
      (office-reader-photo-panes--run "layer.delete" :layer (plist-get layer :id)))))

(defun office-reader-photo-layers-duplicate ()
  "Duplicate the layer on this line."
  (interactive)
  (office-reader-photo-panes--run "layer.duplicate" :layer (plist-get (office-reader-photo-panes--layer-at-point) :id)))

(defun office-reader-photo-panes--move (direction)
  "Move the layer on this line one step DIRECTION (`up' or `down') in the stack."
  (let* ((layer (office-reader-photo-panes--layer-at-point))
         (layers (office-reader-photo-panes--in-source (office-reader-photo--layers)))
         (index (cl-position (plist-get layer :id) layers :key (lambda (l) (plist-get l :id))))
         (other (nth (if (eq direction 'up) (1- index) (1+ index)) layers)))
    (unless (and other (>= (if (eq direction 'up) (1- index) (1+ index)) 0))
      (user-error "The layer is already at the %s" (if (eq direction 'up) "top" "bottom")))
    (office-reader-photo-panes--run "layer.moveTo" :layer (plist-get layer :id)
                                    :target (plist-get other :id)
                                    :position (if (eq direction 'up) "above" "below"))))

(defun office-reader-photo-layers-raise ()
  "Move the layer on this line up the stack."
  (interactive)
  (office-reader-photo-panes--move 'up))

(defun office-reader-photo-layers-lower ()
  "Move the layer on this line down the stack."
  (interactive)
  (office-reader-photo-panes--move 'down))

;;;; Properties pane

(define-derived-mode office-reader-photo-properties-mode special-mode "Properties"
  "Size, mode, selection, active layer and history of an image."
  (setq-local truncate-lines t cursor-type nil))

(defun office-reader-photo-panes--draw-properties (source)
  "Redraw the properties pane for SOURCE."
  (when (buffer-live-p office-reader-photo--properties-buffer)
    (let ((info (with-current-buffer source office-reader-photo--info))
          (layer (with-current-buffer source (office-reader-photo--active-layer)))
          (file (buffer-local-value 'buffer-file-name source)))
      (with-current-buffer office-reader-photo--properties-buffer
        (let ((inhibit-read-only t) (line (line-number-at-pos)))
          (setq office-reader-photo--source source)
          (erase-buffer)
          (cl-flet ((row (label value) (insert (propertize (format "%-12s" label) 'face 'bold)
                                               (format "%s\n" value))))
            (row "File" (if file (abbreviate-file-name file) "(not saved)"))
            (row "Size" (format "%d x %d px" (plist-get info :width) (plist-get info :height)))
            (row "Mode" (format "%s, %s bit" (plist-get info :mode) (plist-get info :depth)))
            (row "Resolution" (format "%s ppi" (plist-get info :resolution)))
            (row "Layers" (length (plist-get info :layers)))
            (row "Selection" (if-let* ((b (plist-get info :selectionBounds)))
                                 (format "%d,%d  %d x %d" (nth 0 b) (nth 1 b) (- (nth 2 b) (nth 0 b)) (- (nth 3 b) (nth 1 b)))
                               "none"))
            (when layer
              (insert "\n" (propertize "Active layer\n" 'face 'underline))
              (row "Name" (plist-get layer :name))
              (row "Kind" (plist-get layer :kind))
              (row "Opacity" (format "%d%%" (round (* 100 (or (plist-get layer :opacity) 1)))))
              (row "Blend" (plist-get layer :blend))
              (row "Bounds" (let ((b (plist-get layer :bounds)))
                              (format "%d,%d  %d x %d" (nth 0 b) (nth 1 b) (- (nth 2 b) (nth 0 b)) (- (nth 3 b) (nth 1 b))))))
            (insert "\n" (propertize "History\n" 'face 'underline))
            (let ((steps (plist-get info :history)))
              (cl-loop for step in steps for i from 1
                       do (insert (format "%s %2d. %s\n"
                                          (if (= i (length steps)) "▶" " ") i step)))))
          (goto-char (point-min))
          (forward-line (1- line)))))))

;;;; Histogram pane

(define-derived-mode office-reader-photo-histogram-mode special-mode "Histogram"
  "Red, green, blue and luminosity histograms of an image."
  (setq-local truncate-lines t cursor-type nil))

(defconst office-reader-photo-panes--bars ["▁" "▂" "▃" "▄" "▅" "▆" "▇" "█"]
  "Bar glyphs by height.")

(defun office-reader-photo-panes--sparkline (bins width)
  "A WIDTH-column bar chart of the 256 counts BINS."
  (let* ((per (/ 256.0 width))
         (sums (cl-loop for col below width
                        collect (cl-loop for i from (floor (* col per)) below (min 256 (ceiling (* (1+ col) per)))
                                         sum (nth i bins))))
         (top (max 1 (apply #'max sums))))
    (mapconcat (lambda (s)
                 (if (zerop s) " "
                   (aref office-reader-photo-panes--bars
                         (min 7 (floor (* 8.0 (/ (sqrt (float s)) (sqrt (float top)))))))))
               sums "")))

(defun office-reader-photo-panes--draw-histogram (source)
  "Redraw the histogram pane for SOURCE."
  (when (buffer-live-p office-reader-photo--histogram-buffer)
    (let* ((data (with-current-buffer source
                   (office-reader-photo--json
                    (office-reader-photo-dyn-histogram office-reader--doc))))
           (width (max 16 (- office-reader-photo-panes-width 2))))
      (with-current-buffer office-reader-photo--histogram-buffer
        (let ((inhibit-read-only t))
          (setq office-reader-photo--source source)
          (erase-buffer)
          (cl-loop for (key label face) in '((:luma "Luminosity" default) (:r "Red" (:foreground "#d33"))
                                              (:g "Green" (:foreground "#3a3")) (:b "Blue" (:foreground "#33d")))
                   do (insert (propertize label 'face 'bold) "\n"
                              (propertize (office-reader-photo-panes--sparkline (plist-get data key) width)
                                          'face face)
                              "\n0" (make-string (- width 4) ?\s) "255\n\n"))
          (goto-char (point-min)))))))

;;;; Panes of an image

(defun office-reader-photo-panes--buffer (source kind mode slot)
  "The pane buffer of KIND (a string) for SOURCE in MODE, kept in SOURCE's variable SLOT."
  (let ((existing (buffer-local-value slot source)))
    (if (buffer-live-p existing)
        existing
      (let ((buffer (generate-new-buffer (format "*Photo %s: %s*" kind (buffer-name source)))))
        (with-current-buffer buffer
          (funcall mode)
          (setq office-reader-photo--source source))
        (with-current-buffer source (set slot buffer))
        (with-current-buffer buffer
          (add-hook 'kill-buffer-hook
                    (lambda ()
                      (when (buffer-live-p source)
                        (with-current-buffer source
                          (when (eq (symbol-value slot) buffer) (set slot nil)))))
                    nil t))
        buffer))))

(defun office-reader-photo-panes-refresh (source)
  "Redraw every open pane of the image buffer SOURCE."
  (with-current-buffer source
    (office-reader-photo-panes--draw-layers source)
    (office-reader-photo-panes--draw-properties source)
    (office-reader-photo-panes--draw-histogram source)))

(defun office-reader-photo-panes-kill (source)
  "Kill the panes of SOURCE."
  (dolist (slot '(office-reader-photo--layers-buffer office-reader-photo--properties-buffer
                  office-reader-photo--histogram-buffer))
    (let ((buffer (buffer-local-value slot source)))
      (when (buffer-live-p buffer)
        (when-let* ((win (get-buffer-window buffer t)))
          (ignore-errors (delete-window win)))
        (kill-buffer buffer)))))

(defun office-reader-photo-panes--show (buffer side slot)
  "Show BUFFER in a window on SIDE of the frame."
  (display-buffer-in-side-window
   buffer `((side . ,side) (slot . ,slot) (window-width . ,office-reader-photo-panes-width)
            (window-height . 0.3) (preserve-size . (t . nil)))))

(defun office-reader-photo-panes-layers ()
  "Show the layers pane of the current image, or hide it when it shows."
  (let* ((source (current-buffer))
         (buffer (office-reader-photo-panes--buffer source "Layers" #'office-reader-photo-layers-mode
                                                    'office-reader-photo--layers-buffer)))
    (if-let* ((win (get-buffer-window buffer t)))
        (delete-window win)
      (office-reader-photo-panes--draw-layers source)
      (office-reader-photo-panes--show buffer 'right 0))))

(defun office-reader-photo-panes-properties ()
  "Show the properties pane of the current image, or hide it when it shows."
  (let* ((source (current-buffer))
         (buffer (office-reader-photo-panes--buffer source "Properties" #'office-reader-photo-properties-mode
                                                    'office-reader-photo--properties-buffer)))
    (if-let* ((win (get-buffer-window buffer t)))
        (delete-window win)
      (office-reader-photo-panes--draw-properties source)
      (office-reader-photo-panes--show buffer 'right 1))))

(defun office-reader-photo-panes-histogram ()
  "Show the histogram pane of the current image, or hide it when it shows."
  (let* ((source (current-buffer))
         (buffer (office-reader-photo-panes--buffer source "Histogram" #'office-reader-photo-histogram-mode
                                                    'office-reader-photo--histogram-buffer)))
    (if-let* ((win (get-buffer-window buffer t)))
        (delete-window win)
      (office-reader-photo-panes--draw-histogram source)
      (office-reader-photo-panes--show buffer 'right 2))))

(defun office-reader-photo-panes-show-layout ()
  "Show the layers, properties and histogram panes of the current image on the right."
  (let ((source (current-buffer)))
    (dolist (spec '(("Layers" office-reader-photo-layers-mode office-reader-photo--layers-buffer 0
                     office-reader-photo-panes--draw-layers)
                    ("Properties" office-reader-photo-properties-mode office-reader-photo--properties-buffer 1
                     office-reader-photo-panes--draw-properties)
                    ("Histogram" office-reader-photo-histogram-mode office-reader-photo--histogram-buffer 2
                     office-reader-photo-panes--draw-histogram)))
      (pcase-let ((`(,kind ,mode ,slot ,order ,draw) spec))
        (let ((buffer (office-reader-photo-panes--buffer source kind mode slot)))
          (funcall draw source)
          (office-reader-photo-panes--show buffer 'right order))))
    (office-reader-photo--sync)))

(provide 'office-reader-photo-panes)
;;; office-reader-photo-panes.el ends here
