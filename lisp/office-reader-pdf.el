;;; office-reader-pdf.el --- PDF view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-pdf-mode' shows PDF documents with the pdfcraft engine
;; (module `office-reader-pdf-dyn') and edits them: annotations, existing
;; text, form fields, pages, redaction and the rest of the engine's tools.
;;
;; A PDF has no text caret.  The mouse selects text glyph by glyph (in view
;; and edit mode), a drag also gives the geometry of drawn comments and
;; fields, and a click in edit mode on a form field fills it.  Command map
;; ids run the engine tool that automates them; `office-reader-pdf-command-tools'
;; adapts the ids the engine has no headless tool for, and tool arguments
;; nobody supplied are read from the tool's JSON Schema.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'pp)
(require 'subr-x)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)

(declare-function office-reader-pdf-dyn-open "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-open-with-password "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-page-count "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-page-size "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-render-page-view "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-text "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-glyph-rects "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-glyph-at "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-word-at "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-line-rects "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-find "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-outline "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-info "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-execute "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-execute-view "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-save-attachment "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-save-revision "office-reader-pdf-dyn")
(declare-function office-reader-pdf--follow-link-at "office-reader-pdf-objects")
(declare-function office-reader-gesture-press "office-reader-gesture")
(declare-function office-reader-gesture-tap "office-reader-gesture")
(declare-function office-reader-pdf--content-at "office-reader-pdf-objects")
(declare-function office-reader-pdf--content-press "office-reader-pdf-objects")
(declare-function office-reader-pdf-apply-preferences "office-reader-pdf-objects")
(declare-function office-reader-pdf--initial-preferences "office-reader-pdf-objects")
(declare-function office-reader-pdf-dyn-tools "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-undo "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-redo "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-undo-label "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-redo-label "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-modified-p "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-save "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-hit-test "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-prepare-page "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-set-script-font "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-script-fonts "office-reader-pdf-dyn")

;;;; Per-document state

(cl-defstruct (office-reader-pdf--state (:constructor office-reader-pdf--state-create))
  "What the PDF adapter keeps beside the engine document."
  (selection nil :documentation "Text selection (PAGE ANCHOR FOCUS) in glyph indexes, or nil.")
  (click nil :documentation "Last mouse press (PAGE X Y) in page points, or nil.")
  (drag nil :documentation "Points (X . Y) of the last drag on its page, in order.")
  (undo nil :documentation "Labels of the engine's undo steps, newest first.")
  (redo nil :documentation "Labels of undone steps, newest first.")
  (layout nil :documentation "Page layout plist (:columns :cover :gaps :continuous), or nil for one page.")
  (content nil :documentation "The selected added text or image: its `content_list' plist, or nil.")
  (images (make-hash-table :test #'equal) :documentation "Page PNGs of the composite layouts and cached lists."))

(defvar office-reader-pdf--states (make-hash-table :test #'eq :weakness 'key)
  "Adapter state of each open document.")

(defun office-reader-pdf--state (doc)
  "Adapter state of DOC."
  (or (gethash doc office-reader-pdf--states)
      (puthash doc (office-reader-pdf--state-create) office-reader-pdf--states)))

;;;; Engine calls

(defun office-reader-pdf--json (string)
  "Parse module JSON STRING into plists and lists."
  (json-parse-string string :object-type 'plist :array-type 'list
                     :null-object nil :false-object nil))

(defcustom office-reader-pdf-author ""
  "Author name written into the comments, replies and status changes you make.
Empty uses the engine's default."
  :type 'string :group 'office-reader)

(defcustom office-reader-pdf-javascript t
  "Non-nil runs the JavaScript of form fields (Acrobat's Enable JavaScript)."
  :type 'boolean :group 'office-reader
  :set (lambda (symbol value)
         (set-default symbol value)
         (when (fboundp 'office-reader-pdf-apply-preferences)
           (office-reader-pdf-apply-preferences))))

(defcustom office-reader-pdf-reading-colors 'off
  "Colours the document is read in (Acrobat's Replace Document Colors).
`custom' uses `office-reader-pdf-reading-text-color' on
`office-reader-pdf-reading-background-color'.  A view setting: the file does not change."
  :type '(choice (const off) (const black-on-white) (const white-on-black)
                 (const yellow-on-black) (const green-on-black) (const custom))
  :group 'office-reader
  :set (lambda (symbol value)
         (set-default symbol value)
         (when (fboundp 'office-reader-pdf-apply-preferences)
           (office-reader-pdf-apply-preferences))))

(defcustom office-reader-pdf-reading-text-color "#ffffff"
  "Text colour of the `custom' reading colours, as #RRGGBB."
  :type 'string :group 'office-reader)

(defcustom office-reader-pdf-reading-background-color "#000000"
  "Background colour of the `custom' reading colours, as #RRGGBB."
  :type 'string :group 'office-reader)

(defvar office-reader-pdf--view-only nil
  "Non-nil while engine tools run for a read-only buffer: a tool that edits is refused.")

(defun office-reader-pdf--with-author (tool params)
  "PARAMS of TOOL with `office-reader-pdf-author' as the author when the tool takes one."
  (if (and (not (string-empty-p office-reader-pdf-author))
           (not (plist-member params :author))
           (plist-member (plist-get (plist-get (office-reader-pdf--tool tool) :input_schema)
                                    :properties)
                         :author))
      (append params (list :author office-reader-pdf-author))
    params))

(defun office-reader-pdf--call (doc tool params)
  "Run engine TOOL on DOC with PARAMS and parse the result.
PARAMS is a plist with vectors for arrays.  With `office-reader-pdf--view-only'
a tool that changes DOC is taken back by the engine and signals an error."
  (let ((params (office-reader-pdf--with-author tool params)))
    (office-reader-pdf--json
     (funcall (if office-reader-pdf--view-only
                  #'office-reader-pdf-dyn-execute-view
                #'office-reader-pdf-dyn-execute)
              doc tool (if params (json-serialize params) "{}")))))

(defvar office-reader-pdf--tools nil
  "Engine tools by name: plists (:command :read_only :input_schema ...).")

(defun office-reader-pdf--tools ()
  "Hash table of the engine's tools by name."
  (or office-reader-pdf--tools
      (let ((table (make-hash-table :test #'equal)))
        (dolist (tool (office-reader-pdf--json (office-reader-pdf-dyn-tools)))
          (puthash (plist-get tool :name) tool table))
        (setq office-reader-pdf--tools table))))

(defun office-reader-pdf--tool (name)
  "The engine tool called NAME, or nil."
  (gethash name (office-reader-pdf--tools)))

(defun office-reader-pdf--rect-plist (page rect)
  "Selection-shaped plist of RECT (X0 Y0 X1 Y1) on 0-based PAGE."
  (pcase-let ((`(,x0 ,y0 ,x1 ,y1) rect))
    (list :page page :bounds (list :x x0 :y y0 :width (- x1 x0) :height (- y1 y0)))))

(defun office-reader-pdf--rect-contains (rect x y)
  "Non-nil when RECT (X0 Y0 X1 Y1) contains X Y."
  (pcase-let ((`(,x0 ,y0 ,x1 ,y1) rect))
    (and (<= (min x0 x1) x (max x0 x1)) (<= (min y0 y1) y (max y0 y1)))))

;;;; Selection

(defun office-reader-pdf--range (selection)
  "Glyph range (PAGE START END) of SELECTION, END exclusive, or nil when empty."
  (pcase-let ((`(,page ,anchor ,focus) selection))
    (when (and selection (/= anchor focus))
      (list page (min anchor focus) (1+ (max anchor focus))))))

(defun office-reader-pdf--selected (doc)
  "Text and line rectangles of DOC's selection: plist (:page :text :rects), or nil."
  (when-let* ((range (office-reader-pdf--range
                      (office-reader-pdf--state-selection (office-reader-pdf--state doc)))))
    (pcase-let ((`(,page ,start ,end) range))
      (let ((lines (office-reader-pdf--json
                    (office-reader-pdf-dyn-line-rects doc page start end))))
        (list :page page :text (plist-get lines :text) :rects (plist-get lines :rects))))))

(defun office-reader-pdf--state-plist (doc)
  "Edit-state plist of DOC for the core: no caret, selection and history flags."
  (list :caret nil
        :collapsed (and (null (office-reader-pdf--range
                               (office-reader-pdf--state-selection (office-reader-pdf--state doc))))
                        (null (office-reader-pdf--state-content (office-reader-pdf--state doc))))
        :canUndo (and (office-reader-pdf-dyn-undo-label doc) t)
        :canRedo (and (office-reader-pdf-dyn-redo-label doc) t)))

(defun office-reader-pdf--changed (doc state)
  "Result plist after DOC changed: every page re-renders; STATE plist merged in."
  (let ((count (office-reader-pdf-dyn-page-count doc)))
    (setf (office-reader-pdf--state-selection (office-reader-pdf--state doc)) nil
          (office-reader-pdf--state-content (office-reader-pdf--state doc)) nil)
    (clrhash (office-reader-pdf--state-images (office-reader-pdf--state doc)))
    (append (list :changedPages (number-sequence 0 (1- (max count office-reader--page-count 1)))
                  :pageCount count)
            state
            (office-reader-pdf--state-plist doc))))

;;;; Page layouts

;; The view shows one page unless a layout asks for more: two pages side by
;; side, or a strip of the following pages (continuous).  Those layouts are one
;; SVG of the page images, so the core's per-page display, zoom, fit and
;; scrolling work unchanged; the mouse maps a click back to its page.

(defcustom office-reader-pdf-continuous-pages 6
  "Pages (rows, in a two-page layout) a continuous view draws from the current one."
  :type 'natnum
  :group 'office-reader)

(defconst office-reader-pdf--page-gap 8.0 "Points between pages when gaps are shown.")

(defun office-reader-pdf--layout (doc)
  "Layout plist of DOC: :columns (1 or 2), :cover, :gaps, :continuous."
  (office-reader-pdf--state-layout (office-reader-pdf--state doc)))

(defun office-reader-pdf--layout-option (doc option)
  "Value of layout OPTION of DOC with its default."
  (let ((layout (office-reader-pdf--layout doc)))
    (if (plist-member layout option)
        (plist-get layout option)
      (eq option :gaps))))

(defun office-reader-pdf--set-layout (doc &rest options)
  "Change layout OPTIONS of DOC (alternating keys and values) and redraw."
  (let ((state (office-reader-pdf--state doc))
        (layout (copy-sequence (office-reader-pdf--layout doc))))
    (while options
      (setq layout (plist-put layout (pop options) (pop options))))
    (setf (office-reader-pdf--state-layout state) layout)
    (clrhash (office-reader-pdf--state-images state))
    (when (derived-mode-p 'office-reader-mode)
      (office-reader--cache-clear office-reader--cache)
      (set-window-vscroll nil 0 t)
      (office-reader--redisplay))))

(defun office-reader-pdf--composite-p (doc)
  "Non-nil when DOC's layout shows more than one page at a time."
  (or (eql (office-reader-pdf--layout-option doc :columns) 2)
      (office-reader-pdf--layout-option doc :continuous)))

(defun office-reader-pdf--row-start (doc page)
  "First page of the row of the layout that holds PAGE."
  (cond ((not (eql (office-reader-pdf--layout-option doc :columns) 2)) page)
        ((office-reader-pdf--layout-option doc :cover) (if (cl-oddp page) page (max 0 (1- page))))
        (t (* 2 (/ page 2)))))

(defun office-reader-pdf--rows (doc anchor)
  "Rows (lists of 0-based pages) drawn when the view is at ANCHOR."
  (let* ((count (office-reader-pdf-dyn-page-count doc))
         (columns (if (eql (office-reader-pdf--layout-option doc :columns) 2) 2 1))
         (wanted (if (office-reader-pdf--layout-option doc :continuous)
                     (max 1 office-reader-pdf-continuous-pages)
                   1))
         (next (office-reader-pdf--row-start doc anchor))
         (rows nil))
    (while (and (< (length rows) wanted) (< next count))
      (let ((row (if (and (= columns 2) (= next 0) (office-reader-pdf--layout-option doc :cover))
                     (list 0)
                   (number-sequence next (1- (min count (+ next columns)))))))
        (push row rows)
        (setq next (1+ (car (last row))))))
    (nreverse rows)))

(defun office-reader-pdf--next-anchor (doc anchor)
  "First page of the row after the one holding ANCHOR, or ANCHOR at the end."
  (let ((row (car (office-reader-pdf--rows doc anchor)))
        (last-page (1- (office-reader-pdf-dyn-page-count doc))))
    (if (eql (office-reader-pdf--layout-option doc :columns) 2)
        (min last-page (1+ (car (last row))))
      (min last-page (1+ anchor)))))

(defun office-reader-pdf--previous-anchor (doc anchor)
  "First page of the row before the one holding ANCHOR, or 0."
  (let ((start (office-reader-pdf--row-start doc anchor)))
    (if (eql (office-reader-pdf--layout-option doc :columns) 2)
        (if (<= start 0) 0 (office-reader-pdf--row-start doc (1- start)))
      (max 0 (1- anchor)))))

(defun office-reader-pdf--geometry (doc anchor rotation)
  "Layout of the pages drawn at ANCHOR with the view turned ROTATION degrees.
A plist: :cells ((PAGE X Y WIDTH HEIGHT)...), :rows (first Y and height of
each row) and the total :width and :height, all in points."
  (let* ((gap (if (office-reader-pdf--layout-option doc :gaps) office-reader-pdf--page-gap 0.0))
         (columns (if (eql (office-reader-pdf--layout-option doc :columns) 2) 2 1))
         (turned (memq rotation '(90 270)))
         (rows (office-reader-pdf--rows doc anchor))
         (width (make-vector 2 0.0))
         (placed nil))
    (dolist (row rows)
      (let ((first-column (if (and (= columns 2) (= (length row) 1)
                                   (eql (car row) 0)
                                   (office-reader-pdf--layout-option doc :cover))
                              1 0)))
        (cl-loop for page in row for column from first-column
                 for size = (office-reader-pdf-dyn-page-size doc page)
                 for w = (float (if turned (cdr size) (car size)))
                 for h = (float (if turned (car size) (cdr size)))
                 do (aset width column (max w (aref width column)))
                 collect (list page column w h) into cells
                 finally (push cells placed))))
    (setq placed (nreverse placed))
    (when (= columns 2)
      (when (zerop (aref width 0)) (aset width 0 (aref width 1)))
      (when (zerop (aref width 1)) (aset width 1 (aref width 0))))
    (let ((y 0.0) cells row-spans)
      (dolist (row placed)
        (let ((height (apply #'max (mapcar #'cadddr row))))
          (dolist (cell row)
            (pcase-let ((`(,page ,column ,w ,h) cell))
              (push (list page
                          (+ (if (= column 1) (+ (aref width 0) gap) 0.0)
                             (/ (- (aref width column) w) 2.0))
                          (+ y (/ (- height h) 2.0))
                          w h)
                    cells)))
          (push (list y height) row-spans)
          (setq y (+ y height gap))))
      (list :cells (nreverse cells) :rows (nreverse row-spans)
            :width (if (= columns 2) (+ (aref width 0) gap (aref width 1)) (aref width 0))
            :height (max 0.0 (- y gap))))))

