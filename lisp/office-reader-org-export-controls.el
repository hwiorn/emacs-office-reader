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

(provide 'office-reader-org-export-controls)
;;; office-reader-org-export-controls.el ends here
