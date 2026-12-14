;;; office-reader-core.el --- Paged viewer and editor shared by office formats  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The paged viewer of office-reader, generalised from emacs-hwp-reader:
;; image view with a per-buffer render cache, zoom/fit/rotate, page
;; navigation, shr text view, outline (imenu), search, bookmarks, saveplace,
;; dark and presentation modes.
;;
;; Every file opens read-only.  `C-x C-q' (`office-reader-toggle-read-only')
;; switches to edit mode: the buffer's local keymap becomes the format's edit
;; keymap, which does not inherit the view keymap.  In edit mode the page is
;; an SVG that wraps the engine's PNG and draws the caret, the selection and
;; the IME preedit on top; typing, caret movement and undo go to the engine.
;; `C-x C-s' saves through the engine (`write-contents-functions').
;;
;; Formats plug in through the `office-reader-backend-*' generic functions,
;; specialised on the format symbol, e.g.
;;
;;   (cl-defmethod office-reader-backend-page-count ((_ (eql pdf)) doc) ...)
;;
;; Paged formats implement the view methods; editing formats add the edit
;; methods and return non-nil from `office-reader-backend-editable-p'.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'shr)
(require 'imenu)
(require 'outline)
(require 'bookmark)
(require 'office-reader-reading)
(require 'office-reader-koreader)
(require 'autorevert)
(require 'office-reader)
(require 'office-reader-jobs)

(declare-function image-size "image.c")
(declare-function office-reader-gesture-install-map "office-reader-gesture")
(declare-function office-reader-gesture--arm-hold "office-reader-gesture")
(defvar save-place-alist)

;;;; Obsolete hwp-reader variables (defined before the new ones)

(dolist (pair '((hwp-reader-enlarge-factor . office-reader-enlarge-factor)
                (hwp-reader-shrink-factor . office-reader-shrink-factor)
                (hwp-reader-min-scale . office-reader-min-scale)
                (hwp-reader-max-scale . office-reader-max-scale)
                (hwp-reader-default-fit . office-reader-default-fit)
                (hwp-reader-default-view . office-reader-default-view)
                (hwp-reader-use-scaling . office-reader-use-scaling)
                (hwp-reader-cache-size . office-reader-cache-size)
                (hwp-reader-center-page . office-reader-center-page)
                (hwp-reader-vscroll-step . office-reader-vscroll-step)
                (hwp-reader-hscroll-step . office-reader-hscroll-step)
                (hwp-reader-github-repo . office-reader-github-repo)
                (hwp-reader-github-token . office-reader-github-token)
                (hwp-reader-install-dir . office-reader-module-directory)
                (hwp-reader-text-default-scope . office-reader-text-default-scope)
                (hwp-reader-shr-width . office-reader-shr-width)
                (hwp-reader-search-limit . office-reader-search-limit)))
  (define-obsolete-variable-alias (car pair) (cdr pair) "office-reader 0.1.0"))

;;;; Customization

(defcustom office-reader-enlarge-factor 1.25
  "Multiplier applied when zooming in."
  :type 'number :group 'office-reader)

(defcustom office-reader-shrink-factor 0.8
  "Multiplier applied when zooming out."
  :type 'number :group 'office-reader)

(defcustom office-reader-min-scale 0.25
  "Minimum zoom scale."
  :type 'number :group 'office-reader)

(defcustom office-reader-max-scale 5.0
  "Maximum zoom scale."
  :type 'number :group 'office-reader)

(defcustom office-reader-default-fit 'fit-width
  "Initial fit when a document opens in image view."
  :type '(choice (const fit-width) (const fit-height) (const fit-page)
                 (number :tag "Fixed scale"))
  :group 'office-reader)

(defcustom office-reader-default-view 'auto
  "View a document opens in: `auto', `image' or `text'.
`auto' shows page images when the frame can display them, else text."
  :type '(choice (const auto) (const image) (const text)) :group 'office-reader)

(defcustom office-reader-use-scaling t
  "Render at the frame's backing scale for sharp HiDPI display."
  :type 'boolean :group 'office-reader)

(defcustom office-reader-cache-size 16
  "Rendered pages kept per buffer."
  :type 'integer :group 'office-reader)

(defcustom office-reader-center-page t
  "Center the page image horizontally in the window."
  :type 'boolean :group 'office-reader)

(defcustom office-reader-vscroll-step 80
  "Vertical scroll step in pixels."
  :type 'integer :group 'office-reader)

(defcustom office-reader-hscroll-step 4
  "Horizontal scroll step in columns."
  :type 'integer :group 'office-reader)

(defcustom office-reader-text-default-scope 'document
  "Text view scope: the whole `document' or the current `page'."
  :type '(choice (const document) (const page)) :group 'office-reader)

(defcustom office-reader-shr-width nil
  "Column width for text view, or nil for `shr-width'."
  :type '(choice (const nil) integer) :group 'office-reader)

(defcustom office-reader-search-limit 200
  "Maximum number of matches `office-reader-occur' lists."
  :type 'integer :group 'office-reader)

(defcustom office-reader-caret-color "#1a73e8"
  "Colour of the caret drawn on edited pages."
  :type 'color :group 'office-reader)

(defcustom office-reader-highlight-color "#ffd400"
  "Fill colour of search matches drawn on the page."
  :type 'color :group 'office-reader)

(defcustom office-reader-selection-color "#1a73e8"
  "Colour of the selection drawn on edited pages (drawn translucent)."
  :type 'color :group 'office-reader)

(defcustom office-reader-async-save t
  "Non-nil saves in the background so Emacs stays responsive.
`save-buffer' then returns at once; the file is replaced when the job ends
(the buffer shows the progress and stays modified until then).  Saving from a
script (`noninteractive') or with `office-reader-synchronous' bound to t always
waits for the write.  Formats whose engine cannot save from a snapshot (PDF,
HWP, EPUB, a Word file with a password) save as they always did."
  :type 'boolean :group 'office-reader)

(defvar office-reader-synchronous nil
  "When non-nil, saving waits for the write instead of running a background job.
Bind it to t around code that needs the file on return.")

;;;; Backend protocol

(defun office-reader--unsupported (format operation)
  "Signal that FORMAT's backend lacks OPERATION."
  (user-error "office-reader: the %s backend does not support %s" format operation))

(defmacro office-reader--defbackend (name args doc)
  "Define generic `office-reader-backend-NAME' with ARGS and DOC.
The default method reports the operation as unsupported."
  (let ((fn (intern (format "office-reader-backend-%s" name))))
    `(progn
       (cl-defgeneric ,fn ,args ,doc)
       (cl-defmethod ,fn ,args
         (ignore ,@(cdr args))
         (office-reader--unsupported ,(car args) ',name)))))

(office-reader--defbackend open (format file password)
  "Open FILE (with PASSWORD or nil) and return FORMAT's document handle.
Signal `office-reader-password-required' when a password is needed.")
(office-reader--defbackend page-count (format doc) "Number of pages.")
(office-reader--defbackend page-size (format doc page)
  "Size (WIDTH . HEIGHT) of 0-based PAGE in pixels at scale 1.")
(office-reader--defbackend render-page (format doc page scale rotation invert)
  "Render PAGE; return (IMAGE-TYPE . DATA) with DATA a unibyte string.")
(office-reader--defbackend page-html (format doc page) "HTML of PAGE for shr.")
(office-reader--defbackend document-html (format doc)
  "HTML of the document for shr; pages headed \"Page N / M\".")
(office-reader--defbackend text (format doc) "Plain text of the document.")
(office-reader--defbackend outline (format doc) "Outline: list of (LEVEL TITLE PAGE).")
(office-reader--defbackend search (format doc query case-sensitive limit)
  "Matches of QUERY: list of (PAGE TEXT CONTEXT [RECTS]).
RECTS, when given, are selection-shaped plists drawn as page highlights.")
(office-reader--defbackend info (format doc) "Metadata as a string.")
(office-reader--defbackend state (format doc) "Caret and history state plist.")
(office-reader--defbackend hit-test (format doc page x y extend)
  "Move the caret to page point X Y; EXTEND keeps the anchor.
Return a result plist.")
(office-reader--defbackend selection-rects (format doc)
  "Selection rectangles: list of plists (:page N :bounds (:x :y :width :height)).")
(office-reader--defbackend insert-text (format doc text) "Insert TEXT at the caret.")
(office-reader--defbackend edit-command (format doc command)
  "Run caret/edit COMMAND, a plist such as (:command \"moveLeft\").")
(office-reader--defbackend execute (format doc id params)
  "Run engine command ID with PARAMS (plist or nil); return a result plist.")
(office-reader--defbackend undo (format doc) "Undo one step; return a result plist.")
(office-reader--defbackend redo (format doc) "Redo one step; return a result plist.")
(office-reader--defbackend undo-history (format doc) "Undo labels, most recent first.")
(office-reader--defbackend modified-p (format doc) "Non-nil when unsaved.")
(office-reader--defbackend save (format doc file save-format)
  "Write the document to FILE in SAVE-FORMAT (a string or nil).")

(cl-defgeneric office-reader-backend-async-save-p (format file)
  "Non-nil when FORMAT can save to FILE from a snapshot in the background.")
(cl-defmethod office-reader-backend-async-save-p (_format _file) nil)

(cl-defgeneric office-reader-backend-save-async (format doc file save-format)
  "Start saving DOC to FILE on a worker thread; return (JOB-ID . COMMIT) or nil.
JOB-ID is the module job; COMMIT, a function of no arguments, runs on the main
thread when the worker succeeded and marks DOC saved at the snapshot.  Nil
means this save must run synchronously through `office-reader-backend-save'.")
(cl-defmethod office-reader-backend-save-async (_format _doc _file _save-format) nil)

(cl-defgeneric office-reader-backend-snapshot-async (format doc file)
  "Start copying DOC to FILE on a worker thread; return (JOB-ID . COPY) or nil.
COPY is the file the copy goes to (FORMAT may change the extension).  The copy
is a throw-away input for a child Emacs: DOC stays modified and keeps its file.")
(cl-defmethod office-reader-backend-snapshot-async (format doc file)
  (when-let* ((started (office-reader-backend-save-async
                        format doc file (office-reader-backend-save-format format file))))
    (cons (car started) file)))

(cl-defgeneric office-reader-backend-editable-p (format doc)
  "Non-nil when FORMAT's document DOC can be edited.")
(cl-defmethod office-reader-backend-editable-p (_format _doc) nil)

(cl-defgeneric office-reader-backend-uneditable-reason (format doc)
  "Why FORMAT's document DOC cannot be edited, as a string, or nil for the generic reason.")
(cl-defmethod office-reader-backend-uneditable-reason (_format _doc) nil)

(cl-defgeneric office-reader-backend-save-format (format file)
  "Save format name for writing FORMAT's document to FILE.")
(cl-defmethod office-reader-backend-save-format (_format _file) nil)

(defun office-reader--parse-json (json)
  "Parse JSON returned by a module into a plist."
  (json-parse-string json :object-type 'plist :array-type 'list
                     :null-object nil :false-object nil))

;;;; Render cache

(cl-defstruct (office-reader--cache (:constructor office-reader--cache-make))
  (max-size 16) (table (make-hash-table :test #'equal)) (order nil))

(defun office-reader--cache-create (&optional max-size)
  "Create a page cache of MAX-SIZE entries."
  (office-reader--cache-make :max-size (max 1 (or max-size office-reader-cache-size))))

(defun office-reader--cache-get (cache key)
  "Value of KEY in CACHE, marked most recently used."
  (let ((val (gethash key (office-reader--cache-table cache))))
    (when val
      (setf (office-reader--cache-order cache)
            (cons key (delete key (office-reader--cache-order cache)))))
    val))

(defun office-reader--cache-put (cache key value)
  "Store VALUE under KEY in CACHE, evicting the least recently used."
  (let ((table (office-reader--cache-table cache))
        (order (cons key (delete key (office-reader--cache-order cache)))))
    (puthash key value table)
    (while (> (length order) (office-reader--cache-max-size cache))
      (remhash (car (last order)) table)
      (setq order (butlast order)))
    (setf (office-reader--cache-order cache) order))
  value)

(defun office-reader--cache-clear (cache)
  "Empty CACHE."
  (clrhash (office-reader--cache-table cache))
  (setf (office-reader--cache-order cache) nil))

(defun office-reader--cache-drop-pages (cache pages)
  "Drop CACHE entries whose key starts with a page in PAGES."
  (let ((table (office-reader--cache-table cache)))
    (dolist (key (office-reader--cache-order cache))
      (when (memq (car key) pages)
        (remhash key table)))
    (setf (office-reader--cache-order cache)
          (cl-remove-if (lambda (key) (memq (car key) pages))
                        (office-reader--cache-order cache)))))

;;;; Buffer state

(defvar-local office-reader-format nil "Format symbol of the buffer's document.")
(defvar-local office-reader--doc nil "Module document handle.")
(defvar-local office-reader--page-count 0 "Pages in the document.")
(defvar-local office-reader--current-page 0 "Fallback 0-based page.")
(defvar-local office-reader--current-scale 1.0 "Fallback zoom scale.")
(defvar-local office-reader--current-rotation 0 "Fallback rotation in degrees.")
(defvar-local office-reader--view-mode 'image "`image' or `text'.")
(defvar-local office-reader--text-scope nil "Override of `office-reader-text-default-scope'.")
(defvar-local office-reader--dark-p nil "Non-nil when pages render inverted.")
(defvar-local office-reader--cache nil "Render cache of (IMAGE-TYPE . DATA).")
(defvar-local office-reader--password nil "Password the document was opened with.")
(defvar-local office-reader--view-map nil "Keymap of view (read-only) mode.")
(defvar-local office-reader--edit-map nil "Keymap of edit mode.")
(defvar-local office-reader--edit-state nil "Last caret/history plist from the backend.")
(defvar-local office-reader--selection-rects nil "Selection rectangles from the backend.")
(defvar-local office-reader--highlight-rects nil
  "Search match rectangles drawn on the pages in either mode.
Plists shaped like `office-reader--selection-rects'.")
(defvar-local office-reader--preedit nil "IME preedit string shown at the caret, or nil.")
(defvar-local office-reader--preedit-cursor nil
  "Characters into `office-reader--preedit' where the input method's cursor is, or nil for the end.")
(defvar-local office-reader--mark-active nil "Non-nil while caret motions extend the selection.")
(defvar-local office-reader--saved-mode-line-format nil "Mode line hidden by presentation mode.")

(defun office-reader--require-doc ()
  "Signal unless the buffer has a document."
  (unless office-reader--doc
    (user-error "No office document in this buffer")))

(defun office-reader-page-count ()
  "Pages in the current document."
  office-reader--page-count)

(defun office-reader--window-param (window name fallback)
  "WINDOW's parameter NAME for this buffer, else FALLBACK.
Values are stored with the buffer they belong to, so a window that showed
another document (or this buffer's earlier visit) never lends its page."
  (let* ((win (or window (selected-window)))
         (cell (and (window-live-p win) (eq (window-buffer win) (current-buffer))
                    (window-parameter win name))))
    (if (and (consp cell) (eq (car cell) (current-buffer)))
        (cdr cell)
      fallback)))

(defun office-reader--set-window-param (window name value)
  "Set WINDOW's parameter NAME to VALUE for this buffer when it shows it."
  (let ((win (or window (selected-window))))
    (when (and (window-live-p win) (eq (window-buffer win) (current-buffer)))
      (set-window-parameter win name (cons (current-buffer) value)))
    value))

(defun office-reader-current-page (&optional window)
  "0-based page shown in WINDOW."
  (office-reader--window-param window 'office-reader-page office-reader--current-page))

(defun office-reader--set-page (page &optional window)
  "Show 0-based PAGE (clamped) in WINDOW; return the page."
  (let ((clamped (max 0 (min page (max 0 (1- office-reader--page-count))))))
    (setq office-reader--current-page clamped)
    (office-reader--set-window-param window 'office-reader-page clamped)))

(defun office-reader-current-scale (&optional window)
  "Zoom scale of WINDOW."
  (office-reader--window-param window 'office-reader-scale office-reader--current-scale))

(defun office-reader--set-scale-value (scale &optional window)
  "Store SCALE (clamped) for WINDOW."
  (let ((clamped (max office-reader-min-scale (min office-reader-max-scale (float scale)))))
    (setq office-reader--current-scale clamped)
    (office-reader--set-window-param window 'office-reader-scale clamped)))

(defun office-reader-current-rotation (&optional window)
  "Rotation of WINDOW: 0, 90, 180 or 270."
  (if (office-reader-editing-p)
      0
    (office-reader--window-param window 'office-reader-rotation office-reader--current-rotation)))

(defun office-reader--set-rotation-value (degrees &optional window)
  "Store DEGREES normalised to a quarter turn for WINDOW."
  (let ((norm (mod (* (round (/ (float degrees) 90.0)) 90) 360)))
    (setq office-reader--current-rotation norm)
    (office-reader--set-window-param window 'office-reader-rotation norm)))

(defun office-reader-editing-p ()
  "Non-nil when the buffer is in edit mode."
  (and office-reader--doc (not buffer-read-only)))

;;;; Image rendering

(defun office-reader--can-display-images-p ()
  "Non-nil when this frame can show rendered pages."
  (and (not noninteractive) (display-images-p) (image-type-available-p 'png)))

(defun office-reader--backing-scale (&optional window)
  "HiDPI backing scale of WINDOW's frame."
  (let ((factor (and office-reader-use-scaling (fboundp 'frame-scale-factor)
                     (frame-scale-factor (window-frame (or window (selected-window)))))))
    (if (and (numberp factor) (> factor 1.0)) (float factor) 1.0)))

(defun office-reader--window-overlay (window)
  "The display overlay of WINDOW, created on demand."
  (let ((ov (window-parameter window 'office-reader-overlay)))
    (unless (and (overlayp ov) (eq (overlay-buffer ov) (current-buffer)))
      (setq ov (make-overlay (point-min) (point-max) nil nil t))
      (overlay-put ov 'window window)
      (overlay-put ov 'office-reader t)
      (set-window-parameter window 'office-reader-overlay ov))
    (move-overlay ov (point-min) (point-max))
    ov))

(defun office-reader--clear-window-overlays ()
  "Delete the page overlays of this buffer."
  (dolist (ov (overlays-in (point-min) (point-max)))
    (when (overlay-get ov 'office-reader)
      (let ((win (overlay-get ov 'window)))
        (when (window-live-p win)
          (set-window-parameter win 'office-reader-overlay nil)))
      (delete-overlay ov))))

(defvar-local office-reader--fit-mode nil
  "Active automatic fit mode (`fit-width', `fit-height', `fit-page') or nil.")

(defun office-reader--compute-fit-scale (fit &optional window)
  "Zoom scale for FIT (`fit-width', `fit-height', `fit-page' or a number)."
  (if (numberp fit)
      (float fit)
    (let* ((win (or window (selected-window)))
           (size (office-reader-backend-page-size office-reader-format office-reader--doc
                                                  (office-reader-current-page win)))
           (turned (memq (office-reader-current-rotation win) '(90 270)))
           (page-w (if turned (cdr size) (car size)))
           (page-h (if turned (car size) (cdr size)))
           (edges (window-inside-pixel-edges win))
           (cols (max 1 (or (bound-and-true-p office-reader--columns) 1)))
           (gap (if (> cols 1) (* (1- cols) (or (bound-and-true-p office-reader-pane-gap) 12)) 0))
           (win-w (max 100 (/ (- (nth 2 edges) (nth 0 edges) 16 gap) (float cols))))
           (win-h (max 100 (- (nth 3 edges) (nth 1 edges) 16))))
      (pcase fit
        ('fit-height (/ (float win-h) (max 1.0 page-h)))
        ('fit-page (min (/ (float win-w) (max 1.0 page-w)) (/ (float win-h) (max 1.0 page-h))))
        (_ (/ (float win-w) (max 1.0 page-w)))))))

(defun office-reader--render-data (page scale rotation invert backing)
  "Cached (IMAGE-TYPE . DATA) of PAGE rendered at SCALE times BACKING."
  (let* ((quant (/ (round (* scale 100.0)) 100.0))
         (key (list page quant rotation invert backing)))
    (or (office-reader--cache-get office-reader--cache key)
        (office-reader--cache-put
         office-reader--cache key
         (office-reader-backend-render-page office-reader-format office-reader--doc
                                            page (* quant backing) rotation invert)))))

(defun office-reader--png-size (data)
  "Pixel size (WIDTH . HEIGHT) of PNG DATA, read from its header."
  (cl-flet ((u32 (offset) (+ (ash (aref data offset) 24) (ash (aref data (+ offset 1)) 16)
                             (ash (aref data (+ offset 2)) 8) (aref data (+ offset 3)))))
    (cons (u32 16) (u32 20))))

(defun office-reader--xml-escape (string)
  "STRING escaped for XML text and attributes."
  (replace-regexp-in-string
   "[&<>\"]" (lambda (c) (pcase c ("&" "&amp;") ("<" "&lt;") (">" "&gt;") (_ "&quot;")))
   string t t))

(defvar office-reader-page-decoration-functions nil
  "Functions called with a 0-based page; each returns decorations to draw on it.
A decoration is a plist (:bounds (:x :y :width :height) :color \"#rrggbb\"
:opacity N :underline BOOL :marker BOOL :note STRING-OR-NIL :id STRING) in
page coordinates; a :note shows when the mouse is over it.  Buffer-local
values are run, then the global ones (`run-hook' style, t means global).")

(defun office-reader--page-decorations (page)
  "Decorations of 0-based PAGE from `office-reader-page-decoration-functions'."
  (let ((out nil))
    (run-hook-wrapped 'office-reader-page-decoration-functions
                      (lambda (fn) (setq out (append out (funcall fn page))) nil))
    out))

(defun office-reader--decoration-svg (decorations s)
  "SVG elements of DECORATIONS at render scale S.
Besides the keys of `office-reader-page-decoration-functions', a decoration
may have `:label' (text drawn inside its box), `:leader' (X . Y), the page
point a line runs to from the box's left edge, and `:hover' (nothing drawn:
only its `:note' shows over the region)."
  (mapconcat
   (lambda (d)
     (unless (plist-get d :hover)
       (let* ((b (plist-get d :bounds))
              (x (* s (plist-get b :x))) (y (* s (plist-get b :y)))
              (w (* s (plist-get b :width))) (h (* s (plist-get b :height)))
              (color (plist-get d :color))
              (label (plist-get d :label))
              (leader (plist-get d :leader)))
         (concat
          (when leader
            (format "<line x1=\"%.1f\" y1=\"%.1f\" x2=\"%.1f\" y2=\"%.1f\" stroke=\"%s\" stroke-width=\"%.1f\"/>"
                    x (+ y (/ h 2)) (* s (car leader)) (* s (cdr leader)) color (max 0.6 (* 0.05 h))))
          (if (plist-get d :marker)
              (format "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" rx=\"%.1f\" fill=\"%s\" fill-opacity=\"%.2f\" stroke=\"black\" stroke-width=\"0.8\"/>"
                      x y w h (/ w 4) color (or (plist-get d :opacity) 0.9))
            (format "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"%s\" fill-opacity=\"%.2f\"/>"
                    x y w h color (or (plist-get d :opacity) 0.35)))
          (when label
            (format "<text x=\"%.1f\" y=\"%.1f\" font-size=\"%.1f\" fill=\"black\">%s</text>"
                    (+ x (* 0.06 w)) (+ y (* 0.7 h)) (* 0.6 h)
                    (office-reader--xml-escape label)))
          (when (plist-get d :underline)
            (format "<line x1=\"%.1f\" y1=\"%.1f\" x2=\"%.1f\" y2=\"%.1f\" stroke=\"%s\" stroke-width=\"%.1f\"/>"
                    x (+ y h) (+ x w) (+ y h) color (max 1.0 (* 0.08 h))))
          (when (and (plist-get d :note) (not (plist-get d :marker)))
            (format "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"%.1f\" fill=\"%s\" stroke=\"black\" stroke-width=\"0.6\"/>"
                    x y (max 3.0 (* 0.25 h)) color))))))
   decorations ""))

(defun office-reader--decoration-map (decorations s backing)
  "Image map of the DECORATIONS that carry a note, at render scale S over BACKING."
  (cl-loop for d in decorations
           for i from 0
           for b = (plist-get d :bounds)
           when (plist-get d :note)
           collect (let ((k (/ s backing)))
                     `((rect . ((,(round (* k (plist-get b :x))) . ,(round (* k (plist-get b :y))))
                                . (,(round (* k (+ (plist-get b :x) (plist-get b :width))))
                                   . ,(round (* k (+ (plist-get b :y) (plist-get b :height)))))))
                       ,(intern (format "office-reader-annotation-%d" i))
                       (help-echo ,(plist-get d :note) pointer hand)))))

(defun office-reader-edit-svg (data width height render-scale page caret rects preedit
                                     &optional highlights decorations
                                     preedit-layout preedit-cursor)
  "SVG text showing page image DATA (WIDTH x HEIGHT pixels) with edit layers.
RENDER-SCALE converts page coordinates to image pixels.  CARET is a plist
\(:page :x :y :height) drawn when on PAGE; RECTS are selection plists
\(:page :bounds (:x :y :width :height)); PREEDIT is the IME composition
string drawn underlined at the caret, or nil.  HIGHLIGHTS are search match
plists shaped like RECTS; DECORATIONS come from
`office-reader-page-decoration-functions'.  PREEDIT-LAYOUT is the engine's
layout of PREEDIT (see `office-reader-backend-preedit-layout'): the text is
then drawn in the face, size and baseline of the text typed there, each
character at its measured advance, and the caret stands PREEDIT-CURSOR
characters in (the end when nil), where the input method's cursor is."
  (let ((s render-scale)
        (parts nil))
    (push (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">"
                  width height width height)
          parts)
    (push (format "<image x=\"0\" y=\"0\" width=\"%d\" height=\"%d\" xlink:href=\"data:image/%s;base64,%s\"/>"
                  width height (car data) (base64-encode-string (cdr data) t))
          parts)
    (push "<g class=\"highlight\">" parts)
    (dolist (rect highlights)
      (when (eql (plist-get rect :page) page)
        (let ((b (plist-get rect :bounds)))
          (push (format "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"%s\" fill-opacity=\"0.4\"/>"
                        (* s (plist-get b :x)) (* s (plist-get b :y))
                        (* s (plist-get b :width)) (* s (plist-get b :height))
                        office-reader-highlight-color)
                parts))))
    (push "</g>" parts)
    (push (concat "<g class=\"annotations\">" (office-reader--decoration-svg decorations s) "</g>")
          parts)
    (push "<g class=\"selection\">" parts)
    (dolist (rect rects)
      (when (eql (plist-get rect :page) page)
        (let ((b (plist-get rect :bounds)))
          (push (format "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"%s\" fill-opacity=\"0.3\"/>"
                        (* s (plist-get b :x)) (* s (plist-get b :y))
                        (* s (plist-get b :width)) (* s (plist-get b :height))
                        office-reader-selection-color)
                parts))))
    (push "</g>" parts)
    (when (and caret (eql (plist-get caret :page) page))
      (let* ((x (* s (plist-get caret :x)))
             (y (* s (plist-get caret :y)))
             (h (* s (plist-get caret :height)))
             (preedit-w 0.0))
        (when (and preedit (not (string-empty-p preedit)))
          (let ((advances (and preedit-layout (plist-get preedit-layout :advances))))
            (if advances
                (let* ((cursor (min (or preedit-cursor (1- (length advances))) (1- (length advances))))
                       (w (* s (aref advances (1- (length advances)))))
                       (base (* s (plist-get preedit-layout :baseline)))
                       (size (* s (plist-get preedit-layout :size))))
                  (setq preedit-w (* s (aref advances cursor)))
                  (push (format "<g class=\"preedit\"><rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"white\"/><text x=\"%.1f\" y=\"%.1f\" font-family=\"%s\" font-size=\"%.1f\" font-weight=\"%d\"%s textLength=\"%.1f\" lengthAdjust=\"spacing\" text-decoration=\"underline\" fill=\"black\">%s</text></g>"
                                x y w h x base
                                (office-reader--xml-escape (plist-get preedit-layout :family))
                                size (round (plist-get preedit-layout :weight))
                                (if (plist-get preedit-layout :italic) " font-style=\"italic\"" "")
                                w (office-reader--xml-escape preedit))
                        parts))
              (setq preedit-w (* 0.95 h (string-width preedit)))
              (push (format "<g class=\"preedit\"><rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"white\"/><text x=\"%.1f\" y=\"%.1f\" font-size=\"%.1f\" text-decoration=\"underline\" fill=\"black\">%s</text><line x1=\"%.1f\" y1=\"%.1f\" x2=\"%.1f\" y2=\"%.1f\" stroke=\"black\" stroke-width=\"%.1f\"/></g>"
                            x y preedit-w h x (+ y (* 0.8 h)) (* 0.8 h)
                            (office-reader--xml-escape preedit)
                            x (+ y h) (+ x preedit-w) (+ y h) (max 1.0 (* 0.06 h)))
                    parts))))
        (push (format "<rect class=\"caret\" x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"%s\"/>"
                      (+ x preedit-w) y (max 1.5 (* 0.08 h)) h office-reader-caret-color)
              parts)))
    (push "</svg>" parts)
    (apply #'concat (nreverse parts))))

(cl-defgeneric office-reader-backend-preedit-layout (_format _doc _text)
  "Plist laying TEXT out as the composition at DOC's caret, or nil.
Keys: `:page' `:x' `:baseline' `:size' `:family' `:weight' `:italic' and
`:advances' (a vector of the distance in page points from the composition's
start to each character and past the last).  Nil draws an estimate."
  nil)

(defun office-reader--image-spec (page scale rotation invert backing)
  "Emacs image of PAGE; an SVG with search highlights, the selection and, in
edit mode, caret/preedit layers."
  (let ((data (office-reader--render-data page scale rotation invert backing))
        (editing (office-reader-editing-p))
        (decorations (and (zerop (mod rotation 360)) (office-reader--page-decorations page))))
    (if (and (or editing office-reader--highlight-rects office-reader--selection-rects decorations)
             (eq (car data) 'png) (image-type-available-p 'svg))
        (let* ((size (office-reader--png-size (cdr data)))
               (s (* (/ (round (* scale 100.0)) 100.0) backing)))
          (create-image (office-reader-edit-svg data (car size) (cdr size) s page
                                                (and editing (plist-get office-reader--edit-state :caret))
                                                office-reader--selection-rects
                                                (and editing office-reader--preedit)
                                                office-reader--highlight-rects
                                                decorations
                                                (and editing office-reader--preedit
                                                     (office-reader-backend-preedit-layout
                                                      office-reader-format office-reader--doc
                                                      office-reader--preedit))
                                                office-reader--preedit-cursor)
                        'svg t :scale (/ 1.0 backing)
                        :map (office-reader--decoration-map decorations s backing)))
      (create-image (cdr data) (car data) t
                    :scale (if (eq (car data) 'svg) scale (/ 1.0 backing))))))

(defun office-reader--center-overlay (ov img window)
  "Center IMG in WINDOW through OV's `line-prefix'."
  (overlay-put ov 'line-prefix
               (when office-reader-center-page
                 (let* ((img-w (car (image-size img t (window-frame window))))
                        (edges (window-inside-pixel-edges window))
                        (pad (max 0 (/ (- (nth 2 edges) (nth 0 edges) img-w) 2))))
                   (when (> pad 0)
                     (propertize " " 'display `(space :width (,pad))))))))

(defvar-local office-reader-display-function nil
  "Function called with a window instead of `office-reader--display-page-image'.
A format that shows more than one page image at a time, such as a comic's
continuous scroll, sets it; the function draws the buffer's current view.")

(defun office-reader--display-image (&optional window)
  "Show the current page in WINDOW."
  (let ((win (or window (selected-window))))
    (when (and office-reader--doc (eq office-reader--view-mode 'image)
               (window-live-p win) (eq (window-buffer win) (current-buffer)))
      (if office-reader-display-function
          (funcall office-reader-display-function win)
        (office-reader--display-page-image win)))))

(defun office-reader--display-page-image (win)
  "Show the current page in the live window WIN as one overlay image."
  (let* ((page (office-reader-current-page win))
         (scale (office-reader-current-scale win))
         (rot (office-reader-current-rotation win))
         (backing (office-reader--backing-scale win))
         (img (office-reader-reading--maybe-trim-image
               (office-reader--image-spec page scale rot office-reader--dark-p backing)
               page scale rot office-reader--dark-p backing))
         (ov (office-reader--window-overlay win)))
    (overlay-put ov 'before-string nil)
    (overlay-put ov 'display img)
    (office-reader--center-overlay ov img win)
    (force-mode-line-update)))

(defun office-reader--redisplay ()
  "Redraw the buffer in every window showing it."
  (pcase office-reader--view-mode
    ('text (office-reader-text-render))
    ('reflow (office-reader-reflow--render))
    (_
     (let ((wins (get-buffer-window-list (current-buffer) nil t)))
       (dolist (win (or wins (list (selected-window))))
         (office-reader--display-image win))))))

(defun office-reader--window-change (frame-or-window)
  "Redisplay office-reader buffers shown in FRAME-OR-WINDOW.
Buffer-local window change hooks pass the window, global ones the frame."
  (dolist (win (if (windowp frame-or-window)
                   (list frame-or-window)
                 (window-list frame-or-window 'no-minibuf)))
    (with-current-buffer (window-buffer win)
      (when (and (derived-mode-p 'office-reader-mode) office-reader--doc
                 (eq office-reader--view-mode 'image))
        (when office-reader--fit-mode
          (let ((new-scale (office-reader--compute-fit-scale office-reader--fit-mode win)))
            (when (> (abs (- new-scale (office-reader-current-scale win))) 0.01)
              (office-reader--set-scale-value new-scale win))))
        (office-reader--display-image win)))))

;;;; Text view

(defun office-reader--insert-html (html)
  "Insert HTML rendered by shr."
  (if (fboundp 'libxml-parse-html-region)
      (let ((dom (with-temp-buffer
                   (insert html)
                   (libxml-parse-html-region (point-min) (point-max))))
            (shr-width (or office-reader-shr-width shr-width
                           (unless (display-graphic-p) 80)))
            (shr-use-fonts (display-graphic-p)))
        (shr-insert-document dom))
    (insert (replace-regexp-in-string "<[^>]+>" "" html))))

(defun office-reader-text-render ()
  "Render the document as text with shr."
  (office-reader--require-doc)
  (office-reader--clear-window-overlays)
  (let* ((scope (or office-reader--text-scope office-reader-text-default-scope))
         (html (if (eq scope 'page)
                   (office-reader-backend-page-html office-reader-format office-reader--doc
                                                    (office-reader-current-page))
                 (office-reader-backend-document-html office-reader-format office-reader--doc)))
         (inhibit-read-only t)
         (modified (buffer-modified-p)))
    (erase-buffer)
    (office-reader--insert-html html)
    (add-text-properties (point-min) (point-max) '(read-only t front-sticky t))
    (goto-char (point-min))
    (set-buffer-modified-p modified)
    (force-mode-line-update)))

(defun office-reader--text-goto-page (page)
  "Move point to 0-based PAGE in text view."
  (if (eq (or office-reader--text-scope office-reader-text-default-scope) 'page)
      (office-reader-text-render)
    (goto-char (point-min))
    (when (> page 0)
      (when (search-forward (format "Page %d / %d" (1+ page) (max 1 office-reader--page-count))
                            nil t)
        (beginning-of-line)))))

(defun office-reader--show-placeholder ()
  "Make the buffer hold the single read-only character the page overlay covers."
  (let ((inhibit-read-only t)
        (modified (buffer-modified-p)))
    (erase-buffer)
    (insert (propertize " " 'read-only t))
    (set-buffer-modified-p modified)))

(defun office-reader-set-view-mode (mode)
  "Show the document as MODE: `image' or `text'."
  (pcase mode
    ('text (setq office-reader--view-mode 'text)
           (office-reader-text-render))
    ('image (unless (office-reader--can-display-images-p)
              (user-error "This frame cannot display page images; staying in text view"))
            (setq office-reader--view-mode 'image)
            (office-reader--show-placeholder)
            (office-reader--redisplay))
    (_ (user-error "Unknown view mode: %S" mode))))

;;;; View commands

(defun office-reader-goto-page (page)
  "Go to 1-based PAGE."
  (interactive "nGo to page: ")
  (office-reader--require-doc)
  (let ((target (office-reader--set-page (1- page))))
    (pcase office-reader--view-mode
      ('image (set-window-vscroll nil 0 t)
              (office-reader--display-image))
      ('reflow (office-reader-reflow--render))
      (_ (office-reader--text-goto-page target)))
    (message "Page %d / %d" (1+ target) office-reader--page-count)
    target))

(defun office-reader-page-next (&optional n)
  "Go forward N pages."
  (interactive "p")
  (office-reader-goto-page (+ 1 (office-reader-current-page) (or n 1))))

(defun office-reader-page-previous (&optional n)
  "Go back N pages."
  (interactive "p")
  (office-reader-goto-page (- (1+ (office-reader-current-page)) (or n 1))))

(defun office-reader-page-first ()
  "Go to the first page."
  (interactive)
  (office-reader-goto-page 1))

(defun office-reader-page-last ()
  "Go to the last page."
  (interactive)
  (office-reader-goto-page (max 1 office-reader--page-count)))

(defun office-reader-scroll-down (&optional pixels)
  "Scroll down PIXELS; at the bottom go to the next page (or next pane row)."
  (interactive)
  (if (memq office-reader--view-mode '(text reflow))
      (scroll-up-line)
    (let ((cur (window-vscroll nil t))
          (step (if (office-reader-reading--active-p)
                    (max 1 (or office-reader--columns 1))
                  1)))
      (when (and (= (set-window-vscroll nil (+ cur (or pixels office-reader-vscroll-step)) t) cur)
                 (< (+ (office-reader-current-page) step) office-reader--page-count))
        (office-reader-page-next step)))))

(defun office-reader-scroll-up (&optional pixels)
  "Scroll up PIXELS; at the top go to the previous page (or previous pane row)."
  (interactive)
  (if (memq office-reader--view-mode '(text reflow))
      (scroll-down-line)
    (let ((cur (window-vscroll nil t))
          (step (if (office-reader-reading--active-p)
                    (max 1 (or office-reader--columns 1))
                  1)))
      (if (and (= cur 0) (> (office-reader-current-page) 0))
          (office-reader-page-previous step)
        (set-window-vscroll nil (max 0 (- cur (or pixels office-reader-vscroll-step))) t)))))

(defun office-reader-scroll-right ()
  "Scroll right."
  (interactive)
  (if (memq office-reader--view-mode '(text reflow))
      (scroll-left office-reader-hscroll-step)
    (set-window-hscroll nil (+ (window-hscroll) office-reader-hscroll-step))))

(defun office-reader-scroll-left ()
  "Scroll left."
  (interactive)
  (if (memq office-reader--view-mode '(text reflow))
      (scroll-right office-reader-hscroll-step)
    (set-window-hscroll nil (max 0 (- (window-hscroll) office-reader-hscroll-step)))))

(defun office-reader-set-scale (scale)
  "Set the zoom SCALE (1.0 is 100%)."
  (interactive "nScale (1.0 = 100%%): ")
  (office-reader--set-scale-value scale)
  (when (eq office-reader--view-mode 'image)
    (office-reader--display-image)))

(defun office-reader-zoom-in-quick ()
  "Zoom in."
  (interactive)
  (setq office-reader--fit-mode nil)
  (office-reader-set-scale (* (office-reader-current-scale) office-reader-enlarge-factor)))

(defun office-reader-zoom-out-quick ()
  "Zoom out."
  (interactive)
  (setq office-reader--fit-mode nil)
  (office-reader-set-scale (* (office-reader-current-scale) office-reader-shrink-factor)))

(defun office-reader-zoom-reset ()
  "Zoom to 100%."
  (interactive)
  (setq office-reader--fit-mode nil)
  (office-reader-set-scale 1.0))

(defun office-reader-fit-width ()
  "Fit the page to the window width."
  (interactive)
  (setq office-reader--fit-mode 'fit-width)
  (office-reader-set-scale (office-reader--compute-fit-scale 'fit-width)))

(defun office-reader-fit-height ()
  "Fit the page to the window height."
  (interactive)
  (setq office-reader--fit-mode 'fit-height)
  (office-reader-set-scale (office-reader--compute-fit-scale 'fit-height)))

(defun office-reader-fit-page ()
  "Fit the whole page in the window."
  (interactive)
  (setq office-reader--fit-mode 'fit-page)
  (office-reader-set-scale (office-reader--compute-fit-scale 'fit-page)))

(defun office-reader-set-rotation (degrees)
  "Rotate the page view to DEGREES."
  (interactive "nRotation degrees: ")
  (office-reader--set-rotation-value degrees)
  (when (eq office-reader--view-mode 'image)
    (office-reader--display-image)))

(defun office-reader-rotate-cw ()
  "Rotate the view 90 degrees clockwise."
  (interactive)
  (office-reader-set-rotation (+ (office-reader-current-rotation) 90)))

(defun office-reader-rotate-ccw ()
  "Rotate the view 90 degrees counter-clockwise."
  (interactive)
  (office-reader-set-rotation (- (office-reader-current-rotation) 90)))

(defun office-reader-toggle-text-view ()
  "Toggle between page images and text."
  (interactive)
  (office-reader-set-view-mode (if (eq office-reader--view-mode 'image) 'text 'image))
  (message "View: %s" office-reader--view-mode))

(defun office-reader-text-view-scope ()
  "Toggle text view between the whole document and the current page."
  (interactive)
  (setq office-reader--text-scope
        (if (eq (or office-reader--text-scope office-reader-text-default-scope) 'document)
            'page 'document))
  (when (eq office-reader--view-mode 'text)
    (office-reader-text-render))
  (message "Text view scope: %s" office-reader--text-scope))

(defun office-reader-copy-page-text ()
  "Copy the current page's text to the kill ring."
  (interactive)
  (office-reader--require-doc)
  (let* ((page (office-reader-current-page))
         ;; Read the HTML here: the format and document are local to this buffer.
         (html (office-reader-backend-page-html office-reader-format office-reader--doc page))
         (text (with-temp-buffer
                 (office-reader--insert-html html)
                 (string-trim (buffer-substring-no-properties (point-min) (point-max))))))
    (kill-new text)
    (message "Copied page %d text (%d characters)" (1+ page) (length text))
    text))

(defun office-reader-document-info ()
  "Show document metadata."
  (interactive)
  (office-reader--require-doc)
  (let ((info (office-reader-backend-info office-reader-format office-reader--doc)))
    (with-output-to-temp-buffer "*Office Document Info*"
      (princ info))))

(defun office-reader-revert ()
  "Reload the document from disk."
  (interactive)
  (revert-buffer nil (not (buffer-modified-p))))

(defun office-reader-quit ()
  "Quit the window showing the document."
  (interactive)
  (quit-window))

(define-minor-mode office-reader-dark-mode
  "Render pages with inverted colours."
  :lighter " Dark"
  (setq office-reader--dark-p office-reader-dark-mode)
  (when (eq office-reader--view-mode 'image)
    (office-reader--redisplay)))

;;;###autoload
(define-minor-mode office-reader-global-dark-mode
  "Dark page rendering in every office-reader buffer."
  :global t
  :group 'office-reader
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (derived-mode-p 'office-reader-mode)
        (office-reader-dark-mode (if office-reader-global-dark-mode 1 -1))))))

(define-minor-mode office-reader-presentation-mode
  "Hide the mode line and fit the page to the window height."
  :lighter " Present"
  (if office-reader-presentation-mode
      (progn (setq office-reader--saved-mode-line-format mode-line-format
                   mode-line-format nil)
             (when (eq office-reader--view-mode 'image)
               (office-reader-fit-height)))
    (setq mode-line-format office-reader--saved-mode-line-format)
    (force-mode-line-update)))

(defalias 'office-reader-presentation #'office-reader-presentation-mode)

;;;; Outline and imenu

(defvar-local office-reader-outline--source nil "Document buffer of an outline buffer.")

(defun office-reader--jump-from-list (source other-window)
  "Show the page stored at point in SOURCE; keep focus here when OTHER-WINDOW."
  (let ((page (get-text-property (line-beginning-position) 'office-reader-page)))
    (unless (and page (buffer-live-p source))
      (user-error "No page at point"))
    (let ((win (or (get-buffer-window source) (display-buffer source))))
      (with-selected-window win
        (office-reader-goto-page (1+ page)))
      (unless other-window
        (select-window win)))))

(defun office-reader-outline-visit ()
  "Visit the outline entry at point."
  (interactive)
  (office-reader--jump-from-list office-reader-outline--source nil))

(defun office-reader-outline-visit-other-window ()
  "Show the outline entry at point, staying in the outline."
  (interactive)
  (office-reader--jump-from-list office-reader-outline--source t))

(defvar-keymap office-reader-outline-mode-map
  "RET" #'office-reader-outline-visit
  "o" #'office-reader-outline-visit-other-window
  "<mouse-1>" #'office-reader-outline-visit
  "n" #'next-line
  "p" #'previous-line
  "q" #'quit-window)

(define-derived-mode office-reader-outline-mode outline-mode "Office-Outline"
  "Outline of an office document."
  (setq-local outline-regexp "\\*+ ")
  (setq-local buffer-read-only t))

(defun office-reader-outline ()
  "Show the document outline."
  (interactive)
  (office-reader--require-doc)
  (let ((src (current-buffer))
        (entries (office-reader-backend-outline office-reader-format office-reader--doc))
        (buf (get-buffer-create (format "*Outline of %s*" (buffer-name)))))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (office-reader-outline-mode)
        (setq office-reader-outline--source src)
        (if (null entries)
            (insert "No headings in this document.\n")
          (pcase-dolist (`(,level ,title ,page) entries)
            (let ((start (point)))
              (insert (make-string (max 1 level) ?*) " " title (format "  [p.%d]\n" (1+ page)))
              (add-text-properties start (point)
                                   (list 'office-reader-page page 'mouse-face 'highlight
                                         'help-echo (format "Page %d" (1+ page)))))))
        (goto-char (point-min))))
    (pop-to-buffer buf)
    buf))

(defun office-reader-imenu-create-index ()
  "Imenu index from the document outline."
  (when office-reader--doc
    (mapcar (pcase-lambda (`(,_level ,title ,page))
              (cons (format "%s (p.%d)" title (1+ page)) page))
            (office-reader-backend-outline office-reader-format office-reader--doc))))

(defun office-reader-imenu-goto (_name page &rest _)
  "Imenu jump to 0-based PAGE."
  (when (integerp page)
    (office-reader-goto-page (1+ page))))

;;;; Page thumbnails

(defvar-local office-reader-thumbnails--source nil "Document buffer of a thumbnails buffer.")

(defun office-reader-thumbnails-visit ()
  "Visit the page at point."
  (interactive)
  (office-reader--jump-from-list office-reader-thumbnails--source nil))

(defvar-keymap office-reader-thumbnails-mode-map
  "RET" #'office-reader-thumbnails-visit
  "<mouse-1>" #'office-reader-thumbnails-visit
  "n" #'next-line
  "p" #'previous-line)

(define-derived-mode office-reader-thumbnails-mode special-mode "Office-Pages"
  "Page thumbnails of an office document.")

(defun office-reader-page-thumbnails ()
  "List the pages, as small images when the frame can show them."
  (interactive)
  (office-reader--require-doc)
  (let ((src (current-buffer))
        (images (office-reader--can-display-images-p))
        (count office-reader--page-count)
        (buf (get-buffer-create (format "*Pages of %s*" (buffer-name)))))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (office-reader-thumbnails-mode)
        (setq office-reader-thumbnails--source src)
        (dotimes (page count)
          (let ((start (point)))
            (insert (format "%4d " (1+ page)))
            (when images
              (let ((data (with-current-buffer src
                            (office-reader--render-data page 0.2 0 office-reader--dark-p 1.0))))
                (insert-image (create-image (cdr data) (car data) t))))
            (insert "\n")
            (add-text-properties start (point)
                                 (list 'office-reader-page page 'mouse-face 'highlight))))
        (goto-char (point-min))))
    (pop-to-buffer buf)
    buf))

;;;; Search

(defvar-local office-reader-search--hits nil "Hits of the last `office-reader-occur'.")
(defvar-local office-reader-search--index -1 "Index into `office-reader-search--hits'.")
(defvar-local office-reader-occur--source nil "Document buffer of an occur buffer.")

(defun office-reader-occur-visit ()
  "Visit the match at point."
  (interactive)
  (office-reader--jump-from-list office-reader-occur--source nil))

(defun office-reader-occur-visit-other-window ()
  "Show the match at point, staying in the occur buffer."
  (interactive)
  (office-reader--jump-from-list office-reader-occur--source t))

(defvar-keymap office-reader-occur-mode-map
  "RET" #'office-reader-occur-visit
  "o" #'office-reader-occur-visit-other-window
  "<mouse-1>" #'office-reader-occur-visit
  "n" #'next-line
  "p" #'previous-line)

(define-derived-mode office-reader-occur-mode special-mode "Office-Occur"
  "Search matches in an office document."
  (setq-local truncate-lines t))

(defun office-reader-occur (query &optional case-sensitive)
  "List matches of QUERY; with prefix argument CASE-SENSITIVE."
  (interactive (list (read-string "Search document: ") current-prefix-arg))
  (office-reader--require-doc)
  (when (string-empty-p query)
    (user-error "Empty search query"))
  (let* ((src (current-buffer))
         (hits (office-reader-backend-search office-reader-format office-reader--doc query
                                             (and case-sensitive t) office-reader-search-limit))
         (buf (get-buffer-create (format "*Occur: %s*" (buffer-name)))))
    (setq office-reader-search--hits hits
          office-reader-search--index -1
          office-reader--highlight-rects (cl-loop for hit in hits append (nth 3 hit)))
    (when (eq office-reader--view-mode 'image)
      (office-reader--redisplay))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (office-reader-occur-mode)
        (setq office-reader-occur--source src)
        (insert (format "Matches for \"%s\" (%d):\n\n" query (length hits)))
        (pcase-dolist (`(,page ,text ,context) hits)
          (let ((start (point)))
            (insert (format "p.%-4d %s\n" (1+ page)
                            (replace-regexp-in-string "[\r\n]+" " " (or context text ""))))
            (add-text-properties start (point)
                                 (list 'office-reader-page page 'mouse-face 'highlight))))
        (goto-char (point-min))
        (forward-line 2)))
    (unless noninteractive
      (pop-to-buffer buf))
    buf))

(defun office-reader--search-step (delta)
  "Go to the match DELTA away from the current one."
  (unless office-reader-search--hits
    (user-error "No search; run `office-reader-occur' first"))
  (setq office-reader-search--index
        (mod (+ office-reader-search--index delta) (length office-reader-search--hits)))
  (let ((hit (nth office-reader-search--index office-reader-search--hits)))
    (office-reader-goto-page (1+ (car hit)))
    (message "Match %d/%d (p.%d): %s" (1+ office-reader-search--index)
             (length office-reader-search--hits) (1+ (car hit))
             (truncate-string-to-width (or (nth 2 hit) "") 60 nil nil "..."))))

(defun office-reader-search-next ()
  "Go to the next match."
  (interactive)
  (office-reader--search-step 1))

(defun office-reader-search-previous ()
  "Go to the previous match."
  (interactive)
  (office-reader--search-step -1))

;;;; Bookmarks and saveplace

(defvar-local office-reader-position-function nil
  "Function returning a plist of format-specific position details, or nil.
Stored in bookmarks and remembered places as `position'; given back to
`office-reader-restore-position-function'.")

(defvar-local office-reader-restore-position-function nil
  "Function called with the plist `office-reader-position-function' returned.")

(defvar-local office-reader-own-position nil
  "Non-nil when the format remembers its own last position (EPUB), so the
remembered-places mode leaves it alone.")

(defun office-reader-bookmark-make-record ()
  "Bookmark record of the current position."
  `((filename . ,(buffer-file-name))
    (page . ,(office-reader-current-page))
    (scale . ,(office-reader-current-scale))
    (rotation . ,(office-reader-current-rotation))
    (view-mode . ,office-reader--view-mode)
    ,@(when office-reader-position-function
        `((position . ,(funcall office-reader-position-function))))
    (handler . office-reader-bookmark-jump)))

(defun office-reader--restore-record (record)
  "Show the position RECORD (an alist as `office-reader-bookmark-make-record' makes)."
  (let-alist record
    ;; Page, zoom and view apply to paged documents (with a page cache); a grid has none.
    (when office-reader--cache
      (when (and .view-mode (not (eq .view-mode office-reader--view-mode)))
        (office-reader-set-view-mode .view-mode))
      (when .rotation (office-reader-set-rotation .rotation))
      (when .scale (office-reader-set-scale .scale))
      (office-reader-goto-page (1+ (or .page 0))))
    (when (and .position office-reader-restore-position-function)
      (funcall office-reader-restore-position-function .position))))

;;;###autoload
(defun office-reader-bookmark-jump (bookmark)
  "Jump to an office-reader BOOKMARK."
  (switch-to-buffer (find-file-noselect (bookmark-prop-get bookmark 'filename)))
  (when (derived-mode-p 'office-reader-mode)
    (office-reader--restore-record (bookmark-get-bookmark-record bookmark))))

(defun office-reader-bookmark-set ()
  "Set an Emacs bookmark at the current page."
  (interactive)
  (call-interactively #'bookmark-set))

(defun office-reader-bookmark-jump-command ()
  "Jump to an Emacs bookmark."
  (interactive)
  (call-interactively #'bookmark-jump))

(defcustom office-reader-places-file (locate-user-emacs-file "office-reader/places.eld")
  "File remembering the last position of each office document.
Kept apart from `save-place-file': its records are not buffer positions."
  :type 'file
  :group 'office-reader)

(defcustom office-reader-places-limit 400
  "Number of documents whose position `office-reader-places-file' keeps."
  :type 'natnum
  :group 'office-reader)

(defvar office-reader--places nil
  "Alist (FILE . RECORD) of remembered positions, newest first; t until read.")

(defun office-reader--places ()
  "The remembered positions, read from `office-reader-places-file' once."
  (unless (listp office-reader--places)
    (setq office-reader--places nil))
  (or office-reader--places
      (setq office-reader--places
            (when (file-readable-p office-reader-places-file)
              (condition-case err
                  (with-temp-buffer
                    (insert-file-contents office-reader-places-file)
                    (let ((data (read (current-buffer))))
                      (if (and (listp data) (cl-every (lambda (e) (and (consp e) (stringp (car e)))) data))
                          data
                        (message "office-reader: ignoring malformed %s" office-reader-places-file)
                        nil)))
                (error (message "office-reader: cannot read %s: %s"
                                office-reader-places-file (error-message-string err))
                       nil))))))

(defun office-reader--places-write ()
  "Write the remembered positions to `office-reader-places-file'."
  (when office-reader--places
    (make-directory (file-name-directory (expand-file-name office-reader-places-file)) t)
    (let ((print-length nil) (print-level nil)
          (coding-system-for-write 'utf-8))
      (with-temp-file office-reader-places-file
        (insert ";; -*- mode: lisp-data; coding: utf-8 -*-\n"
                ";; Last positions of office documents (office-reader-saveplace-mode).\n")
        (prin1 (seq-take office-reader--places office-reader-places-limit) (current-buffer))
        (insert "\n")))))

(defun office-reader-saveplace--remember ()
  "Remember this buffer's position (on kill and when Emacs exits)."
  (when (and (derived-mode-p 'office-reader-mode) (buffer-file-name)
             (or office-reader--doc office-reader-position-function)
             (not office-reader-own-position))
    (let ((file (file-truename (buffer-file-name)))
          (record (assq-delete-all 'handler (assq-delete-all 'filename
                                                              (office-reader-bookmark-make-record)))))
      (setq office-reader--places
            (cons (cons file record) (assoc-delete-all file (office-reader--places)))))))

(defun office-reader-saveplace--save-all ()
  "Remember every office buffer's position and write the places file."
  (dolist (buf (buffer-list))
    (with-current-buffer buf (office-reader-saveplace--remember)))
  (office-reader--places-write))

(defun office-reader-saveplace--kill ()
  "Remember the position of the buffer being killed and write the file."
  (when (and (derived-mode-p 'office-reader-mode) (buffer-file-name))
    (office-reader-saveplace--remember)
    (office-reader--places-write)))

(defun office-reader-saveplace--restore ()
  "Restore the remembered reading position."
  (unless office-reader-own-position
    (when-let* ((file (buffer-file-name))
                (record (cdr (assoc (file-truename file) (office-reader--places)))))
      (office-reader--restore-record record))))

(defun office-reader-saveplace--scrub-save-place-file ()
  "Drop the position records office-reader 0.1.0 wrote into `save-place-file'.
Those (FILE . ((page . N) ...)) entries make Emacs 31's saveplace fail on
every file it opens."
  (when (and (boundp 'save-place-file) (file-readable-p save-place-file))
    (let* ((data (condition-case nil
                     (with-temp-buffer
                       (insert-file-contents save-place-file)
                       (read (current-buffer)))
                   (error :unreadable)))
           (bad (lambda (e) (and (consp e) (consp (cdr e)) (consp (cadr e))
                                 (assq 'page (cdr e)) (assq 'scale (cdr e))))))
      (when (and (listp data) (cl-some bad data))
        (let ((print-length nil) (print-level nil))
          (with-temp-file save-place-file
            (insert ";;; -*- coding: utf-8; mode: lisp-data -*-\n")
            (prin1 (cl-remove-if bad data) (current-buffer))
            (insert "\n")))
        (when (boundp 'save-place-alist)
          (setq save-place-alist (cl-remove-if bad save-place-alist)))
        (message "office-reader: removed old position records from %s" save-place-file)))))

;;;###autoload
(define-minor-mode office-reader-saveplace-mode
  "Remember the reading position of office documents in `office-reader-places-file'."
  :global t
  :group 'office-reader
  (if office-reader-saveplace-mode
      (progn
        (require 'saveplace)
        (office-reader-saveplace--scrub-save-place-file)
        (add-hook 'office-reader-mode-hook #'office-reader-saveplace--restore 90)
        (add-hook 'kill-buffer-hook #'office-reader-saveplace--kill)
        (add-hook 'kill-emacs-hook #'office-reader-saveplace--save-all))
    (remove-hook 'office-reader-mode-hook #'office-reader-saveplace--restore)
    (remove-hook 'kill-buffer-hook #'office-reader-saveplace--kill)
    (remove-hook 'kill-emacs-hook #'office-reader-saveplace--save-all)))

(defun office-reader-toggle-save-place ()
  "Toggle remembering reading positions."
  (interactive)
  (office-reader-saveplace-mode 'toggle)
  (message "Remember last position: %s" (if office-reader-saveplace-mode "on" "off")))

;;;; Read-only / edit mode

(defun office-reader--install-keymap ()
  "Use the edit or view keymap according to `buffer-read-only'."
  (let ((map (if buffer-read-only office-reader--view-map office-reader--edit-map)))
    (when map
      (unless (commandp (lookup-key map [remap write-file]))
        (define-key map [remap write-file] #'office-reader-write-file))
      (unless (commandp (lookup-key map (kbd "C-S-<down-mouse-1>")))
        (define-key map (kbd "C-S-<down-mouse-1>") #'office-reader-region-select))
      (office-reader-gesture-install-map map (not buffer-read-only))
      (use-local-map map))))

(defvar office-reader-read-only-hook nil
  "Hook run in the document buffer after it switched between view and edit mode.")

(defun office-reader--sync-read-only ()
  "After `read-only-mode': switch keymaps, refresh caret and page display."
  (when (and (derived-mode-p 'office-reader-mode) office-reader--doc)
    (when (and (not buffer-read-only)
               (not (office-reader-backend-editable-p office-reader-format office-reader--doc)))
      (setq buffer-read-only t)
      (message "%s" (or (office-reader-backend-uneditable-reason office-reader-format office-reader--doc)
                        "This document cannot be edited")))
    (setq office-reader--preedit nil
          office-reader--mark-active nil)
    (if (office-reader-editing-p)
        (office-reader--refresh-edit-state)
      (setq office-reader--selection-rects nil))
    (office-reader--install-keymap)
    (force-mode-line-update)
    (office-reader--redisplay)
    (run-hooks 'office-reader-read-only-hook)))

(defun office-reader-toggle-read-only (&optional arg)
  "Toggle edit mode; with ARG, edit when ARG is positive."
  (interactive "P")
  (office-reader--require-doc)
  (read-only-mode (cond ((null arg) (if buffer-read-only -1 1))
                        ((> (prefix-numeric-value arg) 0) -1)
                        (t 1)))
  (message "%s" (if buffer-read-only "Read-only" "Editing (C-x C-q to finish)")))

(defun office-reader--require-editing ()
  "Signal unless the buffer is in edit mode."
  (office-reader--require-doc)
  (when buffer-read-only
    (user-error "Read-only document; press C-x C-q to edit")))

;;;; Edit results

(defun office-reader--refresh-edit-state ()
  "Fetch caret, selection and history state from the backend."
  (setq office-reader--edit-state
        (office-reader-backend-state office-reader-format office-reader--doc)
        office-reader--selection-rects
        (unless (plist-get office-reader--edit-state :collapsed)
          (office-reader-backend-selection-rects office-reader-format office-reader--doc))))

(defun office-reader--apply-result (result)
  "Update the buffer after a backend RESULT plist and redisplay."
  (let ((pages (plist-get result :changedPages))
        (count (plist-get result :pageCount)))
    (when pages
      (office-reader--cache-drop-pages office-reader--cache pages))
    (when (and count (/= count office-reader--page-count))
      (setq office-reader--page-count count)
      (office-reader--set-page (office-reader-current-page)))
    (setq office-reader--edit-state result
          office-reader--selection-rects
          (unless (plist-get result :collapsed)
            (office-reader-backend-selection-rects office-reader-format office-reader--doc)))
    (when-let* ((text (plist-get result :text)))
      (kill-new text))
    (let ((caret-page (plist-get (plist-get result :caret) :page)))
      (when (and caret-page (office-reader-editing-p)
                 (/= caret-page (office-reader-current-page)))
        (office-reader--set-page caret-page)
        (set-window-vscroll nil 0 t)))
    (set-buffer-modified-p (office-reader-backend-modified-p office-reader-format
                                                            office-reader--doc))
    (when (or pages (eq office-reader--view-mode 'image))
      (office-reader--redisplay))
    (office-reader--schedule-status)
    result))

(defun office-reader-insert-text (text)
  "Insert TEXT at the engine caret."
  (interactive "sInsert: ")
  (office-reader--require-editing)
  (setq office-reader--preedit nil)
  (office-reader--apply-result
   (office-reader-backend-insert-text office-reader-format office-reader--doc text)))

(defun office-reader-self-insert (n)
  "Insert the typed character N times at the engine caret."
  (interactive "p")
  (let ((char last-command-event))
    (unless (characterp char)
      (user-error "Not a character: %S" char))
    (office-reader-insert-text (make-string (max 1 n) char))))

(defun office-reader-edit-command (command &rest props)
  "Run engine caret/edit COMMAND (a string) with PROPS (plist)."
  (office-reader--require-editing)
  (office-reader--apply-result
   (office-reader-backend-edit-command office-reader-format office-reader--doc
                                       (append (list :command command) props))))

(defun office-reader--motion (command extend)
  "Run caret motion COMMAND; EXTEND or an active mark extends the selection."
  (office-reader-edit-command command :extendSelection
                              (if (or extend office-reader--mark-active) t :false)))

(defmacro office-reader--define-motions (&rest specs)
  "Define caret and selection commands from SPECS (SUFFIX ENGINE-COMMAND DOC)."
  `(progn
     ,@(cl-loop for (suffix command doc) in specs
                collect `(defun ,(intern (format "office-reader-caret-%s" suffix)) ()
                           ,(format "Move the caret %s." doc)
                           (interactive)
                           (office-reader--motion ,command nil))
                collect `(defun ,(intern (format "office-reader-select-%s" suffix)) ()
                           ,(format "Extend the selection %s." doc)
                           (interactive)
                           (office-reader--motion ,command t)))))

(office-reader--define-motions
 (forward-char "moveRight" "one character right")
 (backward-char "moveLeft" "one character left")
 (next-line "moveDown" "one line down")
 (previous-line "moveUp" "one line up")
 (forward-word "wordForward" "to the next word")
 (backward-word "wordBackward" "to the previous word")
 (word-end "wordEnd" "to the end of the word")
 (line-start "lineStart" "to the start of the line")
 (line-end "lineEnd" "to the end of the line")
 (forward-paragraph "paragraphForward" "to the end of the paragraph")
 (backward-paragraph "paragraphBackward" "to the start of the paragraph")
 (page-down "pageDown" "one page down")
 (page-up "pageUp" "one page up")
 (document-start "documentStart" "to the start of the document")
 (document-end "documentEnd" "to the end of the document"))

(defun office-reader-set-mark ()
  "Start a selection at the caret; caret motions extend it until cancelled."
  (interactive)
  (office-reader--require-editing)
  (setq office-reader--mark-active t)
  (office-reader-edit-command "collapse")
  (message "Mark set"))

(defun office-reader-cancel-selection ()
  "Collapse the selection to the caret."
  (interactive)
  (office-reader--require-editing)
  (setq office-reader--mark-active nil)
  (office-reader-edit-command "collapse"))

(defun office-reader-select-word ()
  "Select the word at the caret."
  (interactive)
  (office-reader-edit-command "selectWord"))

(defun office-reader-select-paragraph ()
  "Select the paragraph at the caret."
  (interactive)
  (office-reader-edit-command "selectParagraph"))

(defun office-reader-newline ()
  "Split the paragraph at the caret."
  (interactive)
  (office-reader-edit-command "splitParagraph"))

(defun office-reader-line-break ()
  "Insert a line break inside the paragraph."
  (interactive)
  (office-reader--require-editing)
  (user-error "office-reader: the %s engine has no in-paragraph line break; use RET for a new paragraph"
              office-reader-format))

(defun office-reader-delete-backward ()
  "Delete the selection or the character before the caret."
  (interactive)
  (office-reader-edit-command "deleteBackward"))

(defun office-reader-delete-forward ()
  "Delete the selection or the character after the caret."
  (interactive)
  (office-reader-edit-command "deleteForward"))

(defun office-reader-table-next-cell ()
  "Move to the next table cell."
  (interactive)
  (office-reader-edit-command "navigateTableCell" :direction "next"))

(defun office-reader-table-previous-cell ()
  "Move to the previous table cell."
  (interactive)
  (office-reader-edit-command "navigateTableCell" :direction "previous"))

(defun office-reader-cell-block ()
  "Select the contents of the table cell holding the caret."
  (interactive)
  (office-reader--require-editing)
  (unless (plist-get (plist-get office-reader--edit-state :caret) :cellBounds)
    (user-error "The caret is not in a table cell"))
  (office-reader-edit-command "selectAll"))

;;;; Engine commands, undo and clipboard

(defvar-local office-reader-apply-result-function #'office-reader--apply-result
  "Function that applies an engine command's result plist to the buffer.
Formats that are not paged, such as the grid, set their own.")

(defvar office-reader-execute-functions nil
  "Abnormal hook run after an engine command ran and its result was applied.
Each function takes (ID PARAMS RESULT REQUESTS) in the document buffer, where
REQUESTS are the UI requests the command queued; `office-reader-results' uses
it to open the dialogs the command asked for and to show the data it returned.")

(cl-defgeneric office-reader-backend-ui-requests (_format _doc)
  "UI requests the last engine command queued, as a list of plists.
Each has a `:kind' (\"dialog\", \"message\", ...); reading them empties the
queue.  Backends without such requests return nil."
  nil)

(cl-defgeneric office-reader-backend-command-enabled (_format _doc)
  "Hash table of engine command id to whether the engine enables it, or nil.
nil means the engine reports no state and every command is enabled."
  nil)

(cl-defgeneric office-reader-backend-toggle-source (_format _doc)
  "Plist of the engine's formatting state at the caret, for toggle commands.
Keys are read through `office-reader-commands--toggles'; nil when unknown."
  nil)

(defun office-reader-enabled-table (commands)
  "Hash table of id to enabled state from the engine catalog COMMANDS (plists)."
  (let ((table (make-hash-table :test #'equal)))
    (dolist (command commands table)
      (puthash (plist-get command :id)
               (not (memq (plist-get command :enabled) '(nil :false))) table))))

(defun office-reader-execute (id &optional params)
  "Run engine command ID with PARAMS (plist) and apply the result."
  (office-reader--require-doc)
  (let* ((raw (condition-case err
                  (office-reader-backend-execute office-reader-format office-reader--doc
                                                 id params)
                (rust-error
                 (user-error "office-reader: %s command %s failed: %s"
                             office-reader-format id (error-message-string err)))))
         (requests (office-reader-backend-ui-requests office-reader-format office-reader--doc))
         (result (funcall office-reader-apply-result-function raw)))
    (run-hook-with-args 'office-reader-execute-functions id params result requests)
    result))

(defun office-reader-undo ()
  "Undo the last edit in the engine."
  (interactive)
  (office-reader--require-editing)
  (unless (plist-get office-reader--edit-state :canUndo)
    (office-reader--refresh-edit-state))
  (if (not (plist-get office-reader--edit-state :canUndo))
      (user-error "No further undo information")
    (funcall office-reader-apply-result-function
             (office-reader-backend-undo office-reader-format office-reader--doc))))

(defun office-reader-redo ()
  "Redo the last undone edit in the engine."
  (interactive)
  (office-reader--require-editing)
  (office-reader--refresh-edit-state)
  (if (not (plist-get office-reader--edit-state :canRedo))
      (user-error "No further redo information")
    (funcall office-reader-apply-result-function
             (office-reader-backend-redo office-reader-format office-reader--doc))))

(defun office-reader-undo-history ()
  "Undo back to a step chosen from the engine's undo list."
  (interactive)
  (office-reader--require-editing)
  (let* ((labels (office-reader-backend-undo-history office-reader-format office-reader--doc))
         (choices (cl-loop for label in labels for i from 1
                           collect (cons (format "%d. %s" i label) i))))
    (unless choices
      (user-error "No undo history"))
    (let ((steps (cdr (assoc (completing-read "Undo back to: " choices nil t) choices))))
      (dotimes (_ steps)
        (funcall office-reader-apply-result-function
                 (office-reader-backend-undo office-reader-format office-reader--doc))))))

(defun office-reader-copy ()
  "Copy the selection (edit mode) or the page text (view mode)."
  (interactive)
  (if (office-reader-editing-p)
      (office-reader-execute "edit:copy")
    (office-reader-copy-page-text)))

(defun office-reader-yank ()
  "Paste the latest kill at the caret."
  (interactive)
  (office-reader--require-editing)
  (office-reader-execute "edit:paste" (list :text (current-kill 0))))

;;;; Saving

(defun office-reader--write-contents-sync ()
  "Write the document through its engine and wait for it.
The engine writes the real file (symbolic links are followed, so links stay
links) at the path it opened, which keeps incremental updates (PDF
signatures stay valid).  The save format comes from the visited name, so a
link named data.csv to an extensionless blob still saves as CSV.  Engines
may replace the file (temp file and rename), so the file's permissions are
restored afterwards; hard links to the old file are not kept.  The original
is first copied aside, beside it, and copied back if the engine fails, so a
refused or failed save never loses it.  Backups copy rather than rename for
the same reason."
  (when-let* ((pending office-reader--pending-save-as))
    (when (fboundp 'office-reader-jobs-drain-key)
      (office-reader-jobs-drain-key (file-truename pending)))
    (unless (and buffer-file-name
                 (equal (file-truename buffer-file-name) (file-truename pending)))
      (user-error "office-reader: save aborted because the preceding Save As did not complete")))
  (let* ((file (file-truename buffer-file-name))
         (_ (when (fboundp 'office-reader-jobs-drain-key)
              (office-reader-jobs-drain-key file)))
         (exists (file-exists-p file))
         (modes (and exists (file-modes file)))
         (safety nil)
         (safety-ready nil)
         (done nil))
    (unwind-protect
        (progn
          (when exists
            (setq safety
                  (condition-case nil
                      (make-temp-file (expand-file-name ".office-reader-safety-"
                                                        (file-name-directory file)))
                    (file-error
                     (user-error "office-reader: cannot save in %s: the folder does not allow new files"
                                 (abbreviate-file-name (file-name-directory file))))))
            (copy-file file safety t t t t)
            (setq safety-ready t))
          (let ((backup-by-copying t))
            (backup-buffer))
          (office-reader-backend-save office-reader-format office-reader--doc file
                                      (office-reader-backend-save-format
                                       office-reader-format buffer-file-name))
          (setq done t)
          ;; Some mounts (SMB, FUSE, cloud drives) refuse chmod; the save
          ;; itself succeeded, so only report it.
          (when modes
            (with-demoted-errors "office-reader: keeping file permissions: %S"
              (set-file-modes file modes))))
      (when (and safety (file-exists-p safety))
        (if (and (not done) safety-ready)
            (condition-case restore-err
                (progn
                  (copy-file safety file t t t t)
                  (ignore-errors (delete-file safety)))
              (error
               (message "office-reader: could not restore %s (%s); original safety copy kept at %s"
                        file (error-message-string restore-err) safety)))
          (ignore-errors (delete-file safety))))))
  (set-visited-file-modtime)
  (set-buffer-modified-p nil)
  t)

(defun office-reader--async-save-p ()
  "Non-nil when saving the current buffer should run as a background job."
  (and office-reader-async-save
       (not noninteractive)
       (not office-reader-synchronous)
       (office-reader-backend-async-save-p office-reader-format buffer-file-name)))

(defvar-local office-reader--save-gen 0
  "Monotonic generation counter incremented on each Save As or revert.")

(defvar-local office-reader--pending-save-as nil
  "Target file path of an in-flight async Save As, or nil.")

(defun office-reader--clear-pending-save-as ()
  "Drain and clear any in-flight async Save As target on the current buffer."
  (when-let* ((pending office-reader--pending-save-as))
    (when (fboundp 'office-reader-jobs-drain-key)
      (office-reader-jobs-drain-key (file-truename pending)))
    (setq office-reader--pending-save-as nil)))

(defun office-reader--saved (buffer file doc format &optional gen)
  "Record that the save of DOC to FILE ended: refresh BUFFER, if it still shows it."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and (eq office-reader--doc doc)
                 (or (null gen) (eql office-reader--save-gen gen)))
        (when (and buffer-file-name (equal (file-truename buffer-file-name) file))
          (set-visited-file-modtime))
        (set-buffer-modified-p (office-reader-backend-modified-p format doc))))))

(defun office-reader--start-save (job buffer doc format file save-format &optional visit-file gen)
  "Start JOB, the save of DOC (shown by BUFFER) to FILE.
The engine snapshots the document here, on the main thread; a worker encodes
and replaces the file, leaving the original in place when it fails or is
cancelled.  When VISIT-FILE is non-nil, update BUFFER's visited file name only
after the save succeeds.  A format that cannot save from a snapshot saves right
here."
  (unless (and (buffer-live-p buffer)
               (eq (buffer-local-value 'office-reader--doc buffer) doc)
               (or (null gen)
                   (eql (buffer-local-value 'office-reader--save-gen buffer) gen))
               (or visit-file
                   (let ((cur (buffer-local-value 'buffer-file-name buffer)))
                     (and cur (equal (file-truename cur) file)))))
    (error "office-reader: save superseded by a newer Save As or revert"))
  (let ((started (office-reader-backend-save-async format doc file save-format)))
    (cond
     (started
      (office-reader-jobs-attach
       job format (car started)
       (lambda (_job)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (when (and (eq office-reader--doc doc)
                        (or (null gen) (eql office-reader--save-gen gen))
                        (or visit-file
                            (and buffer-file-name
                                 (equal (file-truename buffer-file-name) file))))
               (funcall (cdr started))
               (when visit-file
                 (let ((change-major-mode-with-file-name nil))
                   (set-visited-file-name visit-file t t)))
               (office-reader--saved buffer file doc format gen)))))))
     (t
      (let ((office-reader-jobs--current job))
        (with-current-buffer buffer
          (if visit-file
              (let ((change-major-mode-with-file-name nil)
                    (previous buffer-file-name)
                    (office-reader--save-source-file buffer-file-name)
                    (saved nil))
                (set-visited-file-name visit-file t t)
                (unwind-protect
                    (progn (office-reader--write-contents-sync) (setq saved t))
                  (unless saved
                    (set-visited-file-name previous t t))))
            (office-reader--write-contents-sync))))
      (office-reader-jobs-succeed job)))))

(defun office-reader--write-contents-async (&optional target-file)
  "Save the current buffer's document in the background (see `office-reader-async-save').
The buffer is backed up as a normal save does, then a job writes the file
beside it and renames it over the original, so a failed or cancelled save
keeps the original.  The buffer stays modified until the job ends, and stays
modified after it when the document was edited meanwhile: the file then holds
the document as it was when the save started.  A second save of the same file
waits for the first.  When TARGET-FILE is non-nil (Save As), the buffer visits
TARGET-FILE only after the background write succeeds."
  (let* ((buffer (current-buffer))
         (doc office-reader--doc)
         (format office-reader-format)
         (gen (if target-file (cl-incf office-reader--save-gen) office-reader--save-gen))
         (dest (or target-file office-reader--pending-save-as buffer-file-name))
         (file (file-truename dest))
         (save-format (office-reader-backend-save-format format dest))
         (cleanup (when target-file
                    (setq office-reader--pending-save-as target-file)
                    (lambda ()
                      (when (buffer-live-p buffer)
                        (with-current-buffer buffer
                          (when (eql office-reader--save-gen gen)
                            (setq office-reader--pending-save-as nil))))))))
    (unless (or target-file office-reader--pending-save-as)
      (let ((backup-by-copying t))
        (backup-buffer)))
    (office-reader-jobs-run
     (format "Save %s" (file-name-nondirectory file))
     (lambda (job) (office-reader--start-save job buffer doc format file save-format target-file gen))
     :key file :buffer buffer :file file :cleanup cleanup)
    t))

(defun office-reader--write-contents ()
  "Write the document through its engine (`write-contents-functions').
In an interactive session the write is a background job (see
`office-reader--write-contents-async'); otherwise it waits (see
`office-reader--write-contents-sync')."
  (when office-reader--doc
    (if (office-reader--async-save-p)
        (office-reader--write-contents-async)
      (office-reader--write-contents-sync))))

(defun office-reader-save ()
  "Save the document to its file in the format its name says."
  (interactive)
  (office-reader--require-doc)
  (let ((was-modified (buffer-modified-p))
        (saved nil))
    (set-buffer-modified-p t)
    (unwind-protect
        (progn (save-buffer) (setq saved t))
      (unless saved
        (set-buffer-modified-p was-modified)))))

(defvar office-reader--save-source-file nil
  "Original visited file path during `office-reader-write-file' (Save As).")

(defun office-reader-write-file (file &optional confirm)
  "Save the document to FILE and visit it.
When CONFIRM is non-nil (always true when called interactively), ask before
replacing an existing file."
  (interactive (list (read-file-name "Save as: " nil nil nil
                                     (and buffer-file-name
                                          (file-name-nondirectory buffer-file-name)))
                     t))
  (office-reader--require-doc)
  (let* ((target (expand-file-name file))
         (change-major-mode-with-file-name nil))
    (when (and confirm
               (file-exists-p target)
               (not (y-or-n-p (format "%s exists; replace it? "
                                      (abbreviate-file-name target)))))
      (user-error "Not replaced"))
    (if (and office-reader-async-save
             (not noninteractive)
             (not office-reader-synchronous)
             (office-reader-backend-async-save-p office-reader-format target))
        (office-reader--write-contents-async target)
      (office-reader--clear-pending-save-as)
      (let ((previous buffer-file-name)
            (office-reader--save-source-file buffer-file-name)
            (saved nil))
        (cl-incf office-reader--save-gen)
        (set-visited-file-name target t t)
        (unwind-protect
            (progn (office-reader-save) (setq saved t))
          (unless saved
            (set-visited-file-name previous t t)))))))

;;;; Mouse

(defun office-reader--event-page-coords (event &optional use-end)
  "Page coordinates (X . Y) of mouse EVENT on the page image, or nil.
When USE-END is non-nil, read `(event-end EVENT)' instead of `(event-start EVENT)'."
  (let* ((posn (if use-end (event-end event) (event-start event)))
         (xy (and (consp posn) (posn-object-x-y posn)))
         (img (and (consp posn) (posn-image posn))))
    (when (and xy img)
      (let* ((scale (office-reader-current-scale (posn-window posn)))
             (origin (and (consp img) (plist-get (cdr img) :office-reader-trim-origin)))
             (ox (if origin (car origin) 0.0))
             (oy (if origin (cdr origin) 0.0)))
        (cons (/ (+ (car xy) ox) scale) (/ (+ (cdr xy) oy) scale))))))

(defun office-reader--hit (event extend)
  "Move the caret to the page point of EVENT; EXTEND the selection."
  (when (office-reader-reading--active-p)
    (user-error "Switch to 1-pane single-page view to edit directly on the page"))
  (when-let* ((xy (office-reader--event-page-coords event)))
    (office-reader--apply-result
     (office-reader-backend-hit-test office-reader-format office-reader--doc
                                     (office-reader-current-page (posn-window (event-start event)))
                                     (car xy) (cdr xy) (and extend t)))))

(defun office-reader-mouse-set-caret (event)
  "Place the caret where EVENT clicked; dragging selects."
  (interactive "e")
  (office-reader--require-editing)
  (setq office-reader--mark-active nil)
  (office-reader--hit event nil)
  (let ((dragged nil)
        (last-ev event))
    (track-mouse
      (let (ev)
        (while (progn (setq ev (read-event))
                      (mouse-movement-p ev))
          (setq dragged t last-ev ev)
          (office-reader--hit ev t))))
    (when (and dragged (bound-and-true-p office-reader-selection-popup))
      (office-reader-selection-action-menu nil last-ev))))

(defun office-reader-mouse-extend-selection (event)
  "Extend the selection to where EVENT clicked."
  (interactive "e")
  (office-reader--require-editing)
  (office-reader--hit event t))

(defun office-reader-mouse-select-word (event)
  "Select the word where EVENT clicked."
  (interactive "e")
  (office-reader--require-editing)
  (office-reader--hit event nil)
  (office-reader-select-word))

(defun office-reader-mouse-select-paragraph (event)
  "Select the paragraph where EVENT clicked."
  (interactive "e")
  (office-reader--require-editing)
  (office-reader--hit event nil)
  (office-reader-select-paragraph))

;;;; IME preedit (macOS NS and Emacs input methods)

(defun office-reader--ime-target-p ()
  "Non-nil when IME composition should draw on the page."
  (and (derived-mode-p 'office-reader-mode)
       (office-reader-editing-p)
       (eq office-reader--view-mode 'image)
       (not (and (fboundp 'ns-in-echo-area) (ns-in-echo-area)))))

(defun office-reader--set-preedit (text &optional cursor)
  "Show IME preedit TEXT at the caret (nil clears it).
CURSOR is how many characters into TEXT the input method's cursor stands."
  (setq office-reader--preedit (and text (not (string-empty-p text)) text)
        office-reader--preedit-cursor (and office-reader--preedit cursor
                                           (min cursor (length office-reader--preedit))))
  (office-reader--display-image))

(defvar ns-working-text)

(defun office-reader--ns-put-working-text (orig &rest args)
  "Around `ns-put-working-text' (ORIG with ARGS): draw preedit on the page."
  (if (office-reader--ime-target-p)
      (office-reader--set-preedit (and (boundp 'ns-working-text) ns-working-text))
    (apply orig args)))

(defun office-reader--ns-unput-working-text (orig &rest args)
  "Around `ns-unput-working-text' (ORIG with ARGS): clear page preedit."
  (if (office-reader--ime-target-p)
      (office-reader--set-preedit nil)
    (apply orig args)))

;;; Emacs input methods (Quail, Hangul, ...) compose in a scratch buffer: the page
;;; buffer's text is only a placeholder, so the composition is drawn on the page.

(defvar-local office-reader--real-input-method nil
  "The activated input method function the page wraps, or nil.")

(defvar office-reader--compose-source nil
  "The page buffer a composition is for, while the scratch buffer composes it.")

(defun office-reader--compose-changed (&rest _)
  "After the scratch buffer changed: draw what it holds as the preedit."
  (when (buffer-live-p office-reader--compose-source)
    (let ((text (buffer-string))
          (cursor (- (point) (point-min))))
      (with-current-buffer office-reader--compose-source
        (office-reader--set-preedit text cursor)))))

;; Quail edits its buffer inside `with-silent-modifications', which before
;; Emacs 31 (bug#70541) also turned off the change hooks the page's preedit
;; follows.  While composing on a page, its translation runs with them on.
(defun office-reader--quail-with-hooks (orig &rest args)
  "Run ORIG with ARGS and the change hooks on, as Emacs 31's quail does."
  (let ((inhibit-modification-hooks nil))
    (apply orig args)))

(defun office-reader--quail-hooks-on ()
  "Keep the change hooks on inside quail's translation loops."
  (dolist (fn '(quail-start-translation quail-start-conversion))
    (when (fboundp fn)
      (advice-add fn :around #'office-reader--quail-with-hooks '((depth . 100))))))

(defun office-reader--quail-hooks-off ()
  "Undo `office-reader--quail-hooks-on'."
  (dolist (fn '(quail-start-translation quail-start-conversion))
    (advice-remove fn #'office-reader--quail-with-hooks)))

(defun office-reader--input-method (key)
  "Run the activated input method on KEY, composing on the page.
The input method works in a scratch buffer whose text the page draws as
the preedit; what it leaves there is committed to the document, and the
events it returns are typed as usual."
  (let ((source (current-buffer))
        (real office-reader--real-input-method)
        (compose (get-buffer-create " *office-reader-compose*"))
        (inputs (mapcar (lambda (var) (cons var (symbol-value var)))
                        '(current-input-method current-input-method-title
                          quail-current-package))))
    (if (not (office-reader--ime-target-p))
        (funcall real key)
      (let (events committed)
        (with-current-buffer compose
          (erase-buffer)
          (setq-local office-reader--compose-source source)
          (dolist (input inputs)
            (set (make-local-variable (car input)) (cdr input)))
          (add-hook 'after-change-functions #'office-reader--compose-changed nil t)
          (office-reader--quail-hooks-on)
          (unwind-protect (setq events (funcall real key))
            (office-reader--quail-hooks-off)
            (setq committed (buffer-string))
            (erase-buffer)
            (kill-local-variable 'after-change-functions)))
        (office-reader--set-preedit nil)
        (unless (string-empty-p committed)
          (office-reader-insert-text committed))
        events))))

(defun office-reader-setup-input-method ()
  "Let the Emacs input methods compose on the page of the current buffer.
Run from a format mode that draws the preedit; it follows each activation."
  (add-hook 'input-method-activate-hook #'office-reader--wrap-input-method nil t)
  (add-hook 'input-method-deactivate-hook #'office-reader--unwrap-input-method nil t)
  (when current-input-method
    (office-reader--wrap-input-method)))

(defun office-reader--wrap-input-method ()
  "After an input method was activated in a page buffer: compose on the page."
  (when (and input-method-function
             (not (eq input-method-function #'office-reader--input-method)))
    (setq office-reader--real-input-method input-method-function
          input-method-function #'office-reader--input-method)))

(defun office-reader--unwrap-input-method ()
  "After the input method was deactivated: forget the one the page wrapped."
  (setq office-reader--real-input-method nil))

(with-eval-after-load 'ns-win
  (advice-add 'ns-put-working-text :around #'office-reader--ns-put-working-text)
  (advice-add 'ns-unput-working-text :around #'office-reader--ns-unput-working-text))

;;;; Base keymaps (format keymaps from the command map are children)

(defvar-keymap office-reader-view-base-map
  :doc "Bindings every view keymap has besides the command map's."
  "<wheel-down>" #'office-reader-scroll-down
  "<wheel-up>" #'office-reader-scroll-up
  "C-<wheel-up>" #'office-reader-zoom-in-quick
  "C-<wheel-down>" #'office-reader-zoom-out-quick)

(defvar-keymap office-reader-edit-base-map
  :doc "Bindings every edit keymap has; it does not inherit the view keymap."
  "<remap> <self-insert-command>" #'office-reader-self-insert
  "<remap> <undo>" #'office-reader-undo
  "<remap> <undo-only>" #'office-reader-undo
  "<remap> <advertised-undo>" #'office-reader-undo
  "<remap> <undo-redo>" #'office-reader-redo
  "<remap> <undo-fu-only-undo>" #'office-reader-undo
  "<remap> <undo-fu-only-redo>" #'office-reader-redo
  "<remap> <undo-tree-undo>" #'office-reader-undo
  "<remap> <undo-tree-redo>" #'office-reader-redo
  "<remap> <evil-undo>" #'office-reader-undo
  "<remap> <evil-redo>" #'office-reader-redo
  "<remap> <vundo>" #'office-reader-undo-history
  "<remap> <yank>" #'office-reader-yank
  "<remap> <kill-ring-save>" #'office-reader-copy
  "<remap> <newline>" #'office-reader-newline
  "<remap> <delete-backward-char>" #'office-reader-delete-backward
  "<remap> <delete-char>" #'office-reader-delete-forward
  "<remap> <forward-char>" #'office-reader-caret-forward-char
  "<remap> <backward-char>" #'office-reader-caret-backward-char
  "<remap> <next-line>" #'office-reader-caret-next-line
  "<remap> <previous-line>" #'office-reader-caret-previous-line
  "<remap> <move-beginning-of-line>" #'office-reader-caret-line-start
  "<remap> <move-end-of-line>" #'office-reader-caret-line-end
  "DEL" #'office-reader-delete-backward
  "C-x C-s" #'save-buffer
  "<down-mouse-1>" #'office-reader-mouse-set-caret
  "<mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "S-<down-mouse-1>" #'office-reader-mouse-extend-selection
  "<double-mouse-1>" #'office-reader-mouse-select-word
  "<triple-mouse-1>" #'office-reader-mouse-select-paragraph
  "<wheel-down>" #'office-reader-scroll-down
  "<wheel-up>" #'office-reader-scroll-up)

;;;; Mode

(cl-defgeneric office-reader-backend-status (_format _doc)
  "Short text for the mode line (word count, language ...) or nil.
Backends return it only where the engine provides it."
  nil)

(defvar-local office-reader--status nil "Mode-line status text from the backend.")
(defvar-local office-reader--status-timer nil "Idle timer that refreshes `office-reader--status'.")

(defun office-reader--refresh-status (buffer)
  "Read the backend status of BUFFER into its mode line."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq office-reader--status-timer nil)
      (when office-reader--doc
        (setq office-reader--status
              (condition-case nil
                  (office-reader-backend-status office-reader-format office-reader--doc)
                (error nil)))
        (force-mode-line-update)))))

(defun office-reader--schedule-status ()
  "Refresh the status after Emacs has been idle for a moment."
  (when (and office-reader--doc (not (timerp office-reader--status-timer)))
    (setq office-reader--status-timer
          (run-with-idle-timer 0.8 nil #'office-reader--refresh-status (current-buffer)))))

(defun office-reader-zoom-set (percent)
  "Set the zoom to PERCENT of the page size."
  (interactive (list (read-number "Zoom (%): " (round (* 100 (office-reader-current-scale))))))
  (unless (> percent 0) (user-error "Zoom must be a positive percentage"))
  (office-reader-set-scale (/ percent 100.0)))

(defvar-keymap office-reader--zoom-click-map
  :doc "Mouse map of the zoom percentage in the mode line."
  "<mode-line> <mouse-1>" #'office-reader-zoom-set)

(defun office-reader-status-button (text help command)
  "TEXT as a mode-line button with HELP that runs COMMAND on mouse-1."
  (propertize text
              'mouse-face 'mode-line-highlight
              'help-echo help
              'local-map (let ((map (make-sparse-keymap)))
                           (define-key map [mode-line mouse-1] command)
                           map)))

(defun office-reader--mode-line ()
  "Mode-line position: page, clickable zoom, view and read/edit state, status."
  (concat (format " P%d/%d" (1+ (office-reader-current-page)) (max 1 office-reader--page-count))
          (propertize (format " %d%%" (round (* 100 (office-reader-current-scale))))
                      'mouse-face 'mode-line-highlight
                      'help-echo "mouse-1: set the zoom"
                      'local-map office-reader--zoom-click-map)
          (format "[%s][%s]" (if (eq office-reader--view-mode 'image) "IMG" "TXT")
                  (if buffer-read-only "RO" "EDIT"))
          (and office-reader--status (concat " " office-reader--status))))

(defun office-reader--open-file (file)
  "Open FILE with the buffer's backend, asking for a password up to 3 times."
  (let ((password office-reader--password)
        (attempts 0)
        doc)
    (while (not doc)
      (condition-case err
          (setq doc (office-reader-backend-open office-reader-format file password))
        (office-reader-password-required
         (setq office-reader--password nil)
         (when (or noninteractive (>= attempts 3))
           (signal (car err) (cdr err)))
         (setq attempts (1+ attempts)
               password (read-passwd (format "Password for %s: " (file-name-nondirectory file)))
               office-reader--password password))))
    doc))

(defun office-reader--load-document ()
  "Open the visited file and show it."
  (let ((file (buffer-file-name)))
    (unless (and file (file-exists-p file))
      (user-error "Buffer is not visiting an existing file"))
    (office-reader--clear-window-overlays)
    (setq office-reader--doc (office-reader--open-file (file-truename file))
          office-reader--page-count (office-reader-backend-page-count office-reader-format
                                                                      office-reader--doc)
          office-reader--cache (office-reader--cache-create)
          office-reader--edit-state nil
          office-reader--selection-rects nil
          office-reader--highlight-rects nil)
    (office-reader--set-page (office-reader-current-page))
    (setq buffer-read-only t)
    (set-buffer-modified-p nil)
    (office-reader--install-keymap)
    (office-reader--schedule-status)
    (if (and (not (eq office-reader-default-view 'text)) (office-reader--can-display-images-p))
        (progn (setq office-reader--view-mode 'image)
               (office-reader--show-placeholder)
               (office-reader--set-scale-value
                (office-reader--compute-fit-scale office-reader-default-fit))
               (office-reader--display-image))
      (setq office-reader--view-mode 'text)
      (office-reader-text-render))))

(defun office-reader--confirm-revert (noconfirm)
  "Return non-nil when reverting the current buffer is allowed.
Before returning non-nil, drain any in-flight background save on this file."
  (when (or noconfirm
            (not (buffer-modified-p))
            (yes-or-no-p (format "Revert buffer from file %s? "
                                 (or buffer-file-name (buffer-name)))))
    (office-reader--clear-pending-save-as)
    (when (and buffer-file-name (fboundp 'office-reader-jobs-drain-key))
      (office-reader-jobs-drain-key (file-truename buffer-file-name)))
    t))

(defun office-reader--revert-buffer (_ignore-auto noconfirm)
  "Reload the document from disk."
  (when (office-reader--confirm-revert noconfirm)
    (cl-incf office-reader--save-gen)
    (office-reader--load-document)))

(define-derived-mode office-reader-mode special-mode "Office"
  "Parent mode of the office-reader format modes.
Format modes call `office-reader-setup' from their body."
  ;; `define-derived-mode' parents the map to `special-mode-map' whenever it has no
  ;; parent; format keymaps carry their own bindings and must not inherit it.
  (set-keymap-parent office-reader-mode-map nil)
  (setq-local buffer-read-only t)
  (setq-local require-final-newline nil)
  ;; The buffer text is a placeholder or a text rendering, never the file.
  (setq-local create-lockfiles nil)
  (auto-save-mode -1)
  (setq-local revert-buffer-function #'office-reader--revert-buffer)
  (setq-local bookmark-make-record-function #'office-reader-bookmark-make-record)
  (setq-local imenu-create-index-function #'office-reader-imenu-create-index)
  (setq-local imenu-default-goto-function #'office-reader-imenu-goto)
  (setq-local mode-line-position '((:eval (office-reader--mode-line))))
  (setq-local office-reader--dark-p office-reader-global-dark-mode)
  (add-hook 'write-contents-functions #'office-reader--write-contents nil t)
  (add-hook 'read-only-mode-hook #'office-reader--sync-read-only nil t)
  (add-hook 'window-size-change-functions #'office-reader--window-change nil t)
  (add-hook 'window-buffer-change-functions #'office-reader--window-change nil t)
  (add-hook 'kill-buffer-hook #'office-reader--clear-window-overlays nil t)
  (add-hook 'pre-command-hook #'office-reader-gesture--arm-hold nil t))

(defun office-reader-setup (format view-map edit-map)
  "Set the buffer up for FORMAT with VIEW-MAP and EDIT-MAP and load the file."
  (setq office-reader-format format
        office-reader--view-map view-map
        office-reader--edit-map edit-map)
  (office-reader-require-module format)
  (when office-reader-global-dark-mode
    (office-reader-dark-mode 1))
  (auto-revert-mode 1)
  (when (buffer-file-name)
    (office-reader--load-document)))

(provide 'office-reader-core)
(require 'office-reader-gesture)
;;; office-reader-core.el ends here
