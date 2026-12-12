;;; office-reader-grid-dyn-test.el --- ERT tests for the grid dynamic module -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is not part of GNU Emacs.
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Loads the built module in batch Emacs and drives it on the grid fixtures:
;; open, viewport, set value, recalculation, undo/redo, save, reopen, charts.
;; The module is looked up as OFFICE_READER_GRID_DYN, then the copy `make
;; module-grid' puts in lisp/, then the cargo output of
;;   cargo build --release --manifest-path rust/grid-dyn/Cargo.toml
;; A missing module skips the tests unless OFFICE_READER_REQUIRE_MODULES lists
;; "grid" (CI), where it fails them.

;;; Code:

(require 'ert)
(require 'benchmark)
(require 'seq)
(require 'subr-x)

(defconst office-reader-grid-dyn-test--root
  (expand-file-name ".." (file-name-directory (or load-file-name buffer-file-name))))

(defconst office-reader-grid-dyn-test--module
  (let ((env (getenv "OFFICE_READER_GRID_DYN")))
    (if (and env (not (string-empty-p env)))
        env
      (seq-find #'file-exists-p
                (list (expand-file-name (concat "lisp/office-reader-grid-dyn" module-file-suffix)
                                        office-reader-grid-dyn-test--root)
                      (expand-file-name
                       (concat "rust/grid-dyn/target/release/liboffice_reader_grid_dyn"
                               (if (eq system-type 'darwin) ".dylib" ".so"))
                       office-reader-grid-dyn-test--root))))))

(defun office-reader-grid-dyn-test--fixture (name)
  (expand-file-name (concat "test/fixtures/grid/" name) office-reader-grid-dyn-test--root))

(defun office-reader-grid-dyn-test--load ()
  "Load the module once; skip when it is not built, unless CI requires it."
  (unless (and office-reader-grid-dyn-test--module
               (file-exists-p office-reader-grid-dyn-test--module))
    (if (member "grid" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (ert-fail "grid module required but not built (make module-grid)")
      (ert-skip "grid module not built (make module-grid)")))
  (unless (fboundp 'office-reader-grid-dyn-open)
    (module-load office-reader-grid-dyn-test--module)))

(defun office-reader-grid-dyn-test--cell (vp row col)
  "Cell entry of viewport VP at viewport-relative ROW, COL."
  (aref (aref (aref vp 4) row) col))

(defun office-reader-grid-dyn-test--text (vp row col)
  (let ((cell (office-reader-grid-dyn-test--cell vp row col)))
    (and cell (aref cell 0))))

(defun office-reader-grid-dyn-test--style (vp row col)
  (aref (aref vp 5) (aref (office-reader-grid-dyn-test--cell vp row col) 2)))

(defun office-reader-grid-dyn-test--view (doc)
  (office-reader-grid-dyn-viewport doc 0 0 0 10 8))

(defmacro office-reader-grid-dyn-test--with-temp (var suffix &rest body)
  "Bind VAR to a fresh temp file name ending in SUFFIX around BODY."
  (declare (indent 2))
  `(let ((,var (make-temp-file "grid-dyn-" nil ,suffix)))
     (unwind-protect (progn ,@body)
       (delete-file ,var))))

