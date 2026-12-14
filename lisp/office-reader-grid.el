;;; office-reader-grid.el --- Spreadsheet (XLSX/CSV) view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-grid-mode' shows workbooks that gridcraft reads (XLSX,
;; XLSM, CSV, TSV; XLS, XLSB and ODS read-only) as a spreadsheet: column
;; letters in the header line, row numbers at the left, sheet tabs in the
;; tab line, a formula bar window above the grid and Sum/Average/Count of
;; the selection in the mode line.  The grid is redrawn from the engine's
;; viewport for the rows and columns that fit (see office-reader-grid-render).
;;
;; Excel flows: typing replaces the active cell, F2 (or RET, see
;; `office-reader-grid-return-edits') edits it in the formula bar, RET/TAB
;; commit and move, ESC cancels, M-RET breaks the line.  While a cell is
;; edited, undo is the formula bar's text undo; committed edits undo in the
;; engine.  The mouse selects cells, ranges, rows and columns, resizes
;; columns by their header border, drags the fill handle and opens context
;; menus built from command-map/grid.eld.
;;
;; The UX takes cues from exc.el (https://github.com/yibie/exc.el); no code
;; is shared with it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)
(require 'office-reader-grid-render)
(require 'office-reader-grid-dialogs)
(require 'office-reader-grid-formula)
(require 'office-reader-grid-panes)
(require 'office-reader-grid-props)
(require 'tab-line)

(declare-function office-reader-grid-dyn-open "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-new "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-sheets "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-dims "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-viewport "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-chart-svg "office-reader-grid-dyn")
(declare-function office-reader-grid/edit.paste "office-reader-grid")
(declare-function office-reader-grid/edit.copy "office-reader-grid")
(declare-function office-reader-grid/edit.clearContents "office-reader-grid")
(declare-function office-reader-grid-dyn-cell-get "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-execute "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-undo "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-redo "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-undo-history "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-selection "office-reader-grid-dyn")
(declare-function office-reader-run-command "office-reader-commands")
(declare-function office-reader-grid-dyn-charts "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-save "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-save-copy-async "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-save-async "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-save-commit "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-modified-p "office-reader-grid-dyn")

(defcustom office-reader-grid-formula-bar t
  "Show the formula bar window above the grid."
  :type 'boolean :group 'office-reader-grid)

(defcustom office-reader-grid-return-edits t
  "Non-nil: RET on a cell that is not being edited starts editing it.
nil follows Excel, where Enter moves to the next cell."
  :type 'boolean :group 'office-reader-grid)

(defcustom office-reader-grid-show-stats t
  "Show Average, Count and Sum of a multi-cell selection in the mode line."
  :type 'boolean :group 'office-reader-grid)

(defcustom office-reader-grid-wheel-rows 3
  "Rows scrolled per mouse wheel step."
  :type 'natnum :group 'office-reader-grid)

(defconst office-reader-grid--read-only-extensions '("xls" "xlsb" "ods")
  "Extensions gridcraft only imports; such workbooks open read-only.")

;;;; State

(defvar-local office-reader-grid--sheet 0 "Active sheet index.")
(defvar-local office-reader-grid--scroll nil "Alist of sheet to (TOP . LEFT).")
(defvar-local office-reader-grid--frozen nil "Alist of sheet to frozen (ROWS . COLS).")
(defvar-local office-reader-grid--widths nil "Hash of column to pixel width, active sheet.")
(defvar-local office-reader-grid--zoom 1.0 "Column width scale.")
(defvar-local office-reader-grid--layout nil "Layout of the last draw.")
(defvar-local office-reader-grid--size nil "(LINES . WIDTH) of the last draw.")
(defvar-local office-reader-grid--selection nil "[SHEET ACTIVE RANGES] from the engine.")
(defvar-local office-reader-grid--overlays nil "Selection overlays.")
(defvar-local office-reader-grid--header "" "Header-line string.")
(defvar-local office-reader-grid--stats nil "Mode-line statistics string or nil.")
(defvar-local office-reader-grid--mark-active nil "Non-nil while moves extend the selection.")
(defvar-local office-reader-grid--edit nil
  "Plist of the cell being edited: :ref :row :col :sheet :mode :original.")
(defvar-local office-reader-grid--formula-buffer nil "This grid's formula bar buffer.")
(defvar-local office-reader-grid--temp-window nil "Window shown only for one edit.")
(defvar-local office-reader-grid--mirror nil "Overlay showing the edited text in its cell.")
(defvar-local office-reader-grid--charts nil "Cache: alist of (SHEET . INDEX) to SVG text.")
(defvar-local office-reader-grid--last-find nil "Last searched text.")
(defvar-local office-reader-grid--last-command nil "Last repeatable command.")
(defvar-local office-reader-grid--source nil "Grid buffer of a formula bar buffer.")

;;;; Backend

(defun office-reader-grid--json (json)
  "Parse module JSON into a plist (nil for JSON null)."
  (office-reader--parse-json json))

(cl-defmethod office-reader-backend-open ((_ (eql grid)) file _password)
  (office-reader-grid-dyn-open (expand-file-name file)))
(cl-defmethod office-reader-backend-execute ((_ (eql grid)) doc id params)
  (office-reader-grid--json
   (office-reader-grid-dyn-execute doc id (and params (json-serialize params)))))
(cl-defmethod office-reader-backend-ui-requests ((_ (eql grid)) doc)
  (office-reader-grid--json (office-reader-grid-dyn-take-ui-requests doc)))
(cl-defmethod office-reader-backend-command-enabled ((_ (eql grid)) doc)
  (office-reader-enabled-table (office-reader-grid--json (office-reader-grid-dyn-commands doc))))
(cl-defmethod office-reader-backend-toggle-source ((_ (eql grid)) doc)
  (plist-get (office-reader-grid--json
              (office-reader-grid-dyn-execute
               doc "cell.get" (json-serialize (list :cell (office-reader-grid-active-ref)))))
             :style))
(cl-defmethod office-reader-backend-undo ((_ (eql grid)) doc)
  (office-reader-grid--json (office-reader-grid-dyn-undo doc nil)))
(cl-defmethod office-reader-backend-redo ((_ (eql grid)) doc)
  (office-reader-grid--json (office-reader-grid-dyn-redo doc nil)))
(cl-defmethod office-reader-backend-undo-history ((_ (eql grid)) doc)
  (car (office-reader-grid-dyn-undo-history doc)))
(cl-defmethod office-reader-backend-modified-p ((_ (eql grid)) doc)
  (office-reader-grid-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql grid)) doc file save-format)
  (office-reader-grid-dyn-save doc (expand-file-name file) save-format))
(cl-defmethod office-reader-backend-async-save-p ((_ (eql grid)) file)
  (member (downcase (or (file-name-extension file) "")) '("xlsx" "csv")))
(cl-defmethod office-reader-backend-snapshot-async ((_ (eql grid)) doc file)
  (let ((copy (concat (file-name-sans-extension file) ".xlsx")))
    (cons (office-reader-grid-dyn-save-copy-async doc copy) copy)))
(cl-defmethod office-reader-backend-save-async ((_ (eql grid)) doc file save-format)
  (when-let* ((id (office-reader-grid-dyn-save-async doc (expand-file-name file) save-format)))
    (cons id (lambda () (office-reader-grid-dyn-save-commit doc id)))))
(cl-defmethod office-reader-backend-editable-p ((_ (eql grid)) _doc)
  (not (and buffer-file-name
            (member (downcase (or (file-name-extension buffer-file-name) ""))
                    office-reader-grid--read-only-extensions))))
(cl-defmethod office-reader-backend-save-format ((_ (eql grid)) file)
  (pcase (downcase (or (file-name-extension file) ""))
    ("csv" "csv")
    ("xlsx" "xlsx")))
(defun office-reader-grid--sheet-text (doc idx)
  "Plain text of sheet IDX of DOC across its full used range, chunked below the viewport cap."
  (let* ((sheets (vconcat (office-reader-grid-dyn-sheets doc)))
         (name (aref (aref sheets idx) 0))
         (used (office-reader-grid-dyn-dims doc idx)))
    (if (not used)
        name
      (let* ((r0 (aref used 0))
             (c0 (aref used 1))
             (r1 (aref used 2))
             (ncols (1+ (- (aref used 3) c0)))
             (step (max 1 (floor 50000 (max 1 ncols))))
             (chunks nil))
        (cl-loop for r from r0 to r1 by step
                 for nrows = (min step (1+ (- r1 r)))
                 for vp = (office-reader-grid-dyn-viewport doc idx r c0 nrows ncols)
                 for rows = (aref vp 4)
                 do (push (mapconcat
                           (lambda (row)
                             (mapconcat (lambda (cell)
                                          (format "%s" (or (and (arrayp cell) (aref cell 0)) "")))
                                        row "\t"))
                           rows "\n")
                          chunks))
        (concat name "\n" (mapconcat #'identity (nreverse chunks) "\n"))))))

(cl-defmethod office-reader-backend-text ((_ (eql grid)) doc)
  "Plain text of every sheet of DOC across its full used range."
  (let ((sheets (vconcat (office-reader-grid-dyn-sheets doc))))
    (mapconcat (lambda (idx) (office-reader-grid--sheet-text doc idx))
               (number-sequence 0 (1- (length sheets)))
               "\n\n")))

(cl-defmethod office-reader-backend-info ((_ (eql grid)) doc)
  (mapconcat (lambda (s) (format "%s (%s)" (aref s 0) (aref s 1)))
             (office-reader-grid-dyn-sheets doc) "\n"))

;;;; Engine calls

(defun office-reader-grid--doc ()
  "The document of the grid buffer."
  (or office-reader--doc (user-error "No workbook in this buffer")))

(defun office-reader-grid--call (id &optional params)
  "Run engine command ID with PARAMS (plist); return the result plist."
  (condition-case err
      (office-reader-backend-execute 'grid (office-reader-grid--doc) id params)
    (rust-error (user-error "office-reader: grid command %s failed: %s" id (cadr err)))))

(defun office-reader-grid--mutate (id &optional params)
  "Run engine command ID with PARAMS, then redraw everything."
  (prog1 (office-reader-grid--call id params)
    (office-reader-grid--changed)))

(defun office-reader-grid--changed ()
  "Redraw after the workbook may have changed."
  (setq office-reader-grid--charts nil)
  (when office-reader--doc
    (set-buffer-modified-p (office-reader-grid-dyn-modified-p office-reader--doc))
    (office-reader-grid--fetch-selection)
    (when (and office-reader-grid--layout
               (eql (aref office-reader-grid--selection 0) office-reader-grid--sheet))
      (office-reader-grid--scroll-to-active)))
  (office-reader-grid-redraw))

(defun office-reader-grid--apply-result (result)
  "Apply RESULT of an engine command run from the command map."
  (when-let* ((text (plist-get result :text)))
    (kill-new text))
  (when (and (symbolp this-command)
             (string-prefix-p "office-reader-grid/" (symbol-name this-command))
             (not (member (symbol-name this-command)
                          '("office-reader-grid/edit.copy" "office-reader-grid/edit.find"))))
    (setq office-reader-grid--last-command this-command))
  (office-reader-grid--changed)
  result)

;;;; Selection

(defun office-reader-grid--fetch-selection ()
  "Read the selection from the engine."
  (setq office-reader-grid--selection
        (office-reader-grid-dyn-selection (office-reader-grid--doc))))

(defun office-reader-grid-active ()
  "(ROW . COL) of the active cell."
  (office-reader-grid-parse-a1 (aref office-reader-grid--selection 1)))

(defun office-reader-grid-active-ref ()
  "A1 reference of the active cell."
  (aref office-reader-grid--selection 1))

(defun office-reader-grid--position ()
  "Sheet and active cell, for bookmarks and remembered places."
  (list :sheet office-reader-grid--sheet :cell (office-reader-grid-active-ref)))

(defun office-reader-grid--restore-position (position)
  "Show the sheet and cell of POSITION (from `office-reader-grid--position')."
  (let ((sheet (plist-get position :sheet))
        (cell (plist-get position :cell)))
    (when (and (integerp sheet) (/= sheet office-reader-grid--sheet))
      (office-reader-grid-activate-sheet sheet))
    (when (stringp cell)
      (let ((rc (office-reader-grid-parse-a1 cell)))
        (office-reader-grid--select-cell (car rc) (cdr rc))))))

(defun office-reader-grid--selected-ranges ()
  "Selected ranges as (ROW0 COL0 ROW1 COL1) lists."
  (mapcar #'office-reader-grid-parse-range (aref office-reader-grid--selection 2)))

(defun office-reader-grid--selection-p ()
  "Non-nil when more than the active cell is selected or the mark is active.
Office cut/copy under CUA (C-x, C-c) act only then; see
`office-reader-selection-function'."
  (or office-reader-grid--mark-active
      (and office-reader-grid--selection
           (let ((ranges (office-reader-grid--selected-ranges)))
             (or (cdr ranges)
                 (pcase (car ranges)
                   (`(,r0 ,c0 ,r1 ,c1) (or (/= r0 r1) (/= c0 c1)))))))))

(defun office-reader-grid--last-range ()
  "The selected range holding the active cell, as (ROW0 COL0 ROW1 COL1)."
  (car (last (office-reader-grid--selected-ranges))))

(defun office-reader-grid--multi-p ()
  "Non-nil when more than one cell is selected."
  (let ((ranges (office-reader-grid--selected-ranges)))
    (or (cdr ranges)
        (pcase-let ((`(,r0 ,c0 ,r1 ,c1) (car ranges)))
          (or (/= r0 r1) (/= c0 c1))))))

(defun office-reader-grid--select (range &optional active)
  "Select RANGE (A1 text) with ACTIVE as the active cell, then update."
  (office-reader-grid--call "selection.set"
                            (if active (list :range range :active active) (list :range range)))
  (office-reader-grid--selection-changed))

(defun office-reader-grid--select-cell (row col &optional extend)
  "Make ROW, COL active; with EXTEND, select from the active cell to it."
  (let ((row (max 0 (min row (1- office-reader-grid-max-rows))))
        (col (max 0 (min col (1- office-reader-grid-max-cols)))))
    (if extend
        (pcase-let ((`(,ar . ,ac) (office-reader-grid-active)))
          (office-reader-grid--select
           (office-reader-grid-range-string (min ar row) (min ac col) (max ar row) (max ac col))
           (office-reader-grid-a1 ar ac)))
      (office-reader-grid--select (office-reader-grid-a1 row col)))))

(defun office-reader-grid--far-corner ()
  "(ROW . COL) of the selection corner opposite the active cell."
  (pcase-let ((`(,r0 ,c0 ,r1 ,c1) (office-reader-grid--last-range))
              (`(,ar . ,ac) (office-reader-grid-active)))
    (cons (if (= ar r0) r1 r0) (if (= ac c0) c1 c0))))

