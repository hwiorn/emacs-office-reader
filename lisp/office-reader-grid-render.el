;;; office-reader-grid-render.el --- Draw spreadsheet viewports as buffer text  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Turns `office-reader-grid-dyn-viewport' results into buffer text for
;; `office-reader-grid-mode': one buffer line per visible sheet row, a
;; row-number prefix, one fixed-width field per visible column followed by a
;; gridline character, cell styles as faces, merged cells as one field,
;; text overflowing into empty neighbours, hidden rows and columns skipped and
;; frozen panes kept in place.  Only the rows and columns that fit the window
;; are fetched: one viewport call, or one per frozen-pane quadrant while the
;; panes are scrolled apart.  Charts are placed over their anchor cells as
;; SVG image slices, one per line, or as a text label without image support.
;;
;; Column widths come from the engine in pixels and become characters at
;; `office-reader-grid-pixels-per-char' times the zoom.

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'subr-x)

(declare-function office-reader-grid-dyn-outline "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-viewport "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-chart-svg "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-sparklines "office-reader-grid-dyn")

(defgroup office-reader-grid nil
  "Spreadsheet (XLSX/CSV) mode of office-reader."
  :group 'office-reader
  :prefix "office-reader-grid-")

(defcustom office-reader-grid-pixels-per-char 8
  "Engine pixels drawn as one character column at zoom 1."
  :type 'number)

(defcustom office-reader-grid-row-pixels 20
  "Engine pixels of row height that one buffer line stands for (charts)."
  :type 'number)

(defconst office-reader-grid-max-rows 1048576 "Rows of a sheet.")
(defconst office-reader-grid-max-cols 16384 "Columns of a sheet.")
(defconst office-reader-grid--default-col-px 64 "Width of a column the engine has not reported.")

;;;; Faces

(defface office-reader-grid-header
  '((((class color) (min-colors 88) (background light))
     :background "#e9e9e9" :foreground "#444444")
    (((class color) (min-colors 88) (background dark))
     :background "#2d2d2d" :foreground "#bbbbbb")
    (t :inherit mode-line-inactive))
  "Column letters and row numbers.")

(defface office-reader-grid-header-active
  '((((class color) (min-colors 88) (background light))
     :background "#d2e6d8" :foreground "#185c37" :weight bold)
    (((class color) (min-colors 88) (background dark))
     :background "#24453a" :foreground "#9fd8b4" :weight bold)
    (t :inherit mode-line :weight bold))
  "Column letters and row numbers of the selection.")

(defface office-reader-grid-gridline
  '((((class color) (min-colors 88) (background light)) :foreground "#d4d4d4")
    (((class color) (min-colors 88) (background dark)) :foreground "#4a4a4a")
    (t :inherit shadow))
  "Gridline characters between cells.")

(defface office-reader-grid-frozen
  '((((class color) (min-colors 88)) :foreground "#8a8a8a" :weight bold)
    (t :inherit shadow :weight bold))
  "Divider of frozen panes.")

(defface office-reader-grid-selection
  '((((class color) (min-colors 88) (background light)) :background "#cfe3fa")
    (((class color) (min-colors 88) (background dark)) :background "#2f4a6b")
    (t :inverse-video t))
  "Selected cells.")

(defface office-reader-grid-active-cell
  '((((class color) (min-colors 88) (background light))
     :box (:line-width (-1 . -1) :color "#217346") :background "#ffffff")
    (((class color) (min-colors 88) (background dark))
     :box (:line-width (-1 . -1) :color "#5fbf86") :background "#1e1e1e")
    (t :inverse-video t :underline t))
  "The active cell.")

;; Relative luminance per WCAG 2.x.
(defun office-reader-grid--luminance (color)
  "Relative luminance of COLOR (a name or #rrggbb), or nil when unknown."
  (when-let* ((rgb (color-name-to-rgb color)))
    (cl-flet ((lin (c) (if (<= c 0.03928) (/ c 12.92) (expt (/ (+ c 0.055) 1.055) 2.4))))
      (+ (* 0.2126 (lin (nth 0 rgb))) (* 0.7152 (lin (nth 1 rgb))) (* 0.0722 (lin (nth 2 rgb)))))))

(defun office-reader-grid--text-color-on (background)
  "Black or white, whichever reads better on BACKGROUND."
  (let ((l (office-reader-grid--luminance background)))
    (if (and l (< l 0.179)) "#ffffff" "#000000")))

(defface office-reader-grid-fill-handle
  '((((class color) (min-colors 88)) :background "#217346" :foreground "#ffffff")
    (t :inverse-video t))
  "Fill handle at the bottom-right corner of the selection.
It sits on the corner cell's last character, which stays readable on it.")

(defface office-reader-grid-editing
  '((t :inherit highlight))
  "The active cell while its text is being edited.")

(defface office-reader-grid-filter-button
  '((t :inherit button))
  "Filter drop-down buttons.")

(defface office-reader-grid-comment
  '((((class color)) :foreground "red")
    (t :weight bold))
  "Comment markers.")

(defface office-reader-grid-hyperlink
  '((t :inherit link))
  "Cells holding a hyperlink.")

(defface office-reader-grid-chart
  '((((class color) (min-colors 88) (background light))
     :background "#eef3fb" :foreground "#2b579a" :weight bold)
    (((class color) (min-colors 88) (background dark))
     :background "#1f2b3d" :foreground "#9cc3ff" :weight bold)
    (t :inverse-video t))
  "Chart labels shown without image support.")

;;;; A1 references

(defun office-reader-grid-column-name (col)
  "Letters of 0-based column COL (0 is \"A\")."
  (let ((n (1+ col))
        (name ""))
    (while (> n 0)
      (setq name (concat (string (+ ?A (% (1- n) 26))) name)
            n (/ (1- n) 26)))
    name))

(defun office-reader-grid-column-index (letters)
  "0-based column of LETTERS such as \"AB\"."
  (1- (seq-reduce (lambda (acc ch) (+ (* acc 26) (- (upcase ch) ?A -1))) letters 0)))

(defun office-reader-grid-a1 (row col)
  "A1 reference of 0-based ROW and COL."
  (format "%s%d" (office-reader-grid-column-name col) (1+ row)))

(defun office-reader-grid-parse-a1 (ref)
  "(ROW . COL) of A1 reference REF (\"$\" allowed), or nil."
  (let ((case-fold-search t))
    (when (string-match "\\`\\$?\\([A-Z]\\{1,3\\}\\)\\$?\\([0-9]+\\)\\'" ref)
      (cons (1- (string-to-number (match-string 2 ref)))
            (office-reader-grid-column-index (match-string 1 ref))))))