(ert-deftest office-reader-grid-dyn-test-open-and-viewport ()
  (office-reader-grid-dyn-test--load)
  (let* ((doc (office-reader-grid-dyn-open (office-reader-grid-dyn-test--fixture "ext.xlsx")))
         (vp (office-reader-grid-dyn-test--view doc)))
    (should (user-ptrp doc))
    (should (equal (office-reader-grid-dyn-sheets doc) '(["Data" visible t nil])))
    (should (equal (office-reader-grid-dyn-dims doc 0) [0 0 6 3]))
    (should (equal (list (aref vp 0) (aref vp 1) (aref vp 2) (aref vp 3)) '(0 0 10 8)))
    (should (equal (office-reader-grid-dyn-test--text vp 0 0) "Item"))
    (should (equal (office-reader-grid-dyn-test--text vp 4 3) "21.35"))
    (should (equal (aref (office-reader-grid-dyn-test--cell vp 4 3) 1) "=SUM(D2:D4)"))
    (should (= (logand (aref (office-reader-grid-dyn-test--cell vp 4 3) 3) 8) 8))
    (let ((a1 (office-reader-grid-dyn-test--style vp 0 0)))
      (should (eq (aref a1 0) t))
      (should (equal (aref a1 4) "#FF0000")))
    (should (equal (aref (office-reader-grid-dyn-test--style vp 0 1) 5) "#FFFF00"))
    (should (equal (aref (aref (office-reader-grid-dyn-test--style vp 0 2) 10) 3)
                   '(thick . "#0000FF")))
    (should (eq (aref (office-reader-grid-dyn-test--style vp 4 3) 6) 'right))
    (should (member [6 0 6 2] (aref vp 6)))
    (should (= (aref (aref vp 7) 0) 140))
    (should (= (aref (aref vp 8) 0) 40))
    (should (equal (aref vp 9) '(1 . 1)))
    (should-not (office-reader-grid-dyn-test--cell vp 9 7))
    (should-not (office-reader-grid-dyn-modified-p doc))))

(ert-deftest office-reader-grid-dyn-test-edit-recalc-undo-save-reopen ()
  (office-reader-grid-dyn-test--load)
  (let ((doc (office-reader-grid-dyn-open (office-reader-grid-dyn-test--fixture "ext.xlsx"))))
    (office-reader-grid-dyn-execute doc "cell.set" "{\"cell\":\"B2\",\"input\":\"10\"}")
    (let ((vp (office-reader-grid-dyn-test--view doc)))
      (should (equal (office-reader-grid-dyn-test--text vp 1 3) "15"))
      (should (equal (office-reader-grid-dyn-test--text vp 4 3) "31.85")))
    (should (office-reader-grid-dyn-modified-p doc))
    (should (equal (car (office-reader-grid-dyn-undo-history doc)) '("Enter Cell")))
    (office-reader-grid-dyn-undo doc nil)
    (should (equal (office-reader-grid-dyn-test--text (office-reader-grid-dyn-test--view doc) 4 3)
                   "21.35"))
    (should-not (office-reader-grid-dyn-modified-p doc))
    (office-reader-grid-dyn-redo doc nil)
    (should (equal (office-reader-grid-dyn-test--text (office-reader-grid-dyn-test--view doc) 4 3)
                   "31.85"))
    (office-reader-grid-dyn-execute doc "home.bold" "{\"range\":\"A2\",\"on\":true}")
    (let ((got (json-parse-string (office-reader-grid-dyn-cell-get doc "D5" nil))))
      (should (equal (gethash "formula" got) "=SUM(D2:D4)"))
      (should (= (gethash "value" got) 31.85)))
    (office-reader-grid-dyn-test--with-temp out ".xlsx"
      (office-reader-grid-dyn-save doc out 'xlsx)
      (should-not (office-reader-grid-dyn-modified-p doc))
      (let* ((back (office-reader-grid-dyn-open out))
             (vp (office-reader-grid-dyn-test--view back)))
        (should (equal (office-reader-grid-dyn-test--text vp 1 1) "10"))
        (should (equal (office-reader-grid-dyn-test--text vp 4 3) "31.85"))
        (should (eq (aref (office-reader-grid-dyn-test--style vp 1 0) 0) t))
        (should (member [6 0 6 2] (aref vp 6)))
        (should (equal (aref vp 9) '(1 . 1)))))))

(ert-deftest office-reader-grid-dyn-test-csv-round-trip ()
  (office-reader-grid-dyn-test--load)
  (let ((doc (office-reader-grid-dyn-open (office-reader-grid-dyn-test--fixture "simple.csv"))))
    (office-reader-grid-dyn-execute doc "cell.set" "{\"cell\":\"B2\",\"input\":\"30\"}")
    (office-reader-grid-dyn-test--with-temp out ".csv"
      (office-reader-grid-dyn-save doc out "csv")
      (should-not (office-reader-grid-dyn-modified-p doc))
      (let ((back (office-reader-grid-dyn-open out)))
        (should (equal (office-reader-grid-dyn-test--text
                        (office-reader-grid-dyn-viewport back 0 0 0 3 2) 1 1)
                       "30"))))))

(ert-deftest office-reader-grid-dyn-test-selection-sheets-commands ()
  (office-reader-grid-dyn-test--load)
  (let ((doc (office-reader-grid-dyn-new)))
    (office-reader-grid-dyn-set-selection doc "B2:C3" "C3")
    (should (equal (office-reader-grid-dyn-selection doc) [0 "C3" ("B2:C3")]))
    (office-reader-grid-dyn-execute doc "home.insertSheet" nil)
    (should (= (length (office-reader-grid-dyn-sheets doc)) 2))
    (office-reader-grid-dyn-set-active-sheet doc 0)
    (should (eq (aref (car (office-reader-grid-dyn-sheets doc)) 2) t))
    (should-not (office-reader-grid-dyn-dims doc 0))
    (let ((ids (mapcar (lambda (c) (gethash "id" c))
                       (json-parse-string (office-reader-grid-dyn-commands doc)
                                          :array-type 'list))))
      (should (member "cell.set" ids))
      (should (member "edit.undo" ids)))
    (should (> (length (office-reader-grid-dyn-commands nil)) 1000))))

(ert-deftest office-reader-grid-dyn-test-chart-svg-has-text ()
  (office-reader-grid-dyn-test--load)
  (let* ((doc (office-reader-grid-dyn-open (office-reader-grid-dyn-test--fixture "ext.xlsx")))
         (charts (office-reader-grid-dyn-charts doc 0))
         (svg (office-reader-grid-dyn-chart-svg doc 0 0)))
    (should (= (length charts) 1))
    (should (equal (list (aref (car charts) 3) (aref (car charts) 4)) '(1 5)))
    (should (string-prefix-p "<svg " svg))
    (dolist (label '(">apple</text>" ">pear</text>" ">fig</text>"))
      (should (string-search label svg)))))

(ert-deftest office-reader-grid-dyn-test-errors-signal ()
  (office-reader-grid-dyn-test--load)
  (let ((doc (office-reader-grid-dyn-open (office-reader-grid-dyn-test--fixture "ext.xlsx"))))
    (should-error (office-reader-grid-dyn-execute doc "no.such.command" nil) :type 'rust-error)
    (should-error (office-reader-grid-dyn-execute doc "cell.set" "{not json") :type 'rust-error)
    (should-error (office-reader-grid-dyn-viewport doc 4 0 0 5 5) :type 'rust-error)
    (should-error (office-reader-grid-dyn-chart-svg doc 0 3) :type 'rust-error)
    (should-error (office-reader-grid-dyn-save doc "/tmp/x.xlsx" 'pdf) :type 'rust-error)
    (should-error (office-reader-grid-dyn-open "/nonexistent/none.xlsx") :type 'rust-error)))

(ert-deftest office-reader-grid-dyn-test-viewport-50x20-timing ()
  (office-reader-grid-dyn-test--load)
  (let* ((doc (office-reader-grid-dyn-open (office-reader-grid-dyn-test--fixture "big.xlsx")))
         (runs 50)
         (vp nil)
         (bench (benchmark-run runs
                  (setq vp (office-reader-grid-dyn-viewport doc 0 100 0 50 20))))
         (ms (/ (* 1000.0 (nth 0 bench)) runs))
         (gc-ms (/ (* 1000.0 (nth 2 bench)) runs)))
    (message "office-reader-grid-dyn viewport 50x20: %.3f ms per call (%.3f ms of it GC, %d GCs in %d calls)"
             ms gc-ms (nth 1 bench) runs)
    (should (equal (office-reader-grid-dyn-test--text vp 0 0) "row 101"))
    (should (equal (office-reader-grid-dyn-test--text vp 0 4) "50,510.00"))
    (should (< (- ms gc-ms) 50))))

(provide 'office-reader-grid-dyn-test)

;;; office-reader-grid-dyn-test.el ends here

(ert-deftest office-reader-grid-dyn-test-bars-icons-sparklines-and-lists ()
  (office-reader-grid-dyn-test--load)
  (let ((doc (office-reader-grid-dyn-new)))
    (dolist (c '(("A1" "N") ("A2" "10") ("A3" "40")))
      (office-reader-grid-dyn-execute doc "cell.set" (json-serialize (list :cell (car c) :input (cadr c)))))
    (office-reader-grid-dyn-execute
     doc "home.conditionalFormat" (json-serialize '(:range "A2:A3" :rule (:type "dataBar"))))
    (office-reader-grid-dyn-execute
     doc "insert.sparkline" (json-serialize '(:range "A2:A3" :location "C2" :type "column")))
    (office-reader-grid-dyn-execute
     doc "review.newComment" (json-serialize '(:cell "A3" :text "hi" :author "Ada")))
    (let* ((vp (office-reader-grid-dyn-viewport doc 0 0 0 4 1))
           (cell (aref (aref (aref vp 4) 2) 0)))
      (should (= (length (aref (aref (aref vp 4) 1) 0)) 6))
      (should (floatp (car (aref cell 4))))
      (should (string-prefix-p "#" (cadr (aref cell 4))))
      (should-not (aref cell 5))
      (should (= (length (aref (aref (aref vp 4) 0) 0)) 4)))
    (should (equal (plist-get (car (json-parse-string (office-reader-grid-dyn-sparklines doc 0)
                                                      :object-type 'plist :array-type 'list))
                              :values)
                   '(10.0 40.0)))
    (should (equal (plist-get (car (json-parse-string (office-reader-grid-dyn-comments doc 0)
                                                      :object-type 'plist :array-type 'list))
                              :cell)
                   "A3"))
    (should (string-match-p "\"maxLevel\":0" (office-reader-grid-dyn-outline doc 0)))
    (should (string-match-p "\"values\"" (office-reader-grid-dyn-chart-detail
                                          (office-reader-grid-dyn-open
                                           (office-reader-grid-dyn-test--fixture "ext.xlsx"))
                                          0 0)))))
