;;; office-reader-grid-import.el --- Text import wizard and CSV/TSV saving for grids -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-grid-import-text' is Excel's Text Import Wizard for CSV, TSV
;; and other delimited text: choose the encoding, the delimiter, the text
;; qualifier, the header and skipped rows and a format for each column while a
;; preview of the first rows follows every change, then import into a new
;; workbook or into the current sheet at a cell (one undo step).
;;
;; Everything that decides a result is a pure function: detecting the encoding
;; and the delimiter, parsing RFC 4180 text (quoted separators, doubled quotes,
;; quoted line breaks, CRLF, BOM), and converting a field by its column format.
;;
;; `office-reader-grid-save-text' is the other direction: the active sheet or
;; every sheet as CSV or TSV with the delimiter, encoding, quoting and line
;; ends of your choice.  The cells come from the engine's own CSV export (shown
;; text, or raw values with ISO 8601 dates), so formulas are always saved as
;; their values.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'calendar)
(require 'office-reader-core)
(require 'office-reader-formats)
(require 'office-reader-jobs)

(declare-function office-reader-require-module "office-reader")
(declare-function office-reader-grid-dyn-new "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-execute "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-save "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-sheets "office-reader-grid-dyn")
(declare-function office-reader-grid-active-ref "office-reader-grid")
(declare-function office-reader-execute "office-reader-core")
(defvar office-reader-grid--sheet)

(defgroup office-reader-grid-import nil
  "Importing and saving delimited text in grids."
  :group 'office-reader-formats
  :prefix "office-reader-grid-import-")

(defcustom office-reader-grid-import-preview-rows 12
  "Rows of the parsed text the wizard previews."
  :type 'natnum
  :group 'office-reader-grid-import)

(defcustom office-reader-grid-import-preview-columns 10
  "Columns the wizard previews."
  :type 'natnum
  :group 'office-reader-grid-import)

(defcustom office-reader-grid-import-cell-width 16
  "Width in columns of one previewed cell."
  :type 'natnum
  :group 'office-reader-grid-import)

;;;; Encoding

(defconst office-reader-grid-import-encodings
  (append '((auto . "Auto-detect"))
          office-reader-formats-encodings
          '((utf-16le . "UTF-16 LE (no BOM)") (utf-16be . "UTF-16 BE (no BOM)")))
  "Encodings the wizard can read, as (CODING-SYSTEM . LABEL).")

(defun office-reader-grid-import--hangul-p (string)
  "Non-nil when STRING holds a Hangul syllable and no undecodable byte."
  (and (string-match-p "[가-힣]" string)
       (not (memq 'eight-bit (find-charset-string string)))))

(defun office-reader-grid-import-detect-encoding (bytes)
  "The coding system that reads the unibyte string BYTES.
A byte-order mark decides first; then UTF-16 without a BOM (a NUL beside most
ASCII), then valid UTF-8, then CP949 (the Korean superset of EUC-KR) when the
text decodes to Hangul, and Windows-1252 otherwise."
  (let ((n (length bytes)))
    (cond
     ((string-prefix-p "\357\273\277" bytes) 'utf-8-with-signature)
     ((string-prefix-p "\377\376" bytes) 'utf-16le-with-signature)
     ((string-prefix-p "\376\377" bytes) 'utf-16be-with-signature)
     ((and (>= n 4)
           (let ((sample (min n 400)) (odd 0) (even 0))
             (dotimes (i sample)
               (when (zerop (aref bytes i)) (if (cl-oddp i) (cl-incf odd) (cl-incf even))))
             (cond ((> odd (/ sample 4)) 'utf-16le)
                   ((> even (/ sample 4)) 'utf-16be)))))
     ((not (memq 'eight-bit (find-charset-string (decode-coding-string bytes 'utf-8 t))))
      'utf-8)
     ((office-reader-grid-import--hangul-p (decode-coding-string bytes 'korean-cp949 t))
      'korean-cp949)
     (t 'windows-1252))))

(defun office-reader-grid-import-decode (bytes &optional coding)
  "BYTES decoded in CODING (default: detected), without a byte-order mark."
  (let ((coding (if (or (null coding) (eq coding 'auto))
                    (office-reader-grid-import-detect-encoding bytes)
                  coding)))
    (decode-coding-string bytes coding t)))

;;;; Parsing

(cl-defun office-reader-grid-import-parse (text &key (delimiter ",") (qualifier ?\") consecutive max-rows)
  "Split TEXT into rows of fields, as RFC 4180 describes.
DELIMITER is a non-empty string, QUALIFIER a character or nil.  A field that
starts with the qualifier runs to the closing qualifier: delimiters and line
breaks inside it belong to the field and a doubled qualifier is one.  Rows end
at CRLF, LF or CR.  CONSECUTIVE reads a run of delimiters as one.  Stop after
MAX-ROWS rows when given.  A final line break does not start another row."
  (when (string-empty-p delimiter)
    (error "The delimiter is empty"))
  (let* ((n (length text))
         (dl (length delimiter))
         (d0 (aref delimiter 0))
         (i 0) (rows nil) (row nil) (count 0) (field-start 0) (quoted nil)
         (buf (generate-new-buffer " *office-reader-csv*" t)))
    (cl-flet ((delim-at (k)
                (and (eq (aref text k) d0)
                     (<= (+ k dl) n)
                     (or (= dl 1) (eq t (compare-strings delimiter nil nil text k (+ k dl))))))
              (finish-field (end)
                (push (if quoted
                          (prog1 (with-current-buffer buf (buffer-string))
                            (with-current-buffer buf (erase-buffer)))
                        (substring text field-start end))
                      row)
                (setq quoted nil)))
      (unwind-protect
          (progn
            (while (and (< i n) (or (null max-rows) (< count max-rows)))
              (let ((c (aref text i)))
                (cond
                 ((and qualifier (eq c qualifier) (= i field-start) (not quoted))
                  (setq quoted t)
                  (cl-incf i)
                  (let ((closed nil))
                    (while (and (< i n) (not closed))
                      (let ((q (aref text i)))
                        (cond ((and (eq q qualifier) (< (1+ i) n) (eq (aref text (1+ i)) qualifier))
                               (with-current-buffer buf (insert qualifier))
                               (cl-incf i 2))
                              ((eq q qualifier) (setq closed t) (cl-incf i))
                              (t (with-current-buffer buf (insert q)) (cl-incf i)))))
                    (while (and (< i n)
                                (not (delim-at i))
                                (not (memq (aref text i) '(?\n ?\r))))
                      (with-current-buffer buf (insert (aref text i)))
                      (cl-incf i))))
                 ((delim-at i)
                  (finish-field i)
                  (cl-incf i dl)
                  (when consecutive
                    (while (and (< i n) (delim-at i)) (cl-incf i dl)))
                  (setq field-start i))
                 ((memq c '(?\n ?\r))
                  (finish-field i)
                  (push (nreverse row) rows)
                  (setq row nil)
                  (cl-incf count)
                  (cl-incf i (if (and (eq c ?\r) (< (1+ i) n) (eq (aref text (1+ i)) ?\n)) 2 1))
                  (setq field-start i))
                 (t (when quoted (with-current-buffer buf (insert c)))
                    (cl-incf i)))))
            (when (and (or (null max-rows) (< count max-rows))
                       (or row (> n field-start) quoted))
              (finish-field n)
              (push (nreverse row) rows)))
        (kill-buffer buf)))
    (nreverse rows)))

(defconst office-reader-grid-import-delimiters
  '((tab . "\t") (comma . ",") (semicolon . ";") (pipe . "|") (space . " "))
  "Delimiters the wizard knows by name, in the order detection prefers them.")

(defun office-reader-grid-import--consistent-columns (text delimiter)
  "Columns per row of TEXT split at DELIMITER when most rows agree, else nil."
  (let* ((rows (cl-remove-if (lambda (r) (equal r '("")))
                             (office-reader-grid-import-parse
                              text :delimiter delimiter :max-rows 30
                              :consecutive (equal delimiter " "))))
         (counts (mapcar #'length rows)))
    (when counts
      (let* ((modal (car (sort (delete-dups (copy-sequence counts))
                               (lambda (a b) (> (cl-count a counts) (cl-count b counts))))))
             (agree (cl-count modal counts)))
        (and (>= modal 2) (>= (* 5 agree) (* 4 (length counts))) modal)))))

(defun office-reader-grid-import--decimal-commas-p (text)
  "Non-nil when nearly every comma in TEXT sits between digits."
  (let ((total (cl-count ?, text)) (decimal 0) (start 0))
    (while (string-match "[0-9],[0-9]" text start)
      (cl-incf decimal)
      (setq start (1+ (match-beginning 0))))
    (and (> total 0) (>= (* 10 decimal) (* 9 total)))))

(defun office-reader-grid-import-detect-delimiter (text)
  "The delimiter string of TEXT: tab, comma, semicolon, pipe or space.
A candidate qualifies when most of the first rows split into the same number
(two or more) of fields.  Tab wins, then comma, then semicolon, pipe and space;
commas that are all decimal separators (1,5;2,5) rank below the semicolon.
Text no candidate splits is read as a comma file with one column."
  (let* ((order (mapcar #'cdr office-reader-grid-import-delimiters))
         (order (if (and (office-reader-grid-import--decimal-commas-p text)
                         (member ";" order))
                    (append (remove "," order) (list ","))
                  order)))
    (or (cl-find-if (lambda (d) (office-reader-grid-import--consistent-columns text d)) order)
        ",")))

;;;; Field conversion

(defun office-reader-grid-import-number (string &optional decimal thousands)
  "STRING as a number with DECIMAL (default ?.) and THOUSANDS (default ?,)
separators, or nil when it is not one.  Spaces around it are ignored."
  (let* ((decimal (or decimal ?.))
         (thousands (or thousands ?,))
         (d (regexp-quote (char-to-string decimal)))
         (th (regexp-quote (char-to-string thousands)))
         (s (string-trim string))
         (re (format "\\`[-+]?\\(?:[0-9]\\{1,3\\}\\(?:%s[0-9]\\{3\\}\\)+\\|[0-9]+\\)?\\(?:%s[0-9]+\\)?\\(?:[eE][-+]?[0-9]+\\)?\\'" th d)))
    (when (and (string-match-p re s) (string-match-p "[0-9]" s)
               (not (string-match-p "\\`[-+]?\\(?:e\\|E\\)" s))
               (not (string-match-p (format "\\`[-+]?%s[eE]" d) s)))
      (let* ((plain (replace-regexp-in-string th "" s))
             (plain (replace-regexp-in-string d "." plain))
             (plain (if (string-match-p "\\`[-+]?\\." plain) (replace-regexp-in-string "\\." "0." plain) plain))
             (plain (string-remove-prefix "+" plain))
             (value (string-to-number plain)))
        value))))

