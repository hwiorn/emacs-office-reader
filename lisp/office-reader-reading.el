;;; office-reader-reading.el --- Multi-pane, continuous scroll, auto-trim, reflow, chapters, Zen -*- lexical-binding: t; -*-

;; Copyright (C) 2026  emacs-office-reader contributors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Cross-format reading enhancements shared by all paged and book modes:
;; - Multi-pane layout (1, 2, 3, or 4 pages side by side)
;; - Continuous / infinite vertical scroll strip across pages
;; - Auto-fit window-resize tracking (`fit-width', `fit-height', `fit-page')
;; - Pure-Elisp PNG auto margin trimming (`office-reader-auto-trim-mode')
;; - EPUB-like PDF/document reflow reading mode (`office-reader-pdf-reflow-mode')
;; - Unified chapter/section/slide navigation (`office-reader-next-chapter',
;;   `office-reader-previous-chapter')
;; - Built-in distraction-free Zen mode (`office-reader-zen-mode') with
;;   automatic `writeroom-mode' compatibility.

;;; Code:

(require 'cl-lib)
(require 'svg)

(defvar office-reader-format)
(defvar office-reader--doc)
(defvar office-reader--view-mode)
(defvar office-reader--dark-p)
(defvar office-reader-center-page)
(defvar office-reader-display-function)
(defvar office-reader-tool-strip)
(defvar office-reader--fit-mode)

(declare-function office-reader--require-doc "office-reader-core")
(declare-function office-reader-page-count "office-reader-core")
(declare-function office-reader-current-page "office-reader-core")
(declare-function office-reader-current-scale "office-reader-core")
(declare-function office-reader-current-rotation "office-reader-core")
(declare-function office-reader--backing-scale "office-reader-core")
(declare-function office-reader--render-data "office-reader-core")
(declare-function office-reader--image-spec "office-reader-core")
(declare-function office-reader--png-size "office-reader-core")
(declare-function office-reader--window-overlay "office-reader-core")
(declare-function office-reader--clear-window-overlays "office-reader-core")
(declare-function office-reader--show-placeholder "office-reader-core")
(declare-function office-reader--center-overlay "office-reader-core")
(declare-function office-reader--redisplay "office-reader-core")
(declare-function office-reader--display-image "office-reader-core")
(declare-function office-reader--compute-fit-scale "office-reader-core")
(declare-function office-reader-set-scale "office-reader-core")
(declare-function office-reader-goto-page "office-reader-core")
(declare-function office-reader-page-next "office-reader-core")
(declare-function office-reader-page-previous "office-reader-core")
(declare-function office-reader-backend-outline "office-reader-core")
(declare-function office-reader-backend-text "office-reader-core")
(declare-function office-reader-pdf-dyn-page-text "office-reader-pdf")
(declare-function office-reader-epub-columns "office-reader-epub-layout")
(declare-function office-reader-epub-next-chapter "office-reader-epub")
(declare-function office-reader-epub-previous-chapter "office-reader-epub")
(defvar office-reader-epub--columns)

;;;; Customization

(defcustom office-reader-max-columns 6
  "Maximum number of side-by-side panes allowed in multi-pane layout."
  :type 'natnum
  :group 'office-reader)

(defcustom office-reader-continuous-rows 4
  "Number of page rows rendered at once in `office-reader-continuous-mode'."
  :type 'natnum
  :group 'office-reader)

(defcustom office-reader-pane-gap 12
  "Horizontal and vertical pixel gap between pages in multi-pane/continuous view."
  :type 'natnum
  :group 'office-reader)

(defcustom office-reader-trim-tolerance 18
  "Per-channel color difference from border background considered margin (0..255)."
  :type 'natnum
  :group 'office-reader)

(defcustom office-reader-trim-padding 0.02
  "Fractional padding kept around trimmed page content (0.02 = 2%)."
  :type 'number
  :group 'office-reader)

(defcustom office-reader-reflow-width 78
  "Target text column width for `office-reader-pdf-reflow-mode'."
  :type 'natnum
  :group 'office-reader)

;;;; Buffer-local state

(defvar-local office-reader--columns 1
  "Number of pages shown side by side (1 up to `office-reader-max-columns').")

(defvar-local office-reader--trim-cache nil
  "Hash table mapping (page scale rotation invert) to trimmed bbox [x0 y0 x1 y1].")

(defvar-local office-reader--reflow-saved-view nil
  "Saved `office-reader--view-mode' before entering reflow mode.")

(defvar-local office-reader--reflow-saved-display-fn nil
  "Saved `office-reader-display-function' before entering reflow mode.")

(defvar-local office-reader--zen-saved nil
  "Saved UI state plist before entering `office-reader-zen-mode'.")

;;;; Auto margin trimming (pure Elisp PNG scan + SVG viewBox crop)

(defun office-reader-trim--paeth (a b c)
  "PNG Paeth predictor for bytes A (left), B (above), C (upper-left)."
  (let* ((p (+ a b (- c)))
         (pa (abs (- p a)))
         (pb (abs (- p b)))
         (pc (abs (- p c))))
    (cond ((and (<= pa pb) (<= pa pc)) a)
          ((<= pb pc) b)
          (t c))))

(defun office-reader-trim--read-u32 (bytes pos)
  "Read big-endian 32-bit unsigned integer from unibyte BYTES at POS."
  (+ (ash (aref bytes pos) 24)
     (ash (aref bytes (+ pos 1)) 16)
     (ash (aref bytes (+ pos 2)) 8)
     (aref bytes (+ pos 3))))

(defun office-reader-trim--decode-png-rgb (png-bytes)
  "Decode 8-bit PNG-BYTES into plist (:width W :height H :bpp B :raw UNIBYTE).
Supports color types 0 (gray), 2 (RGB), 4 (gray+alpha), 6 (RGBA).
Returns nil when zlib is unavailable or PNG uses an unsupported format."
  (when (and (fboundp 'zlib-available-p) (zlib-available-p)
             (>= (length png-bytes) 33)
             (equal (substring png-bytes 0 8) "\x89PNG\r\n\x1a\n"))
    (let ((pos 8)
          (len (length png-bytes))
          (w nil) (h nil) (bit-depth nil) (color-type nil)
          (idat-chunks nil))
      (while (<= (+ pos 12) len)
        (let* ((clen (office-reader-trim--read-u32 png-bytes pos))
               (ctype (substring png-bytes (+ pos 4) (+ pos 8)))
               (dstart (+ pos 8))
               (dend (+ dstart clen)))
          (when (<= dend len)
            (cond
             ((equal ctype "IHDR")
              (setq w (office-reader-trim--read-u32 png-bytes dstart)
                    h (office-reader-trim--read-u32 png-bytes (+ dstart 4))
                    bit-depth (aref png-bytes (+ dstart 8))
                    color-type (aref png-bytes (+ dstart 9))))
             ((equal ctype "IDAT")
              (push (substring png-bytes dstart dend) idat-chunks))))
          (setq pos (+ dend 4))))
      (let ((bpp (pcase color-type (0 1) (2 3) (4 2) (6 4) (_ nil))))
        (when (and w h (> w 0) (> h 0) (eql bit-depth 8) bpp idat-chunks)
          (let* ((compressed (apply #'concat (nreverse idat-chunks)))
                 (raw (with-temp-buffer
                        (set-buffer-multibyte nil)
                        (insert compressed)
                        (when (zlib-decompress-region (point-min) (point-max))
                          (buffer-string))))
                 (stride (* w bpp))
                 (row-bytes (1+ stride)))
            (when (and raw (>= (length raw) (* h row-bytes)))
              (let ((out (make-string (* h stride) 0)))
                (dotimes (y h)
                  (let* ((src-row (* y row-bytes))
                         (filt (aref raw src-row))
                         (dst-row (* y stride))
                         (prev-row (* (1- y) stride)))
                    (dotimes (x stride)
                      (let* ((v (aref raw (+ src-row 1 x)))
                             (a (if (>= x bpp) (aref out (+ dst-row (- x bpp))) 0))
                             (b (if (> y 0) (aref out (+ prev-row x)) 0))
                             (c (if (and (> y 0) (>= x bpp)) (aref out (+ prev-row (- x bpp))) 0))
                             (val (logand 255
                                          (pcase filt
                                            (0 v)
                                            (1 (+ v a))
                                            (2 (+ v b))
                                            (3 (+ v (ash (+ a b) -1)))
                                            (4 (+ v (office-reader-trim--paeth a b c)))
                                            (_ v)))))
                        (aset out (+ dst-row x) val)))))
                (list :width w :height h :bpp bpp :raw out)))))))))

(defun office-reader-trim-png-bbox (png-bytes &optional tolerance)
  "Return content bounding box [X0 Y0 X1 Y1] of PNG-BYTES, or nil.
Scans with stride sampling against the top-left corner background color
within TOLERANCE (default `office-reader-trim-tolerance')."
  (let ((decoded (office-reader-trim--decode-png-rgb png-bytes))
        (tol (or tolerance office-reader-trim-tolerance)))
    (when decoded
      (let* ((w (plist-get decoded :width))
             (h (plist-get decoded :height))
             (bpp (plist-get decoded :bpp))
             (raw (plist-get decoded :raw))
             (stride (* w bpp))
             (step (max 1 (min 4 (/ (min w h) 120))))
             (bg0 (aref raw 0))
             (bg1 (if (>= bpp 3) (aref raw 1) bg0))
             (bg2 (if (>= bpp 3) (aref raw 2) bg0))
             (min-x w) (min-y h) (max-x -1) (max-y -1)
             (y 0))
        (while (< y h)
          (let ((row (* y stride))
                (x 0))
            (while (< x w)
              (let* ((idx (+ row (* x bpp)))
                     (c0 (aref raw idx))
                     (c1 (if (>= bpp 3) (aref raw (+ idx 1)) c0))
                     (c2 (if (>= bpp 3) (aref raw (+ idx 2)) c0)))
                (when (or (> (abs (- c0 bg0)) tol)
                          (> (abs (- c1 bg1)) tol)
                          (> (abs (- c2 bg2)) tol))
                  (when (< x min-x) (setq min-x x))
                  (when (> x max-x) (setq max-x x))
                  (when (< y min-y) (setq min-y y))
                  (when (> y max-y) (setq max-y y))))
              (setq x (+ x step))))
          (setq y (+ y step)))
        (when (and (<= min-x max-x) (<= min-y max-y))
          (let* ((pad-x (round (* w office-reader-trim-padding)))
                 (pad-y (round (* h office-reader-trim-padding)))
                 (x0 (max 0 (- min-x pad-x)))
                 (y0 (max 0 (- min-y pad-y)))
                 (x1 (min w (+ max-x step pad-x)))
                 (y1 (min h (+ max-y step pad-y))))
            (vector x0 y0 x1 y1)))))))

(defun office-reader-trim--cached-bbox (page scale rotation invert png-bytes)
  "Return cached trim bbox [X0 Y0 X1 Y1] for PAGE."
  (unless office-reader--trim-cache
    (setq office-reader--trim-cache (make-hash-table :test 'equal)))
  (let* ((key (list page (round (* scale 100)) rotation invert))
         (cached (gethash key office-reader--trim-cache 'miss)))
    (if (not (eq cached 'miss))
        cached
      (let ((bbox (office-reader-trim-png-bbox png-bytes)))
        (puthash key bbox office-reader--trim-cache)
        bbox))))

(defun office-reader-trim-crop-png-to-svg (png-bytes bbox backing)
  "Wrap PNG-BYTES in an SVG cropping to BBOX [X0 Y0 X1 Y1] at BACKING scale."
  (let* ((size (office-reader--png-size png-bytes))
         (w (car size)) (h (cdr size))
         (x0 (aref bbox 0)) (y0 (aref bbox 1))
         (cw (max 1 (- (aref bbox 2) x0)))
         (ch (max 1 (- (aref bbox 3) y0)))
         (b64 (base64-encode-string png-bytes t))
         (svg (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"%d %d %d %d\"><image x=\"0\" y=\"0\" width=\"%d\" height=\"%d\" href=\"data:image/png;base64,%s\"/></svg>"
                      cw ch x0 y0 cw ch w h b64)))
    (create-image svg 'svg t
                  :scale (/ 1.0 backing)
                  :office-reader-trim-origin (cons (/ (float x0) backing)
                                                   (/ (float y0) backing)))))

(defun office-reader-reading--maybe-trim-image (img page scale rotation invert backing)
  "Return IMG cropped to its content margins when `office-reader-auto-trim-mode' is on."
  (if (and (bound-and-true-p office-reader-auto-trim-mode)
           (image-type-available-p 'svg)
           (eq (plist-get (cdr img) :type) 'png)
           (stringp (plist-get (cdr img) :data)))
      (let* ((png (plist-get (cdr img) :data))
             (bbox (office-reader-trim--cached-bbox page scale rotation invert png)))
        (if bbox
            (office-reader-trim-crop-png-to-svg png bbox backing)
          img))
    img))

;;;###autoload
(define-minor-mode office-reader-auto-trim-mode
  "Automatically crop uniform page margins on rendered document pages."
  :lighter " Trim"
  (setq office-reader--trim-cache nil)
  (when (and office-reader--doc (eq office-reader--view-mode 'image))
    (office-reader--redisplay))
  (when (called-interactively-p 'interactive)
    (message "Auto margin trim: %s" (if office-reader-auto-trim-mode "on" "off"))))

;;;; Multi-pane (1..4 columns) and Continuous / Infinite Scroll

(defun office-reader-reading--active-p ()
  "Non-nil when multi-pane (>1 column) or continuous scroll layout is active."
  (or (> (or office-reader--columns 1) 1)
      (bound-and-true-p office-reader-continuous-mode)))

(defun office-reader-reading--page-image (page scale rotation invert backing)
  "Return Emacs image spec for PAGE, applying auto-trim when active."
  (let ((img (office-reader--image-spec page scale rotation invert backing)))
    (office-reader-reading--maybe-trim-image img page scale rotation invert backing)))

(defun office-reader-reading--display (win)
  "Display multi-pane (1..max columns) and/or continuous vertical scroll in WIN.
Renders onto WIN's dedicated overlay so multiple windows on the same buffer
remain completely independent."
  (let* ((count (office-reader-page-count))
         (cols (max 1 (min (max 1 office-reader-max-columns)
                           (or office-reader--columns 1))))
         (rows (if (bound-and-true-p office-reader-continuous-mode)
                   (max 1 office-reader-continuous-rows)
                 1))
         (start (office-reader-current-page win))
         (scale (office-reader-current-scale win))
         (rot (office-reader-current-rotation win))
         (backing (office-reader--backing-scale win))
         (gap (propertize " " 'display `(space :width (,office-reader-pane-gap))))
         (vgap (propertize "\n" 'line-height office-reader-pane-gap))
         (parts nil)
         (p start) (r 0))
    (while (and (< r rows) (< p count))
      (let ((c 0))
        (while (and (< c cols) (< p count))
          (when (> c 0) (push gap parts))
          (let ((img (office-reader-reading--page-image p scale rot office-reader--dark-p backing)))
            (push (propertize " " 'display img 'office-reader-page p) parts))
          (setq p (1+ p) c (1+ c))))
      (when (and (< (1+ r) rows) (< p count))
        (push vgap parts))
      (setq r (1+ r)))
    (let ((ov (office-reader--window-overlay win)))
      (overlay-put ov 'display "")
      (overlay-put ov 'before-string (apply #'concat (nreverse parts))))
    (force-mode-line-update)))

(defun office-reader-reading--sync-display-fn ()
  "Install or remove `office-reader-reading--display' based on layout state."
  (if (office-reader-reading--active-p)
      (setq office-reader-display-function #'office-reader-reading--display)
    (when (eq office-reader-display-function #'office-reader-reading--display)
      (setq office-reader-display-function nil)))
  (when (and office-reader--doc (eq office-reader--view-mode 'image))
    (when office-reader--fit-mode
      (office-reader-set-scale (office-reader--compute-fit-scale office-reader--fit-mode)))
    (office-reader--redisplay)))

;;;###autoload
(defun office-reader-set-columns (columns)
  "Show COLUMNS pages side by side (1..`office-reader-max-columns')."
  (interactive
   (let* ((limit (max 1 office-reader-max-columns))
          (choices (mapcar #'number-to-string (number-sequence 1 limit))))
     (list (string-to-number
            (completing-read (format "Pane columns (1-%d): " limit) choices nil t nil nil
                             (number-to-string (or office-reader--columns 1)))))))
  (office-reader--require-doc)
  (let ((limit (max 1 office-reader-max-columns)))
    (unless (and (integerp columns) (>= columns 1) (<= columns limit))
      (user-error "Columns must be an integer between 1 and %d (`office-reader-max-columns')" limit))
    (if (eq office-reader-format 'epub)
        (office-reader-epub-columns columns)
      (setq office-reader--columns columns)
      (office-reader-reading--sync-display-fn)
      (message "Layout: %d-pane" columns))))

;;;###autoload
(defun office-reader-cycle-columns ()
  "Cycle pane layout between 1 and `office-reader-max-columns'."
  (interactive)
  (let* ((limit (max 1 office-reader-max-columns))
         (raw-cur (if (eq office-reader-format 'epub)
                      (and (boundp 'office-reader-epub--columns) office-reader-epub--columns)
                    office-reader--columns))
         (cur (if (integerp raw-cur) raw-cur 1))
         (next (1+ (mod cur limit))))
    (office-reader-set-columns next)))

;;;###autoload
(define-minor-mode office-reader-continuous-mode
  "Infinite/continuous vertical scrolling across pages."
  :lighter " Cont"
  (office-reader--require-doc)
  (office-reader-reading--sync-display-fn)
  (when (called-interactively-p 'interactive)
    (message "Continuous scroll: %s" (if office-reader-continuous-mode "on" "off"))))

;;;###autoload
(defun office-reader-fit-cycle ()
  "Cycle automatic zoom fit mode: fit-width -> fit-page -> fit-height -> 100%."
  (interactive)
  (office-reader--require-doc)
  (pcase office-reader--fit-mode
    ('fit-width (call-interactively #'office-reader-fit-page) (message "Fit: page"))
    ('fit-page (call-interactively #'office-reader-fit-height) (message "Fit: height"))
    ('fit-height (call-interactively #'office-reader-zoom-reset) (message "Zoom: 100%%"))
    (_ (call-interactively #'office-reader-fit-width) (message "Fit: width"))))

;;;; PDF / Document Reflow Reading Mode (EPUB-like reading)

(defun office-reader-reflow--format-text (raw-text)
  "Reflow RAW-TEXT from a fixed-layout page into readable paragraphs."
  (let* ((lines (split-string (or raw-text "") "\r?\n"))
         (paras nil)
         (buf nil))
    (dolist (line lines)
      (let ((trimmed (string-trim line)))
        (cond
         ((string-empty-p trimmed)
          (when buf
            (push (mapconcat #'identity (nreverse buf) " ") paras)
            (setq buf nil)))
         ;; Short uppercase/numbered heading line gets its own paragraph
         ((and (null buf)
               (< (length trimmed) 72)
               (or (string-match-p "\\`\\(?:Chapter\\|Section\\|Part\\|[0-9]+\\(?:\\.[0-9]+\\)*\\)[[:space:]]" trimmed)
                   (string-match-p "\\`제[0-9]+[장절조]" trimmed)))
          (push (propertize trimmed 'face '(:weight bold :height 1.2)) paras))
         (t
          ;; De-hyphenate English line breaks cleanly
          (if (and buf (string-suffix-p "-" (car buf)))
              (setcar buf (concat (substring (car buf) 0 -1) trimmed))
            (push trimmed buf))))))
    (when buf
      (push (mapconcat #'identity (nreverse buf) " ") paras))
    (mapconcat #'identity (nreverse paras) "\n\n")))

(defun office-reader-reading--page-text (format doc page)
  "Extract text for 0-based PAGE of DOC in FORMAT."
  (cond
   ((and (eq format 'pdf) (fboundp 'office-reader-pdf-dyn-page-text))
    (or (ignore-errors (office-reader-pdf-dyn-page-text doc page)) ""))
   (t
    (let* ((all (or (ignore-errors (office-reader-backend-text format doc)) ""))
           (parts (split-string all "\f")))
      (or (nth page parts) all)))))

(defun office-reader-reflow--render ()
  "Render the current page as reflowed EPUB-style text."
  (office-reader--require-doc)
  (office-reader--clear-window-overlays)
  (let* ((page (office-reader-current-page))
         (count (office-reader-page-count))
         (raw (office-reader-reading--page-text office-reader-format office-reader--doc page))
         (body (office-reader-reflow--format-text raw))
         (inhibit-read-only t))
    (with-silent-modifications
      (erase-buffer)
      (insert (propertize (format "── Page %d / %d (Reflow) ──\n\n" (1+ page) count)
                          'face 'shadow))
      (insert (if (string-empty-p (string-trim body))
                  (propertize "(No selectable text on this page)\n" 'face 'shadow)
                body))
      (insert "\n")
      (goto-char (point-min)))
    (visual-line-mode 1)
    (let* ((win (selected-window))
           (w (window-total-width win))
           (margin (max 2 (/ (- w office-reader-reflow-width) 2))))
      (set-window-margins win margin margin))
    (force-mode-line-update)))

;;;###autoload
(define-minor-mode office-reader-pdf-reflow-mode
  "Read PDF (or paged documents) in an EPUB-like reflowable text view."
  :lighter " Reflow"
  (office-reader--require-doc)
  (if office-reader-pdf-reflow-mode
      (progn
        (unless (eq office-reader--view-mode 'reflow)
          (setq office-reader--reflow-saved-view office-reader--view-mode
                office-reader--reflow-saved-display-fn office-reader-display-function))
        (setq office-reader--view-mode 'reflow
              office-reader-display-function nil)
        (office-reader-reflow--render)
        (message "Reflow mode: on (page %d/%d)" (1+ (office-reader-current-page))
                 (office-reader-page-count)))
    (setq office-reader--view-mode (or office-reader--reflow-saved-view 'image)
          office-reader-display-function office-reader--reflow-saved-display-fn
          office-reader--reflow-saved-display-fn nil)
    (set-window-margins (selected-window) 0 0)
    (visual-line-mode -1)
    (when (eq office-reader--view-mode 'image)
      (office-reader--show-placeholder))
    (office-reader-reading--sync-display-fn)
    (office-reader--redisplay)
    (message "Reflow mode: off")))

;;;; Unified Chapter / Section / Slide Navigation

(defun office-reader-reading--outline-pages ()
  "Return sorted unique 0-based page numbers from the document's outline.
Supports both flat `(LEVEL TITLE PAGE)' entries (PDF/HWP/DOCX/DjVu) and
nested plists `(:title ... :page N :children ...)'."
  (let ((entries (ignore-errors
                   (office-reader-backend-outline office-reader-format office-reader--doc)))
        (pages nil))
    (cl-labels ((walk (items)
                  (dolist (item items)
                    (let ((p (cond
                              ((and (consp item) (integerp (car item)) (integerp (nth 2 item)))
                               (nth 2 item))
                              ((and (listp item) (plist-member item :page))
                               (plist-get item :page))
                              ((and (consp item) (integerp (cdr item)))
                               (cdr item)))))
                      (when (and (integerp p) (>= p 0))
                        (push p pages)))
                    (when (and (listp item) (not (integerp (car item))))
                      (when-let* ((kids (plist-get item :children)))
                        (walk kids))))))
      (walk entries))
    (sort (delete-dups pages) #'<)))

;;;###autoload
(defun office-reader-next-chapter ()
  "Jump to the next chapter, outline section, or slide."
  (interactive)
  (office-reader--require-doc)
  (cond
   ((eq office-reader-format 'epub)
    (office-reader-epub-next-chapter))
   ((eq office-reader-format 'deck)
    (office-reader-page-next 1))
   (t
    (let* ((cur (office-reader-current-page))
           (pages (office-reader-reading--outline-pages))
           (next (cl-find-if (lambda (p) (> p cur)) pages)))
      (if next
          (progn
            (office-reader-goto-page (1+ next))
            (message "Chapter: page %d / %d" (1+ next) (office-reader-page-count)))
        (if pages
            (user-error "Already at the last chapter")
          (office-reader-page-next 1)))))))

;;;###autoload
(defun office-reader-previous-chapter ()
  "Jump to the previous chapter, outline section, or slide."
  (interactive)
  (office-reader--require-doc)
  (cond
   ((eq office-reader-format 'epub)
    (office-reader-epub-previous-chapter))
   ((eq office-reader-format 'deck)
    (office-reader-page-previous 1))
   (t
    (let* ((cur (office-reader-current-page))
           (pages (office-reader-reading--outline-pages))
           (prev (car (last (cl-remove-if-not (lambda (p) (< p cur)) pages)))))
      (if prev
          (progn
            (office-reader-goto-page (1+ prev))
            (message "Chapter: page %d / %d" (1+ prev) (office-reader-page-count)))
        (if pages
            (user-error "Already at the first chapter")
          (office-reader-page-previous 1)))))))

;;;; Distraction-Free Zen Mode (+ writeroom-mode integration)

;;;###autoload
(define-minor-mode office-reader-zen-mode
  "Distraction-free Zen reading mode for any `office-reader' buffer.
Hides the header-line tool strip and mode line, and refits the page."
  :lighter " Zen"
  (if office-reader-zen-mode
      (progn
        (unless office-reader--zen-saved
          (setq office-reader--zen-saved
                (list :tool-strip office-reader-tool-strip
                      :mode-line mode-line-format
                      :header-line header-line-format)))
        (setq-local office-reader-tool-strip nil)
        (setq-local header-line-format nil)
        (setq-local mode-line-format nil)
        (when (and office-reader--doc (eq office-reader--view-mode 'image)
                   office-reader--fit-mode)
          (office-reader-set-scale (office-reader--compute-fit-scale office-reader--fit-mode)))
        (force-mode-line-update)
        (when (called-interactively-p 'interactive)
          (message "Zen mode: on")))
    (when office-reader--zen-saved
      (setq-local office-reader-tool-strip (plist-get office-reader--zen-saved :tool-strip))
      (setq-local header-line-format (plist-get office-reader--zen-saved :header-line))
      (setq-local mode-line-format (plist-get office-reader--zen-saved :mode-line))
      (setq office-reader--zen-saved nil))
    (when (and office-reader--doc (eq office-reader--view-mode 'image)
               office-reader--fit-mode)
      (office-reader-set-scale (office-reader--compute-fit-scale office-reader--fit-mode)))
    (force-mode-line-update)
    (when (called-interactively-p 'interactive)
      (message "Zen mode: off"))))

(defun office-reader-reading--sync-writeroom ()
  "Keep `office-reader-zen-mode' aligned with `writeroom-mode'."
  (when (derived-mode-p 'office-reader-mode)
    (let ((on (bound-and-true-p writeroom-mode)))
      ;; Disable visual-fill-column on image views so it does not crush PNG pages.
      (when (and on (eq office-reader--view-mode 'image)
                 (bound-and-true-p visual-fill-column-mode))
        (visual-fill-column-mode -1))
      (office-reader-zen-mode (if on 1 -1)))))

(with-eval-after-load 'writeroom-mode
  (add-hook 'writeroom-mode-hook #'office-reader-reading--sync-writeroom))

(provide 'office-reader-reading)
;;; office-reader-reading.el ends here