(defun office-reader-grid-parse-range (ref)
  "(ROW0 COL0 ROW1 COL1) of range REF, inclusive and ordered.
REF is a cell, \"B2:D5\", whole columns \"B:D\" or whole rows \"3:4\",
optionally after \"Sheet!\"."
  (let* ((case-fold-search t)
         (ref (if (string-match "!\\([^!]*\\)\\'" ref) (match-string 1 ref) ref))
         (parts (split-string ref ":"))
         (a (car parts))
         (b (or (cadr parts) a)))
    (cond
     ((and (string-match-p "\\`\\$?[A-Z]+\\'" a) (string-match-p "\\`\\$?[A-Z]+\\'" b))
      (let ((c0 (office-reader-grid-column-index (string-remove-prefix "$" a)))
            (c1 (office-reader-grid-column-index (string-remove-prefix "$" b))))
        (list 0 (min c0 c1) (1- office-reader-grid-max-rows) (max c0 c1))))
     ((and (string-match-p "\\`\\$?[0-9]+\\'" a) (string-match-p "\\`\\$?[0-9]+\\'" b))
      (let ((r0 (1- (string-to-number (string-remove-prefix "$" a))))
            (r1 (1- (string-to-number (string-remove-prefix "$" b)))))
        (list (min r0 r1) 0 (max r0 r1) (1- office-reader-grid-max-cols))))
     (t
      (let ((p (office-reader-grid-parse-a1 a))
            (q (office-reader-grid-parse-a1 b)))
        (unless (and p q)
          (error "Not a cell range: %s" ref))
        (list (min (car p) (car q)) (min (cdr p) (cdr q))
              (max (car p) (car q)) (max (cdr p) (cdr q))))))))

(defun office-reader-grid-range-string (r0 c0 r1 c1)
  "A1 range of ROW0 COL0 ROW1 COL1; a single cell when they agree."
  (if (and (= r0 r1) (= c0 c1))
      (office-reader-grid-a1 r0 c0)
    (concat (office-reader-grid-a1 r0 c0) ":" (office-reader-grid-a1 r1 c1))))

;;;; Layout

