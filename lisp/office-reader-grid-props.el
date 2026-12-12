;;; office-reader-grid-props.el --- Properties pane of the spreadsheet mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A right side window with the properties of what is selected: the cell
;; (number format, font, fill, alignment) or, once a chart is selected, the
;; chart (type, title, legend, axis titles, data labels, gridlines, colours
;; and the data range).  Toggles and choices apply at once, text fields on
;; RET; every change is an engine command, so it is one undo step, and the
;; pane follows the selection.  A selected chart also has its data ranges
;; coloured on the sheet, with a handle at the corner of the values that
;; drags to resize them.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'wid-edit)
(require 'office-reader-core)
(require 'office-reader-params)
(require 'office-reader-dialog)
(require 'office-reader-grid-render)
(require 'office-reader-grid-dialogs)
(require 'office-reader-grid-formula)

(defvar office-reader-grid--sheet)
(defvar office-reader-grid--layout)
(defvar office-reader-grid--selection)
(defvar office-reader-grid-pane-width)
(declare-function office-reader-grid--doc "office-reader-grid")
(declare-function office-reader-grid--fetch-selection "office-reader-grid")
(declare-function office-reader-grid--event-cell "office-reader-grid")
(declare-function office-reader-grid--track "office-reader-grid")
(declare-function office-reader-grid--call "office-reader-grid")
(declare-function office-reader-grid--overlay "office-reader-grid")
(declare-function office-reader-grid--sheet-name "office-reader-grid")
(declare-function office-reader-grid--selection-changed "office-reader-grid")
(declare-function office-reader-grid-active "office-reader-grid")
(declare-function office-reader-grid-active-ref "office-reader-grid")
(declare-function office-reader-grid-dyn-charts "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-chart-detail "office-reader-grid-dyn")

;;;; Selected chart

(defvar-local office-reader-grid--chart-selected nil
  "The selected chart as (INDEX . ACTIVE-REF), or nil.
It ends when the active cell moves off ACTIVE-REF.")

(defun office-reader-grid-chart-selected ()
  "Index of the selected chart of the active sheet, or nil."
  (when (and office-reader-grid--chart-selected
             (equal (cdr office-reader-grid--chart-selected) (office-reader-grid-active-ref)))
    (car office-reader-grid--chart-selected)))

(defun office-reader-grid-select-chart (index)
  "Select chart INDEX of the active sheet."
  (setq office-reader-grid--chart-selected (cons index (office-reader-grid-active-ref)))
  (office-reader-grid--selection-changed))

(defun office-reader-grid-chart-next ()
  "Select the next chart of the sheet, the first after the last, and show it."
  (interactive)
  (let* ((charts (office-reader-grid-dyn-charts (office-reader-grid--doc) office-reader-grid--sheet))
         (count (length charts)))
    (when (zerop count)
      (user-error "No charts on this sheet"))
    (let* ((index (mod (1+ (or (office-reader-grid-chart-selected) -1)) count))
           (chart (nth index charts)))
      (office-reader-grid--call "selection.set"
                                (list :range (office-reader-grid-a1 (aref chart 3) (aref chart 4))))
      (office-reader-grid--fetch-selection)
      (office-reader-grid-select-chart index))))

;;;; Chart data ranges

(defun office-reader-grid-props--range (text)
  "Return (ROW0 COL0 ROW1 COL1) of a series reference TEXT on the active sheet, or nil.
A reference to another sheet or one that is not a plain range gives nil."
  (when text
    (let* ((bang (string-search "!" text))
           (sheet (and bang (string-trim (substring text 0 bang) "'" "'")))
           (ref (string-replace "$" "" (if bang (substring text (1+ bang)) text)))
           (parts (split-string ref ":")))
      (when (and (or (null sheet) (equal sheet (office-reader-grid--sheet-name)))
                 (<= 1 (length parts) 2)
                 (cl-every (lambda (p) (string-match-p "\\`[A-Za-z]+[0-9]+\\'" p)) parts))
        (let ((a (office-reader-grid-parse-a1 (car parts)))
              (b (office-reader-grid-parse-a1 (car (last parts)))))
          (list (min (car a) (car b)) (min (cdr a) (cdr b))
                (max (car a) (car b)) (max (cdr a) (cdr b))))))))

(defun office-reader-grid-props--chart-ranges (detail)
  "Values ranges of the series of chart DETAIL as ((SERIES . RANGE)...)."
  (cl-loop for series in (plist-get detail :series)
           for i from 0
           for range = (office-reader-grid-props--range (plist-get series :values))
           when range collect (cons i range)))

(defun office-reader-grid-props--block (ranges)
  "The bounding block (ROW0 COL0 ROW1 COL1) of RANGES, a list of (SERIES . RANGE)."
  (cl-loop for (_ r0 c0 r1 c1) in ranges
           minimize r0 into a minimize c0 into b maximize r1 into c maximize c1 into d
           finally return (list a b c d)))

(defun office-reader-grid-props--paint (range face)
  "Overlay the visible cells of RANGE (ROW0 COL0 ROW1 COL1) with FACE."
  (pcase-let ((`(,r0 ,c0 ,r1 ,c1) range)
              (layout office-reader-grid--layout))
    (seq-doseq (r (office-reader-grid-layout-rows layout))
      (when (<= r0 r r1)
        (dolist (c (seq-filter (lambda (c) (<= c0 c c1)) (office-reader-grid-layout-cols layout)))
          (when-let* ((bounds (office-reader-grid-layout-cell-bounds layout r c)))
            (office-reader-grid--overlay (car bounds) (cdr bounds) face 14)))))))

(defun office-reader-grid-props-draw-chart-ranges ()
  "Colour the data ranges of the selected chart and give them a resize handle."
  (when-let* ((index (office-reader-grid-chart-selected)))
    (let* ((detail (office-reader--parse-json
                    (office-reader-grid-dyn-chart-detail (office-reader-grid--doc)
                                                         office-reader-grid--sheet index)))
           (ranges (office-reader-grid-props--chart-ranges detail)))
      (dolist (entry ranges)
        (office-reader-grid-props--paint
         (cdr entry) (car (nth (mod (car entry) 6) office-reader-grid-formula--palette))))
      (when ranges
        (pcase-let ((`(,_ ,_ ,r1 ,c1) (office-reader-grid-props--block ranges)))
          (when-let* ((bounds (office-reader-grid-layout-cell-bounds
                               office-reader-grid--layout r1 c1)))
            (office-reader-grid--overlay (1- (cdr bounds)) (cdr bounds)
                                         'office-reader-grid-fill-handle 31
                                         'office-reader-grid-chart-handle index
                                         'help-echo "Drag to resize the chart's data range")))))))

(defun office-reader-grid-props-resize-range-drag ()
  "Drag the chart data-range handle; on release the chart's values come from the new block."
  (let* ((index (office-reader-grid-chart-selected))
         (detail (office-reader--parse-json
                  (office-reader-grid-dyn-chart-detail (office-reader-grid--doc)
                                                       office-reader-grid--sheet index)))
         (block (office-reader-grid-props--block (office-reader-grid-props--chart-ranges detail)))
         (target nil))
    (office-reader-grid--track
     (lambda (ev) (when-let* ((cell (office-reader-grid--event-cell ev))) (setq target cell))))
    (when (and target (not buffer-read-only))
      (office-reader-grid-props-set-values-range
       index (list (nth 0 block) (nth 1 block)
                   (max (nth 0 block) (car target)) (max (nth 1 block) (cdr target)))))))

(defun office-reader-grid-props-set-values-range (index block)
  "Make chart INDEX take its series values from BLOCK (ROW0 COL0 ROW1 COL1)."
  (let ((chart (nth index (office-reader-grid-dyn-charts (office-reader-grid--doc)
                                                         office-reader-grid--sheet))))
    (office-reader-execute
     "chart.setValuesRange"
     (list :chart (aref chart 0)
           :range (format "%s:%s" (office-reader-grid-a1 (nth 0 block) (nth 1 block))
                          (office-reader-grid-a1 (nth 2 block) (nth 3 block)))))))

;;;; The pane

(defconst office-reader-grid-props--chart-schema
  (office-reader-params-parse
   (concat "{type?: column|bar|line|pie|doughnut|area|scatter|radar, title?: string,"
           " legend?: none|bottom|top|left|right, dataLabels?: bool, gridlines?: bool,"
           " xTitle?: string, yTitle?: string, range?: string, categories?: string,"
           " palette?: colorful|monochrome|accent1|accent2|accent3|accent4|accent5|accent6,"
           " series?: int, seriesColor?: string}"))
  "The fields of the chart properties form.")

(defvar-local office-reader-grid-props--grid nil "Grid buffer a properties pane belongs to.")
(defvar-local office-reader-grid-props--apply nil
  "Function called in the grid with (KEY VALUE PANE) when a field of the pane changes.")
(defvar-local office-reader-grid-props--refreshing nil "Non-nil while the pane is rebuilt.")

(defvar-keymap office-reader-grid-props-mode-map
  :doc "Keys of the properties pane."
  :parent office-reader-dialog-mode-map
  "q" #'quit-window)

(define-derived-mode office-reader-grid-props-mode office-reader-dialog-mode "Properties"
  "Properties of the selected cell or chart; RET in a field applies it.")

(defun office-reader-grid-props--changed (widget &rest _)
  "Apply the field of WIDGET, which just changed."
  (unless office-reader-grid-props--refreshing
    (let* ((pane (current-buffer))
           (entry (cl-find widget office-reader-dialog--widgets :key #'cdr))
           (field (car entry))
           (apply office-reader-grid-props--apply)
           (grid office-reader-grid-props--grid))
      (condition-case err
          (let ((value (office-reader-dialog--field-value field widget)))
            (unless (eq value :unset)
              (with-current-buffer grid
                (funcall apply (office-reader-params-key (plist-get field :name)) value
                         pane))))
        (user-error (message "%s" (cadr err)))))))

(defun office-reader-grid-props--field-action (widget &rest _)
  "RET in a text field of the pane applies it."
  (office-reader-grid-props--changed widget))

(defun office-reader-grid-props--build (title schema defaults)
  "Fill the current buffer with the properties form TITLE for SCHEMA seeded by DEFAULTS."
  (let ((inhibit-read-only t)
        (office-reader-grid-props--refreshing t))
    (let ((inhibit-modification-hooks t))
      (erase-buffer))
    (remove-overlays)
    (setq widget-field-list nil
          widget-field-new nil)
    (widget-insert (propertize title 'face 'bold) "\n")
    (widget-insert (propertize "RET applies a text field; choices apply at once.\n\n"
                               'face 'shadow))
    (setq office-reader-dialog--widgets
          (mapcar (lambda (field)
                    (let ((widget (office-reader-dialog--create-field
                                   field (plist-get defaults
                                                    (office-reader-params-key
                                                     (plist-get field :name))))))
                      (if (eq (widget-type widget) 'editable-field)
                          (progn (widget-put widget :notify #'ignore)
                                 (widget-put widget :action
                                             #'office-reader-grid-props--field-action))
                        (widget-put widget :notify #'office-reader-grid-props--changed))
                      (cons field widget)))
                  (plist-get schema :fields)))
    (use-local-map office-reader-grid-props-mode-map)
    (widget-setup)
    (goto-char (point-min))))

(defun office-reader-grid-props--cell-apply (key value &optional _pane)
  "Apply cell property KEY = VALUE to the selected cells."
  (office-reader-execute "home.formatCells"
                         (office-reader-grid-dialogs--style-patch (list key value))))

(defun office-reader-grid-props--chart-kind (kind)
  "The `chart.changeType' type of the engine chart KIND (ColumnClustered gives column)."
  (downcase (replace-regexp-in-string "\\(Clustered\\|Stacked100\\|Stacked\\|Markers\\|Lines\\)+\\'"
                                      "" kind)))

(defun office-reader-grid-props--chart-defaults (detail)
  "The form values of the chart DETAIL plist."
  (list :type (office-reader-grid-props--chart-kind (plist-get detail :kind))
        :title (plist-get detail :title)
        :legend (plist-get detail :legend)
        :dataLabels (and (plist-get detail :dataLabels) t)
        :gridlines (and (plist-get detail :gridlines) t)
        :xTitle (plist-get detail :xTitle) :yTitle (plist-get detail :yTitle)
        :range (let ((ranges (office-reader-grid-props--chart-ranges detail)))
                 (when ranges
                   (pcase-let ((`(,r0 ,c0 ,r1 ,c1) (office-reader-grid-props--block ranges)))
                     (format "%s:%s" (office-reader-grid-a1 r0 c0) (office-reader-grid-a1 r1 c1)))))
        :series 0))

(defun office-reader-grid-props--chart-apply (index)
  "Function applying a field change to chart INDEX of the active sheet."
  (lambda (key value pane)
    (let ((chart (aref (nth index (office-reader-grid-dyn-charts
                                   (office-reader-grid--doc) office-reader-grid--sheet))
                       0)))
      (pcase key
        (:type (office-reader-execute "chart.changeType" (list :chart chart :type value)))
        ((or :title :legend :dataLabels :gridlines :xTitle :yTitle)
         (office-reader-execute "chart.set" (list :chart chart key value)))
        (:range (office-reader-execute "chart.setValuesRange" (list :chart chart :range value)))
        (:categories (office-reader-execute "chart.selectData"
                                            (list :chart chart :categories value)))
        (:palette (office-reader-execute "chart.changeColors" (list :chart chart :palette value)))
        (:seriesColor
         (office-reader-execute
          "chart.formatSelection"
          (list :chart chart
                :series (or (plist-get (office-reader-dialog-params pane) :series) 0)
                :color (string-trim-left value "#"))))
        (:series nil)))))

(defun office-reader-grid-props--refresh (buffer)
  "Rebuild the properties pane BUFFER for the current selection of its grid."
  (let ((grid (buffer-local-value 'office-reader-grid-props--grid buffer)))
    (with-current-buffer grid
      (let ((index (office-reader-grid-chart-selected)))
        (if index
            (let* ((detail (office-reader--parse-json
                            (office-reader-grid-dyn-chart-detail
                             (office-reader-grid--doc) office-reader-grid--sheet index)))
                   (defaults (office-reader-grid-props--chart-defaults detail))
                   (apply (office-reader-grid-props--chart-apply index)))
              (with-current-buffer buffer
                (setq office-reader-grid-props--apply apply)
                (office-reader-grid-props--build
                 (format "Chart %s" (or (plist-get detail :title) (1+ index)))
                 office-reader-grid-props--chart-schema defaults)))
          (let ((defaults (office-reader-grid-dialogs--current-style))
                (ref (office-reader-grid-active-ref)))
            (with-current-buffer buffer
              (setq office-reader-grid-props--apply #'office-reader-grid-props--cell-apply)
              (office-reader-grid-props--build
               (format "Cell %s" ref) office-reader-grid-dialogs--format-cells-schema
               defaults))))))))

(defun office-reader-grid-props--buffer (&optional create)
  "The properties pane buffer of the current grid; with CREATE, make it."
  (let ((name (format "*Grid Properties: %s*" (buffer-name))))
    (or (get-buffer name)
        (when create
          (let ((grid (current-buffer)))
            (with-current-buffer (get-buffer-create name)
              (office-reader-grid-props-mode)
              (setq office-reader-grid-props--grid grid)
              (current-buffer)))))))

(defun office-reader-grid-props-refresh ()
  "Bring the properties pane, when shown, up to date with the selection."
  (when-let* ((buffer (office-reader-grid-props--buffer))
              ((get-buffer-window buffer t)))
    (office-reader-grid-props--refresh buffer)))

(defun office-reader-grid-properties-pane ()
  "Show or hide the properties pane of the selected cell or chart."
  (interactive)
  (let ((buffer (office-reader-grid-props--buffer t)))
    (if-let* ((win (get-buffer-window buffer t)))
        (delete-window win)
      (office-reader-grid-props--refresh buffer)
      (display-buffer-in-side-window
       buffer `((side . right) (slot . 2) (window-width . ,office-reader-grid-pane-width)
                (window-parameters (no-delete-other-windows . t)))))))

(provide 'office-reader-grid-props)
;;; office-reader-grid-props.el ends here
