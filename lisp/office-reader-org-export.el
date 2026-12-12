;;; office-reader-org-export.el --- Export Org documents to office formats  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; An Org export backend, `office', that writes DOCX, PDF, PPTX, XLSX, EPUB,
;; HWPX and HWP through the dynamic modules of this package: no pandoc, no
;; LibreOffice.  It continues the editing and saving the modules already do:
;; open a document, edit it, and export the Org source the same way.
;;
;;   C-c C-e O d    to DOCX          C-c C-e O D    to DOCX and open
;;   C-c C-e O p    to PDF           C-c C-e O s    to PPTX
;;   C-c C-e O x    to XLSX          C-c C-e O e    to EPUB
;;   C-c C-e O h    to HWPX          C-c C-e O w    to HWP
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
(require 'subr-x)
(require 'json)
(require 'org)
(require 'org-element)
(require 'ox)
(require 'ox-html)
(require 'office-reader)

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

(defconst office-reader-org-export-formats
  '((docx . "docx") (pdf . "pdf") (pptx . "pptx") (xlsx . "xlsx")
    (epub . "epub") (hwpx . "hwpx") (hwp . "hwp"))
  "Export formats and their file name extensions.")

(defconst office-reader-org-export--modules
  '((docx word) (pdf word) (pptx deck) (xlsx grid) (epub epub) (hwpx hwp) (hwp hwp))
  "Modules each format needs.")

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

(defun office-reader-org-export--plain (data)
  "Plain text of the Org DATA (element, object or list of them)."
  (string-trim
   (mapconcat
    #'identity
    (org-element-map data '(plain-text code verbatim entity latex-fragment line-break)
      (lambda (node)
        (pcase (org-element-type node)
          ('plain-text (substring-no-properties node))
          ((or 'code 'verbatim) (org-element-property :value node))
          ('entity (org-element-property :utf-8 node))
          ('latex-fragment (org-element-property :value node))
          (_ " ")))
      nil nil nil t)
    "")))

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

(defun office-reader-org-export--image-size (file)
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

(org-export-define-backend 'office-reader-org-export-capture
  '((root . (lambda (_tree contents _info) contents)))
  :filters-alist
  '((:filter-parse-tree
     . (lambda (tree _backend info)
         (throw 'office-reader-org-export--captured
                (funcall office-reader-org-export--walker tree info)))))
  :options-alist office-reader-org-export--options)

(defvar office-reader-org-export--walker nil
  "Function (TREE INFO) that `office-reader-org-export--with-tree' calls.")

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
       (format "<h%d id=\"%s\">%s%s%s</h%d>\n" level (org-export-get-reference headline info)
               (if numbers (concat (mapconcat #'number-to-string numbers ".") " ") "")
               (if todo (concat todo " ") "")
               title level)
       contents))))