(defun office-reader-grid-import-date (string order)
  "STRING as an ISO 8601 date (with the time when it has one), or nil.
ORDER is \"MDY\", \"DMY\" or \"YMD\".  The parts are separated by -, / . or
spaces; a two-digit year means 1930-2029."
  (when (string-match "\\`[ \t]*\\([0-9]+\\)[-/. ]+\\([0-9]+\\)[-/. ]+\\([0-9]+\\)\\.?\\(?:[ T]+\\([0-9]+:[0-9][0-9]\\(?::[0-9][0-9]\\)?\\)\\)?[ \t]*\\'" string)
    (let* ((a (string-to-number (match-string 1 string)))
           (b (string-to-number (match-string 2 string)))
           (c (string-to-number (match-string 3 string)))
           (time (match-string 4 string))
           (ylen (length (match-string (pcase order ("YMD" 1) (_ 3)) string)))
           (y (pcase order ("MDY" c) ("DMY" c) ("YMD" a) (_ (error "Unknown date order %s" order))))
           (m (pcase order ("MDY" a) ("DMY" b) (_ b)))
           (d (pcase order ("MDY" b) ("DMY" a) (_ c)))
           (y (if (<= ylen 2) (if (< y 30) (+ 2000 y) (+ 1900 y)) y)))
      (when (and (<= 1 m 12) (>= d 1)
                 (<= d (calendar-last-day-of-month m y))
                 (<= 1 y 9999))
        (format "%04d-%02d-%02d%s" y m d (if time (concat " " time) ""))))))

