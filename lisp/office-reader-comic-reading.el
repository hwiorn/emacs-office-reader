;;; office-reader-comic-reading.el --- Comic reading tools  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; What `office-reader-comic-mode' offers while reading besides paging: the
;; continuous vertical (webtoon) scroll, the magnifier, auto-scroll, image
;; adjustment (brightness, contrast, gamma), the thumbnails panel, full screen
;; and the tool strip switch.
;;
;; The continuous scroll fills the buffer with one line per page.  A line
;; shows a placeholder of the page's size until the page is near the window,
;; then its image; the window's pixel offset into the strip
;; (`office-reader-comic--scroll-y') is the single source of where the reader
;; is, and the page shown is the one at that offset.

;;; Code:

(require 'cl-lib)
(require 'svg)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-comic)

(declare-function office-reader-comic-dyn-page-size "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-region "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-thumbnail "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-set-adjust "office-reader-comic-dyn")
(declare-function office-reader-dialog-open "office-reader-dialog")
(declare-function office-reader-comic-move-page "office-reader-comic-edit")

(defcustom office-reader-comic-auto-scroll-pixels 3
  "Pixels auto-scroll moves the page every 0.04 seconds."
  :type 'integer :group 'office-reader-comic)

(defcustom office-reader-comic-thumbnail-edge 140
  "Longest side in pixels of a thumbnail."
  :type 'integer :group 'office-reader-comic)

;;;; Continuous (webtoon) scroll

(defvar-local office-reader-comic--page-tops nil
  "Vector of the pixel offset of every page in the strip, then the strip's height.")
(defvar-local office-reader-comic--scroll-y 0 "Pixel offset of the window's top edge in the strip.")
(defvar-local office-reader-comic--materialized nil "Pages of the strip that show an image.")

(defun office-reader-comic--page-pixels (page scale rotation)
  "Size (WIDTH . HEIGHT) in pixels PAGE takes at SCALE and ROTATION."
  (let* ((size (office-reader-comic-dyn-page-size office-reader--doc page))
         (turned (memq rotation '(90 270))))
    (cons (max 1 (round (* scale (if turned (cdr size) (car size)))))
          (max 1 (round (* scale (if turned (car size) (cdr size))))))))

(defun office-reader-comic--page-position (page)
  "Buffer position of PAGE's line in the strip."
  (1+ (* 2 page)))

(defun office-reader-comic--page-at (y)
  "Page whose strip lines cover pixel offset Y."
  (let ((tops office-reader-comic--page-tops)
        (lo 0)
        (hi (1- (1- (length office-reader-comic--page-tops)))))
    (while (< lo hi)
      (let ((mid (/ (+ lo hi 1) 2)))
        (if (<= (aref tops mid) y) (setq lo mid) (setq hi (1- mid)))))
    lo))

(defun office-reader-comic--build-strip (scale rotation)
  "Fill the buffer with a placeholder line per page at SCALE and ROTATION."
  (let ((inhibit-read-only t)
        (modified (buffer-modified-p))
        (top 0)
        (tops nil))
    (office-reader--clear-window-overlays)
    (erase-buffer)
    (dotimes (page (office-reader-comic-page-count))
      (let ((size (office-reader-comic--page-pixels page scale rotation)))
        (push top tops)
        (insert (propertize " " 'display `(space :width (,(car size)) :height (,(cdr size)))
                            'office-reader-comic-page page)
                "\n")
        (cl-incf top (cdr size))))
    (push top tops)
    (add-text-properties (point-min) (point-max) '(read-only t))
    (set-buffer-modified-p modified)
    (setq office-reader-comic--page-tops (vconcat (nreverse tops))
          office-reader-comic--materialized nil)))

(defun office-reader-comic--set-line-display (page display prefix)
  "Give PAGE's strip line DISPLAY and the centering line PREFIX."
  (let ((inhibit-read-only t)
        (modified (buffer-modified-p))
        (start (office-reader-comic--page-position page)))
    (save-excursion
      (put-text-property start (1+ start) 'display display)
      (put-text-property start (+ start 2) 'line-prefix prefix))
    (set-buffer-modified-p modified)))

(defun office-reader-comic--materialize (win)
  "Show the images of the pages near WIN's window and placeholders elsewhere."
  (let* ((scale (office-reader-current-scale win))
         (rotation (office-reader-current-rotation win))
         (backing (office-reader--backing-scale win))
         (height (window-body-height win t))
         (width (window-body-width win t))
         (last (1- (office-reader-comic-page-count)))
         (first-page (max 0 (1- (office-reader-comic--page-at office-reader-comic--scroll-y))))
         (last-page (min last (1+ (office-reader-comic--page-at
                                   (+ office-reader-comic--scroll-y height)))))
         (want (number-sequence first-page last-page)))
    (dolist (page (cl-set-difference office-reader-comic--materialized want))
      (when (or (< page (1- first-page)) (> page (1+ last-page)))
        (let ((size (office-reader-comic--page-pixels page scale rotation)))
          (office-reader-comic--set-line-display
           page `(space :width (,(car size)) :height (,(cdr size))) nil)
          (setq office-reader-comic--materialized (delq page office-reader-comic--materialized)))))
    (dolist (page want)
      (unless (memq page office-reader-comic--materialized)
        (let* ((data (office-reader--render-data page scale rotation office-reader--dark-p backing))
               (size (office-reader-comic--page-pixels page scale rotation))
               (pad (max 0 (/ (- width (car size)) 2))))
          (office-reader-comic--set-line-display
           page (create-image (cdr data) 'png t :scale (/ 1.0 backing))
           (and office-reader-center-page (> pad 0)
                (propertize " " 'display `(space :width (,pad)))))
          (push page office-reader-comic--materialized))))))

(defun office-reader-comic--scroll-to-y (win y)
  "Scroll WIN to pixel offset Y of the strip (clamped); update the page shown."
  (let* ((tops office-reader-comic--page-tops)
         (limit (max 0 (- (aref tops (1- (length tops))) (window-body-height win t))))
         (y (max 0 (min y limit)))
         (page (office-reader-comic--page-at y)))
    (setq office-reader-comic--scroll-y y)
    (set-window-start win (office-reader-comic--page-position page))
    (set-window-vscroll win (- y (aref tops page)) t)
    (office-reader--set-page page win)
    (office-reader-comic--materialize win)
    (force-mode-line-update)
    y))

(defun office-reader-comic--scroll-display (win)
  "Draw the continuous scroll in WIN, at the top of the current page."
  (office-reader-comic--apply-fit)
  (let* ((scale (office-reader-current-scale win))
         (rotation (office-reader-current-rotation win))
         (key (list (/ (round (* scale 100.0)) 100.0) rotation office-reader--dark-p
                    (office-reader-comic-page-count) (window-body-width win t))))
    (unless (equal key office-reader-comic--strip-key)
      (office-reader-comic--build-strip scale rotation)
      (setq office-reader-comic--strip-key key))
    (office-reader-comic--scroll-to-y
     win (aref office-reader-comic--page-tops (office-reader-current-page win)))))

(defun office-reader-comic--scroll-pixels (delta)
  "Scroll the continuous layout DELTA pixels; return non-nil when it moved."
  (let ((before office-reader-comic--scroll-y))
    (office-reader-comic--scroll-to-y (selected-window) (+ before delta))
    (/= before office-reader-comic--scroll-y)))

(defun office-reader-comic--scroll-window (direction)
  "Scroll the continuous layout a window's height in DIRECTION (1 or -1)."
  (office-reader-comic--scroll-pixels
   (* direction (max 40 (- (window-body-height nil t) 40)))))

(defun office-reader-comic--scroll-sync (win _start)
  "Follow the window when the user scrolled it: keep the page and images current."
  (when (and (eq office-reader-comic--layout 'scroll) office-reader-comic--page-tops
             (eq (window-buffer win) (current-buffer)))
    (let* ((start (window-start win))
           (page (min (max 0 (/ (1- start) 2)) (1- (office-reader-comic-page-count))))
           (y (+ (aref office-reader-comic--page-tops page) (window-vscroll win t))))
      (unless (= y office-reader-comic--scroll-y)
        (setq office-reader-comic--scroll-y y)
        (office-reader--set-page (office-reader-comic--page-at y) win)
        (office-reader-comic--materialize win)))))

;;;; Auto-scroll

(defvar-local office-reader-comic--auto-scroll nil
  "Cons of direction (1 or -1) and the timer of the running auto-scroll.")

(defun office-reader-comic--stop-auto-scroll ()
  "Stop auto-scrolling."
  (when office-reader-comic--auto-scroll
    (cancel-timer (cdr office-reader-comic--auto-scroll))
    (setq office-reader-comic--auto-scroll nil)))

(defun office-reader-comic--auto-scroll-tick (buffer)
  "Move BUFFER's window one auto-scroll step."
  (if (not (buffer-live-p buffer))
      nil
    (with-current-buffer buffer
      (when-let* ((state office-reader-comic--auto-scroll)
                  (direction (car state))
                  (win (get-buffer-window buffer)))
        (with-selected-window win
          (let ((delta (* direction office-reader-comic-auto-scroll-pixels)))
            (cond
             ((eq office-reader-comic--layout 'scroll)
              (unless (office-reader-comic--scroll-pixels delta)
                (office-reader-comic--stop-auto-scroll)
                (message "End of the comic")))
             ((/= (set-window-vscroll nil (max 0 (+ (window-vscroll nil t) delta)) t)
                  (window-vscroll nil t)))
             (t
              (let ((view (office-reader-current-page)))
                (if (or (and (> direction 0) (>= view (1- office-reader--page-count)))
                        (and (< direction 0) (= view 0)))
                    (progn (office-reader-comic--stop-auto-scroll) (message "End of the comic"))
                  (office-reader-goto-page (+ 1 view direction))
                  (when (< direction 0)
                    (set-window-vscroll nil 100000 t))))))))))))

(defun office-reader-comic--start-auto-scroll (direction)
  "Auto-scroll in DIRECTION (1 down, -1 up), or stop when already going that way."
  (let ((running (and office-reader-comic--auto-scroll (car office-reader-comic--auto-scroll))))
    (office-reader-comic--stop-auto-scroll)
    (unless (eql running direction)
      (setq office-reader-comic--auto-scroll
            (cons direction (run-with-timer 0.04 0.04 #'office-reader-comic--auto-scroll-tick
                                            (current-buffer))))
      (add-hook 'kill-buffer-hook #'office-reader-comic--stop-auto-scroll nil t))))

(defun office-reader-comic-auto-scroll ()
  "Toggle scrolling forward by itself."
  (interactive)
  (office-reader--require-doc)
  (office-reader-comic--start-auto-scroll 1)
  (message "Auto-scroll: %s" (if office-reader-comic--auto-scroll "forward" "off")))

(defun office-reader-comic-auto-scroll-backward ()
  "Toggle scrolling backward by itself."
  (interactive)
  (office-reader--require-doc)
  (office-reader-comic--start-auto-scroll -1)
  (message "Auto-scroll: %s" (if office-reader-comic--auto-scroll "backward" "off")))

;;;; Magnifier

(defvar-local office-reader-comic--magnifier nil
  "Plist (:on BOOL :size PIXELS :zoom FACTOR :at (X . Y)) of the magnifier.")

(defconst office-reader-comic--magnifier-defaults '(:size 200 :zoom 2.0)
  "Lens size in pixels and magnification the magnifier starts with.")

(defun office-reader-comic--magnifier-get (key)
  "Setting KEY of the magnifier."
  (or (plist-get office-reader-comic--magnifier key)
      (plist-get office-reader-comic--magnifier-defaults key)))

(defun office-reader-comic--lens-svg (base base-size lens lens-size at)
  "SVG image of the page picture BASE (PNG, BASE-SIZE pixels) with a lens.
LENS is PNG data of LENS-SIZE square pixels, drawn as a circle on AT."
  (let* ((svg (svg-create (car base-size) (cdr base-size)))
         (r (/ lens-size 2.0))
         (cx (car at)) (cy (cdr at)))
    (svg-embed svg base "image/png" t :x 0 :y 0 :width (car base-size) :height (cdr base-size))
    (svg-circle (svg-clip-path svg :id "lens") cx cy r)
    (svg-embed svg lens "image/png" t :x (- cx r) :y (- cy r) :width lens-size :height lens-size
               :clip-path "url(#lens)")
    (svg-circle svg cx cy r :fill "none" :stroke "#1a73e8" :stroke-width 3)
    (svg-image svg)))

(defun office-reader-comic--magnify-at (x y &optional win)
  "Draw the lens centred on pixel X Y of the page image shown in WIN."
  (let* ((win (or win (selected-window)))
         (view (office-reader-current-page win))
         (pages (office-reader-comic--view-pages view))
         (scale (office-reader-current-scale win))
         (rotation (office-reader-current-rotation win))
         (backing (office-reader--backing-scale win))
         (size (office-reader-comic--magnifier-get :size))
         (zoom (office-reader-comic--magnifier-get :zoom))
         (px (* size backing))
         (base (office-reader--render-data view scale rotation office-reader--dark-p backing))
         (base-size (office-reader--png-size (cdr base)))
         (lens (office-reader-comic-dyn-region
                office-reader--doc pages (* scale backing zoom) rotation office-reader--dark-p
                (- (* x backing zoom) (/ px 2.0)) (- (* y backing zoom) (/ px 2.0)) px px))
         (ov (office-reader--window-overlay win))
         (img (office-reader-comic--lens-svg
               (cdr base) base-size lens (round px)
               (cons (* x backing) (* y backing)))))
    (setq office-reader-comic--magnifier
          (plist-put office-reader-comic--magnifier :at (cons x y)))
    (overlay-put ov 'display (append img (list :scale (/ 1.0 backing))))))

(defun office-reader-comic--draw-magnifier (win)
  "Draw the lens again after the page was redrawn in WIN."
  (when-let* (((plist-get office-reader-comic--magnifier :on))
              (at (plist-get office-reader-comic--magnifier :at)))
    (office-reader-comic--magnify-at (car at) (cdr at) win)))

(defun office-reader-comic-magnifier-move (event)
  "Move the lens to the mouse position of EVENT."
  (interactive "e")
  (when (and (plist-get office-reader-comic--magnifier :on)
             (not (eq office-reader-comic--layout 'scroll)))
    (let* ((posn (event-start event))
           (xy (posn-object-x-y posn)))
      (when (and xy (posn-image posn))
        (office-reader-comic--magnify-at (car xy) (cdr xy) (posn-window posn))))))

(defun office-reader-comic-magnifier ()
  "Toggle the magnifier: a lens that follows the mouse."
  (interactive)
  (office-reader--require-doc)
  (when (eq office-reader-comic--layout 'scroll)
    (user-error "The magnifier works on single and double pages"))
  (let ((on (not (plist-get office-reader-comic--magnifier :on))))
    (setq office-reader-comic--magnifier (plist-put office-reader-comic--magnifier :on on))
    (setq track-mouse (and on t))
    (unless on
      (setq office-reader-comic--magnifier (plist-put office-reader-comic--magnifier :at nil))
      (office-reader--redisplay))
    (message "Magnifier: %s" (if on "on (move the mouse; [ ] size, * _ zoom, / reset)" "off"))))

(defun office-reader-comic--magnifier-set (key value low high)
  "Set magnifier KEY to VALUE clamped to LOW..HIGH and redraw the lens."
  (setq office-reader-comic--magnifier
        (plist-put office-reader-comic--magnifier key (max low (min high value))))
  (office-reader-comic--draw-magnifier (selected-window))
  (message "Magnifier %s: %s" (substring (symbol-name key) 1)
           (office-reader-comic--magnifier-get key)))

(defun office-reader-comic-magnifier-size-up () "Make the lens bigger." (interactive)
       (office-reader-comic--magnifier-set :size (round (* 1.25 (office-reader-comic--magnifier-get :size))) 80 800))
(defun office-reader-comic-magnifier-size-down () "Make the lens smaller." (interactive)
       (office-reader-comic--magnifier-set :size (round (/ (office-reader-comic--magnifier-get :size) 1.25)) 80 800))
(defun office-reader-comic-magnifier-zoom-in () "Magnify more." (interactive)
       (office-reader-comic--magnifier-set :zoom (* 1.25 (office-reader-comic--magnifier-get :zoom)) 1.25 10.0))
(defun office-reader-comic-magnifier-zoom-out () "Magnify less." (interactive)
       (office-reader-comic--magnifier-set :zoom (/ (office-reader-comic--magnifier-get :zoom) 1.25) 1.25 10.0))
(defun office-reader-comic-magnifier-reset () "Reset the lens size and magnification." (interactive)
       (setq office-reader-comic--magnifier
             (plist-put (plist-put office-reader-comic--magnifier :size nil) :zoom nil))
       (office-reader-comic--draw-magnifier (selected-window))
       (message "Magnifier reset"))

;;;; Image adjustment

(defvar-local office-reader-comic--adjust '(0.0 1.0 1.0)
  "Brightness (-1..1), contrast (0..4) and gamma (0.1..5) applied to every page.")

(defun office-reader-comic--apply-adjust (&optional values)
  "Apply VALUES (BRIGHTNESS CONTRAST GAMMA), default the current ones, and redraw."
  (when values (setq office-reader-comic--adjust values))
  (apply #'office-reader-comic-dyn-set-adjust office-reader--doc
         (mapcar #'float office-reader-comic--adjust))
  (office-reader--cache-clear office-reader--cache)
  (setq office-reader-comic--strip-key nil)
  (office-reader-comic--show))

(defun office-reader-comic--reading-position ()
  "Reading settings kept with the position."
  (list :adjust office-reader-comic--adjust))

(defun office-reader-comic--restore-reading (position)
  "Apply the reading settings of POSITION."
  (when-let* ((adjust (plist-get position :adjust)))
    (unless (equal (mapcar #'float adjust) (mapcar #'float office-reader-comic--adjust))
      (office-reader-comic--apply-adjust adjust))))

(defun office-reader-comic-adjust-image ()
  "Ask for brightness, contrast and gamma and preview them on the page."
  (interactive)
  (office-reader--require-doc)
  (let ((before office-reader-comic--adjust))
    (office-reader-dialog-open
     "Adjust image"
     '(:fields ((:name "Brightness" :type number) (:name "Contrast" :type number)
                (:name "Gamma" :type number))
       :note "Brightness -1 to 1 (0 keeps it), contrast 0 to 4 (1 keeps it), gamma 0.1 to 5 (1 keeps it).")
     :defaults (list :Brightness (nth 0 before) :Contrast (nth 1 before) :Gamma (nth 2 before))
     :preview (list :apply #'office-reader-comic--apply-params
                    :undo (lambda () (office-reader-comic--apply-adjust before)))
     :on-ok #'office-reader-comic--apply-params)))

(defun office-reader-comic--apply-params (params)
  "Apply the dialog PARAMS plist as the image adjustment."
  (office-reader-comic--apply-adjust
   (list (float (or (plist-get params :Brightness) 0.0))
         (float (or (plist-get params :Contrast) 1.0))
         (float (or (plist-get params :Gamma) 1.0)))))

(defun office-reader-comic-adjust-reset ()
  "Remove the brightness, contrast and gamma adjustment."
  (interactive)
  (office-reader--require-doc)
  (office-reader-comic--apply-adjust (list 0.0 1.0 1.0))
  (message "Image adjustment reset"))

(defun office-reader-comic-invert-pages ()
  "Toggle inverted (dark) pages."
  (interactive)
  (office-reader-dark-mode 'toggle))

;;;; Thumbnails

(defvar-local office-reader-comic-thumbnails--source nil "Comic buffer a thumbnails buffer lists.")

(defun office-reader-comic-thumbnails--page-at (&optional pos)
  "0-based page of the thumbnail at POS (default point)."
  (or (get-text-property (or pos (point)) 'office-reader-page)
      (and (> (or pos (point)) (point-min))
           (get-text-property (1- (or pos (point))) 'office-reader-page))
      (user-error "No thumbnail here")))

(defun office-reader-comic-thumbnails-visit ()
  "Show the page of the thumbnail at point."
  (interactive)
  (let ((page (office-reader-comic-thumbnails--page-at))
        (source office-reader-comic-thumbnails--source))
    (unless (buffer-live-p source) (user-error "The comic is closed"))
    (let ((win (or (get-buffer-window source) (display-buffer source))))
      (with-selected-window win
        (office-reader-comic-goto-page (1+ page)))
      (select-window win))))

(defun office-reader-comic-thumbnails-mouse-visit (event)
  "Show the page of the thumbnail EVENT clicked."
  (interactive "e")
  (mouse-set-point event)
  (office-reader-comic-thumbnails-visit))

(defun office-reader-comic-thumbnails-next ()
  "Move to the next thumbnail."
  (interactive)
  (let ((next (next-single-property-change (point) 'office-reader-page)))
    (when next
      (goto-char next)
      (unless (get-text-property (point) 'office-reader-page)
        (when-let* ((more (next-single-property-change (point) 'office-reader-page)))
          (goto-char more))))))

(defun office-reader-comic-thumbnails-previous ()
  "Move to the previous thumbnail."
  (interactive)
  (let ((page (office-reader-comic-thumbnails--page-at)))
    (when (> page 0)
      (goto-char (point-min))
      (while (not (eq (get-text-property (point) 'office-reader-page) (1- page)))
        (goto-char (next-single-property-change (point) 'office-reader-page nil (point-max)))))))

(defun office-reader-comic-thumbnails-drag (event)
  "Move the page of the thumbnail where EVENT's drag started to where it ended."
  (interactive "e")
  (let* ((from (office-reader-comic-thumbnails--page-at (posn-point (event-start event))))
         (to (office-reader-comic-thumbnails--page-at (posn-point (event-end event)))))
    (office-reader-comic-thumbnails--move from to)))

(defun office-reader-comic-thumbnails--move (from to)
  "Move page FROM (0-based) to place TO in the source comic; redraw the panel."
  (let ((source office-reader-comic-thumbnails--source))
    (unless (buffer-live-p source) (user-error "The comic is closed"))
    (unless (= from to)
      (with-current-buffer source
        (office-reader--require-editing)
        (office-reader-comic-move-page from to)))
    (office-reader-comic-thumbnails--draw to)))

(defun office-reader-comic-thumbnails-move-up ()
  "Move the page at point one place earlier."
  (interactive)
  (let ((page (office-reader-comic-thumbnails--page-at)))
    (when (> page 0) (office-reader-comic-thumbnails--move page (1- page)))))

(defun office-reader-comic-thumbnails-move-down ()
  "Move the page at point one place later."
  (interactive)
  (let ((page (office-reader-comic-thumbnails--page-at)))
    (when (< (1+ page) (with-current-buffer office-reader-comic-thumbnails--source
                         (office-reader-comic-page-count)))
      (office-reader-comic-thumbnails--move page (1+ page)))))

(defvar-keymap office-reader-comic-thumbnails-mode-map
  :doc "Keys of the comic thumbnails panel."
  "RET" #'office-reader-comic-thumbnails-visit
  "<mouse-1>" #'office-reader-comic-thumbnails-mouse-visit
  "<drag-mouse-1>" #'office-reader-comic-thumbnails-drag
  "n" #'office-reader-comic-thumbnails-next
  "<right>" #'office-reader-comic-thumbnails-next
  "p" #'office-reader-comic-thumbnails-previous
  "<left>" #'office-reader-comic-thumbnails-previous
  "M-<up>" #'office-reader-comic-thumbnails-move-up
  "M-<left>" #'office-reader-comic-thumbnails-move-up
  "M-<down>" #'office-reader-comic-thumbnails-move-down
  "M-<right>" #'office-reader-comic-thumbnails-move-down
  "q" #'quit-window)

(define-derived-mode office-reader-comic-thumbnails-mode special-mode "Comic-Pages"
  "Thumbnails of a comic's pages.
Click or RET shows one; in edit mode a drag reorders.")

(defun office-reader-comic-thumbnails--draw (&optional select)
  "Fill the panel of the current thumbnails buffer; leave point on page SELECT."
  (let* ((source office-reader-comic-thumbnails--source)
         (images (office-reader--can-display-images-p))
         (inhibit-read-only t)
         (current (with-current-buffer source (1- (office-reader-comic-current-page-number))))
         (select (or select current)))
    (erase-buffer)
    (dotimes (page (with-current-buffer source (office-reader-comic-page-count)))
      (let ((start (point)))
        (if images
            (insert-image (create-image
                           (with-current-buffer source
                             (office-reader-comic-dyn-thumbnail office-reader--doc page
                                                                office-reader-comic-thumbnail-edge))
                           'png t :margin 3)
                          (format "[%d]" (1+ page)))
          (insert (format "[%d]" (1+ page))))
        (add-text-properties start (point)
                             (list 'office-reader-page page 'mouse-face 'highlight
                                   'help-echo (format "Page %d" (1+ page))))
        (when (= page current)
          (add-face-text-property start (point) 'match))
        (insert " ")))
    (goto-char (point-min))
    (while (and (not (eq (get-text-property (point) 'office-reader-page) select))
                (< (point) (point-max)))
      (goto-char (or (next-single-property-change (point) 'office-reader-page) (point-max))))))

(defun office-reader-comic-thumbnails ()
  "Show the pages of the comic as clickable thumbnails."
  (interactive)
  (office-reader--require-doc)
  (let ((source (current-buffer))
        (buf (get-buffer-create (format "*Pages of %s*" (buffer-name)))))
    (with-current-buffer buf
      (office-reader-comic-thumbnails-mode)
      (setq office-reader-comic-thumbnails--source source)
      (setq-local truncate-lines nil)
      (office-reader-comic-thumbnails--draw))
    (pop-to-buffer buf)
    buf))

;;;; Full screen and tool strip

(defun office-reader-comic-fullscreen ()
  "Toggle full screen for the frame."
  (interactive)
  (let ((on (not (eq (frame-parameter nil 'fullscreen) 'fullboth))))
    (set-frame-parameter nil 'fullscreen (and on 'fullboth))
    (message "Full screen: %s" (if on "on" "off"))))

(defun office-reader-comic-toggle-toolbar ()
  "Show or hide the tool strip."
  (interactive)
  (setq-local office-reader-tool-strip (not office-reader-tool-strip))
  (force-mode-line-update)
  (message "Tool strip: %s" (if office-reader-tool-strip "shown" "hidden")))

(defun office-reader-comic-quit-window ()
  "Stop auto-scroll and leave the comic's window."
  (interactive)
  (office-reader-comic--stop-auto-scroll)
  (quit-window))

(add-hook 'office-reader-comic-mode-hook
          (lambda () (add-hook 'window-scroll-functions #'office-reader-comic--scroll-sync nil t)))

(provide 'office-reader-comic-reading)
;;; office-reader-comic-reading.el ends here
