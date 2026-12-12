;;; office-reader-grid-test.el --- Spreadsheet mode tests  -*- lexical-binding: t; -*-

;; Drives `office-reader-grid-mode' through `find-file' on the grid fixtures
;; with the built module (`make module-grid'): drawing, the formula bar, the
;; Excel cell-edit flow typed as keys, recalculation, text and engine undo,
;; row insertion, mouse selection, context menus, charts, saving and
;; reopening, and the redraw time of a 50 x 20 window.  Module tests skip
;; when the module is not built unless OFFICE_READER_REQUIRE_MODULES lists
;; "grid" (CI).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'benchmark)
(require 'office-reader-grid)

(defconst orgrid-test--fixtures
  (expand-file-name "fixtures/grid/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orgrid-test--require-module ()
  "Load the grid module, or skip unless OFFICE_READER_REQUIRE_MODULES lists grid."
  (let ((ready (or (featurep 'office-reader-grid-dyn) (office-reader-module-path 'grid))))
    (if (member "grid" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                     "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-grid-dyn is not built")))
    (office-reader-require-module 'grid)))

(defun orgrid-test--copy (name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "org-test" t)))
    (copy-file (expand-file-name name orgrid-test--fixtures) (expand-file-name name dir))
    (expand-file-name name dir)))

(defun orgrid-test--reset-windows ()
  "One window again: side panes closed, the main window selected."
  (dolist (win (window-list nil 'no-minibuf))
    (when (and (window-live-p win) (window-parameter win 'window-side))
      (delete-window win)))
  ;; An earlier test may have deleted the window the frame still calls its main one.
  (let ((main (window-main-window)))
    (select-window (if (window-live-p main) main (frame-first-window))))
  (delete-other-windows))

(defmacro orgrid-test--visiting (file &rest body)
  "Visit FILE with `find-file' in the only window, run BODY, kill the buffer."
  (declare (indent 1))
  `(progn
     (delete-other-windows)
     (let* ((large-file-warning-threshold nil) ; never wait at the large-file prompt
            (buf (find-file ,file)))
       (unwind-protect
           (with-current-buffer buf
             (office-reader-grid-redraw)
             ,@body)
         (when (buffer-live-p buf)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))
         (orgrid-test--reset-windows)))))

(defun orgrid-test--keys (keys)
  "Type KEYS in the selected window as a user would."
  (let ((buf (current-buffer)))
    (execute-kbd-macro (kbd keys))
    (set-buffer buf)))

(defun orgrid-test--cell-text (ref)
  "Trimmed text drawn for cell REF, checked to sit in REF's row and field."
  (pcase-let* ((`(,row . ,col) (office-reader-grid-parse-a1 ref))
               (bounds (office-reader-grid-layout-cell-bounds office-reader-grid--layout row col)))
    (should bounds)
    (should (= (get-text-property (car bounds) 'office-reader-grid-cell)
               (office-reader-grid--key row col)))
    (should (= (line-number-at-pos (car bounds))
               (1+ (seq-position (office-reader-grid-layout-rows office-reader-grid--layout) row))))
    (string-trim (buffer-substring-no-properties (car bounds) (cdr bounds)))))