(defun office-reader-grid-import-convert (string format &optional decimal thousands)
  "STRING as the value its column FORMAT gives it, ready for `range.setValues'.
FORMAT is `general', `text', `skip', (date . ORDER) or `number'.  Text, and
every General field that is not a number, an ISO date or a boolean, carries a
leading apostrophe so the engine keeps it as typed (a leading = never becomes
a formula, \"007\" and \"1/2\" stay text).  An empty field is `:null'.  A field
a Date or Number column cannot read stays text."
  (cond
   ((string-empty-p string) :null)
   ((eq format 'text) (concat "'" string))
   ((eq format 'number)
    (or (office-reader-grid-import-number string decimal thousands) (concat "'" string)))
   ((eq (car-safe format) 'date)
    (or (office-reader-grid-import-date string (cdr format)) (concat "'" string)))
   (t
    (cond
     ((and (not (string-match-p "\\`[ \t]*[-+]?0[0-9]" string))
           (office-reader-grid-import-number string decimal thousands)))
     ((string-match-p "\\`[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\(?:[ T][0-9]\\{2\\}:[0-9]\\{2\\}\\(?::[0-9]\\{2\\}\\)?\\)?\\'" string)
      string)
     ((string-match-p "\\`TRUE\\'" (upcase string)) t)
     ((string-match-p "\\`FALSE\\'" (upcase string)) :false)
     (t (concat "'" string))))))

;;;; The wizard's model

(defun office-reader-grid-import--format-of (settings column)
  "The format of COLUMN (0-based) in SETTINGS."
  (or (cdr (assq column (plist-get settings :formats)))
      (plist-get settings :default-format)
      'general))

(defun office-reader-grid-import-rows (text settings &optional max-rows)
  "The rows of TEXT SETTINGS select: delimiter, qualifier and skipped rows.
SETTINGS is a plist (:delimiter :consecutive :qualifier :skip); a nil
:delimiter is detected.  MAX-ROWS limits the rows parsed (after the skipped)."
  (let* ((skip (or (plist-get settings :skip) 0))
         (delimiter (or (plist-get settings :delimiter)
                        (office-reader-grid-import-detect-delimiter text)))
         (rows (office-reader-grid-import-parse
                text :delimiter delimiter
                :qualifier (if (plist-member settings :qualifier) (plist-get settings :qualifier) ?\")
                :consecutive (plist-get settings :consecutive)
                :max-rows (and max-rows (+ skip max-rows)))))
    (nthcdr skip rows)))

(defun office-reader-grid-import-matrix (text settings)
  "The values TEXT imports as under SETTINGS: a vector of row vectors.
:formats maps column numbers to a format (see
`office-reader-grid-import-convert'),
:default-format covers the others, :header keeps the first row as text,
:decimal and :thousands are the number separators.  Skipped columns are left
out; short rows are padded with :null so the matrix is rectangular."
  (let* ((rows (office-reader-grid-import-rows text settings))
         (width (apply #'max 0 (mapcar #'length rows)))
         (keep (cl-remove-if (lambda (c) (eq (office-reader-grid-import--format-of settings c) 'skip))
                             (number-sequence 0 (1- width))))
         (header (plist-get settings :header))
         (decimal (plist-get settings :decimal))
         (thousands (plist-get settings :thousands)))
    (vconcat
     (cl-loop for row in rows
              for first = t then nil
              collect (vconcat
                       (mapcar (lambda (c)
                                 (let ((field (nth c row)))
                                   (if (null field) :null
                                     (office-reader-grid-import-convert
                                      field
                                      (if (and header first) 'text
                                        (office-reader-grid-import--format-of settings c))
                                      decimal thousands))))
                               keep))))))

(defun office-reader-grid-import--count-rows (text settings)
  "Rows TEXT has under SETTINGS."
  (length (office-reader-grid-import-rows text settings)))

;;;; Applying the import

(defconst office-reader-grid-import--max-rows 1048576)
(defconst office-reader-grid-import--max-columns 16384)

(defun office-reader-grid-import--check-size (matrix)
  "Signal a `user-error' when MATRIX does not fit in a sheet."
  (when (> (length matrix) office-reader-grid-import--max-rows)
    (user-error "%d rows do not fit in a sheet (the limit is %d)"
                (length matrix) office-reader-grid-import--max-rows))
  (when (> (length (if (> (length matrix) 0) (aref matrix 0) [])) office-reader-grid-import--max-columns)
    (user-error "More than %d columns do not fit in a sheet" office-reader-grid-import--max-columns)))

(defun office-reader-grid-import-into-sheet (buffer cell matrix)
  "Write MATRIX into the sheet shown in grid BUFFER starting at CELL.
One engine command, so one undo step.  Return the engine result."
  (office-reader-grid-import--check-size matrix)
  (with-current-buffer buffer
    (office-reader--require-editing)
    (office-reader-execute "range.setValues" (list :range cell :values matrix :parse t))))

(defun office-reader-grid-import--write-new-workbook (file matrix)
  "Write MATRIX into a new workbook saved as FILE."
  (office-reader-grid-import--check-size matrix)
  (office-reader-require-module 'grid)
  (let ((doc (office-reader-grid-dyn-new)))
    (office-reader-grid-dyn-execute
     doc "range.setValues"
     (json-serialize (list :range "A1" :values matrix :parse t)))
    (office-reader-grid-dyn-save doc file "xlsx")))

(defun office-reader-grid-import-into-new-workbook (file matrix)
  "Write MATRIX into a new workbook saved as FILE and visit it."
  (office-reader-grid-import--write-new-workbook file matrix)
  (find-file file))

;;;; The wizard buffer

(defvar-local office-reader-grid-import--state nil
  "The wizard's state: a plist.\nKeys :file :bytes :encoding :settings :target :cell :grid :output.")

(defconst office-reader-grid-import--format-names
  '(("General" . general) ("Text" . text) ("Skip (do not import)" . skip)
    ("Date: month day year" . (date . "MDY")) ("Date: day month year" . (date . "DMY"))
    ("Date: year month day" . (date . "YMD"))
    ("Number, decimal point (1,234.5)" . (number . ?.)) ("Number, decimal comma (1.234,5)" . (number . ?,))))

(defun office-reader-grid-import--format-label (format)
  "Short name of column FORMAT."
  (pcase format
    ('general "General") ('text "Text") ('skip "Skip")
    (`(date . ,order) (format "Date %s" order))
    (`(number . ,sep) (format "Number %c" sep))
    (_ "General")))

(defun office-reader-grid-import--effective-settings (state)
  "STATE's settings with the number separators of its Number columns applied.
A column's format (number . SEPARATOR) is flattened to `number' with the
sheet-wide :decimal and :thousands set to that separator and its partner."
  (let* ((settings (copy-sequence (plist-get state :settings)))
         (formats (plist-get settings :formats))
         (numbers (cl-remove-if-not (lambda (f) (eq (car-safe (cdr f)) 'number)) formats))
         (default (plist-get settings :default-format))
         (decimal (or (cdr-safe (cdr (car numbers)))
                      (and (eq (car-safe default) 'number) (cdr default)))))
    (when decimal
      (setq settings (plist-put settings :decimal decimal))
      (setq settings (plist-put settings :thousands (if (eq decimal ?,) ?. ?,))))
    (plist-put settings :formats
               (mapcar (lambda (f) (if (eq (car-safe (cdr f)) 'number) (cons (car f) 'number) f))
                       formats))))

(defun office-reader-grid-import--flatten (settings)
  "SETTINGS with a Number default format turned into `number'."
  (if (eq (car-safe (plist-get settings :default-format)) 'number)
      (plist-put (copy-sequence settings) :default-format 'number)
    settings))

(defun office-reader-grid-import--text (state)
  "The decoded text of the file in STATE."
  (office-reader-grid-import-decode (plist-get state :bytes) (plist-get state :encoding)))

(defun office-reader-grid-import-settings (state)
  "The settings plist `office-reader-grid-import-matrix' takes for STATE."
  (office-reader-grid-import--flatten (office-reader-grid-import--effective-settings state)))

(defun office-reader-grid-import--delimiter-name (delimiter)
  "A readable name for DELIMITER."
  (or (car (rassoc delimiter office-reader-grid-import-delimiters))
      (format "%S" delimiter)))

(defun office-reader-grid-import--pad (string width)
  "STRING cut or padded to WIDTH display columns."
  (let ((s (truncate-string-to-width (replace-regexp-in-string "[\n\r\t]" "¶" string) width nil nil "…")))
    (concat s (make-string (max 0 (- width (string-width s))) ?\s))))

(defun office-reader-grid-import--render ()
  "Redraw the wizard buffer from its state."
  (let* ((state office-reader-grid-import--state)
         (text (office-reader-grid-import--text state))
         (settings (plist-get state :settings))
         (delimiter (or (plist-get settings :delimiter)
                        (office-reader-grid-import-detect-delimiter text)))
         (auto (null (plist-get settings :delimiter)))
         (coding (plist-get state :encoding))
         (detected (office-reader-grid-import-detect-encoding (plist-get state :bytes)))
         (preview (office-reader-grid-import-rows
                   text (plist-put (copy-sequence (office-reader-grid-import-settings state))
                                   :delimiter delimiter)
                   office-reader-grid-import-preview-rows))
         (width (apply #'max 0 (mapcar #'length preview)))
         (shown (min width office-reader-grid-import-preview-columns))
         (cw office-reader-grid-import-cell-width)
         (inhibit-read-only t)
         (point (point)))
    (erase-buffer)
    (insert (propertize (format "Text import: %s\n\n" (abbreviate-file-name (plist-get state :file)))
                        'face 'bold))
    (insert (format "  e  Encoding:   %s%s\n"
                    (cdr (assq (if (eq coding 'auto) detected coding)
                               office-reader-grid-import-encodings))
                    (if (eq coding 'auto) " (detected)" "")))
    (insert (format "  d  Delimiter:  %s%s\n" (office-reader-grid-import--delimiter-name delimiter)
                    (if auto " (detected)" "")))
    (insert (format "  c  Treat consecutive delimiters as one:  %s\n"
                    (if (plist-get settings :consecutive) "yes" "no")))
    (insert (format "  Q  Text qualifier:  %s\n"
                    (if-let* ((q (if (plist-member settings :qualifier) (plist-get settings :qualifier) ?\")))
                        (char-to-string q) "none")))
    (insert (format "  h  First row is a header (kept as text):  %s\n"
                    (if (plist-get settings :header) "yes" "no")))
    (insert (format "  s  Skip the first rows:  %d\n" (or (plist-get settings :skip) 0)))
    (insert (format "  n  Default column format:  %s\n"
                    (office-reader-grid-import--format-label (or (plist-get settings :default-format) 'general))))
    (insert (format "  f  Column format (columns with their own: %s)\n"
                    (or (mapconcat (lambda (f) (format "%d=%s" (1+ (car f))
                                                       (office-reader-grid-import--format-label (cdr f))))
                                   (plist-get settings :formats) ", ")
                        "none")))
    (insert (format "  t  Import into:  %s\n"
                    (if (eq (plist-get state :target) 'sheet)
                        (format "the sheet of %s at %s" (buffer-name (plist-get state :grid))
                                (plist-get state :cell))
                      (format "a new workbook, %s" (abbreviate-file-name (plist-get state :output))))))
    (insert (format "\nPreview, %d of %d rows:\n\n"
                    (length preview)
                    (office-reader-grid-import--count-rows
                     text (plist-put (copy-sequence (office-reader-grid-import-settings state))
                                     :delimiter delimiter))))
    (insert "  " (mapconcat
                 (lambda (c)
                   (office-reader-grid-import--pad
                    (format "%d %s" (1+ c)
                            (office-reader-grid-import--format-label
                             (office-reader-grid-import--format-of settings c)))
                    cw))
                 (number-sequence 0 (1- shown)) " ")
            (if (> width shown) (format "  … %d more" (- width shown)) "")
            "\n")
    (dolist (row preview)
      (insert "  "
              (mapconcat (lambda (c) (office-reader-grid-import--pad (or (nth c row) "") cw))
                         (number-sequence 0 (1- shown)) " ")
              "\n"))
    (insert "\n  RET import   g redraw   q cancel\n")
    (goto-char (min point (point-max)))))

(defun office-reader-grid-import-set (&rest plist)
  "Set wizard options from PLIST and redraw the preview.
Keys: :encoding :delimiter :consecutive :qualifier :header :skip :default-format
:formats, and for the target :target (`sheet' or `new'), :cell, :output."
  (cl-loop for (key value) on plist by #'cddr
           do (setq office-reader-grid-import--state
                    (if (memq key '(:target :cell :output :encoding))
                        (plist-put office-reader-grid-import--state key value)
                      (plist-put office-reader-grid-import--state :settings
                                 (plist-put (copy-sequence
                                             (plist-get office-reader-grid-import--state :settings))
                                            key value)))))
  (office-reader-grid-import--render))

(defun office-reader-grid-import-set-format (column format)
  "Give 0-based COLUMN the FORMAT (nil removes its own format)."
  (let* ((settings (plist-get office-reader-grid-import--state :settings))
         (formats (assq-delete-all column (copy-sequence (plist-get settings :formats)))))
    (office-reader-grid-import-set :formats (if format (cons (cons column format) formats) formats))))

(defun office-reader-grid-import--child-form (text-file settings target out)
  "The form a child Emacs evaluates to build the matrix of TEXT-FILE under SETTINGS.
TARGET `sheet' leaves the matrix as JSON in OUT, `workbook' a new workbook
saved as OUT.  The value is (ROWS . COLUMNS)."
  `(progn
     (require 'office-reader-grid-import)
     (let* ((text (with-temp-buffer
                    (let ((coding-system-for-read 'utf-8-unix))
                      (insert-file-contents ,text-file))
                    (buffer-string)))
            (matrix (office-reader-grid-import-matrix text ',settings)))
       (when (zerop (length matrix))
         (user-error "The file has no rows to import"))
       ,(if (eq target 'sheet)
            `(progn
               (office-reader-grid-import--check-size matrix)
               (let ((coding-system-for-write 'no-conversion))
                 (write-region (json-serialize matrix) nil ,out nil 'silent)))
          `(office-reader-grid-import--write-new-workbook ,out matrix))
       (cons (length matrix) (length (aref matrix 0))))))

(defun office-reader-grid-import--read-matrix (file)
  "The matrix the child Emacs left as JSON in FILE."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (json-parse-string (buffer-string) :object-type 'plist :array-type 'array
                       :null-object :null :false-object :false)))

(defun office-reader-grid-import--finish-in-background (state settings wizard)
  "Import STATE's text under SETTINGS in a child Emacs; close WIZARD on success.
Parsing and converting a large file takes tens of seconds, so a child does it;
this Emacs only reads the result into the engine."
  (when (office-reader-jobs-buffer-jobs wizard)
    (user-error "This import is already running"))
  (let* ((sheet (eq (plist-get state :target) 'sheet))
         (dir (make-temp-file "office-reader-import-" t))
         (text-file (expand-file-name "text" dir))
         (out (if sheet (expand-file-name "matrix.json" dir) (plist-get state :output)))
         (grid (plist-get state :grid))
         (cell (plist-get state :cell)))
    (let ((coding-system-for-write 'utf-8-unix))
      (write-region (office-reader-grid-import--text state) nil text-file nil 'silent))
    (let ((job (office-reader-jobs-run
                (format "Import %s" (file-name-nondirectory (or (plist-get state :file) "text")))
                (lambda (job)
                  (office-reader-jobs-run-emacs
                   job (office-reader-grid-import--child-form
                        text-file settings (if sheet 'sheet 'workbook) out)))
                :buffer wizard :file (and (not sheet) out)
                :callback
                (lambda (size)
                  (unwind-protect
                      (progn
                        (if sheet
                            (office-reader-grid-import-into-sheet
                             grid cell (office-reader-grid-import--read-matrix out))
                          (find-file out))
                        (message "Imported %d rows × %d columns" (car size) (cdr size))
                        (when (buffer-live-p wizard) (kill-buffer wizard)))
                    (delete-directory dir t))))))
      (setf (office-reader-job-cleanup-fn job)
            (lambda ()
              (unless (eq (office-reader-job-state job) 'done)
                (delete-directory dir t))))
      job)))

(defun office-reader-grid-import-finish ()
  "Import the text into the chosen target and close the wizard.
Run interactively, a child Emacs does the parsing and Emacs stays usable; the
wizard closes when the import is done."
  (interactive)
  (let* ((state office-reader-grid-import--state)
         (settings (plist-put (copy-sequence (office-reader-grid-import-settings state))
                              :delimiter (or (plist-get (plist-get state :settings) :delimiter)
                                             (office-reader-grid-import-detect-delimiter
                                              (office-reader-grid-import--text state)))))
         (wizard (current-buffer))
         (sheet (eq (plist-get state :target) 'sheet)))
    (when (and (not sheet)
               (file-exists-p (plist-get state :output))
               (not (y-or-n-p (format "%s exists; replace it? "
                                      (abbreviate-file-name (plist-get state :output))))))
      (user-error "Not imported"))
    (if (and (called-interactively-p 'any)
             office-reader-async-save
             (not noninteractive)
             (not office-reader-synchronous))
        (office-reader-grid-import--finish-in-background state settings wizard)
      (let ((matrix (office-reader-grid-import-matrix (office-reader-grid-import--text state) settings)))
        (when (zerop (length matrix))
          (user-error "The file has no rows to import"))
        (if sheet
            (office-reader-grid-import-into-sheet (plist-get state :grid) (plist-get state :cell) matrix)
          (office-reader-grid-import-into-new-workbook (plist-get state :output) matrix))
        (message "Imported %d rows × %d columns" (length matrix) (length (aref matrix 0)))
        (when (buffer-live-p wizard) (kill-buffer wizard))))))

(defun office-reader-grid-import-cancel ()
  "Close the wizard without importing."
  (interactive)
  (quit-window t))

(defun office-reader-grid-import--read-choice (prompt alist &optional default)
  "Ask PROMPT among the names of ALIST (NAME . VALUE); return the value."
  (let ((name (completing-read prompt (mapcar #'car alist) nil t nil nil default)))
    (cdr (assoc name alist))))

(defun office-reader-grid-import-read-encoding ()
  "Choose the encoding of the file."
  (interactive)
  (office-reader-grid-import-set
   :encoding (office-reader-grid-import--read-choice
              "Encoding: " (mapcar (lambda (e) (cons (cdr e) (car e)))
                                   office-reader-grid-import-encodings)
              "Auto-detect")))

(defun office-reader-grid-import-read-delimiter ()
  "Choose the delimiter: detected, a named one or your own."
  (interactive)
  (let ((choice (office-reader-grid-import--read-choice
                 "Delimiter: "
                 (append '(("Auto-detect" . auto))
                         (mapcar (lambda (d) (cons (capitalize (symbol-name (car d))) (cdr d)))
                                 office-reader-grid-import-delimiters)
                         '(("Other…" . other)))
                 "Auto-detect")))
    (office-reader-grid-import-set
     :delimiter (pcase choice
                  ('auto nil)
                  ('other (read-string "Delimiter (one or more characters): "))
                  (_ choice)))))

(defun office-reader-grid-import-toggle-consecutive ()
  "Toggle treating consecutive delimiters as one."
  (interactive)
  (office-reader-grid-import-set
   :consecutive (not (plist-get (plist-get office-reader-grid-import--state :settings) :consecutive))))

(defun office-reader-grid-import-read-qualifier ()
  "Choose the text qualifier."
  (interactive)
  (office-reader-grid-import-set
   :qualifier (office-reader-grid-import--read-choice
               "Text qualifier: " '(("\"" . ?\") ("'" . ?') ("none" . nil)) "\"")))

(defun office-reader-grid-import-toggle-header ()
  "Toggle whether the first row is a header."
  (interactive)
  (office-reader-grid-import-set
   :header (not (plist-get (plist-get office-reader-grid-import--state :settings) :header))))

(defun office-reader-grid-import-read-skip ()
  "Ask how many rows to skip."
  (interactive)
  (office-reader-grid-import-set :skip (max 0 (read-number "Skip rows: " 0))))

(defun office-reader-grid-import-read-default-format ()
  "Choose the format of columns without their own."
  (interactive)
  (office-reader-grid-import-set
   :default-format (office-reader-grid-import--read-choice
                    "Default format: " office-reader-grid-import--format-names "General")))

(defun office-reader-grid-import-read-format ()
  "Choose a format for one column, or `all' to reset every column."
  (interactive)
  (let ((column (read-number "Column number: " 1)))
    (office-reader-grid-import-set-format
     (1- (truncate column))
     (office-reader-grid-import--read-choice
      (format "Format of column %d: " (truncate column))
      (cons '("Default" . nil) office-reader-grid-import--format-names)
      "Default"))))

(defun office-reader-grid-import-read-target ()
  "Choose between a new workbook and the sheet the wizard was started from."
  (interactive)
  (let* ((state office-reader-grid-import--state)
         (grid (plist-get state :grid))
         (choice (completing-read
                  "Import into: "
                  (append (when (buffer-live-p grid) '("The current sheet at a cell"))
                          '("A new workbook"))
                  nil t)))
    (if (equal choice "A new workbook")
        (office-reader-grid-import-set
         :target 'new
         :output (expand-file-name
                  (read-file-name "Save the new workbook as: "
                                  (file-name-directory (plist-get state :file))
                                  nil nil
                                  (concat (file-name-base (plist-get state :file)) ".xlsx"))))
      (office-reader-grid-import-set
       :target 'sheet
       :cell (upcase (read-string "First cell: "
                                  (with-current-buffer grid (office-reader-grid-active-ref))))))))

(defvar-keymap office-reader-grid-import-mode-map
  :doc "Keys of the text import wizard."
  :parent special-mode-map
  "e" #'office-reader-grid-import-read-encoding
  "d" #'office-reader-grid-import-read-delimiter
  "c" #'office-reader-grid-import-toggle-consecutive
  "Q" #'office-reader-grid-import-read-qualifier
  "h" #'office-reader-grid-import-toggle-header
  "s" #'office-reader-grid-import-read-skip
  "n" #'office-reader-grid-import-read-default-format
  "f" #'office-reader-grid-import-read-format
  "t" #'office-reader-grid-import-read-target
  "g" (lambda () (interactive) (office-reader-grid-import--render))
  "RET" #'office-reader-grid-import-finish
  "C-c C-c" #'office-reader-grid-import-finish
  "q" #'office-reader-grid-import-cancel
  "C-c C-k" #'office-reader-grid-import-cancel)

(define-derived-mode office-reader-grid-import-mode special-mode "Text-Import"
  "Wizard that turns delimited text into grid cells.
\\{office-reader-grid-import-mode-map}"
  (setq truncate-lines t))

(defun office-reader-grid-import--read-bytes (file)
  "The bytes of FILE as a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (let ((coding-system-for-read 'no-conversion))
      (insert-file-contents-literally file))
    (buffer-string)))

;;;###autoload
(defun office-reader-grid-import-text (file &optional grid-buffer)
  "Import the delimited text FILE through the wizard.
The wizard detects the encoding and the delimiter and previews the result;
change anything with the keys it lists, then RET.  From a grid buffer the
default target is the current sheet at the active cell (one undo step);
otherwise, or with \\`t', a new workbook next to FILE."
  (interactive
   (list (read-file-name "Text file to import: " nil nil t
                         (and buffer-file-name
                              (member (downcase (or (file-name-extension buffer-file-name) ""))
                                      '("csv" "tsv" "txt" "tab"))
                              (file-name-nondirectory buffer-file-name)))
         (and (derived-mode-p 'office-reader-grid-mode) (current-buffer))))
  (let* ((file (expand-file-name file))
         (bytes (office-reader-grid-import--read-bytes file))
         (grid (and grid-buffer (buffer-live-p grid-buffer) grid-buffer))
         (buffer (get-buffer-create (format "*Text import: %s*" (file-name-nondirectory file)))))
    (with-current-buffer buffer
      (office-reader-grid-import-mode)
      (setq office-reader-grid-import--state
            (list :file file :bytes bytes :encoding 'auto :settings (list :qualifier ?\")
                  :target (if grid 'sheet 'new)
                  :grid grid
                  :cell (and grid (with-current-buffer grid (office-reader-grid-active-ref)))
                  :output (concat (file-name-sans-extension file) ".xlsx")))
      (office-reader-grid-import--render))
    (pop-to-buffer buffer)
    buffer))

;;;; Saving CSV and TSV

(defun office-reader-grid-import-quote-field (field delimiter quoting &optional qualifier)
  "FIELD ready to write: quoted when QUOTING is `all', or when it holds DELIMITER,
QUALIFIER (default \") or a line break and QUOTING is `minimal'."
  (let ((q (char-to-string (or qualifier ?\"))))
    (if (or (eq quoting 'all)
            (string-search delimiter field)
            (string-search q field)
            (string-match-p "[\n\r]" field))
        (concat q (string-replace q (concat q q) field) q)
      field)))

(defun office-reader-grid-import-format-rows (rows &optional delimiter quoting)
  "ROWS (lists of strings) as delimited text, rows joined by LF.
DELIMITER defaults to a comma; QUOTING is `minimal' (default) or `all'."
  (let ((delimiter (or delimiter ",")))
    (mapconcat (lambda (row)
                 (mapconcat (lambda (f) (office-reader-grid-import-quote-field f delimiter (or quoting 'minimal)))
                            row delimiter))
               rows "\n")))

(defun office-reader-grid-import--sheet-rows (sheet raw)
  "Rows of fields of SHEET (an index) of the buffer's workbook, as exported.
With RAW the values are unformatted (ISO 8601 dates, full precision numbers)."
  (let ((tmp (make-temp-file "office-reader-csv-" nil ".csv")))
    (unwind-protect
        (progn
          (office-reader-formats--exec 'grid "file.exportCsv" :path tmp :sheet sheet
                                       :values (office-reader-formats--bool raw))
          (let ((text (office-reader-grid-import-decode (office-reader-grid-import--read-bytes tmp)
                                                        'utf-8)))
            (if (string-empty-p text) nil
              (office-reader-grid-import-parse text))))
      (delete-file tmp))))

(defun office-reader-grid-import--safe-name (name)
  "NAME made safe to use inside a file name."
  (replace-regexp-in-string "[/\\\\:*?\"<>|\n\r\t]" "_" name))

(defun office-reader-grid-import--visible-sheets ()
  "Indexes and names of the visible sheets of the buffer's workbook."
  (let (out)
    (cl-loop for s being the elements of (office-reader-grid-dyn-sheets office-reader--doc)
             for i from 0
             when (eq (aref s 1) 'visible) do (push (cons i (aref s 0)) out))
    (nreverse out)))

(defun office-reader-grid-save-text (file options)
  "Write the buffer's workbook to FILE as delimited text; return the files written.
OPTIONS is a plist: :delimiter (a string or a name from
`office-reader-grid-import-delimiters'), :custom-delimiter for `custom',
:encoding, :eol (`lf' or `crlf'), :quoting (`minimal' or `all'), :sheets
(`active', or `all' to write FILE-SHEET for every visible sheet) and :raw."
  (let* ((delimiter (let ((d (plist-get options :delimiter)))
                      (cond ((stringp d) d)
                            ((eq d 'custom) (let ((c (plist-get options :custom-delimiter)))
                                              (if (string-empty-p (or c ""))
                                                  (user-error "The custom delimiter is empty")
                                                c)))
                            (t (or (cdr (assq d office-reader-grid-import-delimiters)) ",")))))
         (raw (plist-get options :raw))
         (sheets (if (eq (plist-get options :sheets) 'all)
                     (office-reader-grid-import--visible-sheets)
                   (list (cons office-reader-grid--sheet nil))))
         (files nil))
    (dolist (sheet sheets)
      (let ((target (if (eq (plist-get options :sheets) 'all)
                        (concat (file-name-sans-extension file) "-"
                                (office-reader-grid-import--safe-name (cdr sheet))
                                (if-let* ((ext (file-name-extension file))) (concat "." ext) ""))
                      file)))
        (push (car (office-reader-formats-write-text
                    (office-reader-grid-import-format-rows
                     (office-reader-grid-import--sheet-rows (car sheet) raw)
                     delimiter (plist-get options :quoting))
                    target (plist-get options :encoding) (plist-get options :eol)))
              files)))
    (nreverse files)))

(defconst office-reader-grid-import--save-options
  '((:key :sheets :type choice :default active :label ("시트" . "Sheets")
          :choices ((active . "active sheet") (all . "every visible sheet, as FILE-SHEET")))
    (:key :encoding :type encoding :default utf-8 :label ("인코딩" . "Encoding"))
    (:key :quoting :type choice :default minimal :label ("따옴표" . "Quoting")
          :choices ((minimal . "only where needed") (all . "every field")))
    (:key :raw :type boolean :default nil
          :label ("원본 값으로 (ISO 날짜, 전체 자릿수)" . "Raw values (ISO dates, full precision)"))
    (:key :eol :type choice :default crlf :label ("줄 끝" . "Line ends")
          :choices ((crlf . "CRLF") (lf . "LF"))))
  "Options both text writers share.")

(office-reader-register-save-format
 :id 'grid-csv :format 'grid :kind 'save :extensions '("csv")
 :label '("CSV (쉼표 등 구분)" . "CSV (comma or another delimiter)")
 :description '("수식은 값으로 저장, 구분자와 인코딩 선택" . "formulas saved as values; choose delimiter and encoding")
 :options (append '((:key :delimiter :type choice :default comma :label ("구분자" . "Delimiter")
                          :choices ((comma . "comma") (semicolon . "semicolon") (tab . "tab")
                                    (pipe . "pipe") (space . "space") (custom . "other")))
                    (:key :custom-delimiter :type string :default "" :label ("구분자 문자" . "Delimiter characters")
                          :when (lambda (o) (eq (plist-get o :delimiter) 'custom))))
                  office-reader-grid-import--save-options)
 :writer #'office-reader-grid-save-text)

(office-reader-register-save-format
 :id 'grid-tsv :format 'grid :kind 'save :extensions '("tsv" "tab")
 :label '("TSV (탭 구분)" . "TSV (tab separated)")
 :description '("수식은 값으로 저장" . "formulas saved as values")
 :options office-reader-grid-import--save-options
 :writer (lambda (file options)
           (office-reader-grid-save-text file (plist-put (copy-sequence options) :delimiter 'tab))))

(provide 'office-reader-grid-import)
;;; office-reader-grid-import.el ends here
