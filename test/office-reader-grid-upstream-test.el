;;; office-reader-grid-upstream-test.el --- Spreadsheet scenarios from gridcraft's own tests  -*- lexical-binding: t; -*-

;; Scenarios ported from gridcraft's engine tests (crates/engine/src/tests.rs,
;; crates/calc/src/tests.rs, crates/functions/src/**/tests.rs; rev 2acbe102,
;; MIT OR Apache-2.0), run through the Emacs commands: a formula typed into
;; the formula bar and committed shows the value gridcraft's tests expect,
;; entry rules, editing commands, structural edits, sorting, filtering, undo
;; and redo, and save round trips.  The Rust ports of the same upstream files
;; live in rust/grid-dyn/tests/upstream/; docs/plans/2026-12-12-upstream-test-port-grid-deck.md
;; lists what was ported.  Module tests skip when the module is not built unless
;; OFFICE_READER_REQUIRE_MODULES lists "grid".

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-grid)

(defun orgup--require-module ()
  "Load the grid module, or skip unless OFFICE_READER_REQUIRE_MODULES lists grid."
  (let ((ready (or (featurep 'office-reader-grid-dyn) (office-reader-module-path 'grid))))
    (if (member "grid" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-grid-dyn is not built")))
    (office-reader-require-module 'grid)))

(defun orgup--reset-windows ()
  "One window again: side panes closed, the main window selected."
  (dolist (win (window-list nil 'no-minibuf))
    (when (and (window-live-p win) (window-parameter win 'window-side))
      (delete-window win)))
  (select-window (window-main-window))
  (delete-other-windows))

(defun orgup--temp-file (content &optional suffix)
  "A temporary file ending in SUFFIX (default \".csv\") holding CONTENT."
  (let ((file (make-temp-file "orgup" nil (or suffix ".csv"))))
    (with-temp-file file (insert content))
    file))

(defmacro orgup--visiting (file &rest body)
  "Visit FILE in the only window, switch editing on, run BODY, kill the buffer."
  (declare (indent 1))
  `(progn
     (delete-other-windows)
     (let* ((large-file-warning-threshold nil)
            (buf (find-file ,file)))
       (unwind-protect
           (with-current-buffer buf
             (office-reader-grid-redraw)
             (office-reader-toggle-read-only 1)
             ,@body)
         (when (buffer-live-p buf)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))
         (orgup--reset-windows)))))

(defmacro orgup--with-sheet (&rest body)
  "Run BODY editing a new one-cell CSV sheet."
  (declare (indent 0))
  `(progn
     (orgup--require-module)
     (orgup--visiting (orgup--temp-file "x\n") ,@body)))

(defun orgup--select (ref)
  "Make REF the active cell."
  (pcase-let ((`(,row . ,col) (office-reader-grid-parse-a1 ref)))
    (office-reader-grid--select-cell row col)))

(defun orgup--enter (ref text)
  "Type TEXT into cell REF through the formula bar and commit it in place."
  (orgup--select ref)
  (office-reader-grid--begin-edit text 'enter)
  (office-reader-grid-cell-commit))

(defun orgup--fill (ref rows)
  "Type ROWS (a list of lists of strings) with their first cell at REF."
  (pcase-let ((`(,row0 . ,col0) (office-reader-grid-parse-a1 ref)))
    (cl-loop for r from 0 for line in rows
             do (cl-loop for c from 0 for text in line
                         do (orgup--enter (concat (office-reader-grid-column-name (+ col0 c))
                                                  (number-to-string (+ row0 r 1)))
                                          text)))))

(defun orgup--info (ref)
  (office-reader-grid--cell-info ref))

(defun orgup--text (ref)
  "The text the engine shows for REF."
  (plist-get (orgup--info ref) :text))

(defun orgup--number (ref)
  "The number REF holds."
  (let ((info (orgup--info ref)))
    (should (equal (plist-get info :type) "number"))
    (plist-get info :value)))

(defun orgup--input (ref)
  (plist-get (orgup--info ref) :input))

(defun orgup--keys (keys)
  "Type KEYS in the selected window as a user would."
  (let ((buf (current-buffer)))
    (execute-kbd-macro (kbd keys))
    (set-buffer buf)))

(defun orgup--drawn (ref)
  "Trimmed text drawn for REF in the grid buffer."
  (pcase-let* ((`(,row . ,col) (office-reader-grid-parse-a1 ref))
               (bounds (office-reader-grid-layout-cell-bounds office-reader-grid--layout row col)))
    (should bounds)
    (string-trim (buffer-substring-no-properties (car bounds) (cdr bounds)))))

(defun orgup--should-show (ref want)
  "Check REF against WANT: a number within 1e-7 relative, or the exact text."
  (if (numberp want)
      (let ((got (orgup--number ref)))
        (should (<= (abs (- got want)) (* 1e-7 (max 1.0 (abs want))))))
    (should (equal (orgup--text ref) want))))

;;;; Formula bar: typed formula to displayed value

(defconst orgup--data
  '(("A1" . (("3" "4") ("8" "6") ("1" "9")))
    ("D1" . (("2" "7") ("6" "7") ("5" "3")))
    ("G1" . (("1" "2" "3") ("4" "5" "6") ("7" "8" "9")))
    ("K1" . (("a" "1") ("b" "2") ("c" "3") ("d" "4"))))
  "Input blocks the conformance formulas read.")

(defconst orgup--conformance
  '(;; math (crates/functions/src/math/tests.rs)
    ("=SUM(1,2,\"3\",TRUE)" . 7)
    ("=SUMSQ(3,4)" . 25)
    ("=SUMPRODUCT(A1:B3,D1:E3)" . 156)
    ("=SUMPRODUCT(A1:B3)" . 31)
    ("=SUMPRODUCT(3,534,1.1)" . 1762.2)
    ("=ROUND(2.675,2)" . 2.68)
    ("=ROUND(-1.5,0)" . -2)
    ("=ROUND(1234.567,-2)" . 1200)
    ("=ROUND(2.15,1)" . 2.2)
    ("=ROUNDUP(3.2,0)" . 4)
    ("=ROUNDUP(-3.14259,1)" . -3.2)
    ("=ROUNDUP(31415.92654,-2)" . 31500)
    ("=ROUNDDOWN(-3.9,0)" . -3)
    ("=ROUNDDOWN(2.71989,3)" . 2.719)
    ("=SUMX2MY2({2,3,9,1,8,7,5},{6,5,11,7,5,4,4})" . -55)
    ("=SUMX2PY2({2,3,9,1,8,7,5},{6,5,11,7,5,4,4})" . 521)
    ("=SUMXMY2({2,3,9,1,8,7,5},{6,5,11,7,5,4,4})" . 79)
    ("=PERCENTOF(25,200)" . 0.125)
    ;; text (crates/functions/src/text.rs)
    ("=CONCATENATE(\"a\",1.5,TRUE)" . "a1.5TRUE")
    ("=TEXTJOIN(\"-\",TRUE,{\"a\",\"\",\"b\"},\"c\")" . "a-b-c")
    ("=TEXTJOIN(\"-\",FALSE,{\"a\",\"\",\"b\"})" . "a--b")
    ("=TEXTJOIN({\",\",\";\"},TRUE,\"a\",\"b\",\"c\")" . "a,b;c")
    ("=CONCAT(\"a\",#N/A)" . "#N/A")
    ("=NUMBERVALUE(\"5%%\")" . 0.0005)
    ("=NUMBERVALUE(\"1,5%\",\",\",\".\")" . 0.015)
    ;; logical (crates/calc/src/tests.rs ifs_and_lazy)
    ("=IF(TRUE,1)" . 1)
    ("=IFERROR(1/0,\"oops\")" . "oops")
    ("=CHOOSE(2,\"a\",\"b\",\"c\")" . "b")
    ("=SWITCH(G1,1,\"one\",5,\"five\",\"other\")" . "one")
    ("=LET(a,1,b,2,a+b)" . 3)
    ;; lookup (crates/calc/src/tests.rs)
    ("=INDEX(G1:I3,2,3)" . 6)
    ("=SUM(INDEX(G1:I3,{1,2,3},2))" . 15)
    ("=XLOOKUP(\"z\",K1:K4,L1:L4,\"none\")" . "none")
    ("=XLOOKUP(\"z\",K1:K4,L1:L4)" . "#N/A")
    ("=SUM(XLOOKUP(\"b\",K1:K4,L1:L4):XLOOKUP(\"d\",K1:K4,L1:L4))" . 9)
    ("=VLOOKUP(2,G1:I3,3,FALSE)" . "#N/A")
    ;; dates
    ("=DATEDIF(DATE(2024,1,1),DATE(2024,3,15),\"D\")" . 74)
    ;; financial (crates/functions/src/financial/tests.rs)
    ("=PMT(0.08/12,10,10000)" . -1037.032089)
    ("=PMT(0.06/12,216,0,50000)" . -129.0811609)
    ("=PMT(0,10,1000)" . -100)
    ("=PMT(0.1,0,1000)" . "#NUM!")
    ("=FV(0.06/12,10,-200,-500,1)" . 2581.403374)
    ("=FV(0.01,12,-1000)" . 12682.50301)
    ("=FV(0,10,-100)" . 1000)
    ("=PV(0.08/12,240,500)" . -59777.14585)
    ("=NPER(0.01,-100,-1000,10000,1)" . 59.6738657)
    ("=NPER(0.01,-100,-1000,10000)" . 60.0821229)
    ("=IPMT(0.1/12,1,36,8000)" . -66.66666667)
    ("=IPMT(0.1,3,3,8000)" . -292.4471299)
    ("=IPMT(0.1,4,3,8000)" . "#NUM!")
    ("=PPMT(0.1/12,1,24,2000)" . -75.62318601)
    ("=CUMIPMT(0.09/12,360,125000,1,1,0)" . -937.5)
    ("=CUMPRINC(0.09/12,360,125000,1,1,0)" . -68.27827118)
    ;; statistics
    ("=T.INV.2T(0.05,2)" . 4.302652729749464)
    ("=T.INV.2T(0.5,2)" . 0.816496580927726)
    ("=T.INV.2T(0.05,10)" . 2.2281388519862753)
    ("=T.INV.2T(1,2)" . 0)
    ("=T.INV.2T(0,2)" . "#NUM!")
    ("=T.INV.2T(1.01,2)" . "#NUM!")
    ;; errors
    ("=1/0" . "#DIV/0!")
    ("=NOSUCHFUNCTION(1,2,3)" . "#NAME?")
    ("=SOMME(1,2)" . "#NAME?")
    ("=SQRT(-1)" . "#NUM!")
    ("=\"a\"+1" . "#VALUE!"))
  "Typed formula and what gridcraft's tests expect it to show.
A number is compared within 1e-7; a string is the exact displayed text.")

(ert-deftest orgup-formula-bar-shows-the-values-the-engine-tests-expect ()
  (orgup--with-sheet
    (dolist (block orgup--data)
      (orgup--fill (car block) (cdr block)))
    (let ((row 20))
      (dolist (case orgup--conformance)
        (let ((ref (format "N%d" (cl-incf row))))
          (orgup--enter ref (car case))
          (ert-info ((format "%s typed into %s" (car case) ref))
            (orgup--should-show ref (cdr case))))))))

(ert-deftest orgup-dynamic-arrays-spill-and-report-a-blocked-spill ()
  (orgup--with-sheet
    (orgup--enter "B1" "=SEQUENCE(3)")
    (should (equal (mapcar #'orgup--text '("B1" "B2" "B3")) '("1" "2" "3")))
    (should (equal (plist-get (orgup--info "B1") :spill) "B1:B3"))
    (orgup--enter "D1" "=SUM(B1#)")
    (should (= (orgup--number "D1") 6))
    (orgup--enter "D2" "=ROWS(B1#)")
    (should (= (orgup--number "D2") 3))
    (orgup--enter "H1" "=SEQUENCE(2,2,9)")
    (should (equal (mapcar #'orgup--text '("H1" "I1" "H2" "I2")) '("9" "10" "11" "12")))
    (orgup--enter "C1" "=SEQUENCE(2,2,9)")
    (ert-info ("a spill into filled cells is blocked")
      (should (equal (orgup--text "C1") "#SPILL!")))
    (orgup--enter "F2" "x")
    (orgup--enter "F1" "=SEQUENCE(3)")
    (should (equal (orgup--text "F1") "#SPILL!"))
    (should (equal (orgup--text "F2") "x"))))

(ert-deftest orgup-cross-sheet-references-follow-the-sheet-name ()
  (orgup--with-sheet
    (office-reader-grid--mutate "home.insertSheet" nil)
    (orgup--enter "A1" "5")
    (office-reader-grid--mutate "sheet.rename" '(:name "Data"))
    (office-reader-grid--mutate "sheet.activate" '(:sheet 0))
    (orgup--enter "A1" "=Data!A1*2")
    (should (= (orgup--number "A1") 10))
    (office-reader-grid--mutate "sheet.rename" '(:sheet "Data" :name "My Data"))
    (should (equal (orgup--input "A1") "='My Data'!A1*2"))))

(ert-deftest orgup-circular-references-are-errors-until-iteration-is-enabled ()
  (orgup--with-sheet
    (orgup--enter "A1" "=(A2+10)/2")
    (orgup--enter "A2" "=A1")
    (should (equal (plist-get (orgup--info "A1") :type) "error"))
    (office-reader-grid--mutate "formulas.calculationOptions" '(:iterative t))
    (should (< (abs (- (orgup--number "A1") 10.0)) 0.002))
    (should (< (abs (- (orgup--number "A2") 10.0)) 0.002))
    (office-reader-grid-undo)
    (should (equal (plist-get (orgup--info "A1") :type) "error"))))

(ert-deftest orgup-chains-and-dependents-recalculate-in-any-entry-order ()
  (orgup--with-sheet
    (dolist (case '(("A5" . "=A4+1") ("A4" . "=A3+1") ("A3" . "=A2+1") ("A2" . "=A1+1") ("A1" . "1")))
      (orgup--enter (car case) (cdr case)))
    (should (= (orgup--number "A5") 5))
    (orgup--enter "A1" "10")
    (should (= (orgup--number "A5") 14))
    (orgup--enter "B1" "=SUM(A1:A3)")
    (orgup--enter "A2" "0")
    (should (= (orgup--number "A3") 1))
    (should (= (orgup--number "B1") 11))))

;;;; Function conformance sample

(defconst orgup--formula-cases-file
  (expand-file-name "fixtures/grid/upstream-formulas.json"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Formula cases extracted from gridcraft's function tests by tools/extract-formula-cases.py.")

(defun orgup--formula-cases (stride)
  "Every STRIDE-th case of the extracted formula cases, as plists."
  (let ((cases (plist-get (office-reader--parse-json
                           (with-temp-buffer
                             (insert-file-contents orgup--formula-cases-file)
                             (buffer-string)))
                          :cases)))
    (cl-loop for case in cases for i from 0
             when (zerop (% i stride)) collect case)))

(defun orgup--case-mismatch (ref case)
  "Why cell REF does not show what CASE expects, or nil."
  (let* ((info (orgup--info ref))
         (want (plist-get case :expect))
         (type (plist-get info :type))
         (value (plist-get info :value)))
    (cond
     ((eq (plist-get case :error) t)
      (unless (and (equal type "error") (equal (plist-get info :text) want))
        (format "expected %s, got %s %S" want type (plist-get info :text))))
     ((eq (plist-get case :bool) t)
      (unless (and (equal type "boolean") (eq value want))
        (format "expected %S, got %s %S" want type value)))
     ((numberp want)
      (unless (and (equal type "number") (numberp value)
                   (<= (abs (- value want))
                       (* (or (plist-get case :tol) 1e-9) (max 1.0 (abs want)))))
        (format "expected %s, got %s %S" want type value)))
     (t
      (unless (and (equal type "text") (equal value want))
        (format "expected %S, got %s %S" want type value))))))

;; upstream: crates/functions/src/math/tests.rs::sums,rounding,sumproduct_scalar_arguments,percentof
;; upstream: crates/functions/src/stat/tests.rs::averages_and_counts,spread,percentiles,normal,t_chi_f
;; upstream: crates/functions/src/financial/tests.rs::tvm,pmt_edge_cases_follow_excel,cash_flows
;; upstream: crates/functions/src/text.rs::concat_family,slicing,case_and_cleanup,find_search
;; upstream: crates/functions/src/date.rs::construct,parts,weekdays,month_math,datedif_units
;; upstream: crates/functions/src/lookup.rs::vlookup,xlookup,match_fn,index
(ert-deftest orgup-a-sample-of-function-cases-shows-the-expected-values ()
  (orgup--with-sheet
    (let ((failures nil)
          (index 0))
      (dolist (case (orgup--formula-cases 9))
        (let ((ref (format "%s%d" (office-reader-grid-column-name (* 15 (/ index 25)))
                           (1+ (* 20 (% index 25))))))
          (cl-incf index)
          (condition-case err
              (progn
                (orgup--enter ref (plist-get case :formula))
                (let ((why (orgup--case-mismatch ref case)))
                  (when why
                    (push (format "%s: %s" (plist-get case :formula) why) failures))))
            (user-error
             (ignore-errors (office-reader-grid--end-edit))
             (push (format "%s refused: %s" (plist-get case :formula) (cadr err)) failures)))))
      (should (> index 90))
      (should (null failures)))))

;;;; Entry rules

(ert-deftest orgup-a-leading-sign-starts-a-formula-or-stays-text ()
  (orgup--with-sheet
    (orgup--enter "A1" "9")
    (dolist (case '(("B1" "+5+4" "=+5+4" 9) ("B2" "-5+4" "=-5+4" -1) ("B3" "--5" "=--5" 5)
                    ("B4" "-3/4" "=-3/4" -0.75) ("B5" "+A1*2" "=+A1*2" 18) ("B6" "-(A1)" "=-(A1)" -9)))
      (pcase-let ((`(,ref ,typed ,input ,want) case))
        (orgup--enter ref typed)
        (should (equal (orgup--input ref) input))
        (should (= (orgup--number ref) want))))
    (dolist (case '(("C1" "+5" 5) ("C2" "-5" -5) ("C3" "-12%" -0.12) ("C4" "-$5" -5)))
      (orgup--enter (car case) (nth 1 case))
      (should (= (orgup--number (car case)) (nth 2 case))))
    (dolist (typed '("-" "+" "--" "-----" "+5+" "+49 170 1234567" "+1:30"))
      (orgup--enter "D1" typed)
      (should (equal (plist-get (orgup--info "D1") :type) "text"))
      (should (equal (orgup--text "D1") typed)))
    (orgup--enter "D2" "'+5+4")
    (should (equal (orgup--text "D2") "+5+4"))
    (orgup--enter "D3" "- item")
    (should (equal (orgup--text "D3") "#NAME?"))))

(ert-deftest orgup-an-unclosed-parenthesis-is-closed-and-a-broken-formula-is-refused ()
  (orgup--with-sheet
    (orgup--enter "A1" "10")
    (orgup--enter "A2" "32")
    (orgup--enter "A3" "=sum(a1:a2")
    (should (= (orgup--number "A3") 42))
    (orgup--enter "B1" "12%")
    (should (equal (orgup--text "B1") "12%"))
    (orgup--enter "C1" "kept")
    (dolist (case '(("=1+*2" . "problem with this formula")
                    ("=1+" . "unexpected end of formula")
                    ("=SUM(1,+" . "unexpected end of formula")
                    ("=DATEDIF(DATE(2024,1,1),DATE(2024,3,15))" . "too few arguments")
                    ("=SUM()" . "too few arguments")
                    ("=IFERROR(1,LEFT(\"a\",1,2,3))" . "too many arguments")))
      (let ((err (should-error (orgup--enter "C1" (car case)) :type 'user-error)))
        (ert-info ((car case))
          (should (string-match-p (regexp-quote (cdr case)) (cadr err))))
        (ignore-errors (office-reader-grid--end-edit))
        (should (equal (orgup--text "C1") "kept"))))))

(ert-deftest orgup-a-function-call-with-the-right-argument-count-is-accepted ()
  (orgup--with-sheet
    (orgup--enter "A1" "=DATEDIF(DATE(2024,1,1),DATE(2024,3,15),\"D\")")
    (should (= (orgup--number "A1") 74))
    (orgup--enter "A2" "=ROUND(2.5,)")
    (should (equal (plist-get (orgup--info "A2") :type) "number"))
    (office-reader-grid--mutate "formulas.defineName" '(:name "TWICE" :refersTo "=LAMBDA(x,x*2)"))
    (orgup--enter "A3" "=TWICE(4)")
    (should (= (orgup--number "A3") 8))))

(ert-deftest orgup-editing-a-date-cell-shows-a-date-not-the-serial ()
  (orgup--with-sheet
    (orgup--enter "A1" "2024-03-15")
    (should (equal (plist-get (orgup--info "A1") :type) "number"))
    (orgup--select "A1")
    (office-reader-grid-edit-cell)
    (should (string-match-p "2024" (office-reader-grid-formula-text)))
    (should-not (string-match-p "^4[0-9]\\{4\\}$" (office-reader-grid-formula-text)))
    (orgup--keys "<escape>")))

(ert-deftest orgup-quote-prefixed-text-stays-text-when-edited ()
  (orgup--with-sheet
    (orgup--enter "A1" "'007")
    (should (equal (plist-get (orgup--info "A1") :type) "text"))
    (should (equal (orgup--text "A1") "007"))
    (orgup--select "A1")
    (office-reader-grid-edit-cell)
    (orgup--keys "<escape>")
    (should (equal (plist-get (orgup--info "A1") :type) "text"))))

;;;; Editing commands

(ert-deftest orgup-undo-and-redo-restore-values-and-the-modified-flag ()
  (orgup--with-sheet
    (orgup--enter "A1" "1")
    (orgup--enter "A1" "2")
    (office-reader-grid-undo)
    (should (= (orgup--number "A1") 1))
    (office-reader-grid-redo)
    (should (= (orgup--number "A1") 2))
    (should (buffer-modified-p))
    (office-reader-grid-undo)
    (office-reader-grid-undo)
    (should (equal (orgup--text "A1") "x"))
    (should-not (buffer-modified-p))))

(ert-deftest orgup-undo-and-redo-move-the-selection-to-the-restored-cell ()
  (orgup--with-sheet
    (orgup--enter "A3" "1")
    (orgup--select "A1")
    (office-reader-grid-undo)
    (should (equal (office-reader-grid-active-ref) "A3"))
    (orgup--select "A1")
    (office-reader-grid-redo)
    (should (equal (office-reader-grid-active-ref) "A3"))))

(ert-deftest orgup-copy-and-paste-shift-relative-references ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("1" "2") ("3" "4")))
    (orgup--enter "C1" "=A1+B1")
    (office-reader-grid--mutate "edit.copy" '(:range "C1"))
    (orgup--select "C2")
    (office-reader-grid--mutate "edit.paste" nil)
    (should (= (orgup--number "C2") 7))
    (should (equal (orgup--input "C2") "=A2+B2"))
    (office-reader-grid--mutate "edit.cut" '(:range "A1"))
    (orgup--select "E5")
    (office-reader-grid--mutate "edit.paste" nil)
    (should (= (orgup--number "E5") 1))
    (should (equal (orgup--input "C1") "=E5+B1"))))

(ert-deftest orgup-inserting-and-deleting-rows-adjusts-formulas ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("1") ("2") ("3")))
    (orgup--enter "B1" "=SUM(A1:A3)")
    (office-reader-grid--mutate "home.insertRows" '(:rows "2:2"))
    (should (equal (orgup--input "B1") "=SUM(A1:A4)"))
    (orgup--enter "A2" "10")
    (should (= (orgup--number "B1") 16))
    (office-reader-grid--mutate "home.deleteRows" '(:rows "1:1"))
    (should (equal (orgup--text "B1") ""))
    (should (= (orgup--number "A1") 10))
    (office-reader-grid-undo)
    (should (equal (orgup--input "B1") "=SUM(A1:A4)"))))

(ert-deftest orgup-deleting-a-referenced-column-leaves-ref-errors ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("1" "2" "3")))
    (orgup--enter "D1" "=B1")
    (office-reader-grid--mutate "home.deleteColumns" '(:cols "B:B"))
    (should (equal (orgup--input "C1") "=#REF!"))
    (should (equal (orgup--text "C1") "#REF!"))))

(ert-deftest orgup-fill-extends-numbers-weekdays-and-numbered-text ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("1") ("3")))
    (office-reader-grid--mutate "edit.autoFill" '(:source "A1:A2" :target "A1:A6"))
    (should (= (orgup--number "A6") 11))
    (orgup--enter "B1" "Mon")
    (office-reader-grid--mutate "edit.autoFill" '(:source "B1" :target "B1:B3"))
    (should (equal (orgup--text "B3") "Wed"))
    (orgup--enter "C1" "Item 9")
    (office-reader-grid--mutate "edit.autoFill" '(:source "C1" :target "C1:C2"))
    (should (equal (orgup--text "C2") "Item 10"))))

(ert-deftest orgup-fill-steps-dates-by-day-weekday-and-month ()
  (orgup--with-sheet
    ;; Friday 1/30/2026 is serial 46052.
    (orgup--enter "A1" "1/30/2026")
    (should (= (orgup--number "A1") 46052))
    (office-reader-grid--mutate "edit.autoFill" '(:source "A1" :target "A1:A4" :mode "days"))
    (should (equal (mapcar #'orgup--number '("A2" "A3" "A4")) '(46053.0 46054.0 46055.0)))
    ;; Fill Weekdays skips Saturday and Sunday.
    (office-reader-grid--mutate "edit.autoFill" '(:source "A1" :target "A1:A4" :mode "weekdays"))
    (should (equal (mapcar #'orgup--number '("A2" "A3" "A4")) '(46055.0 46056.0 46057.0)))
    (orgup--enter "B1" "2026-01-31")
    (office-reader-grid--mutate "edit.fillSeries" '(:range "B1:B4" :direction "columns"
                                                    :type "date" :dateUnit "month"))
    ;; The month steps clamp to the month end: Feb 28, Mar 31, Apr 30.
    (should (equal (mapcar #'orgup--text '("B2" "B3" "B4")) '("2026-02-28" "2026-03-31" "2026-04-30")))))

(ert-deftest orgup-sort-descending-keeps-the-header-row ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("Name" "Score") ("b" "2") ("c" "3") ("a" "1")))
    (orgup--select "B2")
    (office-reader-grid--mutate "data.sortDescending" nil)
    (should (equal (orgup--text "A1") "Name"))
    (should (equal (mapcar #'orgup--text '("A2" "A3" "A4")) '("c" "b" "a")))
    (office-reader-grid-undo)
    (should (equal (mapcar #'orgup--text '("A2" "A3" "A4")) '("b" "c" "a")))))

(ert-deftest orgup-filter-hides-rows-that-fail-the-criterion-and-the-grid-skips-them ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("Name" "Score") ("b" "2") ("c" "3") ("a" "1")))
    (orgup--select "A1")
    (office-reader-grid--mutate "data.filter" nil)
    (let ((result (office-reader-grid--mutate
                   "data.filterBy" '(:column "B" :custom (:op ">" :value "1")))))
      (should (= (plist-get result :hiddenRows) 1)))
    (should (equal (orgup--drawn "A2") "b"))
    (should (equal (orgup--drawn "A3") "c"))
    (should-not (member 3 (append (office-reader-grid-layout-rows office-reader-grid--layout) nil)))))

(ert-deftest orgup-clearing-a-filtered-selection-leaves-the-hidden-rows ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("Name" "Status") ("John" "Active") ("Mary" "Inactive") ("David" "Active")
                        ("Sarah" "Inactive") ("Michael" "Active")))
    (orgup--select "A1")
    (office-reader-grid--mutate "data.filter" nil)
    (office-reader-grid--mutate "data.filterBy" '(:column "B" :values ["Active"]))
    (office-reader-grid--mutate "edit.clearContents" '(:range "A2:A6"))
    (should (equal (mapcar #'orgup--text '("A2" "A4" "A6")) '("" "" "")))
    (should (equal (orgup--text "A3") "Mary"))
    (should (equal (orgup--text "A5") "Sarah"))))

(ert-deftest orgup-ctrl-enter-fills-the-selection-with-the-typed-formula ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("1") ("2") ("3")))
    (orgup--select "B1")
    (office-reader-grid--mutate "selection.set" '(:range "B1:B3"))
    (office-reader-grid--begin-edit "=A1*10" 'enter)
    (orgup--keys "C-<return>")
    (should (equal (mapcar #'orgup--number '("B1" "B2" "B3")) '(10.0 20.0 30.0)))
    (should (equal (orgup--input "B3") "=A3*10"))))

;;;; Names, tables and sheets

(ert-deftest orgup-a-defined-name-is-renamed-in-the-formulas-that-use-it ()
  (orgup--with-sheet
    (office-reader-grid--mutate "formulas.defineName" '(:name "Rate" :refersTo "=0.5"))
    (orgup--enter "A1" "=Rate*8")
    (should (= (orgup--number "A1") 4))
    (should (equal (orgup--input "A1") "=Rate*8"))))

(ert-deftest orgup-names-that-look-like-references-are-refused ()
  (orgup--with-sheet
    (dolist (name '("A1" "R1C1" "XFD1048576" "1abc"))
      (should-error (office-reader-grid--call "formulas.defineName"
                                              (list :name name :refersTo "=1"))
                    :type 'user-error))))

;;;; Save round trips

(ert-deftest orgup-an-edited-csv-keeps-its-semicolon-separator-on-save ()
  (orgup--require-module)
  (let ((file (orgup--temp-file "First;Second;\r\nOriginal;keep;\r\n")))
    (orgup--visiting file
      (orgup--enter "A2" "EDITADO")
      (save-buffer))
    (should (equal (with-temp-buffer (insert-file-contents-literally file) (buffer-string))
                   "First;Second;\r\nEDITADO;keep;\r\n"))))

(ert-deftest orgup-an-xlsx-edit-survives-save-and-reopen ()
  (orgup--require-module)
  (let ((file (make-temp-file "orgup" nil ".xlsx")))
    (orgup--visiting (orgup--temp-file "x\n")
      (orgup--fill "A1" '(("1") ("2")))
      (orgup--enter "A3" "=SUM(A1:A2)")
      (office-reader-grid--mutate "file.saveAs" (list :path file :overwrite t)))
    (orgup--visiting file
      (should (equal (orgup--input "A3") "=SUM(A1:A2)"))
      (should (= (orgup--number "A3") 3)))))

(ert-deftest orgup-saving-to-an-unknown-extension-is-refused ()
  (orgup--with-sheet
    (should-error (office-reader-grid--call
                   "file.saveAs" (list :path (concat (make-temp-file "orgup") ".nonsense") :overwrite t))
                  :type 'user-error)))

;; upstream: crates/engine/src/tests.rs::xlsx_roundtrip_through_engine, crates/engine/src/tests.rs::notes_comments_and_links_survive_a_json_save
;; upstream: crates/xlsx/src/tests/fixtures.rs::workbook_settings_names_and_states, crates/xlsx/src/tests/fixtures.rs::hyperlinks_comments_tables_validation_filters
(ert-deftest orgup-an-xlsx-built-with-commands-keeps-its-layout-on-reopen ()
  (orgup--require-module)
  (let ((file (make-temp-file "orgup" nil ".xlsx")))
    (orgup--visiting (orgup--temp-file "x\n")
      (orgup--fill "A1" '(("Item" "Qty") ("apple" "3") ("pear" "5") ("fig" "7")))
      (office-reader-grid--mutate "formulas.defineName" '(:name "Rate" :refersTo "=0.5"))
      (orgup--enter "C2" "=B2*Rate")
      (office-reader-grid--mutate "home.mergeCells" '(:range "E1:F1"))
      (office-reader-grid--mutate "home.hideRows" '(:rows "3:3"))
      (office-reader-grid--mutate "home.hideColumns" '(:cols "D:D"))
      (office-reader-grid--mutate "view.freezeTopRow" nil)
      (office-reader-grid--mutate "review.newComment" '(:cell "A2" :text "Check this" :author "Ann"))
      (office-reader-grid--mutate "insert.link" '(:cell "A4" :target "https://example.org/a?b=1&c=2"))
      (office-reader-grid--mutate "home.insertSheet" nil)
      (orgup--enter "A1" "second sheet")
      (office-reader-grid--mutate "sheet.rename" '(:name "Notes"))
      (office-reader-grid--mutate "sheet.activate" '(:sheet 0))
      (office-reader-grid--mutate "file.saveAs" (list :path file :overwrite t)))
    (orgup--visiting file
      (should (equal (orgup--input "C2") "=B2*Rate"))
      (should (= (orgup--number "C2") 1.5))
      (should (equal (plist-get (orgup--info "E1") :merge) "E1:F1"))
      (should (equal (office-reader-grid-layout-frozen office-reader-grid--layout) '(1 . 0)))
      (should-not (member 2 (append (office-reader-grid-layout-rows office-reader-grid--layout) nil)))
      (should-not (member 3 (append (office-reader-grid-layout-cols office-reader-grid--layout) nil)))
      (should (string-match-p "Check this" (format "%S" (plist-get (orgup--info "A2") :comment))))
      (should (string-match-p "example.org" (format "%S" (plist-get (orgup--info "A4") :hyperlink))))
      (should (string-match-p "Notes" (substring-no-properties (office-reader-grid--tab-line)))))))

;; upstream: crates/xlsx/src/tests/csv_tests.rs::quoting_and_newlines, crates/xlsx/src/tests/csv_tests.rs::delimiter_sniffing, crates/xlsx/src/tests/csv_tests.rs::encodings
(ert-deftest orgup-csv-variants-open-with-their-delimiter-quoting-and-encoding ()
  (orgup--require-module)
  (dolist (case `(("a,\"b,c\",\"say \"\"hi\"\"\"\n1,2,3\n" "A1" "a" "B1" "b,c" "C1" "say \"hi\"" "C2" "3")
                  ("x;y\n1,5;2\n" "A1" "x" "B1" "y" "B2" "2")
                  ("a\tb\n1\t2\n" "B1" "b" "B2" "2")
                  ("\"multi\nline\",x\n" "A1" "multi\nline" "B1" "x")
                  ("이름,값\n사과,3\n" "A1" "이름" "B2" "3")))
    (orgup--visiting (orgup--temp-file (car case))
      (cl-loop for (ref want) on (cdr case) by #'cddr
               do (ert-info ((format "%S %s" (car case) ref))
                    (should (equal (orgup--text ref) want)))))))

;;;; What is drawn matches what the engine shows

(ert-deftest orgup-drawn-cells-show-the-engine-text-for-each-value-kind ()
  (orgup--with-sheet
    (orgup--fill "A1" '(("12%" "TRUE" "=1/0" "abc" "1234.5")))
    (dolist (ref '("A1" "B1" "C1" "D1" "E1"))
      (should (equal (orgup--drawn ref) (orgup--text ref))))
    (should (equal (orgup--drawn "A1") "12%"))
    (should (equal (orgup--drawn "C1") "#DIV/0!"))))

(provide 'office-reader-grid-upstream-test)
;;; office-reader-grid-upstream-test.el ends here
