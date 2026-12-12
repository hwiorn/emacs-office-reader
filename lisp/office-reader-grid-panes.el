;;; office-reader-grid-panes.el --- Side panes of the spreadsheet mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The lists gridcraft shows beside the grid: comments, Find All results,
;; the PivotTable field list.  Each is a `tabulated-list' in a right side
;; window whose entries jump to their cell.  Also the comment hover text,
;; trace-precedents and -dependents marks over the cells, and the
;; status-bar aggregate choice.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'office-reader-core)
(require 'office-reader-grid-render)

(defvar office-reader-grid--sheet)
(defvar office-reader-grid-props--grid)
(defvar office-reader-grid--layout)
(defvar office-reader-grid--overlays)
(declare-function office-reader-grid--in-grid "office-reader-grid")
(declare-function office-reader-grid--call "office-reader-grid")
(declare-function office-reader-grid--doc "office-reader-grid")
(declare-function office-reader-grid--overlay "office-reader-grid")
(declare-function office-reader-grid--sheet-name "office-reader-grid")
(declare-function office-reader-grid--selection-changed "office-reader-grid")
(declare-function office-reader-grid-activate-sheet "office-reader-grid")
(declare-function office-reader-grid--changed "office-reader-grid")
(declare-function office-reader-grid-dyn-filter-choices "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-filter-params "office-reader-grid-dyn")
(declare-function office-reader-grid-column-name "office-reader-grid-render")
(declare-function office-reader-grid-dyn-comments "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-sheets "office-reader-grid-dyn")

;;;; List panes

(defcustom office-reader-grid-pane-width 44
  "Width in columns of the side panes of a spreadsheet."
  :type 'natnum
  :group 'office-reader)

(defvar-local office-reader-grid-pane--source nil "Grid buffer a list pane belongs to.")
(defvar-local office-reader-grid-pane--refresh nil
  "Function returning (COLUMNS . ENTRIES) for the pane, or nil for a static pane.")

(defvar-keymap office-reader-grid-list-mode-map
  :doc "Keys of a spreadsheet list pane."
  :parent tabulated-list-mode-map
  "RET" #'office-reader-grid-pane-visit
  "<mouse-1>" #'office-reader-grid-pane-visit-click
  "q" #'quit-window)

(define-derived-mode office-reader-grid-list-mode tabulated-list-mode "Grid-List"
  "Entries of a spreadsheet list pane; RET goes to the cell."
  (setq tabulated-list-padding 1))

(defun office-reader-grid-pane--show (name columns entries source &optional refresh)
  "Show ENTRIES under COLUMNS in the side pane NAME for grid buffer SOURCE.
ENTRIES are (TARGET [CELL ...]) as `tabulated-list-entries'; TARGET is
(SHEET-NAME . REF).  REFRESH, when given, recomputes (COLUMNS . ENTRIES)."
  (let ((buffer (get-buffer-create (format "*Grid %s: %s*" name (buffer-name source)))))
    (with-current-buffer buffer
      (office-reader-grid-list-mode)
      (setq office-reader-grid-pane--source source
            office-reader-grid-pane--refresh refresh
            tabulated-list-format columns
            tabulated-list-entries entries)
      (tabulated-list-init-header)
      (tabulated-list-print)
      (setq-local header-line-format (format " %s" name)))
    (display-buffer-in-side-window
     buffer `((side . right) (slot . 0) (window-width . ,office-reader-grid-pane-width)
              (window-parameters (no-delete-other-windows . t))))
    buffer))

(defun office-reader-grid-pane--refresh-all ()
  "Recompute every open list pane of the current grid buffer."
  (let ((grid (current-buffer)))
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when (and (derived-mode-p 'office-reader-grid-list-mode)
                   (eq office-reader-grid-pane--source grid)
                   office-reader-grid-pane--refresh)
          (let* ((refresh office-reader-grid-pane--refresh)
                 (new (with-current-buffer grid (funcall refresh))))
            (setq tabulated-list-format (car new)
                  tabulated-list-entries (cdr new))
            (tabulated-list-init-header)
            (tabulated-list-print t)))))))

(defun office-reader-grid-pane--goto (target)
  "Select TARGET, (SHEET-NAME . REF), in the current grid buffer."
  (let* ((sheet (car target))
         (index (cl-position sheet (office-reader-grid-dyn-sheets (office-reader-grid--doc))
                             :key (lambda (s) (aref s 0)) :test #'equal)))
    (when (and index (not (equal sheet (office-reader-grid--sheet-name))))
      (office-reader-grid-activate-sheet index))
    (office-reader-grid--call "selection.set" (list :range (cdr target)))
    (office-reader-grid--selection-changed)))

(defun office-reader-grid-pane-visit ()
  "Go to the cell of the pane entry at point."
  (interactive)
  (let ((target (tabulated-list-get-id))
        (grid office-reader-grid-pane--source))
    (unless (and target (buffer-live-p grid))
      (user-error "No cell here"))
    (with-current-buffer grid (office-reader-grid-pane--goto target))
    (when-let* ((win (get-buffer-window grid t)))
      (select-window win))))

(defun office-reader-grid-pane-visit-click (event)
  "Go to the cell of the pane entry clicked in EVENT."
  (interactive "e")
  (mouse-set-point event)
  (office-reader-grid-pane-visit))

;;;; Comments

(defun office-reader-grid-panes--comments (&optional sheet)
  "The comments of SHEET (default the active one) as plists."
  (office-reader--parse-json
   (office-reader-grid-dyn-comments (office-reader-grid--doc)
                                    (or sheet office-reader-grid--sheet))))

(defun office-reader-grid-panes--comment-text (comment)
  "The hover text of COMMENT: author, text and replies."
  (concat (format "%s%s:\n%s" (plist-get comment :author)
                  (if (plist-get comment :resolved) " (resolved)" "")
                  (plist-get comment :text))
          (mapconcat (lambda (reply)
                       (format "\n  ↳ %s: %s" (plist-get reply :author) (plist-get reply :text)))
                     (plist-get comment :replies) "")))

(defun office-reader-grid-panes-annotate-comments ()
  "Give each commented cell on screen its comment as hover text (`help-echo')."
  (when office-reader-grid--layout
    (let ((inhibit-read-only t))
      (with-silent-modifications
        (dolist (comment (office-reader-grid-panes--comments))
          (when-let* ((bounds (office-reader-grid-layout-cell-bounds
                               office-reader-grid--layout
                               (plist-get comment :row) (plist-get comment :col))))
            (put-text-property (car bounds) (cdr bounds) 'help-echo
                               (office-reader-grid-panes--comment-text comment))))))))

(defun office-reader-grid-panes--comment-entries ()
  "(COLUMNS . ENTRIES) for the comments list of the whole workbook."
  (let ((entries nil))
    (cl-loop for sheet across (vconcat (office-reader-grid-dyn-sheets (office-reader-grid--doc)))
             for index from 0
             do (dolist (comment (office-reader-grid-panes--comments index))
                  (push (list (cons (aref sheet 0) (plist-get comment :cell))
                              (vector (aref sheet 0) (plist-get comment :cell)
                                      (or (plist-get comment :author) "")
                                      (concat (car (split-string (plist-get comment :text) "\n"))
                                              (if (plist-get comment :replies)
                                                  (format "  (+%d)" (length (plist-get comment :replies)))
                                                "")
                                              (if (plist-get comment :resolved) "  ✓" ""))))
                        entries)))
    (cons [("Sheet" 10 t) ("Cell" 6 t) ("Author" 12 t) ("Comment" 0 nil)]
          (nreverse entries))))

(defun office-reader-grid-panes-show-comments ()
  "Show the comments of the workbook in a side pane."
  (let ((new (office-reader-grid-panes--comment-entries)))
    (office-reader-grid-pane--show "Comments" (car new) (cdr new) (current-buffer)
                                   #'office-reader-grid-panes--comment-entries)))

;;;; Find All

(defun office-reader-grid-panes-show-find-results (what result)
  "Show the hits RESULT of finding WHAT in a side pane."
  (let ((hits (plist-get result :results)))
    (office-reader-grid-pane--show
     (format "Find All: %s (%d)" what (length hits))
     [("Sheet" 10 t) ("Cell" 6 t) ("Value" 0 nil)]
     (mapcar (lambda (hit)
               (list (cons (plist-get hit :sheet) (plist-get hit :cell))
                     (vector (plist-get hit :sheet) (plist-get hit :cell)
                             (format "%s" (or (plist-get hit :value) "")))))
             hits)
     (current-buffer))))

;;;; Trace precedents and dependents

(defface office-reader-grid-trace-precedent
  '((((background light)) :background "#cfe2ff" :box (:line-width -1 :color "#2f6fcb"))
    (((background dark)) :background "#1d3a66" :box (:line-width -1 :color "#4a8bf0")))
  "Cells a traced cell takes its value from."
  :group 'office-reader-grid)

(defface office-reader-grid-trace-dependent
  '((((background light)) :background "#f6d1cc" :box (:line-width -1 :color "#c0392b"))
    (((background dark)) :background "#5a1f19" :box (:line-width -1 :color "#e86a5c")))
  "Cells that use a traced cell."
  :group 'office-reader-grid)

(defvar-local office-reader-grid--trace nil
  "Trace arrows: a list of (KIND SHEET FROM-REF TARGETS), TARGETS being A1 ranges.")

(defun office-reader-grid-panes--trace-targets (result)
  "The A1 ranges of a trace RESULT: ranges or single cells with their sheet."
  (mapcar (lambda (item) (cons (plist-get item :sheet)
                               (or (plist-get item :range) (plist-get item :cell))))
          result))

(defun office-reader-grid-panes-add-trace (kind from result)
  "Remember a trace of KIND (`precedent' or `dependent') from cell FROM."
  (let ((sheet (office-reader-grid--sheet-name)))
    (setq office-reader-grid--trace
          (append (cl-remove-if (lambda (tr) (and (eq (car tr) kind) (equal (nth 2 tr) from)))
                                office-reader-grid--trace)
                  (list (list kind sheet from (office-reader-grid-panes--trace-targets result)))))
    (office-reader-grid-panes-draw-trace)
    (message "%d %s of %s" (length result) (if (eq kind 'precedent) "precedents" "dependents")
             from)))

(defun office-reader-grid-panes-clear-trace ()
  "Forget the trace arrows."
  (setq office-reader-grid--trace nil))

(defun office-reader-grid-panes-draw-trace ()
  "Mark the traced cells of the active sheet over the grid."
  (when office-reader-grid--layout
    (let ((sheet (office-reader-grid--sheet-name)))
      (dolist (trace office-reader-grid--trace)
        (pcase-let ((`(,kind ,from-sheet ,from ,targets) trace))
          (when (equal from-sheet sheet)
            (office-reader-grid-panes--mark from 'office-reader-grid-trace-precedent
                                            (if (eq kind 'precedent) "◀" "▶")))
          (dolist (target targets)
            (when (equal (car target) sheet)
              (office-reader-grid-panes--mark
               (cdr target)
               (if (eq kind 'precedent)
                   'office-reader-grid-trace-precedent
                 'office-reader-grid-trace-dependent)
               nil
               (format "%s %s" (if (eq kind 'precedent) "precedent of" "dependent of") from)))))))))

(defun office-reader-grid-panes--mark (range face &optional glyph help)
  "Overlay the visible cells of A1 RANGE with FACE; GLYPH, if any, shows at the first cell."
  (let* ((parts (split-string range ":"))
         (a (office-reader-grid-parse-a1 (car parts)))
         (b (office-reader-grid-parse-a1 (or (cadr parts) (car parts))))
         (layout office-reader-grid--layout)
         (first t))
    (seq-doseq (r (office-reader-grid-layout-rows layout))
      (when (<= (min (car a) (car b)) r (max (car a) (car b)))
        (dolist (c (seq-filter (lambda (c) (<= (min (cdr a) (cdr b)) c (max (cdr a) (cdr b))))
                               (office-reader-grid-layout-cols layout)))
          (when-let* ((bounds (office-reader-grid-layout-cell-bounds layout r c)))
            (let ((ov (office-reader-grid--overlay (car bounds) (cdr bounds) face 12
                                                   'help-echo help)))
              (when (and glyph first)
                (overlay-put ov 'before-string (propertize glyph 'face face)))
              (setq first nil))))))))

;;;; AutoFilter checklist

(require 'wid-edit)

(defvar-local office-reader-grid-filter--grid nil "Grid buffer of a filter checklist.")
(defvar-local office-reader-grid-filter--col nil "Zero-based column a checklist filters.")
(defvar-local office-reader-grid-filter--choices nil
  "Vector of the checklist plists (:label :value :identity :checked), edited in place.")
(defvar-local office-reader-grid-filter--search "" "Text the checklist is narrowed to.")
(defvar-local office-reader-grid-filter--boxes nil
  "Alist of (INDEX . CHECKBOX) for the visible choices, and (:all . CHECKBOX) first.")
(defvar-local office-reader-grid-filter--start nil "Marker where the checklist begins.")
(defvar-local office-reader-grid-filter--end nil "Marker where the checklist ends.")
(defvar-local office-reader-grid-filter--timer nil "Idle timer rebuilding the list after typing.")

(defvar-keymap office-reader-grid-filter-mode-map
  :doc "Keys of the AutoFilter checklist."
  :parent widget-keymap
  "C-c C-c" #'office-reader-grid-filter-apply
  "C-c C-k" #'office-reader-grid-filter-cancel)

(define-derived-mode office-reader-grid-filter-mode special-mode "Filter"
  "Checklist of the values of a column; Apply filters the rows."
  (setq-local buffer-read-only nil))

(defun office-reader-grid-filter--visible ()
  "Indices of the choices whose label contains the search text."
  (cl-loop for choice across office-reader-grid-filter--choices
           for i from 0
           when (string-search office-reader-grid-filter--search
                               (downcase (plist-get choice :label)))
           collect i))

(defun office-reader-grid-filter--collect ()
  "Copy the checkbox states into the choices."
  (pcase-dolist (`(,i . ,box) office-reader-grid-filter--boxes)
    (when (integerp i)
      (setf (plist-get (aref office-reader-grid-filter--choices i) :checked)
            (and (widget-value box) t)))))

(defun office-reader-grid-filter--build-list ()
  "Insert (Select All) and the visible choices at point."
  (let* ((visible (office-reader-grid-filter--visible))
         (all (and visible
                   (cl-every (lambda (i) (plist-get (aref office-reader-grid-filter--choices i)
                                                    :checked))
                             visible)))
         boxes)
    (push (cons :all (widget-create
                      'checkbox :value all
                      :notify (lambda (w &rest _)
                                (dolist (i (office-reader-grid-filter--visible))
                                  (setf (plist-get (aref office-reader-grid-filter--choices i)
                                                   :checked)
                                        (and (widget-value w) t)))
                                (office-reader-grid-filter--rebuild))))
          boxes)
    (widget-insert (if (string-empty-p office-reader-grid-filter--search)
                       " (Select All)\n"
                     " (Select All Search Results)\n"))
    (dolist (i visible)
      (let ((choice (aref office-reader-grid-filter--choices i)))
        (push (cons i (widget-create 'checkbox :value (plist-get choice :checked))) boxes)
        (widget-insert " " (plist-get choice :label) "\n")))
    (setq office-reader-grid-filter--boxes (nreverse boxes))))

(defun office-reader-grid-filter--rebuild ()
  "Rebuild the checklist below the search field for the current search text."
  (office-reader-grid-filter--collect)
  (let ((inhibit-read-only t)
        (pos (point)))
    (pcase-dolist (`(,_ . ,box) office-reader-grid-filter--boxes)
      (widget-delete box))
    (delete-region office-reader-grid-filter--start office-reader-grid-filter--end)
    (goto-char office-reader-grid-filter--start)
    (office-reader-grid-filter--build-list)
    (set-marker office-reader-grid-filter--end (point))
    (widget-setup)
    (goto-char (min pos (point-max)))))

(defun office-reader-grid-filter--search-changed (widget &rest _)
  "Narrow the checklist to the text typed in the search WIDGET, after a short pause."
  (let ((buffer (current-buffer))
        (text (downcase (widget-value widget))))
    (when (timerp office-reader-grid-filter--timer)
      (cancel-timer office-reader-grid-filter--timer))
    (setq office-reader-grid-filter--timer
          (run-with-idle-timer
           0.15 nil
           (lambda ()
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq office-reader-grid-filter--search text)
                 (office-reader-grid-filter--rebuild))))))))

(defun office-reader-grid-filter--serializable (json)
  "Parse the params JSON of `filter-params' into a plist `json-serialize' can write back.
Lists become vectors and nil flags the JSON false."
  (let ((params (office-reader--parse-json json)))
    (cl-loop for (key value) on params by #'cddr
             append (list key (cond ((memq key '(:values :identities)) (vconcat value))
                                    ((eq key :blanks) (if value t :false))
                                    (t value))))))

(defun office-reader-grid-filter--params ()
  "The `data.filterBy' params for the visible choices as checked."
  (office-reader-grid-filter--collect)
  (let ((choices office-reader-grid-filter--choices)
        (visible (office-reader-grid-filter--visible))
        (col office-reader-grid-filter--col))
    (with-current-buffer office-reader-grid-filter--grid
      (office-reader-grid-filter--serializable
       (office-reader-grid-dyn-filter-params
        (office-reader-grid--doc) office-reader-grid--sheet col
        (json-serialize
         (vconcat
          (mapcar (lambda (i)
                    (let ((c (aref choices i)))
                      (list :label (plist-get c :label)
                            :value (or (plist-get c :value) :null)
                            :identity (or (plist-get c :identity) :null)
                            :checked (if (plist-get c :checked) t :false))))
                  visible))))))))

(defun office-reader-grid-filter-apply ()
  "Filter the rows by the checked values."
  (interactive)
  (let ((grid office-reader-grid-filter--grid)
        (params (office-reader-grid-filter--params)))
    (office-reader-grid-filter-cancel)
    (with-current-buffer grid
      (office-reader-execute "data.filterBy" params))))

(defun office-reader-grid-filter-cancel ()
  "Close the checklist without filtering."
  (interactive)
  (let ((win (get-buffer-window (current-buffer))))
    (kill-buffer (current-buffer))
    (when (and win (window-live-p win) (window-parameter win 'window-side))
      (delete-window win))))

(defun office-reader-grid-filter--button (label function)
  "Insert a push button LABEL calling FUNCTION in the checklist buffer."
  (widget-create 'push-button :notify (lambda (&rest _) (funcall function)) label))

(defun office-reader-grid-filter-open (col)
  "Open the AutoFilter checklist of zero-based column COL of the active sheet."
  (office-reader--require-editing)
  (let* ((grid (current-buffer))
         (letter (office-reader-grid-column-name col))
         (choices (vconcat
                   (office-reader--parse-json
                    (office-reader-grid-dyn-filter-choices
                     (office-reader-grid--doc) office-reader-grid--sheet col))))
         (buffer (get-buffer-create (format "*Grid Filter %s: %s*" letter (buffer-name grid)))))
    (when (zerop (length choices))
      (user-error "Column %s has no values to filter" letter))
    (with-current-buffer buffer
      (office-reader-grid-filter-mode)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (remove-overlays)
        (setq office-reader-grid-filter--grid grid
              office-reader-grid-filter--col col
              office-reader-grid-filter--choices choices
              office-reader-grid-filter--search ""
              office-reader-grid-filter--boxes nil)
        (use-local-map office-reader-grid-filter-mode-map)
        (widget-insert (propertize (format "Filter column %s\n\n" letter) 'face 'bold))
        (office-reader-grid-filter--button
         "Sort A to Z"
         (lambda ()
           (let ((buffer (current-buffer)))
             (with-current-buffer grid
               (office-reader-execute "data.sortAscending" (list :column letter)))
             (kill-buffer buffer))))
        (widget-insert " ")
        (office-reader-grid-filter--button
         "Sort Z to A"
         (lambda ()
           (let ((buffer (current-buffer)))
             (with-current-buffer grid
               (office-reader-execute "data.sortDescending" (list :column letter)))
             (kill-buffer buffer))))
        (widget-insert "\n\nSearch: ")
        (widget-create 'editable-field :size 24
                       :notify #'office-reader-grid-filter--search-changed "")
        (widget-insert "\n\n")
        (setq office-reader-grid-filter--start (point-marker)
              office-reader-grid-filter--end (point-marker))
        (set-marker-insertion-type office-reader-grid-filter--end t)
        (office-reader-grid-filter--build-list)
        (set-marker office-reader-grid-filter--end (point))
        (widget-insert "\n")
        (office-reader-grid-filter--button "Apply" #'office-reader-grid-filter-apply)
        (widget-insert " ")
        (office-reader-grid-filter--button
         "Clear Filter"
         (lambda ()
           (let ((buffer (current-buffer)))
             (with-current-buffer grid
               (office-reader-execute "data.filterBy" (list :column letter :clear t)))
             (kill-buffer buffer))))
        (widget-insert " ")
        (office-reader-grid-filter--button "Cancel" #'office-reader-grid-filter-cancel)
        (widget-insert "\n")
        (widget-setup)
        (goto-char (point-min))
        (ignore-errors (widget-forward 3))))
    (select-window (display-buffer-in-side-window
                    buffer `((side . right) (slot . 1)
                             (window-width . ,office-reader-grid-pane-width)
                             (window-parameters (no-delete-other-windows . t)))))
    buffer))

;;;; PivotTable field list

(defvar-local office-reader-grid-pivot--id nil "Id of the PivotTable a field pane shows.")

(defvar-keymap office-reader-grid-pivot-mode-map
  :doc "Keys of the PivotTable field list."
  :parent office-reader-grid-list-mode-map
  "a" #'office-reader-grid-pivot-add-field
  "d" #'office-reader-grid-pivot-remove-field
  "m" #'office-reader-grid-pivot-move-field
  "RET" #'office-reader-grid-pivot-add-field)

(define-derived-mode office-reader-grid-pivot-mode office-reader-grid-list-mode "Pivot-Fields"
  "The source fields of a PivotTable and the areas they are in.
a adds the field at point to an area, d removes it, m moves it.")

(defconst office-reader-grid-pivot--areas '("rows" "columns" "values" "filters")
  "The areas of a PivotTable layout.")

(defun office-reader-grid-pivot--entries (fields)
  "Tabulated entries for the pivot FIELDS plists."
  (mapcar (lambda (f)
            (list (plist-get f :name)
                  (vector (plist-get f :name)
                          (string-join (plist-get f :areas) ", ")
                          (cond ((eq (plist-get f :date) t) "date")
                                ((eq (plist-get f :numeric) t) "number")
                                (t "text"))
                          (string-join (seq-take (mapcar (lambda (x) (format "%s" x))
                                                         (plist-get f :samples))
                                                 3)
                                       ", "))))
          fields))

(defun office-reader-grid-pivot--layout-line (info)
  "One line listing the rows, columns, values and filters of pivot INFO."
  (mapconcat
   (lambda (area)
     (format "%s: %s" (capitalize area)
             (string-join (mapcar (lambda (item)
                                    (if (equal area "values")
                                        (or (plist-get item :name) (plist-get item :field))
                                      (plist-get item :field)))
                                  (mapcar (lambda (x) (if (stringp x) (list :field x) x))
                                          (plist-get info (intern (concat ":" area)))))
                          ", ")))
   office-reader-grid-pivot--areas "  "))

(defun office-reader-grid-pivot--refresh (buffer)
  "Reload the field list in pane BUFFER from the engine."
  (let* ((grid (buffer-local-value 'office-reader-grid-pane--source buffer))
         (id (buffer-local-value 'office-reader-grid-pivot--id buffer))
         (info (with-current-buffer grid (office-reader-grid--call "pivot.fields" (list :pivot id)))))
    (with-current-buffer buffer
      (setq tabulated-list-entries (office-reader-grid-pivot--entries (plist-get info :fields))
            header-line-format (format " %s  %s" (plist-get info :name)
                                       (office-reader-grid-pivot--layout-line info)))
      (tabulated-list-print t))))

(defun office-reader-grid-panes-show-pivot-fields (info)
  "Show the field list of the PivotTable described by INFO in a side pane."
  (let ((grid (current-buffer))
        (buffer (get-buffer-create (format "*Grid Pivot Fields: %s*" (buffer-name)))))
    (with-current-buffer buffer
      (office-reader-grid-pivot-mode)
      (setq office-reader-grid-pane--source grid
            office-reader-grid-pivot--id (plist-get info :id)
            tabulated-list-format [("Field" 16 t) ("Areas" 14 t) ("Type" 7 t) ("Samples" 0 nil)])
      (tabulated-list-init-header))
    (office-reader-grid-pivot--refresh buffer)
    (display-buffer-in-side-window
     buffer `((side . right) (slot . 0) (window-width . ,office-reader-grid-pane-width)
              (window-parameters (no-delete-other-windows . t))))
    buffer))

(defun office-reader-grid-pivot--field ()
  "The field name of the entry at point."
  (or (tabulated-list-get-id) (user-error "No field here")))

(defun office-reader-grid-pivot--run (id params)
  "Run pivot command ID with PARAMS in the grid and reload the field list."
  (let ((pane (current-buffer))
        (grid office-reader-grid-pane--source)
        (pivot office-reader-grid-pivot--id))
    (with-current-buffer grid
      (office-reader-execute id (append (list :pivot pivot) params)))
    (office-reader-grid-pivot--refresh pane)))

(defun office-reader-grid-pivot-add-field ()
  "Add the field at point to an area of the PivotTable."
  (interactive)
  (let ((field (office-reader-grid-pivot--field))
        (area (completing-read "Area: " office-reader-grid-pivot--areas nil t)))
    (office-reader-grid-pivot--run "pivot.addField" (list :field field :area area))))

(defun office-reader-grid-pivot-remove-field ()
  "Remove the field at point from the PivotTable."
  (interactive)
  (office-reader-grid-pivot--run "pivot.removeField"
                                 (list :field (office-reader-grid-pivot--field))))

(defun office-reader-grid-pivot-move-field ()
  "Move the field at point between areas."
  (interactive)
  (let ((field (office-reader-grid-pivot--field)))
    (office-reader-grid-pivot--run
     "pivot.moveField"
     (list :field field
           :from (completing-read "From: " office-reader-grid-pivot--areas nil t)
           :to (completing-read "To: " office-reader-grid-pivot--areas nil t)))))

;;;; Hook: results of engine commands

(defun office-reader-grid-panes--on-execute (id params result _requests)
  "Show the pane or marks that command ID with PARAMS asks for, from RESULT."
  (when (eq office-reader-format 'grid)
    (pcase id
      ("review.showComments"
       (if (plist-get result :on)
           (office-reader-grid-panes-show-comments)
         (office-reader-grid-panes--close "Comments")))
      ("edit.find"
       (when (plist-get params :all)
         (office-reader-grid-panes-show-find-results (plist-get params :what) result)))
      ((or "formulas.tracePrecedents" "formulas.traceDependents")
       (office-reader-grid-panes-add-trace
        (if (equal id "formulas.tracePrecedents") 'precedent 'dependent)
        (or (plist-get params :cell) (office-reader-grid-active-ref))
        result)
       (office-reader-grid--selection-changed))
      ((or "pivot.fieldList" "pivot.fields")
       (office-reader-grid-panes-show-pivot-fields result))
      ("formulas.removeArrows"
       (office-reader-grid-panes-clear-trace)
       (office-reader-grid--selection-changed)))))

(defun office-reader-grid-panes-kill (grid)
  "Kill every pane, checklist and properties buffer that belongs to GRID."
  (dolist (buffer (buffer-list))
    (when (and (not (eq buffer grid))
               (eq grid (or (buffer-local-value 'office-reader-grid-pane--source buffer)
                            (buffer-local-value 'office-reader-grid-filter--grid buffer)
                            (and (boundp 'office-reader-grid-props--grid)
                                 (buffer-local-value 'office-reader-grid-props--grid buffer)))))
      (when-let* ((win (get-buffer-window buffer t)))
        (when (window-parameter win 'window-side)
          (delete-window win)))
      (kill-buffer buffer))))

(defun office-reader-grid-panes--close (name)
  "Close the pane NAME of this grid."
  (dolist (buffer (buffer-list))
    (when (string-prefix-p (format "*Grid %s" name) (buffer-name buffer))
      (when-let* ((win (get-buffer-window buffer t)))
        (delete-window win))
      (kill-buffer buffer))))

(add-hook 'office-reader-execute-functions #'office-reader-grid-panes--on-execute)

(declare-function office-reader-grid-active-ref "office-reader-grid")

;;;; External annotations

(defun office-reader-grid-panes--annotation-ranges ()
  "The external annotations of the active sheet as ((RECORD . RANGE)...).
RANGE is (ROW0 COL0 ROW1 COL1); records of other sheets are left out."
  (when (and (bound-and-true-p office-reader-annotations-mode)
             (fboundp 'office-reader-annotation-records))
    (let ((name (office-reader-grid--sheet-name)))
      (cl-loop for record in (office-reader-annotation-records)
               for loc = (office-reader-annotation-location record)
               when (and (equal (plist-get loc :sheet) name) (plist-get loc :range)
                         (not (plist-get loc :orphaned)))
               collect (cons record (office-reader-grid-parse-range (plist-get loc :range)))))))

(defun office-reader-grid-panes-draw-annotations ()
  "Colour the cells of each external annotation of the sheet; its note is the hover text."
  (pcase-dolist (`(,record . (,r0 ,c0 ,r1 ,c1)) (office-reader-grid-panes--annotation-ranges))
    (let ((face (list :background (office-reader-annotation-color record) :foreground "black"))
          (note (let ((note (plist-get record :note)))
                  (if (string-empty-p note) (plist-get record :quote) note))))
      (seq-doseq (r (office-reader-grid-layout-rows office-reader-grid--layout))
        (when (<= r0 r r1)
          (dolist (c (seq-filter (lambda (c) (<= c0 c c1))
                                 (office-reader-grid-layout-cols office-reader-grid--layout)))
            (when-let* ((bounds (office-reader-grid-layout-cell-bounds
                                 office-reader-grid--layout r c)))
              (office-reader-grid--overlay (car bounds) (cdr bounds) face 3
                                           'office-reader-grid-annotation (plist-get record :id)
                                           'office-reader-grid-annotation-note note
                                           'help-echo note))))))))

(cl-defmethod office-reader-annotation-selection ((_ (eql grid)) _doc)
  (list :location (list :sheet (office-reader-grid--sheet-name)
                        :range (string-join (aref office-reader-grid--selection 2) ","))
        :quote (string-join
                (cl-loop for (r0 c0 r1 c1) in (office-reader-grid--selected-ranges)
                         append (cl-loop for r from r0 to (min r1 (+ r0 49))
                                         append (cl-loop for c from c0 to (min c1 (+ c0 19))
                                                         collect (office-reader-grid--cell-text-at r c))))
                " ")))

(defun office-reader-grid--cell-text-at (row col)
  "Display text of the cell at ROW and COL of the active sheet, or the empty string."
  (or (plist-get (office-reader-grid--cell-info (office-reader-grid-a1 row col)) :text) ""))

(cl-defmethod office-reader-annotation-goto-location ((_ (eql grid)) location)
  (let ((sheet (cl-position (plist-get location :sheet)
                            (append (office-reader-grid-dyn-sheets office-reader--doc) nil)
                            :key (lambda (s) (aref s 0)) :test #'equal)))
    (unless sheet (user-error "No sheet %s" (plist-get location :sheet)))
    (office-reader-grid-activate-sheet sheet)
    (office-reader-grid--call "selection.set" (list :range (plist-get location :range)))
    (office-reader-grid--selection-changed)))

(define-advice office-reader-annotation--refresh (:after () office-reader-grid-redraw)
  "Redraw a grid, which keeps no page cache, with the changed annotations."
  (when (and (derived-mode-p 'office-reader-grid-mode) office-reader-grid--layout)
    (office-reader-grid--draw-selection)))

(provide 'office-reader-grid-panes)
;;; office-reader-grid-panes.el ends here
