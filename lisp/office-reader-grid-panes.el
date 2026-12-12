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
      ("formulas.removeArrows"
       (office-reader-grid-panes-clear-trace)
       (office-reader-grid--selection-changed)))))

(defun office-reader-grid-panes--close (name)
  "Close the pane NAME of this grid."
  (dolist (buffer (buffer-list))
    (when (string-prefix-p (format "*Grid %s" name) (buffer-name buffer))
      (when-let* ((win (get-buffer-window buffer t)))
        (delete-window win))
      (kill-buffer buffer))))

(add-hook 'office-reader-execute-functions #'office-reader-grid-panes--on-execute)

(declare-function office-reader-grid-active-ref "office-reader-grid")

(provide 'office-reader-grid-panes)
;;; office-reader-grid-panes.el ends here
