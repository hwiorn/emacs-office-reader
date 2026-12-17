;;; office-reader-org-export-targets.el --- Org export targets and their writers  -*- lexical-binding: t; -*-

;; Part of office-reader-org-export.  The target table says which engine builds
;; the document for a target and how that engine writes the file; the writers
;; run the engine's own save and export commands on the finished document.
;;
;; ods and odp are written by this package's own OpenDocument writers
;; (rust/odf-writer through the grid and deck modules), not by the engines.

;;; Code:

(require 'cl-lib)

(declare-function office-reader-org-export--error "office-reader-org-export")
(declare-function office-reader-org-export--word "office-reader-org-export")
(declare-function office-reader-org-export--deck "office-reader-org-export")
(declare-function office-reader-org-export--grid "office-reader-org-export")
(declare-function office-reader-org-export--hwp-exec "office-reader-org-export")
(declare-function office-reader-word-dyn-save "office-reader-word-dyn")
(declare-function office-reader-word-dyn-page-count "office-reader-word-dyn")
(declare-function office-reader-deck-dyn-save "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-count "office-reader-deck-dyn")
(declare-function office-reader-grid-dyn-save "office-reader-grid-dyn")
(declare-function office-reader-hwp-dyn-save "office-reader-hwp-dyn")
(declare-function office-reader-grid-dyn-save-ods "office-reader-grid-dyn")
(declare-function office-reader-deck-dyn-save-odp "office-reader-deck-dyn")
(declare-function office-reader-hwp-dyn-text "office-reader-hwp-dyn")

(defconst office-reader-org-export-targets
  '((docx "docx" word save)
    (docm "docm" word saveas) (dotx "dotx" word saveas) (dotm "dotm" word saveas)
    (odt "odt" word saveas) (ott "ott" word saveas) (fodt "fodt" word saveas)
    (rtf "rtf" word saveas) (html "html" word saveas) (md "md" word saveas)
    (txt "txt" word saveas) (tex "tex" word saveas)
    (xml "xml" word saveas) (wordml2003 "xml" word saveas "wordml2003")
    (pdf "pdf" word save)
    (png "png" word png)
    (pptx "pptx" deck save)
    (ppsx "ppsx" deck export) (potx "potx" deck export)
    (slides-pdf "pdf" deck pdf "slides") (notes-pdf "pdf" deck pdf "notes")
    (handouts-pdf "pdf" deck pdf "handouts")
    (slides-png "png" deck images "png") (slides-jpg "jpg" deck images "jpeg")
    (slides-gif "gif" deck gif)
    (odp "odp" deck odp)
    (outline-md "md" deck export) (outline-rtf "rtf" deck export) (outline-txt "txt" deck export)
    (xlsx "xlsx" grid save)
    (xlsm "xlsm" grid saveas) (xltx "xltx" grid saveas) (xltm "xltm" grid saveas)
    (ods "ods" grid ods)
    (csv "csv" grid text) (tsv "tsv" grid text)
    (xlsx-json "json" grid saveas) (xlsx-html "html" grid saveas) (xlsx-pdf "pdf" grid pdf)
    (epub "epub" epub save "3.0") (epub2 "epub" epub save "2.0") (epub3 "epub" epub save "3.0")
    (hwpx "hwpx" hwp save) (hwp "hwp" hwp save)
    (hwp-pdf "pdf" hwp pdf) (hwp-html "html" hwp html) (hwp-txt "txt" hwp text)
    (gfm "md" weavon weavon "gfm")
    (commonmark "md" weavon weavon "commonmark")
    (llm-markdown "md" weavon weavon "llm-markdown")
    (rst "rst" weavon weavon "rst")
    (typst "typ" weavon weavon "typst")
    (asciidoc "adoc" weavon weavon "asciidoc")
    (djot "dj" weavon weavon "djot")
    (docbook5 "xml" weavon weavon "docbook5")
    (jats "xml" weavon weavon "jats")
    (mediawiki "wiki" weavon weavon "mediawiki")
    (jira "jira" weavon weavon "jira")
    (ipynb "ipynb" weavon weavon "ipynb")
    (revealjs "html" weavon weavon "revealjs")
    (beamer "tex" weavon weavon "beamer")
    (man "1" weavon weavon "man")
    (texinfo "texi" weavon weavon "texinfo")
    (pandoc-json "json" weavon weavon "json"))
  "Export targets: (ID EXTENSION ENGINE WRITER [ARGUMENT]).
ID is what `office-reader-org-export-to-file' and #+EXPORT_FORMAT: name.  The
ENGINE builds the document; the WRITER (see `office-reader-org-export--write')
puts it in a file.  Several targets share an extension (pdf, png, html, txt,
md, rtf); their ids say which engine writes them.")

(defconst office-reader-org-export-formats
  (mapcar (lambda (target) (cons (car target) (nth 1 target))) office-reader-org-export-targets)
  "Export formats and their file name extensions.")

(defconst office-reader-org-export-engines
  '((word word "documents") (deck deck "slides") (grid grid "tables")
    (epub epub "books") (hwp hwp "documents") (weavon weavon "weavon"))
  "Engines of the targets: (ENGINE MODULE WHAT-IT-BUILDS).")

(defvar office-reader-org-export--format nil
  "The id of the target being exported.")

(defvar office-reader-org-export-last-files nil
  "The files the last `office-reader-org-export-to-file' wrote, the main one first.")

(defun office-reader-org-export--target (format)
  "The target entry of FORMAT; signal a user error for an unknown FORMAT."
  (or (assq format office-reader-org-export-targets)
      (office-reader-org-export--error
       "unknown format %s (one of %s)" format
       (mapconcat (lambda (f) (symbol-name (car f))) office-reader-org-export-targets " "))))

(defun office-reader-org-export--engine (format)
  "The engine symbol that builds the documents of FORMAT."
  (nth 2 (office-reader-org-export--target format)))

(defun office-reader-org-export--module (format)
  "The module FORMAT needs."
  (nth 1 (assq (office-reader-org-export--engine format) office-reader-org-export-engines)))

(defun office-reader-org-export--numbered (file n)
  "FILE with -N before its extension."
  (format "%s-%d.%s" (file-name-sans-extension file) n (file-name-extension file)))

(defun office-reader-org-export--save-error (file err)
  "Signal that writing FILE failed with ERR."
  (office-reader-org-export--error "cannot write %s: %s" file (error-message-string err)))

;;;; Writers

(defun office-reader-org-export--write-word (doc file)
  "Write the Word document DOC to FILE as the current target says; return the files."
  (pcase-let ((`(,_ ,_ ,_ ,writer . ,args) (office-reader-org-export--target office-reader-org-export--format)))
    (condition-case err
        (pcase writer
          ('save (office-reader-word-dyn-save doc file) (list file))
          ('saveas
           (apply #'office-reader-org-export--word doc "file.saveAs" :path file :copy t
                  (and args (list :format (car args))))
           (list file))
          ('png
           (cl-loop for page from 1 to (office-reader-word-dyn-page-count doc)
                    for target = (office-reader-org-export--numbered file page)
                    do (office-reader-org-export--word doc "file.exportPng"
                                                       :path target :page page :scale 2.0)
                    collect target))
          (_ (office-reader-org-export--error "no Word writer %s" writer)))
      (rust-error (office-reader-org-export--save-error file err)))))

(defun office-reader-org-export--write-deck (deck file)
  "Write the presentation DECK to FILE as the current target says; return the files."
  (pcase-let ((`(,_ ,_ ,_ ,writer . ,args) (office-reader-org-export--target office-reader-org-export--format)))
    (condition-case err
        (pcase writer
          ('save (office-reader-deck-dyn-save deck file) (list file))
          ('export (office-reader-org-export--deck deck "file.export" :path file) (list file))
          ('odp (office-reader-deck-dyn-save-odp deck file) (list file))
          ('pdf (office-reader-org-export--deck deck "file.export" :path file :format "pdf"
                                                :layout (car args))
                (list file))
          ('images
           (cl-loop for slide from 1 to (office-reader-deck-dyn-slide-count deck)
                    for target = (office-reader-org-export--numbered file slide)
                    do (office-reader-org-export--deck deck "file.export" :path target
                                                       :format (car args) :slide (1- slide) :scale 2.0)
                    collect target))
          ('gif (office-reader-org-export--deck deck "file.export" :path file :format "gif"
                                                :secondsPerSlide 5.0 :loop t :width 960)
                (list file))
          (_ (office-reader-org-export--error "no deck writer %s" writer)))
      (rust-error (office-reader-org-export--save-error file err)))))

(defun office-reader-org-export--sheet-file-name (name)
  "NAME made safe as part of a file name."
  (replace-regexp-in-string "[/\\\\:*?\"<>|[:cntrl:]]+" "_" name))

(defun office-reader-org-export--write-grid (doc file names)
  "Write the workbook DOC, whose sheets are NAMES in order, to FILE; return the files."
  (pcase-let ((`(,_ ,_ ,_ ,writer . ,_) (office-reader-org-export--target office-reader-org-export--format)))
    (condition-case err
        (pcase writer
          ('save (office-reader-grid-dyn-save doc file "xlsx") (list file))
          ('saveas (office-reader-org-export--grid doc "file.saveAs" :path file) (list file))
          ('ods (office-reader-grid-dyn-save-ods doc file) (list file))
          ('pdf (office-reader-org-export--grid doc "file.exportPdf" :path file :sheets "all")
                (list file))
          ('text
           (if (null (cdr names))
               (progn (office-reader-org-export--grid doc "file.saveAs" :path file) (list file))
             (cl-loop for name in names for index from 0
                      for target = (concat (file-name-sans-extension file) "-"
                                           (office-reader-org-export--sheet-file-name name)
                                           "." (file-name-extension file))
                      do (office-reader-org-export--grid doc "sheet.activate" :sheet index)
                      do (office-reader-org-export--grid doc "file.saveAs" :path target)
                      collect target)))
          (_ (office-reader-org-export--error "no grid writer %s" writer)))
      (rust-error (office-reader-org-export--save-error file err)))))

(defun office-reader-org-export--write-hwp (doc file)
  "Write the HWP document DOC to FILE as the current target says; return the files."
  (condition-case err
      (pcase (nth 3 (office-reader-org-export--target office-reader-org-export--format))
        ('save (office-reader-hwp-dyn-save
                doc file (symbol-name office-reader-org-export--format))
               (list file))
        ('pdf (office-reader-org-export--hwp-exec doc "file:print-to-pdf" :path file) (list file))
        ('html (office-reader-org-export--hwp-exec doc "file:export-html" :path file) (list file))
        ('text (let ((coding-system-for-write 'utf-8))
                 (write-region (office-reader-hwp-dyn-text doc) nil file nil 'silent))
               (list file))
        (writer (office-reader-org-export--error "no HWP writer %s" writer)))
    (rust-error (office-reader-org-export--save-error file err))))

(provide 'office-reader-org-export-targets)
;;; office-reader-org-export-targets.el ends here