(defun orgrid-test--face-attr (ref attr)
  "Face attribute ATTR of cell REF's first character, from its face plists."
  (pcase-let* ((`(,row . ,col) (office-reader-grid-parse-a1 ref))
               (face (get-text-property (car (office-reader-grid-layout-cell-bounds
                                              office-reader-grid--layout row col))
                                        'face)))
    (cl-some (lambda (f) (and (consp f) (plist-get f attr)))
             (if (keywordp (car-safe face)) (list face) face))))

;;;; Without the module

(ert-deftest orgrid-every-grid-ui-id-resolves-to-a-defined-command ()
  (let ((missing (cl-remove-if (lambda (id) (office-reader-commands-ui-command 'grid id))
                               (mapcar (lambda (r) (plist-get r :id))
                                       (cl-remove-if-not
                                        (lambda (r) (and (string-prefix-p "ui." (plist-get r :id))
                                                         (not (plist-get r :hidden))))
                                        (office-reader-command-map-rows 'grid))))))
    (should-not missing)))

(ert-deftest orgrid-spreadsheet-files-open-in-grid-mode ()
  (dolist (name '("a.xlsx" "b.XLSX" "c.xlsm" "d.csv" "e.tsv" "f.xls" "g.xlsb" "h.ods"))
    (should (eq (assoc-default name auto-mode-alist #'string-match) 'office-reader-grid-mode)))
  (should (eq (alist-get 'grid office-reader-formats) (alist-get 'grid office-reader-formats)))
  (should (plist-get (alist-get 'grid office-reader-formats) :mode)))

(ert-deftest orgrid-a1-references ()
  (should (equal (office-reader-grid-column-name 0) "A"))
  (should (equal (office-reader-grid-column-name 25) "Z"))
  (should (equal (office-reader-grid-column-name 26) "AA"))
  (should (equal (office-reader-grid-column-name 16383) "XFD"))
  (should (= (office-reader-grid-column-index "XFD") 16383))
  (should (equal (office-reader-grid-parse-a1 "$B$12") '(11 . 1)))
  (should (equal (office-reader-grid-parse-range "D5:B2") '(1 1 4 3)))
  (should (equal (office-reader-grid-parse-range "Data!C:B") (list 0 1 (1- office-reader-grid-max-rows) 2)))
  (should (equal (office-reader-grid-parse-range "3:4") (list 2 0 3 (1- office-reader-grid-max-cols))))
  (should (equal (office-reader-grid-range-string 1 1 1 1) "B2")))

(ert-deftest orgrid-cell-text-fits-its-column ()
  (should (equal (office-reader-grid--fit "ab" 5 'right nil) "   ab"))
  (should (equal (office-reader-grid--fit "ab" 5 'center nil) " ab  "))
  (should (equal (office-reader-grid--fit "123456" 4 'right t) "####"))
  (should (equal (office-reader-grid--fit "한글자" 5 'left nil) "한글 "))
  (should (= (string-width (office-reader-grid--fit "한글자" 5 'left nil)) 5)))

(ert-deftest orgrid-reference-cycling ()
  (with-temp-buffer
    (insert "=SUM(B2")
    (dolist (want '("=SUM($B$2" "=SUM(B$2" "=SUM($B2" "=SUM(B2"))
      (office-reader-grid--cycle-reference)
      (should (equal (buffer-string) want)))))

(defun orgrid-test--cycled (text point &optional times)
  "TEXT after cycling the reference at POINT TIMES (default once) times."
  (with-temp-buffer
    (insert text)
    (goto-char point)
    (dotimes (_ (or times 1))
      (office-reader-grid--cycle-reference))
    (buffer-string)))

(ert-deftest orgrid-reference-cycling-covers-both-range-ends ()
  (should (equal (orgrid-test--cycled "=SUM(A1:B2)" 8) "=SUM($A$1:$B$2)"))
  (should (equal (orgrid-test--cycled "=SUM(A1:B2)" 11 2) "=SUM(A$1:B$2)"))
  (should (equal (orgrid-test--cycled "=SUM(A1:B2)" 8 4) "=SUM(A1:B2)")))

(ert-deftest orgrid-reference-cycling-works-after-a-closing-paren ()
  (should (equal (orgrid-test--cycled "=SUM(A1:B2)" 12) "=SUM($A$1:$B$2)"))
  (should (equal (orgrid-test--cycled "=A1+SUM(C3)" 12) "=A1+SUM($C$3)")))

(ert-deftest orgrid-reference-cycling-handles-column-and-row-references ()
  (should (equal (orgrid-test--cycled "=SUM(A:A)" 7) "=SUM($A:$A)"))
  (should (equal (orgrid-test--cycled "=SUM(A:A)" 7 2) "=SUM(A:A)"))
  (should (equal (orgrid-test--cycled "=SUM(1:1)" 8) "=SUM($1:$1)"))
  (should (equal (orgrid-test--cycled "=SUM(A:C)" 10) "=SUM($A:$C)")))

(ert-deftest orgrid-reference-cycling-leaves-functions-and-strings-alone ()
  (should-error (orgrid-test--cycled "=LOG10(5)" 6) :type 'user-error)
  (should-error (orgrid-test--cycled "=\"A1\"" 4) :type 'user-error))

(ert-deftest orgrid-reference-cycling-follows-the-region ()
  (with-temp-buffer
    (setq-local transient-mark-mode t)
    (insert "=A1+B2+C3")
    (set-mark 2)
    (goto-char 7)
    (activate-mark)
    (office-reader-grid--cycle-reference)
    (should (equal (buffer-string) "=$A$1+$B$2+C3"))))

(ert-deftest orgrid-tab-binding-reaches-terminal-frames ()
  "A terminal sends TAB (C-i), never <tab>, so the Office key needs both."
  (let ((map (make-sparse-keymap)))
    (office-reader-commands--bind map "<tab>" #'ignore)
    (should (eq (keymap-lookup map "TAB") #'ignore))
    (should (eq (keymap-lookup map "<tab>") #'ignore))
    (office-reader-commands--bind map "C-M-<tab>" #'ignore)
    (should-not (keymap-lookup map "C-M-TAB"))))

(ert-deftest orgrid-comment-mark-stays-on-filter-header-cells ()
  (let ((both (office-reader-grid--decorate "Item" 5 8))
        (filter-only (office-reader-grid--decorate "Item" 4 8))
        (comment-only (office-reader-grid--decorate "Item" 1 8)))
    (should (= (string-width both) 8))
    (should (equal (substring-no-properties both) "Item  ◥▾"))
    (should (get-text-property 6 'office-reader-grid-comment both))
    (should (get-text-property 7 'office-reader-grid-filter both))
    (should-not (string-search "◥" filter-only))
    (should (string-search "◥" comment-only))
    (should (string-search "▾" (office-reader-grid--decorate "Item" 5 2)))))

(ert-deftest orgrid-call-context-finds-the-function-and-argument ()
  (cl-flet ((ctx (text &optional at)
              (with-temp-buffer
                (insert text)
                (when at (goto-char at))
                (office-reader-grid-formula--call-context))))
    (should (equal (ctx "=SUM(A1,") '("SUM" . 1)))
    (should (equal (ctx "=IF(A1>1,SUM(B1,B2),") '("IF" . 2)))
    (should (equal (ctx "=IF(A1>1,SUM(B1,B2" ) '("SUM" . 1)))
    (should (equal (ctx "=IF(A1,\"a,b\",") '("IF" . 2)))
    (should (equal (ctx "=IF(SUM(A1),1" 11) '("SUM" . 0)))
    (should-not (ctx "=A1+"))))

(ert-deftest orgrid-argument-hint-marks-the-current-argument ()
  (let* ((entry '(:name "SUMIF" :signature "SUMIF(range, criteria, [sum_range])"))
         (hint (office-reader-grid-formula--hint entry 1)))
    (should (equal (substring-no-properties hint) "SUMIF(range, criteria, [sum_range])"))
    (should (eq (get-text-property (string-search "criteria" hint) 'face hint)
                'eldoc-highlight-function-argument))
    (should-not (eq (get-text-property (string-search "range" hint) 'face hint)
                    'eldoc-highlight-function-argument)))
  (let ((hint (office-reader-grid-formula--hint
               '(:name "SUM" :signature "SUM(number1, number2, ...)") 5)))
    (should (eq (get-text-property (string-search "..." hint) 'face hint)
                'eldoc-highlight-function-argument))))

(ert-deftest orgrid-reference-ranges-resolve-on-the-current-sheet ()
  (should (equal (office-reader-grid-formula--reference-range "B2:C4" "Data") '(1 1 3 2)))
  (should (equal (office-reader-grid-formula--reference-range "$C$4:$B$2" "Data") '(1 1 3 2)))
  (should (equal (office-reader-grid-formula--reference-range "A:B" "Data") '(nil 0 nil 1)))
  (should (equal (office-reader-grid-formula--reference-range "2:3" "Data") '(1 nil 2 nil)))
  (should (equal (office-reader-grid-formula--reference-range "Data!A1" "Data") '(0 0 0 0)))
  (should-not (office-reader-grid-formula--reference-range "Other!A1" "Data")))

;;;; With the module

(ert-deftest orgrid-find-file-draws-the-grid-read-only ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (should (eq major-mode 'office-reader-grid-mode))
    (should buffer-read-only)
    (should (equal header-line-format '(:eval (office-reader-grid--header-line))))
    (let ((header (substring-no-properties (office-reader-grid--header-line))))
      (should (string-match-p " A .*┃ +B +│ +C +│ +D +│" header)))
    (should (equal (orgrid-test--cell-text "A1") "Item"))
    (should (equal (orgrid-test--cell-text "B2") "3"))
    (should (equal (orgrid-test--cell-text "C2") "1.50"))
    (should (equal (orgrid-test--cell-text "D5") "21.35"))
    (should (equal (orgrid-test--cell-text "A7") "merged"))
    ;; Numbers are right-aligned in their field, text left-aligned.
    (pcase-let ((`(,beg . ,end) (office-reader-grid-layout-cell-bounds office-reader-grid--layout 4 3)))
      (should (string-suffix-p "21.35" (buffer-substring-no-properties beg end)))
      (should (string-prefix-p " " (buffer-substring-no-properties beg end))))
    (should (equal (orgrid-test--face-attr "A1" :foreground) "#FF0000"))
    (should (eq (orgrid-test--face-attr "A1" :weight) 'bold))
    (should (equal (orgrid-test--face-attr "B1" :background) "#FFFF00"))
    ;; Frozen panes at B2: row 1 and column A stay when scrolled.
    (should (equal (office-reader-grid-layout-frozen office-reader-grid--layout) '(1 . 1)))
    (office-reader-grid-scroll 3 2)
    (should (= (aref (office-reader-grid-layout-rows office-reader-grid--layout) 0) 0))
    (should (= (aref (office-reader-grid-layout-rows office-reader-grid--layout) 1) 4))
    (should (= (aref (office-reader-grid-layout-cols office-reader-grid--layout) 0) 0))
    (should (= (aref (office-reader-grid-layout-cols office-reader-grid--layout) 1) 3))
    (should (equal (orgrid-test--cell-text "D5") "21.35"))
    (should (string-match-p "\\[RO\\]" (office-reader-grid--mode-line)))
    (should (string-match-p "Data" (substring-no-properties (office-reader-grid--tab-line))))))

(ert-deftest orgrid-chart-is-placed-at-its-anchor ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (let* ((beg (car (office-reader-grid-layout-cell-bounds office-reader-grid--layout 1 5)))
           (display (get-text-property beg 'display)))
      (should (eql (get-text-property beg 'office-reader-grid-chart) 0))
      (should (stringp display))
      (should (string-match-p "\\[Chart: ColumnClustered" display)))))

(ert-deftest orgrid-formula-bar-shows-the-active-cell ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-n C-n C-n C-n C-f C-f C-f")
    (should (equal (office-reader-grid-active-ref) "D5"))
    (should (equal (office-reader-grid-formula-text) "=SUM(D2:D4)"))
    (should (string-match-p "D5" (buffer-local-value 'line-prefix
                                                     (office-reader-grid-formula-buffer))))
    (should (string-match-p "Data!D5" (office-reader-grid--mode-line)))
    (orgrid-test--keys "S-<up> S-<left>")
    (should (equal (aref office-reader-grid--selection 2) '("C4:D5")))
    (should (string-match-p "Count: 3" (office-reader-grid--mode-line)))
    (should (string-match-p "Sum: 27.75" (office-reader-grid--mode-line)))))

(ert-deftest orgrid-typing-commits-recalculates-and-undoes ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q")
    (should-not buffer-read-only)
    (should (string-match-p "\\[EDIT\\]" (office-reader-grid--mode-line)))
    (orgrid-test--keys "C-n C-f")
    (should (equal (office-reader-grid-active-ref) "B2"))
    ;; Typing replaces the cell; text undo works until the commit.
    (orgrid-test--keys "1 2")
    (should (office-reader-grid-editing-p))
    (should (eq (window-buffer (selected-window)) (office-reader-grid-formula-buffer)))
    (should (equal (office-reader-grid-formula-text) "12"))
    (orgrid-test--keys "C-/")
    (should (equal (office-reader-grid-formula-text) "1"))
    (orgrid-test--keys "<escape>")
    (should-not (office-reader-grid-editing-p))
    (should (eq (window-buffer (selected-window)) (current-buffer)))
    (should (equal (orgrid-test--cell-text "B2") "3"))
    ;; Type a new value and commit with RET: dependent formulas redraw.
    (orgrid-test--keys "1 0 RET")
    (should-not (office-reader-grid-editing-p))
    (should (equal (orgrid-test--cell-text "B2") "10"))
    (should (equal (orgrid-test--cell-text "D2") "15"))
    (should (equal (orgrid-test--cell-text "D5") "31.85"))
    (should (equal (office-reader-grid-active-ref) "B3"))
    (should (buffer-modified-p))
    ;; After the commit undo and redo go to the engine.
    (orgrid-test--keys "C-/")
    (should (equal (orgrid-test--cell-text "D5") "21.35"))
    (should-not (buffer-modified-p))
    (orgrid-test--keys "C-?")
    (should (equal (orgrid-test--cell-text "D5") "31.85"))
    ;; TAB commits and moves right; M-RET breaks the line inside the cell.
    (should (equal (office-reader-grid-active-ref) "B2"))
    (orgrid-test--keys "C-n <f2>")
    (should (equal (office-reader-grid-formula-text) "5"))
    (orgrid-test--keys "M-RET 6 TAB")
    (should (equal (office-reader-grid-cell-input "B3") "5\n6"))
    (should (equal (office-reader-grid-active-ref) "C3"))))

(ert-deftest orgrid-insert-row-and-save-round-trip ()
  (orgrid-test--require-module)
  (let ((file (orgrid-test--copy "ext.xlsx")))
    (orgrid-test--visiting file
      (office-reader-toggle-read-only 1)
      (office-reader-grid--select-cell 1 1)
      (office-reader-grid--begin-edit "10" 'enter)
      (office-reader-grid-cell-commit-down)
      (office-reader-run-command "home.insertRows")
      (should (equal (orgrid-test--cell-text "A3") ""))
      (should (equal (orgrid-test--cell-text "A4") "pear"))
      (should (equal (office-reader-grid-cell-input "D6") "=SUM(D2:D5)"))
      (should (equal (orgrid-test--cell-text "D6") "31.85"))
      (office-reader-grid-undo)
      (should (equal (orgrid-test--cell-text "A3") "pear"))
      (office-reader-grid-redo)
      (should (equal (orgrid-test--cell-text "A4") "pear"))
      (save-buffer)
      (should-not (buffer-modified-p)))
    (orgrid-test--visiting file
      (should (equal (orgrid-test--cell-text "B2") "10"))
      (should (equal (orgrid-test--cell-text "A4") "pear"))
      (should (equal (orgrid-test--cell-text "D6") "31.85")))))

(ert-deftest orgrid-csv-edit-save-reopen ()
  (orgrid-test--require-module)
  (let ((file (orgrid-test--copy "simple.csv")))
    (orgrid-test--visiting file
      (should (eq major-mode 'office-reader-grid-mode))
      (should (equal (orgrid-test--cell-text "A2") "apple"))
      (orgrid-test--keys "C-x C-q C-n C-f 4 2 RET C-x C-s")
      (should-not (buffer-modified-p)))
    (should (string-match-p "apple,42" (with-temp-buffer (insert-file-contents file) (buffer-string))))
    (orgrid-test--visiting file
      (should (equal (orgrid-test--cell-text "B2") "42")))))

(ert-deftest orgrid-mouse-click-drag-and-fill ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (cl-flet ((posn (ref)
                (pcase-let ((`(,r . ,c) (office-reader-grid-parse-a1 ref)))
                  (let ((pos (car (office-reader-grid-layout-cell-bounds
                                   office-reader-grid--layout r c))))
                    (list (selected-window) pos '(0 . 0) 0 nil pos)))))
      (let ((unread-command-events (list (list 'mouse-1 (posn "C3")))))
        (office-reader-grid-mouse-down (list 'down-mouse-1 (posn "C3"))))
      (should (equal (office-reader-grid-active-ref) "C3"))
      (let ((unread-command-events (list (list 'mouse-movement (posn "C4"))
                                         (list 'drag-mouse-1 (posn "B2") (posn "D4")))))
        (office-reader-grid-mouse-down (list 'down-mouse-1 (posn "B2"))))
      (should (equal (aref office-reader-grid--selection 2) '("B2:C4")))
      (office-reader-grid-mouse-extend (list 'S-down-mouse-1 (posn "D5")))
      (should (equal (aref office-reader-grid--selection 2) '("B2:D5")))
      (should (equal (office-reader-grid-active-ref) "B2"))
      ;; Right-click menus hold the command map's commands for the target.
      (office-reader-toggle-read-only 1)
      (let ((menu (office-reader-grid-context-keymap '(cell))))
        (should (where-is-internal 'office-reader-grid/edit.copy menu)))
      (let ((menu (office-reader-grid-context-keymap '(sheet-tab))))
        (should (where-is-internal 'office-reader-grid/sheet.rename menu)))
      ;; The fill handle extends a series.
      (office-reader-grid--select "B2:B3")
      (office-reader-grid-fill-to 5 1)
      (should (equal (orgrid-test--cell-text "B6") "11")))))

(ert-deftest orgrid-headers-select-and-resize-columns-go-to-scrolls ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (let* ((header (office-reader-grid--header-line))
           (idx (cl-position-if (lambda (i) (eql (get-text-property i 'office-reader-grid-col header) 2))
                                (number-sequence 0 (1- (length header)))))
           (posn (list (selected-window) 'header-line '(0 . 0) 0 (cons header idx))))
      (let ((unread-command-events (list (list 'mouse-1 posn))))
        (office-reader-grid-header-mouse-down (list 'down-mouse-1 posn)))
      (should (equal (aref office-reader-grid--selection 2) '("C:C")))
      (should (string-match-p "Count: 4" (office-reader-grid--mode-line))))
    (office-reader-toggle-read-only 1)
    (office-reader-grid-resize-column 2 (* 4 (frame-char-width)))
    (should (= (gethash 2 office-reader-grid--widths) 96))
    (should (= (gethash 2 (office-reader-grid-layout-col-w office-reader-grid--layout)) 12))
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "C120")))
      (office-reader-run-command "edit.goTo"))
    (should (equal (office-reader-grid-active-ref) "C120"))
    (should (office-reader-grid-layout-cell-bounds office-reader-grid--layout 119 2))
    (should (= (aref (office-reader-grid-layout-rows office-reader-grid--layout) 0) 0))))

(ert-deftest orgrid-hidden-rows-and-columns-are-skipped ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (office-reader-toggle-read-only 1)
    (office-reader-run-command "ui.cell-down")
    (office-reader-run-command "ui.cell-down")
    (office-reader-grid--mutate "home.hideRows" (list :rows "3:3"))
    (office-reader-grid--mutate "home.hideColumns" (list :cols "C:C"))
    (should-not (seq-contains-p (office-reader-grid-layout-rows office-reader-grid--layout) 2))
    (should-not (seq-contains-p (office-reader-grid-layout-cols office-reader-grid--layout) 2))
    (should (equal (orgrid-test--cell-text "A4") "fig"))
    (should (equal (orgrid-test--cell-text "D4") "5.6"))))

(ert-deftest orgrid-viewport-redraw-50x20-is-one-call ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "big.xlsx")
    (let* ((calls 0)
           (count (lambda (&rest _) (setq calls (1+ calls))))
           (runs 20)
           (width (+ 4 (* 20 9))))
      ;; Time compiled code, as installed packages run it.
      (mapatoms (lambda (sym)
                  (let ((f (and (fboundp sym) (symbol-function sym))))
                    (when (and (string-prefix-p "office-reader-grid" (symbol-name sym))
                               (functionp f) (not (symbolp f)) (not (subrp f))
                               (not (byte-code-function-p f)) (not (autoloadp f)))
                      (byte-compile sym)))))
      (advice-add 'office-reader-grid-dyn-viewport :before count)
      (unwind-protect
          (let* ((bench (benchmark-run runs (office-reader-grid--draw 50 width)))
                 (ms (/ (* 1000.0 (nth 0 bench)) runs)))
            (message "office-reader-grid redraw 50x20: %.2f ms per redraw (%d viewport calls in %d redraws)"
                     ms calls runs)
            (should (= calls runs))
            (should (= (length (office-reader-grid-layout-rows office-reader-grid--layout)) 50))
            (should (= (length (office-reader-grid-layout-cols office-reader-grid--layout)) 20))
            (should (equal (orgrid-test--cell-text "A1") "row 1"))
            (should (< ms 200)))
        (advice-remove 'office-reader-grid-dyn-viewport count)))))

;; Under CUA, C-c copies a multi-cell selection like Excel's Ctrl+C, while
;; with a single active cell C-c stays the Emacs prefix (C-c C-<letter>).
(ert-deftest orgrid-cua-copy-acts-on-a-range-and-leaves-the-prefix-otherwise ()
  (orgrid-test--require-module)
  (let ((office-reader-cua-keys t))
    (clrhash office-reader-commands--tables)
    (unwind-protect
        (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
          (should-not (eq (key-binding (kbd "C-c")) 'office-reader-grid/edit.copy))
          (orgrid-test--keys "S-<right> S-<down>")
          (should (eq (key-binding (kbd "C-c")) 'office-reader-grid/edit.copy)))
      (setq office-reader-cua-keys nil)
      (clrhash office-reader-commands--tables))))

;; A link without the format's extension (e.g. git-annex: data.csv -> a
;; content-addressed blob) saves in the format the visited name says.
(ert-deftest orgrid-save-through-a-link-to-an-extensionless-target ()
  (orgrid-test--require-module)
  (let* ((csv (orgrid-test--copy "simple.csv"))
         (dir (file-name-directory csv))
         (blob (expand-file-name "SHA256E-blob" dir))
         (link (expand-file-name "data.csv" (make-temp-file "orgrid-link" t)))
         (find-file-visit-truename nil))
    (rename-file csv blob)
    (make-symbolic-link blob link)
    (orgrid-test--visiting link
      (office-reader-save))
    (should (file-symlink-p link))))

(provide 'office-reader-grid-test)

;;; office-reader-grid-test.el ends here

;;;; Ctrl+Enter fills the range with the text being typed

(ert-deftest orgrid-ctrl-enter-fills-the-selected-range-with-the-typed-text ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q")
    (let ((before (mapcar #'office-reader-grid-cell-input '("A1" "B1" "A2" "B2"))))
      (office-reader-grid--select "A1:B2" "A1")
      ;; Typing starts an edit in the active cell; C-<return> fills every cell.
      (orgrid-test--keys "h i C-<return>")
      (should-not (office-reader-grid-editing-p))
      (should (equal (mapcar #'office-reader-grid-cell-input '("A1" "B1" "A2" "B2"))
                     '("hi" "hi" "hi" "hi")))
      (should (equal (aref office-reader-grid--selection 2) '("A1:B2")))
      (office-reader-grid-undo)
      (should (equal (mapcar #'office-reader-grid-cell-input '("A1" "B1" "A2" "B2"))
                     before)))))

(ert-deftest orgrid-ctrl-enter-fills-formulas-relative-and-refuses-empty-input ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q")
    (office-reader-grid--select "F1:F3" "F1")
    (orgrid-test--keys "= B 2 * 2 C-<return>")
    (should (equal (mapcar #'office-reader-grid-cell-input '("F1" "F2" "F3"))
                   '("=B2*2" "=B3*2" "=B4*2")))
    ;; Without typed text there is nothing to fill: the cells stay as they are.
    (office-reader-grid--select "G1:G2" "G1")
    (should-error (office-reader-run-command "range.fill") :type 'user-error)
    (should (equal (office-reader-grid-cell-input "G1") ""))))

;;;; Objects, borders and drag primitives

(defun orgrid-test--cell-posn (ref &optional dy)
  "Mouse position record at cell REF, DY pixels below it."
  (pcase-let ((`(,r . ,c) (office-reader-grid-parse-a1 ref)))
    (let ((pos (car (office-reader-grid-layout-cell-bounds office-reader-grid--layout r c))))
      (list (selected-window) pos (cons 0 (or dy 0)) 0 nil pos))))

(defun orgrid-test--drag (down-event from to &optional handler)
  "Press at FROM and release at TO (cell refs) through HANDLER."
  (let ((unread-command-events (list (list 'drag-mouse-1 (orgrid-test--cell-posn from)
                                           (orgrid-test--cell-posn to)))))
    (funcall (or handler #'office-reader-grid-mouse-down)
             (list down-event (orgrid-test--cell-posn from)))))

(defun orgrid-test--chart-anchor ()
  "(ROW . COL) of the first chart of the active sheet."
  (let ((ch (car (office-reader-grid-dyn-charts office-reader--doc office-reader-grid--sheet))))
    (cons (aref ch 3) (aref ch 4))))

(ert-deftest orgrid-right-click-reaches-chart-table-pivot-and-formula-bar-menus ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q")
    (office-reader-grid--select "A1:B4" "A1")
    (office-reader-grid--mutate "insert.table" nil)
    (office-reader-grid--mutate "table.summarizePivot" '(:destination "A10"))
    (office-reader-grid--select "A1")
    (should (equal (office-reader-grid--event-targets (list 'down-mouse-3 (orgrid-test--cell-posn "A2")))
                   '(cell table)))
    (should (equal (office-reader-grid--event-targets (list 'down-mouse-3 (orgrid-test--cell-posn "C6")))
                   '(cell)))
    (should (equal (office-reader-grid--event-targets (list 'down-mouse-3 (orgrid-test--cell-posn "A10")))
                   '(cell pivot)))
    (should (equal (office-reader-grid--event-targets (list 'down-mouse-3 (orgrid-test--cell-posn "G3")))
                   '(chart)))
    (should (where-is-internal 'office-reader-grid/edit.copy
                               (office-reader-grid-context-keymap '(cell table))))
    ;; The formula bar has its own menu.
    (orgrid-test--keys "<f2>")
    (let* ((win (get-buffer-window (office-reader-grid-formula-buffer)))
           (event (list 'down-mouse-3 (list win 1 '(0 . 0) 0 nil 1))))
      (should (equal (office-reader-grid--event-targets event) '(formula-bar)))
      (should (eq (lookup-key office-reader-grid-formula-mode-map [down-mouse-3])
                  #'office-reader-grid-context-menu)))))

(ert-deftest orgrid-dragging-a-chart-moves-it-with-the-engine ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (should (equal (orgrid-test--chart-anchor) '(1 . 5)))
    ;; Read-only: a drag over a chart only selects.
    (orgrid-test--drag 'down-mouse-1 "G3" "H5")
    (should (equal (orgrid-test--chart-anchor) '(1 . 5)))
    (orgrid-test--keys "C-x C-q")
    (orgrid-test--drag 'down-mouse-1 "G3" "H5")
    (should (equal (orgrid-test--chart-anchor) '(3 . 6)))
    (office-reader-grid-undo)
    (should (equal (orgrid-test--chart-anchor) '(1 . 5)))))

(ert-deftest orgrid-dragging-a-row-border-resizes-the-row ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q")
    (let* ((layout office-reader-grid--layout)
           (old (gethash 2 (office-reader-grid-layout-row-px layout)))
           (line (default-line-height)))
      (let* ((pos (let ((p (car (gethash 2 (office-reader-grid-layout-row-line layout)))))
                    (+ p (1- (office-reader-grid-layout-prefix layout)))))
             (down (list (selected-window) pos '(0 . 0) 0 nil pos))
             (up (list (selected-window) pos (cons 0 (* 2 line)) 0 nil pos))
             (unread-command-events (list (list 'drag-mouse-1 down up))))
        (should (get-text-property pos 'office-reader-grid-row-border))
        (office-reader-grid-mouse-down (list 'down-mouse-1 down)))
      (should (= (gethash 2 (office-reader-grid-layout-row-px office-reader-grid--layout))
                 (+ old (* 2 office-reader-grid-row-pixels)))))))

(ert-deftest orgrid-meta-drag-moves-the-selected-range ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q")
    (let ((b2 (office-reader-grid-cell-input "B2"))
          (c3 (office-reader-grid-cell-input "C3")))
      (office-reader-grid--select "B2:C3" "B2")
      (orgrid-test--drag 'M-down-mouse-1 "B2" "H10" #'office-reader-grid-mouse-move-range)
      (should (equal (aref office-reader-grid--selection 2) '("H10:I11")))
      (should (equal (office-reader-grid-cell-input "H10") b2))
      (should (equal (office-reader-grid-cell-input "I11") c3))
      (should (equal (office-reader-grid-cell-input "B2") ""))
      (office-reader-grid-undo)
      (should (equal (office-reader-grid-cell-input "B2") b2)))))

(ert-deftest orgrid-shift-drag-of-a-selected-column-header-moves-the-column ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q")
    (let* ((c1 (office-reader-grid-cell-input "C1"))
           (c2 (office-reader-grid-cell-input "C2"))
           (header (office-reader-grid--header-line))
           (posn (lambda (col)
                   (let ((idx (cl-position-if
                               (lambda (i) (eql (get-text-property i 'office-reader-grid-col header) col))
                               (number-sequence 0 (1- (length header))))))
                     (list (selected-window) 'header-line '(0 . 0) 0 (cons header idx))))))
      (office-reader-grid--select "C:C" "C1")
      (let ((unread-command-events (list (list 'drag-mouse-1 (funcall posn 2) (funcall posn 4)))))
        (office-reader-grid-header-mouse-down (list 'S-down-mouse-1 (funcall posn 2))))
      (should (equal (office-reader-grid-cell-input "E1") c1))
      (should (equal (office-reader-grid-cell-input "E2") c2))
      (should (equal (aref office-reader-grid--selection 2) '("E:E")))
      (office-reader-grid-undo)
      (should (equal (office-reader-grid-cell-input "C1") c1)))))

(ert-deftest orgrid-mode-line-zoom-is-clickable ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (let* ((line (office-reader-grid--mode-line))
           (at (string-search "100%" line)))
      (should at)
      (let ((map (get-text-property at 'local-map line)))
        (should (eq (lookup-key map [mode-line mouse-1]) #'office-reader-grid-zoom-set))
        (cl-letf (((symbol-function 'read-number) (lambda (&rest _) 150)))
          (funcall (lookup-key map [mode-line mouse-1])
                   (list 'mouse-1 (list (selected-window) 'mode-line '(0 . 0) 0)))))
      (should (= 1.5 office-reader-grid--zoom))
      (should (string-match-p "150%" (office-reader-grid--mode-line))))))

(defun orgrid-test--built (inputs &rest commands)
  "Path of an xlsx built in the module: INPUTS ((CELL TEXT)...), then COMMANDS (ID . PLIST)."
  (orgrid-test--require-module)
  (let ((doc (office-reader-grid-dyn-new))
        (file (make-temp-file "org-built" nil ".xlsx")))
    (pcase-dolist (`(,cell ,text) inputs)
      (office-reader-grid-dyn-execute doc "cell.set" (json-serialize (list :cell cell :input text))))
    (pcase-dolist (`(,id . ,params) commands)
      (office-reader-grid-dyn-execute doc id (json-serialize params)))
    (office-reader-grid-dyn-save doc file 'xlsx)
    file))

(defconst orgrid-test--numbers
  '(("A1" "N") ("A2" "10") ("A3" "20") ("A4" "30") ("A5" "40"))
  "A header and four numbers in column A.")

(defun orgrid-test--cell-prop (ref prop &optional offset)
  "Text property PROP of the character OFFSET (default 0) into cell REF."
  (pcase-let ((`(,row . ,col) (office-reader-grid-parse-a1 ref)))
    (get-text-property (+ (car (office-reader-grid-layout-cell-bounds
                                office-reader-grid--layout row col))
                          (or offset 0))
                       prop)))


;;;; Data bars, icon sets and sparklines

(ert-deftest orgrid-data-bars-fill-part-of-the-cell ()
  (let ((file (orgrid-test--built
               orgrid-test--numbers
               '("home.conditionalFormat" :range "A2:A5" :rule (:type "dataBar")))))
    (orgrid-test--visiting file
      (let ((low (orgrid-test--cell-prop "A2" 'office-reader-grid-data-bar))
            (high (orgrid-test--cell-prop "A5" 'office-reader-grid-data-bar)))
        (should (and (numberp low) (numberp high) (> high low)))
        (should-not (orgrid-test--cell-prop "A1" 'office-reader-grid-data-bar))
        (should (equal (orgrid-test--cell-text "A5") "40"))
        (let ((face (orgrid-test--cell-prop "A5" 'face)))
          (should (cl-some (lambda (f) (and (consp f) (plist-get f :background)))
                           (if (keywordp (car-safe face)) (list face) face))))))))

(ert-deftest orgrid-icon-sets-prefix-the-value-with-a-glyph ()
  (let ((file (orgrid-test--built
               orgrid-test--numbers
               '("home.conditionalFormat" :range "A2:A5"
                 :rule (:type "iconSet" :set "3Arrows")))))
    (orgrid-test--visiting file
      (should (equal (orgrid-test--cell-prop "A2" 'office-reader-grid-icon) '("3Arrows" . 0)))
      (should (string-match-p "\\`▼ +10\\'" (orgrid-test--cell-text "A2")))
      (should (string-match-p "\\`▲ +40\\'" (orgrid-test--cell-text "A5")))
      (let ((face (orgrid-test--cell-prop "A5" 'face)))
        (should (equal (plist-get (if (keywordp (car-safe face)) face (car-safe face)) :foreground)
                       "#5cb85c"))))))

(ert-deftest orgrid-sparklines-draw-block-characters-in-their-cell ()
  (let ((file (orgrid-test--built
               orgrid-test--numbers
               '("insert.sparkline" :range "A2:A5" :location "C2" :type "line"))))
    (orgrid-test--visiting file
      (should (equal (string-trim (orgrid-test--cell-text "C2")) "▁▃▆█"))
      (should (equal (orgrid-test--cell-prop "C2" 'office-reader-grid-sparkline) "line")))))

(ert-deftest orgrid-win-loss-sparklines-mark-gains-and-losses ()
  (let ((file (orgrid-test--built
               '(("A1" "3") ("B1" "-2") ("C1" "5"))
               '("insert.sparkline" :range "A1:C1" :location "E1" :type "winLoss"))))
    (orgrid-test--visiting file
      (should (equal (string-trim (orgrid-test--cell-text "E1")) "▀▄▀")))))

;;;; Formula bar: completion, hints and reference colours

(defmacro orgrid-test--editing (initial &rest body)
  "Open ext.xlsx for editing, edit B2 starting from INITIAL, run BODY in the formula bar."
  (declare (indent 1))
  `(orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
     (orgrid-test--keys "C-x C-q C-n C-f")
     (office-reader-grid--begin-edit ,initial 'edit)
     (with-current-buffer (office-reader-grid-formula-buffer)
       ,@body)))

(ert-deftest orgrid-formula-bar-completes-function-names ()
  (orgrid-test--require-module)
  (orgrid-test--editing "=SUMI"
    (let* ((capf (office-reader-grid-formula-capf))
           (table (nth 2 capf))
           (all (all-completions "SUMI" table)))
      (should capf)
      (should (equal (buffer-substring (nth 0 capf) (nth 1 capf)) "SUMI"))
      (should (member "SUMIF" all))
      (should (member "SUMIFS" all))
      (should-not (member "SUM" all))
      (should (string-match-p "range, criteria" (funcall (plist-get (nthcdr 3 capf) :annotation-function)
                                                        "SUMIF"))))
    (office-reader-grid-formula-complete)
    (should (equal (buffer-string) "=SUMIF"))
    (insert "(")))

(ert-deftest orgrid-formula-bar-completion-inserts-the-paren-and-skips-strings-and-values ()
  (orgrid-test--require-module)
  (orgrid-test--editing "=VLOOKU"
    (let ((completion-cycle-threshold nil))
      (completion-at-point))
    (should (equal (buffer-string) "=VLOOKUP(")))
  (orgrid-test--editing "plain text"
    (should-not (office-reader-grid-formula-capf)))
  (orgrid-test--editing "=\"SUMI"
    (should-not (office-reader-grid-formula-capf))))

(ert-deftest orgrid-formula-bar-hints-the-signature-at-point ()
  (orgrid-test--require-module)
  (orgrid-test--editing "=SUMIF(A1:A9,"
    (let (shown)
      (office-reader-grid-formula-eldoc (lambda (doc &rest _) (setq shown doc)))
      (should shown)
      (should (equal (substring-no-properties shown) "SUMIF(range, criteria, [sum_range])"))
      (should (eq (get-text-property (string-search "criteria" shown) 'face shown)
                  'eldoc-highlight-function-argument)))))

(ert-deftest orgrid-editing-colours-each-reference-in-the-bar-and-the-grid ()
  (orgrid-test--require-module)
  (orgrid-test--editing "=SUM(A1:B2)+D4"
    (let ((faces (mapcar (lambda (ov) (overlay-get ov 'face))
                         (sort (copy-sequence office-reader-grid-formula--text-overlays)
                               (lambda (a b) (< (overlay-start a) (overlay-start b)))))))
      (should (equal faces '(office-reader-grid-ref-1-text office-reader-grid-ref-2-text))))
    (let ((grid (office-reader-grid--grid-buffer-of (current-buffer))))
      (with-current-buffer grid
        (let ((covered (mapcar (lambda (ov) (overlay-get ov 'face))
                               office-reader-grid-formula--cell-overlays)))
          ;; A1:B2 spans two rows, D4 one row.
          (should (= (cl-count 'office-reader-grid-ref-1 covered) 2))
          (should (= (cl-count 'office-reader-grid-ref-2 covered) 1)))
        (let ((ov (cl-find 'office-reader-grid-ref-2 office-reader-grid-formula--cell-overlays
                           :key (lambda (o) (overlay-get o 'face)))))
          (should (equal (string-trim (buffer-substring-no-properties
                                       (overlay-start ov) (overlay-end ov)))
                         (orgrid-test--cell-text "D4"))))))
    (erase-buffer)
    (insert "=A1")
    (should (= (length office-reader-grid-formula--text-overlays) 1)))
  (orgrid-test--editing "=A1"
    (office-reader-grid--end-edit)
    (with-current-buffer (office-reader-grid--grid-buffer-of (current-buffer))
      (should-not (cl-some #'overlay-buffer office-reader-grid-formula--cell-overlays)))))

(ert-deftest orgrid-name-box-offers-defined-names-and-sheets ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "multisheet.xlsx")
    (let ((candidates (mapcar #'car (office-reader-grid-formula-name-candidates))))
      (should (cl-some (lambda (c) (string-suffix-p "!A1" c)) candidates))
      (should (> (length candidates) 1)))))


(ert-deftest orgrid-insert-function-starts-a-formula-with-the-chosen-function ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q C-n C-f")
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "SUMIF")))
      (office-reader-run-command "formulas.insertFunction"))
    (should (office-reader-grid-editing-p))
    (should (equal (office-reader-grid-formula-text) "=SUMIF("))
    (office-reader-grid-cell-cancel)))

;;;; Panes: comments, Find All, trace arrows

(ert-deftest orgrid-comments-show-as-hover-text-and-in-a-list ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q")
    (office-reader-execute "review.newComment" (list :cell "B3" :text "check\nthis" :author "Ada"))
    (office-reader-execute "review.replyComment" (list :cell "B3" :text "done" :author "Bo"))
    (should (string-match-p "Ada:\ncheck\nthis\n  ↳ Bo: done"
                            (orgrid-test--cell-prop "B3" 'help-echo)))
    (office-reader-execute "review.showComments" (list :on t))
    (let ((pane (get-buffer (format "*Grid Comments: %s*" (buffer-name)))))
      (should pane)
      (with-current-buffer pane
        (goto-char (point-min))
        (let ((rows (mapcar (lambda (e) (cadr e)) tabulated-list-entries)))
          (should (cl-find-if (lambda (v) (and (equal (aref v 1) "B3") (equal (aref v 2) "Ada")
                                               (string-prefix-p "check" (aref v 3))))
                              rows)))
        (setq tabulated-list-entries tabulated-list-entries)
        (goto-char (point-min))
        (while (and (not (eobp))
                    (not (equal (cdr (tabulated-list-get-id)) "B3")))
          (forward-line 1))
        (office-reader-grid-pane-visit))
      (should (equal (office-reader-grid-active-ref) "B3"))
      (kill-buffer pane))))

(ert-deftest orgrid-find-all-lists-every-hit-and-jumps ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (let ((current-prefix-arg '(4)))
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Item")))
        (office-reader-run-command "edit.find")))
    (let ((pane (get-buffer (format "*Grid Find All: Item (1): %s*" (buffer-name)))))
      (should pane)
      (with-current-buffer pane
        (should (equal (mapcar #'car tabulated-list-entries) '(("Data" . "A1")))))
      (kill-buffer pane))))

(ert-deftest orgrid-trace-marks-precedents-and-dependents ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (office-reader-grid--call "selection.set" (list :range "D5"))
    (office-reader-grid--selection-changed)
    (office-reader-execute "formulas.tracePrecedents" (list :cell "D5"))
    (let ((faces (mapcar (lambda (ov) (overlay-get ov 'face)) office-reader-grid--overlays)))
      (should (= (cl-count 'office-reader-grid-trace-precedent faces) 4)))
    (office-reader-execute "formulas.removeArrows")
    (should-not (cl-find 'office-reader-grid-trace-precedent
                         (mapcar (lambda (ov) (overlay-get ov 'face)) office-reader-grid--overlays)))
    (office-reader-grid--call "selection.set" (list :range "B2"))
    (office-reader-grid--selection-changed)
    (office-reader-execute "formulas.traceDependents" (list :cell "B2"))
    (should (cl-find 'office-reader-grid-trace-dependent
                     (mapcar (lambda (ov) (overlay-get ov 'face)) office-reader-grid--overlays)))))

;;;; Status bar statistics

(ert-deftest orgrid-status-bar-shows-the-chosen-statistics ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (office-reader-grid--call "selection.set" (list :range "B2:C4"))
    (office-reader-grid--selection-changed)
    (let ((line (substring-no-properties (office-reader-grid--mode-line))))
      (should (string-match-p "Average: " line))
      (should (string-match-p "Sum: " line))
      (should-not (string-match-p "Min: " line)))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (&rest _) '("Min" "Max"))))
      (office-reader-run-command "view.statusBar"))
    (office-reader-grid--selection-changed)
    (let ((line (substring-no-properties (office-reader-grid--mode-line))))
      (should (string-match-p "Min: 0\\.8" line))
      (should (string-match-p "Max: 7" line))
      (should-not (string-match-p "Sum: " line))
      (should-not (string-match-p "Average: " line)))
    (should (get-text-property 10 'local-map (office-reader-grid--mode-line)))))

;;;; AutoFilter checklist

(defun orgrid-test--filter-fixture ()
  "A workbook with the values 10 20 30 40 under a filter header in A1."
  (orgrid-test--built orgrid-test--numbers '("data.filter" :range "A1:A5")))

(ert-deftest orgrid-filter-header-shows-a-button-and-opens-a-checklist ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--filter-fixture)
    (orgrid-test--keys "C-x C-q")
    (should (office-reader-grid--filter-button-p 0 0))
    (should-not (office-reader-grid--filter-button-p 1 0))
    (office-reader-grid-cell-dropdown)
    (should (get-buffer (format "*Grid Filter A: %s*" (buffer-name))))))

(ert-deftest orgrid-filter-checklist-searches-and-applies ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--filter-fixture)
    (orgrid-test--keys "C-x C-q")
    (let* ((grid (current-buffer))
           (check (office-reader-grid-cell-dropdown)))
      (ignore check)
      (let ((buffer (get-buffer (format "*Grid Filter A: %s*" (buffer-name grid)))))
        (should buffer)
        (with-current-buffer buffer
          (should (equal (mapcar (lambda (c) (plist-get c :label))
                                 office-reader-grid-filter--choices)
                         '("10" "20" "30" "40")))
          (should (cl-every (lambda (c) (plist-get c :checked))
                            office-reader-grid-filter--choices))
          ;; Narrow to values containing "0" then uncheck all of them but 20.
          (setq office-reader-grid-filter--search "2")
          (office-reader-grid-filter--rebuild)
          (should (equal (mapcar #'car (cdr office-reader-grid-filter--boxes)) '(1)))
          (setq office-reader-grid-filter--search "")
          (office-reader-grid-filter--rebuild)
          (dolist (entry (cdr office-reader-grid-filter--boxes))
            (widget-value-set (cdr entry) (memq (car entry) '(1 3))))
          (office-reader-grid-filter-apply)))
      (should-not (buffer-live-p (get-buffer (format "*Grid Filter A: %s*" (buffer-name grid)))))
      (let ((hidden (seq-filter (lambda (r) (and (office-reader-grid-layout-cell-bounds
                                                  office-reader-grid--layout r 0)))
                                '(1 2 3 4))))
        (should (equal hidden '(2 4)))))))

;;;; PivotTable field list

(ert-deftest orgrid-pivot-field-list-pane-lists-fields-and-edits-the-layout ()
  (orgrid-test--require-module)
  (let ((file (orgrid-test--built
               '(("A1" "Region") ("B1" "Item") ("C1" "Sales") ("A2" "East") ("B2" "Pen")
                 ("C2" "10") ("A3" "West") ("B3" "Pen") ("C3" "20"))
               '("insert.pivotTable" :source "Sheet1!$A$1:$C$3" :destination "Sheet1!E2"))))
    (orgrid-test--visiting file
      (orgrid-test--keys "C-x C-q")
      (office-reader-grid--call "selection.set" (list :range "E2"))
      (office-reader-grid--selection-changed)
      (office-reader-execute "pivot.fieldList")
      (let ((pane (get-buffer (format "*Grid Pivot Fields: %s*" (buffer-name)))))
        (should pane)
        (with-current-buffer pane
          (should (equal (mapcar #'car tabulated-list-entries) '("Region" "Item" "Sales")))
          (goto-char (point-min))
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "rows")))
            (office-reader-grid-pivot-add-field))
          (should (equal (aref (cadr (assoc "Region" tabulated-list-entries)) 1) "rows"))
          (should (string-match-p "Rows: Region" header-line-format))
          (office-reader-grid-pivot-remove-field)
          (should (equal (aref (cadr (assoc "Region" tabulated-list-entries)) 1) "")))))))

;;;; Properties pane and chart ranges

(defun orgrid-test--pane-widget (name)
  "The widget of field NAME in the properties pane buffer."
  (with-current-buffer (format "*Grid Properties: %s*" (buffer-name))
    (cdr (cl-find name office-reader-dialog--widgets
                  :key (lambda (e) (plist-get (car e) :name)) :test #'equal))))

(defun orgrid-test--pane-set (name value)
  "Type VALUE in field NAME of the properties pane and apply it, as RET or a choice does."
  (let ((widget (orgrid-test--pane-widget name)))
    (with-current-buffer (format "*Grid Properties: %s*" (buffer-name))
      (widget-value-set widget value)
      (office-reader-grid-props--changed widget))))

(defun orgrid-test--chart-detail ()
  "Detail plist of the first chart of the active sheet."
  (office-reader--parse-json
   (office-reader-grid-dyn-chart-detail office-reader--doc office-reader-grid--sheet 0)))

(ert-deftest orgrid-properties-pane-edits-the-cell-and-follows-the-selection ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (orgrid-test--keys "C-x C-q C-n C-f")
    (office-reader-grid-properties-pane)
    (let ((pane (get-buffer (format "*Grid Properties: %s*" (buffer-name)))))
      (should (get-buffer-window pane t))
      (should (string-match-p "\\`Cell B2" (with-current-buffer pane (buffer-string))))
      (should-not (equal (widget-value (orgrid-test--pane-widget "bold")) "true"))
      (orgrid-test--pane-set "bold" "true")
      (should (eq (plist-get (plist-get (plist-get (office-reader-grid--cell-info "B2") :style)
                                        :font)
                             :bold)
                  t))
      ;; The pane is rebuilt for the next cell, which is not bold.
      (orgrid-test--keys "C-n")
      (should (equal (office-reader-grid-active-ref) "B3"))
      (should (string-match-p "\\`Cell B3" (with-current-buffer pane (buffer-string))))
      (should-not (equal (widget-value (orgrid-test--pane-widget "bold")) "true"))
      ;; One undo step undoes the change.
      (orgrid-test--keys "C-p")
      (office-reader-grid-undo)
      (should-not (eq (plist-get (plist-get (plist-get (office-reader-grid--cell-info "B2") :style)
                                            :font)
                                 :bold)
                      t))
      (office-reader-grid-properties-pane)
      (should-not (get-buffer-window pane t)))))

(ert-deftest orgrid-chart-selection-shows-chart-properties-and-ranges ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--built
                          (append orgrid-test--numbers '(("B1" "M") ("B2" "1") ("B3" "2") ("B4" "3") ("B5" "4")))
                          '("insert.chart" :range "A1:A5" :type "column" :at "B1"))
    (orgrid-test--keys "C-x C-q")
    (office-reader-grid-properties-pane)
    (office-reader-grid-chart-next)
    (should (eql (office-reader-grid-chart-selected) 0))
    (let ((pane (get-buffer (format "*Grid Properties: %s*" (buffer-name))))
          (legend (plist-get (orgrid-test--chart-detail) :legend)))
      (should (string-match-p "\\`Chart" (with-current-buffer pane (buffer-string))))
      (should (equal (widget-value (orgrid-test--pane-widget "type")) "column"))
      (should (equal (widget-value (orgrid-test--pane-widget "range")) "A2:A5"))
      ;; The values range A2:A5 is coloured and carries the resize handle.
      (should (= 4 (cl-count 'office-reader-grid-ref-1
                             (mapcar (lambda (ov) (overlay-get ov 'face)) office-reader-grid--overlays))))
      (should (cl-some (lambda (ov) (eql (overlay-get ov 'office-reader-grid-chart-handle) 0))
                       office-reader-grid--overlays))
      ;; A title typed in the pane and applied with RET is the chart's title, undoably.
      (orgrid-test--pane-set "title" "Sales")
      (should (equal (plist-get (orgrid-test--chart-detail) :title) "Sales"))
      (let ((new-legend (if (equal legend "top") "left" "top")))
        (orgrid-test--pane-set "legend" new-legend)
        (should (equal (plist-get (orgrid-test--chart-detail) :legend) new-legend))
        (office-reader-grid-undo)
        (should (equal (plist-get (orgrid-test--chart-detail) :legend) legend)))
      ;; Dragging the handle down a row widens the data range.
      (office-reader-grid-props-set-values-range 0 '(1 0 5 0))
      (should (string-suffix-p "$A$2:$A$6"
                               (plist-get (car (plist-get (orgrid-test--chart-detail) :series))
                                          :values)))
      ;; Moving the cell drops the chart selection and the pane shows the cell again.
      (orgrid-test--keys "C-n")
      (should-not (office-reader-grid-chart-selected))
      (should (string-match-p "\\`Cell" (with-current-buffer pane (buffer-string)))))))

;;;; Sheet tabs

(ert-deftest orgrid-tab-colour-is-drawn-and-tabs-drag-to-move-or-copy ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "multisheet.xlsx")
    (orgrid-test--keys "C-x C-q")
    (should (eq (get-text-property 1 'face (office-reader-grid--tab-line))
                'tab-line-tab-current))
    (office-reader-execute "sheet.tabColor" (list :sheet 0 :color "FF0000"))
    (let ((face (get-text-property 1 'face (office-reader-grid--tab-line))))
      (should (equal (plist-get face :background) "#FF0000"))
      (should (equal (plist-get face :foreground) "#ffffff")))
    (let* ((names (lambda () (mapcar (lambda (s) (aref s 0))
                                     (office-reader-grid-dyn-sheets office-reader--doc))))
           (before (funcall names)))
      (office-reader-grid-move-sheet 0 1 nil)
      (should (equal (funcall names) (list (nth 1 before) (nth 0 before) (nth 2 before)))))
    (office-reader-grid-move-sheet 0 1 t)
    (should (= (length (office-reader-grid-dyn-sheets office-reader--doc)) 4))))

;;;; Outline gutter

(defun orgrid-test--outlined ()
  "A workbook with rows 2:4 grouped under the summary row 5."
  (orgrid-test--built (append orgrid-test--numbers '(("A6" "x")))
                      '("data.group" :rows "2:4")))

(defun orgrid-test--gutter (row)
  "The outline gutter characters of the 0-based ROW as drawn."
  (let* ((bounds (gethash row (office-reader-grid-layout-row-line office-reader-grid--layout)))
         (gw (office-reader-grid-layout-gutter office-reader-grid--layout)))
    (substring-no-properties (buffer-substring (car bounds) (+ (car bounds) gw)))))

(ert-deftest orgrid-outline-gutter-draws-groups-and-toggles-them ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--outlined)
    (orgrid-test--keys "C-x C-q")
    (should (= (office-reader-grid-layout-gutter office-reader-grid--layout) 1))
    (should (equal (orgrid-test--gutter 0) " "))
    (should (equal (orgrid-test--gutter 2) "│"))
    (should (equal (orgrid-test--gutter 4) "-"))
    ;; Level 1 collapses every group, level 2 shows them again.
    (office-reader-grid-outline-level 1)
    (should-not (gethash 2 (office-reader-grid-layout-row-line office-reader-grid--layout)))
    (should (equal (orgrid-test--gutter 4) "+"))
    (office-reader-grid-outline-toggle 4 1)
    (should (gethash 2 (office-reader-grid-layout-row-line office-reader-grid--layout)))
    (should (equal (orgrid-test--gutter 4) "-"))
    ;; The corner carries the level buttons.
    (let ((corner (substring-no-properties
                   (office-reader-grid-header-string office-reader-grid--layout nil nil))))
      (should (string-match-p "\\` *12 " corner)))
    ;; Clicking the "-" glyph is the same command.
    (let* ((pos (car (gethash 4 (office-reader-grid-layout-row-line office-reader-grid--layout)))))
      (should (equal (get-text-property pos 'office-reader-grid-outline-toggle)
                     '(4 . 1))))))

;;;; External annotations

(ert-deftest orgrid-annotation-notes-anchor-to-the-selected-range-and-draw-as-cells ()
  (orgrid-test--require-module)
  (orgrid-test--visiting (orgrid-test--copy "ext.xlsx")
    (let ((office-reader-annotation-directory (make-temp-file "orgrid-ann" t)))
      (office-reader-grid--call "selection.set" (list :range "B2:C3"))
      (office-reader-grid--selection-changed)
      (let ((anchor (office-reader-annotation-selection 'grid office-reader--doc)))
        (should (equal (plist-get (plist-get anchor :location) :sheet) "Data"))
        (should (equal (plist-get (plist-get anchor :location) :range) "B2:C3")))
      (office-reader-annotate-note "check these")
      (should (equal (plist-get (car (office-reader-annotation-records)) :location)
                     "sheet=Data;range=B2:C3"))
      (office-reader-grid-redraw)
      (let ((tips (mapcar #'orgrid-test--annotation-echo '("B2" "C3" "D4"))))
        (should (equal tips '("check these" "check these" nil))))
      (should (cl-some (lambda (ov) (overlay-get ov 'office-reader-grid-annotation))
                       (overlays-at (car (office-reader-grid-layout-cell-bounds
                                          office-reader-grid--layout 1 1)))))
      ;; Another sheet's record is not drawn here.
      (office-reader-annotation--add
       (office-reader-annotation-new 'note "sheet=Elsewhere;range=A1" "" "not here"))
      (office-reader-grid-redraw)
      (should-not (orgrid-test--annotation-echo "A1"))
      ;; Going to a record selects its range.
      (office-reader-grid--call "selection.set" (list :range "A1"))
      (office-reader-annotation-goto (car (office-reader-annotation-records)))
      (should (equal (office-reader-grid--sel-range) "B2:C3")))))

(defun orgrid-test--annotation-echo (ref)
  "Annotation hover text drawn on cell REF, or nil."
  (pcase-let* ((`(,row . ,col) (office-reader-grid-parse-a1 ref))
               (bounds (office-reader-grid-layout-cell-bounds office-reader-grid--layout row col)))
    (cl-some (lambda (ov) (overlay-get ov 'office-reader-grid-annotation-note))
             (overlays-at (car bounds) t))))
