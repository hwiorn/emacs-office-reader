;;; office-reader-org-export-controls.el --- Fine-grained control keywords of the Org export  -*- lexical-binding: t; -*-

;; Part of office-reader-org-export.  Reads the #+DOCX_*, #+PDF_*, #+PPTX_*,
;; #+XLSX_*, #+EPUB_*, #+HWP_*, #+PAGE_* and ox-odt #+ODT_* keywords of an Org
;; buffer, checks every name and value, and applies them to the engines.  See
;; "Fine-grained control" in docs/specs/2026-12-12-org-export-design.md for the
;; syntax and the mapping to engine commands.
;;
;; A keyword that names no control, or a value a control cannot parse, signals
;; a user error that names the keyword.  A keyword of another target's prefix
;; is valid and ignored: one Org file can export to several formats.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'org-element)

(declare-function office-reader-org-export--error "office-reader-org-export")
(declare-function office-reader-org-export--length-points "office-reader-org-export")
(declare-function office-reader-org-export--existing-file "office-reader-org-export")
(declare-function office-reader-org-export--json "office-reader-org-export")
(declare-function office-reader-org-export--word "office-reader-org-export")
(declare-function office-reader-org-export--engine "office-reader-org-export-targets")
(declare-function office-reader-org-export--word-body "office-reader-org-export")

(defvar office-reader-org-export--format)
(defvar office-reader-org-export--target)
(defvar office-reader-org-export-targets)
(defvar office-reader-org-export--images)
(defvar office-reader-org-export--base-directory)