(defun office-reader-org-export--html-image (link info)
  "HTML for the picture LINK: a token (DOCX) or an <img> (EPUB)."
  (let* ((path (org-element-property :path link))
         (file (office-reader-org-export--existing-file path "image"))
         (parent (org-export-get-parent-element link))
         (attrs (office-reader-org-export--attributes parent (office-reader-org-export--attr-key)))
         (desc (or (org-element-contents link) nil))
         (alt (if desc (office-reader-org-export--plain desc) (file-name-nondirectory file))))
    (office-reader-org-export--image-media-type file)
    (if (eq office-reader-org-export--target 'epub)
        (let ((href (or (cdr (assoc file office-reader-org-export--images))
                        (let ((new (format "../images/%s" (file-name-nondirectory file))))
                          (push (cons file new) office-reader-org-export--images)
                          new))))
          (format "<img src=\"%s\" alt=\"%s\"/>" href (org-html-encode-plain-text alt)))
      (office-reader-org-export--check-attributes
       attrs '(:width :height :scale :rel-width :style :p-style :anchor) "image")
      (office-reader-org-export--marker 'image file attrs alt))))

(defun office-reader-org-export--html-link (link desc info)
  "LINK as HTML; pictures become a post-pass token (DOCX) or an <img> (EPUB)."
  (if (and (equal (org-element-property :type link) "file")
           (org-export-inline-image-p link org-html-inline-image-rules))
      (office-reader-org-export--html-image link info)
    (org-html-link link desc info)))

(defun office-reader-org-export--caption-marker (element label &optional standalone)
  "Token for ELEMENT's caption under LABEL, or nil when it has none."
  (let ((caption (org-export-get-caption element)))
    (when caption
      (office-reader-org-export--marker
       'caption label (office-reader-org-export--plain caption) standalone))))

(defun office-reader-org-export--html-paragraph (paragraph contents info)
  "PARAGRAPH as HTML; a standalone picture carries its caption token."
  (if (org-html-standalone-image-p paragraph info)
      (format "<p>%s%s</p>\n" contents
              (let ((caption (office-reader-org-export--caption-marker paragraph "Figure")))
                (if (and caption (eq office-reader-org-export--target 'docx)) caption "")))
    (org-html-paragraph paragraph contents info)))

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

(defun office-reader-org-export--html-table (table _contents info)
  "TABLE as an HTML grid; the caption becomes a token ahead of it."
  (let* ((attrs (office-reader-org-export--attributes table (office-reader-org-export--attr-key)))
         (span (plist-get attrs :span))
         (caption (and (eq office-reader-org-export--target 'docx)
                       (office-reader-org-export--caption-marker table "Table" t)))
         (grid (office-reader-org-export--table-grid table info span)))
    (office-reader-org-export--check-attributes
     attrs '(:span :style :widths :rel-width :width) "table")
    (concat
     (and caption (format "<p>%s</p>\n" caption))
     "<table border=\"1\">\n"
     (mapconcat
      (lambda (row)
        (concat "<tr>"
                (mapconcat
                 (lambda (cell)
                   (when cell
                     (pcase-let ((`(,text ,align ,header ,colspan ,rowspan) cell))
                       (format "<%s%s%s%s>%s</%s>"
                               (if header "th" "td")
                               (if (> colspan 1) (format " colspan=\"%d\"" colspan) "")
                               (if (> rowspan 1) (format " rowspan=\"%d\"" rowspan) "")
                               (format " align=\"%s\"" align)
                               text (if header "th" "td")))))
                 row "")
                "</tr>\n"))
      grid "")
     "</table>\n")))

(defun office-reader-org-export--toc-keyword (keyword)
  "Token for the #+TOC: KEYWORD."
  (let* ((words (split-string (org-element-property :value keyword)))
         (type (or (car words) "headlines"))
         (depth (cl-find-if (lambda (w) (string-match-p "\\`[0-9]+\\'" w)) words)))
    (when (member "local" words)
      (office-reader-org-export--error "#+TOC: with `local' is not supported"))
    (pcase type
      ("headlines" (format "<p>%s</p>" (office-reader-org-export--marker
                                        'toc (if depth (string-to-number depth) 3))))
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

(defun office-reader-org-export--html-special-block (block contents info)
  "Special BLOCK as HTML; speaker notes belong to slides and are left out."
  (if (equal (upcase (org-element-property :type block)) "NOTES")
      ""
    (org-html-special-block block contents info)))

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

(defun office-reader-org-export--html-template (contents info)
  "The whole HTML document: a title paragraph, then CONTENTS."
  (setq office-reader-org-export--info info)
  (let* ((title (office-reader-org-export--title info))
         (title-html (and title (plist-get info :with-title)
                          (format "<p>%s%s</p>\n"
                                  (office-reader-org-export--marker 'style "Title")
                                  (org-html-encode-plain-text title)))))
    (format "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"/></head><body>\n%s%s</body></html>\n"
            (or (and (eq office-reader-org-export--target 'docx) title-html) "")
            contents)))

(org-export-define-derived-backend 'office-reader-org-export-html 'html
  :translate-alist
  '((headline . office-reader-org-export--html-headline)
    (section . (lambda (_section contents _info) contents))
    (paragraph . office-reader-org-export--html-paragraph)
    (link . office-reader-org-export--html-link)
    (table . office-reader-org-export--html-table)
    (keyword . office-reader-org-export--html-keyword)
    (latex-fragment . office-reader-org-export--html-latex)
    (latex-environment . office-reader-org-export--html-latex)
    (footnote-reference . office-reader-org-export--html-footnote-reference)
    (footnote-definition . (lambda (_d _c _i) ""))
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
    (inner-template . (lambda (contents _info) contents))
    (template . office-reader-org-export--html-template))
  :options-alist office-reader-org-export--options)

(defun office-reader-org-export--html (&optional subtreep visible-only ext-plist)
  "Export the current Org buffer to a complete HTML string for the engines."
  (let ((org-html-htmlize-output-type nil)
        (org-html-doctype "xhtml5")
        (org-html-html5-fancy t)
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
  (let* ((natural (* 0.75 (car (office-reader-org-export--image-size file))))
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
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc "insert.pageBreak"))
      ('footnote
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc "references.footnote" :text (car payload)))
      ('equation
       (office-reader-org-export--word-take doc token)
       (office-reader-org-export--word doc "insert.equation"
                                       :latex (car payload) :display (if (cadr payload) t :false)))
      ('image
       (pcase-let ((`(,file ,attrs ,alt) payload))
         (office-reader-org-export--word-take doc token)
         (office-reader-org-export--word
          doc "insert.picture" :path file :alt alt
          :width (office-reader-org-export--picture-width file attrs))))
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

(defun office-reader-org-export--to-word (format file subtreep visible-only ext-plist)
  "Write the current Org buffer to FILE, a DOCX or PDF per FORMAT."
  (office-reader-require-module 'word)
  (let* ((office-reader-org-export--markers nil)
         (office-reader-org-export--target 'docx)
         (office-reader-org-export--template
          (let ((name (plist-get (org-export-get-environment 'office-reader-org-export-html subtreep ext-plist)
                                 :docx-template)))
            (and name (office-reader-org-export--existing-file name "DOCX template"))))
         (html (office-reader-org-export--html subtreep visible-only ext-plist))
         (doc (office-reader-org-export--word-document html office-reader-org-export--info)))
    (condition-case err
        (office-reader-word-dyn-save doc file)
      (rust-error (office-reader-org-export--error "cannot write %s: %s" file (error-message-string err))))
    (ignore format)
    file))

;;;; Entry points

(defun office-reader-org-export--update-copy ()
  "Run FUNCTION in a copy of the current Org buffer after updating tables and blocks."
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
VISIBLE-ONLY and EXT-PLIST are as for `org-export-to-file'."
  (interactive (list (intern (completing-read "Format: " (mapcar (lambda (f) (symbol-name (car f)))
                                                                 office-reader-org-export-formats)
                                              nil t))))
  (let ((ext (cdr (assq format office-reader-org-export-formats))))
    (unless ext
      (office-reader-org-export--error "unknown format %s (one of %s)" format
                                       (mapconcat (lambda (f) (symbol-name (car f)))
                                                  office-reader-org-export-formats " ")))
    (let* ((file (expand-file-name (org-export-output-file-name (concat "." ext) subtreep)))
           (office-reader-org-export--base-directory default-directory)
           (source (current-buffer))
           (copy (and office-reader-org-export-update-before-export (not subtreep)
                      (office-reader-org-export--update-copy))))
      (unwind-protect
          (with-current-buffer (or copy source)
            (pcase format
              ((or 'docx 'pdf)
               (office-reader-org-export--to-word format file subtreep visible-only ext-plist))
              (_ (office-reader-org-export--error "no exporter for %s" format))))
        (when copy (kill-buffer copy)))
      file)))

(provide 'office-reader-org-export)
;;; office-reader-org-export.el ends here
