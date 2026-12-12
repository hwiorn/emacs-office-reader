;;; office-reader-grid-import-test.el --- Tests for the text import wizard and CSV/TSV saving -*- lexical-binding: t; -*-

;;; Commentary:

;; Detection and parsing are pure and tested directly.  The module tests
;; import into a real workbook, save it as CSV or TSV, and read it back.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-grid-import)
(require 'office-reader-verify-util)

(defun orgi--bytes (string coding)
  "STRING encoded in CODING as unibyte."
  (encode-coding-string string coding t))

(defun orgi--dir ()
  "A new temporary directory."
  (file-name-as-directory (make-temp-file "orgi" t)))

(defun orgi--write (file bytes)
  "Write BYTES to FILE."
  (office-reader-formats-write-bytes bytes file)
  file)

;;;; Parsing, RFC 4180

(ert-deftest orgi-parse-plain ()
  (should (equal (office-reader-grid-import-parse "a,b,c\n1,2,3\n")
                 '(("a" "b" "c") ("1" "2" "3"))))
  (should (equal (office-reader-grid-import-parse "a,b\r\n1,2") '(("a" "b") ("1" "2"))))
  (should (equal (office-reader-grid-import-parse "a,b\r1,2\r") '(("a" "b") ("1" "2"))))
  (should (equal (office-reader-grid-import-parse "") nil))
  (should (equal (office-reader-grid-import-parse "a,") '(("a" ""))))
  (should (equal (office-reader-grid-import-parse ",\n") '(("" "")))))

(ert-deftest orgi-parse-quotes ()
  (should (equal (office-reader-grid-import-parse "\"a,b\",c\n")
                 '(("a,b" "c"))))
  (should (equal (office-reader-grid-import-parse "\"say \"\"hi\"\"\",x")
                 '(("say \"hi\"" "x"))))
  (should (equal (office-reader-grid-import-parse "\"line1\nline2\",z\r\nnext,row")
                 '(("line1\nline2" "z") ("next" "row"))))
  (should (equal (office-reader-grid-import-parse "\"\",\"\"\"\"") '(("" "\""))))
  (should (equal (office-reader-grid-import-parse "a\"b,c") '(("a\"b" "c"))))
  (should (equal (office-reader-grid-import-parse "'a,b',c" :qualifier ?') '(("a,b" "c"))))
  (should (equal (office-reader-grid-import-parse "\"a,b\",c" :qualifier nil)
                 '(("\"a" "b\"" "c")))))

(ert-deftest orgi-parse-delimiters ()
  (should (equal (office-reader-grid-import-parse "a;b;;c" :delimiter ";")
                 '(("a" "b" "" "c"))))
  (should (equal (office-reader-grid-import-parse "a;b;;c" :delimiter ";" :consecutive t)
                 '(("a" "b" "c"))))
  (should (equal (office-reader-grid-import-parse "a  b   c" :delimiter " " :consecutive t)
                 '(("a" "b" "c"))))
  (should (equal (office-reader-grid-import-parse "a::b" :delimiter "::") '(("a" "b"))))
  (should (equal (office-reader-grid-import-parse "a\tb\n" :delimiter "\t") '(("a" "b"))))
  (should-error (office-reader-grid-import-parse "a" :delimiter "")))

(ert-deftest orgi-parse-max-rows ()
  (should (equal (office-reader-grid-import-parse "1\n2\n3\n4" :max-rows 2) '(("1") ("2")))))

;;;; Detection

(ert-deftest orgi-detect-delimiter ()
  (should (equal (office-reader-grid-import-detect-delimiter "a,b,c\n1,2,3\n4,5,6") ","))
  (should (equal (office-reader-grid-import-detect-delimiter "a\tb\tc\n1\t2\t3") "\t"))
  (should (equal (office-reader-grid-import-detect-delimiter "a;b;c\n1;2;3") ";"))
  (should (equal (office-reader-grid-import-detect-delimiter "a|b\n1|2\n3|4") "|"))
  (should (equal (office-reader-grid-import-detect-delimiter "a b c\nd e f\ng h i") " "))
  (should (equal (office-reader-grid-import-detect-delimiter "just one column\nanother") ",")))

(ert-deftest orgi-detect-quoted-commas-do-not-count ()
  (should (equal (office-reader-grid-import-detect-delimiter
                  "name;note\n\"a,b,c\";x\n\"d,e,f\";y\n")
                 ";")))

(ert-deftest orgi-detect-semicolon-with-decimal-commas ()
  (should (equal (office-reader-grid-import-detect-delimiter
                  "Name;Price;Qty\nPen;1,50;3\nBook;12,99;1\nBag;103,5;2\n")
                 ";"))
  (should (equal (office-reader-grid-import-detect-delimiter "x,y\n1,2\n3,4\n") ",")))

(ert-deftest orgi-detect-encoding ()
  (should (eq (office-reader-grid-import-detect-encoding "\357\273\277a,b") 'utf-8-with-signature))
  (should (eq (office-reader-grid-import-detect-encoding "\377\376a\0") 'utf-16le-with-signature))
  (should (eq (office-reader-grid-import-detect-encoding "\376\377\0a") 'utf-16be-with-signature))
  (should (eq (office-reader-grid-import-detect-encoding (orgi--bytes "이름,나이\n가나다,3\n" 'utf-8))
              'utf-8))
  (should (eq (office-reader-grid-import-detect-encoding
               (orgi--bytes "이름,나이\n홍길동,30\n" 'korean-cp949))
              'korean-cp949))
  (should (eq (office-reader-grid-import-detect-encoding
               (orgi--bytes "이름,나이\n홍길동,30\n" 'euc-kr))
              'korean-cp949))
  (should (eq (office-reader-grid-import-detect-encoding (orgi--bytes "café,1\n" 'iso-8859-1))
              'windows-1252))
  (should (eq (office-reader-grid-import-detect-encoding "a\0b\0c\0,\0d\0") 'utf-16le))
  (should (eq (office-reader-grid-import-detect-encoding "plain,ascii\n") 'utf-8)))

(ert-deftest orgi-decode-strips-the-bom ()
  (should (equal (office-reader-grid-import-decode "\357\273\277a,b") "a,b"))
  (should (equal (office-reader-grid-import-decode "\377\376a\0,\0b\0") "a,b"))
  (should (equal (office-reader-grid-import-decode (orgi--bytes "한,글" 'korean-cp949)) "한,글"))
  (should (equal (office-reader-grid-import-decode (orgi--bytes "한,글" 'euc-kr) 'euc-kr) "한,글")))

;;;; Field formats

(ert-deftest orgi-number ()
  (should (eql (office-reader-grid-import-number "42") 42))
  (should (eql (office-reader-grid-import-number "-1.5") -1.5))
  (should (eql (office-reader-grid-import-number "1,234,567") 1234567))
  (should (eql (office-reader-grid-import-number "1.234,5" ?, ?.) 1234.5))
  (should (eql (office-reader-grid-import-number "12,5" ?, ?.) 12.5))
  (should (eql (office-reader-grid-import-number ".5") 0.5))
  (should (eql (office-reader-grid-import-number "1e3") 1000.0))
  (should (null (office-reader-grid-import-number "12,5")))
  (should (null (office-reader-grid-import-number "abc")))
  (should (null (office-reader-grid-import-number "")))
  (should (null (office-reader-grid-import-number "-")))
  (should (null (office-reader-grid-import-number "1.2.3")))
  (should (null (office-reader-grid-import-number "e5"))))

(ert-deftest orgi-date ()
  (should (equal (office-reader-grid-import-date "04/05/2026" "MDY") "2026-04-05"))
  (should (equal (office-reader-grid-import-date "04/05/2026" "DMY") "2026-05-04"))
  (should (equal (office-reader-grid-import-date "2026-04-05" "YMD") "2026-04-05"))
  (should (equal (office-reader-grid-import-date "2026.04.05" "YMD") "2026-04-05"))
  (should (equal (office-reader-grid-import-date "5.4.26" "DMY") "2026-04-05"))
  (should (equal (office-reader-grid-import-date "1/2/99" "MDY") "1999-01-02"))
  (should (equal (office-reader-grid-import-date "2026-04-05 13:30" "YMD") "2026-04-05 13:30"))
  (should (null (office-reader-grid-import-date "13/13/2026" "MDY")))
  (should (null (office-reader-grid-import-date "30/02/2026" "DMY")))
  (should (null (office-reader-grid-import-date "hello" "MDY"))))

(ert-deftest orgi-convert ()
  (should (eq (office-reader-grid-import-convert "" 'general) :null))
  (should (equal (office-reader-grid-import-convert "007" 'general) "'007"))
  (should (equal (office-reader-grid-import-convert "007" 'text) "'007"))
  (should (equal (office-reader-grid-import-convert "=1+1" 'general) "'=1+1"))
  (should (eql (office-reader-grid-import-convert "12" 'general) 12))
  (should (equal (office-reader-grid-import-convert "2026-04-05" 'general) "2026-04-05"))
  (should (eq (office-reader-grid-import-convert "true" 'general) t))
  (should (eq (office-reader-grid-import-convert "FALSE" 'general) :false))
  (should (equal (office-reader-grid-import-convert "1/2" 'general) "'1/2"))
  (should (equal (office-reader-grid-import-convert "03/04/2026" '(date . "DMY")) "2026-04-03"))
  (should (equal (office-reader-grid-import-convert "nonsense" '(date . "DMY")) "'nonsense"))
  (should (eql (office-reader-grid-import-convert "1.234,5" 'number ?, ?.) 1234.5))
  (should (equal (office-reader-grid-import-convert "x" 'number) "'x")))

;;;; The matrix

(ert-deftest orgi-matrix-honours-every-setting ()
  (let ((text "junk line\nname;qty;when;note\nPen;1,5;03/04/2026;a\nBag;2,25;04/05/2026\n"))
    (should (equal (office-reader-grid-import-matrix
                    text '(:skip 1 :delimiter ";" :header t
                                 :decimal ?, :thousands ?.
                                 :default-format general
                                 :formats ((1 . number) (2 . (date . "DMY")) (3 . skip))))
                   [["'name" "'qty" "'when"]
                    ["'Pen" 1.5 "2026-04-03"]
                    ["'Bag" 2.25 "2026-05-04"]]))))

(ert-deftest orgi-matrix-pads-short-rows ()
  (should (equal (office-reader-grid-import-matrix "a,b,c\n1\n" nil)
                 [["'a" "'b" "'c"] [1 :null :null]])))

(ert-deftest orgi-matrix-keeps-quoted-text-and-detects-delimiter ()
  (should (equal (office-reader-grid-import-matrix "x\t\"a\tb\"\n1\t2\n" nil)
                 [["'x" "'a\tb"] [1 2]])))

;;;; Quoting for output

(ert-deftest orgi-quote-field ()
  (should (equal (office-reader-grid-import-quote-field "plain" "," 'minimal) "plain"))
  (should (equal (office-reader-grid-import-quote-field "a,b" "," 'minimal) "\"a,b\""))
  (should (equal (office-reader-grid-import-quote-field "a,b" ";" 'minimal) "a,b"))
  (should (equal (office-reader-grid-import-quote-field "say \"x\"" "," 'minimal) "\"say \"\"x\"\"\""))
  (should (equal (office-reader-grid-import-quote-field "l1\nl2" "," 'minimal) "\"l1\nl2\""))
  (should (equal (office-reader-grid-import-quote-field "a" "," 'all) "\"a\""))
  (should (equal (office-reader-grid-import-quote-field "" "," 'all) "\"\"")))

(ert-deftest orgi-format-parse-round-trip ()
  (let ((rows '(("a" "b,c" "say \"hi\"") ("l1\nl2" "" "한글") ("1" "2" "3"))))
    (dolist (d '("," ";" "\t" "|"))
      (dolist (q '(minimal all))
        (should (equal (office-reader-grid-import-parse
                        (office-reader-grid-import-format-rows rows d q) :delimiter d)
                       rows))))))

;;;; With a real workbook

(defun orgi--head (file n)
  "The first N bytes of FILE, unibyte."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (let ((coding-system-for-read 'no-conversion))
      (insert-file-contents-literally file nil 0 n))
    (buffer-string)))

(defun orgi--slurp (file)
  "FILE decoded as UTF-8."
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(ert-deftest orgi-import-into-a-new-workbook-then-save-csv-and-tsv ()
  (orv-require 'grid)
  (let* ((dir (orgi--dir))
         (src (orgi--write (concat dir "in.csv")
                           (orgi--bytes "이름;값;날짜\n홍길동;1,5;03/04/2026\n\"a;b\";007;x\n"
                                        'korean-cp949)))
         (xlsx (concat dir "out.xlsx"))
         (wizard (office-reader-grid-import-text src)))
    (unwind-protect
        (with-current-buffer wizard
          (should (string-match-p "CP949" (buffer-string)))
          (should (string-match-p "Delimiter:  semicolon (detected)" (buffer-string)))
          (office-reader-grid-import-set :header t
                                         :formats '((1 . (number . ?,)) (2 . (date . "DMY"))))
          (should (string-match-p "홍길동" (buffer-string)))
          (office-reader-grid-import-set :output xlsx)
          (cl-letf (((symbol-function 'find-file) #'ignore))
            (office-reader-grid-import-finish)))
      (when (buffer-live-p wizard) (kill-buffer wizard)))
    (should (file-exists-p xlsx))
    (orv-visiting xlsx
      (let ((csv (concat dir "back.csv")) (tsv (concat dir "back.tsv"))
            (want '(("이름" "값" "날짜") ("홍길동" "1.5" "2026-04-03") ("a;b" "7" "x"))))
        (office-reader-formats-save 'grid-csv csv '(:delimiter semicolon :raw t))
        (office-reader-formats-save 'grid-tsv tsv '(:raw t))
        (should (equal (office-reader-grid-import-parse (orgi--slurp csv) :delimiter ";") want))
        (should (equal (office-reader-grid-import-parse (orgi--slurp tsv) :delimiter "\t") want))))))

(ert-deftest orgi-import-into-the-sheet-is-one-undo-step-and-keeps-text ()
  (orv-require 'grid)
  (let* ((dir (orgi--dir))
         (src (orgi--write (concat dir "in.tsv")
                           (orgi--bytes "\xef\xbb\xbfid\tn\r\n007\t=1+1\r\n\"a\nb\"\t2026-04-05\r\n" 'no-conversion))))
    (orv-visiting (orv-copy 'grid)
      (office-reader-toggle-read-only)
      (let ((before (length (car (office-reader-grid-dyn-undo-history office-reader--doc))))
            (cells-before (aref (office-reader-grid-dyn-viewport office-reader--doc 0 4 3 3 2) 4))
            (wizard (office-reader-grid-import-text src (current-buffer))))
        (with-current-buffer wizard
          (should (string-match-p "UTF-8 with BOM (detected)" (buffer-string)))
          (should (string-match-p "Delimiter:  tab (detected)" (buffer-string)))
          (office-reader-grid-import-set :cell "D5")
          (office-reader-grid-import-finish))
        (should (= (length (car (office-reader-grid-dyn-undo-history office-reader--doc)))
                   (1+ before)))
        (should (buffer-modified-p))
        (let* ((vp (office-reader-grid-dyn-viewport office-reader--doc 0 4 3 3 2))
               (cells (aref vp 4)))
          (should (equal (aref (aref (aref cells 0) 0) 0) "id"))
          (should (equal (aref (aref (aref cells 1) 0) 0) "007"))
          (should (equal (aref (aref (aref cells 1) 1) 0) "=1+1"))
          (should (equal (aref (aref (aref cells 2) 0) 0) "a\nb"))
          (should (equal (aref (aref (aref cells 2) 1) 0) "2026-04-05")))
        (office-reader-grid-dyn-undo office-reader--doc nil)
        (should (equal (aref (office-reader-grid-dyn-viewport office-reader--doc 0 4 3 3 2) 4)
                       cells-before))))))

(ert-deftest orgi-save-every-sheet-and-encodings ()
  (orv-require 'grid)
  (let ((dir (orgi--dir)))
    (orv-visiting (orv-copy 'grid "grid/multisheet.xlsx")
      (let* ((base (concat dir "book.csv"))
             (files (office-reader-formats-save 'grid-csv base '(:sheets all :quoting all))))
        (should (equal (mapcar #'file-name-nondirectory files)
                       '("book-Data.csv" "book-Second.csv" "book-Third.csv")))
        (should (string-prefix-p "\"Item\"," (orgi--slurp (car files))))
        (should (string-match-p "\r\n" (orgi--head (car files) 1000)))
        (let ((lf (office-reader-formats-save 'grid-csv (concat dir "lf.csv")
                                              '(:eol lf :encoding utf-8-with-signature))))
          (should (equal (orgi--head (car lf) 3) "\357\273\277"))
          (should-not (string-match-p "\r" (orgi--head (car lf) 1000))))
        (should-error (office-reader-formats-save 'grid-csv (concat dir "x.csv") '(:delimiter custom))
                      :type 'user-error)))))

(provide 'office-reader-grid-import-test)
;;; office-reader-grid-import-test.el ends here