(defun office-reader-pdf--page-png (doc page width rotation invert)
  "PNG of PAGE of DOC, WIDTH pixels wide before turning; cached until DOC changes."
  (let ((images (office-reader-pdf--state-images (office-reader-pdf--state doc)))
        (key (list page width rotation invert)))
    (or (gethash key images)
        (progn (when (> (hash-table-count images) 40) (clrhash images))
               (puthash key (office-reader-pdf-dyn-render-page-view doc page width rotation invert)
                        images)))))

(defun office-reader-pdf--highlight-svg (geometry rects color opacity)
  "SVG rectangles of RECTS (selection-shaped plists) in GEOMETRY's cells."
  (mapconcat
   (lambda (rect)
     (let ((cell (assq (plist-get rect :page) (plist-get geometry :cells)))
           (b (plist-get rect :bounds)))
       (when cell
         (format "<rect x=\"%.2f\" y=\"%.2f\" width=\"%.2f\" height=\"%.2f\" fill=\"%s\" fill-opacity=\"%s\"/>"
                 (+ (nth 1 cell) (plist-get b :x)) (+ (nth 2 cell) (plist-get b :y))
                 (plist-get b :width) (plist-get b :height) color opacity))))
   rects ""))

(defun office-reader-pdf--composite-svg (doc anchor scale rotation invert)
  "SVG of the pages of DOC's layout at ANCHOR, SCALE pixels per point."
  (let* ((geometry (office-reader-pdf--geometry doc anchor rotation))
         (width (plist-get geometry :width))
         (height (plist-get geometry :height)))
    (concat
     (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%.2f\" height=\"%.2f\" viewBox=\"0 0 %.2f %.2f\"><rect width=\"100%%\" height=\"100%%\" fill=\"#8a8a8a\"/>"
             width height width height)
     (mapconcat
      (lambda (cell)
        (pcase-let ((`(,page ,x ,y ,w ,h) cell))
          (let* ((pixels (max 1 (round (* scale (car (office-reader-pdf-dyn-page-size doc page))))))
                 (png (office-reader-pdf--page-png doc page pixels rotation invert)))
            (format "<image x=\"%.2f\" y=\"%.2f\" width=\"%.2f\" height=\"%.2f\" preserveAspectRatio=\"none\" xlink:href=\"data:image/png;base64,%s\"/>"
                    x y w h (base64-encode-string png t)))))
      (plist-get geometry :cells) "")
     (office-reader-pdf--highlight-svg geometry (bound-and-true-p office-reader--highlight-rects)
                                       (bound-and-true-p office-reader-highlight-color) "0.4")
     (office-reader-pdf--highlight-svg geometry (bound-and-true-p office-reader--selection-rects)
                                       (bound-and-true-p office-reader-selection-color) "0.3")
     "</svg>")))

(define-advice office-reader--image-spec (:before (page &rest _) office-reader-pdf-composite)
  "Never reuse a composite layout image: it draws the selection and matches."
  (when (and (eq office-reader-format 'pdf) office-reader--doc
             (office-reader-pdf--composite-p office-reader--doc))
    (office-reader--cache-drop-pages office-reader--cache (list page))))

(defun office-reader-pdf--locate (event &optional page)
  "Page and point of mouse EVENT: (PAGE X Y) in page points, or nil off the pages.
With PAGE, the point is relative to that page even when it lies outside it."
  (when-let* ((xy (office-reader--event-page-coords event)))
    (let* ((window (posn-window (event-start event)))
           (anchor (office-reader-current-page window)))
      (if (not (office-reader-pdf--composite-p office-reader--doc))
          (list (or page anchor) (car xy) (cdr xy))
        (cl-loop for (cell-page x y w h) in (plist-get (office-reader-pdf--geometry
                                                        office-reader--doc anchor
                                                        (office-reader-current-rotation window))
                                                       :cells)
                 when (if page
                          (eql page cell-page)
                        (and (<= x (car xy) (+ x w)) (<= y (cdr xy) (+ y h))))
                 return (list cell-page (- (car xy) x) (- (cdr xy) y)))))))

;;;; Parameters that are asked for

(defun office-reader-pdf--with-extension (path extension)
  "PATH ending in .EXTENSION."
  (if (equal (downcase (or (file-name-extension path) "")) extension)
      path
    (concat (file-name-sans-extension path) "." extension)))

(defun office-reader-pdf--output-path (prompt extension)
  "Read the file to write (asked by PROMPT), named with EXTENSION."
  (office-reader-pdf--with-extension
   (expand-file-name
    (read-file-name prompt nil nil nil
                    (and buffer-file-name
                         (concat (file-name-base buffer-file-name) "." extension))))
   extension))

(defun office-reader-pdf--read-pages (prompt)
  "Read the pages PROMPT asks for as a vector of 1-based numbers.
The answer is like \"2-4,7\", \"all\", or empty for this page."
  (let* ((count (office-reader-pdf-dyn-page-count office-reader--doc))
         (spec (string-trim (read-string (format "%s (e.g. 1-3,5; all; empty: page %d): "
                                                 prompt (office-reader-pdf--page-arg)))))
         (pages (cond ((string-empty-p spec) (list (office-reader-pdf--page-arg)))
                      ((equal spec "all") (number-sequence 1 count))
                      (t (cl-loop for part in (split-string spec "[ ,]+" t)
                                  append (if (string-match "\\`\\([0-9]+\\)-\\([0-9]+\\)\\'" part)
                                             (number-sequence (string-to-number (match-string 1 part))
                                                              (string-to-number (match-string 2 part)))
                                           (if (string-match-p "\\`[0-9]+\\'" part)
                                               (list (string-to-number part))
                                             (user-error "Not a page range: %s" part))))))))
    (when-let* ((bad (cl-find-if (lambda (p) (or (< p 1) (> p count))) pages)))
      (user-error "Page %d is outside 1-%d" bad count))
    (vconcat (delete-dups pages))))