(defun office-reader-grid--extend-to (row col)
  "Extend the selection from the active cell to ROW, COL."
  (office-reader-grid--select-cell row col t))

;;;; Scrolling

(defun office-reader-grid--top ()
  "First scrolled row of the active sheet."
  (or (car (alist-get office-reader-grid--sheet office-reader-grid--scroll)) 0))

(defun office-reader-grid--left ()
  "First scrolled column of the active sheet."
  (or (cdr (alist-get office-reader-grid--sheet office-reader-grid--scroll)) 0))

(defun office-reader-grid--set-scroll (top left)
  "Scroll the active sheet to TOP, LEFT; return non-nil when it changed."
  (let* ((fz (alist-get office-reader-grid--sheet office-reader-grid--frozen))
         (top (max (or (car fz) 0) (min top (1- office-reader-grid-max-rows))))
         (left (max (or (cdr fz) 0) (min left (1- office-reader-grid-max-cols))))
         (old (alist-get office-reader-grid--sheet office-reader-grid--scroll)))
    (unless (equal old (cons top left))
      (setf (alist-get office-reader-grid--sheet office-reader-grid--scroll) (cons top left))
      t)))

(defun office-reader-grid--window ()
  "A window showing the grid buffer, or nil."
  (get-buffer-window (current-buffer) t))

(defun office-reader-grid--window-size ()
  "(LINES . WIDTH) available for the grid."
  (let ((win (or (office-reader-grid--window)
                 (and (not (window-minibuffer-p)) (selected-window)))))
    (if win
        (cons (window-body-height win) (window-max-chars-per-line win))
      (or office-reader-grid--size (cons 40 120)))))

(defun office-reader-grid--scroll-to-active ()
  "Scroll so the active cell is drawn; return non-nil when scrolled."
  (let* ((layout office-reader-grid--layout)
         (active (office-reader-grid-active))
         (fz (alist-get office-reader-grid--sheet office-reader-grid--frozen))
         (fr (or (car fz) 0)) (fc (or (cdr fz) 0))
         (top (office-reader-grid--top)) (left (office-reader-grid--left))
         (size (office-reader-grid--window-size))
         (r (car active)) (c (cdr active)))
    (when (>= r fr)
      (let ((rows-shown (max 1 (- (car size) fr))))
        (cond ((< r top) (setq top r))
              ((>= r (+ top rows-shown))
               (setq top (1+ (- r rows-shown)))))))
    (when (>= c fc)
      (cond ((< c left) (setq left c))
            ((not (and layout (office-reader-grid--col-fits-p layout c (cdr size))))
             (let ((avail (- (cdr size) (if layout (office-reader-grid-layout-prefix layout) 6)
                             (cl-loop for k below fc
                                      sum (1+ (office-reader-grid--px-chars
                                               (gethash k office-reader-grid--widths 64)
                                               office-reader-grid--zoom)))))
                   (x 0) (k c))
               (while (and (>= k fc)
                           (<= (setq x (+ x 1 (office-reader-grid--px-chars
                                               (gethash k office-reader-grid--widths 64)
                                               office-reader-grid--zoom)))
                               avail))
                 (setq k (1- k)))
               (setq left (max fc (min c (1+ k))))))))
    (office-reader-grid--set-scroll top left)))

(defun office-reader-grid--col-fits-p (layout col width)
  "Non-nil when COL of LAYOUT is drawn whole within WIDTH characters."
  (let ((x (gethash col (office-reader-grid-layout-col-x layout))))
    (and x (<= (+ x (gethash col (office-reader-grid-layout-col-w layout))) width))))

;;;; Drawing

(defun office-reader-grid-redraw ()
  "Fetch the visible part of the active sheet and draw it."
  (when office-reader--doc
    (office-reader-grid--fetch-selection)
    (let ((sheet (aref office-reader-grid--selection 0)))
      (unless (eql sheet office-reader-grid--sheet)
        (setq office-reader-grid--sheet sheet
              office-reader-grid--widths (make-hash-table))))
    (unless office-reader-grid--widths
      (setq office-reader-grid--widths (make-hash-table)))
    (let ((size (office-reader-grid--window-size)))
      (office-reader-grid--draw (car size) (cdr size)))))

(defun office-reader-grid--draw (lines width)
  "Draw the active sheet in LINES lines of WIDTH characters."
  (let ((frozen (alist-get office-reader-grid--sheet office-reader-grid--frozen))
        (inhibit-read-only t)
        (window-start-pos nil)
        result)
    (with-silent-modifications
      (erase-buffer)
      (setq result (office-reader-grid-render
                    office-reader--doc office-reader-grid--sheet
                    (office-reader-grid--top) (office-reader-grid--left)
                    lines width office-reader-grid--zoom frozen office-reader-grid--widths))
      (let ((new-frozen (office-reader-grid-layout-frozen (car result))))
        (unless (equal new-frozen frozen)
          (setf (alist-get office-reader-grid--sheet office-reader-grid--frozen) new-frozen)
          (when (office-reader-grid--set-scroll (office-reader-grid--top) (office-reader-grid--left))
            (erase-buffer)
            (setq result (office-reader-grid-render
                          office-reader--doc office-reader-grid--sheet
                          (office-reader-grid--top) (office-reader-grid--left)
                          lines width office-reader-grid--zoom new-frozen
                          office-reader-grid--widths)))))
      (setq office-reader-grid--layout (car result)
            office-reader-grid--size (cons lines width))
      (office-reader-grid--place-charts)
      (office-reader-grid-panes-annotate-comments))
    (setq window-start-pos (point-min))
    (dolist (win (get-buffer-window-list (current-buffer) nil t))
      (set-window-start win window-start-pos t)
      (set-window-hscroll win 0))
    (office-reader-grid--draw-selection)))