(defvar office-reader-org-export--controls nil
  "Parsed control keywords of the buffer being exported: alist of (KEY . VALUES).
VALUES lists the parsed values of the keyword in buffer order.")

(defconst office-reader-org-export--engine-prefix
  '((word . "DOCX") (deck . "PPTX") (grid . "XLSX") (epub . "EPUB") (hwp . "HWP"))
  "The keyword prefix of each engine.")

;;;; Value parsers

(defun office-reader-org-export--control-error (key format &rest args)
  "Signal a user error about the keyword KEY: FORMAT with ARGS says what is wrong."
  (office-reader-org-export--error "#+%s: %s" key (apply #'format format args)))

(defconst office-reader-org-export--paper-sizes
  '(("A3" 841.89 . 1190.55) ("A4" 595.28 . 841.89) ("A5" 419.53 . 595.28)
    ("B4" 708.66 . 1000.63) ("B5" 498.90 . 708.66)
    ("LETTER" 612.0 . 792.0) ("LEGAL" 612.0 . 1008.0) ("TABLOID" 792.0 . 1224.0))
  "Paper names and their (WIDTH . HEIGHT) in points.")

(defun office-reader-org-export--ctl-length (key text)
  "Points of the length TEXT of keyword KEY; a bare number is centimetres."
  (condition-case nil
      (office-reader-org-export--length-points text nil)
    (user-error (office-reader-org-export--control-error key "bad length `%s'" text))))

(defun office-reader-org-export--parse-page-size (key value)
  "(WIDTH . HEIGHT) in points for VALUE: a paper name or WIDTHxHEIGHT."
  (let ((text (string-trim value)))
    (cond
     ((assoc (upcase text) office-reader-org-export--paper-sizes)
      (cdr (assoc (upcase text) office-reader-org-export--paper-sizes)))
     ((string-match "\\`\\([0-9.]+[a-z]*\\) *[x×] *\\([0-9.]+[a-z]*\\)\\'" text)
      (let* ((w (match-string 1 text)) (h (match-string 2 text))
             (unit (and (string-match "[a-z]+\\'" h) (match-string 0 h))))
        (when (and unit (not (string-match-p "[a-z]" w))) (setq w (concat w unit)))
        (cons (office-reader-org-export--ctl-length key w)
              (office-reader-org-export--ctl-length key h))))
     (t (office-reader-org-export--control-error
         key "bad page size `%s' (A3 A4 A5 B4 B5 Letter Legal Tabloid or WIDTHxHEIGHT such as 21x29.7cm)"
         text)))))

(defun office-reader-org-export--parse-orientation (key value)
  (let ((text (downcase (string-trim value))))
    (if (member text '("portrait" "landscape"))
        (intern text)
      (office-reader-org-export--control-error key "bad orientation `%s' (portrait or landscape)" value))))

(defun office-reader-org-export--parse-margins (key value)
  "Plist (:top :right :bottom :left) in points, or (:preset NAME), for VALUE."
  (let* ((words (split-string (string-trim value) "[ ,]+" t))
         (presets '("normal" "narrow" "moderate" "wide" "mirrored")))
    (cond
     ((and (= (length words) 1) (member (downcase (car words)) presets))
      (list :preset (downcase (car words))))
     ((memq (length words) '(1 2 4))
      (let* ((v (mapcar (lambda (w) (office-reader-org-export--ctl-length key w)) words))
             (v (pcase (length v)
                  (1 (list (car v) (car v) (car v) (car v)))
                  (2 (list (car v) (cadr v) (car v) (cadr v)))
                  (_ v))))
        (list :top (nth 0 v) :right (nth 1 v) :bottom (nth 2 v) :left (nth 3 v))))
     (t (office-reader-org-export--control-error
         key "bad margins `%s' (1, 2 or 4 lengths, or normal narrow moderate wide mirrored)" value)))))

(defun office-reader-org-export--parse-text (key value)
  (let ((text (string-trim value)))
    (when (string-empty-p text)
      (office-reader-org-export--control-error key "needs a value"))
    text))

(defun office-reader-org-export--parse-number (key value)
  (let ((text (string-trim value)))
    (unless (string-match-p "\\`[0-9]+\\(?:\\.[0-9]+\\)?\\'" text)
      (office-reader-org-export--control-error key "bad number `%s'" value))
    (string-to-number text)))

(defun office-reader-org-export--parse-font (key value)
  "Plist (:font LATIN :east-asia FONT) for VALUE `Latin' or `Latin; East Asian'."
  (let ((parts (mapcar #'string-trim (split-string value ";"))))
    (when (or (> (length parts) 2) (cl-some #'string-empty-p parts))
      (office-reader-org-export--control-error key "bad font `%s' (NAME or NAME; EAST-ASIAN-NAME)" value))
    (list :font (car parts) :east-asia (cadr parts))))

(defun office-reader-org-export--parse-language (key value)
  (let ((text (string-trim value)))
    (unless (string-match-p "\\`[A-Za-z]\\{2,3\\}\\(?:-[A-Za-z0-9]+\\)*\\'" text)
      (office-reader-org-export--control-error key "bad language tag `%s' (BCP 47, such as ko-KR)" value))
    text))

(defun office-reader-org-export--parse-columns (key value)
  "Plist (:count N :space PT :separator BOOL) for `N [gap=LENGTH] [rule]'."
  (let ((words (split-string (string-trim value) "[ ]+" t)) count space rule)
    (dolist (word words)
      (cond ((string-match-p "\\`[0-9]+\\'" word) (setq count (string-to-number word)))
            ((string-match "\\`gap=\\(.+\\)\\'" word)
             (setq space (office-reader-org-export--ctl-length key (match-string 1 word))))
            ((equal word "rule") (setq rule t))
            (t (office-reader-org-export--control-error key "bad column setting `%s' (N [gap=LENGTH] [rule])" word))))
    (unless (and count (<= 1 count 12))
      (office-reader-org-export--control-error key "needs a column count from 1 to 12, got `%s'" value))
    (list :count count :space space :separator rule)))

(defun office-reader-org-export--parse-line-spacing (key value)
  "Plist for `N' (a multiple), `exactly LENGTH' or `atleast LENGTH'."
  (let ((words (split-string (string-trim value) "[ ]+" t)))
    (pcase words
      (`(,n) (if (string-match-p "\\`[0-9]+\\(?:\\.[0-9]+\\)?\\'" n)
                 (list :value (string-to-number n))
               (office-reader-org-export--control-error key "bad line spacing `%s' (N, exactly LENGTH or atleast LENGTH)" value)))
      (`("exactly" ,len) (list :exactly (office-reader-org-export--ctl-length key len)))
      (`("atleast" ,len) (list :at-least (office-reader-org-export--ctl-length key len)))
      (_ (office-reader-org-export--control-error key "bad line spacing `%s' (N, exactly LENGTH or atleast LENGTH)" value)))))

(defun office-reader-org-export--parse-level (key value)
  (let ((n (office-reader-org-export--parse-number key value)))
    (unless (and (integerp n) (<= 1 n 9))
      (office-reader-org-export--control-error key "needs a level from 1 to 9, got `%s'" value))
    n))

(defconst office-reader-org-export--style-properties
  '(("font" . :font) ("east-asia-font" . :font-ea) ("size" . :size) ("bold" . :bold)
    ("italic" . :italic) ("color" . :color) ("background" . :shading)
    ("align" . :align) ("space-before" . :space-before) ("space-after" . :space-after)
    ("line-spacing" . :line-spacing) ("indent" . :indent-left) ("first-indent" . :indent-first)
    ("page-break-before" . :page-break-before) ("based-on" . :based-on))
  "Properties of #+DOCX_STYLE: and their plist keys.")

(defun office-reader-org-export--parse-style (key value)
  "(NAME . PLIST) for `NAME prop=value ...' (NAME in double quotes when it has spaces)."
  (let* ((words (condition-case nil (split-string-and-unquote value) (error nil)))
         (name (car words)) plist)
    (unless (and name (cdr words))
      (office-reader-org-export--control-error key "needs NAME and at least one property=value, got `%s'" value))
    (dolist (word (cdr words))
      (let* ((pair (split-string word "=" nil))
             (prop (assoc (car pair) office-reader-org-export--style-properties))
             (raw (or (cadr pair) "true")))
        (unless prop
          (office-reader-org-export--control-error
           key "unknown style property `%s' (one of %s)" (car pair)
           (mapconcat #'car office-reader-org-export--style-properties " ")))
        (setq plist (plist-put plist (cdr prop)
                               (pcase (cdr prop)
                                 ((or :size :space-before :space-after :indent-left :indent-first)
                                  (if (string-match-p "\\`[0-9.]+\\'" raw)
                                      (string-to-number raw)
                                    (office-reader-org-export--ctl-length key raw)))
                                 ((or :bold :italic :page-break-before)
                                  (pcase (downcase raw)
                                    ((or "true" "yes" "t") t)
                                    ((or "false" "no" "nil") :false)
                                    (_ (office-reader-org-export--control-error
                                        key "bad value `%s' for %s (true or false)" raw (car pair)))))
                                 (:align (if (member raw '("left" "center" "right" "justify"))
                                             raw
                                           (office-reader-org-export--control-error
                                            key "bad align `%s' (left center right justify)" raw)))
                                 (:line-spacing
                                  (if (string-match-p "\\`[0-9]+\\(?:\\.[0-9]+\\)?\\'" raw)
                                      (string-to-number raw)
                                    (office-reader-org-export--control-error
                                     key "bad line-spacing `%s' (a multiple such as 1.5)" raw)))
                                 (_ raw))))))
    (cons name plist)))

;;; PDF, presentation, workbook and book values

(defun office-reader-org-export--parse-choice (key value choices &optional what)
  "The member of CHOICES (strings) VALUE names, compared in lower case."
  (let ((text (downcase (string-trim value))))
    (or (car (member text choices))
        (office-reader-org-export--control-error
         key "bad %s `%s' (%s)" (or what "value") value (mapconcat #'identity choices " ")))))

(defun office-reader-org-export--parse-pdf-a (key value)
  "The PDF/A level (\"2b\" or \"3b\") of VALUE, or nil for off."
  (let ((text (downcase (replace-regexp-in-string "\\`pdf/a-?" "" (string-trim value)))))
    (cond ((member text '("off" "no" "none")) nil)
          ((member text '("2b" "3b")) text)
          (t (office-reader-org-export--control-error
              key "bad PDF/A level `%s' (the PDF engine writes 2b and 3b; or off)" value)))))

(defun office-reader-org-export--parse-permissions (key value)
  "Plist (:printing :changes :copy) of `printing=high changes=none copy=no'."
  (let (plist)
    (dolist (word (split-string (string-trim value) "[ ,]+" t))
      (pcase (split-string word "=")
        (`("printing" ,v) (setq plist (plist-put plist :printing
                                                 (office-reader-org-export--parse-choice
                                                  key v '("none" "low" "high") "printing"))))
        (`("changes" ,v) (setq plist (plist-put plist :changes
                                                (office-reader-org-export--parse-choice
                                                 key v '("none" "pages" "fill-sign" "comment-fill-sign"
                                                         "any-except-extract")
                                                 "changes"))))
        (`("copy" ,v) (setq plist (plist-put plist :copy
                                             (equal "yes" (office-reader-org-export--parse-choice
                                                           key v '("yes" "no") "copy")))))
        (_ (office-reader-org-export--control-error
            key "bad permission `%s' (printing=none|low|high changes=none|pages|fill-sign|comment-fill-sign|any-except-extract copy=yes|no)" word))))
    (or plist (office-reader-org-export--control-error key "needs at least one permission"))))

(defun office-reader-org-export--parse-slide-size (key value)
  "The preset (`widescreen', `standard') or (WIDTH . HEIGHT) in points of VALUE."
  (let ((text (string-trim value)))
    (pcase text
      ("16:9" 'widescreen)
      ("4:3" 'standard)
      (_ (if (string-match-p "[x×]" text)
             (office-reader-org-export--parse-page-size key text)
           (office-reader-org-export--control-error
            key "bad slide size `%s' (16:9, 4:3 or WIDTHxHEIGHT)" value))))))

(defun office-reader-org-export--parse-transition (key value)
  "Plist (:kind NAME :duration MS) of `NAME [DURATIONms]'; NAME `none' removes it."
  (let ((words (split-string (string-trim value) "[ ]+" t)))
    (unless (and words (<= (length words) 2) (string-match-p "\\`[a-zA-Z]+\\'" (car words)))
      (office-reader-org-export--control-error key "bad transition `%s' (NAME [DURATIONms], e.g. fade 500ms)" value))
    (list :kind (car words)
          :duration (and (cadr words)
                         (if (string-match "\\`\\([0-9]+\\)\\(ms\\)?\\'" (cadr words))
                             (string-to-number (match-string 1 (cadr words)))
                           (office-reader-org-export--control-error key "bad duration `%s' (milliseconds)" (cadr words)))))))

(defun office-reader-org-export--parse-color (key value)
  (let ((text (string-trim value)))
    (unless (string-match-p "\\`#?[0-9A-Fa-f]\\{6\\}\\'" text)
      (office-reader-org-export--control-error key "bad colour `%s' (#RRGGBB)" value))
    (concat "#" (upcase (string-remove-prefix "#" text)))))

(defun office-reader-org-export--parse-yes-no (key value)
  (equal "yes" (office-reader-org-export--parse-choice
                key (pcase (downcase (string-trim value)) ((or "t" "true") "yes") ((or "nil" "false") "no") (v v))
                '("yes" "no"))))

(defun office-reader-org-export--parse-freeze (key value)
  "`none', `row', `column' or a cell such as B2 (rows above and columns left of it freeze)."
  (let ((text (string-trim value)))
    (cond ((member (downcase text) '("none" "row" "column")) (intern (downcase text)))
          ((string-match-p "\\`[A-Za-z]+[0-9]+\\'" text) (upcase text))
          (t (office-reader-org-export--control-error
              key "bad freeze `%s' (none, row, column or a cell such as B2)" value)))))

(defun office-reader-org-export--parse-column-widths (key value)
  "Alist (COLUMNS . CHARACTERS) of `A=20 B:C=12'."
  (mapcar (lambda (word)
            (unless (string-match "\\`\\([A-Za-z]+\\(?::[A-Za-z]+\\)?\\)=\\([0-9.]+\\)\\'" word)
              (office-reader-org-export--control-error key "bad column width `%s' (COLUMN=CHARACTERS, e.g. A=20)" word))
            (cons (upcase (match-string 1 word)) (string-to-number (match-string 2 word))))
          (split-string (string-trim value) "[ ,]+" t)))

(defconst office-reader-org-export--number-format-names
  '("General" "Number" "Currency" "Accounting" "Short Date" "Long Date" "Time" "Percentage"
    "Fraction" "Scientific" "Text")
  "Named number formats of the grid engine.")

(defun office-reader-org-export--parse-number-formats (key value)
  "Alist (COLUMN . FORMAT) of `C=0.00 D=Percentage'; FORMAT is a name or a code (underscores for spaces)."
  (mapcar (lambda (word)
            (unless (string-match "\\`\\([A-Za-z]+\\)=\\(.+\\)\\'" word)
              (office-reader-org-export--control-error key "bad number format `%s' (COLUMN=FORMAT, e.g. C=0.00)" word))
            (cons (upcase (match-string 1 word)) (replace-regexp-in-string "_" " " (match-string 2 word))))
          (split-string (string-trim value) "[ ,]+" t)))

(defun office-reader-org-export--parse-sheet-names (key value)
  (let ((names (mapcar #'string-trim (split-string value ","))))
    (when (cl-some (lambda (n) (or (string-empty-p n) (> (length n) 31)
                                   (string-match-p "[][:*?/\\\\]" n)))
                   names)
      (office-reader-org-export--control-error
       key "bad sheet names `%s' (comma separated, each 1-31 characters without []:*?/\\)" value))
    names))

(defun office-reader-org-export--parse-epub-version (key value)
  (pcase (downcase (string-trim value))
    ((or "2" "2.0" "epub2") "2.0")
    ((or "3" "3.0" "epub3") "3.0")
    (_ (office-reader-org-export--control-error key "bad EPUB version `%s' (2 or 3)" value))))

;;;; Control table

(defconst office-reader-org-export--controls-table
  (let (rows)
    (dolist (spec '(("PAGE_SIZE" page-size) ("PAGE_MARGINS" margins)
                    ("PAGE_ORIENTATION" orientation) ("FONT" font) ("FONT_SIZE" number)))
      (push (list (car spec) '(word hwp) (cadr spec)) rows)
      (dolist (p '(("DOCX" . word) ("HWP" . hwp)))
        (dolist (name (delete-dups (list (car spec) (string-remove-prefix "PAGE_" (car spec)))))
          (push (list (concat (car p) "_" name) (list (cdr p)) (cadr spec)) rows))))
    (append
     (nreverse rows)
     '(("DOCX_LANGUAGE" (word) language)
       ("DOCX_HEADER" (word) text) ("DOCX_FOOTER" (word) text)
       ("DOCX_STYLE" (word) style multi)
       ("DOCX_COLUMNS" (word) columns)
       ("DOCX_LINE_SPACING" (word) line-spacing)
       ("DOCX_TOC_LEVELS" (word) level)
       ("DOCX_TEMPLATE" (word) existing) ("PPTX_TEMPLATE" (deck) existing)
       ("HWP_TEMPLATE" (hwp) existing) ("PPTX_SLIDE_LEVEL" (deck) existing)
       ("PDF_A" (word deck grid hwp) pdf-a) ("PDF_VERSION" (word deck grid hwp) pdf-version)
       ("PDF_PASSWORD" (word deck grid hwp) password)
       ("PDF_OWNER_PASSWORD" (word deck grid hwp) password)
       ("PDF_PERMISSIONS" (word deck grid hwp) permissions)
       ("PDF_CIPHER" (word deck grid hwp) cipher)
       ("PPTX_THEME" (deck) text) ("PPTX_SIZE" (deck) slide-size)
       ("PPTX_LAYOUT" (deck) text) ("PPTX_TRANSITION" (deck) transition)
       ("PPTX_BACKGROUND" (deck) color) ("PPTX_FOOTER" (deck) text)
       ("PPTX_SLIDE_NUMBERS" (deck) yes-no)
       ("XLSX_FREEZE" (grid) freeze) ("XLSX_COLUMN_WIDTHS" (grid) column-widths)
       ("XLSX_NUMBER_FORMATS" (grid) number-formats) ("XLSX_SHEET_NAMES" (grid) sheet-names)
       ("EPUB_VERSION" (epub) epub-version) ("EPUB_COVER" (epub) file)
       ("EPUB_LANGUAGE" (epub) language)
       ("EXPORT_FORMAT" () existing))))
  "Control keywords: (KEY ENGINES PARSER [multi]).
ENGINES are those the keyword applies to; PARSER names the value parser.
Keywords of the families in `office-reader-org-export--control-prefixes' that are
not listed here are errors.")

(defconst office-reader-org-export--control-prefixes
  '("DOCX_" "PDF_" "PPTX_" "XLSX_" "EPUB_" "HWP_" "PAGE_" "ODT_")
  "Keyword prefixes that belong to the controls.")

(defun office-reader-org-export--control-spec (key)
  (assoc key office-reader-org-export--controls-table))

(defun office-reader-org-export--parse-control (spec value)
  "Parse VALUE of the keyword of SPEC."
  (let ((key (car spec)))
    (pcase (nth 2 spec)
      ('page-size (office-reader-org-export--parse-page-size key value))
      ('orientation (office-reader-org-export--parse-orientation key value))
      ('margins (office-reader-org-export--parse-margins key value))
      ('text (office-reader-org-export--parse-text key value))
      ('number (office-reader-org-export--parse-number key value))
      ('font (office-reader-org-export--parse-font key value))
      ('language (office-reader-org-export--parse-language key value))
      ('columns (office-reader-org-export--parse-columns key value))
      ('line-spacing (office-reader-org-export--parse-line-spacing key value))
      ('level (office-reader-org-export--parse-level key value))
      ('style (office-reader-org-export--parse-style key value))
      ('pdf-a (office-reader-org-export--parse-pdf-a key value))
      ('pdf-version (office-reader-org-export--parse-choice key value '("1.4" "1.5" "1.6" "1.7" "2.0") "PDF version"))
      ('password (if (string-empty-p value) (office-reader-org-export--control-error key "needs a password") value))
      ('permissions (office-reader-org-export--parse-permissions key value))
      ('cipher (office-reader-org-export--parse-choice key value '("aes-256" "aes-128" "rc4-128" "rc4-40") "cipher"))
      ('slide-size (office-reader-org-export--parse-slide-size key value))
      ('transition (office-reader-org-export--parse-transition key value))
      ('color (office-reader-org-export--parse-color key value))
      ('yes-no (office-reader-org-export--parse-yes-no key value))
      ('freeze (office-reader-org-export--parse-freeze key value))
      ('column-widths (office-reader-org-export--parse-column-widths key value))
      ('number-formats (office-reader-org-export--parse-number-formats key value))
      ('sheet-names (office-reader-org-export--parse-sheet-names key value))
      ('epub-version (office-reader-org-export--parse-epub-version key value))
      ('file (office-reader-org-export--parse-text key value))
      ('existing value)
      (kind (office-reader-org-export--error "no parser %s for #+%s:" kind key)))))

(defun office-reader-org-export--collect-controls ()
  "Alist (KEY . VALUES) of the control keywords of the current Org buffer, checked."
  (let (result)
    (org-element-map (org-element-parse-buffer) 'keyword
      (lambda (keyword)
        (let ((key (upcase (org-element-property :key keyword))))
          (when (cl-some (lambda (prefix) (string-prefix-p prefix key))
                         office-reader-org-export--control-prefixes)
            (let ((spec (office-reader-org-export--control-spec key)))
              (unless spec
                (office-reader-org-export--error "unknown keyword #+%s: (see Fine-grained control in the design document)" key))
              (let ((value (office-reader-org-export--parse-control
                            spec (org-element-property :value keyword)))
                    (cell (assoc key result)))
                (if cell
                    (setcdr cell (if (nth 3 spec) (append (cdr cell) (list value)) (list value)))
                  (push (list key value) result))))))))
    (nreverse result)))

(defun office-reader-org-export--control-keys (name engine)
  "Keywords that can carry control NAME for ENGINE, the engine's own first."
  (let ((prefix (cdr (assq engine office-reader-org-export--engine-prefix))))
    (list (concat prefix "_" name)
          (concat prefix "_" (string-remove-prefix "PAGE_" name))
          name)))

(defun office-reader-org-export--control (name &optional engine)
  "The value of control NAME for ENGINE (default: the engine being exported).
The keyword of the engine's own prefix wins over the unprefixed PAGE_ and
FONT keywords."
  (let ((engine (or engine (office-reader-org-export--engine office-reader-org-export--format))))
    (cl-loop for key in (office-reader-org-export--control-keys name engine)
             for cell = (assoc key office-reader-org-export--controls)
             when cell return (cadr cell))))

(defun office-reader-org-export--control-all (name &optional engine)
  "All values of the multi-valued control NAME for ENGINE."
  (let* ((engine (or engine (office-reader-org-export--engine office-reader-org-export--format)))
         (prefix (cdr (assq engine office-reader-org-export--engine-prefix))))
    (cdr (assoc (concat prefix "_" name) office-reader-org-export--controls))))

;;;; Word

(defun office-reader-org-export--apply-word-controls (doc)
  "Apply the page, font, language, style, header and footer controls to the Word DOC."
  (cl-flet ((word (id &rest params) (apply #'office-reader-org-export--word doc id params)))
    (when-let* ((size (office-reader-org-export--control "PAGE_SIZE")))
      (word "layout.size" :width (car size) :height (cdr size)))
    (when-let* ((orientation (office-reader-org-export--control "PAGE_ORIENTATION")))
      (word "layout.orientation" :value (symbol-name orientation)))
    (when-let* ((margins (office-reader-org-export--control "PAGE_MARGINS")))
      (apply #'word "layout.margins" margins))
    (when-let* ((columns (office-reader-org-export--control "COLUMNS")))
      (word "layout.columns" :count (plist-get columns :count)
            :space (or (plist-get columns :space) 36)
            :separator (if (plist-get columns :separator) t :false)))
    (let ((font (office-reader-org-export--control "FONT"))
          (size (office-reader-org-export--control "FONT_SIZE")))
      (when (or font size)
        (word "styles.modify" :style "Normal"
              :chr (append (and font (list :font (plist-get font :font)))
                           (and (plist-get font :east-asia) (list :fontEa (plist-get font :east-asia)))
                           (and size (list :size size))))))
    (when-let* ((spacing (office-reader-org-export--control "LINE_SPACING")))
      (word "styles.modify" :style "Normal"
            :para (list :lineSpacing
                        (cond ((plist-get spacing :value) (list :rule "multiple" :value (plist-get spacing :value)))
                              ((plist-get spacing :exactly) (list :rule "exact" :value (plist-get spacing :exactly)))
                              (t (list :rule "atLeast" :value (plist-get spacing :at-least)))))))
    (dolist (style (office-reader-org-export--control-all "STYLE"))
      (office-reader-org-export--word-style doc (car style) (cdr style)))
    (when-let* ((language (office-reader-org-export--control "LANGUAGE")))
      (word "select.all")
      (word "review.language" :lang language :default t))
    (when-let* ((text (office-reader-org-export--control "HEADER")))
      (office-reader-org-export--word-running-text doc "insert.header" text))
    (when-let* ((text (office-reader-org-export--control "FOOTER")))
      (office-reader-org-export--word-running-text doc "insert.footer" text))))

(defun office-reader-org-export--word-running-text (doc command text)
  "Insert TEXT as the header or footer (COMMAND) of the Word DOC.
{page} and {pages} become the page number and page count fields."
  (office-reader-org-export--word doc command :text "")
  (dolist (part (split-string text "\\({pages?}\\)" nil))
    (pcase part
      ("{page}" (office-reader-org-export--word doc "insert.field" :instr "PAGE"))
      ("{pages}" (office-reader-org-export--word doc "insert.field" :instr "NUMPAGES"))
      ((pred string-empty-p) nil)
      (_ (office-reader-org-export--word doc "text.insert" :text part))))
  (office-reader-org-export--word-body doc))

(defun office-reader-org-export--word-style (doc name props)
  "Create or modify the style NAME of the Word DOC from the style PROPS."
  (let* ((known (cl-some (lambda (s) (and (member name (list (plist-get s :id) (plist-get s :name))) t))
                         (json-parse-string (office-reader-org-export--word doc "styles.list")
                                            :object-type 'plist :array-type 'list)))
         (chr (append (and (plist-get props :font) (list :font (plist-get props :font)))
                      (and (plist-get props :font-ea) (list :fontEa (plist-get props :font-ea)))
                      (and (plist-get props :size) (list :size (plist-get props :size)))
                      (and (plist-get props :bold) (list :bold (plist-get props :bold)))
                      (and (plist-get props :italic) (list :italic (plist-get props :italic)))
                      (and (plist-get props :color) (list :color (plist-get props :color)))))
         (para (append (and (plist-get props :align) (list :align (plist-get props :align)))
                       (and (plist-get props :space-before) (list :spaceBefore (plist-get props :space-before)))
                       (and (plist-get props :space-after) (list :spaceAfter (plist-get props :space-after)))
                       (and (plist-get props :indent-left) (list :indentLeft (plist-get props :indent-left)))
                       (and (plist-get props :indent-first) (list :indentFirst (plist-get props :indent-first)))
                       (and (plist-get props :page-break-before)
                            (list :pageBreakBefore (plist-get props :page-break-before)))
                       (and (plist-get props :line-spacing)
                            (list :lineSpacing (list :rule "multiple" :value (plist-get props :line-spacing)))))))
    (unless known
      (office-reader-org-export--word doc "styles.create" :name name
                                      :basedOn (or (plist-get props :based-on) "Normal")))
    (apply #'office-reader-org-export--word doc "styles.modify" :style name
           (append (and chr (list :chr chr)) (and para (list :para para))))))

;;;; EPUB

(defun office-reader-org-export--epub-version ()
  "The EPUB version, \"2.0\" or \"3.0\", of the target and #+EPUB_VERSION:."
  (let* ((entry (assq office-reader-org-export--format office-reader-org-export-targets))
         (explicit (and (memq (car entry) '(epub2 epub3)) (nth 4 entry)))
         (keyword (office-reader-org-export--control "VERSION" 'epub)))
    (when (and explicit keyword (not (equal explicit keyword)))
      (office-reader-org-export--control-error
       "EPUB_VERSION" "%s conflicts with the %s target" keyword (car entry)))
    (or explicit keyword "3.0")))

;;;; PDF

(declare-function office-reader-pdf-dyn-open "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-execute "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-save "office-reader-pdf-dyn")
(declare-function office-reader-require-module "office-reader")

(defun office-reader-org-export--pdf-tool (doc tool &rest params)
  "Run the PDF engine TOOL with PARAMS on DOC; return the answer as a plist."
  (condition-case err
      (json-parse-string
       (office-reader-pdf-dyn-execute doc tool (apply #'office-reader-org-export--json params))
       :object-type 'plist :array-type 'list :null-object nil :false-object nil)
    (rust-error (office-reader-org-export--error "%s failed: %s" tool (error-message-string err)))))

(defun office-reader-org-export--apply-pdf-controls (file)
  "Apply the #+PDF_* controls to the PDF FILE in place: version, PDF/A, then encryption."
  (let* ((engine (office-reader-org-export--engine office-reader-org-export--format))
         (level (office-reader-org-export--control "PDF_A" engine))
         (version (office-reader-org-export--control "PDF_VERSION" engine))
         (open (office-reader-org-export--control "PDF_PASSWORD" engine))
         (owner (office-reader-org-export--control "PDF_OWNER_PASSWORD" engine))
         (permissions (office-reader-org-export--control "PDF_PERMISSIONS" engine))
         (cipher (office-reader-org-export--control "PDF_CIPHER" engine)))
    (when (and permissions (not owner))
      (office-reader-org-export--control-error "PDF_PERMISSIONS" "needs #+PDF_OWNER_PASSWORD: to enforce them"))
    (when (and cipher (not (or open owner)))
      (office-reader-org-export--control-error "PDF_CIPHER" "needs #+PDF_PASSWORD: or #+PDF_OWNER_PASSWORD:"))
    (when (and level (or open owner))
      (office-reader-org-export--control-error
       "PDF_A" "PDF/A forbids encryption; drop #+PDF_PASSWORD: and #+PDF_OWNER_PASSWORD:"))
    (when (or level version open owner)
      (office-reader-require-module 'pdf)
      (let ((current file) (temps nil))
        (cl-flet ((next () (let ((tmp (make-temp-file "office-reader-pdf" nil ".pdf")))
                             (push tmp temps) tmp)))
          (unwind-protect
              (progn
                (when version
                  (let ((out (next)))
                    (office-reader-org-export--pdf-tool (office-reader-pdf-dyn-open current) "doc_optimize"
                                                        :path out :preset "standard" :compatibility version)
                    (setq current out)))
                (when level
                  (let ((doc (office-reader-pdf-dyn-open current)) (out (next)))
                    (office-reader-org-export--pdf-tool doc "pdfa_convert" :level level)
                    (office-reader-pdf-dyn-save doc out 'full)
                    (setq current out)))
                (when (or open owner)
                  (let ((doc (office-reader-pdf-dyn-open current)) (out (next)))
                    (office-reader-org-export--pdf-tool
                     doc "doc_protect"
                     :open_password open :permissions_password owner
                     :printing (and owner (or (plist-get permissions :printing) "high"))
                     :changes (and owner (or (plist-get permissions :changes) "none"))
                     :copy (and owner (if (plist-get permissions :copy) t :false))
                     :compatibility (or cipher "aes-256"))
                    (office-reader-pdf-dyn-save doc out 'full)
                    (setq current out)))
                (unless (equal current file) (copy-file current file t)))
            (mapc #'delete-file temps)))))))

(provide 'office-reader-org-export-controls)
;;; office-reader-org-export-controls.el ends here