(cl-defstruct (office-reader-grid-layout
               (:constructor office-reader-grid--make-layout)
               (:copier nil))
  "Where the drawn rows and columns are.
ROWS and COLS are vectors of the visible sheet rows and columns in display
order.  ROW-LINE maps a row to (BOL . PREFIX-END), CELL-POS a cell key (see
`office-reader-grid--key') to (BEG . END) of its field, COL-X a column to
its first display column and COL-W to its width in characters.  COL-PX and
ROW-PX hold the engine sizes in pixels.  FROZEN is (ROWS . COLS) or nil.
GUTTER is the number of characters of the outline gutter at the start of each
row line (0 without a row outline); PREFIX includes it."
  rows cols prefix row-line cell-pos col-x col-w col-px row-px frozen gridlines gutter)

(defsubst office-reader-grid--key (row col)
  "Hash key of cell ROW, COL."
  (+ (* row office-reader-grid-max-cols) col))

(defun office-reader-grid--px-chars (px zoom)
  "Characters for PX engine pixels at ZOOM; 0 for a hidden column."
  (if (<= px 0)
      0
    (max 1 (round (* zoom px) office-reader-grid-pixels-per-char))))

(defun office-reader-grid-layout-cell-bounds (layout row col)
  "(BEG . END) of cell ROW, COL in LAYOUT, or nil when it is not drawn."
  (gethash (office-reader-grid--key row col) (office-reader-grid-layout-cell-pos layout)))

;;;; Fetching

(defun office-reader-grid--ranges (start frozen count limit)
  "Index ranges (START . N) to fetch: FROZEN leading ones, COUNT from START."
  (let ((start (max start frozen)))
    (mapcar (lambda (r) (cons (car r) (max 0 (min (cdr r) (- limit (car r))))))
            (cond ((zerop frozen) (list (cons start count)))
                  ((= start frozen) (list (cons 0 (+ frozen count))))
                  (t (list (cons 0 frozen) (cons start count)))))))

(defun office-reader-grid--estimate-cols (start chars widths zoom)
  "Columns from START that fill CHARS characters, by the WIDTHS cache."
  (let ((n 0) (x 0))
    (while (and (< x chars) (< (+ start n) office-reader-grid-max-cols))
      (setq x (+ x 1 (office-reader-grid--px-chars
                      (gethash (+ start n) widths office-reader-grid--default-col-px) zoom))
            n (1+ n)))
    (+ n 2)))

(defun office-reader-grid--fetch (doc sheet row-ranges col-ranges)
  "Viewports of DOC's SHEET for every pair of ROW-RANGES and COL-RANGES.
Return quadrants (ROW0 NROWS COL0 NCOLS VP)."
  (let (quads)
    (dolist (rr row-ranges)
      (dolist (cr col-ranges)
        (when (and (> (cdr rr) 0) (> (cdr cr) 0))
          (push (list (car rr) (cdr rr) (car cr) (cdr cr)
                      (office-reader-grid-dyn-viewport doc sheet (car rr) (car cr)
                                                       (cdr rr) (cdr cr)))
                quads))))
    (nreverse quads)))

(defun office-reader-grid--quad (quads row col)
  "Quadrant of QUADS holding ROW and COL, or nil."
  (cl-find-if (lambda (q) (and (<= (nth 0 q) row) (< row (+ (nth 0 q) (nth 1 q)))
                               (<= (nth 2 q) col) (< col (+ (nth 2 q) (nth 3 q)))))
              quads))

(defun office-reader-grid--visible (quads ranges axis)
  "Visible indices of RANGES along AXIS (`row' or `col') with their pixel sizes.
Return a list of (INDEX . PX), skipping hidden ones."
  (let (out)
    (dolist (r ranges)
      (let* ((q (cl-find-if (lambda (q) (if (eq axis 'row)
                                            (= (nth 0 q) (car r))
                                          (= (nth 2 q) (car r))))
                            quads))
             (vp (nth 4 q)))
        (when vp
          (let ((sizes (aref vp (if (eq axis 'row) 8 7)))
                (hidden (aref vp (if (eq axis 'row) 10 11))))
            (dotimes (i (length sizes))
              (let ((px (aref sizes i))
                    (idx (+ (car r) i)))
                (unless (or (<= px 0) (memq idx hidden))
                  (push (cons idx px) out))))))))
    (nreverse out)))

;;;; Cell text

(defun office-reader-grid--fit (text width halign number-p)
  "TEXT laid out in exactly WIDTH columns with HALIGN.
A number that does not fit shows as #### as in Excel."
  (let ((tw (string-width text)))
    (cond
     ((<= width 0) "")
     ((<= tw width)
      (let ((gap (- width tw)))
        (pcase halign
          ((or 'right 'distributed) (concat (make-string gap ?\s) text))
          ((or 'center 'center-across)
           (let ((l (/ gap 2)))
             (concat (make-string l ?\s) text (make-string (- gap l) ?\s))))
          ('fill (if (zerop tw)
                     (make-string width ?\s)
                   (truncate-string-to-width
                    (apply #'concat (make-list (1+ (/ width tw)) text)) width nil ?\s)))
          (_ (concat text (make-string gap ?\s))))))
     (number-p (make-string width ?#))
     (t (truncate-string-to-width text width nil ?\s)))))

(defun office-reader-grid--slice (text from to)
  "Columns FROM to TO of TEXT, padded with spaces."
  (truncate-string-to-width text to from ?\s))

(defun office-reader-grid--style-face (style)
  "Face plist of engine STYLE vector, or nil for the default look."
  (let ((face nil)
        (borders (aref style 10)))
    (when (aref style 0) (setq face (plist-put face :weight 'bold)))
    (when (aref style 1) (setq face (plist-put face :slant 'italic)))
    (when (aref style 2)
      (setq face (plist-put face :underline (if (memq (aref style 2) '(double double-accounting))
                                                '(:style double-line) t))))
    (when (aref style 3) (setq face (plist-put face :strike-through t)))
    (when (aref style 4)
      (unless (and (not (aref style 5))
                   (eq (frame-parameter nil 'background-mode) 'dark)
                   (equal (office-reader-grid--text-color-on (aref style 4)) "#ffffff"))
        (setq face (plist-put face :foreground (aref style 4)))))
    (when (aref style 5)
      (setq face (plist-put face :background (aref style 5)))
      ;; A filled cell with automatic text colour gets black or white text by the
      ;; fill's brightness, as Excel does, not the theme's foreground.
      (unless (aref style 4)
        (setq face (plist-put face :foreground
                              (office-reader-grid--text-color-on (aref style 5))))))
    (when (and (aref borders 3) (not (plist-get face :underline)))
      (setq face (plist-put face :underline
                            (list :color (or (cdr (aref borders 3)) 'foreground-color)))))
    (when (aref borders 2)
      (setq face (plist-put face :overline (or (cdr (aref borders 2)) t))))
    face))

(defun office-reader-grid--border-face (style side)
  "Face of a gridline drawn as SIDE (0 left, 1 right) border of STYLE, or nil."
  (when-let* ((border (and style (aref (aref style 10) side))))
    (append (list :foreground (or (cdr border) "black"))
            (when (memq (car border) '(medium thick double mediumDashed))
              (list :weight 'bold)))))

;;;; Drawing

(defvar office-reader-grid--outline-rows nil
  "Row outline of the sheet being drawn: the plist `:rows' of the engine's outline.")

(defconst office-reader-grid--outline-max-levels 3
  "Outline levels drawn in the gutter; deeper groups are still outlined by the engine.")

(defun office-reader-grid--outline (doc sheet)
  "Outline plist of SHEET of DOC from the engine (:rows, :cols)."
  (office-reader--parse-json (office-reader-grid-dyn-outline doc sheet)))

(defun office-reader-grid--gutter-width (outline)
  "Characters of gutter the row OUTLINE needs."
  (min office-reader-grid--outline-max-levels
       (or (plist-get (plist-get outline :rows) :maxLevel) 0)))

(defun office-reader-grid--gutter-string (row width)
  "The WIDTH gutter characters of ROW from `office-reader-grid--outline-rows'.
Column K shows level K+1: a bar inside a group of that level, and on its
summary row a - (open) or + (collapsed) button."
  (let ((groups (append (plist-get office-reader-grid--outline-rows :groups) nil))
        (chars nil))
    (dotimes (k width)
      (let* ((level (1+ k))
             (summary (seq-find (lambda (g) (and (= (plist-get g :level) level)
                                                 (plist-get g :hasSummary)
                                                 (= (plist-get g :summary) row)))
                                groups))
             (inside (seq-find (lambda (g) (and (= (plist-get g :level) level)
                                                (<= (plist-get g :start) row (plist-get g :end))))
                               groups)))
        (push (cond (summary
                     (propertize (if (eq (plist-get summary :collapsed) t) "+" "-")
                                 'face 'office-reader-grid-header-active
                                 'office-reader-grid-outline-toggle (cons row level)
                                 'mouse-face 'highlight
                                 'help-echo "Collapse or expand this group"))
                    (inside (propertize "│" 'face 'office-reader-grid-header))
                    (t (propertize " " 'face 'office-reader-grid-header)))
              chars)))
    (apply #'concat (nreverse chars))))

(defun office-reader-grid--prefix-width (rows)
  "Width of the row-number prefix for ROWS."
  (max 4 (1+ (length (number-to-string (1+ (if (zerop (length rows)) 0
                                              (aref rows (1- (length rows))))))))))

(defun office-reader-grid-render (doc sheet top left lines width zoom frozen widths)
  "Draw DOC's SHEET into the current buffer, which is erased first.
TOP and LEFT are the first scrolled row and column; LINES and WIDTH the
window body size in lines and characters; ZOOM scales column widths; FROZEN
is (ROWS . COLS) as last seen, or nil; WIDTHS caches column pixel widths and
is updated.  Return (LAYOUT . VIEWPORTS), VIEWPORTS being the quadrants
fetched."
  (let* ((fr (or (car frozen) 0))
         (fc (or (cdr frozen) 0))
         (lines (max 1 lines))
         (row-ranges (office-reader-grid--ranges top fr (+ (max 1 (- lines fr)) 4)
                                                 office-reader-grid-max-rows))
         (frozen-chars (cl-loop for c below fc
                                sum (1+ (office-reader-grid--px-chars
                                         (gethash c widths office-reader-grid--default-col-px)
                                         zoom))))
         (ncols (office-reader-grid--estimate-cols (max left fc) (max 1 (- width 6 frozen-chars))
                                                   widths zoom))
         quads vis-rows vis-cols filled)
    (while (not filled)
      (let ((col-ranges (office-reader-grid--ranges left fc ncols office-reader-grid-max-cols)))
        (setq quads (office-reader-grid--fetch doc sheet row-ranges col-ranges)
              vis-rows (office-reader-grid--visible quads row-ranges 'row)
              vis-cols (office-reader-grid--visible quads col-ranges 'col))
        (dolist (c vis-cols) (puthash (car c) (cdr c) widths))
        (let ((chars (+ 6 (apply #'+ (mapcar (lambda (c) (1+ (office-reader-grid--px-chars (cdr c) zoom)))
                                             vis-cols))))
              (last (car (last col-ranges))))
          (if (or (>= chars width)
                  (>= (+ (car last) (cdr last)) office-reader-grid-max-cols)
                  (> ncols 512))
              (setq filled t)
            (setq ncols (* 2 ncols))))))
    (let* ((vp0 (nth 4 (car quads)))
           (new-frozen (aref vp0 9))
           (gridlines (aref vp0 12))
           (rows (vconcat (mapcar #'car (seq-take vis-rows lines))))
           (outline (office-reader-grid--outline doc sheet))
           (gutter (office-reader-grid--gutter-width outline))
           (pw (+ gutter (office-reader-grid--prefix-width rows)))
           (col-x (make-hash-table))
           (col-w (make-hash-table))
           (col-px (make-hash-table))
           (row-px (make-hash-table))
           (cols-list nil)
           (x pw))
      (dolist (c vis-cols)
        (when (< x width)
          (let ((w (office-reader-grid--px-chars (cdr c) zoom)))
            (puthash (car c) x col-x)
            (puthash (car c) w col-w)
            (puthash (car c) (cdr c) col-px)
            (push (car c) cols-list)
            (setq x (+ x w 1)))))
      (dolist (r vis-rows) (puthash (car r) (cdr r) row-px))
      (let* ((cols (vconcat (nreverse cols-list)))
             (layout (office-reader-grid--make-layout
                      :rows rows :cols cols :prefix pw
                      :row-line (make-hash-table) :cell-pos (make-hash-table)
                      :col-x col-x :col-w col-w :col-px col-px :row-px row-px
                      :frozen new-frozen :gridlines gridlines :gutter gutter)))
        (let ((office-reader-grid--outline-rows (plist-get outline :rows))
              (office-reader-grid--sparklines (office-reader-grid--sparkline-table doc sheet)))
          (office-reader-grid--insert layout quads))
        (cons layout quads)))))

(defun office-reader-grid--merge-map (layout quads)
  "Hash of cell key to merge vector for the drawn cells of merged ranges."
  (let ((map (make-hash-table))
        (row-set (office-reader-grid-layout-row-px layout))
        (cols (office-reader-grid-layout-cols layout))
        (rows (office-reader-grid-layout-rows layout)))
    (dolist (q quads)
      (dolist (m (aref (nth 4 q) 6))
        (seq-doseq (r rows)
          (when (and (<= (aref m 0) r (aref m 2)) (gethash r row-set))
            (seq-doseq (c cols)
              (when (<= (aref m 1) c (aref m 3))
                (puthash (office-reader-grid--key r c) m map)))))))
    map))

(defun office-reader-grid--entry (quads row col)
  "(CELL . STYLES) of ROW, COL from QUADS; CELL is nil for an empty cell."
  (when-let* ((q (office-reader-grid--quad quads row col)))
    (let ((vp (nth 4 q)))
      (cons (aref (aref (aref vp 4) (- row (nth 0 q))) (- col (nth 2 q)))
            (aref vp 5)))))

(defun office-reader-grid--face-cache (cache styles idx)
  "Face of style IDX in STYLES, memoised per STYLES vector in CACHE."
  (if (or (null idx) (zerop idx))
      nil
    (let* ((faces (or (gethash styles cache)
                      (puthash styles (make-vector (length styles) 'unset) cache)))
           (face (aref faces idx)))
      (if (eq face 'unset)
          (aset faces idx (office-reader-grid--style-face (aref styles idx)))
        face))))

(defun office-reader-grid--merge-span-end (cols i last-col)
  "Last index from I of COLS whose column is at most LAST-COL."
  (while (and (< (1+ i) (length cols)) (<= (aref cols (1+ i)) last-col))
    (setq i (1+ i)))
  i)

(defun office-reader-grid--overflow-end (cols i row text quads merges col-w fc)
  "Last index of COLS that TEXT of cell ROW, (aref COLS I) overflows into.
Text runs on into empty, unmerged neighbours on the same side of the
frozen column divider FC."
  (let ((need (string-width text))
        (have (gethash (aref cols i) col-w))
        (frozen-side (< (aref cols i) fc)))
    (while (and (> need have) (< (1+ i) (length cols))
                (let ((next (aref cols (1+ i))))
                  (and (eq frozen-side (< next fc))
                       (null (car (office-reader-grid--entry quads row next)))
                       (null (gethash (office-reader-grid--key row next) merges)))))
      (setq i (1+ i)
            have (+ have 1 (gethash (aref cols i) col-w))))
    i))

(defun office-reader-grid--span-width (cols from to col-w)
  "Characters of COLS FROM..TO, with the gridlines between them."
  (let ((w -1))
    (cl-loop for k from from to to
             do (setq w (+ w 1 (gethash (aref cols k) col-w))))
    w))

(defun office-reader-grid--decorate (str flags width)
  "STR of WIDTH columns with the filter button and comment mark of FLAGS.
A cell that has both shows both when it is at least three columns wide."
  (cond
   ((< width 2) str)
   ((and (/= 0 (logand flags 4)) (/= 0 (logand flags 1)) (>= width 3))
    (concat (truncate-string-to-width str (- width 2) nil ?\s)
            (propertize "◥" 'face 'office-reader-grid-comment
                        'office-reader-grid-comment t)
            (propertize "▾" 'face 'office-reader-grid-filter-button
                        'office-reader-grid-filter t)))
   ((/= 0 (logand flags 4))
    (concat (truncate-string-to-width str (1- width) nil ?\s)
            (propertize "▾" 'face 'office-reader-grid-filter-button
                        'office-reader-grid-filter t)))
   ((/= 0 (logand flags 1))
    (concat (truncate-string-to-width str (1- width) nil ?\s)
            (propertize "◥" 'face 'office-reader-grid-comment
                        'office-reader-grid-comment t)))
   (t str)))

;;;; Data bars, icon sets and sparklines

(defconst office-reader-grid--icon-glyphs
  '(("Arrows" "▼" "▶" "▲")
    ("Flags" "⚑" "⚑" "⚑")
    ("TrafficLights" "●" "●" "●")
    ("Signs" "◆" "▲" "●")
    ("Symbols" "✖" "!" "✔")
    ("Stars" "☆" "★" "★")
    ("Triangles" "▼" "▬" "▲")
    ("Quarters" "○" "◔" "◑" "◕" "●")
    ("Rating" "▁" "▃" "▅" "▇" "█")
    ("Boxes" "□" "▫" "◪" "▣" "■")
    ("Ratings" "▁" "▃" "▅" "▇" "█"))
  "Glyphs for the icons of each icon-set family, lowest first.
A family lists three glyphs for a three-icon set; sets of four and five
icons spread the same glyphs, or use their own list when it has that many.")

(defconst office-reader-grid--icon-colors
  '("#d9534f" "#f0ad4e" "#5cb85c")
  "Low, middle and high icon colours; larger sets interpolate by position.")

(defun office-reader-grid--icon-family (set)
  "The family name of icon SET: \"3Arrows\" and \"4ArrowsGray\" are \"Arrows\"."
  (let ((name (replace-regexp-in-string "\\`[0-9]+\\|Gray\\([0-9]*\\)\\'" "" set)))
    (replace-regexp-in-string "[0-9]+\\'" "" name)))

(defun office-reader-grid--icon (set index)
  "Glyph of icon INDEX (0 lowest) of icon SET, coloured by its position."
  (let* ((count (string-to-number (substring set 0 1)))
         (count (if (<= 3 count 5) count 3))
         (family (office-reader-grid--icon-family set))
         (glyphs (or (cdr (assoc family office-reader-grid--icon-glyphs))
                     (cdr (assoc "Arrows" office-reader-grid--icon-glyphs))))
         (n (length glyphs))
         (glyph (if (= n count)
                    (nth index glyphs)
                  (nth (round (* (/ (float index) (1- count)) (1- n))) glyphs)))
         (colors office-reader-grid--icon-colors)
         (color (if (string-search "Gray" set)
                    "#808080"
                  (nth (round (* (/ (float index) (1- count)) (1- (length colors)))) colors))))
    (propertize glyph 'face (list :foreground color)
                'office-reader-grid-icon (cons set index))))

(defun office-reader-grid--mix (color other fraction)
  "COLOR (#RRGGBB) mixed with OTHER (#RRGGBB) by FRACTION of OTHER."
  (apply #'format "#%02x%02x%02x"
         (cl-mapcar (lambda (a b) (round (+ (* (- 1 fraction) a) (* fraction b))))
                    (mapcar (lambda (v) (/ v 257)) (color-values color))
                    (mapcar (lambda (v) (/ v 257)) (color-values other)))))

(defun office-reader-grid--apply-bar (str bar)
  "STR with the data BAR (FRACTION COLOR GRADIENT) painted as a background."
  (let* ((fraction (nth 0 bar))
         (len (length str))
         (n (min len (max (if (> fraction 0) 1 0) (round (* fraction len)))))
         (background (let ((bg (face-background 'default nil t)))
                       (if (and (stringp bg) (color-defined-p bg)) bg "#ffffff")))
         (fill (office-reader-grid--mix (nth 1 bar) background 0.45))
         (str (copy-sequence str)))
    (when (> n 0)
      (add-face-text-property 0 n (list :background fill) nil str)
      (put-text-property 0 len 'office-reader-grid-data-bar fraction str))
    str))

(defconst office-reader-grid--spark-blocks "▁▂▃▄▅▆▇█"
  "Eight bar heights for line and column sparklines.")

(defun office-reader-grid--spark-sample (values width)
  "VALUES resampled to at most WIDTH entries, keeping the first and the last."
  (let ((n (length values)))
    (if (<= n width)
        values
      (cl-loop for i below width
               collect (nth (round (* i (/ (float (1- n)) (max 1 (1- width))))) values)))))

(defun office-reader-grid--sparkline-string (spark width)
  "SPARK, a plist from `office-reader-grid-dyn-sparklines', drawn in WIDTH columns."
  (let* ((raw (office-reader-grid--spark-sample (plist-get spark :values) width))
         (nums (delq nil (mapcar (lambda (v) (and (numberp v) v)) raw)))
         (lo (if nums (apply #'min nums) 0))
         (hi (if nums (apply #'max nums) 0))
         (kind (plist-get spark :kind))
         (body
          (mapconcat
           (lambda (v)
             (cond
              ((not (numberp v)) " ")
              ((equal kind "winLoss") (cond ((> v 0) "▀") ((< v 0) "▄") (t "─")))
              ((= hi lo) (string (aref office-reader-grid--spark-blocks 3)))
              (t (string (aref office-reader-grid--spark-blocks
                               (round (* 7 (/ (- v lo) (- hi lo)))))))))
           raw "")))
    (propertize (office-reader-grid--fit body width 'left nil)
                'face (list :foreground (plist-get spark :color))
                'office-reader-grid-sparkline kind)))

(defun office-reader-grid--sparkline-table (doc sheet)
  "Hash of cell key to sparkline plist for SHEET of DOC, or nil without any."
  (when-let* ((sparks (office-reader--parse-json (office-reader-grid-dyn-sparklines doc sheet))))
    (let ((table (make-hash-table)))
      (dolist (spark sparks table)
        (puthash (office-reader-grid--key (plist-get spark :row) (plist-get spark :col))
                 spark table)))))

(defvar office-reader-grid--sparklines nil
  "Sparklines of the sheet being drawn: a hash of cell key to plist, or nil.")

(defun office-reader-grid--insert (layout quads)
  "Insert the text of LAYOUT, filled from QUADS, into the empty buffer."
  (let* ((rows (office-reader-grid-layout-rows layout))
         (cols (office-reader-grid-layout-cols layout))
         (ncols (length cols))
         (pw (office-reader-grid-layout-prefix layout))
         (gutter (office-reader-grid-layout-gutter layout))
         (col-w (office-reader-grid-layout-col-w layout))
         (cell-pos (office-reader-grid-layout-cell-pos layout))
         (row-line (office-reader-grid-layout-row-line layout))
         (fr (or (car (office-reader-grid-layout-frozen layout)) 0))
         (fc (or (cdr (office-reader-grid-layout-frozen layout)) 0))
         (sep-char (if (office-reader-grid-layout-gridlines layout) "│" " "))
         (merges (office-reader-grid--merge-map layout quads))
         (faces (make-hash-table :test #'eq))
         (pos (point-min))
         (lines nil))
    (seq-doseq (r rows)
      (let ((parts nil)
            (bol pos))
        (cl-flet ((emit (s) (push s parts) (setq pos (+ pos (length s)))))
          (when (> gutter 0)
            (emit (office-reader-grid--gutter-string r gutter)))
          (emit (propertize (string-pad (number-to-string (1+ r)) (- pw gutter 1) nil t)
                            'face 'office-reader-grid-header
                            'office-reader-grid-row-header r
                            'mouse-face 'highlight))
          (emit (propertize " "
                            'face 'office-reader-grid-header
                            'office-reader-grid-row-border r
                            'pointer 'vdrag
                            'help-echo "Drag to resize the row"))
          (puthash r (cons bol pos) row-line)
          (let ((i 0))
            (while (< i ncols)
              (let* ((c (aref cols i))
                     (merge (gethash (office-reader-grid--key r c) merges))
                     (entry (if merge
                                (office-reader-grid--entry quads (aref merge 0) (aref merge 1))
                              (office-reader-grid--entry quads r c)))
                     (cell (car entry))
                     (styles (cdr entry))
                     (style (and cell (aref styles (aref cell 2))))
                     (face (and cell (office-reader-grid--face-cache faces styles (aref cell 2))))
                     (flags (if cell (aref cell 3) 0))
                     (shown (and cell (or (null merge) (= r (aref merge 0)))))
                     (text (if shown (string-replace "\n" " " (aref cell 0)) ""))
                     (halign (if style (aref style 6) 'left))
                     (number-p (/= 0 (logand flags 16)))
                     (link (and shown (/= 0 (logand flags 2))))
                     (span-end
                      (cond (merge (office-reader-grid--merge-span-end cols i (aref merge 3)))
                            ((and shown (eq halign 'left) (not number-p) (not (aref style 8)))
                             (office-reader-grid--overflow-end cols i r text quads merges col-w fc))
                            (t i)))
                     (total (office-reader-grid--span-width cols i span-end col-w))
                     (bar (and shown (> (length cell) 4) (aref cell 4)))
                     (icon (and shown (> (length cell) 5) (aref cell 5)))
                     (spark (and (not merge) office-reader-grid--sparklines
                                 (gethash (office-reader-grid--key r c)
                                          office-reader-grid--sparklines)))
                     (body (cond
                            (spark (office-reader-grid--sparkline-string spark total))
                            ((and icon (>= total 4))
                             (concat (office-reader-grid--icon (car icon) (cdr icon)) " "
                                     (office-reader-grid--fit text (- total 2) halign
                                                              number-p)))
                            (t (office-reader-grid--fit text total halign number-p))))
                     (str (office-reader-grid--decorate
                           (if bar (office-reader-grid--apply-bar body bar) body)
                           (if shown flags 0) total))
                     (decorated (or bar icon spark))
                     (cell-face (if link (list 'office-reader-grid-hyperlink face) face))
                     (anchor-key (and merge (office-reader-grid--key (aref merge 0) (aref merge 1))))
                     (span-beg pos)
                     (offset 0))
                (cl-loop
                 for k from i to span-end
                 for ck = (aref cols k)
                 for w = (gethash ck col-w)
                 for piece = (if (= i span-end)
                                 str
                               (office-reader-grid--slice str offset
                                                          (+ offset w (if (= k span-end) 0 1))))
                 do (let ((beg pos))
                      (emit (if decorated
                                ;; Bar, icon and sparkline faces stay on top of the cell's.
                                (let ((out (propertize (copy-sequence piece)
                                                       'office-reader-grid-cell
                                                       (or anchor-key (office-reader-grid--key r ck))
                                                       'office-reader-grid-hyperlink link)))
                                  (when cell-face
                                    (add-face-text-property 0 (length out) cell-face t out))
                                  out)
                              (propertize (copy-sequence piece)
                                          'face cell-face
                                          'office-reader-grid-cell
                                          (or anchor-key (office-reader-grid--key r ck))
                                          'office-reader-grid-hyperlink link)))
                      (unless merge
                        (puthash (office-reader-grid--key r ck) (cons beg pos) cell-pos))
                      (setq offset (+ offset w 1))))
                (when merge
                  (cl-loop for k from i to span-end
                           do (puthash (office-reader-grid--key r (aref cols k))
                                       (cons span-beg pos) cell-pos)))
                (let* ((last-col (aref cols span-end))
                       (next (and (< (1+ span-end) ncols)
                                  (office-reader-grid--entry quads r (aref cols (1+ span-end)))))
                       (next-style (and (car next) (aref (cdr next) (aref (car next) 2)))))
                  (emit (propertize (if (and (> fc 0) (= last-col (1- fc))) "┃" sep-char)
                                    'face (cond ((and (> fc 0) (= last-col (1- fc)))
                                                 'office-reader-grid-frozen)
                                                ((office-reader-grid--border-face style 1))
                                                ((office-reader-grid--border-face next-style 0))
                                                (t 'office-reader-grid-gridline))
                                    'office-reader-grid-cell (office-reader-grid--key r last-col))))
                (setq i (1+ span-end)))))
          (emit "\n"))
        (let ((line (apply #'concat (nreverse parts))))
          (when (and (> fr 0) (= r (1- fr)))
            (add-face-text-property 0 (1- (length line)) '(:underline (:color "#8a8a8a")) t line))
          (push line lines))))
    (insert (apply #'concat (nreverse lines)))))

;;;; Column header

(defun office-reader-grid--level-buttons (gutter)
  "The outline level buttons 1..GUTTER+1 shown above the gutter, none without one."
  (apply #'concat
         (cl-loop for level from 1 to (if (> gutter 0) (1+ gutter) 0)
                  collect (propertize (number-to-string level)
                                      'face 'office-reader-grid-header-active
                                      'office-reader-grid-outline-level level
                                      'mouse-face 'highlight
                                      'help-echo (format "Show outline level %d" level)))))

(defun office-reader-grid-header-string (layout sel-c0 sel-c1)
  "Header-line string of LAYOUT's column letters; SEL-C0..SEL-C1 are selected."
  (let* ((pw (office-reader-grid-layout-prefix layout))
         (fc (or (cdr (office-reader-grid-layout-frozen layout)) 0))
         (col-w (office-reader-grid-layout-col-w layout))
         (gutter (office-reader-grid-layout-gutter layout))
         (parts (list (propertize (make-string (- pw (if (> gutter 0) (1+ gutter) 0)) ?\s)
                                  'face 'office-reader-grid-header
                                  'office-reader-grid-corner t
                                  'mouse-face 'highlight
                                  'help-echo "Select all")
                      (office-reader-grid--level-buttons gutter)
                      (propertize " " 'display '(space :align-to 0)))))
    (seq-doseq (c (office-reader-grid-layout-cols layout))
      (let ((w (gethash c col-w))
            (active (and sel-c0 (<= sel-c0 c sel-c1))))
        (push (propertize (office-reader-grid--fit (office-reader-grid-column-name c) w 'center nil)
                          'face (if active 'office-reader-grid-header-active 'office-reader-grid-header)
                          'office-reader-grid-col c
                          'mouse-face 'highlight
                          'help-echo "mouse-1: select column, mouse-3: menu")
              parts)
        (push (propertize (if (and (> fc 0) (= c (1- fc))) "┃" "│")
                          'face 'office-reader-grid-header
                          'office-reader-grid-col-border c
                          'pointer 'hdrag
                          'help-echo "Drag to resize the column")
              parts)))
    (apply #'concat (nreverse parts))))

;;;; Charts

(defun office-reader-grid--chart-span (sizes start offset extent default)
  "Indices from START covering OFFSET + EXTENT pixels by SIZES (or DEFAULT)."
  (let ((n 0) (px 0))
    (while (< px (+ offset extent))
      (setq px (+ px (or (gethash (+ start n) sizes) default))
            n (1+ n)))
    (max 1 n)))

(defun office-reader-grid-place-charts (layout charts svg-fn graphic widths)
  "Place CHARTS (from `office-reader-grid-dyn-charts') over LAYOUT's text.
SVG-FN returns the SVG text of a chart index.  GRAPHIC non-nil shows SVG
image slices, else a text label on the first drawn line.  WIDTHS is the
column pixel cache.  A chart whose anchor column is scrolled out of view
is not shown."
  (let ((cols (office-reader-grid-layout-cols layout))
        (rows (office-reader-grid-layout-rows layout))
        (col-w (office-reader-grid-layout-col-w layout))
        (index 0))
    (dolist (ch charts)
      (let* ((ar (aref ch 3)) (ac (aref ch 4))
             (nrows (office-reader-grid--chart-span (office-reader-grid-layout-row-px layout)
                                                    ar (aref ch 6) (aref ch 10)
                                                    office-reader-grid-row-pixels))
             (ncols (office-reader-grid--chart-span widths ac (aref ch 5) (aref ch 9)
                                                    office-reader-grid--default-col-px))
             (vcols (seq-filter (lambda (c) (and (<= ac c) (< c (+ ac ncols)))) cols))
             (chars (apply #'+ (mapcar (lambda (c) (1+ (gethash c col-w))) vcols)))
             (vrows (seq-filter (lambda (r) (and (<= ar r) (< r (+ ar nrows)))) rows))
             (title (or (aref ch 2) (aref ch 1)))
             (image (and graphic vcols vrows (= (car vcols) ac)
                         (let ((lh (default-line-height))
                               (cw (frame-char-width)))
                           (list (create-image (funcall svg-fn index) 'svg t
                                               :width (* chars cw) :height (* nrows lh))
                                 (* chars cw) lh)))))
        (when (and vcols vrows (= (car vcols) ac))
          (dolist (r vrows)
            (let* ((beg (car (office-reader-grid-layout-cell-bounds layout r (car vcols))))
                   (end (min (1+ (cdr (office-reader-grid-layout-cell-bounds
                                       layout r (car (last vcols)))))
                             (save-excursion (goto-char beg) (line-end-position)))))
              (put-text-property beg end 'office-reader-grid-chart index)
              (put-text-property beg end 'help-echo title)
              (cond
               (image
                (pcase-let ((`(,img ,w ,lh) image))
                  (put-text-property beg end 'display
                                     (list (list 'slice 0 (* lh (- r ar)) w lh) img))))
               ((= r (car vrows))
                (put-text-property beg end 'display
                                   (propertize (office-reader-grid--fit
                                                (format "[Chart: %s]" title)
                                                chars 'left nil)
                                               'face 'office-reader-grid-chart)))))))
        (setq index (1+ index))))))

(provide 'office-reader-grid-render)
;;; office-reader-grid-render.el ends here