(defun office-reader-pdf--read-files (prompt)
  "Read several files named PROMPT as a vector of absolute names."
  (let ((files (completing-read-multiple prompt #'completion-file-name-table nil nil)))
    (unless files (user-error "No file given"))
    (vconcat (mapcar #'expand-file-name files))))

(defun office-reader-pdf--params-export (extension)
  "Arguments of an export to a file ending in EXTENSION."
  (list :path (office-reader-pdf--output-path (format "Export to %s file: " extension) extension)))

(defun office-reader-pdf--params-rotate-dialog ()
  "Arguments of `page_rotate' for the pages and angle asked for."
  (list :pages (office-reader-pdf--read-pages "Pages to rotate")
        :degrees (string-to-number (completing-read "Rotate clockwise by degrees: "
                                                    '("90" "180" "270" "-90") nil t nil nil "90"))))

(defun office-reader-pdf--params-number-pages ()
  "Arguments of `page_number' for the range and style asked for."
  (let* ((count (office-reader-pdf-dyn-page-count office-reader--doc))
         (from (truncate (read-number "First page to label: " (office-reader-pdf--page-arg))))
         (to (truncate (read-number "Last page to label: " count)))
         (style (completing-read "Numbering style: "
                                 '("decimal" "upper-roman" "lower-roman" "upper-alpha"
                                   "lower-alpha" "none")
                                 nil t nil nil "decimal"))
         (prefix (read-string "Label prefix (e.g. A-): "))
         (start (truncate (read-number "Number of the first page: " 1))))
    (append (list :from from :to to :style style :start start)
            (unless (string-empty-p prefix) (list :prefix prefix)))))

(defvar office-reader-pdf--page-clipboard nil
  "PDF file holding the pages of the last page copy or cut, or nil.")

(defun office-reader-pdf--params-copy-pages (&optional delete)
  "Arguments of `page_extract' into a temporary PDF; DELETE also removes the pages."
  (append (list :pages (office-reader-pdf--read-pages (if delete "Pages to cut" "Pages to copy"))
                :out (make-temp-file "office-reader-pages" nil ".pdf"))
          (when delete (list :delete t))))

(defun office-reader-pdf--remember-pages (_result params)
  "Keep the PDF written for PARAMS as the page clipboard."
  (when (and office-reader-pdf--page-clipboard
             (not (equal office-reader-pdf--page-clipboard (plist-get params :out))))
    (ignore-errors (delete-file office-reader-pdf--page-clipboard)))
  (setq office-reader-pdf--page-clipboard (plist-get params :out))
  (message "%d page(s) on the page clipboard" (length (plist-get params :pages))))

(defun office-reader-pdf--params-paste-pages ()
  "Arguments of `page_insert_file' placing the copied pages after the current page."
  (unless (and office-reader-pdf--page-clipboard (file-exists-p office-reader-pdf--page-clipboard))
    (user-error "No copied or cut pages; use Copy pages or Cut pages first"))
  (list :path office-reader-pdf--page-clipboard :at (1+ (office-reader-pdf--page-arg))))

(defun office-reader-pdf--params-header-footer-update ()
  "Arguments of `doc_header_footer' changing the header or footer asked for."
  (let* ((found (plist-get (office-reader-pdf--call office-reader--doc "doc_header_footers" nil)
                           :header_footers))
         (choices (mapcar (lambda (h) (cons (format "%s: %s" (plist-get h :id)
                                                    (or (plist-get h :text) "(text withheld)"))
                                            h))
                          found)))
    (unless choices (user-error "The document has no header or footer to update"))
    (let ((chosen (cdr (assoc (completing-read "Header or footer: " choices nil t) choices))))
      (append (list :update (plist-get chosen :id))
              (office-reader-pdf--header-footer-texts)))))

(defun office-reader-pdf--header-footer-texts ()
  "Header and footer text boxes read from the user, the empty ones left out.
Tokens such as <<1>> (page number) and <<n>> (page count) work in the texts."
  (let ((params nil))
    (dolist (box '(header_left header_center header_right footer_left footer_center footer_right))
      (let ((text (read-string (format "%s text: " (capitalize (replace-regexp-in-string
                                                                "_" " " (symbol-name box)))))))
        (unless (string-empty-p text)
          (setq params (append params (list (intern (concat ":" (symbol-name box))) text))))))
    (or params (user-error "Type the text of at least one header or footer box"))))

(defun office-reader-pdf--params-bates ()
  "Arguments of `doc_header_footer' stamping a Bates number in the footer."
  (let* ((prefix (read-string "Bates prefix: "))
         (suffix (read-string "Bates suffix: "))
         (start (truncate (read-number "First number: " 1)))
         (digits (truncate (read-number "Digits: " 6))))
    (dolist (part (list prefix suffix))
      (when (string-match-p "#\\|>>" part)
        (user-error "A Bates prefix or suffix cannot contain # or >>")))
    (list :footer_right (format "<<Bates Number#%d#%d#%s#%s>>" digits start prefix suffix))))

(defun office-reader-pdf--params-bates-files ()
  "Arguments of `doc_bates_multi' for files numbered in sequence into a folder."
  (let* ((files (office-reader-pdf--read-files "PDFs in Bates order: "))
         (folder (expand-file-name (read-directory-name "Write numbered copies to: ")))
         (prefix (read-string "Bates prefix: "))
         (suffix (read-string "Bates suffix: "))
         (start (truncate (read-number "First number: " 1)))
         (digits (truncate (read-number "Digits: " 6))))
    (list :files (vconcat (mapcar (lambda (file)
                                    (list :input file
                                          :output (expand-file-name (file-name-nondirectory file)
                                                                    folder)))
                                  files))
          :prefix prefix :suffix suffix :start_number start :digits digits)))

(defun office-reader-pdf--params-watermark ()
  "Arguments of `doc_watermark' for the text asked for."
  (list :text (read-string "Watermark text: ")))

(defun office-reader-pdf--params-background ()
  "Arguments of `doc_background' for the colour asked for."
  (list :color (read-string "Background colour (#RRGGBB or a name): " "#FFFFCC")))

(defun office-reader-pdf--params-text-styles ()
  "Arguments of `bookmark_from_text_styles': one text style per bookmark level."
  (let* ((styles (plist-get (office-reader-pdf--call office-reader--doc "text_styles" nil) :styles))
         (choices (mapcar (lambda (s)
                            (cons (format "%s %.1f pt%s%s  (%d lines)  %s"
                                          (plist-get s :font) (plist-get s :size)
                                          (if (plist-get s :bold) " bold" "")
                                          (if (plist-get s :italic) " italic" "")
                                          (plist-get s :lines)
                                          (truncate-string-to-width (or (plist-get s :sample) "") 30))
                                  s))
                          styles))
         (levels nil)
         (done nil))
    (unless choices (user-error "The document has no text to make bookmarks from"))
    (while (and (not done) (< (length levels) 6))
      (let ((pick (completing-read (format "Style of bookmark level %d (empty to finish): "
                                           (1+ (length levels)))
                                   (mapcar #'car choices) nil t)))
        (if (or (string-empty-p pick) (assoc pick levels))
            (setq done t)
          (push (cons pick (cdr (assoc pick choices))) levels))))
    (unless levels (user-error "Choose at least one text style"))
    (list :levels (vconcat (mapcar (lambda (level)
                                     (let ((s (cdr level)))
                                       (list :font (plist-get s :font) :size (plist-get s :size)
                                             :bold (if (plist-get s :bold) t :false)
                                             :italic (if (plist-get s :italic) t :false))))
                                   (nreverse levels))))))

(defcustom office-reader-pdf-redact-fill ""
  "Colour of the boxes redactions leave (#RRGGBB or a name); empty: black."
  :type 'string
  :group 'office-reader)

(defcustom office-reader-pdf-redact-overlay ""
  "Text written over each redaction (for example a reason code); empty for none."
  :type 'string
  :group 'office-reader)

(defun office-reader-pdf--redact-appearance ()
  "Arguments of `redact_mark' for the appearance set in the redaction properties."
  (append (unless (string-empty-p office-reader-pdf-redact-fill)
            (list :fill office-reader-pdf-redact-fill))
          (unless (string-empty-p office-reader-pdf-redact-overlay)
            (list :overlay office-reader-pdf-redact-overlay))))

(defun office-reader-pdf-redact-properties (fill overlay)
  "Set the FILL colour and the OVERLAY text of the redactions marked from now on."
  (interactive (list (read-string "Redaction colour (#RRGGBB or a name; empty: black): "
                                  office-reader-pdf-redact-fill)
                     (read-string "Overlay text (empty: none): " office-reader-pdf-redact-overlay)))
  (setq office-reader-pdf-redact-fill fill
        office-reader-pdf-redact-overlay overlay)
  (message "Redactions marked from now on: %s%s"
           (if (string-empty-p fill) "default colour" fill)
           (if (string-empty-p overlay) "" (format ", overlay \"%s\"" overlay))))

(defun office-reader-pdf--params-field-properties ()
  "Arguments of `form_set_props' for the field and the properties asked for."
  (let* ((fields (plist-get (office-reader-pdf--call office-reader--doc "form_fields" nil) :fields))
         (names (mapcar (lambda (f) (plist-get f :name)) fields))
         (click (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc)))
         (under (and click (cl-find-if (lambda (f)
                                         (and (eql (plist-get f :page) (1+ (car click)))
                                              (office-reader-pdf--rect-contains
                                               (plist-get f :rect) (nth 1 click) (nth 2 click))))
                                       fields)))
         (props '(("name" . string) ("tooltip" . string) ("required" . boolean)
                  ("read_only" . boolean) ("locked" . boolean) ("max_length" . integer)
                  ("multiline" . boolean) ("font_size" . number)
                  ("align" . ("left" "center" "right")) ("default" . string)
                  ("caption" . string)))
         (chosen nil)
         (done nil))
    (unless names (user-error "The document has no form fields"))
    (let ((field (if under (plist-get under :name) (completing-read "Field: " names nil t)))
          (params nil))
      (while (and (not done) (< (length chosen) (length props)))
        (let ((prop (completing-read "Property (empty to finish): " (mapcar #'car props) nil t)))
          (if (or (string-empty-p prop) (member prop chosen))
              (setq done t)
            (push prop chosen)
            (let ((value (pcase (cdr (assoc prop props))
                           ('string (read-string (format "%s: " prop)))
                           ('boolean (if (y-or-n-p (format "%s? " prop)) t :false))
                           ('integer (truncate (read-number (format "%s: " prop))))
                           ('number (read-number (format "%s: " prop)))
                           (choices (completing-read (format "%s: " prop) choices nil t)))))
              (setq params (append params (list (intern (concat ":" prop)) value)))))))
      (unless params (user-error "No property chosen"))
      (append (list :field field) params))))

(defun office-reader-pdf--params-sign-id ()
  "Digital ID asked for: a .p12 or .pfx file, or keychain:NAME / windows:NAME."
  (let ((id (read-file-name "Digital ID (.p12/.pfx, or keychain:NAME): ")))
    (if (string-match "\\(?:keychain\\|windows\\):.*\\'" id) (match-string 0 id) (expand-file-name id))))

(defun office-reader-pdf--params-sign (certify visible)
  "Arguments of `sign_document' signing a copy of the document.
CERTIFY asks which changes stay allowed; VISIBLE draws the signature in the
dragged rectangle."
  (append (list :id (office-reader-pdf--params-sign-id)
                :out (office-reader-pdf--output-path "Save signed copy as: " "pdf")
                :password (read-passwd "Digital ID password: "))
          (when certify
            (list :certify (completing-read "Allowed changes after certifying: "
                                            '("no_changes" "form_fill" "comments") nil t nil nil
                                            "no_changes")))
          (when visible
            (list :page (office-reader-pdf--page-arg) :rect (office-reader-pdf--drag-rect)))
          (let ((reason (read-string "Reason (empty: none): ")))
            (unless (string-empty-p reason) (list :reason reason)))))

(defun office-reader-pdf--saved-file ()
  "The file of this document with its changes saved, for tools that read files."
  (unless buffer-file-name (user-error "The document has no file"))
  (when (buffer-modified-p) (save-buffer))
  buffer-file-name)

(defun office-reader-pdf--params-action (name)
  "Arguments of `action_run' running the Action Wizard action NAME on this file."
  (list :action name :paths (vector (office-reader-pdf--saved-file))
        :folder (expand-file-name (read-directory-name "Write the result to folder: "))))

(defun office-reader-pdf--params-protect ()
  "Arguments of `doc_protect' for the passwords asked for (either may be empty)."
  (let ((open (read-passwd "Password to open the document (empty: none): "))
        (permissions (read-passwd "Permissions password (empty: none): ")))
    (append (unless (string-empty-p open) (list :open_password open))
            (unless (string-empty-p permissions)
              (list :permissions_password permissions
                    :changes (completing-read "Allowed changes: "
                                              '("none" "pages" "fill-sign" "comment-fill-sign"
                                                "any-except-extract")
                                              nil t nil nil "none"))))))

(defun office-reader-pdf--params-combine ()
  "Arguments of `doc_combine' joining this file with the files asked for."
  (list :paths (vconcat (list (office-reader-pdf--saved-file))
                        (office-reader-pdf--read-files "Files to add after this one: "))
        :out (office-reader-pdf--output-path "Save combined PDF as: " "pdf")))

(defun office-reader-pdf--params-link ()
  "Arguments of `link_add' for the dragged rectangle and the target asked for."
  (let ((target (read-string "Link to a web address, or a page number: ")))
    (append (list :page (office-reader-pdf--page-arg) :rect (office-reader-pdf--drag-rect))
            (if (string-match-p "\\`[0-9]+\\'" target)
                (list :to_page (string-to-number target))
              (list :url target)))))

(defun office-reader-pdf--params-action-wizard ()
  "Arguments of `action_run' for the built-in action asked for."
  (let* ((actions (plist-get (office-reader-pdf--call office-reader--doc "action_list" nil)
                             :actions))
         (name (completing-read "Action: " (mapcar (lambda (a) (plist-get a :name)) actions) nil t)))
    (office-reader-pdf--params-action name)))

(defun office-reader-pdf--params-create-file ()
  "Arguments of `doc_create_multiple' turning one file into a PDF."
  (list :paths (vector (expand-file-name (read-file-name "Create a PDF from: ")))
        :out (office-reader-pdf--output-path "Save new PDF as: " "pdf")))

(defun office-reader-pdf--params-create-images ()
  "Arguments of `doc_create_multiple' putting images on one page each."
  (list :paths (office-reader-pdf--read-files "Images (one page each): ")
        :out (office-reader-pdf--output-path "Save new PDF as: " "pdf")))

(defun office-reader-pdf--params-create-multiple ()
  "Arguments of `doc_create_multiple' combining several files into one PDF."
  (list :paths (office-reader-pdf--read-files "Files to combine: ") :mode "combine"
        :out (office-reader-pdf--output-path "Save new PDF as: " "pdf")))

(defun office-reader-pdf--params-create-separate ()
  "Arguments of `doc_create_multiple' making one PDF per file."
  (list :paths (office-reader-pdf--read-files "Files to convert: ") :mode "separate"
        :out_dir (expand-file-name (read-directory-name "Write the PDFs to folder: "))))

(defun office-reader-pdf--params-create-clipboard ()
  "Arguments of `doc_create_multiple' turning the clipboard into a PDF."
  (list :paths (vector (office-reader-pdf--clipboard-file))
        :out (office-reader-pdf--output-path "Save new PDF as: " "pdf")))

(defun office-reader-pdf--clipboard-file ()
  "A temporary file with the clipboard's image, else its text; signal if empty."
  (let ((image (and (display-graphic-p)
                    (ignore-errors (gui-get-selection 'CLIPBOARD 'image/png))))
        (text (ignore-errors (current-kill 0 t))))
    (cond (image (let ((file (make-temp-file "office-reader-clip" nil ".png")))
                   (let ((coding-system-for-write 'no-conversion)) (write-region image nil file nil 'silent))
                   file))
          ((and text (not (string-empty-p text)))
           (let ((file (make-temp-file "office-reader-clip" nil ".txt")))
             (write-region text nil file nil 'silent)
             file))
          (t (user-error "The clipboard holds no text or image")))))

(defun office-reader-pdf--open-created (_result params)
  "Visit the PDF created for PARAMS, or list the folder of separate PDFs."
  (save-current-buffer
    (if-let* ((out (plist-get params :out)))
        (find-file out)
      (dired (plist-get params :out_dir)))))

(defun office-reader-pdf--show-after (id)
  "An after-function showing the result of ID."
  (lambda (result _params) (office-reader-pdf--show-result id result)))

;;;; Command ids to engine tools

(defun office-reader-pdf--target-page ()
  "0-based page the next command acts on.
The page of the last click when it lies in the pages shown (a spread or a
continuous strip shows several), else the current page."
  (let* ((current (office-reader-current-page))
         (click (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc)))
         (visible (and click (office-reader-pdf--composite-p office-reader--doc)
                       (mapcar #'car (plist-get (office-reader-pdf--geometry
                                                 office-reader--doc current
                                                 (office-reader-current-rotation))
                                                :cells)))))
    (if (and visible (memq (car click) visible)) (car click) current)))

(defun office-reader-pdf--page-arg ()
  "The page commands act on, 1-based as engine tools count."
  (1+ (office-reader-pdf--target-page)))

(defun office-reader-pdf--click-point ()
  "Last click [X Y] on the current page; signal when there is none."
  (pcase (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc))
    ((and `(,page ,x ,y) (guard (= page (office-reader-pdf--target-page)))) (vector x y))
    (_ (user-error "Click on the page first to place it"))))

(defun office-reader-pdf--drag-points ()
  "Points of the last drag on the current page; signal when there was none."
  (let* ((state (office-reader-pdf--state office-reader--doc))
         (points (office-reader-pdf--state-drag state)))
    (unless (and (cdr points)
                 (eql (car (office-reader-pdf--state-click state)) (office-reader-pdf--target-page)))
      (user-error "Drag on the page first to give the shape"))
    points))

(defun office-reader-pdf--drag-rect ()
  "Bounding box [X0 Y0 X1 Y1] of the last drag on the current page."
  (let ((points (office-reader-pdf--drag-points)))
    (vector (apply #'min (mapcar #'car points)) (apply #'min (mapcar #'cdr points))
            (apply #'max (mapcar #'car points)) (apply #'max (mapcar #'cdr points)))))

(defun office-reader-pdf--drag-ends ()
  "Start and end [X Y] of the last drag on the current page."
  (let ((points (office-reader-pdf--drag-points)))
    (cons (vector (caar points) (cdar points))
          (let ((last (car (last points)))) (vector (car last) (cdr last))))))

(defun office-reader-pdf--selection-quads ()
  "Quadrilaterals of the selected text on the current page; signal without one."
  (let ((sel (office-reader-pdf--selected office-reader--doc)))
    (unless (and sel (= (plist-get sel :page) (office-reader-pdf--target-page)))
      (user-error "Select text on this page first"))
    (apply #'vector
           (mapcar (pcase-lambda (`(,x0 ,y0 ,x1 ,y1)) (vector x0 y0 x1 y0 x0 y1 x1 y1))
                   (plist-get sel :rects)))))

(defun office-reader-pdf--markup (type)
  "Params of a text markup comment of TYPE on the selection."
  (list :page (office-reader-pdf--page-arg) :type type :quads (office-reader-pdf--selection-quads)))

(defun office-reader-pdf--shape (type)
  "Params of a comment of TYPE shaped by the last drag."
  (let ((page (office-reader-pdf--page-arg)))
    (pcase type
      ((or "rectangle" "oval")
       (list :page page :type type :rect (office-reader-pdf--drag-rect)))
      ((or "line" "arrow")
       (let ((ends (office-reader-pdf--drag-ends)))
         (list :page page :type type :from (car ends) :to (cdr ends))))
      ((or "polygon" "polyline" "cloud")
       (list :page page :type type
             :points (apply #'vector (mapcar (lambda (p) (vector (car p) (cdr p)))
                                             (office-reader-pdf--drag-points)))))
      ("ink"
       (list :page page :type type
             :strokes (vector (apply #'vector (mapcar (lambda (p) (vector (car p) (cdr p)))
                                                      (office-reader-pdf--drag-points)))))))))

(defun office-reader-pdf--comment-at-click ()
  "The comment under the last click on the current page; signal when none."
  (let ((point (office-reader-pdf--click-point)))
    (or (car (plist-get (office-reader-pdf--json
                         (office-reader-pdf-dyn-hit-test office-reader--doc
                                                         (office-reader-pdf--target-page)
                                                         (float (aref point 0))
                                                         (float (aref point 1))))
                        :annotations))
        (user-error "No comment under the last click"))))

(defun office-reader-pdf--form-field (type)
  "Params of a form field of TYPE over the last drag."
  (list :page (office-reader-pdf--page-arg) :type type :rect (office-reader-pdf--drag-rect)))

(defun office-reader-pdf--fill-sign (type)
  "Params of a Fill & Sign mark of TYPE at the last click."
  (append (list :page (office-reader-pdf--page-arg) :type type :at (office-reader-pdf--click-point))
          (pcase type
            ("text" (list :text (read-string "Text: ")))
            ((or "signature" "initials") (list :text (office-reader-pdf--saved-text type)))
            (_ nil))))

(defconst office-reader-pdf--stamps
  '("approved" "completed" "confidential" "draft" "final" "for comment" "for public release"
    "information only" "not approved" "not for public release" "preliminary results" "void"
    "accepted" "initial here" "rejected" "sign here" "witness")
  "Standard stamp names of the engine's `comment_add'.")

(defvar office-reader-pdf-command-tools
  `(("page.rotate" "page_rotate"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)) :degrees 90)))
    ("page.rotate_ccw" "page_rotate"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)) :degrees -90)))
    ("page.delete" "page_delete" ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)))))
    ("page.duplicate" "page_duplicate"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)))))
    ("page.insert_blank" "page_insert_blank"
     ,(lambda () (list :at (1+ (office-reader-pdf--page-arg)))))
    ("page.insert" "page_insert_file"
     ,(lambda () (list :path (expand-file-name (read-file-name "Insert pages from PDF: "))
                       :at (1+ (office-reader-pdf--page-arg)))))
    ("page.organize" "page_move"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg))
                       :to (read-number (format "Move page %d to position: "
                                                (office-reader-pdf--page-arg))))))
    ("page.crop" "page_set_box" ,(lambda () (list :pages (vector (office-reader-pdf--page-arg))
                                                  :rect (office-reader-pdf--drag-rect))))
    ("comment.note" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "note"
                       :at (office-reader-pdf--click-point) :contents (read-string "Note: "))))
    ("comment.freetext" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "textbox"
                       :rect (office-reader-pdf--drag-rect) :contents (read-string "Text: "))))
    ("comment.highlight" "comment_add" ,(lambda () (office-reader-pdf--markup "highlight")))
    ("comment.underline" "comment_add" ,(lambda () (office-reader-pdf--markup "underline")))
    ("comment.strikeout" "comment_add" ,(lambda () (office-reader-pdf--markup "strikeout")))
    ("comment.squiggly" "comment_add" ,(lambda () (office-reader-pdf--markup "squiggly")))
    ("comment.replace" "comment_add"
     ,(lambda () (append (office-reader-pdf--markup "replace")
                         (list :contents (read-string "Replace with: ")))))
    ("comment.caret" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "caret"
                       :at (office-reader-pdf--click-point) :contents (read-string "Insert: "))))
    ("comment.square" "comment_add" ,(lambda () (office-reader-pdf--shape "rectangle")))
    ("comment.circle" "comment_add" ,(lambda () (office-reader-pdf--shape "oval")))
    ("comment.line" "comment_add" ,(lambda () (office-reader-pdf--shape "line")))
    ("comment.arrow" "comment_add" ,(lambda () (office-reader-pdf--shape "arrow")))
    ("comment.polygon" "comment_add" ,(lambda () (office-reader-pdf--shape "polygon")))
    ("comment.polyline" "comment_add" ,(lambda () (office-reader-pdf--shape "polyline")))
    ("comment.cloud" "comment_add" ,(lambda () (office-reader-pdf--shape "cloud")))
    ("comment.ink" "comment_add" ,(lambda () (office-reader-pdf--shape "ink")))
    ("comment.freehand_highlight" "comment_add"
     ,(lambda () (append (office-reader-pdf--shape "ink") (list :color "yellow" :opacity 0.5))))
    ("comment.callout" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "callout"
                       :rect (office-reader-pdf--drag-rect)
                       :to (car (office-reader-pdf--drag-ends))
                       :contents (read-string "Callout: "))))
    ("comment.stamp" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "stamp"
                       :at (office-reader-pdf--click-point)
                       :stamp (completing-read "Stamp: " office-reader-pdf--stamps nil t))))
    ("comment.attach" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "attachment"
                       :at (office-reader-pdf--click-point)
                       :path (expand-file-name (read-file-name "Attach file: ")))))
    ("comment.list" "comment_list" nil)
    ("comment.copy" "comments_copy"
     ,(lambda () (let ((c (office-reader-pdf--comment-at-click)))
                   (list :comments (vector (vector (1+ (plist-get c :page))
                                                   (plist-get c :index)))))))
    ("comment.paste" "comments_paste"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :xfdf (current-kill 0))))
    ("comment.flatten" "doc_flatten" ,(lambda () (list :comments t :fields :false)))
    ("form.flatten" "doc_flatten" ,(lambda () (list :comments :false :fields t)))
    ("form.clear" "form_reset" nil)
    ("form.add.text" "form_add_field" ,(lambda () (office-reader-pdf--form-field "text")))
    ("form.add.checkbox" "form_add_field" ,(lambda () (office-reader-pdf--form-field "checkbox")))
    ("form.add.radio" "form_add_field" ,(lambda () (office-reader-pdf--form-field "radio")))
    ("form.add.combo" "form_add_field"
     ,(lambda () (append (office-reader-pdf--form-field "combo")
                         (list :options (vconcat (split-string (read-string "Items (comma separated): ")
                                                               "," t " "))))))
    ("form.add.list" "form_add_field"
     ,(lambda () (append (office-reader-pdf--form-field "list")
                         (list :options (vconcat (split-string (read-string "Items (comma separated): ")
                                                               "," t " "))))))
    ("form.add.button" "form_add_field"
     ,(lambda () (append (office-reader-pdf--form-field "button")
                         (list :caption (read-string "Button label: ")))))
    ("form.add.image" "form_add_field" ,(lambda () (office-reader-pdf--form-field "image")))
    ("form.add.date" "form_add_field" ,(lambda () (office-reader-pdf--form-field "date")))
    ("form.add.signature" "form_add_field" ,(lambda () (office-reader-pdf--form-field "signature")))
    ("form.tab_order.row" "form_tab_order" ,(lambda () (list :order "row")))
    ("form.tab_order.column" "form_tab_order" ,(lambda () (list :order "column")))
    ("form.tab_order.structure" "form_tab_order" ,(lambda () (list :order "structure")))
    ("form.import_data" "doc_import_data"
     ,(lambda () (list :path (expand-file-name (read-file-name "Import form data: ")))))
    ("form.export_data" "doc_export_data"
     ,(lambda () (list :path (office-reader-pdf--output-path "Export form data to: " "xfdf"))))
    ("sign.fill.text" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "text")))
    ("sign.fill.signature" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "signature")))
    ("sign.fill.initials" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "initials")))
    ("sign.fill.check" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "check")))
    ("sign.fill.cross" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "cross")))
    ("sign.fill.dot" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "dot")))
    ("sign.fill.line" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "line")))
    ("sign.fill.date" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "date")))
    ("sign.validate" "sign_list" nil)
    ("sign.panel" "sign_list" nil)
    ("redact.mark" "redact_mark"
     ,(lambda () (append (list :page (office-reader-pdf--page-arg) :rect (office-reader-pdf--drag-rect))
                         (office-reader-pdf--redact-appearance))))
    ("redact.pages" "redact_mark"
     ,(lambda () (append (list :pages (vector (office-reader-pdf--page-arg)) :whole_pages t)
                         (office-reader-pdf--redact-appearance))))
    ("redact.search" "redact_mark"
     ,(lambda () (append (list :find (read-string "Redact text: "))
                         (office-reader-pdf--redact-appearance))))
    ("redact.apply" "redact_apply" nil)
    ("redact.clear" "redact_clear" nil)
    ("redact.sanitize" "doc_remove_hidden" nil)
    ("protect.remove_hidden" "doc_remove_hidden" nil)
    ("bookmark.add" "bookmark_add"
     ,(lambda () (list :title (read-string "Bookmark title: ") :page (office-reader-pdf--page-arg))))
    ("bookmark.from_structure" "bookmark_from_structure" nil)
    ("edit.header_footer.remove" "doc_remove_marks" ,(lambda () (list :kind "header_footer")))
    ("edit.watermark.remove" "doc_remove_marks" ,(lambda () (list :kind "watermark")))
    ("edit.background.remove" "doc_remove_marks" ,(lambda () (list :kind "background")))
    ("prepress.marks.remove" "doc_remove_marks" ,(lambda () (list :kind "printer_marks")))
    ("a11y.autotag" "accessibility_autotag_apply" nil)
    ("export.docx" "doc_export_office" ,(lambda () (office-reader-pdf--params-export "docx")))
    ("export.pptx" "doc_export_office" ,(lambda () (office-reader-pdf--params-export "pptx")))
    ("export.html" "doc_export_office" ,(lambda () (office-reader-pdf--params-export "html")))
    ("export.rtf" "doc_export_office" ,(lambda () (office-reader-pdf--params-export "rtf")))
    ("optimize.audit" "doc_audit_space" nil)
    ("page.rotate_dialog" "page_rotate" ,#'office-reader-pdf--params-rotate-dialog)
    ("page.number" "page_number" ,#'office-reader-pdf--params-number-pages)
    ("page.copy" "page_extract" ,#'office-reader-pdf--params-copy-pages
     ,#'office-reader-pdf--remember-pages)
    ("page.cut" "page_extract" ,(lambda () (office-reader-pdf--params-copy-pages t))
     ,#'office-reader-pdf--remember-pages)
    ("page.paste" "page_insert_file" ,#'office-reader-pdf--params-paste-pages)
    ("edit.header_footer" "doc_header_footer" ,#'office-reader-pdf--header-footer-texts)
    ("edit.header_footer.update" "doc_header_footer" ,#'office-reader-pdf--params-header-footer-update)
    ("edit.watermark" "doc_watermark" ,#'office-reader-pdf--params-watermark)
    ("edit.watermark.update" "doc_watermark"
     ,(lambda () (append (office-reader-pdf--params-watermark) (list :replace t))))
    ("edit.background" "doc_background" ,#'office-reader-pdf--params-background)
    ("edit.background.update" "doc_background"
     ,(lambda () (append (office-reader-pdf--params-background) (list :replace t))))
    ("edit.bates" "doc_header_footer" ,#'office-reader-pdf--params-bates)
    ("edit.bates_files" "doc_bates_multi" ,#'office-reader-pdf--params-bates-files
     ,(office-reader-pdf--show-after "edit.bates_files"))
    ("comment.import" "doc_import_data"
     ,(lambda () (list :path (expand-file-name (read-file-name "Import comments from: ")))))
    ("comment.export" "doc_export_data"
     ,(lambda () (list :what "comments"
                       :path (office-reader-pdf--output-path "Export comments to: " "xfdf"))))
    ("bookmark.from_text_styles" "bookmark_from_text_styles"
     ,#'office-reader-pdf--params-text-styles)
    ("form.field.properties" "form_set_props" ,#'office-reader-pdf--params-field-properties)
    ("sign.digital" "sign_document" ,(lambda () (office-reader-pdf--params-sign nil t)))
    ("sign.certify" "sign_document" ,(lambda () (office-reader-pdf--params-sign t t)))
    ("sign.certify_invisible" "sign_document" ,(lambda () (office-reader-pdf--params-sign t nil)))
    ("actions.optimize_scans" "action_run"
     ,(lambda () (office-reader-pdf--params-action "Optimize Scanned Documents")))
    ("actions.distribution" "action_run"
     ,(lambda () (office-reader-pdf--params-action "Prepare for Distribution")))
    ("actions.wizard" "action_run" ,#'office-reader-pdf--params-action-wizard)
    ("create.file" "doc_create_multiple" ,#'office-reader-pdf--params-create-file
     ,#'office-reader-pdf--open-created)
    ("create.multiple" "doc_create_multiple" ,#'office-reader-pdf--params-create-multiple
     ,#'office-reader-pdf--open-created)
    ("create.multiple_separate" "doc_create_multiple" ,#'office-reader-pdf--params-create-separate
     ,#'office-reader-pdf--open-created)
    ("create.images" "doc_create_multiple" ,#'office-reader-pdf--params-create-images
     ,#'office-reader-pdf--open-created)
    ("create.clipboard" "doc_create_multiple" ,#'office-reader-pdf--params-create-clipboard
     ,#'office-reader-pdf--open-created)
    ("protect.password" "doc_protect" ,#'office-reader-pdf--params-protect)
    ("page.combine" "doc_combine" ,#'office-reader-pdf--params-combine
     ,#'office-reader-pdf--open-created)
    ("edit.text" "page_add_text"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :at (office-reader-pdf--click-point)
                       :text (read-string "Text to add: "))))
    ("edit.link" "link_add" ,#'office-reader-pdf--params-link)
    ("print.dialog" "doc_print"
     ,(lambda () (list :path (office-reader-pdf--output-path "Save print-ready PDF as: " "pdf")))))
  "Command map ids the engine has no headless tool for, or whose tool needs
arguments from the page: entries (ID TOOL PARAMS-FUNCTION AFTER-FUNCTION).
PARAMS-FUNCTION runs in the document buffer and returns the tool's arguments
as a plist, or is nil when the tool needs none.  AFTER-FUNCTION, when given,
is called with the tool's result and those arguments once the tool ran.")

(defun office-reader-pdf--tool-for (id)
  "Engine tool that runs command map ID, or nil.
ID itself is the tool when it names one."
  (cond ((office-reader-pdf--tool id) id)
        ((nth 1 (assoc id office-reader-pdf-command-tools)))
        (t (let ((tools nil))
             (maphash (lambda (name tool)
                        (when (equal (plist-get tool :command) id) (push (cons name tool) tools)))
                      (office-reader-pdf--tools))
             (car (or (cl-find-if-not (lambda (c) (plist-get (cdr c) :read_only)) tools)
                      (car tools)))))))

(defun office-reader-pdf--read-value (name schema)
  "Read argument NAME of an engine tool as its JSON SCHEMA describes."
  (let ((prompt (format "%s%s: " name (if-let* ((d (plist-get schema :description)))
                                          (format " (%s)" (truncate-string-to-width d 60 nil nil "…"))
                                        "")))
        (enum (plist-get schema :enum)))
    (cond
     ((member name '("page" "at"))
      (if (equal (plist-get schema :type) "integer")
          (office-reader-pdf--page-arg)
        (office-reader-pdf--click-point)))
     ((equal name "pages") (vector (office-reader-pdf--page-arg)))
     ((equal name "rect") (office-reader-pdf--drag-rect))
     ((equal name "points")
      (apply #'vector (mapcar (lambda (p) (vector (car p) (cdr p)))
                              (office-reader-pdf--drag-points))))
     ((equal name "point") (office-reader-pdf--click-point))
     ((member name '("path" "out" "out_dir" "folder" "file"))
      (expand-file-name (read-file-name prompt)))
     ((member name '("paths" "files")) (vector (expand-file-name (read-file-name prompt))))
     (enum (completing-read prompt enum nil t))
     (t (pcase (plist-get schema :type)
          ("integer" (truncate (read-number prompt)))
          ("number" (read-number prompt))
          ("boolean" (if (y-or-n-p prompt) t :false))
          ("string" (read-string prompt))
          (_ (json-parse-string (read-string (concat prompt "(JSON) "))
                                :object-type 'plist :array-type 'array
                                :null-object :null :false-object :false)))))))

(defun office-reader-pdf--schema-params (tool)
  "Arguments of engine TOOL: each required one but `doc', read from its schema."
  (let* ((schema (plist-get (office-reader-pdf--tool tool) :input_schema))
         (props (plist-get schema :properties)))
    (cl-loop for name in (plist-get schema :required)
             unless (equal name "doc")
             append (list (intern (concat ":" name))
                          (office-reader-pdf--read-value
                           name (plist-get props (intern (concat ":" name))))))))

(defun office-reader-pdf--params (id)
  "Arguments for command map ID, built from the page or read from the user."
  (let ((entry (assoc id office-reader-pdf-command-tools)))
    (cond (entry (and (nth 2 entry) (funcall (nth 2 entry))))
          ((office-reader-pdf--tool-for id)
           (office-reader-pdf--schema-params (office-reader-pdf--tool-for id))))))

(defun office-reader-pdf--show-result (id result)
  "Show the RESULT of read-only command ID."
  (let ((text (string-trim-right (pp-to-string result))))
    (if noninteractive
        (message "%s: %s" id text)
      (with-help-window (format "*PDF %s*" id)
        (princ text)))))

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql pdf)) file password)
  (condition-case err
      (let ((doc (if password
                     (office-reader-pdf-dyn-open-with-password (expand-file-name file) password)
                   (office-reader-pdf-dyn-open (expand-file-name file)))))
        (office-reader-pdf--initial-preferences doc)
        doc)
    (rust-error
     (if (string-match-p "password\\|encrypt" (error-message-string err))
         (signal 'office-reader-password-required (list file))
       (signal (car err) (cdr err))))))
(cl-defmethod office-reader-backend-page-count ((_ (eql pdf)) doc)
  (office-reader-pdf-dyn-page-count doc))
(cl-defmethod office-reader-backend-page-size ((_ (eql pdf)) doc page)
  (if (office-reader-pdf--composite-p doc)
      (let* ((rotation (office-reader-current-rotation))
             (geometry (office-reader-pdf--geometry doc page rotation))
             (size (cons (plist-get geometry :width) (plist-get geometry :height))))
        ;; The core turns the size itself when the view is turned.
        (if (memq rotation '(90 270)) (cons (cdr size) (car size)) size))
    (office-reader-pdf-dyn-page-size doc page)))
(cl-defmethod office-reader-backend-render-page ((_ (eql pdf)) doc page scale rotation invert)
  (if (office-reader-pdf--composite-p doc)
      (cons 'svg (office-reader-pdf--composite-svg doc page scale rotation invert))
    (cons 'png (office-reader-pdf-dyn-render-page-view
                doc page (max 1 (round (* scale (car (office-reader-pdf-dyn-page-size doc page)))))
                rotation invert))))

(defun office-reader-pdf--page-html (doc page)
  "HTML paragraphs of the text lines of PAGE of DOC."
  (mapconcat (lambda (line) (format "<p>%s</p>" (office-reader--xml-escape line)))
             (split-string (office-reader-pdf-dyn-text doc page) "\n" t "[ \t\r]+")
             "\n"))

(defun office-reader-pdf--html (body)
  "An HTML document around BODY that libxml reads as UTF-8."
  (concat "<html><head><meta charset=\"utf-8\"></head><body>\n" body "\n</body></html>"))

(cl-defmethod office-reader-backend-page-html ((_ (eql pdf)) doc page)
  (office-reader-pdf--html (office-reader-pdf--page-html doc page)))
(cl-defmethod office-reader-backend-document-html ((_ (eql pdf)) doc)
  (let ((count (office-reader-pdf-dyn-page-count doc)))
    (office-reader-pdf--html
     (mapconcat (lambda (page)
                  (format "<h2>Page %d / %d</h2>\n%s" (1+ page) count
                          (office-reader-pdf--page-html doc page)))
                (number-sequence 0 (1- count))
                "\n"))))
(cl-defmethod office-reader-backend-text ((_ (eql pdf)) doc)
  (mapconcat (lambda (page) (office-reader-pdf-dyn-text doc page))
             (number-sequence 0 (1- (office-reader-pdf-dyn-page-count doc)))
             "\n"))
(cl-defmethod office-reader-backend-outline ((_ (eql pdf)) doc)
  (cl-labels ((walk (items level)
                (cl-loop for item in items
                         append (cons (list level (plist-get item :title)
                                            (or (plist-get item :page) 0))
                                      (walk (plist-get item :children) (1+ level))))))
    (walk (office-reader-pdf--json (office-reader-pdf-dyn-outline doc)) 1)))
(cl-defmethod office-reader-backend-search ((_ (eql pdf)) doc query _case-sensitive limit)
  (mapcar (lambda (hit)
            (let ((page (plist-get hit :page)))
              (list page (plist-get hit :text) (plist-get hit :text)
                    (mapcar (lambda (r) (office-reader-pdf--rect-plist page r))
                            (plist-get hit :rects)))))
          (seq-take (office-reader-pdf--json (office-reader-pdf-dyn-find doc query)) limit)))
(cl-defmethod office-reader-backend-info ((_ (eql pdf)) doc)
  (let ((info (office-reader-pdf--json (office-reader-pdf-dyn-info doc))))
    (cl-loop for (key value) on info by #'cddr
             concat (format "%-12s %s\n" (substring (symbol-name key) 1)
                            (if (stringp value) value (format "%S" value))))))
(cl-defmethod office-reader-backend-editable-p ((_ (eql pdf)) doc)
  (plist-get (office-reader-pdf--json (office-reader-pdf-dyn-info doc)) :editable))
(cl-defmethod office-reader-backend-state ((_ (eql pdf)) doc)
  (office-reader-pdf--state-plist doc))

(cl-defmethod office-reader-backend-hit-test ((_ (eql pdf)) doc page x y extend)
  (let* ((state (office-reader-pdf--state doc))
         (glyph (office-reader-pdf-dyn-glyph-at doc page (float x) (float y)))
         (old (office-reader-pdf--state-selection state)))
    (setf (office-reader-pdf--state-selection state)
          (and glyph (if (and extend old (= (car old) page))
                         (list page (nth 1 old) glyph)
                       (list page glyph glyph))))
    (office-reader-pdf--state-plist doc)))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql pdf)) doc)
  (if-let* ((sel (office-reader-pdf--selected doc)))
      (mapcar (lambda (r) (office-reader-pdf--rect-plist (plist-get sel :page) r))
              (plist-get sel :rects))
    (when-let* ((item (office-reader-pdf--state-content (office-reader-pdf--state doc))))
      (list (office-reader-pdf--rect-plist (1- (plist-get item :page)) (plist-get item :rect))))))

(cl-defmethod office-reader-backend-execute ((_ (eql pdf)) doc id params)
  (let ((tool (office-reader-pdf--tool-for id)))
    (unless tool
      (user-error "office-reader: pdf command %s has no engine tool" id))
    (let* ((read-only (plist-get (office-reader-pdf--tool tool) :read_only))
           (before (office-reader-pdf-dyn-undo-label doc))
           (result (let ((office-reader-pdf--view-only buffer-read-only))
                     (office-reader-pdf--call doc tool params)))
           (after (nth 3 (assoc id office-reader-pdf-command-tools))))
      (when after (funcall after result params))
      (if read-only
          (progn (office-reader-pdf--show-result id result)
                 (append (list :result result) (office-reader-pdf--state-plist doc)))
        (let ((state (office-reader-pdf--state doc))
              (label (plist-get result :undo)))
          (when (and label (or (not (equal label before)) (plist-get result :dirty)))
            (push label (office-reader-pdf--state-undo state))
            (setf (office-reader-pdf--state-redo state) nil))
          (office-reader-pdf--changed doc (list :result result)))))))

(defun office-reader-pdf--history-step (doc from to)
  "Move the newest label of history slot FROM of DOC's state onto slot TO."
  (let ((state (office-reader-pdf--state doc)))
    (when-let* ((label (pop (cl-struct-slot-value 'office-reader-pdf--state from state))))
      (push label (cl-struct-slot-value 'office-reader-pdf--state to state)))))

(cl-defmethod office-reader-backend-undo ((_ (eql pdf)) doc)
  (let ((label (office-reader-pdf-dyn-undo doc)))
    (office-reader-pdf--history-step doc 'undo 'redo)
    (office-reader-pdf--changed doc (list :label label))))
(cl-defmethod office-reader-backend-redo ((_ (eql pdf)) doc)
  (let ((label (office-reader-pdf-dyn-redo doc)))
    (office-reader-pdf--history-step doc 'redo 'undo)
    (office-reader-pdf--changed doc (list :label label))))
(cl-defmethod office-reader-backend-undo-history ((_ (eql pdf)) doc)
  (or (office-reader-pdf--state-undo (office-reader-pdf--state doc))
      (when-let* ((label (office-reader-pdf-dyn-undo-label doc))) (list label))))
(cl-defmethod office-reader-backend-modified-p ((_ (eql pdf)) doc)
  (office-reader-pdf-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql pdf)) doc file _save-format)
  (office-reader-pdf-dyn-save doc (expand-file-name file) nil))

;;;; Mouse

(defun office-reader-pdf--field-at (page x y)
  "The form field under X Y of PAGE, or nil."
  (car (plist-get (office-reader-pdf--json
                   (office-reader-pdf-dyn-hit-test office-reader--doc page (float x) (float y)))
                  :fields)))

(defun office-reader-pdf--press (event extend)
  "Start a selection, or EXTEND it, at mouse EVENT; return its page point or nil."
  (when-let* ((hit (office-reader-pdf--locate event)))
    (pcase-let ((`(,page ,x ,y) hit)
                (state (office-reader-pdf--state office-reader--doc)))
      (setf (office-reader-pdf--state-click state) (list page x y)
            (office-reader-pdf--state-drag state) (list (cons x y)))
      (office-reader--apply-result
       (office-reader-backend-hit-test 'pdf office-reader--doc page x y extend))
      (cons x y))))

(defvar-local office-reader-pdf--tool 'select
  "Mouse tool: `select' selects text and shapes drawings, `hand' pans the page.")

(defun office-reader-pdf--pan (event)
  "Drag the page with the mouse from EVENT until the button is released."
  (let* ((start (event-start event))
         (x (car (posn-x-y start)))
         (y (cdr (posn-x-y start)))
         (hscroll (window-hscroll))
         (vscroll (window-vscroll nil t)))
    (track-mouse
      (let (ev)
        (while (progn (setq ev (read-event)) (mouse-movement-p ev))
          (when-let* ((pos (event-start ev))
                      (xy (posn-x-y pos)))
            (set-window-vscroll nil (max 0 (- vscroll (- (cdr xy) y))) t)
            (set-window-hscroll nil (max 0 (round (- hscroll (/ (- (car xy) x)
                                                               (frame-char-width)))))))))))
  (office-reader-pdf--rebase-scroll))

(defun office-reader-pdf--track-drag (page)
  "Follow the mouse until it is released; the last position on PAGE, (X . Y), or nil."
  (let (last ev)
    (track-mouse
      (while (progn (setq ev (read-event)) (mouse-movement-p ev))
        (when-let* ((point (office-reader-pdf--locate ev page)))
          (setq last (cons (nth 1 point) (nth 2 point))))))
    last))

(defun office-reader-pdf--click-p (state)
  "Non-nil when the last drag recorded in STATE stayed within 3 points of where it began."
  (let ((points (office-reader-pdf--state-drag state)))
    (cl-every (lambda (p) (and (< (abs (- (car p) (car (car points)))) 3)
                               (< (abs (- (cdr p) (cdr (car points)))) 3)))
              points)))

(defun office-reader-pdf-mouse-select (event)
  "Select text by dragging from EVENT; the drag also shapes drawn comments.
In edit mode, a click on a form field fills the field instead, and a press on
an added text box or image selects it: dragging moves it, dragging from its
lower right corner resizes it.  In a read-only document a click on a link
follows it.  With the hand tool the drag pans the page."
  (interactive "e")
  (office-reader--require-doc)
  (if (eq office-reader-pdf--tool 'hand)
      (office-reader-pdf--pan event)
    (pcase (office-reader-gesture-press event)
      ('t nil)
      ('tap (office-reader-pdf--click event))
      (_ (office-reader-pdf--press-and-select event)))))

(defun office-reader-pdf--click (event)
  "A click at EVENT that did not drag: follow the link under it, else act on the tap."
  (let ((hit (office-reader-pdf--locate event)))
    (unless (and hit (office-reader-pdf--follow-link-at hit))
      (office-reader-gesture-tap event))))

(defun office-reader-pdf--press-and-select (event)
  "Select at the press EVENT and follow the drag to its end."
  (let* ((hit (office-reader-pdf--locate event))
         (editing (office-reader-editing-p))
         (field (and hit editing
                     (office-reader-pdf--field-at (nth 0 hit) (nth 1 hit) (nth 2 hit))))
         (item (and hit editing (not field)
                    (office-reader-pdf--content-at (nth 0 hit) (nth 1 hit) (nth 2 hit)))))
    (cond
     (field (office-reader-pdf-fill-field (plist-get field :name)))
     (item (office-reader-pdf--content-press hit item))
     ((office-reader-pdf--press event nil)
      (let ((state (office-reader-pdf--state office-reader--doc))
            (page (car hit)))
        (track-mouse
          (let (ev)
            (while (progn (setq ev (read-event)) (mouse-movement-p ev))
              (when-let* ((point (office-reader-pdf--locate ev page)))
                (setf (office-reader-pdf--state-drag state)
                      (append (office-reader-pdf--state-drag state)
                              (list (cons (nth 1 point) (nth 2 point)))))
                (office-reader--apply-result
                 (office-reader-backend-hit-test 'pdf office-reader--doc page
                                                 (nth 1 point) (nth 2 point) t))))))
        (cond
         ((and (not editing) (office-reader-pdf--click-p state)
               (not (office-reader-pdf--follow-link-at hit)))
          (office-reader-gesture-tap event))
         ((and (not (office-reader-pdf--click-p state))
               (bound-and-true-p office-reader-selection-popup)
               (fboundp 'office-reader-selection-action-menu))
          (office-reader-selection-action-menu nil event))))))))

(defun office-reader-pdf-mouse-follow-link (event)
  "Follow the link under the mouse EVENT, also in edit mode."
  (interactive "e")
  (office-reader--require-doc)
  (office-reader-pdf--follow-link-at
   (or (office-reader-pdf--locate event) (user-error "Click on a page"))))

(defun office-reader-pdf-mouse-extend-selection (event)
  "Extend the text selection to EVENT."
  (interactive "e")
  (office-reader--require-doc)
  (office-reader-pdf--press event t))

(defun office-reader-pdf-mouse-select-word (event)
  "Select the word under EVENT."
  (interactive "e")
  (office-reader--require-doc)
  (when-let* ((hit (office-reader-pdf--locate event))
              (word (office-reader-pdf--json
                     (office-reader-pdf-dyn-word-at office-reader--doc (nth 0 hit)
                                                    (float (nth 1 hit)) (float (nth 2 hit))))))
    (setf (office-reader-pdf--state-selection (office-reader-pdf--state office-reader--doc))
          (list (nth 0 hit) (plist-get word :start) (1- (plist-get word :end))))
    (office-reader--apply-result (office-reader-pdf--state-plist office-reader--doc))))

;;;; Context menu

(defun office-reader-pdf-context-targets (page x y)
  "Context targets (command map `:context' symbols) at X Y of PAGE, nearest first."
  (let* ((doc office-reader--doc)
         (hit (office-reader-pdf--json (office-reader-pdf-dyn-hit-test doc page (float x) (float y))))
         (targets nil))
    (dolist (annot (plist-get hit :annotations))
      (pcase (downcase (or (plist-get annot :type) ""))
        ((or "highlight" "underline" "strikeout" "squiggly") (push 'highlight targets))
        ("redact" (push 'redaction targets))
        ("fileattachment" (push 'attachment targets))
        (_ (push 'comment targets)))
      (push 'annotation targets))
    (dolist (field (plist-get hit :fields))
      (push (if (equal (plist-get field :type) "signature") 'signature-field 'form-field) targets))
    (when (cl-some (lambda (link) (and (eql (plist-get link :page) (1+ page))
                                       (office-reader-pdf--rect-contains (plist-get link :rect) x y)))
                   (plist-get (office-reader-pdf--call doc "link_list" nil) :links))
      (push 'link targets))
    (when (plist-get (office-reader-pdf--call doc "image_hit" (list :page (1+ page) :point (vector x y)))
                     :images)
      (push 'image targets))
    (when-let* ((sel (office-reader-pdf--selected doc)))
      (when (and (= (plist-get sel :page) page)
                 (cl-some (lambda (r) (office-reader-pdf--rect-contains r x y)) (plist-get sel :rects)))
        (push 'selection targets)))
    (when-let* ((glyph (office-reader-pdf-dyn-glyph-at doc page (float x) (float y))))
      (when (office-reader-pdf--rect-contains
             (plist-get (nth glyph (office-reader-pdf--json (office-reader-pdf-dyn-glyph-rects doc page)))
                        :rect)
             x y)
        (push 'text targets)))
    (append (delete-dups (nreverse targets)) '(page))))

(defun office-reader-pdf-context-entries (targets)
  "Command entries offered for TARGETS in this buffer state, without duplicates."
  (let ((seen (make-hash-table :test #'equal)))
    (cl-loop for target in targets
             append (cl-loop for entry in (office-reader-commands-context-entries 'pdf target)
                             unless (gethash (plist-get entry :id) seen)
                             do (puthash (plist-get entry :id) t seen)
                             and collect entry))))

(defun office-reader-pdf--event-targets (event)
  "Context targets under mouse EVENT, nearest first; EVENT becomes the click.
Without an event on a page, the selection or else the page."
  (let ((hit (and event (office-reader-pdf--locate event))))
    (cond (hit
           (pcase-let ((`(,page ,x ,y) hit))
             (setf (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc))
                   (list page x y))
             (office-reader-pdf-context-targets page x y)))
          ((office-reader-pdf--selected office-reader--doc) '(selection page))
          (t '(page)))))

(defun office-reader-pdf--context-target ()
  "Context target of the object under the mouse, for menus and Embark.
A highlight or comment is an `annotation', the type the map's rows share."
  (let ((target (car (office-reader-pdf--event-targets
                      (and (mouse-event-p last-input-event) last-input-event)))))
    (if (memq target '(highlight comment)) 'annotation target)))

(defun office-reader-pdf-context-menu (&optional event)
  "Pop up the commands for the annotation, field, text or page under EVENT."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader--require-doc)
  (let ((targets (office-reader-pdf--event-targets event)))
    (popup-menu (easy-menu-create-menu
                 (symbol-name (car targets))
                 (mapcar #'office-reader-commands--menu-item
                         (office-reader-pdf-context-entries targets)))
                event)))

;;;; Commands

(defun office-reader-pdf--step-page (n)
  "Go N pages forward (back when negative); a two-page layout goes by rows."
  (office-reader--require-doc)
  (if (not (eql (office-reader-pdf--layout-option office-reader--doc :columns) 2))
      (office-reader-page-next n)
    (let ((anchor (office-reader-current-page)))
      (dotimes (_ (abs n))
        (setq anchor (if (> n 0)
                         (office-reader-pdf--next-anchor office-reader--doc anchor)
                       (office-reader-pdf--previous-anchor office-reader--doc anchor))))
      (office-reader-goto-page (1+ anchor)))))

(defun office-reader-pdf-next-page (&optional n)
  "Go forward N pages (rows of pages in a two-page layout)."
  (interactive "p")
  (office-reader-pdf--step-page (or n 1)))

(defun office-reader-pdf-previous-page (&optional n)
  "Go back N pages (rows of pages in a two-page layout)."
  (interactive "p")
  (office-reader-pdf--step-page (- (or n 1))))

(defun office-reader-pdf-first-page ()
  "Go to the first page."
  (interactive)
  (office-reader-page-first))

(defun office-reader-pdf-last-page ()
  "Go to the last page."
  (interactive)
  (office-reader-page-last))

(defun office-reader-pdf-scroll-forward ()
  "Scroll down a window height; at the bottom go to the next page."
  (interactive)
  (office-reader-pdf--scroll (max office-reader-vscroll-step (- (window-body-height nil t) 40))))

(defun office-reader-pdf-scroll-backward ()
  "Scroll up a window height; at the top go to the previous page."
  (interactive)
  (office-reader-pdf--scroll (- (max office-reader-vscroll-step (- (window-body-height nil t) 40)))))

(defun office-reader-pdf-scroll-line-down ()
  "Scroll down a step."
  (interactive)
  (office-reader-pdf--scroll office-reader-vscroll-step))

(defun office-reader-pdf-scroll-line-up ()
  "Scroll up a step."
  (interactive)
  (office-reader-pdf--scroll (- office-reader-vscroll-step)))

(defun office-reader-pdf-zoom-in ()
  "Zoom in."
  (interactive)
  (office-reader-zoom-in-quick))

(defun office-reader-pdf-zoom-out ()
  "Zoom out."
  (interactive)
  (office-reader-zoom-out-quick))

(defun office-reader-pdf-invert-pages ()
  "Toggle dark pages (inverted colours)."
  (interactive)
  (office-reader-dark-mode 'toggle))

(defun office-reader-pdf-quit-window ()
  "Quit the window showing the document."
  (interactive)
  (office-reader-quit))

(defun office-reader-pdf-bookmark-list ()
  "List Emacs bookmarks."
  (interactive)
  (bookmark-bmenu-list)
  (pop-to-buffer "*Bookmark List*"))

(defvar office-reader-pdf--last-query nil "Last text searched with `office-reader-pdf-isearch-forward'.")

(defun office-reader-pdf--find (query backward)
  "Highlight every match of QUERY and go to the first one after this page.
BACKWARD goes to the last one before it."
  (office-reader--require-doc)
  (when (string-empty-p query)
    (user-error "Empty search query"))
  (let* ((hits (office-reader-backend-search 'pdf office-reader--doc query nil office-reader-search-limit))
         (page (office-reader-current-page))
         (index (if backward
                    (or (cl-position-if (lambda (h) (< (car h) page)) hits :from-end t)
                        (1- (length hits)))
                  (or (cl-position-if (lambda (h) (>= (car h) page)) hits) 0))))
    (unless hits
      (user-error "No match for \"%s\"" query))
    (setq office-reader-pdf--last-query query
          office-reader-search--hits hits
          office-reader-search--index (1- index)
          office-reader--highlight-rects (cl-loop for hit in hits append (nth 3 hit)))
    (office-reader-search-next)))

(defun office-reader-pdf-isearch-forward (query)
  "Find QUERY: highlight every match and go to the next page holding one."
  (interactive (list (read-string "Find: " nil nil office-reader-pdf--last-query)))
  (office-reader-pdf--find query nil))

(defun office-reader-pdf-isearch-backward (query)
  "Find QUERY: highlight every match and go to the previous page holding one."
  (interactive (list (read-string "Find backward: " nil nil office-reader-pdf--last-query)))
  (office-reader-pdf--find query t))

(defun office-reader-pdf-copy ()
  "Copy the selected text, or the page text without a selection."
  (interactive)
  (office-reader--require-doc)
  (if-let* ((sel (office-reader-pdf--selected office-reader--doc)))
      (progn (kill-new (plist-get sel :text))
             (message "Copied %d characters" (length (plist-get sel :text))))
    (office-reader-copy-page-text)))

(defun office-reader-pdf--lines (page)
  "Text lines of 0-based PAGE; Form XObject text is made editable first when none."
  (let ((lines (plist-get (office-reader-pdf--call office-reader--doc "text_lines"
                                                   (list :page (1+ page)))
                          :lines)))
    (if (or lines (zerop (office-reader-pdf-dyn-prepare-page office-reader--doc page)))
        lines
      (office-reader--apply-result (office-reader-pdf--changed office-reader--doc nil))
      (plist-get (office-reader-pdf--call office-reader--doc "text_lines" (list :page (1+ page)))
                 :lines))))

(defun office-reader-pdf--line-at (lines x y)
  "The line of LINES under X Y, else the one vertically nearest Y."
  (or (cl-find-if (lambda (l) (office-reader-pdf--rect-contains (plist-get l :rect) x y)) lines)
      (car (cl-sort (copy-sequence lines) #'<
                    :key (lambda (l) (pcase-let ((`(,_ ,y0 ,_ ,y1) (plist-get l :rect)))
                                       (abs (- y (/ (+ y0 y1) 2.0)))))))))

(defun office-reader-pdf-edit-text ()
  "Replace the existing text line at the last click, read in the minibuffer."
  (interactive)
  (office-reader--require-editing)
  (let* ((page (office-reader-pdf--target-page))
         (lines (or (office-reader-pdf--lines page)
                    (user-error "No editable text on page %d" (1+ page))))
         (click (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc)))
         (line (if (eql (car click) page)
                   (office-reader-pdf--line-at lines (nth 1 click) (nth 2 click))
                 (let ((choices (mapcar (lambda (l) (cons (format "%d: %s" (plist-get l :line)
                                                                  (plist-get l :text))
                                                          l))
                                        lines)))
                   (cdr (assoc (completing-read "Edit line: " choices nil t) choices)))))
         (text (read-string (format "Line %d: " (plist-get line :line)) (plist-get line :text))))
    (office-reader-execute "text_edit" (list :page (1+ page) :line (plist-get line :line) :text text))))

(defun office-reader-pdf--field-value (field)
  "Read a new value for form FIELD (a plist from the engine)."
  (let ((name (plist-get field :name))
        (options (plist-get field :options)))
    (pcase (plist-get field :type)
      ("checkbox" (if (y-or-n-p (format "Check %s? " name)) t :false))
      ((or "combo" "radio") (completing-read (format "%s: " name) options nil t))
      ("list" (vconcat (completing-read-multiple (format "%s: " name) options nil t)))
      (_ (read-string (format "%s: " name) (plist-get field :value))))))

(defun office-reader-pdf-fill-field (name)
  "Fill the form field called NAME."
  (interactive
   (list (completing-read "Field: "
                          (mapcar (lambda (f) (plist-get f :name))
                                  (plist-get (office-reader-pdf--call office-reader--doc "form_fields" nil)
                                             :fields))
                          nil t)))
  (office-reader--require-editing)
  (let* ((field (or (cl-find name (plist-get (office-reader-pdf--call office-reader--doc "form_fields" nil)
                                             :fields)
                             :key (lambda (f) (plist-get f :name)) :test #'equal)
                    (user-error "No form field %s" name)))
         (values (make-hash-table :test #'equal)))
    (when (plist-get field :read_only)
      (user-error "Form field %s is read-only" name))
    (puthash name (office-reader-pdf--field-value field) values)
    (office-reader-execute "form_fill" (list :values values))))

(defun office-reader-pdf-form-fields ()
  "Fill a form field in edit mode; list the fields in view mode."
  (interactive)
  (office-reader--require-doc)
  (if (office-reader-editing-p)
      (call-interactively #'office-reader-pdf-fill-field)
    (office-reader-execute "form_fields")))

;; Must match `Script::name' in rust/pdf-dyn/src/fonts.rs.
(defconst office-reader-pdf-scripts
  '("korean" "japanese" "chinese-simplified" "chinese-traditional"
    "arabic" "hebrew" "thai" "devanagari" "other")
  "Scripts that `office-reader-pdf-script-font' sets an installed font for.")

(defun office-reader-pdf-script-font (script file style)
  "Use the font FILE for new text of SCRIPT in STYLE (`sans' or `serif') in edits.
SCRIPT is one of `office-reader-pdf-scripts'.  Without a choice, edits use
the first installed font of the script that has every character written."
  (interactive (list (completing-read "Script: " office-reader-pdf-scripts nil t nil nil "korean")
                     (read-file-name "Font file: " nil nil t)
                     (completing-read "Style: " '("sans" "serif") nil t nil nil "sans")))
  (office-reader--require-doc)
  (let ((font (condition-case err
                  (office-reader-pdf--json
                   (office-reader-pdf-dyn-set-script-font script (expand-file-name file) nil style))
                (rust-error (user-error "office-reader: %s is not a usable %s font: %s"
                                        file script (error-message-string err))))))
    (office-reader--cache-clear office-reader--cache)
    (office-reader--redisplay)
    (message "%s %s font: %s" (capitalize script) style (plist-get font :name))
    font))

(defun office-reader-pdf-korean-font (file style)
  "Use the font FILE for Korean text of STYLE (`sans' or `serif') in edits."
  (interactive (list (read-file-name "Korean font file: " nil nil t)
                     (completing-read "Style: " '("sans" "serif") nil t nil nil "sans")))
  (office-reader-pdf-script-font "korean" file style))
(make-obsolete 'office-reader-pdf-korean-font 'office-reader-pdf-script-font "0.2.0")

(defun office-reader-pdf-version ()
  "Show the package version and the installed fonts PDF edits use per script."
  (interactive)
  (office-reader-require-module 'pdf)
  (let ((fonts (office-reader-pdf--json (office-reader-pdf-dyn-script-fonts))))
    (message "office-reader %s (pdf engine pdfcraft; fonts %s)" office-reader-version
             (mapconcat (lambda (script)
                          (let ((sans (plist-get (plist-get fonts (intern (concat ":" script))) :sans)))
                            (format "%s: %s" script (or (plist-get sans :name) "none"))))
                        (butlast office-reader-pdf-scripts) ", "))))

;;;; View, page and file commands without an engine tool

(defun office-reader-pdf-layout-single ()
  "Show one page at a time."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--set-layout office-reader--doc :columns 1 :continuous nil))

(defun office-reader-pdf-layout-two-up ()
  "Show two pages side by side."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--set-layout office-reader--doc :columns 2))

(defun office-reader-pdf-toggle-continuous ()
  "Toggle continuous scrolling: the following pages are drawn below this one."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--set-layout
   office-reader--doc :continuous (not (office-reader-pdf--layout-option office-reader--doc :continuous))))

(defun office-reader-pdf-toggle-page-gaps ()
  "Toggle the gaps drawn between pages of a two-page or continuous layout."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--set-layout
   office-reader--doc :gaps (not (office-reader-pdf--layout-option office-reader--doc :gaps))))

(defun office-reader-pdf-toggle-cover ()
  "Toggle showing the first page alone in a two-page layout."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--set-layout
   office-reader--doc :cover (not (office-reader-pdf--layout-option office-reader--doc :cover))))

(defun office-reader-pdf--continuous-p ()
  "Non-nil when the image view draws following pages below the current one."
  (and office-reader--doc (eq office-reader--view-mode 'image)
       (office-reader-pdf--layout-option office-reader--doc :continuous)))

(defun office-reader-pdf--gap-pixels ()
  "Pixels of the gap between rows of the layout."
  (if (office-reader-pdf--layout-option office-reader--doc :gaps)
      (* office-reader-pdf--page-gap (office-reader-current-scale))
    0))

(defun office-reader-pdf--first-row-pixels (anchor)
  "Pixels of the first row at ANCHOR with the gap below it."
  (let ((geometry (office-reader-pdf--geometry office-reader--doc anchor
                                               (office-reader-current-rotation))))
    (+ (* (cadr (car (plist-get geometry :rows))) (office-reader-current-scale))
       (office-reader-pdf--gap-pixels))))

(defun office-reader-pdf--rebase-scroll ()
  "In a continuous layout, make the row at the window top the first row drawn."
  (when (office-reader-pdf--continuous-p)
    (let ((anchor (office-reader-current-page)))
      (while (let* ((next (office-reader-pdf--next-anchor office-reader--doc anchor))
                    (first (office-reader-pdf--first-row-pixels anchor))
                    (top (window-vscroll nil t)))
               (when (and (/= next anchor) (>= top first))
                 (office-reader-goto-page (1+ next))
                 (set-window-vscroll nil (round (- top first)) t)
                 (setq anchor next)
                 t))))))

(defun office-reader-pdf--scroll (pixels)
  "Scroll PIXELS down (up when negative), through the pages of a continuous layout."
  (cond
   ((not (office-reader-pdf--continuous-p))
    (if (> pixels 0) (office-reader-scroll-down pixels) (office-reader-scroll-up (- pixels))))
   (t (let ((target (+ (window-vscroll nil t) pixels))
            (anchor (office-reader-current-page)))
        (if (and (< target 0) (> anchor 0))
            (let ((previous (office-reader-pdf--previous-anchor office-reader--doc anchor)))
              (office-reader-goto-page (1+ previous))
              (set-window-vscroll nil (max 0 (round (+ (office-reader-pdf--first-row-pixels previous)
                                                       target)))
                                  t))
          (set-window-vscroll nil (max 0 target) t)
          (office-reader-pdf--rebase-scroll))))))

(defvar-local office-reader-pdf--back nil "Pages left by `office-reader-goto-page', newest first.")
(defvar-local office-reader-pdf--forward nil "Pages returned from with the previous view.")
(defvar office-reader-pdf--navigating nil "Non-nil while the view history moves.")

(define-advice office-reader-goto-page (:before (page) office-reader-pdf-history)
  "Remember the page left, for the previous and next view."
  (when (and (eq office-reader-format 'pdf) (not office-reader-pdf--navigating)
             (/= (1- page) (office-reader-current-page)))
    (push (office-reader-current-page) office-reader-pdf--back)
    (setq office-reader-pdf--forward nil)))

(defun office-reader-pdf--move-view (from to)
  "Go to the newest page of the list variable FROM, remembering this one on TO."
  (let ((target (car (symbol-value from)))
        (office-reader-pdf--navigating t))
    (unless target (user-error "No %s view" (if (eq from 'office-reader-pdf--back) "previous" "next")))
    (set from (cdr (symbol-value from)))
    (set to (cons (office-reader-current-page) (symbol-value to)))
    (office-reader-goto-page (1+ target))))

(defun office-reader-pdf-previous-view ()
  "Return to the page shown before the last jump."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--move-view 'office-reader-pdf--back 'office-reader-pdf--forward))

(defun office-reader-pdf-next-view ()
  "Go forward again after `office-reader-pdf-previous-view'."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--move-view 'office-reader-pdf--forward 'office-reader-pdf--back))

(defun office-reader-pdf--zoom-to-rect (page rect)
  "Zoom so RECT (X0 Y0 X1 Y1, points of 0-based PAGE) fills the window."
  (pcase-let* ((`(,x0 ,y0 ,x1 ,y1) rect)
               (edges (window-inside-pixel-edges))
               (scale (min (/ (float (max 100 (- (nth 2 edges) (nth 0 edges))))
                              (max 1.0 (abs (- x1 x0))))
                           (/ (float (max 100 (- (nth 3 edges) (nth 1 edges))))
                              (max 1.0 (abs (- y1 y0)))))))
    (unless (assq page (plist-get (office-reader-pdf--geometry office-reader--doc
                                                               (office-reader-current-page)
                                                               (office-reader-current-rotation))
                                  :cells))
      (office-reader-goto-page (1+ page)))
    (office-reader-set-scale scale)
    (let* ((cell (assq page (plist-get (office-reader-pdf--geometry office-reader--doc
                                                                    (office-reader-current-page)
                                                                    (office-reader-current-rotation))
                                       :cells)))
           (ox (if cell (nth 1 cell) 0.0))
           (oy (if cell (nth 2 cell) 0.0)))
      (set-window-vscroll nil (round (* scale (+ oy (min y0 y1)))) t)
      (set-window-hscroll nil (round (/ (* scale (+ ox (min x0 x1))) (frame-char-width)))))))

(defun office-reader-pdf-marquee-zoom ()
  "Zoom to the rectangle dragged next with the mouse."
  (interactive)
  (office-reader--require-doc)
  (let ((down nil) (up nil))
    (while (not down)
      (let ((event (read-event "Drag the area to zoom to")))
        (cond ((eq (car-safe event) 'down-mouse-1) (setq down event))
              ((memq event '(?\C-g escape)) (keyboard-quit)))))
    (while (not up)
      (let ((event (read-event)))
        (when (memq (car-safe event) '(drag-mouse-1 mouse-1)) (setq up event))))
    (let* ((start (office-reader-pdf--locate down))
           (end (and start (office-reader-pdf--locate up (car start)))))
      (unless (and start end) (user-error "Drag inside a page"))
      (office-reader-pdf--zoom-to-rect
       (car start) (list (nth 1 start) (nth 2 start) (nth 1 end) (nth 2 end))))))

(defun office-reader-pdf-select-tool ()
  "Use the mouse to select text and shape drawn comments."
  (interactive)
  (setq office-reader-pdf--tool 'select)
  (message "Select tool"))

(defun office-reader-pdf-hand-tool ()
  "Use the mouse to drag the page."
  (interactive)
  (setq office-reader-pdf--tool 'hand)
  (message "Hand tool"))

(defun office-reader-pdf-split ()
  "Split the window to view another part of the document side by side."
  (interactive)
  (office-reader--require-doc)
  (select-window (split-window-below)))

(defvar-local office-reader-pdf--hidden-interface nil
  "The header line and mode line (HEADER . MODE) while the interface is hidden.")

(defun office-reader-pdf--hide-interface (hide)
  "Hide the tool strip and mode line when HIDE, else show them."
  (cond ((and hide (not office-reader-pdf--hidden-interface))
         (setq office-reader-pdf--hidden-interface (cons header-line-format mode-line-format)
               header-line-format nil
               mode-line-format nil))
        ((and (not hide) office-reader-pdf--hidden-interface)
         (setq header-line-format (car office-reader-pdf--hidden-interface)
               mode-line-format (cdr office-reader-pdf--hidden-interface)
               office-reader-pdf--hidden-interface nil)))
  (force-mode-line-update))

(defun office-reader-pdf-toggle-interface ()
  "Hide or show the tool strip and the mode line."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--hide-interface (not office-reader-pdf--hidden-interface)))

(defun office-reader-pdf-read-mode ()
  "Read without distractions: read-only, fitted to the width, interface hidden.
Run again to bring the interface back."
  (interactive)
  (office-reader--require-doc)
  (if office-reader-pdf--hidden-interface
      (office-reader-pdf--hide-interface nil)
    (when (and (not buffer-read-only) (buffer-modified-p))
      (user-error "Save the changes before reading"))
    (office-reader-toggle-read-only -1)
    (office-reader-pdf--hide-interface t)
    (office-reader-fit-width)))

(defun office-reader-pdf-advanced-search (query case-sensitive)
  "List the matches of QUERY in the document, matching case when CASE-SENSITIVE."
  (interactive (list (read-string "Search for: ") (y-or-n-p "Match case? ")))
  (office-reader-occur query case-sensitive))

(defun office-reader-pdf-preferences ()
  "Open the customisation group of the package."
  (interactive)
  (customize-group 'office-reader))

(defun office-reader-pdf-close-all ()
  "Close every PDF document buffer, asking before one with unsaved changes."
  (interactive)
  (dolist (buffer (buffer-list))
    (when (provided-mode-derived-p (buffer-local-value 'major-mode buffer) 'office-reader-pdf-mode)
      (kill-buffer buffer))))

(defun office-reader-pdf-unlock (password)
  "Reopen the document with the permissions PASSWORD to lift its restrictions."
  (interactive (list (read-passwd "Permissions password: ")))
  (office-reader--require-doc)
  (when (buffer-modified-p) (user-error "Save or discard the changes before entering the password"))
  (setq office-reader--password password)
  (revert-buffer nil t)
  (message "%s" (if (plist-get (plist-get (office-reader-pdf--call office-reader--doc "doc_info" nil)
                                          :security)
                               :opened_as_owner)
                    "Permissions password accepted"
                  "That is not the permissions password; the document is still restricted")))

(defun office-reader-pdf-security-properties ()
  "Show how the document is protected."
  (interactive)
  (office-reader--require-doc)
  (office-reader-pdf--show-result
   "protect.properties"
   (plist-get (office-reader-pdf--call office-reader--doc "doc_info" nil) :security)))

(defun office-reader-pdf-page-properties ()
  "Show the size, rotation and label of the page commands act on."
  (interactive)
  (office-reader--require-doc)
  (let ((page (office-reader-pdf--target-page)))
    (office-reader-pdf--show-result
     "page.properties"
     (nth page (plist-get (office-reader-pdf--call office-reader--doc "doc_info" nil) :pages)))))

(defun office-reader-pdf--blank-pdf (width height)
  "Bytes of a one-page PDF of WIDTH by HEIGHT points."
  (let* ((objects (list "<< /Type /Catalog /Pages 2 0 R >>"
                        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
                        (format "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] >>" width height)))
         (out "%PDF-1.4\n")
         (offsets nil))
    (cl-loop for object in objects for number from 1
             do (push (length out) offsets)
             do (setq out (concat out (format "%d 0 obj\n%s\nendobj\n" number object))))
    (concat out
            (format "xref\n0 %d\n0000000000 65535 f \n" (1+ (length objects)))
            (mapconcat (lambda (offset) (format "%010d 00000 n \n" offset)) (nreverse offsets) "")
            (format "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n"
                    (1+ (length objects)) (length out)))))

(defconst office-reader-pdf--paper-sizes
  '(("Letter" 612 792) ("A4" 595 842) ("Legal" 612 1008) ("A3" 842 1191) ("A5" 420 595))
  "Paper names and their sizes in points.")

(defun office-reader-pdf-create-blank (file paper)
  "Write a one-page blank PDF of PAPER size to FILE and open it."
  (interactive
   (list (office-reader-pdf--output-path "Save new blank PDF as: " "pdf")
         (completing-read "Paper: " (mapcar #'car office-reader-pdf--paper-sizes) nil t nil nil
                          "A4")))
  (pcase-let ((`(,_ ,width ,height) (assoc paper office-reader-pdf--paper-sizes)))
    (let ((coding-system-for-write 'no-conversion))
      (write-region (office-reader-pdf--blank-pdf width height) nil file nil 'silent))
    (find-file file)))

(defun office-reader-pdf--ink-under-drag ()
  "Ids of the ink comments the last drag crossed."
  (let ((page (office-reader-pdf--target-page))
        (found nil))
    (dolist (point (office-reader-pdf--drag-points))
      (dolist (annot (plist-get (office-reader-pdf--json
                                 (office-reader-pdf-dyn-hit-test office-reader--doc page
                                                                 (float (car point))
                                                                 (float (cdr point))))
                                :annotations))
        (when (equal (downcase (or (plist-get annot :type) "")) "ink")
          (cl-pushnew (plist-get annot :id) found :test #'equal))))
    found))

(defun office-reader-pdf-erase-drawings ()
  "Delete the ink drawings the last mouse drag crossed."
  (interactive)
  (office-reader--require-editing)
  (let ((found (or (office-reader-pdf--ink-under-drag)
                   (user-error "No drawing under the last drag"))))
    (dolist (id found)
      (office-reader-execute "comment_delete" (list :id id)))
    (message "Erased %d drawing(s)" (length found))))

(defun office-reader-pdf--snapshot-svg (page rect)
  "SVG showing RECT (X0 Y0 X1 Y1, points) of 0-based PAGE as a picture."
  (pcase-let* ((`(,x0 ,y0 ,x1 ,y1) rect)
               (size (office-reader-pdf-dyn-page-size office-reader--doc page))
               (png (office-reader-pdf-dyn-render-page-view
                     office-reader--doc page (max 1 (round (* 3 (car size)))) 0 nil)))
    (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%.1f\" height=\"%.1f\" viewBox=\"%.2f %.2f %.2f %.2f\"><image x=\"0\" y=\"0\" width=\"%.2f\" height=\"%.2f\" xlink:href=\"data:image/png;base64,%s\"/></svg>\n"
            (- x1 x0) (- y1 y0) x0 y0 (- x1 x0) (- y1 y0) (car size) (cdr size)
            (base64-encode-string png t))))

(defun office-reader-pdf-snapshot (file)
  "Save the rectangle last dragged on the page as a picture in FILE (SVG)."
  (interactive (list (office-reader-pdf--output-path "Save snapshot as: " "svg")))
  (office-reader--require-doc)
  (let* ((rect (append (office-reader-pdf--drag-rect) nil))
         (svg (progn (when (or (< (- (nth 2 rect) (nth 0 rect)) 2) (< (- (nth 3 rect) (nth 1 rect)) 2))
                       (user-error "Drag a rectangle around the area to take"))
                     (office-reader-pdf--snapshot-svg (office-reader-pdf--target-page) rect))))
    (let ((coding-system-for-write 'utf-8)) (write-region svg nil file nil 'silent))
    (when (display-graphic-p)
      (with-current-buffer (get-buffer-create "*PDF snapshot*")
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert-image (create-image svg 'svg t)))
        (special-mode)
        (display-buffer (current-buffer))))
    (message "Snapshot saved to %s" file)))

(defcustom office-reader-pdf-saved-signature nil
  "Text Fill & Sign places as a signature; nil asks once and remembers it."
  :type '(choice (const :tag "Ask" nil) string)
  :group 'office-reader)

(defcustom office-reader-pdf-saved-initials nil
  "Text Fill & Sign places as initials; nil asks once and remembers it."
  :type '(choice (const :tag "Ask" nil) string)
  :group 'office-reader)

(defun office-reader-pdf--save-option (option value)
  "Set OPTION to VALUE, and keep it across sessions when Emacs can save settings."
  (if (and (not noninteractive) (or custom-file user-init-file))
      (customize-save-variable option value)
    (customize-set-variable option value)))

(defun office-reader-pdf--saved-text (kind)
  "The saved signature or initials of KIND (\"signature\" or \"initials\"), asked once."
  (let ((option (if (equal kind "signature")
                    'office-reader-pdf-saved-signature
                  'office-reader-pdf-saved-initials)))
    (or (symbol-value option)
        (let ((text (read-string (format "%s: " (capitalize kind)))))
          (when (string-empty-p text) (user-error "No %s given" kind))
          (office-reader-pdf--save-option option text)
          text))))

(defun office-reader-pdf-change-signature (text)
  "Save TEXT as the signature Fill & Sign places."
  (interactive (list (read-string "New signature: " office-reader-pdf-saved-signature)))
  (office-reader-pdf--save-option 'office-reader-pdf-saved-signature text))

(defun office-reader-pdf-remove-signature ()
  "Forget the saved signature."
  (interactive)
  (office-reader-pdf--save-option 'office-reader-pdf-saved-signature nil)
  (message "Saved signature removed"))

(defun office-reader-pdf-change-initials (text)
  "Save TEXT as the initials Fill & Sign places."
  (interactive (list (read-string "New initials: " office-reader-pdf-saved-initials)))
  (office-reader-pdf--save-option 'office-reader-pdf-saved-initials text))

(defun office-reader-pdf-remove-initials ()
  "Forget the saved initials."
  (interactive)
  (office-reader-pdf--save-option 'office-reader-pdf-saved-initials nil)
  (message "Saved initials removed"))

(setf (alist-get 'pdf office-reader-engine-overrides)
      '(("view.rotate.cw" . office-reader-rotate-cw)
        ("view.rotate.ccw" . office-reader-rotate-ccw)
        ("view.fit_visible" . office-reader-fit-page)
        ("view.fit_one_page" . office-reader-fit-page)
        ("view.fit_width_scrolling" . office-reader-fit-width)
        ("view.full_screen" . office-reader-presentation-mode)
        ("view.full_screen_with_menu_bar" . toggle-frame-fullscreen)
        ("view.side_panel" . office-reader-outline)
        ("view.tools_pane" . office-reader-ribbon)
        ("file.open" . find-file)
        ("file.close" . kill-current-buffer)
        ("file.close_all" . office-reader-pdf-close-all)
        ("create.blank" . office-reader-pdf-create-blank)
        ("view.layout.single" . office-reader-pdf-layout-single)
        ("view.layout.two_up" . office-reader-pdf-layout-two-up)
        ("view.continuous" . office-reader-pdf-toggle-continuous)
        ("view.page_gaps" . office-reader-pdf-toggle-page-gaps)
        ("view.layout.cover" . office-reader-pdf-toggle-cover)
        ("view.previous_view" . office-reader-pdf-previous-view)
        ("view.next_view" . office-reader-pdf-next-view)
        ("view.marquee_zoom" . office-reader-pdf-marquee-zoom)
        ("view.select_tool" . office-reader-pdf-select-tool)
        ("view.hand_tool" . office-reader-pdf-hand-tool)
        ("view.split" . office-reader-pdf-split)
        ("view.toggle_interface" . office-reader-pdf-toggle-interface)
        ("view.read_mode" . office-reader-pdf-read-mode)
        ("edit.advanced_search" . office-reader-pdf-advanced-search)
        ("edit.snapshot" . office-reader-pdf-snapshot)
        ("app.preferences" . office-reader-pdf-preferences)
        ("protect.unlock" . office-reader-pdf-unlock)
        ("protect.properties" . office-reader-pdf-security-properties)
        ("page.properties" . office-reader-pdf-page-properties)
        ("redact.properties" . office-reader-pdf-redact-properties)
        ("comment.eraser" . office-reader-pdf-erase-drawings)
        ("sign.fill.signature.change" . office-reader-pdf-change-signature)
        ("sign.fill.signature.remove" . office-reader-pdf-remove-signature)
        ("sign.fill.initials.change" . office-reader-pdf-change-initials)
        ("sign.fill.initials.remove" . office-reader-pdf-remove-initials)
        ("file.save" . office-reader-save)
        ("file.save_as" . office-reader-write-file)
        ("file.revert" . office-reader-revert)
        ("file.properties" . office-reader-document-info)
        ("edit.undo" . office-reader-undo)
        ("edit.redo" . office-reader-redo)
        ("edit.copy" . office-reader-pdf-copy)
        ("edit.edit_text" . office-reader-pdf-edit-text)
        ("form.fields" . office-reader-pdf-form-fields)
        ("help.shortcuts" . describe-mode)
        ("help.about" . office-reader-pdf-version)))

(setf (alist-get 'pdf office-reader-engine-params)
      (cl-loop for row in (office-reader-command-map-rows 'pdf)
               for id = (plist-get row :id)
               unless (or (plist-get row :hidden) (string-prefix-p "ui." id))
               collect (let ((id id)) (cons id (lambda () (office-reader-pdf--params id))))))

;;;; Mode

(defvar-keymap office-reader-pdf-mode-map
  :doc "User bindings for PDF view mode; they take precedence over generated keys."
  "<down-mouse-1>" #'office-reader-pdf-mouse-select
  "<mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "S-<down-mouse-1>" #'office-reader-pdf-mouse-extend-selection
  "C-<down-mouse-1>" #'office-reader-pdf-mouse-follow-link
  "<double-mouse-1>" #'office-reader-pdf-mouse-select-word
  "<down-mouse-3>" #'office-reader-pdf-context-menu
  "<mouse-3>" #'ignore
  "<remap> <kill-ring-save>" #'office-reader-pdf-copy)

(defvar-keymap office-reader-pdf-edit-map
  :doc "User bindings for PDF edit mode; they take precedence over generated keys."
  :parent office-reader-pdf-mode-map)

;;;###autoload
(define-derived-mode office-reader-pdf-mode office-reader-mode "PDF"
  "Major mode for PDF documents.
Opens read-only; \\[office-reader-toggle-read-only] edits: annotations, existing
text (\\[office-reader-pdf-edit-text] at the clicked line), form fields, pages
and the engine's other tools; \\[save-buffer] saves through pdfcraft.  Keys,
menus and the context menu come from command-map/pdf.eld;
`office-reader-pdf-mode-map' and `office-reader-pdf-edit-map' hold user
bindings that win over them."
  ;; A PDF visits with `no-conversion', leaving a unibyte buffer; the text view needs
  ;; a multibyte one.
  (set-buffer-multibyte t)
  (setq-local office-reader-context-target-function #'office-reader-pdf--context-target)
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'pdf)))
    (office-reader-setup 'pdf
                         (make-composed-keymap office-reader-pdf-mode-map view)
                         (make-composed-keymap office-reader-pdf-edit-map edit))))

(defun office-reader-pdf-download-module ()
  "Download the prebuilt PDF module."
  (interactive)
  (office-reader-download-module 'pdf))

(defun office-reader-pdf-build-module ()
  "Build the PDF module from source."
  (interactive)
  (office-reader-build-module 'pdf))

(provide 'office-reader-pdf)
(require 'office-reader-pdf-panels)
(require 'office-reader-pdf-objects)
(require 'office-reader-pdf-props)
(require 'office-reader-azw4)
;;; office-reader-pdf.el ends here