(defun office-reader-grid--place-charts ()
  "Place the active sheet's charts over the grid text."
  (let* ((doc office-reader--doc)
         (sheet office-reader-grid--sheet)
         (charts (office-reader-grid-dyn-charts doc sheet)))
    (when charts
      (office-reader-grid-place-charts
       office-reader-grid--layout charts
       (lambda (index)
         (let ((key (cons sheet index)))
           (or (alist-get key office-reader-grid--charts nil nil #'equal)
               (setf (alist-get key office-reader-grid--charts nil nil #'equal)
                     (office-reader-grid-dyn-chart-svg doc sheet index)))))
       (and (not noninteractive) (display-images-p) (image-type-available-p 'svg))
       office-reader-grid--widths))))

(defun office-reader-grid--selection-changed ()
  "Update the display after the selection moved."
  (office-reader-grid--fetch-selection)
  (if (or (not (eql (aref office-reader-grid--selection 0) office-reader-grid--sheet))
          (office-reader-grid--scroll-to-active))
      (office-reader-grid-redraw)
    (office-reader-grid--draw-selection)))

(defun office-reader-grid--overlay (beg end face priority &rest props)
  "Overlay BEG..END with FACE at PRIORITY and PROPS."
  (let ((ov (make-overlay beg end nil t nil)))
    (overlay-put ov 'face face)
    (overlay-put ov 'priority priority)
    (while props
      (overlay-put ov (pop props) (pop props)))
    (push ov office-reader-grid--overlays)
    ov))

(defun office-reader-grid--draw-selection ()
  "Draw the selection, header highlight, point, formula bar and mode line."
  (mapc #'delete-overlay office-reader-grid--overlays)
  (setq office-reader-grid--overlays nil)
  (let* ((layout office-reader-grid--layout)
         (ranges (office-reader-grid--selected-ranges))
         (active (office-reader-grid-active))
         (cols (office-reader-grid-layout-cols layout))
         (multi (office-reader-grid--multi-p)))
    (dolist (range ranges)
      (pcase-let ((`(,r0 ,c0 ,r1 ,c1) range))
        (let ((vcols (seq-filter (lambda (c) (<= c0 c c1)) cols)))
          (seq-doseq (r (office-reader-grid-layout-rows layout))
            (when (<= r0 r r1)
              (let ((line (gethash r (office-reader-grid-layout-row-line layout))))
                (office-reader-grid--overlay (car line) (1- (cdr line))
                                             'office-reader-grid-header-active 5))
              (when (and multi vcols)
                (let ((beg (car (office-reader-grid-layout-cell-bounds layout r (car vcols))))
                      (end (cdr (office-reader-grid-layout-cell-bounds layout r (car (last vcols))))))
                  (office-reader-grid--overlay beg end 'office-reader-grid-selection 10))))))))
    (when-let* ((bounds (office-reader-grid-layout-cell-bounds layout (car active) (cdr active))))
      (office-reader-grid--overlay (car bounds) (cdr bounds) 'office-reader-grid-active-cell 20)
      (goto-char (car bounds))
      (dolist (win (get-buffer-window-list (current-buffer) nil t))
        (set-window-point win (car bounds))))
    (pcase-let ((`(,_ ,_ ,r1 ,c1) (car (last ranges))))
      (when-let* ((bounds (office-reader-grid-layout-cell-bounds layout r1 c1)))
        (office-reader-grid--overlay (1- (cdr bounds)) (cdr bounds) 'office-reader-grid-fill-handle 30
                                     'office-reader-grid-fill-handle t
                                     'help-echo "Drag to fill")))
    (pcase-let ((`(,_ ,c0 ,_ ,c1) (car (last ranges))))
      (setq office-reader-grid--header (office-reader-grid-header-string layout c0 c1))))
  (office-reader-grid--update-stats)
  (office-reader-grid--update-formula-bar)
  (office-reader-grid--update-mirror)
  (when office-reader-grid--edit
    (with-current-buffer (office-reader-grid-formula-buffer)
      (office-reader-grid-formula-highlight)))
  (office-reader-grid-panes-draw-trace)
  (office-reader-grid-panes-draw-annotations)
  (office-reader-grid-props-draw-chart-ranges)
  (office-reader-grid-pane--refresh-all)
  (office-reader-grid-props-refresh)
  (force-mode-line-update))

;;;; Mode line, header line and tab line

(defun office-reader-grid--number (n)
  "N as short text."
  (if (and (numberp n) (= n (ffloor (float n))) (< (abs n) 1e15))
      (format "%d" n)
    (format "%.6g" n)))

(defconst office-reader-grid--aggregates
  '((:average "Average" :average) (:count "Count" :count)
    (:numericalCount "Numerical Count" :numeric) (:minimum "Min" :min)
    (:maximum "Max" :max) (:sum "Sum" :sum))
  "Status-bar aggregates: engine flag, label and key in `selection.stats'.")

(defvar-local office-reader-grid--status-flags nil
  "The aggregates `view.statusBar' shows, as its plist of booleans.")

(defun office-reader-grid--status-flags ()
  "The aggregates shown for a selection, asked from the engine once."
  (or office-reader-grid--status-flags
      (setq office-reader-grid--status-flags (office-reader-grid--call "view.statusBar"))))

(defun office-reader-grid--update-stats ()
  "Recompute the selection statistics shown in the mode line."
  (setq office-reader-grid--stats
        (when (and office-reader-grid-show-stats (office-reader-grid--multi-p))
          (let* ((s (office-reader-grid--call "selection.stats"))
                 (flags (office-reader-grid--status-flags))
                 (numeric (or (plist-get s :numeric) 0)))
            (propertize
             (mapconcat
              (lambda (agg)
                (pcase-let ((`(,flag ,label ,key) agg))
                  (when (and (plist-get flags flag)
                             (or (memq flag '(:count :numericalCount))
                                 (> numeric 0)))
                    (format "  %s: %s" label (office-reader-grid--number
                                              (or (plist-get s key) 0))))))
              office-reader-grid--aggregates "")
             'local-map (let ((map (make-sparse-keymap)))
                          (define-key map [mode-line mouse-1] #'office-reader-grid-status-aggregates)
                          map)
             'mouse-face 'mode-line-highlight
             'help-echo "mouse-1: choose the statistics shown")))))

(defun office-reader-grid-status-aggregates ()
  "Choose which statistics the status bar shows for a selection."
  (interactive)
  (office-reader-run-command "view.statusBar"))

(defun office-reader-grid--sheet-name (&optional sheet)
  "Name of SHEET (default the active one)."
  (aref (nth (or sheet office-reader-grid--sheet)
             (office-reader-grid-dyn-sheets (office-reader-grid--doc)))
        0))

(defun office-reader-grid--mode-line ()
  "Mode-line position: sheet, active cell, statistics and [RO]/[EDIT]."
  (if (and office-reader--doc office-reader-grid--selection)
      (concat (format " %s!%s%s "
                      (office-reader-grid--sheet-name) (office-reader-grid-active-ref)
                      (or office-reader-grid--stats ""))
              (propertize (format "%d%% " (round (* 100 office-reader-grid--zoom)))
                          'local-map (let ((map (make-sparse-keymap)))
                                       (define-key map [mode-line mouse-1]
                                                   #'office-reader-grid-zoom-set)
                                       map)
                          'mouse-face 'mode-line-highlight
                          'help-echo "mouse-1: set the zoom")
              (if buffer-read-only "[RO]" "[EDIT]"))
    ""))

(defun office-reader-grid--header-line ()
  "Header line: the column letters."
  office-reader-grid--header)

(defun office-reader-grid--retarget-strip (strip)
  "STRIP (the tool strip) with its header-line clicks moved to the tab line."
  (let ((strip (copy-sequence strip))
        (pos 0))
    (while (< pos (length strip))
      (let ((next (or (next-single-property-change pos 'keymap strip) (length strip)))
            (map (get-text-property pos 'keymap strip)))
        (when map
          (let ((new (make-sparse-keymap)))
            (keymap-set new "<tab-line> <mouse-1>" (keymap-lookup map "<header-line> <mouse-1>"))
            (put-text-property pos next 'keymap new strip)))
        (setq pos next)))
    strip))

(defun office-reader-grid--tab-face (current color)
  "Face of a sheet tab; CURRENT marks the active sheet, COLOR is its #RRGGBB tab colour or nil."
  (let ((base (if current 'tab-line-tab-current 'tab-line-tab)))
    (if (null color)
        base
      (list :inherit base :background color
            :foreground (if (> (apply #'+ (mapcar (lambda (v) (/ v 257)) (color-values color)))
                               380)
                            "#000000"
                          "#ffffff")
            :weight (if current 'bold 'normal)))))

(defun office-reader-grid--tab-line ()
  "Tab line: clickable sheet tabs, a new-sheet button and the tool strip."
  (if (not office-reader--doc)
      ""
    (let ((tabs nil) (i 0))
      (dolist (s (office-reader-grid-dyn-sheets office-reader--doc))
        (when (eq (aref s 1) 'visible)
          (push (propertize (format " %s " (aref s 0))
                            'face (office-reader-grid--tab-face (= i office-reader-grid--sheet)
                                                                (aref s 3))
                            'office-reader-grid-sheet i
                            'mouse-face 'tab-line-highlight
                            'help-echo "mouse-1: activate, drag: move (with Ctrl: copy), mouse-3: sheet menu")
                tabs)
          (push (propertize "│" 'face 'tab-line) tabs))
        (setq i (1+ i)))
      (let ((strip (office-reader-commands-tool-strip)))
        (concat (apply #'concat (nreverse tabs))
                (propertize " + " 'office-reader-grid-new-sheet t 'face 'tab-line
                            'mouse-face 'tab-line-highlight 'help-echo "Insert a sheet")
                (if strip
                    (concat "  " (office-reader-grid--retarget-strip strip))
                  ""))))))

;;;; Formula bar

(defvar-keymap office-reader-grid-formula-mode-map
  :doc "Keys of the formula bar."
  "RET" #'office-reader-grid-cell-commit-down
  "<return>" #'office-reader-grid-cell-commit-down
  "S-<return>" #'office-reader-grid-cell-commit-up
  "TAB" #'office-reader-grid-cell-commit-right
  "<tab>" #'office-reader-grid-cell-commit-right
  "<backtab>" #'office-reader-grid-cell-commit-left
  "C-M-i" #'office-reader-grid-formula-complete
  "M-<tab>" #'office-reader-grid-formula-complete
  "C-c C-c" #'office-reader-grid-cell-commit
  "C-c C-k" #'office-reader-grid-cell-cancel
  "<escape>" #'office-reader-grid-cell-cancel
  "C-g" #'office-reader-grid-cell-cancel
  "M-RET" #'office-reader-grid-cell-newline
  "M-<return>" #'office-reader-grid-cell-newline
  "C-<return>" #'office-reader-grid-fill-selection
  "<f2>" #'office-reader-grid-formula-toggle-mode
  "<f4>" #'office-reader-grid-repeat-or-cycle-reference
  "C-;" #'office-reader-grid-insert-date
  "C-:" #'office-reader-grid-insert-time
  "M-<down>" #'office-reader-grid-cell-dropdown
  "<up>" #'office-reader-grid-formula-up
  "<down>" #'office-reader-grid-formula-down
  "<left>" #'office-reader-grid-formula-left
  "<right>" #'office-reader-grid-formula-right
  "<down-mouse-1>" #'office-reader-grid-formula-click
  "<mouse-1>" #'ignore
  "<down-mouse-3>" #'office-reader-grid-context-menu
  "<mouse-3>" #'ignore
  "<remap> <self-insert-command>" #'office-reader-grid-formula-self-insert)

(define-derived-mode office-reader-grid-formula-mode fundamental-mode "Formula"
  "Formula bar of a spreadsheet: shows and edits the active cell."
  (setq-local mode-line-format nil)
  (setq-local header-line-format nil)
  (setq-local tab-line-format nil)
  (setq-local truncate-lines t)
  (setq-local buffer-read-only t)
  (add-hook 'after-change-functions #'office-reader-grid--formula-changed nil t)
  (add-hook 'completion-at-point-functions #'office-reader-grid-formula-capf nil t)
  (add-hook 'eldoc-documentation-functions #'office-reader-grid-formula-eldoc nil t)
  (eldoc-mode 1))

(defun office-reader-grid--grid-buffer ()
  "The grid buffer of the current grid or formula bar buffer."
  (cond ((derived-mode-p 'office-reader-grid-mode) (current-buffer))
        ((buffer-live-p office-reader-grid--source) office-reader-grid--source)
        (t (user-error "Not in a spreadsheet"))))

(defmacro office-reader-grid--in-grid (&rest body)
  "Run BODY in the grid buffer of the current buffer."
  (declare (indent 0) (debug t))
  `(with-current-buffer (office-reader-grid--grid-buffer) ,@body))

(defun office-reader-grid-formula-buffer ()
  "The formula bar buffer of this grid, created on demand."
  (unless (buffer-live-p office-reader-grid--formula-buffer)
    (let ((grid (current-buffer)))
      (setq office-reader-grid--formula-buffer
            (generate-new-buffer (format " *formula: %s*" (buffer-name))))
      (with-current-buffer office-reader-grid--formula-buffer
        (office-reader-grid-formula-mode)
        (setq office-reader-grid--source grid))))
  office-reader-grid--formula-buffer)

(defun office-reader-grid--formula-window (&optional create)
  "Window showing this grid's formula bar above the grid; with CREATE, make it."
  (let* ((fb (office-reader-grid-formula-buffer))
         (grid-win (office-reader-grid--window))
         (win (and grid-win (get-buffer-window fb (window-frame grid-win)))))
    (or win
        (when (and create office-reader-grid-formula-bar grid-win
                   (not (window-minibuffer-p grid-win))
                   (>= (window-total-height grid-win) 6))
          (let ((new (let ((window-min-height 1) (window-safe-min-height 1))
                       (split-window grid-win -1 'above))))
            (set-window-buffer new fb)
            (set-window-dedicated-p new t)
            (set-window-parameter new 'no-other-window t)
            (set-window-parameter new 'office-reader-grid-formula t)
            (window-preserve-size new nil t)
            new)))))

(defun office-reader-grid--cell-info (ref &optional sheet)
  "Engine `cell.get' plist of REF on SHEET (default the active one)."
  (office-reader-grid--json
   (office-reader-grid-dyn-cell-get (office-reader-grid--doc) ref
                                    (or sheet office-reader-grid--sheet))))

(defun office-reader-grid-cell-input (ref)
  "Formula bar text of REF on the active sheet."
  (or (plist-get (office-reader-grid--cell-info ref) :input) ""))

(defun office-reader-grid--formula-prefix (ref)
  "Line prefix of the formula bar for REF."
  (concat (propertize (format " %-6s" ref) 'face 'office-reader-grid-header-active)
          (propertize " fx " 'face 'office-reader-grid-header)
          " "))

(defun office-reader-grid--update-formula-bar ()
  "Show the active cell's reference and input in the formula bar."
  (unless office-reader-grid--edit
    (let ((ref (office-reader-grid-active-ref))
          (input (office-reader-grid-cell-input (office-reader-grid-active-ref))))
      (with-current-buffer (office-reader-grid-formula-buffer)
        (let ((inhibit-read-only t)
              (inhibit-modification-hooks t))
          (setq-local line-prefix (office-reader-grid--formula-prefix ref))
          (setq-local wrap-prefix (make-string 10 ?\s))
          (unless (equal (buffer-string) input)
            (erase-buffer)
            (insert input))
          (setq buffer-read-only t)
          (set-buffer-modified-p nil)
          (goto-char (point-min)))))
    (when (and office-reader-grid-formula-bar (office-reader-grid--window)
               (not noninteractive))
      (office-reader-grid--formula-window t))))

(defun office-reader-grid-formula-text ()
  "Text of the formula bar."
  (with-current-buffer (office-reader-grid-formula-buffer)
    (buffer-substring-no-properties (point-min) (point-max))))

;;;; Cell editing

(defun office-reader-grid-editing-p ()
  "Non-nil while a cell is being edited."
  (office-reader-grid--in-grid office-reader-grid--edit))

(defun office-reader-grid--begin-edit (initial mode &optional at-start)
  "Edit the active cell starting from INITIAL text in MODE (`enter' or `edit').
In `enter' mode arrow keys commit and move, in `edit' mode they move the
caret.  AT-START puts the caret before the text."
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (unless office-reader-grid--edit
      (pcase-let* ((ref (office-reader-grid-active-ref))
                   (`(,row . ,col) (office-reader-grid-active)))
        (setq office-reader-grid--edit
              (list :ref ref :row row :col col :sheet office-reader-grid--sheet
                    :mode mode :original (office-reader-grid-cell-input ref)))))
    (let ((fb (office-reader-grid-formula-buffer))
          (win (office-reader-grid--formula-window t)))
      (with-current-buffer fb
        (let ((inhibit-read-only t)
              (buffer-undo-list t))
          (erase-buffer)
          (when (eq mode 'edit)
            (insert initial)))
        (setq buffer-read-only nil
              buffer-undo-list nil)
        ;; Typed text (Enter mode) is undoable; the cell's old text is not.
        (when (eq mode 'enter)
          (insert initial)
          (undo-boundary))
        (goto-char (if at-start (point-min) (point-max))))
      (unless win
        (setq win (display-buffer fb '((display-buffer-below-selected)
                                       (window-height . 3))))
        (setq office-reader-grid--temp-window win))
      (when win
        (let ((pos (with-current-buffer fb (point))))
          (select-window win)
          (set-window-point win pos)
          (goto-char pos)))
      (with-current-buffer fb (office-reader-grid--formula-changed)))))

(defun office-reader-grid--end-edit ()
  "Stop editing without writing the cell; back to the grid window."
  (office-reader-grid--in-grid
    (office-reader-grid-formula-clear-highlights)
    (setq office-reader-grid--edit nil)
    (when office-reader-grid--mirror
      (delete-overlay office-reader-grid--mirror)
      (setq office-reader-grid--mirror nil))
    (let ((fb (office-reader-grid-formula-buffer)))
      (with-current-buffer fb
        (setq buffer-read-only t
              buffer-undo-list t))
      (when (window-live-p office-reader-grid--temp-window)
        (delete-window office-reader-grid--temp-window))
      (setq office-reader-grid--temp-window nil)
      (let ((grid-win (office-reader-grid--window)))
        (when (and grid-win (eq (window-buffer (selected-window)) fb))
          (select-window grid-win))))
    (when office-reader-grid--layout
      (office-reader-grid--update-formula-bar))))

(defun office-reader-grid--formula-changed (&rest _)
  "Mirror the formula bar text in the edited cell."
  (when-let* ((grid office-reader-grid--source)
              ((buffer-live-p grid)))
    (let ((text (buffer-substring-no-properties (point-min) (point-max))))
      (with-current-buffer grid
        (when office-reader-grid--edit
          (office-reader-grid--update-mirror text)))
      (office-reader-grid-formula-highlight))))

(defun office-reader-grid--update-mirror (&optional text)
  "Show TEXT (default the formula bar's) over the edited cell."
  (when office-reader-grid--edit
    (let* ((text (or text (office-reader-grid-formula-text)))
           (bounds (and office-reader-grid--layout
                        (eql office-reader-grid--sheet (plist-get office-reader-grid--edit :sheet))
                        (office-reader-grid-layout-cell-bounds
                         office-reader-grid--layout
                         (plist-get office-reader-grid--edit :row)
                         (plist-get office-reader-grid--edit :col)))))
      (if (not bounds)
          (when office-reader-grid--mirror
            (delete-overlay office-reader-grid--mirror)
            (setq office-reader-grid--mirror nil))
        (unless (overlayp office-reader-grid--mirror)
          (setq office-reader-grid--mirror (make-overlay 1 1))
          (overlay-put office-reader-grid--mirror 'priority 40))
        (move-overlay office-reader-grid--mirror (car bounds) (cdr bounds))
        (overlay-put office-reader-grid--mirror 'display
                     (propertize (office-reader-grid--fit (string-replace "\n" " " text)
                                                          (string-width (buffer-substring
                                                                         (car bounds) (cdr bounds)))
                                                          'left nil)
                                 'face 'office-reader-grid-editing))))))

(defun office-reader-grid--commit (direction)
  "Write the edited text to its cell, then move in DIRECTION.
DIRECTION is `down', `up', `right', `left' or nil.  Without an edit in
progress only move."
  (office-reader-grid--in-grid
    (let ((edit office-reader-grid--edit))
      (when edit
        (let ((text (office-reader-grid-formula-text)))
          (office-reader-grid--end-edit)
          (unless (equal text (plist-get edit :original))
            (office-reader-grid--mutate "cell.set" (list :cell (plist-get edit :ref)
                                                         :input text
                                                         :sheet (plist-get edit :sheet))))))
      (when direction
        (office-reader-grid--next direction)))))

(defun office-reader-grid--next (direction)
  "Move the active cell one step in DIRECTION, inside a multi-cell selection."
  (if (office-reader-grid--multi-p)
      (progn
        (office-reader-grid--call "selection.next"
                                  (list :forward (if (memq direction '(down right)) t :false)
                                        :byRow (if (memq direction '(left right)) t :false)))
        (office-reader-grid--selection-changed))
    (pcase direction
      ('down (office-reader-grid--move 1 0))
      ('up (office-reader-grid--move -1 0))
      ('right (office-reader-grid--move 0 1))
      ('left (office-reader-grid--move 0 -1)))))

(defun office-reader-grid-self-insert (n)
  "Start replacing the active cell with the typed character (N times)."
  (interactive "p")
  (office-reader-grid--begin-edit (make-string n last-command-event) 'enter))

(defun office-reader-grid-view-self-insert ()
  "Explain that a read-only workbook takes no typing."
  (interactive)
  (user-error "Read-only workbook; press C-x C-q to edit"))

(defun office-reader-grid-edit-cell ()
  "Edit the active cell in the formula bar with the caret at the end (F2)."
  (interactive)
  (if (office-reader-grid-editing-p)
      (office-reader-grid-formula-toggle-mode)
    (office-reader-grid--in-grid
      (office-reader-grid--begin-edit (office-reader-grid-cell-input (office-reader-grid-active-ref))
                                      'edit))))

(defun office-reader-grid-cell-edit-start ()
  "Edit the active cell with the caret before its text."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader-grid--begin-edit (office-reader-grid-cell-input (office-reader-grid-active-ref))
                                    'edit t)))

(defun office-reader-grid-cell-replace ()
  "Replace the active cell's contents: edit it from empty; arrows move the caret."
  (interactive)
  (office-reader-grid--begin-edit "" 'edit))

(defun office-reader-grid-cell-clear-and-edit ()
  "Clear the active cell and type its new contents (Backspace in Excel)."
  (interactive)
  (office-reader-grid--begin-edit "" 'enter))

(defun office-reader-grid-cell-commit ()
  "Commit the edited cell and stay on it."
  (interactive)
  (office-reader-grid--commit nil))

(defun office-reader-grid-cell-commit-down ()
  "Commit and move down; outside an edit, move down (or edit, see
`office-reader-grid-return-edits')."
  (interactive)
  (if (and office-reader-grid-return-edits
           (not (office-reader-grid-editing-p))
           (derived-mode-p 'office-reader-grid-mode)
           (not buffer-read-only)
           (not (office-reader-grid--multi-p)))
      (office-reader-grid-edit-cell)
    (office-reader-grid--commit 'down)))

(defun office-reader-grid-cell-commit-up ()
  "Commit and move up."
  (interactive)
  (office-reader-grid--commit 'up))

(defun office-reader-grid-cell-commit-right ()
  "Commit and move right."
  (interactive)
  (office-reader-grid--commit 'right))

(defun office-reader-grid-cell-commit-left ()
  "Commit and move left."
  (interactive)
  (office-reader-grid--commit 'left))

(defun office-reader-grid-fill-selection ()
  "Enter the text being typed in every cell of the selection (Ctrl+Enter).
Formulas adjust their relative references per cell.  The edit ends and the
selection stays."
  (interactive)
  (unless (office-reader-grid-editing-p)
    (user-error "Type the entry first, then press C-RET to fill the selection"))
  (office-reader-grid--in-grid
    (let ((text (office-reader-grid-formula-text)))
      (office-reader-grid--end-edit)
      (office-reader-grid--mutate "range.fill" (list :input text)))))

(defun office-reader-grid-cell-cancel ()
  "Cancel the cell edit; outside an edit, stop extending the selection."
  (interactive)
  (if (office-reader-grid-editing-p)
      (office-reader-grid--end-edit)
    (office-reader-grid--in-grid
      (setq office-reader-grid--mark-active nil)
      (message "Selection mark off"))))

(defun office-reader-grid-cell-newline ()
  "Break the line inside the edited cell."
  (interactive)
  (unless (office-reader-grid-editing-p)
    (office-reader-grid-edit-cell))
  (with-current-buffer (office-reader-grid--in-grid (office-reader-grid-formula-buffer))
    (insert "\n")))

(defun office-reader-grid-formula-toggle-mode ()
  "Switch the edit between Enter mode (arrows commit) and Edit mode (arrows move)."
  (interactive)
  (office-reader-grid--in-grid
    (when office-reader-grid--edit
      (setf (plist-get office-reader-grid--edit :mode)
            (if (eq (plist-get office-reader-grid--edit :mode) 'enter) 'edit 'enter))
      (message "%s mode" (capitalize (symbol-name (plist-get office-reader-grid--edit :mode)))))))

(defun office-reader-grid--formula-arrow (direction motion)
  "Commit and move in DIRECTION in Enter mode, else run MOTION."
  (if (and (office-reader-grid-editing-p)
           (eq (office-reader-grid--in-grid (plist-get office-reader-grid--edit :mode)) 'enter))
      (office-reader-grid--commit direction)
    (call-interactively motion)))

(defun office-reader-grid-formula-up ()
  "Up in the formula bar."
  (interactive)
  (office-reader-grid--formula-arrow 'up #'previous-line))

(defun office-reader-grid-formula-down ()
  "Down in the formula bar."
  (interactive)
  (office-reader-grid--formula-arrow 'down #'next-line))

(defun office-reader-grid-formula-left ()
  "Left in the formula bar."
  (interactive)
  (office-reader-grid--formula-arrow 'left #'backward-char))

(defun office-reader-grid-formula-right ()
  "Right in the formula bar."
  (interactive)
  (office-reader-grid--formula-arrow 'right #'forward-char))

(defun office-reader-grid-formula-self-insert (n)
  "Type into the formula bar, starting an edit of the active cell when needed."
  (interactive "p")
  (unless (office-reader-grid-editing-p)
    (let ((pt (point)))
      (office-reader-grid-edit-cell)
      (goto-char (min pt (point-max)))))
  (self-insert-command n))

(defun office-reader-grid-formula-click (event)
  "Start editing the active cell at the clicked place of the formula bar (EVENT)."
  (interactive "e")
  (let ((pos (posn-point (event-start event))))
    (unless (office-reader-grid-editing-p)
      (office-reader-grid-edit-cell))
    (when (and pos (eq (current-buffer) (window-buffer (posn-window (event-start event)))))
      (goto-char (min pos (point-max))))))

(defconst office-reader-grid--ref-regexp
  (let ((cell "\\$?[A-Za-z]\\{1,3\\}\\$?[0-9]+")
        (col "\\$?[A-Za-z]\\{1,3\\}")
        (row "\\$?[0-9]+"))
    (format "\\(?:%s:%s\\|%s:%s\\|%s:%s\\|%s\\)" cell cell col col row row cell))
  "A cell, cell range, column range or row range reference in a formula.")

(defun office-reader-grid--reference-tokens ()
  "Return (BEG . END) of each reference in the buffer, outside strings.
A name immediately followed by an opening parenthesis is a function."
  (let ((case-fold-search t)
        (in-string nil)
        tokens)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward (concat "\"\\|" office-reader-grid--ref-regexp) nil t)
        (cond ((equal (match-string 0) "\"") (setq in-string (not in-string)))
              ((or in-string
                   (memq (char-after) '(?\( ?_ ?.))
                   (and (char-after) (string-match-p "[A-Za-z0-9]" (string (char-after))))
                   (and (> (match-beginning 0) (point-min))
                        (string-match-p "[A-Za-z0-9_.]"
                                        (string (char-before (match-beginning 0)))))))
              (t (push (cons (match-beginning 0) (match-end 0)) tokens)))))
    (nreverse tokens)))

(defun office-reader-grid--reference-parts (token)
  "Split TOKEN (A1, A1:B2, A:A, 1:1) into a list of (COL-ABS COL ROW-ABS ROW)."
  (mapcar (lambda (part)
            (string-match "\\`\\(\\$?\\)\\([A-Za-z]*\\)\\(\\$?\\)\\([0-9]*\\)\\'" part)
            (list (not (string-empty-p (match-string 1 part)))
                  (match-string 2 part)
                  (not (string-empty-p (match-string 3 part)))
                  (match-string 4 part)))
          (split-string token ":")))

(defun office-reader-grid--next-anchoring (first)
  "Return the (COL-ABS . ROW-ABS) that follows FIRST, a part from `--reference-parts'.
Cells go A1, $A$1, A$1, $A1; a column or row alone toggles its $."
  (pcase-let ((`(,col-abs ,col ,row-abs ,row) first))
    (cond ((string-empty-p row) (cons (not col-abs) nil))
          ((string-empty-p col) (cons nil (not row-abs)))
          (t (pcase (cons col-abs row-abs)
               ('(nil . nil) '(t . t))
               ('(t . t) '(nil . t))
               ('(nil . t) '(t . nil))
               (_ '(nil . nil)))))))

(defun office-reader-grid--cycle-token (beg end)
  "Cycle the reference between BEG and END; every end follows the first one."
  (let* ((parts (office-reader-grid--reference-parts
                 (buffer-substring-no-properties beg end)))
         (next (office-reader-grid--next-anchoring (car parts)))
         (cycled (mapconcat
                  (lambda (part)
                    (pcase-let ((`(,_ ,col ,_ ,row) part))
                      (concat (and (car next) (not (string-empty-p col)) "$") col
                              (and (cdr next) (not (string-empty-p row)) "$") row)))
                  parts ":")))
    (goto-char beg)
    (delete-region beg end)
    (insert cycled)))

(defun office-reader-grid--cycle-reference ()
  "Cycle the anchoring of the reference at point: A1, $A$1, A$1, $A1.
Both ends of a range follow its first end; A:A and 1:1 toggle one `$'.
Right after `)' or blanks the reference before point is used, and with an
active region every reference inside it."
  (let* ((tokens (office-reader-grid--reference-tokens))
         (chosen
          (if (use-region-p)
              (seq-filter (lambda (tok) (and (>= (car tok) (region-beginning))
                                             (<= (cdr tok) (region-end))))
                          tokens)
            (let ((here (seq-find (lambda (tok) (and (<= (car tok) (point))
                                                     (<= (point) (cdr tok))))
                                  tokens))
                  (before (car (last (seq-filter (lambda (tok) (<= (cdr tok) (point)))
                                                 tokens)))))
              (cond (here (list here))
                    ((and before
                          (string-match-p "\\`[) \t]*\\'"
                                          (buffer-substring-no-properties (cdr before) (point))))
                     (list before)))))))
    (unless chosen
      (user-error "No cell reference at point"))
    ;; Back to front so earlier tokens keep their positions.
    (let ((end-point (copy-marker (cdr (car (last chosen))))))
      (dolist (tok (reverse chosen))
        (office-reader-grid--cycle-token (car tok) (cdr tok)))
      (when (use-region-p) (deactivate-mark))
      (goto-char (if (cdr chosen) end-point (point)))
      (set-marker end-point nil))))

(defun office-reader-grid-repeat-or-cycle-reference ()
  "In a cell edit, cycle the reference at point; else repeat the last command."
  (interactive)
  (if (office-reader-grid-editing-p)
      (with-current-buffer (office-reader-grid--in-grid (office-reader-grid-formula-buffer))
        (office-reader-grid--cycle-reference))
    (let ((cmd (office-reader-grid--in-grid office-reader-grid--last-command)))
      (unless cmd
        (user-error "No action to repeat"))
      (call-interactively cmd))))

(defun office-reader-grid--insert-or-edit (text)
  "Insert TEXT in the cell edit, starting one when needed."
  (if (office-reader-grid-editing-p)
      (with-current-buffer (office-reader-grid--in-grid (office-reader-grid-formula-buffer))
        (insert text))
    (office-reader-grid--begin-edit text 'enter)))

(defun office-reader-grid-insert-date ()
  "Enter today's date."
  (interactive)
  (office-reader-grid--insert-or-edit (format-time-string "%Y-%m-%d")))

(defun office-reader-grid-insert-time ()
  "Enter the current time."
  (interactive)
  (office-reader-grid--insert-or-edit (format-time-string "%H:%M")))

(defun office-reader-grid--above ()
  "Reference of the cell above the active one."
  (office-reader-grid--in-grid
    (pcase-let ((`(,r . ,c) (office-reader-grid-active)))
      (when (zerop r)
        (user-error "No cell above"))
      (office-reader-grid-a1 (1- r) c))))

(defun office-reader-grid-formula-above ()
  "Edit the active cell starting from the formula of the cell above."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (office-reader-grid--begin-edit (office-reader-grid-cell-input (office-reader-grid--above))
                                    'edit)))

(defun office-reader-grid-value-above ()
  "Edit the active cell starting from the value shown in the cell above."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (let* ((info (office-reader-grid--cell-info (office-reader-grid--above)))
           (value (or (plist-get info :text) (plist-get info :value) "")))
      (office-reader-grid--begin-edit (if (stringp value) value (format "%s" value)) 'edit))))

(defun office-reader-grid--filter-button-p (row col)
  "Non-nil when cell ROW, COL of the active sheet shows an AutoFilter button."
  (let* ((vp (office-reader-grid-dyn-viewport office-reader--doc office-reader-grid--sheet
                                              row col 1 1))
         (cell (aref (aref (aref vp 4) 0) 0)))
    (and cell (/= 0 (logand (aref cell 3) 4)))))

(defun office-reader-grid-cell-dropdown ()
  "Pick the active cell's value from its validation list or filter checklist.
On a filter header cell it opens the column's value checklist."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (pcase-let ((`(,row . ,col) (office-reader-grid-active)))
      (if (office-reader-grid--filter-button-p row col)
          (office-reader-grid-filter-open col)
        (let* ((items (plist-get (office-reader-grid--call "data.validationList"
                                                           (list :cell (office-reader-grid-active-ref)))
                                 :items))
               (choice (completing-read "Value: " (mapcar (lambda (i) (format "%s" i)) items)
                                        nil t)))
          (when (office-reader-grid-editing-p)
            (office-reader-grid--end-edit))
          (office-reader-grid--mutate "cell.set" (list :cell (office-reader-grid-active-ref)
                                                       :input choice)))))))

(defun office-reader-grid--move (dr dc &optional extend jump)
  "Move the active cell by DR rows and DC columns.
EXTEND (or an active mark) extends the selection; JUMP goes to the edge of
the data region like Ctrl+arrow."
  (office-reader-grid--in-grid
    (when office-reader-grid--edit
      (office-reader-grid--commit nil))
    (office-reader-grid--call "selection.move"
                              (list :dr dr :dc dc
                                    :extend (if (or extend office-reader-grid--mark-active) t :false)
                                    :jump (if jump t :false)))
    (office-reader-grid--selection-changed)))

(defmacro office-reader-grid--defmove (name doc dr dc &optional extend jump)
  "Define move command office-reader-grid-NAME with DOC moving DR, DC."
  (declare (indent defun))
  `(defun ,(intern (format "office-reader-grid-%s" name)) ()
     ,doc
     (interactive)
     (office-reader-grid--move ,dr ,dc ,extend ,jump)))

(office-reader-grid--defmove cell-up "Move to the cell above." -1 0)
(office-reader-grid--defmove cell-down "Move to the cell below." 1 0)
(office-reader-grid--defmove cell-left "Move to the cell on the left." 0 -1)
(office-reader-grid--defmove cell-right "Move to the cell on the right." 0 1)
(office-reader-grid--defmove extend-up "Extend the selection up." -1 0 t)
(office-reader-grid--defmove extend-down "Extend the selection down." 1 0 t)
(office-reader-grid--defmove extend-left "Extend the selection left." 0 -1 t)
(office-reader-grid--defmove extend-right "Extend the selection right." 0 1 t)
(office-reader-grid--defmove cell-edge-up "Move to the top edge of the data region." -1 0 nil t)
(office-reader-grid--defmove cell-edge-down "Move to the bottom edge of the data region." 1 0 nil t)
(office-reader-grid--defmove cell-edge-left "Move to the left edge of the data region." 0 -1 nil t)
(office-reader-grid--defmove cell-edge-right "Move to the right edge of the data region." 0 1 nil t)
(office-reader-grid--defmove extend-edge-up "Extend to the top edge of the data region." -1 0 t t)
(office-reader-grid--defmove extend-edge-down "Extend to the bottom edge of the data region." 1 0 t t)
(office-reader-grid--defmove extend-edge-left "Extend to the left edge of the data region." 0 -1 t t)
(office-reader-grid--defmove extend-edge-right "Extend to the right edge of the data region." 0 1 t t)

(defun office-reader-grid--goto (row col &optional extend)
  "Make ROW, COL active (EXTEND or the mark extends), committing any edit."
  (office-reader-grid--in-grid
    (when office-reader-grid--edit
      (office-reader-grid--commit nil))
    (if (or extend office-reader-grid--mark-active)
        (office-reader-grid--extend-to row col)
      (office-reader-grid--select-cell row col))))

(defun office-reader-grid--used ()
  "Used range [ROW0 COL0 ROW1 COL1] of the active sheet, or nil."
  (office-reader-grid-dyn-dims (office-reader-grid--doc) office-reader-grid--sheet))

(defun office-reader-grid--row-last-col (row)
  "Last column of ROW that holds data, or 0."
  (let ((used (office-reader-grid--used)))
    (if (not used)
        0
      (let* ((ncols (1+ (aref used 3)))
             (vp (office-reader-grid-dyn-viewport (office-reader-grid--doc) office-reader-grid--sheet
                                                  row 0 1 ncols))
             (cells (aref (aref vp 4) 0))
             (last 0))
        (dotimes (c ncols)
          (let ((cell (aref cells c)))
            (when (and cell (not (string-empty-p (aref cell 1))))
              (setq last c))))
        last))))

(defun office-reader-grid-cell-row-start ()
  "Move to column A of the active row."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader-grid--goto (car (office-reader-grid-active)) 0)))

(defun office-reader-grid-cell-row-end ()
  "Move to the last cell with data in the active row."
  (interactive)
  (office-reader-grid--in-grid
    (let ((row (car (office-reader-grid-active))))
      (office-reader-grid--goto row (office-reader-grid--row-last-col row)))))

(defun office-reader-grid-cell-first ()
  "Move to the first cell below and right of frozen panes (A1 without them)."
  (interactive)
  (office-reader-grid--in-grid
    (let ((fz (alist-get office-reader-grid--sheet office-reader-grid--frozen)))
      (office-reader-grid--goto (or (car fz) 0) (or (cdr fz) 0)))))

(defun office-reader-grid-cell-last ()
  "Move to the last used cell of the sheet."
  (interactive)
  (office-reader-grid--in-grid
    (let ((used (office-reader-grid--used)))
      (office-reader-grid--goto (if used (aref used 2) 0) (if used (aref used 3) 0)))))

(defun office-reader-grid-extend-row-start ()
  "Extend the selection to column A."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader-grid--extend-to (car (office-reader-grid--far-corner)) 0)))

(defun office-reader-grid-extend-to-first ()
  "Extend the selection to A1."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader-grid--extend-to 0 0)))

(defun office-reader-grid-extend-to-last ()
  "Extend the selection to the last used cell."
  (interactive)
  (office-reader-grid--in-grid
    (let ((used (office-reader-grid--used)))
      (office-reader-grid--extend-to (if used (aref used 2) 0) (if used (aref used 3) 0)))))

(defun office-reader-grid--page-rows ()
  "Scrolled rows that fit the window."
  (let ((fz (alist-get office-reader-grid--sheet office-reader-grid--frozen)))
    (max 1 (- (car (office-reader-grid--window-size)) (or (car fz) 0)))))

(defun office-reader-grid--page-cols ()
  "Scrolled columns drawn whole."
  (let* ((layout office-reader-grid--layout)
         (fc (or (cdr (alist-get office-reader-grid--sheet office-reader-grid--frozen)) 0))
         (width (cdr (office-reader-grid--window-size))))
    (max 1 (seq-count (lambda (c) (and (>= c fc) (office-reader-grid--col-fits-p layout c width)))
                      (office-reader-grid-layout-cols layout)))))

(defun office-reader-grid--page (drows dcols)
  "Scroll by DROWS rows and DCOLS columns and move the active cell as much."
  (office-reader-grid--in-grid
    (office-reader-grid--set-scroll (+ (office-reader-grid--top) drows)
                                    (+ (office-reader-grid--left) dcols))
    (office-reader-grid--move drows dcols)))

(defun office-reader-grid-page-down ()
  "Scroll down a screen."
  (interactive)
  (office-reader-grid--in-grid (office-reader-grid--page (office-reader-grid--page-rows) 0)))

(defun office-reader-grid-page-up ()
  "Scroll up a screen."
  (interactive)
  (office-reader-grid--in-grid (office-reader-grid--page (- (office-reader-grid--page-rows)) 0)))

(defun office-reader-grid-screen-right ()
  "Scroll right a screen."
  (interactive)
  (office-reader-grid--in-grid (office-reader-grid--page 0 (office-reader-grid--page-cols))))

(defun office-reader-grid-screen-left ()
  "Scroll left a screen."
  (interactive)
  (office-reader-grid--in-grid (office-reader-grid--page 0 (- (office-reader-grid--page-cols)))))

(defun office-reader-grid-select-range-start ()
  "Toggle extending the selection with plain moves (like the Emacs mark)."
  (interactive)
  (office-reader-grid--in-grid
    (setq office-reader-grid--mark-active (not office-reader-grid--mark-active))
    (message (if office-reader-grid--mark-active "Mark set" "Mark deactivated"))))

(defun office-reader-grid-scroll (rows cols)
  "Scroll the view by ROWS and COLS without moving the active cell."
  (office-reader-grid--in-grid
    (when (office-reader-grid--set-scroll (+ (office-reader-grid--top) rows)
                                          (+ (office-reader-grid--left) cols))
      (office-reader-grid-redraw))))

;;;; Undo

(defun office-reader-grid-undo ()
  "Undo the last committed edit in the engine (in a cell edit: text undo)."
  (interactive)
  (if (office-reader-grid-editing-p)
      (with-current-buffer (office-reader-grid--in-grid (office-reader-grid-formula-buffer))
        (undo))
    (office-reader-grid--in-grid
      (office-reader--require-editing)
      (unless (car (office-reader-grid-dyn-undo-history office-reader--doc))
        (user-error "No further undo information"))
      (office-reader-grid-dyn-undo office-reader--doc nil)
      (office-reader-grid--changed))))

(defun office-reader-grid-redo ()
  "Redo the last undone edit in the engine."
  (interactive)
  (if (office-reader-grid-editing-p)
      (with-current-buffer (office-reader-grid--in-grid (office-reader-grid-formula-buffer))
        (undo-redo))
    (office-reader-grid--in-grid
      (office-reader--require-editing)
      (unless (cdr (office-reader-grid-dyn-undo-history office-reader--doc))
        (user-error "No further redo information"))
      (office-reader-grid-dyn-redo office-reader--doc nil)
      (office-reader-grid--changed))))

(defun office-reader-grid-undo-history ()
  "Undo back to a step chosen from the engine's undo list."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (let* ((labels (car (office-reader-grid-dyn-undo-history office-reader--doc)))
           (choices (cl-loop for label in labels for i from 1
                             collect (cons (format "%d. %s" i label) i))))
      (unless choices
        (user-error "No undo history"))
      (office-reader-grid-dyn-undo office-reader--doc
                                   (cdr (assoc (completing-read "Undo back to: " choices nil t)
                                               choices)))
      (office-reader-grid--changed))))

;;;; Format and size commands

(defun office-reader-grid--sel-range ()
  "The selection as A1 text."
  (string-join (aref office-reader-grid--selection 2) ","))

(defun office-reader-grid--edit-command (id &rest params)
  "Run mutating engine command ID with PARAMS in edit mode."
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (office-reader-grid--mutate id params)))

(defun office-reader-grid-border-outline ()
  "Draw a border around the selection."
  (interactive)
  (office-reader-grid--edit-command "home.borders" :preset "outside"))

(defun office-reader-grid-number-format-general ()
  "Format the selection as General."
  (interactive)
  (office-reader-grid--edit-command "home.numberFormat" :format "General"))

(defun office-reader-grid-number-format-number ()
  "Format the selection as Number."
  (interactive)
  (office-reader-grid--edit-command "home.numberFormat" :format "Number"))

(defun office-reader-grid-number-format-date ()
  "Format the selection as a short date."
  (interactive)
  (office-reader-grid--edit-command "home.numberFormat" :format "Short Date"))

(defun office-reader-grid-number-format-currency ()
  "Format the selection as Currency."
  (interactive)
  (office-reader-grid--edit-command "home.numberFormat" :format "Currency"))

(defun office-reader-grid-number-format-scientific ()
  "Format the selection as Scientific."
  (interactive)
  (office-reader-grid--edit-command "home.numberFormat" :format "Scientific"))

(defun office-reader-grid--resize-cols (delta)
  "Change the selected columns' width by DELTA pixels."
  (office-reader-grid--in-grid
    (pcase-let* ((`(,_ ,c0 ,_ ,c1) (office-reader-grid--last-range))
                 (px (gethash (cdr (office-reader-grid-active)) office-reader-grid--widths 64)))
      (office-reader-grid--edit-command
       "home.columnWidth"
       :cols (format "%s:%s" (office-reader-grid-column-name c0) (office-reader-grid-column-name c1))
       :width (max 0 (+ px delta))))))

(defun office-reader-grid--resize-rows (delta)
  "Change the selected rows' height by DELTA pixels."
  (office-reader-grid--in-grid
    (pcase-let* ((`(,r0 ,_ ,r1 ,_) (office-reader-grid--last-range))
                 (px (or (gethash (car (office-reader-grid-active))
                                  (office-reader-grid-layout-row-px office-reader-grid--layout))
                         20)))
      (office-reader-grid--edit-command "home.rowHeight"
                                        :rows (format "%d:%d" (1+ r0) (1+ r1))
                                        :height (max 0 (+ px delta))))))

(defun office-reader-grid-column-widen ()
  "Widen the selected columns."
  (interactive)
  (office-reader-grid--resize-cols office-reader-grid-pixels-per-char))

(defun office-reader-grid-column-narrow ()
  "Narrow the selected columns."
  (interactive)
  (office-reader-grid--resize-cols (- office-reader-grid-pixels-per-char)))

(defun office-reader-grid-row-taller ()
  "Make the selected rows taller."
  (interactive)
  (office-reader-grid--resize-rows 4))

(defun office-reader-grid-row-shorter ()
  "Make the selected rows shorter."
  (interactive)
  (office-reader-grid--resize-rows -4))

(defun office-reader-grid-status-stats-toggle ()
  "Toggle Sum/Average/Count of the selection in the mode line."
  (interactive)
  (office-reader-grid--in-grid
    (setq-local office-reader-grid-show-stats (not office-reader-grid-show-stats))
    (office-reader-grid--draw-selection)))

(defun office-reader-grid--zoom-by (factor)
  "Scale column widths by FACTOR."
  (office-reader-grid--in-grid
    (setq office-reader-grid--zoom (max 0.3 (min 4.0 (* office-reader-grid--zoom factor))))
    (office-reader-grid-redraw)
    (message "Zoom %d%%" (round (* 100 office-reader-grid--zoom)))))

(defun office-reader-grid-zoom-set (&optional _event)
  "Ask for the column zoom in percent (mode-line click)."
  (interactive "e")
  (office-reader-grid--in-grid
    (office-reader-grid--zoom-by
     (/ (read-number "Zoom %: " (round (* 100 office-reader-grid--zoom)))
        (* 100 office-reader-grid--zoom)))))

(defun office-reader-grid-zoom-in ()
  "Widen every column on screen."
  (interactive)
  (office-reader-grid--zoom-by 1.25))

(defun office-reader-grid-zoom-out ()
  "Narrow every column on screen."
  (interactive)
  (office-reader-grid--zoom-by 0.8))

(defun office-reader-grid-formula-bar-expand ()
  "Toggle the formula bar between one and four lines."
  (interactive)
  (office-reader-grid--in-grid
    (let ((win (office-reader-grid--formula-window t)))
      (unless win
        (user-error "No room for the formula bar"))
      (window-preserve-size win nil nil)
      (let ((window-min-height 1) (window-safe-min-height 1))
        (window-resize win (if (> (window-total-height win) 1)
                               (- 1 (window-total-height win))
                             3)
                       nil t))
      (window-preserve-size win nil t))))

;;;; Find

(defun office-reader-grid--find (forward)
  "Find the last searched text again, FORWARD or backward."
  (office-reader-grid--in-grid
    (unless office-reader-grid--last-find
      (setq office-reader-grid--last-find (read-string "Find: ")))
    (if forward
        (office-reader-grid--call "edit.find" (list :what office-reader-grid--last-find))
      (let* ((hits (plist-get (office-reader-grid--call "edit.find"
                                                        (list :what office-reader-grid--last-find
                                                              :all t))
                              :results))
             (sheet-name (office-reader-grid--sheet-name))
             (active (office-reader-grid-active))
             (cells (sort (delq nil (mapcar (lambda (h)
                                              (and (equal (plist-get h :sheet) sheet-name)
                                                   (office-reader-grid-parse-a1 (plist-get h :cell))))
                                            hits))
                          (lambda (a b) (or (< (car a) (car b))
                                            (and (= (car a) (car b)) (< (cdr a) (cdr b)))))))
             (before (seq-filter (lambda (p) (or (< (car p) (car active))
                                                 (and (= (car p) (car active))
                                                      (< (cdr p) (cdr active)))))
                                 cells))
             (target (or (car (last before)) (car (last cells)))))
        (unless target
          (user-error "Not found: %s" office-reader-grid--last-find))
        (office-reader-grid--call "selection.set"
                                  (list :range (office-reader-grid-a1 (car target) (cdr target))))))
    (office-reader-grid--selection-changed)))

(defun office-reader-grid-find-next ()
  "Find the next cell with the last searched text."
  (interactive)
  (office-reader-grid--find t))

(defun office-reader-grid-find-previous ()
  "Find the previous cell with the last searched text."
  (interactive)
  (office-reader-grid--find nil))

;;;; Sheets

(defun office-reader-grid-activate-sheet (sheet)
  "Make SHEET (an index) active."
  (office-reader-grid--in-grid
    (when office-reader-grid--edit
      (office-reader-grid--commit nil))
    (office-reader-grid--call "sheet.activate" (list :sheet sheet))
    (office-reader-grid-redraw)))

(defun office-reader-grid--read-sheet (prompt)
  "Read a sheet name with PROMPT; return its index."
  (let* ((names (mapcar (lambda (s) (aref s 0)) (office-reader-grid-dyn-sheets (office-reader-grid--doc))))
         (name (completing-read prompt names nil t)))
    (cl-position name names :test #'equal)))

(defun office-reader-grid-new-workbook ()
  "Open a new, empty workbook in a buffer of its own."
  (interactive)
  (let ((buf (generate-new-buffer "Book.xlsx")))
    (with-current-buffer buf
      (office-reader-grid-mode)
      (setq office-reader--doc (office-reader-grid-dyn-new))
      (office-reader-grid--reset)
      (read-only-mode -1)
      (office-reader-grid-redraw))
    (pop-to-buffer-same-window buf)))

(defun office-reader-grid-export (format)
  "Write a copy of the workbook as FORMAT (`csv' or `xlsx') without visiting it."
  (interactive (list (intern (completing-read "Format: " '("csv" "xlsx") nil t))))
  (let ((file (expand-file-name (read-file-name "Export to: "))))
    (office-reader-grid--in-grid
      (let* ((doc (office-reader-grid--doc))
             (ext (symbol-name format))
             (same-dir (file-name-directory (or buffer-file-name file)))
             (stage (make-temp-file (expand-file-name ".office-reader-export-" same-dir) nil (concat "." ext)))
             (id (office-reader-grid-dyn-save-async doc stage ext)))
        (unwind-protect
            (if (not id)
                (error "office-reader: cannot export copy as %s" ext)
              (unwind-protect
                  (let (info state)
                    (while (eq (setq state (car (setq info (office-reader-grid-dyn-job-status id)))) 'running)
                      (sleep-for 0.01))
                    (when (eq state 'failed)
                      (error "%s" (or (nth 3 info) "Export failed"))))
                (ignore-errors (office-reader-grid-dyn-job-forget id)))
              (copy-file stage file t t t t))
          (when (file-exists-p stage)
            (ignore-errors (delete-file stage))))))))

;;;; Mouse

(defun office-reader-grid--event-cell (event)
  "(ROW . COL) of the cell under EVENT in the grid, or nil."
  (let* ((posn (event-end event))
         (pos (posn-point posn))
         (key (and pos (not (posn-area posn)) (get-text-property pos 'office-reader-grid-cell))))
    (when key
      (cons (/ key office-reader-grid-max-cols) (% key office-reader-grid-max-cols)))))

(defun office-reader-grid--event-row (event)
  "Row under EVENT when it is on a row number, else nil."
  (let ((pos (posn-point (event-end event))))
    (and pos (not (posn-area (event-end event)))
         (get-text-property pos 'office-reader-grid-row-header))))

(defun office-reader-grid--event-prop (event prop)
  "Text property PROP under EVENT in the buffer, a header or tab line."
  (let ((posn (event-end event)))
    (if (posn-area posn)
        (when-let* ((str (posn-string posn)))
          (get-text-property (cdr str) prop (car str)))
      (when-let* ((pos (posn-point posn)))
        (or (get-char-property pos prop) (get-text-property pos prop))))))

(defun office-reader-grid--track (on-motion)
  "Call ON-MOTION with every mouse motion until a button goes up.
Return the release event, or nil when another event ended the drag."
  (let (event)
    (track-mouse
      (setq track-mouse 'dragging)
      (while (progn (setq event (read-event))
                    (or (mouse-movement-p event)
                        (memq (car-safe event) '(switch-frame select-window))))
        (when (mouse-movement-p event)
          (funcall on-motion event))))
    (if (and (consp event) (memq 'click (event-modifiers event)))
        event
      (when (or (consp event) (characterp event) (symbolp event))
        (unless (memq 'drag (event-modifiers event))
          (push event unread-command-events)))
      (and (consp event) (memq 'drag (event-modifiers event)) event))))

(defun office-reader-grid--insert-reference (event)
  "Point mode: put the cell or range dragged at EVENT into the formula."
  (let* ((start (office-reader-grid--event-cell event))
         (fb (office-reader-grid-formula-buffer))
         (at (with-current-buffer fb (point)))
         (end at))
    (when start
      (cl-flet ((put-ref (cell)
                  (let ((ref (office-reader-grid-range-string
                              (min (car start) (car cell)) (min (cdr start) (cdr cell))
                              (max (car start) (car cell)) (max (cdr start) (cdr cell)))))
                    (with-current-buffer fb
                      (delete-region at end)
                      (goto-char at)
                      (insert ref)
                      (setq end (point))))))
        (put-ref start)
        (office-reader-grid--track
         (lambda (ev) (when-let* ((cell (office-reader-grid--event-cell ev))) (put-ref cell)))))
      (when-let* ((win (get-buffer-window fb)))
        (select-window win)
        (set-window-point win end)))))

(defun office-reader-grid--formula-wants-reference-p ()
  "Non-nil when a click should insert a reference into the edited formula."
  (and office-reader-grid--edit
       (with-current-buffer (office-reader-grid-formula-buffer)
         (and (string-prefix-p "=" (buffer-string))
              (> (point) 1)
              (memq (char-before) '(?= ?+ ?- ?* ?/ ?^ ?& ?\( ?, ?: ?< ?> ?\;))))))

(defun office-reader-grid-mouse-down (event)
  "Select the cell under EVENT; drag selects a range, the fill handle fills.
A drag from a row border resizes the row, a drag from a chart moves it."
  (interactive "e")
  (let ((win (posn-window (event-start event))))
    (when (window-live-p win)
      (select-window win)))
  (cond
   ((office-reader-grid--formula-wants-reference-p)
    (office-reader-grid--insert-reference event))
   ((office-reader-grid--event-prop event 'office-reader-grid-fill-handle)
    (office-reader-grid--fill-drag))
   ((and (not buffer-read-only)
         (office-reader-grid--event-prop event 'office-reader-grid-filter)
         (office-reader-grid--event-cell event))
    (office-reader-grid-filter-open (cdr (office-reader-grid--event-cell event))))
   ((office-reader-grid--event-prop event 'office-reader-grid-row-border)
    (office-reader-grid--row-resize-drag event))
   ((and (not buffer-read-only)
         (office-reader-grid--event-prop event 'office-reader-grid-outline-toggle))
    (pcase-let ((`(,row . ,level)
                 (office-reader-grid--event-prop event 'office-reader-grid-outline-toggle)))
      (office-reader-grid-outline-toggle row level)))
   ((and (not buffer-read-only)
         (office-reader-grid--event-prop event 'office-reader-grid-chart-handle))
    (office-reader-grid-props-resize-range-drag))
   ((and (office-reader-grid--event-prop event 'office-reader-grid-chart)
         (office-reader-grid--event-cell event))
    (office-reader-grid--chart-drag event))
   ((office-reader-grid--event-row event)
    (office-reader-grid--header-drag event 'row))
   ((office-reader-grid--event-cell event)
    (when office-reader-grid--edit
      (office-reader-grid--commit nil))
    (pcase-let ((`(,r . ,c) (office-reader-grid--event-cell event)))
      (office-reader-grid--select-cell r c)
      (office-reader-grid--track
       (lambda (ev)
         (when-let* ((cell (office-reader-grid--event-cell ev)))
           (office-reader-grid--select-cell (car cell) (cdr cell) t))))))))

(defun office-reader-grid-mouse-extend (event)
  "Extend the selection from the active cell to the cell under EVENT."
  (interactive "e")
  (when-let* ((cell (office-reader-grid--event-cell event)))
    (office-reader-grid--select-cell (car cell) (cdr cell) t)))

(defun office-reader-grid-mouse-edit (event)
  "Edit the cell double-clicked at EVENT."
  (interactive "e")
  (when-let* ((cell (office-reader-grid--event-cell event)))
    (unless (equal cell (office-reader-grid-active))
      (office-reader-grid--select-cell (car cell) (cdr cell)))
    (if buffer-read-only
        (message "Read-only workbook; press C-x C-q to edit")
      (office-reader-grid-edit-cell))))

(defun office-reader-grid--fill-drag ()
  "Drag the fill handle and fill the cells it covers on release."
  (let* ((source (office-reader-grid--last-range))
         (target nil))
    (office-reader-grid--track
     (lambda (ev) (when-let* ((cell (office-reader-grid--event-cell ev))) (setq target cell))))
    (when target
      (office-reader-grid-fill-to (car target) (cdr target) source))))

(defun office-reader-grid-fill-to (row col &optional source)
  "Fill from SOURCE (default the selection) towards ROW, COL like the fill handle."
  (office-reader--require-editing)
  (pcase-let* ((`(,r0 ,c0 ,r1 ,c1) (or source (office-reader-grid--last-range)))
               (`(,t0 ,u0 ,t1 ,u1)
                (cond ((> row r1) (list r0 c0 row c1))
                      ((< row r0) (list row c0 r1 c1))
                      ((> col c1) (list r0 c0 r1 col))
                      ((< col c0) (list r0 col r1 c1))
                      (t nil))))
    (when t0
      (office-reader-grid--mutate "edit.autoFill"
                                  (list :source (office-reader-grid-range-string r0 c0 r1 c1)
                                        :target (office-reader-grid-range-string t0 u0 t1 u1)))
      (office-reader-grid--select (office-reader-grid-range-string t0 u0 t1 u1)))))

(defun office-reader-grid--header-drag (event axis)
  "Select whole rows or columns (AXIS) from EVENT, extending while dragging."
  (let* ((get (if (eq axis 'row)
                  #'office-reader-grid--event-row
                (lambda (ev) (office-reader-grid--event-prop ev 'office-reader-grid-col))))
         (start (funcall get event))
         (extend (memq 'shift (event-modifiers event))))
    (cl-flet ((sel (a b)
                (if (eq axis 'row)
                    (office-reader-grid--select (format "%d:%d" (1+ (min a b)) (1+ (max a b)))
                                                (office-reader-grid-a1 a (office-reader-grid--left)))
                  (office-reader-grid--select (format "%s:%s"
                                                      (office-reader-grid-column-name (min a b))
                                                      (office-reader-grid-column-name (max a b)))
                                              (office-reader-grid-a1 (office-reader-grid--top) a)))))
      (when office-reader-grid--edit
        (office-reader-grid--commit nil))
      (when extend
        (pcase-let ((`(,ar . ,ac) (office-reader-grid-active)))
          (setq start (if (eq axis 'row) ar ac))))
      (sel start (funcall get event))
      (office-reader-grid--track
       (lambda (ev) (when-let* ((cur (funcall get ev))) (sel start cur)))))))

(defun office-reader-grid-header-mouse-down (event)
  "Column header click at EVENT: select, drag to extend, border drag resizes.
Shift-drag of a selected column moves the selected columns."
  (interactive "e")
  (let ((win (posn-window (event-start event))))
    (when (window-live-p win) (select-window win)))
  (cond
   ((office-reader-grid--event-prop event 'office-reader-grid-col-border)
    (office-reader-grid--resize-drag event))
   ((office-reader-grid--event-prop event 'office-reader-grid-outline-level)
    (unless buffer-read-only
      (office-reader-grid-outline-level
       (office-reader-grid--event-prop event 'office-reader-grid-outline-level))))
   ((office-reader-grid--event-prop event 'office-reader-grid-corner)
    (office-reader-grid-select-all))
   ((and (memq 'shift (event-modifiers event))
         (not buffer-read-only)
         (office-reader-grid--header-col-selected-p event))
    (office-reader-grid--column-move-drag event (office-reader-grid--selected-columns)))
   ((office-reader-grid--event-prop event 'office-reader-grid-col)
    (office-reader-grid--header-drag event 'col))))

(defun office-reader-grid--header-col-selected-p (event)
  "Non-nil when EVENT is on the header of a column of the selected whole columns."
  (let ((col (office-reader-grid--event-prop event 'office-reader-grid-col))
        (cols (office-reader-grid--selected-columns)))
    (and col cols (<= (car cols) col (cdr cols)))))

(defun office-reader-grid-select-all ()
  "Select every cell of the sheet."
  (interactive)
  (office-reader-grid--in-grid
    (office-reader-grid--select (format "A1:%s" (office-reader-grid-a1 (1- office-reader-grid-max-rows)
                                                                       (1- office-reader-grid-max-cols)))
                                "A1")))

(defun office-reader-grid--resize-drag (event)
  "Resize the column whose header border is dragged from EVENT."
  (let* ((col (office-reader-grid--event-prop event 'office-reader-grid-col-border))
         (x0 (car (posn-x-y (event-start event))))
         (release (office-reader-grid--track #'ignore)))
    (when release
      (office-reader-grid-resize-column col (- (car (posn-x-y (event-end release))) x0)))))

(defun office-reader-grid-resize-column (col pixels)
  "Widen column COL by PIXELS of screen (negative narrows)."
  (office-reader--require-editing)
  (let* ((chars (round pixels (max 1 (frame-char-width))))
         (old (gethash col office-reader-grid--widths 64))
         (new (max 0 (round (+ old (/ (* chars office-reader-grid-pixels-per-char)
                                      office-reader-grid--zoom))))))
    (unless (= old new)
      (office-reader-grid--mutate "home.columnWidth"
                                  (list :cols (format "%s:%s" (office-reader-grid-column-name col)
                                                      (office-reader-grid-column-name col))
                                        :width new)))))

(defun office-reader-grid--row-resize-drag (event)
  "Resize the row whose header border is dragged from EVENT."
  (let* ((row (office-reader-grid--event-prop event 'office-reader-grid-row-border))
         (y0 (cdr (posn-x-y (event-start event))))
         (release (office-reader-grid--track #'ignore)))
    (when release
      (office-reader-grid-resize-row row (- (cdr (posn-x-y (event-end release))) y0)))))

(defun office-reader-grid-resize-row (row pixels)
  "Make ROW taller by PIXELS of screen (negative shortens), a line at a time."
  (office-reader--require-editing)
  (let* ((lines (round pixels (max 1 (default-line-height))))
         (old (gethash row (office-reader-grid-layout-row-px office-reader-grid--layout)
                       office-reader-grid-row-pixels))
         (new (max 0 (+ old (* lines office-reader-grid-row-pixels)))))
    (unless (= old new)
      (office-reader-grid--mutate "home.rowHeight"
                                  (list :rows (format "%d:%d" (1+ row) (1+ row)) :height new)))))

(defun office-reader-grid--chart-drag (event)
  "Select the chart and the cell under EVENT; dragged to another cell it moves there."
  (let ((index (office-reader-grid--event-prop event 'office-reader-grid-chart))
        (from (office-reader-grid--event-cell event)))
    (when office-reader-grid--edit
      (office-reader-grid--commit nil))
    (office-reader-grid--select-cell (car from) (cdr from))
    (office-reader-grid-select-chart index)
    (when-let* (((not buffer-read-only))
                (release (office-reader-grid--track #'ignore))
                (to (office-reader-grid--event-cell release)))
      (unless (equal from to)
        (office-reader-grid-move-chart index (- (car to) (car from)) (- (cdr to) (cdr from)))
        (office-reader-grid-select-chart index)))))

(defun office-reader-grid-move-chart (index drow dcol)
  "Move the active sheet's chart INDEX by DROW rows and DCOL columns."
  (office-reader--require-editing)
  (let* ((chart (nth index (office-reader-grid-dyn-charts (office-reader-grid--doc)
                                                          office-reader-grid--sheet)))
         (at (office-reader-grid-a1 (max 0 (+ (aref chart 3) drow))
                                    (max 0 (+ (aref chart 4) dcol)))))
    (office-reader-grid--mutate "object.move" (list :kind "chart" :id (aref chart 0) :at at))))

(defun office-reader-grid-mouse-move-range (event)
  "Move the selected range to where EVENT's drag is released (Meta-drag).
The drag starts inside the selection; the selection follows its cells."
  (interactive "e")
  (let ((win (posn-window (event-start event))))
    (when (window-live-p win) (select-window win)))
  (office-reader--require-editing)
  (pcase-let* ((from (office-reader-grid--event-cell event))
               (`(,r0 ,c0 ,r1 ,c1) (office-reader-grid--last-range)))
    (unless (and from (office-reader-grid--in-selection-p (car from) (cdr from)))
      (user-error "Start the drag inside the selection"))
    (when-let* ((release (office-reader-grid--track #'ignore))
                (to (office-reader-grid--event-cell release)))
      (let ((dr (- (car to) (car from)))
            (dc (- (cdr to) (cdr from))))
        (unless (and (= dr 0) (= dc 0))
          (let ((nr0 (+ r0 dr)) (nc0 (+ c0 dc)))
            (when (or (< nr0 0) (< nc0 0))
              (user-error "Cannot move the range off the sheet"))
            (office-reader-grid--mutate "range.move"
                                        (list :range (office-reader-grid-range-string r0 c0 r1 c1)
                                              :to (office-reader-grid-a1 nr0 nc0)))))))))

(defun office-reader-grid--column-move-drag (event cols)
  "Move the selected columns COLS ((FIRST . LAST)) to where EVENT's drag ends."
  (let ((from (office-reader-grid--event-prop event 'office-reader-grid-col)))
    (when-let* ((release (office-reader-grid--track #'ignore))
                (to (office-reader-grid--event-prop release 'office-reader-grid-col)))
      (unless (= from to)
        (let* ((shift (- to from))
               (first (car cols))
               (last (cdr cols))
               (before (if (> shift 0) (+ last shift 1) (+ first shift))))
          (when (< before 0)
            (user-error "Cannot move the columns off the sheet"))
          (office-reader-grid--mutate "sheet.moveColumns"
                                      (list :cols (format "%s:%s" (office-reader-grid-column-name first)
                                                          (office-reader-grid-column-name last))
                                            :before before))
          (let ((nfirst (+ first shift)) (nlast (+ last shift)))
            (office-reader-grid--select (format "%s:%s" (office-reader-grid-column-name nfirst)
                                                (office-reader-grid-column-name nlast))
                                        (office-reader-grid-a1 (office-reader-grid--top) nfirst))))))))

(defun office-reader-grid--selected-columns ()
  "(FIRST . LAST) when the selection is whole columns, else nil."
  (pcase (office-reader-grid--last-range)
    (`(0 ,c0 ,r1 ,c1) (and (= r1 (1- office-reader-grid-max-rows)) (cons c0 c1)))))

(defun office-reader-grid-mouse-wheel (event)
  "Scroll the grid for wheel EVENT (Shift scrolls sideways)."
  (interactive "e")
  (let* ((type (event-basic-type event))
         (shift (memq 'shift (event-modifiers event)))
         (n office-reader-grid-wheel-rows))
    (with-current-buffer (window-buffer (posn-window (event-start event)))
      (pcase type
        ('wheel-down (if shift (office-reader-grid-scroll 0 1) (office-reader-grid-scroll n 0)))
        ('wheel-up (if shift (office-reader-grid-scroll 0 -1) (office-reader-grid-scroll (- n) 0)))
        ('wheel-right (office-reader-grid-scroll 0 1))
        ('wheel-left (office-reader-grid-scroll 0 -1))))))

(defun office-reader-grid-tab-mouse (event)
  "Sheet tab click at EVENT: activate the sheet or insert a new one."
  (interactive "e")
  (with-current-buffer (window-buffer (posn-window (event-start event)))
    (cond ((office-reader-grid--event-prop event 'office-reader-grid-new-sheet)
           (office-reader-grid--in-grid
             (office-reader--require-editing)
             (office-reader-grid--mutate "home.insertSheet")))
          ((office-reader-grid--event-prop event 'office-reader-grid-sheet)
           (office-reader-grid-activate-sheet
            (office-reader-grid--event-prop event 'office-reader-grid-sheet))))))

(defun office-reader-grid--tab-at (posn)
  "Sheet index of the tab under POSN, a tab-line position, or nil."
  (when-let* ((str (posn-string posn)))
    (get-text-property (cdr str) 'office-reader-grid-sheet (car str))))

(defun office-reader-grid-move-sheet (from to copy)
  "Move the sheet FROM (an index) to index TO, or put a copy there when COPY."
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (office-reader-grid--mutate "sheet.move" (list :sheet from :to to :copy (if copy t :false)))))

(defun office-reader-grid-outline-toggle (row level)
  "Collapse or expand the outline group of LEVEL summarised by the 0-based ROW."
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (let* ((outline (plist-get (office-reader-grid--outline office-reader--doc
                                                            office-reader-grid--sheet)
                               :rows))
           (group (seq-find (lambda (g) (and (= (plist-get g :level) level)
                                             (plist-get g :hasSummary)
                                             (= (plist-get g :summary) row)))
                            (append (plist-get outline :groups) nil))))
      (unless group
        (user-error "No outline group is summarised by row %d" (1+ row)))
      (office-reader-grid--mutate (if (eq (plist-get group :collapsed) t)
                                      "data.showDetail" "data.hideDetail")
                                  (list :rows (number-to-string (1+ row)) :level level)))))

(defun office-reader-grid-outline-level (level)
  "Show the outline down to LEVEL only (1 shows just the top-level summaries)."
  (office-reader-grid--in-grid
    (office-reader--require-editing)
    (office-reader-grid--mutate "data.showLevels" (list :rows level))))

(defun office-reader-grid-tab-drag (event)
  "Drag of a sheet tab at EVENT: dropped on another tab it moves there (Ctrl copies)."
  (interactive "e")
  (with-current-buffer (window-buffer (posn-window (event-start event)))
    (let ((from (office-reader-grid--tab-at (event-start event)))
          (to (office-reader-grid--tab-at (event-end event))))
      (cond ((or (null from) (null to)) nil)
            ((= from to) (office-reader-grid-activate-sheet from))
            (t (office-reader-grid-move-sheet from to (memq 'control (event-modifiers event))))))))

(defun office-reader-grid-tab-wheel (event)
  "Wheel over the sheet tabs at EVENT: next or previous sheet."
  (interactive "e")
  (with-current-buffer (window-buffer (posn-window (event-start event)))
    (office-reader-grid--call (if (eq (event-basic-type event) 'wheel-down)
                                  "sheet.next" "sheet.previous"))
    (office-reader-grid-redraw)))

;;;; Context menus

(defun office-reader-grid--context-target ()
  "Context target of the selection: `range' or `cell'."
  (if (office-reader-grid--multi-p) 'range 'cell))

(defun office-reader-grid-context-keymap (targets)
  "Menu keymap of the commands offered on right-click of TARGETS."
  (let ((seen (make-hash-table :test #'equal))
        (items nil))
    (dolist (target targets)
      (let ((group nil))
        (dolist (entry (office-reader-commands-context-entries 'grid target))
          (unless (gethash (plist-get entry :id) seen)
            (puthash (plist-get entry :id) t seen)
            (push (vector (plist-get entry :label) (plist-get entry :command)
                          :active `(office-reader-commands--offered-p ',(plist-get entry :mode)))
                  group)))
        (when group
          (when items (push "---" items))
          (setq items (append (nreverse group) items)))))
    (easy-menu-create-menu "Grid" (nreverse items))))

(defun office-reader-grid--in-selection-p (row col)
  "Non-nil when ROW, COL is inside the selection."
  (cl-some (lambda (r) (and (<= (nth 0 r) row (nth 2 r)) (<= (nth 1 r) col (nth 3 r))))
           (office-reader-grid--selected-ranges)))

(defun office-reader-grid--formula-bar-event-p (event)
  "Non-nil when EVENT happened in the formula bar window."
  (let ((win (posn-window (event-start event))))
    (and (window-live-p win)
         (eq (window-buffer win) office-reader-grid--formula-buffer))))

(defun office-reader-grid--range-object-targets (row col)
  "Targets `table' and `pivot' for the engine objects over ROW, COL of this sheet."
  (let ((sheet-name (office-reader-grid--sheet-name)))
    (cl-flet ((inside-p (range)
             (pcase (office-reader-grid-parse-range range)
               (`(,r0 ,c0 ,r1 ,c1) (and (<= r0 row r1) (<= c0 col c1))))))
      (append
       (when (cl-some (lambda (sheet)
                        (and (equal (plist-get sheet :name) sheet-name)
                             (cl-some (lambda (table) (inside-p (plist-get table :range)))
                                      (plist-get sheet :tables))))
                      (plist-get (office-reader-grid--call "document.inspect") :sheets))
         '(table))
       (when (cl-some (lambda (pivot)
                        (and (equal (plist-get pivot :sheet) sheet-name)
                             (inside-p (plist-get pivot :range))))
                      (office-reader-grid--call "pivot.list"))
         '(pivot))))))

(defun office-reader-grid--event-targets (event)
  "Context targets of the object at EVENT, selecting it as Excel does."
  (let ((area (posn-area (event-start event))))
    (cond
     ((eq area 'tab-line)
      (when-let* ((sheet (office-reader-grid--event-prop event 'office-reader-grid-sheet)))
        (office-reader-grid-activate-sheet sheet))
      '(sheet-tab))
     ((eq area 'header-line)
      (cond ((office-reader-grid--event-prop event 'office-reader-grid-corner)
             (office-reader-grid-select-all)
             '(corner))
            ((when-let* ((col (office-reader-grid--event-prop event 'office-reader-grid-col)))
               (unless (office-reader-grid--in-selection-p (office-reader-grid--top) col)
                 (office-reader-grid--select (format "%s:%s" (office-reader-grid-column-name col)
                                                     (office-reader-grid-column-name col))))
               '(column-header)))))
     ((office-reader-grid--formula-bar-event-p event) '(formula-bar))
     ((office-reader-grid--event-prop event 'office-reader-grid-chart) '(chart))
     ((office-reader-grid--event-prop event 'office-reader-grid-fill-handle) '(fill-handle range))
     ((office-reader-grid--event-row event)
      (let ((row (office-reader-grid--event-row event)))
        (unless (office-reader-grid--in-selection-p row (office-reader-grid--left))
          (office-reader-grid--select (format "%d:%d" (1+ row) (1+ row)))))
      '(row-header))
     ((office-reader-grid--event-cell event)
      (pcase-let ((`(,r . ,c) (office-reader-grid--event-cell event)))
        (unless (office-reader-grid--in-selection-p r c)
          (office-reader-grid--select-cell r c))
        (append (list (office-reader-grid--context-target))
                (office-reader-grid--range-object-targets r c)
                (when (office-reader-grid--event-prop event 'office-reader-grid-filter) '(filter-button))
                (when (office-reader-grid--event-prop event 'office-reader-grid-hyperlink) '(hyperlink))
                (when (office-reader-grid--event-prop event 'office-reader-grid-comment) '(comment)))))
     (t (list (office-reader-grid--context-target))))))

(defun office-reader-grid-context-menu (&optional event)
  "Pop up the context menu for the object at EVENT, or for the selection."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader-grid--in-grid
    (let* ((targets (if event
                        (office-reader-grid--event-targets event)
                      (list (office-reader-grid--context-target))))
           (where (or event
                      (let* ((win (or (office-reader-grid--window) (selected-window)))
                             (posn (posn-at-point (point) win))
                             (xy (or (and posn (posn-x-y posn)) '(0 . 0))))
                        (list (list (car xy) (cdr xy)) win)))))
      (popup-menu (office-reader-grid-context-keymap targets) where))))

;;;; Keymaps

(defvar-keymap office-reader-grid-mode-map
  :doc "User bindings for spreadsheet view mode; they win over generated keys.")

(defvar-keymap office-reader-grid-edit-map
  :doc "User bindings for spreadsheet edit mode; they win over generated keys.")

(defvar-keymap office-reader-grid--common-map
  :doc "Mouse and scrolling bindings of the grid in both modes."
  "<down-mouse-1>" #'office-reader-grid-mouse-down
  "<mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "M-<down-mouse-1>" #'office-reader-grid-mouse-move-range
  "M-<mouse-1>" #'ignore
  "M-<drag-mouse-1>" #'ignore
  "S-<down-mouse-1>" #'office-reader-grid-mouse-extend
  "S-<mouse-1>" #'ignore
  "<double-down-mouse-1>" #'ignore
  "<double-mouse-1>" #'office-reader-grid-mouse-edit
  "<triple-down-mouse-1>" #'ignore
  "<triple-mouse-1>" #'ignore
  "<down-mouse-3>" #'office-reader-grid-context-menu
  "<mouse-3>" #'ignore
  "<wheel-down>" #'office-reader-grid-mouse-wheel
  "<wheel-up>" #'office-reader-grid-mouse-wheel
  "<wheel-left>" #'office-reader-grid-mouse-wheel
  "<wheel-right>" #'office-reader-grid-mouse-wheel
  "S-<wheel-down>" #'office-reader-grid-mouse-wheel
  "S-<wheel-up>" #'office-reader-grid-mouse-wheel
  "<header-line> <down-mouse-1>" #'office-reader-grid-header-mouse-down
  "<header-line> S-<down-mouse-1>" #'office-reader-grid-header-mouse-down
  "<header-line> <mouse-1>" #'ignore
  "<header-line> <drag-mouse-1>" #'ignore
  "<header-line> <down-mouse-3>" #'office-reader-grid-context-menu
  "<header-line> <mouse-3>" #'ignore
  "<header-line> <wheel-down>" #'office-reader-grid-mouse-wheel
  "<header-line> <wheel-up>" #'office-reader-grid-mouse-wheel
  "<tab-line> <mouse-1>" #'office-reader-grid-tab-mouse
  "<tab-line> <drag-mouse-1>" #'office-reader-grid-tab-drag
  "<tab-line> C-<drag-mouse-1>" #'office-reader-grid-tab-drag
  "<tab-line> <down-mouse-3>" #'office-reader-grid-context-menu
  "<tab-line> <mouse-3>" #'ignore
  "<tab-line> <wheel-down>" #'office-reader-grid-tab-wheel
  "<tab-line> <wheel-up>" #'office-reader-grid-tab-wheel)

(defvar-keymap office-reader-grid--view-internal-map
  :doc "Grid bindings of view mode below the user map."
  :parent office-reader-grid--common-map
  "<remap> <self-insert-command>" #'office-reader-grid-view-self-insert)

(defvar-keymap office-reader-grid--edit-internal-map
  :doc "Grid bindings of edit mode below the user map."
  :parent office-reader-grid--common-map
  "<remap> <self-insert-command>" #'office-reader-grid-self-insert
  "<remap> <undo>" #'office-reader-grid-undo
  "<remap> <undo-only>" #'office-reader-grid-undo
  "<remap> <advertised-undo>" #'office-reader-grid-undo
  "<remap> <undo-redo>" #'office-reader-grid-redo
  "<remap> <undo-fu-only-undo>" #'office-reader-grid-undo
  "<remap> <undo-fu-only-redo>" #'office-reader-grid-redo
  "<remap> <undo-tree-undo>" #'office-reader-grid-undo
  "<remap> <undo-tree-redo>" #'office-reader-grid-redo
  "<remap> <evil-undo>" #'office-reader-grid-undo
  "<remap> <evil-redo>" #'office-reader-grid-redo
  "<remap> <vundo>" #'office-reader-grid-undo-history
  "<remap> <office-reader-undo>" #'office-reader-grid-undo
  "<remap> <office-reader-redo>" #'office-reader-grid-redo
  "<remap> <office-reader-undo-history>" #'office-reader-grid-undo-history
  "<remap> <office-reader-self-insert>" #'office-reader-grid-self-insert
  "<remap> <office-reader-yank>" #'office-reader-grid/edit.paste
  "<remap> <office-reader-copy>" #'office-reader-grid/edit.copy
  "<remap> <office-reader-newline>" #'office-reader-grid-cell-commit-down
  "<remap> <office-reader-delete-backward>" #'office-reader-grid-cell-clear-and-edit
  "<remap> <office-reader-delete-forward>" #'office-reader-grid/edit.clearContents
  "<remap> <office-reader-caret-forward-char>" #'office-reader-grid-cell-right
  "<remap> <office-reader-caret-backward-char>" #'office-reader-grid-cell-left
  "<remap> <office-reader-caret-next-line>" #'office-reader-grid-cell-down
  "<remap> <office-reader-caret-previous-line>" #'office-reader-grid-cell-up
  "<remap> <office-reader-caret-line-start>" #'office-reader-grid-cell-row-start
  "<remap> <office-reader-caret-line-end>" #'office-reader-grid-cell-row-end)

;;;; Engine overrides and parameters

(defun office-reader-grid--read-color (prompt)
  "Read a colour with PROMPT as \"#RRGGBB\"."
  (let ((name (read-color prompt)))
    (if (string-prefix-p "#" name)
        (substring name 0 (min 7 (length name)))
      (apply #'color-rgb-to-hex (append (color-name-to-rgb name) '(2))))))

(defun office-reader-grid--params-status-bar ()
  "Parameters of Customize Status Bar: the aggregates picked from the current ones."
  (let* ((current (office-reader-grid--call "view.statusBar"))
         (labels (mapcar (lambda (a) (cons (nth 1 a) (car a))) office-reader-grid--aggregates))
         (picked (completing-read-multiple
                  "Statistics (comma separated): " (mapcar #'car labels) nil t
                  (mapconcat #'car
                             (cl-remove-if-not (lambda (l) (plist-get current (cdr l))) labels)
                             ","))))
    (setq office-reader-grid--status-flags nil)
    (cl-loop for (label . flag) in labels
             append (list flag (if (member label picked) t :false)))))

(defun office-reader-grid--params-find ()
  "Parameters of Find."
  (let ((what (read-string (if current-prefix-arg "Find all: " "Find: ")
                           nil nil office-reader-grid--last-find)))
    (setq office-reader-grid--last-find what)
    (append (list :what what) (and current-prefix-arg (list :all t)))))

(defun office-reader-grid-find-all ()
  "Find every cell holding the text asked for and list the hits in a pane."
  (interactive)
  (let ((current-prefix-arg '(4)))
    (office-reader-run-command "edit.find")))

(setf (alist-get 'grid office-reader-engine-overrides)
      '(("file.new" . office-reader-grid-new-workbook)
        ("file.open" . find-file)
        ("file.save" . office-reader-save)
        ("file.saveAs" . office-reader-write-file)
        ("file.close" . kill-current-buffer)
        ("file.exportCsv" . office-reader-grid-export)
        ("edit.undo" . office-reader-grid-undo)
        ("edit.redo" . office-reader-grid-redo)
        ("history.list" . office-reader-grid-undo-history)
        ("edit.beginEdit" . office-reader-grid-edit-cell)
        ("range.fill" . office-reader-grid-fill-selection)))

(setf (alist-get 'grid office-reader-engine-params)
      `(("edit.paste" . ,(lambda () (list :text (current-kill 0))))
        ("edit.goTo" . ,(lambda () (list :reference (office-reader-grid-name-box-read))))
        ("edit.find" . office-reader-grid--params-find)
        ("view.statusBar" . office-reader-grid--params-status-bar)
        ("edit.replace" . ,(lambda ()
                             (let ((what (read-string "Replace: " nil nil office-reader-grid--last-find)))
                               (list :what what :with (read-string (format "Replace %s with: " what))
                                     :all t))))
        ("edit.goToSpecial" . ,(lambda ()
                                 (list :kind (completing-read
                                              "Go to special: "
                                              '("blanks" "constants" "formulas" "comments" "lastCell"
                                                "currentRegion" "visible" "conditionalFormats"
                                                "dataValidation" "errors" "numbers" "text")
                                              nil t))))
        ("edit.pasteSpecial" . ,(lambda ()
                                  (list :what (completing-read
                                               "Paste: " '("all" "formulas" "values" "formats" "comments"
                                                           "validation" "allExceptBorders" "columnWidths"
                                                           "formulasAndNumberFormats"
                                                           "valuesAndNumberFormats")
                                               nil t))))
        ("sheet.activate" . ,(lambda () (list :sheet (office-reader-grid--read-sheet "Sheet: "))))
        ("sheet.rename" . ,(lambda () (list :name (read-string "Sheet name: "
                                                               (office-reader-grid--sheet-name)))))
        ("sheet.tabColor" . ,(lambda () (list :color (office-reader-grid--read-color "Tab colour: "))))
        ("home.fontColor" . ,(lambda () (list :color (office-reader-grid--read-color "Font colour: "))))
        ("home.fillColor" . ,(lambda () (list :color (office-reader-grid--read-color "Fill colour: "))))
        ("home.fontName" . ,(lambda () (list :name (read-string "Font: " "Calibri"))))
        ("home.fontSize" . ,(lambda () (list :size (read-number "Font size: " 11))))
        ("home.numberFormat" . ,(lambda ()
                                  (list :format (completing-read
                                                 "Number format: "
                                                 '("General" "Number" "Currency" "Accounting"
                                                   "Short Date" "Long Date" "Time" "Percentage"
                                                   "Fraction" "Scientific" "Text")))))
        ("home.borders" . ,(lambda ()
                             (list :preset (completing-read
                                            "Borders: " '("bottom" "top" "left" "right" "none" "all"
                                                          "outside" "thickOutside" "thickBottom"
                                                          "doubleBottom" "topBottom" "inside")
                                            nil t))))
        ("home.columnWidth" . ,(lambda () (list :chars (read-number "Column width (characters): " 8.43))))
        ("home.rowHeight" . ,(lambda () (list :points (read-number "Row height (points): " 15))))
        ("home.insertCells" . ,(lambda () (list :shift (completing-read "Shift cells: "
                                                                        '("down" "right" "row" "column")
                                                                        nil t))))
        ("home.deleteCells" . ,(lambda () (list :shift (completing-read "Shift cells: "
                                                                        '("up" "left" "row" "column")
                                                                        nil t))))
        ("file.exportHtml" . ,(lambda () (list :path (expand-file-name (read-file-name "Export HTML to: ")))))
        ("file.exportPdf" . ,(lambda () (list :path (expand-file-name (read-file-name "Export PDF to: ")))))
        ("view.zoom" . ,(lambda () (list :percent (read-number "Zoom %: " 100))))))

;;;; Mode

(defun office-reader-grid--reset ()
  "Forget per-document view state."
  (setq office-reader-grid--sheet 0
        office-reader-grid--scroll nil
        office-reader-grid--frozen nil
        office-reader-grid--widths (make-hash-table)
        office-reader-grid--layout nil
        office-reader-grid--edit nil
        office-reader-grid--charts nil
        office-reader-grid--trace nil
        office-reader-grid--status-flags nil
        office-reader-grid--mark-active nil))

(defun office-reader-grid--load ()
  "Open the visited file and draw it."
  (let ((file (buffer-file-name)))
    (unless (and file (file-exists-p file))
      (user-error "Buffer is not visiting an existing file"))
    (setq office-reader--doc (office-reader--open-file (file-truename file)))
    (office-reader-grid--reset)
    (let ((inhibit-read-only t))
      (with-silent-modifications
        (erase-buffer)
        (set-buffer-multibyte t)))
    (setq buffer-read-only t)
    (set-buffer-modified-p nil)
    (office-reader--install-keymap)
    (office-reader-grid-redraw)))

(defun office-reader-grid--revert (_ignore-auto noconfirm)
  "Reload the workbook from disk."
  (when (and (office-reader--confirm-revert noconfirm)
             (or (not office-reader-grid--edit)
                 noninteractive
                 (yes-or-no-p "Discard uncommitted cell edit and revert? ")))
    (when office-reader-grid--edit
      (office-reader-grid--end-edit))
    (cl-incf office-reader--save-gen)
    (office-reader-grid--load)))

(defun office-reader-grid--sync-read-only ()
  "After `read-only-mode': keymaps, edits and display follow the state."
  (when office-reader--doc
    (when (and (not buffer-read-only)
               (not (office-reader-backend-editable-p 'grid office-reader--doc)))
      (setq buffer-read-only t)
      (message "This workbook format is read-only; save a copy as .xlsx to edit"))
    (when (and buffer-read-only office-reader-grid--edit)
      (office-reader-grid--end-edit))
    (setq office-reader-grid--mark-active nil)
    (office-reader--install-keymap)
    (force-mode-line-update)))

(defun office-reader-grid--window-size-change (win)
  "Redraw when WIN, showing the grid, changed size."
  (when (and (window-live-p win) office-reader--doc
             (not (equal office-reader-grid--size
                         (cons (window-body-height win) (window-max-chars-per-line win)))))
    (office-reader-grid-redraw)))

(defun office-reader-grid--window-buffer-change (win)
  "Show the formula bar above WIN when it starts showing the grid."
  (when (and (window-live-p win) office-reader--doc office-reader-grid-formula-bar)
    (office-reader-grid--formula-window t)
    (office-reader-grid--window-size-change win)))

(defun office-reader-grid--prune-formula-windows (frame-or-window)
  "Delete formula bar windows whose grid is no longer shown in their frame.
FRAME-OR-WINDOW is the frame, or a window of it when the hook runs
through a buffer-local `window-buffer-change-functions'."
  (let ((frame (if (windowp frame-or-window) (window-frame frame-or-window) frame-or-window)))
    (office-reader-grid--prune-frame frame)))

(defun office-reader-grid--prune-frame (frame)
  "Delete FRAME's formula bar windows whose grid is no longer shown there."
  (dolist (win (window-list frame 'no-minibuf))
    (when (window-parameter win 'office-reader-grid-formula)
      (let ((grid (buffer-local-value 'office-reader-grid--source (window-buffer win))))
        (unless (and (buffer-live-p grid) (get-buffer-window grid frame))
          (when (and (window-live-p win) (window-deletable-p win))
            (delete-window win)))))))

(defun office-reader-grid--kill ()
  "Kill the formula bar and the panes with their grid."
  (office-reader-grid-panes-kill (current-buffer))
  (when (buffer-live-p office-reader-grid--formula-buffer)
    (kill-buffer office-reader-grid--formula-buffer)))

(defun office-reader-grid--imenu-index ()
  "Imenu index: the sheets."
  (let ((i -1))
    (mapcar (lambda (s) (cons (aref s 0) (setq i (1+ i))))
            (office-reader-grid-dyn-sheets (office-reader-grid--doc)))))

(defun office-reader-grid--imenu-goto (_name sheet &rest _)
  "Activate SHEET from Imenu."
  (office-reader-grid-activate-sheet sheet))

;;;###autoload
(define-derived-mode office-reader-grid-mode office-reader-mode "Grid"
  "Major mode for spreadsheets: xlsx, xlsm, csv, tsv (xls, xlsb, ods read-only).
Opens read-only; \\[office-reader-toggle-read-only] edits and \\[save-buffer]
saves through gridcraft.  Keys, menus and context menus come from
command-map/grid.eld; `office-reader-grid-mode-map' and
`office-reader-grid-edit-map' hold user bindings that win over them."
  (remove-hook 'read-only-mode-hook #'office-reader--sync-read-only t)
  (remove-hook 'window-size-change-functions #'office-reader--window-change t)
  (remove-hook 'window-buffer-change-functions #'office-reader--window-change t)
  (remove-hook 'kill-buffer-hook #'office-reader--clear-window-overlays t)
  (add-hook 'read-only-mode-hook #'office-reader-grid--sync-read-only nil t)
  (add-hook 'window-size-change-functions #'office-reader-grid--window-size-change nil t)
  (add-hook 'window-buffer-change-functions #'office-reader-grid--window-buffer-change nil t)
  (add-hook 'kill-buffer-hook #'office-reader-grid--kill nil t)
  (add-hook 'window-buffer-change-functions #'office-reader-grid--prune-formula-windows)
  (setq-local revert-buffer-function #'office-reader-grid--revert)
  (setq-local office-reader-position-function #'office-reader-grid--position)
  (setq-local office-reader-restore-position-function #'office-reader-grid--restore-position)
  (setq-local imenu-create-index-function #'office-reader-grid--imenu-index)
  (setq-local imenu-default-goto-function #'office-reader-grid--imenu-goto)
  (setq-local office-reader-apply-result-function #'office-reader-grid--apply-result)
  (setq-local office-reader-context-target-function #'office-reader-grid--context-target)
  (setq-local office-reader-selection-function #'office-reader-grid--selection-p)
  (setq-local mode-line-position '((:eval (office-reader-grid--mode-line))))
  (setq-local change-major-mode-with-file-name nil)
  (setq-local truncate-lines t)
  (setq-local auto-hscroll-mode nil)
  (setq-local buffer-undo-list t)
  (setq-local display-line-numbers nil)
  (setq-local show-trailing-whitespace nil)
  (setq-local scroll-margin 0)
  (setq-local cursor-type nil)
  (setq office-reader-format 'grid)
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'grid)))
    (setq office-reader--view-map
          (make-composed-keymap (list office-reader-grid-mode-map
                                      office-reader-grid--view-internal-map)
                                view)
          office-reader--edit-map
          (make-composed-keymap (list office-reader-grid-edit-map
                                      office-reader-grid--edit-internal-map)
                                edit)))
  (setq-local header-line-format '(:eval (office-reader-grid--header-line)))
  (setq-local tab-line-format '(:eval (office-reader-grid--tab-line)))
  (office-reader-require-module 'grid)
  (office-reader--install-keymap)
  (when (buffer-file-name)
    (auto-revert-mode 1)
    (office-reader-grid--load)))

(provide 'office-reader-grid)
;;; office-reader-grid.el ends here
