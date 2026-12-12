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
(declare-function office-reader-org-export--marker "office-reader-org-export")

(defvar office-reader-org-export--format)
(defvar office-reader-org-export--target)
(defvar office-reader-org-export--running-text)
(defvar office-reader-org-export-targets)
(defvar office-reader-org-export--images)
(defvar office-reader-org-export--target)
(defvar office-reader-org-export--base-directory)

(defvar office-reader-org-export--controls nil
  "Parsed control keywords of the buffer being exported: alist of (KEY . VALUES).
VALUES lists the parsed values of the keyword in buffer order.")

(defconst office-reader-org-export--engine-prefix
  '((word . "DOCX") (deck . "PPTX") (grid . "XLSX") (epub . "EPUB") (hwp . "HWP"))
  "The keyword prefix of each engine.")

;;;; Value parsers

(defvar office-reader-org-export--property-context nil
  "Non-nil while a headline property is parsed: errors then name :KEY: instead of #+KEY:.")

(defun office-reader-org-export--control-error (key format &rest args)
  "Signal a user error about the keyword KEY: FORMAT with ARGS says what is wrong."
  (pcase office-reader-org-export--property-context
    ('attribute (office-reader-org-export--error "attribute %s: %s" key (apply #'format format args)))
    ('nil (office-reader-org-export--error "#+%s: %s" key (apply #'format format args)))
    (_ (office-reader-org-export--error ":%s: %s" key (apply #'format format args)))))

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

;;;; ox-odt keywords

(defvar office-reader-org-export-warnings nil
  "Warnings of the last export, newest first.")

(defun office-reader-org-export--warn (format &rest args)
  "Record and show a warning built from FORMAT and ARGS."
  (let ((text (apply #'format format args)))
    (push text office-reader-org-export-warnings)
    (message "org-export: %s" text)))

(defconst office-reader-org-export--odt-styles-extensions '("docx" "dotx" "docm" "dotm" "odt" "ott")
  "File types #+ODT_STYLES_FILE: may name: the engine's template loader reads them.")

(defun office-reader-org-export--parse-odt-styles-file (key value)
  "The file of #+ODT_STYLES_FILE: VALUE, a name or ox-odt's (\"file\" (\"styles.xml\" ...)) list."
  (let* ((text (string-trim value))
         (name (if (string-prefix-p "(" text)
                   (condition-case nil (car (read text))
                     (error (office-reader-org-export--control-error key "bad value `%s'" value)))
                 (org-strip-quotes text))))
    (unless (and (stringp name)
                 (member (downcase (or (file-name-extension name) ""))
                         office-reader-org-export--odt-styles-extensions))
      (office-reader-org-export--control-error
       key "`%s' is not a template (%s)" value
       (mapconcat (lambda (e) (concat "." e)) office-reader-org-export--odt-styles-extensions " ")))
    name))

(defconst office-reader-org-export--odt-formats
  '(("docx" . docx) ("pdf" . pdf) ("odt" . odt) ("rtf" . rtf) ("txt" . txt) ("html" . html))
  "ox-odt preferred output formats and the target each means.")

(defun office-reader-org-export--parse-odt-format (key value)
  "The target symbol #+ODT_PREFERRED_OUTPUT_FORMAT: VALUE names."
  (let ((text (downcase (string-trim value))))
    (or (cdr (assoc text office-reader-org-export--odt-formats))
        (office-reader-org-export--control-error
         key "the format `%s' cannot be written (%s)" value
         (mapconcat #'car office-reader-org-export--odt-formats " ")))))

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
       ("ODT_STYLES_FILE" (word) odt-styles-file)
       ("ODT_PREFERRED_OUTPUT_FORMAT" () odt-format)
       ("ODT_MATH_SYNTAX" (word) odt-math)
       ("ODT_DOCUMENT_PROPERTIES" (word) odt-names)
       ("ODT_ENDNOTE_REGEXP" (word) odt-regexp)
       ("ODT_CONTENT_TEMPLATE_FILE" () odt-refused)
       ("ODT_DISPLAY_OUTLINE_LEVEL" () odt-cosmetic)
       ("ODT_EXTRA_STYLES" () odt-cosmetic) ("ODT_EXTRA_AUTOMATIC_STYLES" () odt-cosmetic)
       ("ODT_AUTOMATIC_STYLES" () odt-cosmetic) ("ODT_MASTER_STYLES" () odt-cosmetic)
       ("ODT_EXTRA_IMAGES" () odt-cosmetic) ("ODT_EXTRA_META" () odt-cosmetic)
       ("ODT_APP" () odt-cosmetic) ("ODT_PRETTIFY_XML" () odt-cosmetic) ("ODT_VALIDATE" () odt-cosmetic)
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
      ('section (office-reader-org-export--parse-section key value))
      ('odt-styles-file (office-reader-org-export--parse-odt-styles-file key value))
      ('odt-format (office-reader-org-export--parse-odt-format key value))
      ('odt-math (if (equal (downcase (string-trim value)) "latex") "latex"
                   (office-reader-org-export--control-error
                    key "the syntax `%s' is not supported: the word engine converts LaTeX math (latex)" value)))
      ('odt-names (split-string value "[ ,]+" t))
      ('odt-regexp (condition-case nil (progn (string-match-p value "") value)
                     (invalid-regexp (office-reader-org-export--control-error key "bad regular expression `%s'" value))))
      ('odt-refused (office-reader-org-export--control-error
                     key "an ODF content template has no equivalent; use #+DOCX_TEMPLATE: with a .docx or .dotx"))
      ('odt-cosmetic (office-reader-org-export--warn
                      "#+%s: ignored; it injects ODF-only XML or a viewer setting no engine of this package stores" key)
                     value)
      ('existing value)
      (kind (office-reader-org-export--error "no parser %s for #+%s:" kind key)))))

(defun office-reader-org-export--collect-controls ()
  "Alist (KEY . VALUES) of the control keywords of the current Org buffer, checked."
  (let (result)
    (setq office-reader-org-export-warnings nil)
    (org-element-map (org-element-parse-buffer) 'keyword
      (lambda (keyword)
        (let ((key (upcase (org-element-property :key keyword))))
          (when (equal key "ODT")
            (office-reader-org-export--error
             "#+ODT: raw ODF XML cannot be exported; use #+PAGEBREAK: or the attributes of the element"))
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
    (office-reader-org-export--word-metadata doc)
    (when-let* ((language (office-reader-org-export--control "LANGUAGE")))
      (word "select.all")
      (word "review.language" :lang language :default t))
    (when-let* ((text (or (office-reader-org-export--control "HEADER")
                      (cdr (assq 'header office-reader-org-export--running-text)))))
      (office-reader-org-export--word-running-text doc "insert.header" text))
    (when-let* ((text (or (office-reader-org-export--control "FOOTER")
                      (cdr (assq 'footer office-reader-org-export--running-text)))))
      (office-reader-org-export--word-running-text doc "insert.footer" text))))

(defun office-reader-org-export--word-running-text (doc command text)
  "Insert TEXT as the header or footer (COMMAND) of the Word DOC.
{page} and {pages} become the page number and page count fields."
  (office-reader-org-export--word doc command :text "")
  (let ((start 0) parts)
    (while (string-match "{pages?}" text start)
      (push (substring text start (match-beginning 0)) parts)
      (push (match-string 0 text) parts)
      (setq start (match-end 0)))
    (push (substring text start) parts)
    (dolist (part (nreverse parts))
      (pcase part
        ("{page}" (office-reader-org-export--word doc "insert.field" :instr "PAGE" :result "1"))
        ("{pages}" (office-reader-org-export--word doc "insert.field" :instr "NUMPAGES" :result "1"))
        ((pred string-empty-p) nil)
        (_ (office-reader-org-export--word doc "text.insert" :text part)))))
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

;;;; Headline properties

(defconst office-reader-org-export--property-table
  '(("PPTX_LAYOUT" text) ("PPTX_BACKGROUND" color) ("PPTX_TRANSITION" transition)
    ("PPTX_NOTES" text) ("PPTX_HIDDEN" yes-no)
    ("DOCX_PAGE_BREAK_BEFORE" yes-no) ("DOCX_SECTION" section) ("DOCX_STYLE" text)
    ("XLSX_SHEET" text) ("XLSX_FREEZE" freeze) ("XLSX_COLUMN_WIDTHS" column-widths)
    ("XLSX_NUMBER_FORMATS" number-formats)
    ("HWP_STYLE" text) ("HWP_PAGE_BREAK_BEFORE" yes-no))
  "Headline properties: (KEY PARSER).  A property of another target is valid and unused.")

(defun office-reader-org-export--parse-section (key value)
  "Plist (:orientation SYMBOL :columns N :gap PT) of `landscape columns=2 gap=1cm'."
  (let (plist)
    (dolist (word (split-string (string-trim value) "[ ]+" t))
      (cond ((member word '("portrait" "landscape"))
             (setq plist (plist-put plist :orientation (intern word))))
            ((string-match "\\`columns=\\([0-9]+\\)\\'" word)
             (setq plist (plist-put plist :columns (string-to-number (match-string 1 word)))))
            ((string-match "\\`gap=\\(.+\\)\\'" word)
             (setq plist (plist-put plist :gap (office-reader-org-export--ctl-length key (match-string 1 word)))))
            (t (office-reader-org-export--control-error
                key "bad section setting `%s' (portrait, landscape, columns=N, gap=LENGTH)" word))))
    (or plist (office-reader-org-export--control-error key "needs portrait, landscape or columns=N"))))

(defun office-reader-org-export--headline-properties (headline)
  "Alist (KEY . VALUE) of the control properties of the HEADLINE element, checked."
  (let (result)
    (org-element-properties-resolve headline)
    (cl-loop for (symbol value) on (nth 1 headline) by #'cddr
             for key = (and (keywordp symbol) (string-remove-prefix ":" (symbol-name symbol)))
             when (and key (stringp value)
                       (cl-some (lambda (prefix) (string-prefix-p prefix key))
                                '("DOCX_" "PPTX_" "XLSX_" "EPUB_" "HWP_")))
             do (let ((spec (assoc key office-reader-org-export--property-table))
                      (office-reader-org-export--property-context t))
                  (unless spec
                    (office-reader-org-export--error "unknown headline property :%s:" key))
                  (push (cons key (office-reader-org-export--parse-control
                                   (list key nil (nth 1 spec)) value))
                        result)))
    (nreverse result)))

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

;;;; Presentation

(declare-function office-reader-org-export--deck "office-reader-org-export")

(defun office-reader-org-export--apply-deck-controls (deck)
  "Apply #+PPTX_SIZE: and #+PPTX_THEME: to the new presentation DECK."
  (when-let* ((size (office-reader-org-export--control "SIZE" 'deck)))
    (condition-case err
        (if (symbolp size)
            (office-reader-org-export--deck deck "design.slideSize" :preset (symbol-name size))
          (office-reader-org-export--deck deck "design.slideSize" :w (car size) :h (cdr size)))
      (user-error (office-reader-org-export--control-error "PPTX_SIZE" "%s" (cadr err)))))
  (when-let* ((theme (office-reader-org-export--control "THEME" 'deck)))
    (condition-case err
        (office-reader-org-export--deck deck "design.theme" :name theme)
      (user-error (office-reader-org-export--control-error "PPTX_THEME" "%s" (cadr err))))))

(defun office-reader-org-export--pptx-slide-controls (deck slide index)
  "Apply layout, background, transition and visibility to the SLIDE at INDEX of DECK."
  (let* ((props (plist-get slide :props))
         (property (lambda (name) (cdr (assoc name props))))
         (layout (or (funcall property "PPTX_LAYOUT")
                     (and (not (plist-get slide :section))
                          (plist-get slide :bullets)
                          (office-reader-org-export--control "LAYOUT" 'deck))))
         (background (or (funcall property "PPTX_BACKGROUND")
                         (office-reader-org-export--control "BACKGROUND" 'deck)))
         (transition (or (funcall property "PPTX_TRANSITION")
                         (office-reader-org-export--control "TRANSITION" 'deck))))
    (cl-flet ((run (key id &rest params)
                (condition-case err
                    (apply #'office-reader-org-export--deck deck id params)
                  (user-error (office-reader-org-export--control-error key "%s" (cadr err))))))
      (when layout (run "PPTX_LAYOUT" "slide.layout" :layout layout :index index))
      (when background (run "PPTX_BACKGROUND" "design.background" :color background :index index))
      (when transition
        (apply #'run "PPTX_TRANSITION" "transition.set" :kind (plist-get transition :kind) :index index
               (and (plist-get transition :duration) (list :duration (plist-get transition :duration)))))
      (when (funcall property "PPTX_HIDDEN")
        (run "PPTX_HIDDEN" "slide.hide" :index index :hidden t)))))

(defun office-reader-org-export--apply-deck-footer (deck)
  "Apply #+PPTX_FOOTER: and #+PPTX_SLIDE_NUMBERS: to every slide of DECK."
  (let ((footer (office-reader-org-export--control "FOOTER" 'deck))
        (numbers (office-reader-org-export--control "SLIDE_NUMBERS" 'deck)))
    (when (or footer numbers)
      (apply #'office-reader-org-export--deck deck "design.headerFooter" :all t
             (append (and footer (list :footer t :footerText footer))
                     (and numbers (list :slideNumber t)))))))

;;;; Workbook

(defun office-reader-org-export--inherited-properties (element)
  "Control properties of the headlines around ELEMENT, the innermost headline's winning."
  (let (result)
    (dolist (headline (let (headlines (node (org-element-parent element)))
                        (while node
                          (when (eq (org-element-type node) 'headline) (push node headlines))
                          (setq node (org-element-parent node)))
                        headlines))
      (dolist (entry (office-reader-org-export--headline-properties headline))
        (setq result (cons entry (assoc-delete-all (car entry) result)))))
    result))

(defun office-reader-org-export--table-control (table attr-key property keyword parser)
  "The setting of TABLE for ATTR-KEY, headline PROPERTY or document KEYWORD, in that order.
PARSER is the control kind of the attribute's text."
  (let ((attribute (plist-get (plist-get table :attrs) attr-key)))
    (cond
     (attribute
      (let ((office-reader-org-export--property-context 'attribute))
        (office-reader-org-export--parse-control
         (list (substring (symbol-name attr-key) 1) nil parser) (org-strip-quotes (format "%s" attribute)))))
     ((assoc property (plist-get table :props)) (cdr (assoc property (plist-get table :props))))
     (t (office-reader-org-export--control keyword 'grid)))))

(defun office-reader-org-export--xlsx-table-controls (doc table sheet)
  "Apply freeze, column widths, number formats and cell styling to the sheet of TABLE in DOC."
  (let* ((attrs (plist-get table :attrs))
         (rows (plist-get table :rows))
         (columns (apply #'max 1 (mapcar #'length rows)))
         (last-row (length rows))
         (first-data (1+ (or (and (plist-get table :header) (plist-get table :first-rule)) 0)))
         (freeze (office-reader-org-export--table-control table :freeze "XLSX_FREEZE" "FREEZE" 'freeze))
         (widths (office-reader-org-export--table-control table :colwidths "XLSX_COLUMN_WIDTHS"
                                                          "COLUMN_WIDTHS" 'column-widths))
         (formats (office-reader-org-export--table-control table :number-format "XLSX_NUMBER_FORMATS"
                                                           "NUMBER_FORMATS" 'number-formats))
         (whole (format "A1:%s%d" (office-reader-org-export--xlsx-column columns) last-row)))
    (cl-flet ((grid (id &rest params) (apply #'office-reader-org-export--grid doc id params)))
      (when (or freeze widths formats (cl-some (lambda (k) (plist-member attrs k))
                                               '(:font :size :color :bold :background :align :valign :wrap)))
        (grid "sheet.activate" :sheet sheet))
      (pcase freeze
        ('nil nil) ('none nil)
        ('row (grid "view.freezeTopRow" :sheet sheet))
        ('column (grid "view.freezeFirstColumn" :sheet sheet))
        (cell (grid "view.freezePanes" :sheet sheet :cell cell)))
      (dolist (width widths)
        (grid "home.columnWidth" :sheet sheet
              :cols (if (string-search ":" (car width)) (car width) (concat (car width) ":" (car width)))
              :chars (cdr width)))
      (dolist (format formats)
        (let ((range (format "%s%d:%s%d" (car format) first-data (car format) (max first-data last-row))))
          (if (member (cdr format) office-reader-org-export--number-format-names)
              (grid "home.numberFormat" :range range :format (cdr format))
            (grid "home.numberFormat" :range range :code (cdr format)))))
      (when-let* ((font (plist-get attrs :font)))
        (grid "home.fontName" :range whole :name (org-strip-quotes (format "%s" font))))
      (when-let* ((size (plist-get attrs :size)))
        (grid "home.fontSize" :range whole :size (office-reader-org-export--attr-size :size size)))
      (when-let* ((color (plist-get attrs :color)))
        (grid "home.fontColor" :range whole :color (concat "#" (office-reader-org-export--hex-color :color color))))
      (when (and (plist-get attrs :bold) (not (equal (plist-get attrs :bold) "nil")))
        (grid "home.bold" :range whole :on t))
      (when-let* ((background (plist-get attrs :background)))
        (grid "home.fillColor" :range whole
              :color (concat "#" (office-reader-org-export--hex-color :background background))))
      (when-let* ((align (plist-get attrs :align)))
        (grid (pcase (org-strip-quotes (format "%s" align))
                ("left" "home.alignLeft") ("center" "home.alignCenter") ("right" "home.alignRight")
                (other (office-reader-org-export--error "table :align %s is not left, center or right" other)))
              :range whole))
      (when-let* ((valign (plist-get attrs :valign)))
        (grid (pcase (org-strip-quotes (format "%s" valign))
                ("top" "home.alignTop") ("middle" "home.alignMiddle") ("bottom" "home.alignBottom")
                (other (office-reader-org-export--error "table :valign %s is not top, middle or bottom" other)))
              :range whole))
      (when (and (plist-get attrs :wrap) (not (equal (plist-get attrs :wrap) "nil")))
        (grid "home.wrapText" :range whole :on t)))))

(declare-function office-reader-org-export--grid "office-reader-org-export")
(declare-function office-reader-org-export--xlsx-column "office-reader-org-export")

;;;; HWP

(declare-function office-reader-org-export--hwp-exec "office-reader-org-export")
(declare-function office-reader-hwp-dyn-query "office-reader-hwp-dyn")

(defun office-reader-org-export--hwp-units (points)
  "HWPUNIT (1/7200 inch) of POINTS."
  (round (* points 100)))

(defun office-reader-org-export--apply-hwp-page-controls (doc)
  "Apply the page size, orientation and margins controls to the HWP DOC."
  (let ((size (office-reader-org-export--control "PAGE_SIZE" 'hwp))
        (orientation (office-reader-org-export--control "PAGE_ORIENTATION" 'hwp))
        (margins (office-reader-org-export--control "PAGE_MARGINS" 'hwp))
        settings)
    (when (plist-get margins :preset)
      (office-reader-org-export--control-error
       (if (assoc "HWP_PAGE_MARGINS" office-reader-org-export--controls) "HWP_PAGE_MARGINS" "PAGE_MARGINS")
       "the preset %s is not supported for HWP; give lengths" (plist-get margins :preset)))
    (when (or size orientation)
      (let* ((current (json-parse-string (office-reader-hwp-dyn-query doc "page-setup")
                                         :object-type 'plist :false-object nil))
             (short (if size (min (car size) (cdr size)) (/ (min (plist-get current :width) (plist-get current :height)) 100.0)))
             (long (if size (max (car size) (cdr size)) (/ (max (plist-get current :width) (plist-get current :height)) 100.0)))
             (landscape (if orientation (eq orientation 'landscape) (plist-get current :landscape))))
        (setq settings (list :width (office-reader-org-export--hwp-units (if landscape long short))
                             :height (office-reader-org-export--hwp-units (if landscape short long))
                             :landscape (if landscape t :false)))))
    (when margins
      (setq settings (append settings
                             (list :marginTop (office-reader-org-export--hwp-units (plist-get margins :top))
                                   :marginRight (office-reader-org-export--hwp-units (plist-get margins :right))
                                   :marginBottom (office-reader-org-export--hwp-units (plist-get margins :bottom))
                                   :marginLeft (office-reader-org-export--hwp-units (plist-get margins :left))))))
    (when settings
      (office-reader-org-export--hwp-exec doc "page:setup" :settings settings))))

(defun office-reader-org-export--apply-hwp-font-controls (doc)
  "Apply the font and font size controls to the whole HWP DOC."
  (let ((font (office-reader-org-export--control "FONT" 'hwp))
        (size (office-reader-org-export--control "FONT_SIZE" 'hwp)))
    (when (or font size)
      (office-reader-org-export--hwp-exec doc "edit:select-all")
      (office-reader-org-export--hwp-exec
       doc "format:char-shape"
       :properties (append (and font (list :fontName (plist-get font :font)))
                           (and size (list :fontSize (round (* size 100)))))))))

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

;;;; ox-odt compatibility

(defun office-reader-org-export--odt-control (key)
  "The value of the ox-odt keyword KEY (such as \"ODT_STYLES_FILE\"), or nil."
  (cadr (assoc key office-reader-org-export--controls)))

(defun office-reader-org-export--word-metadata (doc)
  "Set the description, keywords, subtitle and #+ODT_DOCUMENT_PROPERTIES: properties of DOC."
  (let* ((names (office-reader-org-export--odt-control "ODT_DOCUMENT_PROPERTIES"))
         (found (org-collect-keywords (append '("DESCRIPTION" "KEYWORDS" "SUBTITLE")
                                              (mapcar #'upcase names))))
         (value (lambda (key) (let ((v (cadr (assoc key found)))) (and v (not (string-empty-p v)) v))))
         (custom (cl-loop for name in names
                          for v = (funcall value (upcase name))
                          when v append (list (intern (concat ":" name)) v)))
         (params (append (and (funcall value "DESCRIPTION") (list :comments (funcall value "DESCRIPTION")))
                         (and (funcall value "KEYWORDS") (list :keywords (funcall value "KEYWORDS")))
                         (and (funcall value "SUBTITLE") (list :subject (funcall value "SUBTITLE")))
                         (and custom (list :custom custom)))))
    (when params
      (apply #'office-reader-org-export--word doc "file.properties" params))))

(defun office-reader-org-export--endnote-p (text)
  "Non-nil when the footnote TEXT is an endnote by #+ODT_ENDNOTE_REGEXP:."
  (when-let* ((regexp (office-reader-org-export--odt-control "ODT_ENDNOTE_REGEXP")))
    (string-match-p regexp text)))

(defun office-reader-org-export--filter-list-tables (tree _backend _info)
  "Turn the lists marked :list-table in TREE into tables, as ox-odt does.
Each item of such a list is a row and the items of its sub-list are the cells."
  (let (lists)
    (org-element-map tree 'plain-list
      (lambda (list)
        (when (cl-some (lambda (name) (plist-member (office-reader-org-export--attributes list name) :list-table))
                       '("ODT" "DOCX" "PPTX" "XLSX" "EPUB" "HTML" "HWP" "HWPX"))
          (push list lists))))
    (dolist (list lists)
      (org-element-set list (office-reader-org-export--list-as-table list)))
    tree))

(defun office-reader-org-export--list-as-table (list)
  "The table element for the :list-table LIST."
  (let ((rows
         (mapcar
          (lambda (item)
            (let ((cells (cl-find 'plain-list (org-element-contents item) :key #'org-element-type)))
              (unless cells
                (office-reader-org-export--error
                 "list-table: every row needs a sub-list holding its cells"))
              (org-element-create
               'table-row '(:type standard)
               (mapcar
                (lambda (cell)
                  (let ((blocks (org-element-contents cell)))
                    (unless (and (= (length blocks) 1) (eq (org-element-type (car blocks)) 'paragraph))
                      (office-reader-org-export--error
                       "list-table: a cell holds exactly one paragraph"))
                    (org-element-create
                     'table-cell nil
                     (mapcar #'org-element-copy (org-element-contents (car blocks))))))
                (org-element-contents cells)))))
          (org-element-contents list))))
    (org-element-create
     'table (append (list :type 'org)
                    (cl-loop for (key value) on (nth 1 list) by #'cddr
                             when (and (keywordp key) (string-prefix-p ":attr_" (symbol-name key)))
                             append (list key value)))
     rows)))

;;;; Element attributes

(defconst office-reader-org-export--attr-keywords
  '((word "DOCX") (deck "PPTX") (grid "XLSX") (epub "EPUB" "HTML") (hwp "HWP" "HWPX"))
  "The #+ATTR_ keyword names of each engine.")

(defconst office-reader-org-export--attr-allowed
  '(((word . image) :width :height :scale :rel-width :align :anchor :category)
    ((word . table) :span :style :cell-style :widths :rel-width :colwidths :align :font :size
     :color :bold :background :border :valign :caption-position :category :list-table)
    ((word . paragraph) :style :align :font :size :color :bold :background :page-break)
    ((deck . image) :width :height :align)
    ((deck . table) :span :font :size :color :bold :background :list-table)
    ((deck . paragraph) :notes)
    ((grid . table) :chart :freeze :colwidths :number-format :sheet :font :size :color :bold
     :background :align :valign :wrap :formula :list-table)
    ((epub . image) :width :height :rel-width :align)
    ((epub . table) :align :font :size :color :bold :background :border :style :list-table)
    ((epub . paragraph) :align :font :size :color :bold :background :border :style)
    ((hwp . table) :span :list-table)
    ((hwp . paragraph) :align :style))
  "The attributes each engine honours on each kind of element.")

(defconst office-reader-org-export--odt-attr-translation
  '((:style . :style) (:p-style . :cell-style) (:width . :width) (:height . :height)
    (:scale . :scale) (:rel-width . :rel-width) (:anchor . :anchor) (:widths . :widths)
    (:list-table . :list-table) (:caption-position . :caption-position)
    (:page-break . :page-break) (:category . :category))
  "ox-odt #+ATTR_ODT keys and the attribute each means here.")

(defconst office-reader-org-export--odt-attr-refused
  '((:style-prefix . "a heading style prefix names an ODF paragraph style family")
    (:style-suffix . "a heading style suffix names an ODF paragraph style family")
    (:list-style . "an ODF list style")
    (:page-style . "an ODF master page; use :DOCX_SECTION: on a headline for a section with its own page setup")
    (:page-number . "an ODF header and footer page number format; use {page} in #+DOCX_FOOTER:")
    (:inner-frame . "an ODF frame style") (:outer-frame . "an ODF frame style")
    (:extra . "raw ODF XML attributes") (:shape . "an ODF custom shape")
    (:other-id . "an ODF draw id") (:name . "an ODF draw name") (:image . "an ODF custom shape")
    (:target . "an ODF styles.xml section") (:author . "an ODF annotation")
    (:date . "an ODF annotation") (:col-cookies . "no engine has column cookies")
    (:transpose . "no engine transposes a table"))
  "ox-odt #+ATTR_ODT keys no engine can honour, with why.")

(defun office-reader-org-export--attr-plist (element names)
  "Merged attributes of ELEMENT's #+ATTR_ lines NAMES, the first name's keys winning."
  (let (plist)
    (dolist (name (reverse names))
      (setq plist (append (office-reader-org-export--attributes element name) plist)))
    plist))

(defun office-reader-org-export--plist-merge (&rest plists)
  "Merge PLISTS; keys of earlier ones win."
  (let (result)
    (dolist (plist (reverse plists))
      (cl-loop for (key value) on plist by #'cddr do (setq result (plist-put result key value))))
    result))

(defun office-reader-org-export--odt-attrs (element)
  "The #+ATTR_ODT attributes of ELEMENT as ours; an ODF-only key is an error."
  (let (plist)
    (cl-loop for (key value) on (office-reader-org-export--attributes element "ODT") by #'cddr
             for target = (cdr (assq key office-reader-org-export--odt-attr-translation))
             do (cond
                 (target
                  (setq plist (plist-put plist target
                                         (if (memq key '(:width :height :scale :rel-width :list-table))
                                             value
                                           (office-reader-org-export--attr-value value)))))
                 ((assq key office-reader-org-export--odt-attr-refused)
                  (office-reader-org-export--error
                   "unsupported ODT attribute %s: %s" key
                   (cdr (assq key office-reader-org-export--odt-attr-refused))))
                 (t (office-reader-org-export--error "unsupported ODT attribute %s" key))))
    plist))

(defun office-reader-org-export--attr-value (value)
  "VALUE of an attribute without the quotes Org keeps around a string."
  (if (and (stringp value) (string-match "\\`\"\\(.*\\)\"\\'" value)) (match-string 1 value) value))

(defun office-reader-org-export--element-attrs (element kind)
  "The attributes of ELEMENT, of KIND (image table paragraph), for the engine being exported.
Its own #+ATTR_ line is checked and wins; the lines of other targets lend the keys
this engine honours and are otherwise for those targets; #+ATTR_ODT supplies
the rest."
  (let* ((engine (office-reader-org-export--engine office-reader-org-export--format))
         (allowed (cdr (assoc (cons engine kind) office-reader-org-export--attr-allowed)))
         (own-names (cdr (assq engine office-reader-org-export--attr-keywords)))
         (other-names (cl-loop for (e . names) in office-reader-org-export--attr-keywords
                               unless (eq e engine) append names))
         (own (office-reader-org-export--attr-plist element own-names))
         (other (cl-loop for (key value) on (office-reader-org-export--attr-plist element other-names)
                         by #'cddr when (memq key allowed) append (list key value)))
         (odt (office-reader-org-export--odt-attrs element)))
    (office-reader-org-export--check-attributes own allowed (symbol-name kind))
    (office-reader-org-export--check-attributes odt allowed
                                                (format "%s (ox-odt, not honoured by %s)" kind engine))
    (office-reader-org-export--plist-merge own other odt)))

;;;; Attribute consumers (HTML backend: Word and EPUB)

(defun office-reader-org-export--hex-color (key value)
  "RRGGBB of the colour VALUE (hex with or without #, or a colour name) of the attribute KEY."
  (let ((text (org-strip-quotes (format "%s" value))))
    (cond ((string-match-p "\\`#?[0-9A-Fa-f]\\{6\\}\\'" text) (upcase (string-remove-prefix "#" text)))
          ((and (display-color-p) (color-name-to-rgb text))
           (apply #'format "%02X%02X%02X" (mapcar (lambda (c) (round (* 255 c))) (color-name-to-rgb text))))
          (t (office-reader-org-export--error "attribute %s: bad colour `%s' (#RRGGBB)" key text)))))

(defun office-reader-org-export--css-attribute (css)
  "` style=\"...\"' for the CSS declarations list, or nothing."
  (if css (format " style=\"%s\"" (mapconcat #'identity css "; ")) ""))

(defun office-reader-org-export--attr-points (key value)
  "Points of the length VALUE of the attribute KEY."
  (condition-case nil
      (office-reader-org-export--length-points (org-strip-quotes (format "%s" value)) nil)
    (user-error (office-reader-org-export--error "attribute %s: bad length `%s'" key value))))

(defun office-reader-org-export--attr-size (key value)
  "Points of the font size VALUE of the attribute KEY: a bare number is points."
  (let ((text (org-strip-quotes (format "%s" value))))
    (if (string-match-p "\\`[0-9.]+\\'" text)
        (string-to-number text)
      (office-reader-org-export--attr-points key text))))

(defun office-reader-org-export--text-css (attrs)
  "CSS declarations for the text attributes in ATTRS."
  (append
   (and (plist-get attrs :font) (list (format "font-family: %s" (org-strip-quotes (format "%s" (plist-get attrs :font))))))
   (and (plist-get attrs :size)
        (list (format "font-size: %.1fpt" (office-reader-org-export--attr-size :size (plist-get attrs :size)))))
   (and (plist-get attrs :color)
        (list (format "color: #%s" (office-reader-org-export--hex-color :color (plist-get attrs :color)))))
   (and (plist-get attrs :bold) (not (equal (plist-get attrs :bold) "nil")) (list "font-weight: bold"))
   (and (plist-get attrs :background)
        (list (format "background-color: #%s"
                      (office-reader-org-export--hex-color :background (plist-get attrs :background)))))
   (and (plist-get attrs :border)
        (list (format "border: %s" (org-strip-quotes (format "%s" (plist-get attrs :border))))))
   (and (plist-get attrs :align)
        (list (format "text-align: %s" (org-strip-quotes (format "%s" (plist-get attrs :align))))))
   (and (plist-get attrs :valign)
        (list (format "vertical-align: %s" (org-strip-quotes (format "%s" (plist-get attrs :valign))))))))

(defun office-reader-org-export--image-css (attrs)
  "CSS declarations for the EPUB picture attributes in ATTRS."
  (append
   (and (plist-get attrs :width)
        (list (format "width: %.1fpt" (office-reader-org-export--attr-points :width (plist-get attrs :width)))))
   (and (plist-get attrs :height)
        (list (format "height: %.1fpt" (office-reader-org-export--attr-points :height (plist-get attrs :height)))))
   (and (plist-get attrs :rel-width) (list (format "width: %s%%" (plist-get attrs :rel-width))))
   (pcase (and (plist-get attrs :align) (org-strip-quotes (format "%s" (plist-get attrs :align))))
     ("center" (list "display: block" "margin-left: auto" "margin-right: auto"))
     ("right" (list "display: block" "margin-left: auto"))
     ("left" (list "display: block" "margin-right: auto"))
     ('nil nil)
     (other (office-reader-org-export--error "image :align %s is not left, center or right" other)))))

(defun office-reader-org-export--table-attributes (attrs)
  "HTML attributes of an EPUB table for ATTRS; a Word table is formatted by markers instead."
  (if (eq office-reader-org-export--target 'epub)
      (concat (office-reader-org-export--css-attribute (office-reader-org-export--text-css attrs))
              (if (plist-get attrs :style)
                  (format " class=\"%s\"" (org-strip-quotes (format "%s" (plist-get attrs :style))))
                ""))
    ""))

(defun office-reader-org-export--table-format-props (attrs)
  "The Word table formatting plist of ATTRS (:font :size :color :bold :background :border :valign :align)."
  (when (eq (office-reader-org-export--engine office-reader-org-export--format) 'word)
    (let (plist)
      (dolist (key '(:font :size :color :bold :background :border :valign :align))
        (when (plist-member attrs key) (setq plist (plist-put plist key (plist-get attrs key)))))
      plist)))

(defun office-reader-org-export--paragraph-attributes (paragraph html)
  "HTML (a <p> element) with the attributes of PARAGRAPH applied: a marker (Word) or CSS (EPUB)."
  (let ((attrs (office-reader-org-export--element-attrs paragraph 'paragraph)))
    (cond
     ((null attrs) html)
     ((eq office-reader-org-export--target 'epub)
      (replace-regexp-in-string
       "\\`<p\\b" (concat "<p" (office-reader-org-export--css-attribute
                                  (office-reader-org-export--text-css attrs))
                            (if (plist-get attrs :style)
                                (format " class=\"%s\"" (org-strip-quotes (format "%s" (plist-get attrs :style))))
                              ""))
       html t t))
     (t (replace-regexp-in-string
         "\\`\\(<p[^>]*>\\)"
         (concat "\\1" (office-reader-org-export--marker 'para attrs))
         html t)))))

(defun office-reader-org-export--headline-paragraph-token (headline)
  "Marker for the paragraph properties of HEADLINE (Word only), or nil."
  (when (eq office-reader-org-export--target 'docx)
    (let* ((props (office-reader-org-export--headline-properties headline))
           (attrs (append (and (cdr (assoc "DOCX_PAGE_BREAK_BEFORE" props)) (list :page-break "before"))
                          (and (cdr (assoc "DOCX_STYLE" props)) (list :style (cdr (assoc "DOCX_STYLE" props)))))))
      (and attrs (office-reader-org-export--marker 'para attrs)))))

(defun office-reader-org-export--headline-section-token (headline)
  "A paragraph holding the marker for the :DOCX_SECTION: of HEADLINE (Word only), or nil."
  (when (eq office-reader-org-export--target 'docx)
    (let ((section (cdr (assoc "DOCX_SECTION" (office-reader-org-export--headline-properties headline)))))
      (and section (format "<p>%s</p>\n" (office-reader-org-export--marker 'section section))))))

(defun office-reader-org-export--word-table-format (doc props)
  "Format the whole table at the caret of the Word DOC as PROPS says."
  (cl-flet ((word (id &rest params) (apply #'office-reader-org-export--word doc id params)))
    (word "table.selectTable")
    (when-let* ((font (plist-get props :font)))
      (word "format.font" :name (org-strip-quotes (format "%s" font))))
    (when-let* ((size (plist-get props :size)))
      (word "format.size" :size (office-reader-org-export--attr-size :size size)))
    (when-let* ((color (plist-get props :color)))
      (word "format.color" :color (office-reader-org-export--hex-color :color color)))
    (when (and (plist-get props :bold) (not (equal (plist-get props :bold) "nil")))
      (word "format.bold" :value t))
    (when-let* ((background (plist-get props :background)))
      (word "table.shading" :color (office-reader-org-export--hex-color :background background)))
    (when-let* ((border (plist-get props :border)))
      (pcase-let ((`(,width ,color) (office-reader-org-export--border-parts border)))
        (word "table.borders" :kind "all" :width width :color color)))
    (when-let* ((valign (plist-get props :valign)))
      (word "table.cellAlign"
            :value (pcase (org-strip-quotes (format "%s" valign))
                     ("top" "topLeft") ("middle" "centerLeft") ("bottom" "bottomLeft")
                     (other (office-reader-org-export--error
                             "table :valign %s is not top, middle or bottom" other)))))
    (when-let* ((align (plist-get props :align)))
      (word "table.properties" :align (org-strip-quotes (format "%s" align))))))

(defun office-reader-org-export--border-parts (border)
  "List (WIDTH-PT COLOR) of the border spec `1pt solid #336699' (any part optional)."
  (let ((width 0.75) (color "000000"))
    (dolist (word (split-string (org-strip-quotes (format "%s" border)) "[ ]+" t))
      (cond ((string-match-p "\\`[0-9.]+\\(?:pt\\|px\\|mm\\|cm\\)?\\'" word)
             (setq width (office-reader-org-export--attr-points :border word)))
            ((member word '("solid" "single")) nil)
            (t (setq color (office-reader-org-export--hex-color :border word)))))
    (list width color)))

(defun office-reader-org-export--word-paragraph (doc props)
  "Apply the paragraph attributes PROPS to the paragraph at the caret of the Word DOC."
  (cl-flet ((word (id &rest params) (apply #'office-reader-org-export--word doc id params)))
    (when-let* ((style (plist-get props :style)))
      (word "para.style" :style (org-strip-quotes (format "%s" style))))
    (when-let* ((align (plist-get props :align)))
      (word "para.align" :value (org-strip-quotes (format "%s" align))))
    (when-let* ((break (plist-get props :page-break)))
      (unless (member (org-strip-quotes (format "%s" break)) '("before" "t"))
        (office-reader-org-export--error
         "paragraph :page-break %s is not supported: only \"before\" (a break after goes on the next paragraph)" break))
      (word "para.pageBreakBefore" :value t))
    (when (cl-some (lambda (key) (plist-get props key)) '(:font :size :color :bold))
      (word "select.paragraph")
      (when-let* ((font (plist-get props :font)))
        (word "format.font" :name (org-strip-quotes (format "%s" font))))
      (when-let* ((size (plist-get props :size)))
        (word "format.size" :size (office-reader-org-export--attr-size :size size)))
      (when-let* ((color (plist-get props :color)))
        (word "format.color" :color (office-reader-org-export--hex-color :color color)))
      (when (and (plist-get props :bold) (not (equal (plist-get props :bold) "nil")))
        (word "format.bold" :value t))
      (word "select.collapse"))
    (when-let* ((background (plist-get props :background)))
      (word "para.shading" :color (office-reader-org-export--hex-color :background background) :paragraph t))))

(defun office-reader-org-export--word-section (doc section)
  "Start a new page section of the Word DOC with the SECTION settings."
  (cl-flet ((word (id &rest params) (apply #'office-reader-org-export--word doc id params)))
    (word "layout.break" :kind "nextPage")
    (when-let* ((orientation (plist-get section :orientation)))
      (word "layout.orientation" :value (symbol-name orientation)))
    (when-let* ((columns (plist-get section :columns)))
      (word "layout.columns" :count columns :space (or (plist-get section :gap) 36)))))

(declare-function office-reader-org-export--attributes "office-reader-org-export")
(declare-function office-reader-org-export--check-attributes "office-reader-org-export")

(provide 'office-reader-org-export-controls)
;;; office-reader-org-export-controls.el ends here
