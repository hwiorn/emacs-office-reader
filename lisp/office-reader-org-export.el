;;; office-reader-org-export.el --- Export Org documents to office formats  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; An Org export backend, `office', that writes every extension the engines
;; of this package write (`office-reader-org-export-targets': DOCX, PDF, PPTX,
;; XLSX, EPUB, HWPX, HWP and more) through the dynamic modules: no pandoc, no
;; LibreOffice.  Fine-grained control keywords, attributes and headline
;; properties are in office-reader-org-export-controls.el.  It continues the editing and saving the modules already do:
;; open a document, edit it, and export the Org source the same way.
;;
;;   C-c C-e O d    to DOCX          C-c C-e O D    to DOCX and open
;;   C-c C-e O p    to PDF           C-c C-e O s    to PPTX
;;   C-c C-e O x    to XLSX          C-c C-e O e    to EPUB
;;   C-c C-e O h    to HWPX          C-c C-e O w    to HWP
;;   C-c C-e O m    to any other target, chosen with completion
;;
;; In batch mode (see `office-reader-org-export-batch'):
;;
;;   emacs --batch -l office-reader-org-export FILE.org \
;;         -f office-reader-org-export-batch docx pptx
;;
;; Every format has the mapping tables and keywords of
;; docs/specs/2026-12-12-org-export-design.md.
;;
;; DOCX and PDF go through ox-html's parse-tree transcoding into HTML that
;; the word module imports, then a post-pass over the open document inserts
;; what HTML cannot carry: real footnotes, the table of contents, numbered
;; captions, equations, page breaks, pictures and named styles.  Each such
;; spot is marked with a token in the HTML (`ZQ<n>QZ') that the post-pass
;; selects, deletes and replaces with the engine command.
;;
;; PPTX, XLSX and HWPX are built from a block list (`--blocks') that
;; mirrors the Org element tree; EPUB splits the same HTML at the top-level
;; headings.

;;; Code:

(require 'cl-lib)
(require 'map)
(require 'subr-x)
(require 'json)
(require 'org)
(require 'org-element)
(require 'ox)
(require 'ox-html)
(require 'org-id)
(require 'office-reader)
(require 'office-reader-jobs)
(require 'office-reader-org-export-targets)
(require 'office-reader-org-export-controls)

(declare-function office-reader-word-dyn-open "office-reader-word-dyn")
(declare-function office-reader-word-dyn-execute "office-reader-word-dyn")
(declare-function office-reader-word-dyn-save "office-reader-word-dyn")
(declare-function office-reader-deck-dyn-new "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-open "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-execute "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-count "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-save "office-reader-deck-dyn")
(declare-function office-reader-grid-dyn-new "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-execute "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-save "office-reader-grid-dyn")
(declare-function office-reader-deck-dyn-slide-size "office-reader-deck-dyn")
(declare-function office-reader-epub-dyn-new "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-add-resource "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-set-metadata "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-validate "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-save "office-reader-epub-dyn")
(declare-function office-reader-hwp-dyn-open "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-write-blank "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-insert-text "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-edit-command "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-execute "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-query "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-save "office-reader-hwp-dyn")
(declare-function office-reader-weavon-convert-string-to-file "office-reader-weavon")

;;;; Customization

(defgroup office-reader-org-export nil
  "Export Org documents to office formats."
  :group 'office-reader
  :prefix "office-reader-org-export-")

(defcustom office-reader-org-export-update-before-export t
  "Recalculate tables (#+TBLFM) and dynamic blocks before exporting.
The update happens in a copy of the buffer, so the source is untouched.
A subtree export is not updated."
  :type 'boolean)

(defcustom office-reader-org-export-text-width 468
  "Width in points of the text area of a DOCX page, for :rel-width."
  :type 'number)

(defconst office-reader-org-export--options
  '((:docx-template "DOCX_TEMPLATE" nil nil t)
    (:pptx-template "PPTX_TEMPLATE" nil nil t)
    (:hwp-template "HWP_TEMPLATE" nil nil t)
    (:pptx-slide-level "PPTX_SLIDE_LEVEL" nil 1 t)
    (:export-format "EXPORT_FORMAT" nil nil space))
  "Keywords the office backends add to the Org export options.")

(defvar office-reader-org-export--base-directory nil
  "Directory of the Org file being exported; relative file names resolve here.")

;;;; Small helpers

(defun office-reader-org-export--error (format-string &rest args)
  "Signal a `user-error' about the export, from FORMAT-STRING and ARGS."
  (user-error "org-export: %s" (apply #'format format-string args)))

(defun office-reader-org-export--plain-text (data)
  "Text of the Org DATA (node, string or list of them), blanks after objects included."
  (cond
   ((null data) "")
   ((stringp data) (substring-no-properties data))
   ((and (consp data) (symbolp (car data)))
    (concat (pcase (org-element-type data)
              ((or 'code 'verbatim 'latex-fragment) (org-element-property :value data))
              ('entity (org-element-property :utf-8 data))
              ('line-break " ")
              (_ (office-reader-org-export--plain-text (org-element-contents data))))
            (make-string (or (org-element-property :post-blank data) 0) ?\s)))
   (t (mapconcat #'office-reader-org-export--plain-text data ""))))

(defun office-reader-org-export--plain (data)
  "Plain text of the Org DATA (element, object or list of them)."
  (string-trim (office-reader-org-export--plain-text data)))

(defun office-reader-org-export--title (info)
  "Plain title of the export INFO, or nil."
  (let ((title (plist-get info :title)))
    (and title (not (equal title '("")))
         (let ((text (office-reader-org-export--plain title)))
           (and (not (string-empty-p text)) text)))))

(defun office-reader-org-export--file (path)
  "Absolute file name of PATH, relative to the Org file."
  (expand-file-name (org-strip-quotes (or (and (string-prefix-p "file:" path) (substring path 5)) path))
                    (or office-reader-org-export--base-directory default-directory)))

(defun office-reader-org-export--existing-file (path what)
  "Absolute file of PATH, which must exist; WHAT names it in the error."
  (let ((file (office-reader-org-export--file path)))
    (unless (file-readable-p file)
      (office-reader-org-export--error "%s %s not found (%s)" what path file))
    file))

(defun office-reader-org-export--length-points (value default)
  "Points of the ox-odt style length VALUE (number = cm, or \"12pt\" \"3cm\" \"1in\" \"5mm\").
Return DEFAULT when VALUE is nil."
  (cond ((null value) default)
        ((numberp value) (* value 28.3465))
        ((string-match "\\`\\([0-9.]+\\)\\(cm\\|mm\\|in\\|pt\\|px\\)?\\'" value)
         (let ((n (string-to-number (match-string 1 value))))
           (pcase (match-string 2 value)
             ((or 'nil "cm") (* n 28.3465))
             ("mm" (* n 2.83465))
             ("in" (* n 72.0))
             ("pt" n)
             ("px" (* n 0.75)))))
        (t (office-reader-org-export--error "bad length `%s'" value))))

(defun office-reader-org-export--attributes (element key)
  "Plist of ELEMENT's #+ATTR_KEY keyword, with values read as Org does."
  (org-export-read-attribute (intern (concat ":attr_" (downcase key))) element))

(defun office-reader-org-export--check-attributes (plist allowed what)
  "Signal an error when PLIST has a key outside ALLOWED (a list of keywords)."
  (cl-loop for (key _) on plist by #'cddr
           unless (memq key allowed)
           do (office-reader-org-export--error "unsupported %s attribute %s" what key)))

(defun office-reader-org-export-image-size (file)
  "Pixel size (WIDTH . HEIGHT) of the PNG, JPEG or GIF FILE."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file nil 0 131072)
    (let ((s (buffer-string)))
      (cond
       ((string-prefix-p "\211PNG" s)
        (cons (+ (ash (aref s 16) 24) (ash (aref s 17) 16) (ash (aref s 18) 8) (aref s 19))
              (+ (ash (aref s 20) 24) (ash (aref s 21) 16) (ash (aref s 22) 8) (aref s 23))))
       ((string-prefix-p "GIF8" s)
        (cons (+ (aref s 6) (ash (aref s 7) 8)) (+ (aref s 8) (ash (aref s 9) 8))))
       ((string-prefix-p "\377\330" s)
        (let ((i 2) size)
          (while (and (not size) (< (+ i 9) (length s)))
            (let ((marker (aref s (1+ i))))
              (if (and (= (aref s i) #xff) (<= #xc0 marker #xcf) (not (memq marker '(#xc4 #xc8 #xcc))))
                  (setq size (cons (+ (ash (aref s (+ i 7)) 8) (aref s (+ i 8)))
                                   (+ (ash (aref s (+ i 5)) 8) (aref s (+ i 6)))))
                (setq i (+ i 2 (ash (aref s (+ i 2)) 8) (aref s (+ i 3)))))))
          (or size (office-reader-org-export--error "cannot read the size of %s" file))))
       (t (office-reader-org-export--error "%s is not a PNG, JPEG or GIF picture" file))))))

(defun office-reader-org-export--image-media-type (file)
  "MIME type of the picture FILE by extension."
  (pcase (downcase (or (file-name-extension file) ""))
    ((or "jpg" "jpeg") "image/jpeg")
    ("png" "image/png")
    ("gif" "image/gif")
    ("svg" "image/svg+xml")
    (ext (office-reader-org-export--error "unsupported picture type .%s (%s)" ext file))))

(defun office-reader-org-export--json (&rest plist)
  "JSON for the command parameters PLIST."
  (json-serialize plist :null-object :null :false-object :false))

;;;; Parse-tree capture

(defconst office-reader-org-export--capture-tag 'office-reader-org-export--captured)

(defvar office-reader-org-export--walker nil
  "Function (TREE INFO) that `office-reader-org-export--with-tree' calls.")

(defun office-reader-org-export--contents (_element contents _info)
  "Transcode an element to its CONTENTS."
  contents)

(defun office-reader-org-export--no-contents (_element _contents _info)
  "Transcode an element to nothing."
  "")

(defun office-reader-org-export--capture (_body info)
  "Inner template: hand the parse tree and INFO, now annotated, to the walker.
Footnote definitions and numbering are only known once the export has
annotated the tree, which happens after the parse-tree filters; the inner
template is the first place with a complete INFO."
  (throw 'office-reader-org-export--captured
         (funcall office-reader-org-export--walker (plist-get info :parse-tree) info)))

(org-export-define-backend 'office-reader-org-export-capture
  '((inner-template . office-reader-org-export--capture))
  :filters-alist '((:filter-parse-tree . office-reader-org-export--filter-list-tables))
  :options-alist office-reader-org-export--options)

(defun office-reader-org-export--with-tree (function &optional subtreep visible-only ext-plist)
  "Call FUNCTION with the parse tree and the options of the current Org buffer.
The call happens inside the export environment, so footnote and numbering
helpers of `ox' work.  Return its value.  SUBTREEP, VISIBLE-ONLY and
EXT-PLIST are as for `org-export-as'."
  (let ((office-reader-org-export--walker function))
    (catch 'office-reader-org-export--captured
      (org-export-as 'office-reader-org-export-capture subtreep visible-only nil ext-plist)
      (office-reader-org-export--error "the export produced no parse tree"))))

;;;; HTML backend (DOCX, PDF and EPUB share it)

(defvar office-reader-org-export--markers nil
  "Post-pass markers, newest first: each (N KIND . PAYLOAD).")

(defvar office-reader-org-export--info nil
  "Export info of the last template translation.")

(defvar office-reader-org-export--target 'docx
  "Format family the HTML is for: `docx' or `epub'.")

(defvar office-reader-org-export--template nil
  "DOCX: absolute file of the template whose styles the document takes, or nil.")

(defvar office-reader-org-export--images nil
  "EPUB: list of (FILE . HREF) of the pictures the chapters refer to.")

(defvar office-reader-org-export--footnote-html nil
  "EPUB: alist (NUMBER . HTML) of the footnotes the chapters refer to.")

(defun office-reader-org-export--marker (kind &rest payload)
  "A token for the post-pass: record (KIND . PAYLOAD) and return the token."
  (let ((n (length office-reader-org-export--markers)))
    (push (cons n (cons kind payload)) office-reader-org-export--markers)
    (format "ZQ%dQZ" n)))

(defun office-reader-org-export--attr-key ()
  "Name of the #+ATTR_ keyword the current target reads."
  (if (eq office-reader-org-export--target 'epub) "HTML" "DOCX"))

(defun office-reader-org-export--html-headline (headline contents info)
  "HEADLINE with CONTENTS as a flat <hN> followed by its contents."
  (if (org-export-low-level-p headline info)
      (org-html-headline headline contents info)
    (let* ((relative (org-export-get-relative-level headline info))
           (level (min relative 6))
           (numbers (and (org-export-numbered-headline-p headline info)
                         (org-export-get-headline-number headline info)))
           (todo (org-element-property :todo-keyword headline))
           (title (org-export-data (org-element-property :title headline) info)))
      (concat
       (and (eq office-reader-org-export--target 'epub) (= relative 1) "<!--ORX-CHAPTER-->")
       (office-reader-org-export--headline-section-token headline)
       (format "<h%d id=\"%s\">%s%s%s%s</h%d>\n" level (org-export-get-reference headline info)
               (or (office-reader-org-export--headline-paragraph-token headline) "")
               (if numbers (concat (mapconcat #'number-to-string numbers ".") " ") "")
               (if todo (concat todo " ") "")
               title level)
       contents))))

(defun office-reader-org-export--html-image (link)
  "HTML for the picture LINK: a token (DOCX) or an <img> (EPUB)."
  (let* ((path (org-element-property :path link))
         (file (office-reader-org-export--existing-file path "image"))
         (parent (org-export-get-parent-element link))
         (attrs (office-reader-org-export--element-attrs parent 'image))
         (desc (or (org-element-contents link) nil))
         (alt (if desc (office-reader-org-export--plain desc) (file-name-nondirectory file))))
    (office-reader-org-export--image-media-type file)
    (if (eq office-reader-org-export--target 'epub)
        (let ((href (or (cdr (assoc file office-reader-org-export--images))
                        (let ((new (office-reader-org-export--epub-image-href file)))
                          (push (cons file new) office-reader-org-export--images)
                          new))))
          (format "<img src=\"%s\" alt=\"%s\"%s/>" href (org-html-encode-plain-text alt)
                  (office-reader-org-export--css-attribute (office-reader-org-export--image-css attrs))))
      (when-let* ((anchor (plist-get attrs :anchor)))
        (unless (equal anchor "as-char")
          (office-reader-org-export--error
           "image :anchor %s is not supported: the word engine places pictures in the text line (as-char)"
           anchor)))
      (office-reader-org-export--marker 'image file attrs alt))))

(defun office-reader-org-export--html-link (link desc info)
  "LINK as HTML; pictures become a post-pass token (DOCX) or an <img> (EPUB)."
  (cond
   ((not (org-export-inline-image-p link org-html-inline-image-rules))
    (org-html-link link desc info))
   ((equal (org-element-property :type link) "file")
    (office-reader-org-export--html-image link))
   (t (office-reader-org-export--error "the picture %s is not a local file; download it first"
                                       (org-element-property :raw-link link)))))

(defun office-reader-org-export--category (attrs default)
  "The caption label of the ox-odt :category in ATTRS (`table' becomes `Table'), else DEFAULT."
  (if-let* ((category (plist-get attrs :category)))
      (capitalize (format "%s" category))
    default))

(defun office-reader-org-export--caption-marker (element label &optional standalone)
  "Token for ELEMENT's caption under LABEL, or nil when it has none."
  (let ((caption (org-export-get-caption element)))
    (when caption
      (office-reader-org-export--marker
       'caption label (office-reader-org-export--plain caption) standalone))))

(defun office-reader-org-export--html-paragraph (paragraph contents info)
  "PARAGRAPH as HTML; a standalone picture carries its caption."
  (cond
   ((not (org-html-standalone-image-p paragraph info))
    (office-reader-org-export--paragraph-attributes
     paragraph (org-html-paragraph paragraph contents info)))
   ((eq office-reader-org-export--target 'epub)
    (let ((caption (org-export-get-caption paragraph)))
      (format "<figure>%s%s</figure>\n" contents
              (if caption (format "<figcaption>%s</figcaption>" (org-export-data caption info)) ""))))
   (t (format "<p>%s%s</p>\n" contents
              (or (office-reader-org-export--caption-marker
                   paragraph (office-reader-org-export--category
                              (office-reader-org-export--element-attrs paragraph 'image) "Figure"))
                  "")))))

(defun office-reader-org-export--table-grid (table info span)
  "Rows of TABLE as lists of cells (TEXT ALIGN HEADER COLSPAN ROWSPAN), merged cells nil.
With SPAN, a cell holding `<' joins the cell to its left and `^' the one above."
  (let* ((header (org-export-table-has-header-p table info))
         (rows (org-element-map table 'table-row
                 (lambda (row)
                   (when (eq (org-element-property :type row) 'standard)
                     (list (org-export-table-row-group row info)
                           (org-element-map row 'table-cell
                             (lambda (cell)
                               (list (org-export-data (org-element-contents cell) info)
                                     (org-export-table-cell-alignment cell info)))
                             info))))
                 info))
         (grid nil))
    (dolist (row rows)
      (let ((previous (car grid)) (cells nil))
        (cl-loop for (text align) in (cadr row) for col from 0
                 for plain = (string-trim (replace-regexp-in-string "<[^>]*>" "" text))
                 do (cond
                     ((and span (equal plain "&lt;") cells (cl-some #'identity cells))
                      (let ((left (cl-find-if #'identity cells :from-end t)))
                        (cl-incf (nth 3 left))
                        (push nil cells)))
                     ((and span (equal plain "^") previous (nth col previous))
                      (let ((above (let ((r grid) (c nil))
                                     (while (and r (not c))
                                       (setq c (nth col (car r)) r (cdr r)))
                                     c)))
                        (cl-incf (nth 4 above))
                        (push nil cells)))
                     (t (push (list text align (and header (= (car row) 1)) 1 1) cells))))
        (push (nreverse cells) grid)))
    (nreverse grid)))

(defun office-reader-org-export--table-tokens (attrs column columns)
  "Tokens for the first-row cell COLUMN (of COLUMNS): its width and the table style."
  (let* ((widths (let ((w (plist-get attrs :widths)))
                   (and w (mapcar #'string-to-number
                                  (split-string (org-strip-quotes (format "%s" w)) "[ ,]+" t)))))
         (colwidths (let ((w (plist-get attrs :colwidths)))
                      (and w (mapcar (lambda (length) (office-reader-org-export--length-points length nil))
                                     (split-string (org-strip-quotes (format "%s" w)) "[ ,]+" t)))))
         (rel (plist-get attrs :rel-width))
         (total (* office-reader-org-export-text-width (if rel (/ (float rel) 100) 1))))
    (when (and widths (/= (length widths) columns))
      (office-reader-org-export--error "table :widths has %d numbers for %d columns"
                                       (length widths) columns))
    (when (and colwidths (/= (length colwidths) columns))
      (office-reader-org-export--error "table :colwidths has %d lengths for %d columns"
                                       (length colwidths) columns))
    (concat
     (and (= column 0) (plist-get attrs :style)
          (office-reader-org-export--marker 'table-style (format "%s" (plist-get attrs :style))
                                            (plist-get attrs :cell-style)))
     (and (= column 0) (office-reader-org-export--table-format-props attrs)
          (office-reader-org-export--marker 'table-format (office-reader-org-export--table-format-props attrs)))
     (cond (colwidths (office-reader-org-export--marker 'column-width (nth column colwidths)))
           (widths (office-reader-org-export--marker
                    'column-width (/ (* total (nth column widths)) (apply #'+ widths))))
           (rel (office-reader-org-export--marker 'column-width (/ total columns)))))))

(defun office-reader-org-export--html-table (table _contents info)
  "TABLE as an HTML grid; the caption becomes a token ahead of it."
  (let* ((attrs (office-reader-org-export--element-attrs table 'table))
         (span (plist-get attrs :span))
         (epub (eq office-reader-org-export--target 'epub))
         (caption (and (not epub)
                       (office-reader-org-export--caption-marker
                        table (office-reader-org-export--category attrs "Table") t)))
         (below (equal "below" (office-reader-org-export--attr-value (plist-get attrs :caption-position))))
         (grid (office-reader-org-export--table-grid table info span)))
    (concat
     (and caption (not below) (format "<p>%s</p>\n" caption))
     (format "<table border=\"1\"%s>\n"
             (office-reader-org-export--table-attributes attrs))
     (and epub (org-export-get-caption table)
          (format "<caption>%s</caption>\n" (org-export-data (org-export-get-caption table) info)))
     (cl-loop
      for row in grid for r from 0
      concat
      (concat "<tr>"
                (cl-loop
                 for cell in row for c from 0
                 concat
                 (when cell
                     (pcase-let ((`(,text ,align ,header ,colspan ,rowspan) cell))
                       (format "<%s%s%s%s>%s%s</%s>"
                               (if header "th" "td")
                               (if (> colspan 1) (format " colspan=\"%d\"" colspan) "")
                               (if (> rowspan 1) (format " rowspan=\"%d\"" rowspan) "")
                               (if epub
                                   (format " style=\"text-align: %s\"" align)
                                 (format " align=\"%s\"" align))
                               (if (and (= r 0) (not epub))
                                   (office-reader-org-export--table-tokens attrs c (length row))
                                 "")
                               text (if header "th" "td")))))
                "</tr>\n"))
     "</table>\n"
     (and caption below (format "<p>%s</p>\n" caption)))))

(defun office-reader-org-export--toc-keyword (keyword)
  "Token for the #+TOC: KEYWORD."
  (let* ((words (split-string (org-element-property :value keyword)))
         (type (or (car words) "headlines"))
         (depth (cl-find-if (lambda (w) (string-match-p "\\`[0-9]+\\'" w)) words)))
    (when (member "local" words)
      (office-reader-org-export--error "#+TOC: with `local' is not supported"))
    (pcase type
      ("headlines" (format "<p>%s</p>" (office-reader-org-export--marker
                                        'toc (if depth (string-to-number depth)
                                                  (or (office-reader-org-export--control "TOC_LEVELS") 3)))))
      ((or "figures" "tables" "listings")
       (format "<p>%s</p>" (office-reader-org-export--marker 'toc-list type)))
      (_ (office-reader-org-export--error "#+TOC: %s is not supported" (org-element-property :value keyword))))))

(defun office-reader-org-export--html-keyword (keyword contents info)
  "KEYWORD as HTML: #+PAGEBREAK: and #+TOC: become post-pass tokens."
  (pcase (org-element-property :key keyword)
    ("PAGEBREAK"
     (if (eq office-reader-org-export--target 'epub)
         "<div style=\"page-break-after: always\"></div>\n"
       (format "<p>%s</p>\n" (office-reader-org-export--marker 'pagebreak))))
    ("TOC" (if (eq office-reader-org-export--target 'epub)
               ""
             (concat (office-reader-org-export--toc-keyword keyword) "\n")))
    (_ (org-html-keyword keyword contents info))))

(defun office-reader-org-export--latex-body (value)
  "VALUE of a LaTeX fragment or environment without its delimiters."
  (let ((text (string-trim value)))
    (cond
     ((string-match "\\`\\\\begin{\\(equation\\|displaymath\\)\\*?}\\(\\(?:.\\|\n\\)*\\)\\\\end{\\1\\*?}\\'" text)
      (string-trim (match-string 2 text)))
     ((string-match "\\`\\(\\$\\$\\|\\\\\\[\\|\\\\(\\|\\$\\)\\(\\(?:.\\|\n\\)*?\\)\\(\\$\\$\\|\\\\\\]\\|\\\\)\\|\\$\\)\\'" text)
      (string-trim (match-string 2 text)))
     (t text))))

(defun office-reader-org-export--html-latex (element _contents _info)
  "LaTeX ELEMENT as an equation token (DOCX), or its text (EPUB)."
  (let* ((value (org-element-property :value element))
         (display (or (eq (org-element-type element) 'latex-environment)
                      (string-match-p "\\`\\(\\$\\$\\|\\\\\\[\\)" (string-trim value))))
         (body (office-reader-org-export--latex-body value))
         (token (if (eq office-reader-org-export--target 'docx)
                    (office-reader-org-export--marker 'equation body display)
                  (org-html-encode-plain-text body))))
    (if (eq (org-element-type element) 'latex-environment)
        (format "<p>%s</p>\n" token)
      token)))

(defun office-reader-org-export--html-footnote-reference (reference _contents info)
  "REFERENCE to a footnote: a token (DOCX) or a link to the note (EPUB)."
  (let* ((number (org-export-get-footnote-number reference info))
         (definition (org-export-get-footnote-definition reference info))
         (plain (string-trim
                 (mapconcat (lambda (p) (office-reader-org-export--plain p))
                            (org-element-contents definition) " "))))
    (if (eq office-reader-org-export--target 'epub)
        (progn
          (unless (assq number office-reader-org-export--footnote-html)
            (push (cons number (org-export-data definition info))
                  office-reader-org-export--footnote-html))
          (format "<sup><a id=\"fnr.%d\" href=\"#fn.%d\">%d</a></sup>" number number number))
      (office-reader-org-export--marker 'footnote plain))))

(defun office-reader-org-export--html-code (element _contents info)
  "Source, example or fixed-width ELEMENT as a preformatted block, monospaced by the post-pass."
  (let* ((value (org-export-format-code-default element info))
         (caption (and (eq office-reader-org-export--target 'docx)
                       (office-reader-org-export--caption-marker element "Listing" t)))
         (end (and (eq office-reader-org-export--target 'docx)
                   (office-reader-org-export--marker 'fmt-end)))
         (start (and end (office-reader-org-export--marker
                          'fmt-start end "format.font" :name "Courier New" :eastAsia "Courier New"))))
    (concat (and caption (format "<p>%s</p>\n" caption))
            (format "<pre>%s%s%s</pre>\n" (or start "")
                    (org-html-encode-plain-text (string-trim-right value "\n")) (or end "")))))

(defvar office-reader-org-export--running-text nil
  "Header and footer text of ox-odt header and footer blocks: alist (header|footer . TEXT).")

(defun office-reader-org-export--special-block-kind (block)
  "How the special BLOCK is exported: `notes', `running-header', `running-footer', `refused',
`transparent' (ox-odt section and paragraph blocks: their contents) or nil."
  (pcase (downcase (org-element-property :type block))
    ("notes" 'notes)
    ("header" 'running-header) ("footer" 'running-footer)
    ((or "section" "paragraph") 'transparent)
    ((or "textbox" "customshape" "annotation") 'refused)
    (_ nil)))

(defun office-reader-org-export--check-special-block (block)
  "Signal an error when an ox-odt special BLOCK cannot be exported; return its kind."
  (let ((kind (office-reader-org-export--special-block-kind block))
        (attrs (office-reader-org-export--odt-block-attributes block)))
    (when (eq kind 'refused)
      (office-reader-org-export--error
       "the ox-odt block #+begin_%s cannot be exported: it is an ODF %s"
       (downcase (org-element-property :type block))
       (pcase (downcase (org-element-property :type block))
         ("textbox" "text box frame") ("customshape" "custom shape") (_ "annotation"))))
    (when (and attrs (memq kind '(running-header running-footer)))
      (unless (equal (org-strip-quotes (format "%s" (plist-get attrs :page-style))) "Standard")
        (office-reader-org-export--error
         "unsupported ODT attribute :page-style %s: one header and footer serve the whole document"
         (plist-get attrs :page-style))))
    kind))

(defun office-reader-org-export--odt-block-attributes (block)
  "The #+ATTR_ODT attributes of the special BLOCK."
  (office-reader-org-export--attributes block "ODT"))

(defun office-reader-org-export--html-special-block (block contents info)
  "Special BLOCK as HTML; speaker notes belong to slides and are left out."
  (pcase (office-reader-org-export--check-special-block block)
    ('notes "")
    ((and (or 'running-header 'running-footer) kind)
     (if (eq office-reader-org-export--target 'epub)
         (progn (office-reader-org-export--warn
                 "#+begin_%s: an EPUB has no page header or footer; the block is left out"
                 (downcase (org-element-property :type block)))
                "")
       (push (cons (if (eq kind 'running-header) 'header 'footer)
                   (string-trim (mapconcat #'office-reader-org-export--plain
                                           (org-element-contents block) " ")))
             office-reader-org-export--running-text)
       ""))
    ('transparent
     (let ((attrs (office-reader-org-export--odt-block-attributes block)))
       (when attrs
         (office-reader-org-export--error "unsupported ODT attribute %s on a %s block"
                                          (car attrs) (downcase (org-element-property :type block)))))
     contents)
    (_ (org-html-special-block block contents info))))

(defconst office-reader-org-export--inline-commands
  '((bold "format.bold" :value t)
    (italic "format.italic" :value t)
    (underline "format.underline" :value t)
    (strike-through "format.strikethrough" :value t)
    (code "format.font" :name "Courier New" :eastAsia "Courier New")
    (verbatim "format.font" :name "Courier New" :eastAsia "Courier New")
    (subscript "format.subscript")
    (superscript "format.superscript"))
  "Word command (ID . PARAMS) that re-applies each inline markup after a template reset.")

(defun office-reader-org-export--html-inline (object contents info)
  "OBJECT's emphasis as HTML; with a template, as a token pair the post-pass formats.
A template's styles only show once the importer's direct character formatting
is reset, which would also drop the emphasis; the pair puts it back."
  (let* ((type (org-element-type object))
         (html (funcall (intern (format "org-html-%s" type)) object contents info)))
    (if (not (and office-reader-org-export--template (eq office-reader-org-export--target 'docx)))
        html
      (let* ((end (office-reader-org-export--marker 'fmt-end))
             (start (apply #'office-reader-org-export--marker 'fmt-start end
                           (cdr (assq type office-reader-org-export--inline-commands)))))
        (concat start (if (memq type '(code verbatim))
                          (org-html-encode-plain-text (org-element-property :value object))
                        contents)
                end)))))

(defun office-reader-org-export--html-item (item contents info)
  "ITEM as HTML; a description item becomes a bold term paragraph."
  (let ((tag (org-element-property :tag item)))
    (if (not tag)
        (org-html-item item contents info)
      (let ((term (format "<b>%s</b>" (org-export-data tag info))))
        (if (string-match-p "<\\(p\\|ul\\|ol\\|table\\|pre\\)[ >]" contents)
            (format "<p>%s</p>\n%s" term contents)
          (format "<p>%s %s</p>\n" term (string-trim contents)))))))

(defun office-reader-org-export--html-plain-list (list contents info)
  "LIST as HTML; a description list has no wrapper."
  (if (eq (org-element-property :type list) 'descriptive)
      contents
    (org-html-plain-list list contents info)))

(defun office-reader-org-export--inner-template (contents _info)
  "The document body is CONTENTS alone: no table of contents, no footnote section."
  contents)

(defun office-reader-org-export--html-template (contents info)
  "The whole HTML document: a title paragraph, then CONTENTS."
  (setq office-reader-org-export--info info)
  (let* ((title (office-reader-org-export--title info))
         (title-html (and title (plist-get info :with-title)
                          (format "<p>%s%s</p>\n"
                                  (office-reader-org-export--marker 'style "Title")
                                  (org-html-encode-plain-text title)))))
    (if (eq office-reader-org-export--target 'epub)
        (concat (office-reader-org-export--epub-title-page info) contents)
    (format "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"/></head><body>\n%s%s</body></html>\n"
            (or title-html "")
            contents))))

(org-export-define-derived-backend 'office-reader-org-export-html 'html
  :filters-alist '((:filter-parse-tree . office-reader-org-export--filter-list-tables))
  :translate-alist
  '((headline . office-reader-org-export--html-headline)
    (section . office-reader-org-export--contents)
    (paragraph . office-reader-org-export--html-paragraph)
    (link . office-reader-org-export--html-link)
    (table . office-reader-org-export--html-table)
    (keyword . office-reader-org-export--html-keyword)
    (latex-fragment . office-reader-org-export--html-latex)
    (latex-environment . office-reader-org-export--html-latex)
    (footnote-reference . office-reader-org-export--html-footnote-reference)
    (footnote-definition . office-reader-org-export--no-contents)
    (src-block . office-reader-org-export--html-code)
    (example-block . office-reader-org-export--html-code)
    (fixed-width . office-reader-org-export--html-code)
    (special-block . office-reader-org-export--html-special-block)
    (bold . office-reader-org-export--html-inline)
    (italic . office-reader-org-export--html-inline)
    (underline . office-reader-org-export--html-inline)
    (strike-through . office-reader-org-export--html-inline)
    (code . office-reader-org-export--html-inline)
    (verbatim . office-reader-org-export--html-inline)
    (subscript . office-reader-org-export--html-inline)
    (superscript . office-reader-org-export--html-inline)
    (item . office-reader-org-export--html-item)
    (plain-list . office-reader-org-export--html-plain-list)
    (inner-template . office-reader-org-export--inner-template)
    (template . office-reader-org-export--html-template))
  :options-alist office-reader-org-export--options)

(defun office-reader-org-export--html (&optional subtreep visible-only ext-plist)
  "Export the current Org buffer to a complete HTML string for the engines."
  (let ((org-html-htmlize-output-type nil)
        (org-html-doctype "xhtml5")
        (org-html-html5-fancy (not (and (eq office-reader-org-export--target 'epub)
                                        (equal (office-reader-org-export--epub-version) "2.0"))))
        (org-html-text-markup-alist
         '((bold . "<b>%s</b>") (code . "<code>%s</code>") (italic . "<i>%s</i>")
           (strike-through . "<s>%s</s>") (underline . "<u>%s</u>")
           (verbatim . "<code>%s</code>")))
        (org-export-with-toc nil))
    (org-export-as 'office-reader-org-export-html subtreep visible-only nil
                   (append ext-plist '(:with-toc nil
                                       :html-preamble nil :html-postamble nil
                                       :html-validation-link nil)))))

;;;; DOCX and PDF

(defun office-reader-org-export--word (doc id &rest params)
  "Run word command ID with PARAMS (a plist) on DOC; return its JSON answer."
  (condition-case err
      (office-reader-word-dyn-execute
       doc id (and params (apply #'office-reader-org-export--json params)))
    (rust-error (office-reader-org-export--error "%s failed: %s" id (error-message-string err)))))

(defun office-reader-org-export--word-body (doc)
  "Put the caret of DOC in the body text (a footnote leaves it in the note)."
  (office-reader-org-export--word
   doc "select.range"
   :anchor '(:story "body" :path [0] :off 0) :focus '(:story "body" :path [0] :off 0)))

(defun office-reader-org-export--word-take (doc token)
  "Select TOKEN in the body of DOC and delete it; the caret stays there."
  (office-reader-org-export--word-body doc)
  (office-reader-org-export--word doc "select.text" :text token)
  (office-reader-org-export--word doc "text.delete"))

(defun office-reader-org-export--json-path (answer)
  "Paragraph index of the selection in the JSON ANSWER of a command."
  (aref (map-nested-elt (json-parse-string answer :object-type 'alist) '(focus path)) 0))

(defun office-reader-org-export--picture-width (file attrs)
  "Width in points of picture FILE under ATTRS (:width :scale :rel-width)."
  (let* ((natural (* 0.75 (car (office-reader-org-export-image-size file))))
         (scale (plist-get attrs :scale))
         (rel (plist-get attrs :rel-width))
         (explicit (office-reader-org-export--length-points (plist-get attrs :width) nil)))
    (min office-reader-org-export-text-width
         (cond (explicit explicit)
               (rel (* office-reader-org-export-text-width (/ (float rel) 100)))
               (scale (* natural scale))
               (t natural)))))

(defun office-reader-org-export--word-apply (doc marker captions)
  "Replace MARKER's token in DOC by what it stands for.
CAPTIONS is an alist (LABEL . TEXTS) for the lists of figures and tables."
  (pcase-let* ((`(,n ,kind . ,payload) marker)
               (token (format "ZQ%dQZ" n)))
    (pcase kind
      ('style
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc "para.style" :style (car payload)))
      ('fmt-start
       (pcase-let* ((`(,end ,command . ,params) payload)
                    (from (json-parse-string (office-reader-org-export--word-take doc token)
                                             :object-type 'plist))
                    (to (json-parse-string (office-reader-org-export--word-take doc end)
                                           :object-type 'plist)))
         (office-reader-org-export--word doc "select.range"
                                         :anchor (plist-get from :anchor) :focus (plist-get to :focus))
         (apply #'office-reader-org-export--word doc command params)))
      ('fmt-end nil)
      ('pagebreak
       ;; The next paragraph starts the page; a break character in a paragraph of its
       ;; own leaves a blank page when the page before it is full.
       (let ((at (office-reader-org-export--json-path
                  (office-reader-org-export--word-take doc token))))
         (condition-case nil
             (progn
               (office-reader-org-export--word
                doc "select.range"
                :anchor `(:story "body" :path ,(vector (1+ at)) :off 0)
                :focus `(:story "body" :path ,(vector (1+ at)) :off 0))
               (office-reader-org-export--word doc "text.backspace")
               (office-reader-org-export--word doc "para.pageBreakBefore" :value t))
           (user-error
            (office-reader-org-export--word
             doc "select.range"
             :anchor `(:story "body" :path ,(vector at) :off 0)
             :focus `(:story "body" :path ,(vector at) :off 0))
            (office-reader-org-export--word doc "insert.pageBreak")))))
      ('footnote
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc (if (office-reader-org-export--endnote-p (car payload))
                                               "references.endnote"
                                             "references.footnote")
                                       :text (car payload)))
      ('equation
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc "insert.equation"
                                       :latex (car payload) :display (if (cadr payload) t :false)))
      ('image
       (pcase-let ((`(,file ,attrs ,alt) payload))
         (office-reader-org-export--word-take doc token)
         (office-reader-org-export--word
          doc "insert.picture" :path file :alt alt
          :width (office-reader-org-export--picture-width file attrs))
         (when (plist-get attrs :height)
           (office-reader-org-export--word
            doc "picture.size"
            :width (office-reader-org-export--picture-width file attrs)
            :height (office-reader-org-export--length-points (plist-get attrs :height) nil)
            :lockAspect :false))
         (when (plist-get attrs :align)
           (office-reader-org-export--word doc "para.align" :value (org-strip-quotes (format "%s" (plist-get attrs :align)))))))
      ('caption
       (pcase-let ((`(,label ,text ,standalone) payload))
         (office-reader-org-export--word-take doc token)
         (if standalone
             (let ((at (office-reader-org-export--json-path
                        (office-reader-org-export--word
                         doc "references.caption" :label label :text text :position "above"))))
               (office-reader-org-export--word
                doc "select.range"
                :anchor `(:story "body" :path ,(vector (1+ at)) :off 0)
                :focus `(:story "body" :path ,(vector (1+ at)) :off 0))
               (office-reader-org-export--word doc "text.backspace"))
           (office-reader-org-export--word doc "references.caption" :label label :text text))))
      ('table-style
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc "table.style" :style (car payload))
       (when (cadr payload)
         (office-reader-org-export--word doc "table.selectTable")
         (office-reader-org-export--word doc "para.style" :style (cadr payload))))
      ('table-format
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word-table-format doc (car payload)))
      ('para
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word-paragraph doc (car payload)))
      ('section
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word-section doc (car payload)))
      ('column-width
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc "table.columnWidth" :width (car payload)))
      ('toc-list
       (office-reader-org-export--word-take doc token)
       (let* ((label (pcase (car payload) ("tables" "Table") ("figures" "Figure") (_ "Listing")))
              (texts (cdr (assoc label captions))))
         (office-reader-org-export--word
          doc "text.insert" :paragraphs t
          :text (mapconcat #'identity
                           (cl-loop for text in texts for i from 1
                                    collect (format "%s %d: %s" label i text))
                           "\n"))))
      ('toc
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc "references.toc" :levels (car payload)))
      (_ (office-reader-org-export--error "unknown post-pass marker %S" kind)))
    (office-reader-org-export--word-body doc)))

(defun office-reader-org-export--word-document (html info)
  "Open HTML in the word module, apply the post-pass and return the document."
  (let ((file (make-temp-file "office-reader-org" nil ".html"))
        (markers (reverse office-reader-org-export--markers)))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'utf-8)) (write-region html nil file nil 'silent))
          (let ((doc (office-reader-word-dyn-open file))
                (captions nil))
            (when office-reader-org-export--template
              (office-reader-org-export--word doc "tools.updateStyles" :path office-reader-org-export--template)
              (office-reader-org-export--word doc "select.all")
              (office-reader-org-export--word doc "format.resetChar"))
            (dolist (m markers)
              (when (eq (cadr m) 'caption)
                (let ((cell (or (assoc (nth 2 m) captions)
                                (car (push (list (nth 2 m)) captions)))))
                  (setcdr cell (append (cdr cell) (list (nth 3 m)))))))
            (dolist (m (append (cl-remove-if (lambda (m) (memq (cadr m) '(toc toc-list))) markers)
                               (cl-remove-if-not (lambda (m) (memq (cadr m) '(toc toc-list))) markers)))
              (office-reader-org-export--word-apply doc m captions))
            (office-reader-org-export--apply-word-controls doc)
            (let ((props (list :title (office-reader-org-export--title info)
                               :author (let ((a (plist-get info :author)))
                                         (and a (office-reader-org-export--plain a))))))
              (office-reader-org-export--word-properties doc props))
            doc))
      (delete-file file))))

(defun office-reader-org-export--word-properties (doc props)
  "Set the document properties of DOC from PROPS (:title :author)."
  (let ((params (cl-loop for (key value) on props by #'cddr
                         when (and value (not (string-empty-p value)))
                         append (list key value))))
    (when params
      (apply #'office-reader-org-export--word doc "file.properties" params))))

(defun office-reader-org-export--to-word (file subtreep visible-only ext-plist)
  "Write the current Org buffer to FILE through the Word engine.
The extension picks the format: DOCX, PDF, ODT, OTT, FODT or RTF."
  (office-reader-require-module 'word)
  (let* ((office-reader-org-export--markers nil)
         (office-reader-org-export--running-text nil)
         (office-reader-org-export--target 'docx)
         (office-reader-org-export--template
          (let ((name (plist-get (org-export-get-environment 'office-reader-org-export-html subtreep ext-plist)
                                 :docx-template)))
            (or (and name (office-reader-org-export--existing-file name "DOCX template"))
                (when-let* ((styles (office-reader-org-export--odt-control "ODT_STYLES_FILE")))
                  (office-reader-org-export--existing-file styles "#+ODT_STYLES_FILE: template")))))
         (html (office-reader-org-export--html subtreep visible-only ext-plist))
         (doc (office-reader-org-export--word-document html office-reader-org-export--info)))
    (office-reader-org-export--write-word doc file)))

;;;; Entry points

(defun office-reader-org-export--update-copy ()
  "A copy of the current Org buffer with its tables and dynamic blocks updated."
  (let ((text (buffer-substring-no-properties (point-min) (point-max)))
        (dir default-directory))
    (with-current-buffer (generate-new-buffer " *office-reader-org-export*")
      (insert text)
      (setq default-directory dir)
      (let ((org-inhibit-startup t)) (org-mode))
      (org-table-recalculate-buffer-tables)
      (org-update-all-dblocks)
      (current-buffer))))

(defun office-reader-org-export-to-file (format &optional _async subtreep visible-only _body-only ext-plist)
  "Export the current Org buffer to FORMAT and return the file name.
FORMAT is a symbol of `office-reader-org-export-formats'.  SUBTREEP,
VISIBLE-ONLY and EXT-PLIST are as for `org-export-to-file'.  Called as a
command, the export runs in the background (see
`office-reader-org-export-to-file-async'); called from Lisp it returns when
the file is written."
  (interactive (list (intern (completing-read "Format: " (mapcar (lambda (f) (symbol-name (car f)))
                                                                 office-reader-org-export-formats)
                                              nil t))))
  (if (called-interactively-p 'any)
      (progn
        (office-reader-org-export-to-file-async
         format subtreep visible-only ext-plist
         (lambda (file) (message "Exported %s" (abbreviate-file-name file))))
        nil)
    (office-reader-org-export--to-file-now format subtreep visible-only ext-plist)))

(defun office-reader-org-export--to-file-now (format subtreep visible-only ext-plist)
  "Export the current Org buffer to FORMAT, wait for it and return the file name."
  (let ((ext (nth 1 (office-reader-org-export--target format))))
    (let* ((file (expand-file-name (org-export-output-file-name (concat "." ext) subtreep)))
           (office-reader-org-export--format format)
           (office-reader-org-export--base-directory default-directory)
           (office-reader-org-export--controls nil)
           (source (current-buffer))
           (copy (and office-reader-org-export-update-before-export (not subtreep)
                      (office-reader-org-export--update-copy))))
      (unwind-protect
          (with-current-buffer (or copy source)
            (setq office-reader-org-export--controls (office-reader-org-export--collect-controls))
            (setq office-reader-org-export-last-files
                  (pcase (office-reader-org-export--engine format)
                    ('word (office-reader-org-export--to-word file subtreep visible-only ext-plist))
                    ('deck (office-reader-org-export--to-pptx file subtreep visible-only ext-plist))
                    ('grid (office-reader-org-export--to-xlsx file subtreep visible-only ext-plist))
                    ('epub (office-reader-org-export--to-epub file subtreep visible-only ext-plist))
                    ('hwp (office-reader-org-export--to-hwp format file subtreep visible-only ext-plist))
                    ('weavon (office-reader-org-export--to-weavon format file subtreep visible-only ext-plist))
                    (engine (office-reader-org-export--error "no exporter for %s" engine)))))
        (when copy (kill-buffer copy)))
      (when (equal ext "pdf")
        (mapc #'office-reader-org-export--apply-pdf-controls office-reader-org-export-last-files))
      (car office-reader-org-export-last-files))))

;;;; Background export

(defun office-reader-org-export-copy-form (text-file source position &rest body)
  "A form for a child Emacs that evaluates BODY in an Org copy of TEXT-FILE.
SOURCE is the file (or directory) the Org buffer visits: relative links and
includes resolve from there, and its file-local variables apply.  POSITION is
the point in the copy."
  `(progn
     (require 'office-reader-org-export)
     (with-temp-buffer
       (let ((coding-system-for-read 'utf-8-unix))
         (insert-file-contents ,text-file))
       (setq default-directory ,(file-name-directory source)
             buffer-file-name ,(and (not (file-directory-p source)) source))
       (let ((org-inhibit-startup t))
         (org-mode))
       (when buffer-file-name
         (let ((enable-local-variables :safe) (enable-local-eval nil))
           (hack-local-variables)))
       (goto-char ,position)
       ,@body)))

(defun office-reader-org-export-run-in-copy (name file buffer body-fn &rest keys)
  "Run in a child Emacs the form BODY-FN builds for a copy of BUFFER's Org text.
NAME and FILE label the job; BODY-FN is called with the temporary text file,
the source, and the position and returns the form to evaluate there.  KEYS are
those of `office-reader-jobs-run'.  Return the job."
  (let* ((dir (make-temp-file "office-reader-org-" t))
         (text-file (expand-file-name "source.org" dir))
         (job nil))
    (condition-case err
        (progn
          (with-current-buffer buffer
            (let ((coding-system-for-write 'utf-8-unix))
              (write-region (point-min) (point-max) text-file nil 'silent))
            (let* ((rel-pos (1+ (- (point) (point-min))))
                   (form (funcall body-fn text-file (or buffer-file-name default-directory) rel-pos)))
              (setq job
                    (apply #'office-reader-jobs-run
                           name
                           (lambda (job) (office-reader-jobs-run-emacs job form))
                           :buffer buffer :file file keys))))
          (if (memq (office-reader-job-state job) '(queued running))
              (setf (office-reader-job-cleanup-fn job) (lambda () (delete-directory dir t)))
            (ignore-errors (delete-directory dir t)))
          job)
      (error
       (ignore-errors (delete-directory dir t))
       (signal (car err) (cdr err))))))

(defun office-reader-org-export-to-file-async (format &optional subtreep visible-only ext-plist callback errback)
  "Export the current Org buffer to FORMAT in a child Emacs; return the job.
SUBTREEP, VISIBLE-ONLY and EXT-PLIST are as for `office-reader-org-export-to-file'.
CALLBACK is called with the main file name (and `office-reader-org-export-last-files'
is set) when the file is written, ERRBACK with the message when the export fails.
The buffer is copied when this is called, so editing it meanwhile does not
change the export.  When the export cannot run in the background (the
export of the visible part only, a batch session, `office-reader-synchronous',
options a child cannot read) it runs now, CALLBACK is called, and the value is nil."
  (let ((file (expand-file-name
               (org-export-output-file-name
                (concat "." (nth 1 (office-reader-org-export--target format))) subtreep))))
    (if (or visible-only noninteractive office-reader-synchronous (not office-reader-async-save)
            (not (office-reader-jobs-printable-p ext-plist)))
        (let ((main (office-reader-org-export--to-file-now format subtreep visible-only ext-plist)))
          (when callback (funcall callback main))
          nil)
      (office-reader-org-export-run-in-copy
       (format "Export %s: %s" format (file-name-nondirectory file)) file (current-buffer)
       (lambda (text-file source position)
         (office-reader-org-export-copy-form
          text-file source position
          `(office-reader-org-export-to-file ',format nil ,subtreep nil nil ',ext-plist)
          'office-reader-org-export-last-files))
       :key file
       :callback (lambda (files)
                   (setq office-reader-org-export-last-files files)
                   (when callback (funcall callback (car files))))
       :errback (lambda (message _job) (when errback (funcall errback message)))))))

;;;; Block list (PPTX, XLSX and HWPX)

;; A block is a plist whose :type is one of
;;   heading  :level :runs :id          paragraph  :runs
;;   list     :ordered :items           table      :rows :header :name :caption :attrs
;;   code     :text :caption            quote      :blocks
;;   image    :file :alt :attrs :caption   math     :latex :display
;;   notes    :text                     rule / pagebreak
;; A list item is (:term RUNS :blocks BLOCKS).  A run is (TEXT . PROPS) with
;; PROPS from :bold :italic :underline :strike :code :sub :sup :link :footnote.

(defun office-reader-org-export--run-props (props key &optional value)
  "Copy of PROPS with KEY set to VALUE (default t)."
  (plist-put (copy-sequence props) key (or value t)))

(defun office-reader-org-export--runs (objects info &optional props)
  "Runs for the Org OBJECTS (a list) under the run properties PROPS.
The blanks after an object belong to it, not to the text that follows."
  (cl-loop for object in objects
           append (office-reader-org-export--run object info props)
           when (and (not (stringp object)) (org-element-property :post-blank object)
                     (> (org-element-property :post-blank object) 0))
           collect (cons (make-string (org-element-property :post-blank object) ?\s) props)))

(defun office-reader-org-export--run (object info props)
  "Runs for the single Org OBJECT."
  (cl-flet ((nested (key) (office-reader-org-export--runs
                           (org-element-contents object) info
                           (office-reader-org-export--run-props props key))))
    (pcase (org-element-type object)
      ('plain-text (list (cons (replace-regexp-in-string "\n" " " (substring-no-properties object)) props)))
      ('bold (nested :bold))
      ('italic (nested :italic))
      ('underline (nested :underline))
      ('strike-through (nested :strike))
      ('subscript (nested :sub))
      ('superscript (nested :sup))
      ((or 'code 'verbatim)
       (list (cons (org-element-property :value object)
                   (office-reader-org-export--run-props props :code))))
      ('entity (list (cons (org-element-property :utf-8 object) props)))
      ('line-break (list (cons "\n" props)))
      ('latex-fragment
       (list (cons (office-reader-org-export--latex-body (org-element-property :value object))
                   (office-reader-org-export--run-props props :math))))
      ('footnote-reference
       (let ((definition (org-export-get-footnote-definition object info)))
         (list (cons "" (office-reader-org-export--run-props
                         props :footnote
                         (mapconcat #'office-reader-org-export--plain
                                    (org-element-contents definition) " "))))))
      ('link
       (let ((type (org-element-property :type object)))
         (cond
          ((and (not (equal type "file"))
                (org-export-inline-image-p object org-html-inline-image-rules))
           (office-reader-org-export--error "the picture %s is not a local file; download it first"
                                            (org-element-property :raw-link object)))
          ((and (equal type "file") (org-export-inline-image-p object org-html-inline-image-rules))
           (list (cons "" (office-reader-org-export--run-props
                           props :image
                           (office-reader-org-export--existing-file
                            (org-element-property :path object) "image")))))
          (t
           (let ((target (if (member type '("http" "https" "ftp" "mailto" "file"))
                             (org-element-property :raw-link object)
                           nil))
                 (inner (org-element-contents object)))
             (office-reader-org-export--runs
              (or inner (list (org-element-property :raw-link object))) info
              (if target (office-reader-org-export--run-props props :link target) props)))))))
      (_ (if (org-element-contents object)
             (office-reader-org-export--runs (org-element-contents object) info props)
           (list (cons (string-trim (org-element-interpret-data object)) props)))))))

(defun office-reader-org-export--runs-text (runs)
  "Plain text of RUNS."
  (mapconcat #'car runs ""))

(defun office-reader-org-export--item-blocks (item info)
  "Block plist for an ITEM of a plain list."
  (list :term (let ((tag (org-element-property :tag item)))
                (and tag (office-reader-org-export--runs tag info)))
        :checkbox (org-element-property :checkbox item)
        :blocks (office-reader-org-export--block-list (org-element-contents item) info)))

(defun office-reader-org-export--table-block (table info)
  "Block plist for the Org TABLE."
  (when (eq (org-element-property :type table) 'table.el)
    (office-reader-org-export--error "table.el tables are not supported; use an Org table"))
  (let* ((rows (org-element-map table 'table-row
                 (lambda (row)
                   (when (eq (org-element-property :type row) 'standard)
                     (org-element-map row 'table-cell
                       (lambda (cell)
                         (list :runs (office-reader-org-export--runs
                                      (org-element-contents cell) info)
                               :align (org-export-table-cell-alignment cell info)))
                       info)))
                 info))
         (caption (org-export-get-caption table)))
    (list :type 'table :rows rows
          :header (and (org-export-table-has-header-p table info) t)
          :first-rule (let ((n 0))
                        (catch 'done
                          (org-element-map table 'table-row
                            (lambda (row)
                              (if (eq (org-element-property :type row) 'rule)
                                  (throw 'done n)
                                (cl-incf n)))
                            info)
                          nil))
          :name (org-element-property :name table)
          :tblfm (org-element-property :tblfm table)
          :caption (and caption (office-reader-org-export--plain caption))
          :props (office-reader-org-export--inherited-properties table)
          :attrs (office-reader-org-export--element-attrs table 'table))))

(defun office-reader-org-export--block (element info)
  "Blocks for the Org ELEMENT."
  (pcase (org-element-type element)
    ('headline
     (if (org-export-low-level-p element info)
         (list (list :type 'paragraph
                     :runs (office-reader-org-export--runs
                            (org-element-property :title element) info)))
       (cons (list :type 'heading
                   :level (org-export-get-relative-level element info)
                   :runs (office-reader-org-export--runs (org-element-property :title element) info)
                   :todo (org-element-property :todo-keyword element)
                   :props (office-reader-org-export--headline-properties element)
                   :id (org-export-get-reference element info))
             (office-reader-org-export--block-list (org-element-contents element) info))))
    ((or 'section 'center-block)
     (office-reader-org-export--block-list (org-element-contents element) info))
    ('paragraph
     (let ((caption (org-export-get-caption element)))
       (if (org-html-standalone-image-p element info)
           (let ((link (org-element-map element 'link #'identity info t)))
             (list (list :type 'image
                         :file (office-reader-org-export--existing-file
                                (org-element-property :path link) "image")
                         :alt (or (and (org-element-contents link)
                                       (office-reader-org-export--plain (org-element-contents link)))
                                  (file-name-nondirectory (org-element-property :path link)))
                         :attrs (office-reader-org-export--element-attrs element 'image)
                         :caption (and caption (office-reader-org-export--plain caption)))))
         (let ((attrs (office-reader-org-export--element-attrs element 'paragraph)))
           (if (plist-get attrs :notes)
               (list (list :type 'notes
                           :text (string-trim (office-reader-org-export--plain
                                               (org-element-contents element)))))
             (list (list :type 'paragraph :attrs attrs
                         :runs (office-reader-org-export--runs (org-element-contents element) info))))))))
    ('plain-list
     (list (list :type 'list
                 :ordered (eq (org-element-property :type element) 'ordered)
                 :descriptive (eq (org-element-property :type element) 'descriptive)
                 :items (mapcar (lambda (item) (office-reader-org-export--item-blocks item info))
                                (org-element-contents element)))))
    ('table (list (office-reader-org-export--table-block element info)))
    ((or 'src-block 'example-block 'fixed-width)
     (let ((caption (org-export-get-caption element)))
       (list (list :type 'code
                   :text (string-trim-right (org-export-format-code-default element info) "\n")
                   :caption (and caption (office-reader-org-export--plain caption))))))
    ('quote-block
     (list (list :type 'quote
                 :blocks (office-reader-org-export--block-list (org-element-contents element) info))))
    ('verse-block
     (list (list :type 'paragraph
                 :runs (office-reader-org-export--runs (org-element-contents element) info))))
    ('latex-environment
     (let ((value (org-element-property :value element)))
       (list (list :type 'math :display t
                   :latex (office-reader-org-export--latex-body value)))))
    ('horizontal-rule (list (list :type 'rule)))
    ('special-block
     (when (memq (office-reader-org-export--check-special-block element) '(running-header running-footer))
       (office-reader-org-export--warn "#+begin_%s: only the Word documents (DOCX, PDF, ...) take a header or footer block; it is left out here"
                                       (downcase (org-element-property :type element))))
     (if (equal (upcase (org-element-property :type element)) "NOTES")
         (list (list :type 'notes
                     :text (string-trim
                            (mapconcat #'office-reader-org-export--plain
                                       (org-element-contents element) "\n"))))
       (office-reader-org-export--block-list (org-element-contents element) info)))
    ('drawer
     (when (equal (upcase (org-element-property :drawer-name element)) "NOTES")
       (list (list :type 'notes
                   :text (string-trim
                          (mapconcat #'office-reader-org-export--plain
                                     (org-element-contents element) "\n"))))))
    ('keyword
     (pcase (org-element-property :key element)
       ("PAGEBREAK" (list (list :type 'pagebreak)))
       (_ nil)))
    (_ nil)))

(defun office-reader-org-export--block-list (elements info)
  "Blocks for the Org ELEMENTS in order."
  (cl-loop for element in elements
           append (office-reader-org-export--block element info)))

(defun office-reader-org-export--blocks (tree info)
  "Block list of the parse TREE."
  (office-reader-org-export--block-list (org-element-contents tree) info))

(defun office-reader-org-export--document (tree info)
  "Plist (:title :author :date :blocks :info) of the parse TREE with export INFO."
  (list :title (office-reader-org-export--title info)
        :author (let ((author (plist-get info :author)))
                  (and author (not (string-empty-p (office-reader-org-export--plain author)))
                       (office-reader-org-export--plain author)))
        :date (let ((date (org-export-get-date info)))
                (and date (not (string-empty-p (office-reader-org-export--plain date)))
                     (office-reader-org-export--plain date)))
        :language (plist-get info :language)
        :blocks (office-reader-org-export--blocks tree info)
        :info info))

(defun office-reader-org-export--read-document (&optional subtreep visible-only ext-plist)
  "The block list document of the current Org buffer."
  (office-reader-org-export--with-tree #'office-reader-org-export--document
                                       subtreep visible-only ext-plist))

;;;; PPTX

(defun office-reader-org-export--deck (doc id &rest params)
  "Run deck command ID with PARAMS (a plist) on DOC; return its parsed answer."
  (condition-case err
      (let ((answer (office-reader-deck-dyn-execute
                     doc id (and params (apply #'office-reader-org-export--json params)))))
        (and answer (not (equal answer "null"))
             (json-parse-string answer :object-type 'plist :array-type 'list)))
    (rust-error (office-reader-org-export--error "%s failed: %s" id (error-message-string err)))))

(defun office-reader-org-export--pptx-text (runs slide)
  "Text of RUNS for a bullet of SLIDE; footnotes become [n] marks and notes."
  (mapconcat
   (lambda (run)
     (if-let* ((note (plist-get (cdr run) :footnote)))
         (let ((n (1+ (length (plist-get slide :footnotes)))))
           (setf (plist-get slide :footnotes) (append (plist-get slide :footnotes) (list note)))
           (format "[%d]" n))
       (car run)))
   runs ""))

(defun office-reader-org-export--span-grid (rows span)
  "Cells of table ROWS as lists (CELL COLSPAN ROWSPAN), merged-away cells nil.
With SPAN, a cell holding `<' joins the cell on its left and `^' the one above."
  (let (grid)
    (dolist (row rows)
      (let (cells)
        (cl-loop for cell in row for col from 0
                 for text = (string-trim (office-reader-org-export--runs-text (plist-get cell :runs)))
                 do (cond
                     ((and span (equal text "<") (cl-some #'identity cells))
                      (cl-incf (nth 1 (cl-find-if #'identity cells)))
                      (push nil cells))
                     ((and span (equal text "^") grid (cl-some (lambda (r) (nth col r)) grid))
                      (cl-incf (nth 2 (cl-some (lambda (r) (nth col r)) grid)))
                      (push nil cells))
                     (t (push (list cell 1 1) cells))))
        (push (nreverse cells) grid)))
    (nreverse grid)))

(defun office-reader-org-export--pptx-add-block (slide block depth)
  "Add BLOCK to SLIDE; bullets of BLOCK are DEPTH deep."
  (cl-flet ((bullet (text depth)
              (let ((text (string-trim text)))
                (unless (string-empty-p text)
                  (setf (plist-get slide :bullets)
                        (append (plist-get slide :bullets) (list (cons (min depth 4) text))))))))
    (pcase (plist-get block :type)
      ('paragraph
       (bullet (office-reader-org-export--pptx-text (plist-get block :runs) slide) depth))
      ('list
       (let ((n 0))
         (dolist (item (plist-get block :items))
           (cl-incf n)
           (let* ((blocks (plist-get item :blocks))
                  (lead (and (eq (plist-get (car blocks) :type) 'paragraph) (car blocks)))
                  (term (plist-get item :term))
                  (text (concat (and (plist-get block :ordered) (format "%d. " n))
                                (and term (concat (office-reader-org-export--pptx-text term slide) ": "))
                                (and lead (office-reader-org-export--pptx-text
                                           (plist-get lead :runs) slide)))))
             (bullet text depth)
             (dolist (rest (if lead (cdr blocks) blocks))
               (office-reader-org-export--pptx-add-block slide rest (1+ depth)))))))
      ('table
       (setf (plist-get slide :tables) (append (plist-get slide :tables) (list block))))
      ('image
       (setf (plist-get slide :images) (append (plist-get slide :images) (list block))))
      ('code
       (dolist (line (split-string (plist-get block :text) "\n"))
         (bullet line depth)))
      ('quote
       (dolist (inner (plist-get block :blocks))
         (office-reader-org-export--pptx-add-block slide inner depth)))
      ('math (bullet (plist-get block :latex) depth))
      ('notes
       (setf (plist-get slide :notes) (append (plist-get slide :notes) (list (plist-get block :text)))))
      (_ nil))))

(defun office-reader-org-export--pptx-slides (document level)
  "Slides (plists) of DOCUMENT with a slide at every heading of LEVEL."
  (let (slides current (depth 0))
    (cl-flet ((start (title &optional section props)
                (setq current (list :title title :section section :bullets nil :tables nil
                                    :images nil :footnotes nil :props props
                                    :notes (and (cdr (assoc "PPTX_NOTES" props))
                                                (list (cdr (assoc "PPTX_NOTES" props)))))
                      depth 0)
                (push current slides)))
      (dolist (block (plist-get document :blocks))
        (if (eq (plist-get block :type) 'heading)
            (let ((h (plist-get block :level))
                  (text (office-reader-org-export--runs-text (plist-get block :runs))))
              (cond ((< h level) (start text t (plist-get block :props)))
                    ((= h level) (start text nil (plist-get block :props)))
                    (t (unless current (start text))
                       (unless (equal (plist-get current :title) text)
                         (office-reader-org-export--pptx-add-block
                          current (list :type 'paragraph :runs (list (cons text nil))) (- h level 1)))
                       (setq depth (- h level)))))
          (unless current (start (or (plist-get document :title) "")))
          (office-reader-org-export--pptx-add-block current block depth))))
    (nreverse slides)))

(defun office-reader-org-export--pptx-shape-id (inspect placeholder)
  "Id of the shape of PLACEHOLDER kind in the slide INSPECT answer."
  (plist-get (cl-find placeholder (plist-get inspect :shapes)
                      :key (lambda (s) (plist-get s :placeholder)) :test #'equal)
             :id))

(defun office-reader-org-export--pptx-media (deck slide index has-body)
  "Place the pictures and tables of SLIDE (now at INDEX) on DECK.
They stack in a right column beside the bullets, or fill the body area
when there are none, scaled to stay inside the slide."
  (let* ((images (plist-get slide :images))
         (tables (plist-get slide :tables))
         (scale-x (/ (car (office-reader-deck-dyn-slide-size deck)) 960.0))
         (x (* scale-x (if has-body 500 60))) (w (* scale-x (if has-body 400 840)))
         (top 150) (limit 510) (gap 10)
         (inspect (office-reader-org-export--deck deck "slide.inspect" :index index))
         (row-height (max 14 (min 24 (/ (float (- limit top)) (max 1 (apply #'+ (mapcar (lambda (tb) (+ 3 (length (plist-get tb :rows)))) tables)))))))
         (table-total (apply #'+ (mapcar (lambda (tb) (+ gap (* row-height (length (plist-get tb :rows))))) tables)))
         (picture-room (max 60 (/ (- limit top table-total) (max 1 (length images)))))
         (y top))
    (when (and has-body (or images tables))
      (when-let* ((id (office-reader-org-export--pptx-shape-id inspect "obj")))
        (office-reader-org-export--deck deck "shape.resize" :w (* scale-x 420) :ids (vector id))))
    (dolist (image images)
      (pcase-let* ((file (plist-get image :file))
                   (`(,pw . ,ph) (office-reader-org-export-image-size file))
                   (attrs (plist-get image :attrs))
                   (want-w (and (plist-get attrs :width)
                                (office-reader-org-export--length-points (plist-get attrs :width) nil)))
                   (want-h (and (plist-get attrs :height)
                                (office-reader-org-export--length-points (plist-get attrs :height) nil)))
                   (scale (cond ((and want-w want-h) nil)
                                (want-w (/ want-w pw))
                                (want-h (/ want-h ph))
                                (t (min (/ (float w) pw) (/ (- picture-room gap) ph)))))
                   (iw (if scale (* pw scale) want-w))
                   (ih (if scale (* ph scale) want-h))
                   (left (pcase (and (plist-get attrs :align) (org-strip-quotes (format "%s" (plist-get attrs :align))))
                           ('nil x) ("left" x)
                           ("center" (+ x (/ (- w iw) 2.0)))
                           ("right" (+ x (- w iw)))
                           (other (office-reader-org-export--error
                                   "image :align %s is not left, center or right" other)))))
        (office-reader-org-export--deck deck "insert.picture" :path file :name (plist-get image :alt)
                                        :rect (vector left y iw ih))
        (setq y (+ y ih gap))))
    (dolist (table tables)
      (let* ((rows (plist-get table :rows))
             (cols (apply #'max 1 (mapcar #'length rows)))
             (height (* row-height (length rows)))
             (answer (office-reader-org-export--deck deck "insert.table" :rows (length rows) :cols cols
                                                     :rect (vector x y w height)))
             (id (plist-get answer :id)))
        (cl-loop for row in (office-reader-org-export--span-grid rows (plist-get (plist-get table :attrs) :span))
                 for r from 0
                 do (cl-loop for cell in row for c from 0
                             when cell
                             do (office-reader-org-export--deck
                                 deck "text.set" :id id :cell (vector r c)
                                 :text (office-reader-org-export--runs-text (plist-get (car cell) :runs)))
                             and when (or (> (nth 1 cell) 1) (> (nth 2 cell) 1))
                             do (office-reader-org-export--deck
                                 deck "table.merge" :id id :from (vector r c)
                                 :to (vector (+ r (1- (nth 2 cell))) (+ c (1- (nth 1 cell)))))))
        (setq y (+ y height gap))))))

(defun office-reader-org-export--pptx-build (deck slide)
  "Append SLIDE to DECK."
  (let* ((count (office-reader-deck-dyn-slide-count deck))
         (bullets (plist-get slide :bullets))
         (title (replace-regexp-in-string "\n" " " (plist-get slide :title)))
         (has-body (and bullets t)))
    (office-reader-org-export--deck deck "slide.go" :index (1- count))
    (cond
     ((plist-get slide :section)
      (office-reader-org-export--deck deck "slide.new" :layout "sectionHeader" :title title))
     (has-body
      (office-reader-org-export--deck
       deck "slide.fromOutline" :markdown t
       :text (concat "# " title "\n"
                     (mapconcat (lambda (b) (concat (make-string (* 2 (car b)) ?\s) "- " (cdr b)))
                                bullets "\n"))))
     (t (office-reader-org-export--deck deck "slide.new" :layout "titleOnly" :title title)))
    (office-reader-org-export--deck deck "slide.go" :index count)
    (office-reader-org-export--pptx-media deck slide count has-body)
    (let ((notes (append (plist-get slide :notes)
                         (cl-loop for note in (plist-get slide :footnotes) for n from 1
                                  collect (format "[%d] %s" n note)))))
      (when notes
        (office-reader-org-export--deck deck "slide.notes" :index count
                                        :text (mapconcat #'identity notes "\n"))))
    (office-reader-org-export--pptx-slide-controls deck slide count)))

(defun office-reader-org-export--to-pptx (file subtreep visible-only ext-plist)
  "Write the current Org buffer to FILE as a presentation."
  (office-reader-require-module 'deck)
  (let* ((document (office-reader-org-export--read-document subtreep visible-only ext-plist))
         (info (plist-get document :info))
         (level (let ((n (plist-get info :pptx-slide-level)))
                  (if (stringp n) (string-to-number n) n)))
         (template (plist-get info :pptx-template))
         (deck (if template
                   (office-reader-deck-dyn-open
                    (office-reader-org-export--existing-file template "PPTX template"))
                 (office-reader-deck-dyn-new)))
         (original (office-reader-deck-dyn-slide-count deck))
         (slides (office-reader-org-export--pptx-slides document level)))
    (office-reader-org-export--apply-deck-controls deck)
    (unless (and (integerp level) (> level 0))
      (office-reader-org-export--error "#+PPTX_SLIDE_LEVEL must be a positive integer"))
    (when (and (null slides) (not (plist-get document :title)))
      (office-reader-org-export--error "nothing to export: the document has no headings or text"))
    (when (plist-get document :title)
      (office-reader-org-export--deck deck "slide.go" :index (1- original))
      (office-reader-org-export--deck
       deck "slide.new" :layout "title" :title (plist-get document :title)
       :body (mapconcat #'identity
                        (delq nil (list (plist-get document :author) (plist-get document :date)))
                        "\n"))
      (office-reader-org-export--pptx-slide-controls deck (list :section t) original))
    (dolist (slide slides)
      (office-reader-org-export--pptx-build deck slide))
    (dotimes (_ original)
      (office-reader-org-export--deck deck "slide.delete" :index 0))
    (office-reader-org-export--apply-deck-footer deck)
    (office-reader-org-export--write-deck deck file)))

;;;; XLSX

(defun office-reader-org-export--xlsx-column (n)
  "Spreadsheet column letters of the 1-based column N."
  (let (letters)
    (while (> n 0)
      (push (+ ?A (% (1- n) 26)) letters)
      (setq n (/ (1- n) 26)))
    (concat letters)))

(defconst office-reader-org-export--xlsx-functions
  '(("vsum" . "SUM") ("vmean" . "AVERAGE") ("vmax" . "MAX") ("vmin" . "MIN") ("vcount" . "COUNT"))
  "Org table functions with the same meaning as a spreadsheet function.")

(defun office-reader-org-export--xlsx-formula (rhs row)
  "Spreadsheet formula (with =) for the Org field formula RHS evaluated in ROW, or nil.
Only references, numbers, + - * / ( ) and the functions of
`office-reader-org-export--xlsx-functions' translate; anything else, such as
Lisp, Calc or named references, keeps the value Org computed."
  (let ((rest (string-trim (car (split-string rhs ";"))))
        (out nil))
    (catch 'untranslatable
      (while (not (string-empty-p rest))
        (let ((token
               (cond
                ((string-match "\\`[ \t]+" rest) " ")
                ((string-match "\\`@\\([0-9]+\\)\\$\\([0-9]+\\)" rest)
                 (format "%s%s" (office-reader-org-export--xlsx-column
                                 (string-to-number (match-string 2 rest)))
                         (match-string 1 rest)))
                ((string-match "\\`\\$\\([0-9]+\\)" rest)
                 (format "%s%d" (office-reader-org-export--xlsx-column
                                 (string-to-number (match-string 1 rest)))
                         row))
                ((string-match "\\`\\.\\." rest) ":")
                ((string-match "\\`\\(vsum\\|vmean\\|vmax\\|vmin\\|vcount\\)(" rest)
                 (concat (cdr (assoc (match-string 1 rest) office-reader-org-export--xlsx-functions)) "("))
                ((string-match "\\`\\(?:[0-9]+\\(?:\\.[0-9]+\\)?\\|[-+*/()]\\)" rest)
                 (match-string 0 rest))
                (t (throw 'untranslatable nil)))))
          (push token out)
          (setq rest (substring rest (match-end 0)))))
      (concat "=" (string-trim (apply #'concat (nreverse out)))))))

(defun office-reader-org-export--xlsx-targets (target rows header)
  "Cells (ROW . COLUMN), 1-based, that the formula TARGET of a table with ROWS rows sets.
HEADER is the number of rows above the first rule; a column formula skips them."
  (cond
   ((string-match "\\`\\$\\([0-9]+\\)\\'" target)
    (cl-loop for r from (1+ (or header 0)) to rows
             collect (cons r (string-to-number (match-string 1 target)))))
   ((string-match "\\`@\\([0-9]+\\)\\$\\([0-9]+\\)\\'" target)
    (list (cons (string-to-number (match-string 1 target)) (string-to-number (match-string 2 target)))))
   ((string-match "\\`@\\([0-9]+\\)\\$\\([0-9]+\\)\\.\\.@\\([0-9]+\\)\\$\\([0-9]+\\)\\'" target)
    (cl-loop for r from (string-to-number (match-string 1 target)) to (string-to-number (match-string 3 target))
             append (cl-loop for c from (string-to-number (match-string 2 target))
                             to (string-to-number (match-string 4 target))
                             collect (cons r c))))))

(defun office-reader-org-export--xlsx-formulas (table)
  "Hash of (ROW . COLUMN) to spreadsheet formula for the #+TBLFM lines of TABLE."
  (let* ((rows (plist-get table :rows))
         (formulas (make-hash-table :test #'equal))
         (specs (cl-loop for line in (plist-get table :tblfm)
                         append (split-string line "::" t "[ \t]+"))))
    ;; Column formulas first: field formulas win over them, as in Org.
    (dolist (column-pass '(t nil))
      (dolist (spec specs)
        (when (string-match "\\`\\([^=]+\\)=\\(.*\\)\\'" spec)
          (let ((target (string-trim (match-string 1 spec)))
                (rhs (match-string 2 spec)))
            (when (eq column-pass (string-prefix-p "$" target))
              (dolist (cell (office-reader-org-export--xlsx-targets
                             target (length rows) (plist-get table :first-rule)))
                (let ((formula (office-reader-org-export--xlsx-formula rhs (car cell))))
                  (if formula
                      (puthash cell formula formulas)
                    (remhash cell formulas)))))))))
    formulas))

(defun office-reader-org-export--xlsx-value (text)
  "A JSON value for the table cell TEXT: a number when it is one."
  (cond ((string-match-p "\\`[-+]?\\(?:[0-9]+\\.?[0-9]*\\|\\.[0-9]+\\)\\(?:[eE][-+]?[0-9]+\\)?\\'" text)
         (string-to-number text))
        ((string-prefix-p "=" text) (concat "'" text))
        (t text)))

(defun office-reader-org-export--xlsx-sheet-name (table number taken)
  "A valid, unused sheet name for TABLE (the NUMBERth), given the TAKEN names."
  (let* ((raw (or (plist-get (plist-get table :attrs) :sheet)
                  (cdr (assoc "XLSX_SHEET" (plist-get table :props)))
                  (nth (1- number) (office-reader-org-export--control "SHEET_NAMES" 'grid))
                  (plist-get table :name) (plist-get table :caption) (format "Table %d" number)))
         (clean (string-trim (replace-regexp-in-string "[][:*?/\\\\]" "-" raw)))
         (base (substring (if (string-empty-p clean) (format "Table %d" number) clean) 0
                          (min 31 (length clean))))
         (name base) (n 1))
    (while (member (downcase name) taken)
      (setq n (1+ n)
            name (format "%s %d" (substring base 0 (min (length base) (- 31 (length (number-to-string n)) 1))) n)))
    name))

(defun office-reader-org-export--xlsx-tables (&optional subtreep visible-only ext-plist)
  "Table blocks of the current Org buffer."
  (office-reader-org-export--with-tree
   (lambda (tree info)
     (org-element-map tree 'table
       (lambda (table) (office-reader-org-export--table-block table info))
       info))
   subtreep visible-only ext-plist))

(defun office-reader-org-export--grid (doc id &rest params)
  "Run grid command ID with PARAMS (a plist) on DOC."
  (condition-case err
      (office-reader-grid-dyn-execute
       doc id (and params (apply #'office-reader-org-export--json params)))
    (rust-error (office-reader-org-export--error "%s failed: %s" id (error-message-string err)))))

(defun office-reader-org-export--xlsx-write-table (doc table name first)
  "Write TABLE to a sheet NAME of DOC; the first table renames the existing sheet."
  (let* ((rows (plist-get table :rows))
         (columns (apply #'max 1 (mapcar #'length rows)))
         (formulas (office-reader-org-export--xlsx-formulas
                    (if-let* ((formula (plist-get (plist-get table :attrs) :formula)))
                        (plist-put (copy-sequence table) :tblfm
                                   (append (plist-get table :tblfm)
                                           (list (org-strip-quotes (format "%s" formula)))))
                      table)))
         (last (format "%s%d" (office-reader-org-export--xlsx-column columns) (length rows)))
         (header (and (plist-get table :header) (plist-get table :first-rule))))
    (if first
        (office-reader-org-export--grid doc "sheet.rename" :name name)
      (office-reader-org-export--grid doc "home.insertSheet" :name name))
    (office-reader-org-export--grid
     doc "range.setValues" :range "A1"
     :values (vconcat
              (cl-loop for row in rows for r from 1
                       collect (vconcat
                                (cl-loop for c from 1 to columns
                                         for cell = (nth (1- c) row)
                                         collect (or (gethash (cons r c) formulas)
                                                     (office-reader-org-export--xlsx-value
                                                      (if cell (office-reader-org-export--runs-text
                                                                (plist-get cell :runs))
                                                        ""))))))))
    (when header
      (office-reader-org-export--grid
       doc "home.bold" :range (format "A1:%s%d" (office-reader-org-export--xlsx-column columns) header)))
    (when-let* ((chart (plist-get (plist-get table :attrs) :chart)))
      (office-reader-org-export--grid doc "insert.chart" :range (concat "A1:" last)
                                      :type (format "%s" chart)))
    (office-reader-org-export--xlsx-table-controls doc table name)))

(defun office-reader-org-export--to-xlsx (file subtreep visible-only ext-plist)
  "Write the Org tables of the current buffer to FILE, one sheet each."
  (office-reader-require-module 'grid)
  (let ((tables (office-reader-org-export--xlsx-tables subtreep visible-only ext-plist))
        (doc (office-reader-grid-dyn-new))
        (taken nil) (names nil) (number 0))
    (unless tables
      (office-reader-org-export--error "no table to export; an XLSX holds one sheet per Org table"))
    (dolist (table tables)
      (setq number (1+ number))
      (let ((name (office-reader-org-export--xlsx-sheet-name table number taken)))
        (push (downcase name) taken)
        (push name names)
        (office-reader-org-export--xlsx-write-table doc table name (= number 1))))
    (office-reader-org-export--grid doc "sheet.activate" :sheet 0)
    (office-reader-org-export--write-grid doc file (nreverse names))))

;;;; EPUB

(defconst office-reader-org-export--epub-css
  "body { font-family: serif; line-height: 1.5; margin: 1em; }
h1, h2, h3, h4, h5, h6 { font-family: sans-serif; line-height: 1.2; }
pre, code { font-family: monospace; }
pre { white-space: pre-wrap; padding: 0.5em; background: #f4f4f4; }
blockquote { margin: 1em 2em; font-style: italic; }
table { border-collapse: collapse; margin: 1em 0; }
th, td { border: 1px solid #888; padding: 0.2em 0.6em; }
caption, figcaption { font-style: italic; margin: 0.3em 0; }
figure { margin: 1em 0; text-align: center; }
img { max-width: 100%; }
.titlepage { text-align: center; margin-top: 30%; }
.footnotes { font-size: 0.9em; margin-top: 2em; }
"
  "Style sheet of an exported EPUB.")

(defun office-reader-org-export--epub-image-href (file)
  "Chapter-relative href of the picture FILE, unique among the pictures so far."
  (let* ((base (file-name-nondirectory file))
         (name base) (n 1))
    (while (rassoc (concat "../images/" name) office-reader-org-export--images)
      (setq n (1+ n)
            name (format "%s-%d.%s" (file-name-sans-extension base) n (file-name-extension base))))
    (concat "../images/" name)))

(defun office-reader-org-export--epub-title-page (info)
  "HTML of the title page of the export INFO, or nothing without a title."
  (let ((title (office-reader-org-export--title info))
        (author (let ((a (plist-get info :author))) (and a (office-reader-org-export--plain a))))
        (date (let ((d (org-export-get-date info))) (and d (office-reader-org-export--plain d)))))
    (if (not (and title (plist-get info :with-title)))
        ""
      (format "<div class=\"titlepage\">\n<h1 class=\"title\">%s</h1>\n%s%s</div>\n"
              (org-html-encode-plain-text title)
              (if (and author (not (string-empty-p author)))
                  (format "<p class=\"author\">%s</p>\n" (org-html-encode-plain-text author)) "")
              (if (and date (not (string-empty-p date)))
                  (format "<p class=\"date\">%s</p>\n" (org-html-encode-plain-text date)) "")))))

(defun office-reader-org-export--epub-nav-entries (info front)
  "Navigation entries (LEVEL LABEL ID CHAPTER) of the headlines of INFO.
CHAPTER is the 0-based chapter index; FRONT is non-nil when chapter 0 is the
front matter ahead of the first top-level headline."
  (let ((top 0))
    (org-element-map (plist-get info :parse-tree) 'headline
      (lambda (headline)
        (unless (org-export-low-level-p headline info)
          (let ((level (org-export-get-relative-level headline info)))
            (when (= level 1) (cl-incf top))
            (list level
                  (office-reader-org-export--plain (org-element-property :title headline))
                  (org-export-get-reference headline info)
                  (if front top (1- top))))))
      info)))

(defun office-reader-org-export--epub-nav-list (entries)
  "The nested <ol> of the navigation ENTRIES (LEVEL LABEL ID CHAPTER)."
  (let ((entries entries))
    (cl-labels
        ((items (level)
           (let (out)
             (while (and entries (>= (car (car entries)) level))
               (pcase-let ((`(,l ,label ,id ,chapter) (pop entries)))
                 (ignore l)
                 (let ((children (and entries (> (car (car entries)) level)
                                      (items (1+ level)))))
                   (push (format "<li><a href=\"text/chapter-%d.xhtml%s\">%s</a>%s</li>"
                                 (1+ chapter) (if id (concat "#" id) "") (org-html-encode-plain-text label)
                                 (if children (concat "\n" children "\n") ""))
                         out))))
             (and out (concat "<ol>\n" (mapconcat #'identity (nreverse out) "\n") "\n</ol>")))))
      (or (items 1) "<ol></ol>"))))

(defun office-reader-org-export--epub-split (html)
  "Chapter bodies of HTML: the text before the first top-level heading, then one per heading."
  (let* ((parts (split-string html "<!--ORX-CHAPTER-->"))
         (front (car parts)))
    (cons (and (not (string-empty-p (string-trim (replace-regexp-in-string "<[^>]*>" "" front))))
               front)
          (cdr parts))))

(defun office-reader-org-export--epub-chapter (title body language footnotes)
  "A complete XHTML document titled TITLE holding BODY and the FOOTNOTES it refers to."
  (let ((notes (cl-loop for (number . html) in (sort (copy-sequence footnotes)
                                                     (lambda (a b) (< (car a) (car b))))
                        when (string-match-p (format "href=\"#fn\\.%d\"" number) body)
                        collect (format "<div class=\"footdef\" id=\"fn.%d\"><sup><a href=\"#fnr.%d\">%d</a></sup> %s</div>"
                                        number number number html))))
    (format "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" lang=\"%s\" xml:lang=\"%s\">\n<head><meta charset=\"utf-8\"/><title>%s</title><link rel=\"stylesheet\" type=\"text/css\" href=\"../style.css\"/></head>\n<body>\n%s%s</body>\n</html>\n"
            language language (org-html-encode-plain-text title) body
            (if notes (format "<div class=\"footnotes\"><hr/>\n%s\n</div>\n" (mapconcat #'identity notes "\n")) ""))))

(defun office-reader-org-export--epub-relink (bodies)
  "BODIES (chapter HTML strings) with in-document links across chapters pointing at the chapter file."
  (let ((owner (make-hash-table :test #'equal)))
    (cl-loop for body in bodies for index from 1
             do (let ((start 0))
                  (while (string-match "\\bid=\"\\([^\"]+\\)\"" body start)
                    (puthash (match-string 1 body) index owner)
                    (setq start (match-end 0)))))
    (cl-loop for body in bodies for index from 1
             collect (replace-regexp-in-string
                      "href=\"#\\([^\"]+\\)\""
                      (lambda (match)
                        (let* ((id (progn (string-match "href=\"#\\([^\"]+\\)\"" match) (match-string 1 match)))
                               (chapter (gethash id owner)))
                          (if (and chapter (/= chapter index))
                              (format "href=\"chapter-%d.xhtml#%s\"" chapter id)
                            match)))
                      body t t))))

(defun office-reader-org-export--epub-picture (file)
  "Bytes of the picture FILE as a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (buffer-string)))

(defun office-reader-org-export--epub-ncx-map (entries)
  "The NCX navPoints of the navigation ENTRIES (LEVEL LABEL ID CHAPTER), in document order."
  (cl-loop for (_level label id chapter) in entries for n from 1
           concat (format "<navPoint id=\"nav-%d\" playOrder=\"%d\"><navLabel><text>%s</text></navLabel><content src=\"text/chapter-%d.xhtml%s\"/></navPoint>\n"
                          n n (org-html-encode-plain-text label) (1+ chapter)
                          (if id (concat "#" id) ""))))

(defun office-reader-org-export--epub2-chapter (xhtml)
  "XHTML (an EPUB 3 chapter) as an EPUB 2 chapter: XHTML 1.1 document type, no EPUB 3 attributes."
  (let* ((xhtml (replace-regexp-in-string "<!DOCTYPE html>"
                                          "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.1//EN\" \"http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd\">"
                                          xhtml t t))
         (xhtml (replace-regexp-in-string " xmlns:epub=\"[^\"]*\"" "" xhtml t t))
         (xhtml (replace-regexp-in-string " epub:type=\"[^\"]*\"" "" xhtml t t)))
    (replace-regexp-in-string "<meta charset=\"utf-8\"/>"
                              "<meta http-equiv=\"Content-Type\" content=\"application/xhtml+xml; charset=utf-8\"/>"
                              xhtml t t)))

(defun office-reader-org-export--epub-cover-body (file)
  "Body HTML of the cover page showing the picture FILE; the picture is stored with the book."
  (let ((href (concat "../images/cover." (file-name-extension file))))
    (push (cons file href) office-reader-org-export--images)
    (format "<div class=\"cover\"><img src=\"%s\" alt=\"Cover\"/></div>\n" href)))

(defun office-reader-org-export--to-epub (file subtreep visible-only ext-plist)
  "Write the current Org buffer to FILE as an EPUB with a chapter per top-level headline."
  (office-reader-require-module 'epub)
  (let* ((version (office-reader-org-export--epub-version))
         (office-reader-org-export--markers nil)
         (office-reader-org-export--target 'epub)
         (office-reader-org-export--images nil)
         (office-reader-org-export--footnote-html nil)
         (html (office-reader-org-export--html subtreep visible-only ext-plist))
         (info office-reader-org-export--info)
         (split (office-reader-org-export--epub-split html))
         (front (car split))
         (bodies (office-reader-org-export--epub-relink (delq nil (cons front (cdr split)))))
         (title (or (office-reader-org-export--title info) "Untitled"))
         (language (or (office-reader-org-export--control "LANGUAGE" 'epub)
                       (let ((l (plist-get info :language))) (if (and l (not (string-empty-p l))) l "en"))))
         (author (let ((a (plist-get info :author))) (and a (office-reader-org-export--plain a))))
         (cover (when-let* ((name (office-reader-org-export--control "COVER" 'epub)))
                  (office-reader-org-export--existing-file name "EPUB cover")))
         (entries (append (and front (list (list 1 title nil 0)))
                          (office-reader-org-export--epub-nav-entries info front)))
         (top-titles (cl-loop for e in (if front (cdr entries) entries)
                              when (= (car e) 1) collect (nth 1 e)))
         (chapters
          (cl-loop for body in (if cover (cons (office-reader-org-export--epub-cover-body cover) bodies) bodies)
                   for index from 0
                   collect (let* ((n (if cover (1- index) index))
                                  (xhtml (office-reader-org-export--epub-chapter
                                          (cond ((< n 0) "Cover")
                                                (t (or (nth (if front (1- n) n) top-titles) title)))
                                          body language office-reader-org-export--footnote-html)))
                             (if (equal version "2.0")
                                 (office-reader-org-export--epub2-chapter xhtml)
                               xhtml))))
         (entries (if cover
                      (cons (list 1 "Cover" nil 0)
                            (mapcar (lambda (e) (append (cl-subseq e 0 3) (list (1+ (nth 3 e))))) entries))
                    entries))
         (book (condition-case err
                   (office-reader-epub-dyn-new
                    title language (format "urn:uuid:%s" (org-id-uuid))
                    (and author (not (string-empty-p author)) (list author))
                    chapters (if (equal version "2.0")
                                 (office-reader-org-export--epub-ncx-map entries)
                               (office-reader-org-export--epub-nav-list entries))
                    office-reader-org-export--epub-css version)
                 (rust-error (office-reader-org-export--error "cannot build the EPUB: %s"
                                                              (error-message-string err))))))
    (dolist (image (reverse office-reader-org-export--images))
      (office-reader-epub-dyn-add-resource
       book (concat "EPUB/" (substring (cdr image) 3))
       (office-reader-org-export--image-media-type (car image))
       (office-reader-org-export--epub-picture (car image)) nil))
    (let ((errors (cl-remove-if-not (lambda (f) (eq (plist-get f :severity) 'error))
                                    (office-reader-epub-dyn-validate book))))
      (when errors
        (office-reader-org-export--error "the EPUB does not validate: %s %s"
                                         (plist-get (car errors) :file) (plist-get (car errors) :message))))
    (condition-case err
        (office-reader-epub-dyn-save book file)
      (rust-error (office-reader-org-export--save-error file err)))
    (list file)))

;;;; HWPX and HWP

(defvar office-reader-org-export--hwp-ops nil
  "Edits to apply once the text is typed, newest first: (KIND PARAGRAPH OFFSET . DATA).")

(defvar office-reader-org-export--hwp-fresh t
  "Non-nil while the caret is in an empty paragraph nothing has used yet.")

(defun office-reader-org-export--hwp-edit (doc command &rest props)
  "Run the caret or edit COMMAND with PROPS on DOC."
  (condition-case err
      (office-reader-hwp-dyn-edit-command
       doc (json-serialize (append (list :command command) props) :false-object :false))
    (rust-error (office-reader-org-export--error "%s failed: %s" command (error-message-string err)))))

(defun office-reader-org-export--hwp-exec (doc id &rest params)
  "Run catalog command ID with PARAMS on DOC."
  (condition-case err
      (office-reader-hwp-dyn-execute doc id (and params (apply #'office-reader-org-export--json params)))
    (rust-error (office-reader-org-export--error "%s failed: %s" id (error-message-string err)))))

(defun office-reader-org-export--hwp-position (doc)
  "Caret position of DOC as a plist."
  (json-parse-string (office-reader-hwp-dyn-query doc "caret") :object-type 'plist :array-type 'array))

(defun office-reader-org-export--hwp-caret (doc paragraph offset)
  "Put the caret of DOC at OFFSET of body PARAGRAPH."
  (office-reader-org-export--hwp-edit
   doc "setCaret" :position (list :section 0 :paragraph paragraph :scalarOffset offset :cellPath [])))

(defun office-reader-org-export--hwp-begin (doc)
  "Move to a new empty paragraph unless the caret is in one; return its index."
  (unless office-reader-org-export--hwp-fresh
    (office-reader-org-export--hwp-edit doc "splitParagraph"))
  (setq office-reader-org-export--hwp-fresh nil)
  (plist-get (office-reader-org-export--hwp-position doc) :paragraph))

(defun office-reader-org-export--hwp-op (kind paragraph offset &rest data)
  "Record the edit KIND at OFFSET of PARAGRAPH."
  (push (cons kind (cons paragraph (cons offset data))) office-reader-org-export--hwp-ops))

(defconst office-reader-org-export--hwp-greek
  '("alpha" "beta" "gamma" "delta" "epsilon" "zeta" "eta" "theta" "iota" "kappa" "lambda" "mu"
    "nu" "xi" "pi" "rho" "sigma" "tau" "upsilon" "phi" "chi" "psi" "omega"
    "Gamma" "Delta" "Theta" "Lambda" "Xi" "Pi" "Sigma" "Phi" "Psi" "Omega")
  "LaTeX Greek letter names the HWP equation editor spells the same.")

(defun office-reader-org-export--hwp-equation (latex)
  "HWP equation-editor script for the LaTeX math LATEX."
  (let ((script latex))
    (dolist (pair '(("\\\\left" . "") ("\\\\right" . "") ("\\\\cdot" . "cdot") ("\\\\times" . "times")
                    ("\\\\leq" . "<=") ("\\\\geq" . ">=") ("\\\\neq" . "!=") ("\\\\infty" . "inf")
                    ("\\\\sum" . "sum") ("\\\\int" . "int") ("\\\\pm" . "+-")))
      (setq script (replace-regexp-in-string (car pair) (cdr pair) script t t)))
    (while (string-match "\\\\frac{\\([^{}]*\\)}{\\([^{}]*\\)}" script)
      (setq script (replace-match "{\\1} over {\\2}" t nil script)))
    (setq script (replace-regexp-in-string "\\\\sqrt{\\([^{}]*\\)}" "sqrt {\\1}" script))
    (setq script (replace-regexp-in-string
                  (concat "\\\\\\(" (regexp-opt office-reader-org-export--hwp-greek) "\\)\\b") "\\1" script))
    (string-trim (replace-regexp-in-string "\\\\[a-zA-Z]+" "" script))))

(defun office-reader-org-export--hwp-write-runs (doc runs prefix)
  "Type PREFIX and RUNS into new paragraphs of DOC; record the edits their marks need.
The engine cannot put the caret back into a paragraph that holds a note
mark, so a paragraph continues in a new one after each footnote.
Return the pictures RUNS refer to."
  (let ((paragraph (office-reader-org-export--hwp-begin doc))
        (text prefix) (offset (length prefix)) (split nil) pictures)
    (cl-flet ((flush ()
                (unless (string-empty-p text)
                  (office-reader-hwp-dyn-insert-text doc text))
                (setq text "")))
      (dolist (run runs)
        (let ((string (car run)) (props (cdr run)))
          (when-let* ((file (plist-get props :image)))
            (push file pictures))
          (when-let* ((note (plist-get props :footnote)))
            (flush)
            (office-reader-org-export--hwp-op 'footnote paragraph offset note)
            (setq split t))
          (unless (string-empty-p string)
            (when split
              (office-reader-org-export--hwp-edit doc "splitParagraph")
              (setq paragraph (plist-get (office-reader-org-export--hwp-position doc) :paragraph)
                    offset 0 split nil
                    string (string-trim-left string)))
            (let ((length (length string)))
              (cl-loop for (key command) in '((:bold "format:bold") (:italic "format:italic")
                                              (:underline "format:underline") (:strike "format:strikethrough")
                                              (:sub "format:subscript") (:sup "format:superscript"))
                       when (plist-get props key)
                       do (office-reader-org-export--hwp-op 'format paragraph offset length command))
              (when-let* ((uri (plist-get props :link)))
                (office-reader-org-export--hwp-op 'link paragraph offset length uri))
              (setq text (concat text string) offset (+ offset length))))))
      (setq text (string-trim-right text))
      (flush))
    (nreverse pictures)))

(defun office-reader-org-export--hwp-picture (doc file)
  "Insert the picture FILE as a paragraph of its own."
  (office-reader-org-export--image-media-type file)
  (office-reader-org-export--hwp-begin doc)
  (office-reader-org-export--hwp-exec doc "insert:image" :path file)
  (office-reader-org-export--hwp-edit doc "documentEnd")
  (setq office-reader-org-export--hwp-fresh t))

(defun office-reader-org-export--hwp-text (doc text &optional style)
  "Type TEXT as a paragraph of DOC; STYLE is a symbol for an op after typing."
  (let ((paragraph (office-reader-org-export--hwp-begin doc)))
    (unless (string-empty-p text)
      (office-reader-hwp-dyn-insert-text doc text))
    (when style
      (office-reader-org-export--hwp-op style paragraph 0 (length text)))
    paragraph))

(defun office-reader-org-export--hwp-label (language label)
  "Caption word for LABEL (\"Table\", \"Figure\", \"Listing\") in LANGUAGE."
  (if (equal language "ko")
      (pcase label ("Table" "표") ("Figure" "그림") (_ "목록"))
    label))

(defun office-reader-org-export--hwp-table (doc block)
  "Create BLOCK, a table, at the end of DOC and fill its cells."
  (let* ((rows (let ((grid (office-reader-org-export--span-grid
                            (plist-get block :rows) (plist-get (plist-get block :attrs) :span))))
                 (cl-loop for row in grid
                          collect (cl-loop for cell in row
                                           collect (and cell (car cell))))))
         (columns (apply #'max 1 (mapcar #'length rows)))
         (header (and (plist-get block :header) (plist-get block :first-rule))))
    (office-reader-org-export--hwp-begin doc)
    (office-reader-org-export--hwp-exec doc "table:create" :rows (length rows) :columns columns)
    (cl-loop for row in rows for r from 1
             do (cl-loop for c from 1 to columns
                         for cell = (nth (1- c) row)
                         for text = (and cell (office-reader-org-export--runs-text (plist-get cell :runs)))
                         do (when (and text (not (string-empty-p text)))
                              (office-reader-hwp-dyn-insert-text doc text)
                              (when (and header (<= r header))
                                (office-reader-org-export--hwp-edit doc "selectParagraph")
                                (office-reader-org-export--hwp-exec doc "format:bold")
                                (office-reader-org-export--hwp-edit doc "end"))
                              (pcase (plist-get cell :align)
                                ('right (office-reader-org-export--hwp-exec doc "format:align-right"))
                                ('center (office-reader-org-export--hwp-exec doc "format:align-center"))))
                         (unless (and (= r (length rows)) (= c columns))
                           (office-reader-org-export--hwp-edit doc "navigateTableCell" :direction "next"))))
    (office-reader-org-export--hwp-edit doc "documentEnd")
    (setq office-reader-org-export--hwp-fresh t)))

(defun office-reader-org-export--hwp-blocks (doc blocks language counters)
  "Write BLOCKS into DOC; COUNTERS is a hash of caption numbers per label."
  (cl-flet ((caption (label text)
              (when text
                (let ((n (puthash label (1+ (gethash label counters 0)) counters)))
                  (office-reader-org-export--hwp-text
                   doc (format "%s %d: %s" (office-reader-org-export--hwp-label language label) n text))))))
    (dolist (block blocks)
      (pcase (plist-get block :type)
        ('heading
         (let ((level (min 9 (plist-get block :level))))
           (when (cdr (assoc "HWP_PAGE_BREAK_BEFORE" (plist-get block :props)))
             (office-reader-org-export--hwp-begin doc)
             (office-reader-org-export--hwp-exec doc "page:break")
             (setq office-reader-org-export--hwp-fresh t))
           (let ((paragraph (office-reader-org-export--hwp-text
                             doc (concat (and (plist-get block :todo) (concat (plist-get block :todo) " "))
                                         (office-reader-org-export--runs-text (plist-get block :runs))))))
             (office-reader-org-export--hwp-op
              'style paragraph 0
              (office-reader-org-export--hwp-style-id (cdr (assoc "HWP_STYLE" (plist-get block :props)))
                                                      (1+ level))))))
        ('paragraph
         (let ((attrs (plist-get block :attrs))
               (before (plist-get (office-reader-org-export--hwp-position doc) :paragraph)))
           (dolist (file (office-reader-org-export--hwp-write-runs doc (plist-get block :runs) ""))
             (office-reader-org-export--hwp-picture doc file))
           (when attrs
             (office-reader-org-export--hwp-paragraph-attributes
              doc attrs (if office-reader-org-export--hwp-fresh before
                          (plist-get (office-reader-org-export--hwp-position doc) :paragraph))))))
        ('list (office-reader-org-export--hwp-list doc block 0))
        ('table
         (caption "Table" (plist-get block :caption))
         (office-reader-org-export--hwp-table doc block))
        ('image
         (office-reader-org-export--hwp-picture doc (plist-get block :file))
         (caption "Figure" (plist-get block :caption)))
        ('code
         (caption "Listing" (plist-get block :caption))
         (dolist (line (split-string (plist-get block :text) "\n"))
           (office-reader-org-export--hwp-text doc line)))
        ('quote
         (office-reader-org-export--hwp-blocks
          doc (plist-get block :blocks) language counters)
         (let ((last (plist-get (office-reader-org-export--hwp-position doc) :paragraph)))
           (office-reader-org-export--hwp-op 'italic last 0 0)))
        ('math
         (office-reader-org-export--hwp-begin doc)
         (office-reader-org-export--hwp-exec
          doc "insert:equation" :script (office-reader-org-export--hwp-equation (plist-get block :latex)))
         (office-reader-org-export--hwp-edit doc "documentEnd")
         (setq office-reader-org-export--hwp-fresh t))
        ('rule (office-reader-org-export--hwp-text doc (make-string 24 ?─)))
        ('pagebreak
         (office-reader-org-export--hwp-begin doc)
         (office-reader-org-export--hwp-exec doc "page:break")
         (setq office-reader-org-export--hwp-fresh t))
        (_ nil)))))

(defun office-reader-org-export--hwp-list (doc block depth)
  "Write the list BLOCK into DOC, DEPTH levels deep, with typed markers."
  (let ((n 0))
    (dolist (item (plist-get block :items))
      (cl-incf n)
      (let* ((blocks (plist-get item :blocks))
             (lead (and (eq (plist-get (car blocks) :type) 'paragraph) (car blocks)))
             (term (plist-get item :term))
             (marker (concat (make-string (* 2 depth) ?\s)
                             (cond ((plist-get block :descriptive) "")
                                   ((plist-get block :ordered) (format "%d. " n))
                                   (t "• ")))))
        (let* ((runs (append (and term (append (mapcar (lambda (r) (cons (car r) (plist-put (copy-sequence (cdr r)) :bold t))) term)
                                               (list (cons ": " nil))))
                             (and lead (plist-get lead :runs))))
               (pictures (office-reader-org-export--hwp-write-runs doc runs marker)))
          (dolist (file pictures) (office-reader-org-export--hwp-picture doc file)))
        (dolist (rest (if lead (cdr blocks) blocks))
          (if (eq (plist-get rest :type) 'list)
              (office-reader-org-export--hwp-list doc rest (1+ depth))
            (office-reader-org-export--hwp-blocks doc (list rest) nil (make-hash-table :test #'equal))))))))

(defun office-reader-org-export--hwp-style-id (property default)
  "The HWP style id of the :HWP_STYLE: PROPERTY (a number), or DEFAULT without one."
  (cond ((null property) default)
        ((string-match-p "\\`[0-9]+\\'" property) (string-to-number property))
        (t (office-reader-org-export--error
            ":HWP_STYLE: needs the style id (a number) of the template's style, got `%s'" property))))

(defun office-reader-org-export--hwp-paragraph-attributes (doc attrs paragraph)
  "Record the ATTRS (:align :style) of the PARAGRAPH of DOC."
  (ignore doc)
  (when-let* ((style (plist-get attrs :style)))
    (office-reader-org-export--hwp-op
     'style paragraph 0 (office-reader-org-export--hwp-style-id (format "%s" (org-strip-quotes style)) nil)))
  (when-let* ((align (plist-get attrs :align)))
    (office-reader-org-export--hwp-op
     'align paragraph 0
     (pcase (org-strip-quotes (format "%s" align))
       ("left" "format:align-left") ("center" "format:align-center") ("right" "format:align-right")
       ("justify" "format:align-justify")
       (other (office-reader-org-export--error "paragraph :align %s is not left, center, right or justify" other))))))

(defun office-reader-org-export--hwp-apply (doc op)
  "Apply the recorded edit OP to DOC."
  (pcase-let ((`(,kind ,paragraph ,offset . ,data) op))
    (pcase kind
      ('style
       (office-reader-org-export--hwp-caret doc paragraph 0)
       (office-reader-org-export--hwp-exec doc "format:apply-style" :style_id (car data)))
      ('center
       (office-reader-org-export--hwp-caret doc paragraph 0)
       (office-reader-org-export--hwp-exec doc "format:align-center"))
      ('align
       (office-reader-org-export--hwp-caret doc paragraph 0)
       (office-reader-org-export--hwp-exec doc (car data)))
      ((or 'italic 'title)
       (office-reader-org-export--hwp-caret doc paragraph 0)
       (office-reader-org-export--hwp-edit doc "selectParagraph")
       (office-reader-org-export--hwp-exec doc (if (eq kind 'italic) "format:italic" "format:bold"))
       (when (eq kind 'title)
         (dotimes (_ 6) (office-reader-org-export--hwp-exec doc "format:font-size-increase"))))
      ('format
       (office-reader-org-export--hwp-select doc paragraph offset (car data))
       (office-reader-org-export--hwp-exec doc (cadr data)))
      ('link
       (office-reader-org-export--hwp-select doc paragraph offset (car data))
       (office-reader-org-export--hwp-exec doc "insert:hyperlink" :uri (cadr data)))
      ('footnote
       (office-reader-org-export--hwp-caret doc paragraph offset)
       (office-reader-org-export--hwp-exec doc "insert:footnote" :text (car data))))))

(defun office-reader-org-export--hwp-select (doc paragraph offset length)
  "Select LENGTH characters of PARAGRAPH from OFFSET."
  (office-reader-org-export--hwp-caret doc paragraph offset)
  (dotimes (_ length)
    (office-reader-org-export--hwp-edit doc "moveRight" :extendSelection t)))

(defun office-reader-org-export--hwp-apply-all (doc)
  "Apply the recorded edits, note marks last: a paragraph with a note mark cannot be revisited."
  (let ((ops (reverse office-reader-org-export--hwp-ops)))
    (dolist (op (cl-remove 'footnote ops :key #'car)) (office-reader-org-export--hwp-apply doc op))
    (dolist (op (cl-remove-if-not (lambda (op) (eq (car op) 'footnote)) ops))
      (office-reader-org-export--hwp-apply doc op))))

(defun office-reader-org-export--to-hwp (_format file subtreep visible-only ext-plist)
  "Write the current Org buffer to FILE as the HWP target being exported says."
  (office-reader-require-module 'hwp)
  (let* ((document (office-reader-org-export--read-document subtreep visible-only ext-plist))
         (info (plist-get document :info))
         (template (plist-get info :hwp-template))
         (scratch (make-temp-file "office-reader-org" nil ".hwpx"))
         (office-reader-org-export--hwp-ops nil)
         (office-reader-org-export--hwp-fresh t)
         (counters (make-hash-table :test #'equal))
         (language (plist-get document :language)))
    (unwind-protect
        (let ((doc (if template
                       (office-reader-hwp-dyn-open
                        (office-reader-org-export--existing-file template "HWP template") nil)
                     (office-reader-hwp-dyn-write-blank scratch)
                     (office-reader-hwp-dyn-open scratch nil))))
          (when template
            (office-reader-org-export--hwp-edit doc "documentStart")
            (office-reader-org-export--hwp-exec doc "edit:select-all")
            (office-reader-org-export--hwp-exec doc "edit:delete"))
          (office-reader-org-export--apply-hwp-page-controls doc)
          (when-let* ((title (plist-get document :title)))
            (let ((paragraph (office-reader-org-export--hwp-text doc title)))
              (office-reader-org-export--hwp-op 'title paragraph 0 0)
              (office-reader-org-export--hwp-op 'center paragraph 0 0))
            (dolist (line (delq nil (list (plist-get document :author) (plist-get document :date))))
              (office-reader-org-export--hwp-op
               'center (office-reader-org-export--hwp-text doc line) 0 0)))
          (office-reader-org-export--hwp-blocks doc (plist-get document :blocks) language counters)
          (office-reader-org-export--hwp-apply-all doc)
          (office-reader-org-export--apply-hwp-font-controls doc)
          (office-reader-org-export--write-hwp doc file))
      (delete-file scratch))))

;;;; Weavon export targets

(defun office-reader-org-export--to-weavon (format file subtreep _visible-only _ext-plist)
  "Write the current Org buffer (or subtree when SUBTREEP) to FILE via Weavon."
  (require 'office-reader-weavon)
  (let* ((target (office-reader-org-export--target format))
         (writer (or (nth 4 target) (symbol-name format)))
         (org-text (if subtreep
                       (save-excursion
                         (org-back-to-heading t)
                         (let ((beg (point))
                               (end (save-excursion (org-end-of-subtree t t) (point))))
                           (buffer-substring-no-properties beg end)))
                     (buffer-substring-no-properties (point-min) (point-max)))))
    (list (office-reader-weavon-convert-string-to-file org-text file "org" writer t))))

;;;; Export dispatcher

(defun office-reader-org-export--menu-function (format open)
  "A function for the export dispatcher that exports to FORMAT, and opens the file when OPEN."
  (lambda (_async subtreep visible-only _body-only &optional ext-plist)
    (let ((file nil))
      (office-reader-org-export-to-file-async
       format subtreep visible-only ext-plist
       (lambda (main)
         (setq file main)
         (when open (org-open-file main))))
      file)))

(defun office-reader-org-export--choose-function (open)
  "A dispatcher function that asks for any export target, and opens the file when OPEN."
  (lambda (async subtreep visible-only body-only &optional ext-plist)
    (funcall (office-reader-org-export--menu-function
              (intern (completing-read
                       "Export to: "
                       (mapcar (lambda (target)
                                 (symbol-name (car target)))
                               office-reader-org-export-targets)
                       nil t))
              open)
             async subtreep visible-only body-only ext-plist)))

(defconst office-reader-org-export--menu
  (append
   (cl-loop for (key format description) in '((?d docx "DOCX") (?p pdf "PDF") (?o odt "ODT")
                                              (?t ott "OTT (ODT template)") (?f fodt "FODT (flat ODT)")
                                              (?r rtf "RTF") (?s pptx "PPTX")
                                              (?x xlsx "XLSX") (?e epub "EPUB") (?h hwpx "HWPX")
                                              (?w hwp "HWP"))
            collect (list key (format "As %s file" description)
                          (office-reader-org-export--menu-function format nil))
            collect (list (upcase key) (format "As %s file and open" description)
                          (office-reader-org-export--menu-function format t)))
   (list (list ?m "More formats..." (office-reader-org-export--choose-function nil))
         (list ?M "More formats... and open" (office-reader-org-export--choose-function t))))
  "Entries of the Office submenu of the export dispatcher.")

(org-export-define-derived-backend 'office 'office-reader-org-export-html
  :menu-entry (list ?O "Export to Office" office-reader-org-export--menu))

;;;; Batch

(defun office-reader-org-export--batch-formats ()
  "Formats to export in batch mode: the leading format names on the command line,
else those of the #+EXPORT_FORMAT: keyword of the current buffer."
  (let (formats)
    (while (and command-line-args-left
                (assq (intern (car command-line-args-left)) office-reader-org-export-formats))
      (push (intern (pop command-line-args-left)) formats))
    (or (nreverse formats)
        (let ((words (cl-loop for (_key . value) in (org-collect-keywords '("EXPORT_FORMAT"))
                              append (split-string (car value) "[ ,]+" t))))
          (dolist (word words)
            (unless (assq (intern word) office-reader-org-export-formats)
              (office-reader-org-export--error "unknown format %s in #+EXPORT_FORMAT:" word)))
          (mapcar #'intern words))
        (when-let* ((value (cadr (assoc "ODT_PREFERRED_OUTPUT_FORMAT"
                                        (org-collect-keywords '("ODT_PREFERRED_OUTPUT_FORMAT"))))))
          (list (office-reader-org-export--parse-odt-format "ODT_PREFERRED_OUTPUT_FORMAT" value)))
        (office-reader-org-export--error
         "no format given; name one or more on the command line or set #+EXPORT_FORMAT: (%s)"
         (mapconcat (lambda (f) (symbol-name (car f))) office-reader-org-export-formats " ")))))

(defun office-reader-org-export-batch ()
  "Export the Org file of the current buffer in batch mode and print the files written.
Use as
  emacs --batch -l office-reader-org-export FILE.org \\
        -f office-reader-org-export-batch [FORMAT...]
FORMAT is one of `office-reader-org-export-formats'; without one the
#+EXPORT_FORMAT: keyword decides.  Any failure ends Emacs with a non-zero status."
  (unless (derived-mode-p 'org-mode)
    (org-mode))
  (condition-case err
      (dolist (format (office-reader-org-export--batch-formats))
        (office-reader-org-export-to-file format)
        (dolist (file office-reader-org-export-last-files)
          (princ (concat file "\n"))))
    (user-error
     (message "%s" (error-message-string err))
     (kill-emacs 1))
    (error
     (message "org-export: %s" (error-message-string err))
     (kill-emacs 1))))

(provide 'office-reader-org-export)
;;; office-reader-org-export.el ends here
