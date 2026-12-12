;;; office-reader-grid-formula.el --- Formula bar helpers of the spreadsheet mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; What the formula bar offers while a cell is edited, from gridcraft's
;; behaviour: function name completion (`completion-at-point', the engine's
;; `formulas.functions' catalog), an argument hint in the echo area (eldoc)
;; that marks the argument at point, coloured highlighting of every
;; reference in the formula, in the formula bar and over the referenced
;; cells, and the Name Box (Go To with names and sheets to choose from).

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'eldoc)
(require 'office-reader-grid-render)

(defvar office-reader-grid--source)
(defvar office-reader-grid--formula-buffer)
(defvar office-reader-grid--edit)
(defvar office-reader-grid--layout)
(defvar office-reader-grid--sheet)
(declare-function office-reader-grid--call "office-reader-grid")
(declare-function office-reader-grid--in-grid "office-reader-grid")
(declare-function office-reader-grid--reference-tokens "office-reader-grid")
(declare-function office-reader-grid--overlay "office-reader-grid")
(declare-function office-reader-grid--sheet-name "office-reader-grid")
(declare-function office-reader-grid-formula-text "office-reader-grid")
(declare-function office-reader-grid-editing-p "office-reader-grid")
(declare-function office-reader-grid--doc "office-reader-grid")

;;;; Function catalog

(defvar-local office-reader-grid-formula--catalog nil
  "Functions of the engine as a list of plists (:name :category :signature :description).")

(defun office-reader-grid-formula-catalog ()
  "The engine's function list, fetched once per grid buffer."
  (with-current-buffer (office-reader-grid--grid-buffer-of (current-buffer))
    (or office-reader-grid-formula--catalog
        (setq office-reader-grid-formula--catalog
              (office-reader-grid--call "formulas.functions")))))

(defun office-reader-grid--grid-buffer-of (buffer)
  "The grid buffer BUFFER belongs to: BUFFER itself or its formula bar's source."
  (with-current-buffer buffer
    (if (and (boundp 'office-reader-grid--source) (buffer-live-p office-reader-grid--source))
        office-reader-grid--source
      buffer)))

(defun office-reader-grid-formula--entry (name)
  "The catalog plist of function NAME, or nil."
  (cl-find name (office-reader-grid-formula-catalog)
           :key (lambda (f) (plist-get f :name)) :test #'string-equal-ignore-case))

;;;; Completion

(defun office-reader-grid-formula--in-string-p (pos)
  "Non-nil when POS is inside a string literal of the formula."
  (let ((quotes 0))
    (save-excursion
      (goto-char (point-min))
      (while (search-forward "\"" pos t)
        (setq quotes (1+ quotes))))
    (cl-oddp quotes)))

(defun office-reader-grid-formula-capf ()
  "Complete the function name before point in a formula (`=' first)."
  (when (and (> (point-max) (point-min))
             (eq (char-after (point-min)) ?=))
    (let ((end (point))
          (beg (save-excursion (skip-chars-backward "A-Za-z0-9._") (point))))
      (when (and (< (point-min) beg)
                 (not (office-reader-grid-formula--in-string-p beg))
                 (not (eq (char-before beg) ?!))
                 (< beg end)
                 (not (string-match-p "\\`[0-9]" (buffer-substring-no-properties beg end))))
        (let ((names (mapcar (lambda (f) (plist-get f :name))
                             (office-reader-grid-formula-catalog))))
          (list beg end
                (completion-table-case-fold names)
                :annotation-function
                (lambda (name)
                  (when-let* ((entry (office-reader-grid-formula--entry name)))
                    (concat "  " (string-remove-prefix name (plist-get entry :signature)))))
                :company-doc-buffer
                (lambda (name)
                  (when-let* ((entry (office-reader-grid-formula--entry name)))
                    (company-doc-buffer (office-reader-grid-formula--describe entry))))
                :exit-function
                (lambda (_name status)
                  (when (and (eq status 'finished)
                             (not (eq (char-after) ?\()))
                    (insert "(")))))))))

(defun office-reader-grid-formula--describe (entry)
  "Signature, category and description of catalog ENTRY as text."
  (format "%s\n%s: %s" (plist-get entry :signature)
          (plist-get entry :category) (plist-get entry :description)))

(defun office-reader-grid-formula-complete ()
  "Complete the function name at point in the formula bar."
  (interactive)
  (unless (completion-at-point)
    (user-error "No function name to complete here")))

;;;; Argument hints

(defun office-reader-grid-formula--call-context (&optional pos)
  "Return (NAME . ARG-INDEX) of the function call enclosing POS, or nil.
ARG-INDEX counts the commas at the call's own depth, from zero."
  (save-excursion
    (let ((pos (or pos (point)))
          (depth 0)
          (commas 0)
          (in-string nil)
          (found nil))
      (goto-char pos)
      ;; Walk back, skipping strings by counting quotes from the start.
      (let ((text (buffer-substring-no-properties (point-min) pos))
            (i (- pos (point-min))))
        (setq in-string (cl-oddp (cl-count ?\" text)))
        (while (and (> i 0) (not found))
          (setq i (1- i))
          (let ((ch (aref text i)))
            (cond
             ((eq ch ?\") (setq in-string (not in-string)))
             (in-string)
             ((eq ch ?\)) (setq depth (1+ depth)))
             ((eq ch ?\()
              (if (> depth 0)
                  (setq depth (1- depth))
                (let ((name-end i)
                      (name-beg i))
                  (while (and (> name-beg 0)
                              (string-match-p "[A-Za-z0-9._]" (string (aref text (1- name-beg)))))
                    (setq name-beg (1- name-beg)))
                  (setq found (and (< name-beg name-end)
                                   (cons (substring text name-beg name-end) commas))))))
             ((and (eq ch ?,) (= depth 0)) (setq commas (1+ commas)))))))
      found)))

(defun office-reader-grid-formula--arguments (signature)
  "The argument strings of SIGNATURE, `SUM(a, [b], ...)' giving (\"a\" \"[b]\" \"...\")."
  (when (string-match "(\\(.*\\))\\'" signature)
    (split-string (match-string 1 signature) ",[ ]*" t)))

(defun office-reader-grid-formula--hint (entry index)
  "ENTRY's signature with argument INDEX in bold; a variadic tail repeats."
  (let* ((signature (plist-get entry :signature))
         (args (office-reader-grid-formula--arguments signature))
         (last-index (1- (length args)))
         (shown (cond ((null args) nil)
                      ((< index last-index) index)
                      ((string-suffix-p "..." (car (last args))) last-index)
                      ((= index last-index) index)))
         (name (plist-get entry :name)))
    (concat (propertize name 'face 'font-lock-function-name-face) "("
            (mapconcat (lambda (arg)
                         (if (eq (cl-position arg args) shown)
                             (propertize arg 'face 'eldoc-highlight-function-argument)
                           arg))
                       args ", ")
            ")")))

(defun office-reader-grid-formula-eldoc (callback &rest _)
  "Eldoc function: the signature of the call at point, calling CALLBACK."
  (when (and (> (point-max) (point-min)) (eq (char-after (point-min)) ?=))
    (when-let* ((context (office-reader-grid-formula--call-context))
                (entry (office-reader-grid-formula--entry (car context))))
      (funcall callback (office-reader-grid-formula--hint entry (cdr context))
               :thing (plist-get entry :name)
               :face 'font-lock-function-name-face))))

;;;; Reference colours

(defconst office-reader-grid-formula--palette
  '((office-reader-grid-ref-1 "#2f6fcb" "#c9dcf7" "#4a8bf0" "#1d3a66")
    (office-reader-grid-ref-2 "#2e9d4e" "#cdeed7" "#4cc06e" "#1c4a2b")
    (office-reader-grid-ref-3 "#8e44ad" "#e6d3f0" "#b16fd4" "#44245a")
    (office-reader-grid-ref-4 "#c0392b" "#f6d1cc" "#e86a5c" "#5a1f19")
    (office-reader-grid-ref-5 "#d4811f" "#f9e1c3" "#f0a54e" "#5a3a12")
    (office-reader-grid-ref-6 "#16a085" "#c5eee5" "#3fcbb0" "#124d41"))
  "Face, light fg, light bg, dark fg and dark bg of the six reference colours.")

(dolist (spec office-reader-grid-formula--palette)
  (pcase-let ((`(,face ,light-fg ,light-bg ,dark-fg ,dark-bg) spec))
    (custom-declare-face face
                         `((((background light)) :foreground ,light-fg :background ,light-bg)
                           (((background dark)) :foreground ,dark-fg :background ,dark-bg))
                         "Colour of one reference of the formula being edited.")
    (custom-declare-face (intern (format "%s-text" face))
                         `((((background light)) :foreground ,light-fg :weight bold)
                           (((background dark)) :foreground ,dark-fg :weight bold))
                         "Reference text colour in the formula bar.")))

(defvar-local office-reader-grid-formula--text-overlays nil
  "Overlays colouring references in the formula bar.")
(defvar-local office-reader-grid-formula--cell-overlays nil
  "Overlays colouring the referenced cells of the grid.")

(defun office-reader-grid-formula--reference-range (token current-sheet)
  "Return (ROW0 COL0 ROW1 COL1) for reference TOKEN on CURRENT-SHEET, or nil.
A column or row range leaves the other pair nil; a reference to another
sheet gives nil."
  (let* ((sheet-end (string-search "!" token))
         (sheet (and sheet-end (string-trim (substring token 0 sheet-end) "'" "'")))
         (ref (string-replace "$" "" (if sheet-end (substring token (1+ sheet-end)) token)))
         (parts (split-string ref ":")))
    (when (or (null sheet) (string= sheet current-sheet))
      (cl-flet ((cell (part)
                  (when (string-match-p "\\`[A-Za-z]+[0-9]+\\'" part)
                    (office-reader-grid-parse-a1 part)))
                (col (part)
                  (when (string-match-p "\\`[A-Za-z]+\\'" part)
                    (cdr (office-reader-grid-parse-a1 (concat part "1")))))
                (row (part)
                  (when (string-match-p "\\`[0-9]+\\'" part)
                    (1- (string-to-number part)))))
        (let ((a (car parts)) (b (or (cadr parts) (car parts))))
          (cond ((and (cell a) (cell b))
                 (list (min (car (cell a)) (car (cell b))) (min (cdr (cell a)) (cdr (cell b)))
                       (max (car (cell a)) (car (cell b))) (max (cdr (cell a)) (cdr (cell b)))))
                ((and (col a) (col b)) (list nil (min (col a) (col b)) nil (max (col a) (col b))))
                ((and (row a) (row b)) (list (min (row a) (row b)) nil (max (row a) (row b)) nil))))))))

(defun office-reader-grid-formula-clear-highlights ()
  "Remove the reference colours of the formula bar and the grid.
Call it from the grid buffer."
  (mapc #'delete-overlay office-reader-grid-formula--cell-overlays)
  (setq office-reader-grid-formula--cell-overlays nil)
  (when (buffer-live-p office-reader-grid--formula-buffer)
    (with-current-buffer office-reader-grid--formula-buffer
      (mapc #'delete-overlay office-reader-grid-formula--text-overlays)
      (setq office-reader-grid-formula--text-overlays nil))))

(defun office-reader-grid-formula--paint-cells (range face)
  "Overlay the visible cells of RANGE (ROW0 COL0 ROW1 COL1, nil = unbounded) with FACE."
  (pcase-let* ((`(,r0 ,c0 ,r1 ,c1) range)
               (layout office-reader-grid--layout)
               (cols (seq-filter (lambda (c) (and (or (null c0) (<= c0 c)) (or (null c1) (<= c c1))))
                                 (office-reader-grid-layout-cols layout))))
    (when cols
      (seq-doseq (r (office-reader-grid-layout-rows layout))
        (when (and (or (null r0) (<= r0 r)) (or (null r1) (<= r r1)))
          (let ((beg (car (office-reader-grid-layout-cell-bounds layout r (car cols))))
                (end (cdr (office-reader-grid-layout-cell-bounds layout r (car (last cols))))))
            (when (and beg end)
              (push (office-reader-grid--overlay beg end face 15)
                    office-reader-grid-formula--cell-overlays))))))))

(defun office-reader-grid-formula-highlight ()
  "Colour every reference of the formula bar text and the cells it names.
Runs in the formula bar buffer; the grid buffer holds the cell overlays."
  (let ((grid (office-reader-grid--grid-buffer-of (current-buffer)))
        (n 0))
    (with-current-buffer grid
      (office-reader-grid-formula-clear-highlights))
    (when (and (> (point-max) (point-min)) (eq (char-after (point-min)) ?=))
      (let ((sheet (with-current-buffer grid (office-reader-grid--sheet-name))))
        (dolist (tok (office-reader-grid--reference-tokens))
          (let* ((face (car (nth (mod n 6) office-reader-grid-formula--palette)))
                 (ov (make-overlay (car tok) (cdr tok) nil t nil))
                 (qualified (eq (char-before (car tok)) ?!))
                 (range (and (not qualified)
                             (office-reader-grid-formula--reference-range
                              (buffer-substring-no-properties (car tok) (cdr tok)) sheet))))
            (overlay-put ov 'face (intern (format "%s-text" face)))
            (push ov office-reader-grid-formula--text-overlays)
            (when range
              (with-current-buffer grid
                (when (and office-reader-grid--layout
                           (eql office-reader-grid--sheet
                                (plist-get office-reader-grid--edit :sheet)))
                  (office-reader-grid-formula--paint-cells range face)))))
          (setq n (1+ n)))))
    nil))

;;;; Name Box

(defun office-reader-grid-formula-name-candidates ()
  "Defined names and sheets, as (CANDIDATE . ANNOTATION) pairs."
  (let ((names (plist-get (office-reader-grid--call "formulas.nameManager") :names)))
    (append
     (mapcar (lambda (n) (cons (plist-get n :name) (plist-get n :refersTo))) names)
     (mapcar (lambda (s) (cons (format "%s!A1" (aref s 0)) "sheet"))
             (office-reader-grid-dyn-sheets (office-reader-grid--doc))))))

(defun office-reader-grid-name-box-read ()
  "Ask for a cell, range, name or sheet to go to, with the names to choose from."
  (let* ((candidates (office-reader-grid-formula-name-candidates))
         (table (lambda (string pred action)
                  (if (eq action 'metadata)
                      `(metadata (annotation-function
                                  . ,(lambda (c) (when-let* ((a (cdr (assoc c candidates))))
                                                   (format "  %s" a))))
                                 (category . office-reader-grid-name))
                    (complete-with-action action (mapcar #'car candidates) string pred)))))
    (completing-read "Name Box (B5, A1:C9, Sheet2!A1, name): " table)))

(provide 'office-reader-grid-formula)
;;; office-reader-grid-formula.el ends here
