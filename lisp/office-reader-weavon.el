;;; office-reader-weavon.el --- Weavon conversion bridge and document importer -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Shared interface to Weavon (https://github.com/weavon/weavon) backed by the
;; embedded Rust dynamic module `office-reader-weavon-dyn' (with automatic
;; fallback to a `weavon' CLI binary on PATH).
;;
;; Used by:
;; - `office-reader-weavon' importer (`office-reader-import-file',
;;   `office-reader-import-to-org', CLI `import', MCP `import_document'):
;;   imports any of Weavon's 56 input formats (Markdown, GFM, Obsidian,
;;   Notion, Confluence, HTML, LaTeX, RST, Typst, AsciiDoc, Djot, DocBook,
;;   JATS, MediaWiki, Jira, IPYNB, RTF, DOCX, ODT, PPTX, XLSX, EPUB, PDF...)
;;   into Org mode (`.org') or any of Weavon's 83 output formats.
;; - `office-reader-to-org': converts live open `office-reader' buffers
;;   (including unsaved edits) to Org mode.
;; - `office-reader-org-export': exports Org documents to Weavon targets
;;   (gfm, commonmark, llm-markdown, rst, typst, asciidoc, djot, docbook5,
;;   jats, mediawiki, jira, ipynb, revealjs, beamer, man, texinfo, pandoc-json).

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'office-reader)

(declare-function office-reader-weavon-dyn-convert-string "office-reader-weavon-dyn")
(declare-function office-reader-weavon-dyn-convert-file "office-reader-weavon-dyn")
(declare-function office-reader-weavon-dyn-convert-file-to-file "office-reader-weavon-dyn")
(declare-function office-reader-weavon-dyn-convert-string-to-file "office-reader-weavon-dyn")
(declare-function office-reader-weavon-dyn-readers "office-reader-weavon-dyn")
(declare-function office-reader-weavon-dyn-writers "office-reader-weavon-dyn")
(declare-function office-reader-weavon-dyn-version "office-reader-weavon-dyn")

(defcustom office-reader-weavon-program "weavon"
  "Fallback `weavon' CLI executable used if `office-reader-weavon-dyn' is unavailable."
  :type 'string
  :group 'office-reader)

(defconst office-reader-weavon--extension-formats
  '(("org" . "org")
    ("md" . "markdown") ("markdown" . "markdown") ("mkd" . "markdown")
    ("rst" . "rst") ("typ" . "typst") ("adoc" . "asciidoc") ("asciidoc" . "asciidoc")
    ("dj" . "djot") ("djot" . "djot")
    ("tex" . "latex") ("latex" . "latex")
    ("html" . "html") ("htm" . "html") ("xhtml" . "html")
    ("docx" . "docx") ("odt" . "odt") ("pptx" . "pptx") ("xlsx" . "xlsx")
    ("rtf" . "rtf") ("epub" . "epub") ("pdf" . "pdf")
    ("csv" . "csv") ("tsv" . "tsv")
    ("ipynb" . "ipynb") ("wiki" . "mediawiki") ("mediawiki" . "mediawiki")
    ("jira" . "jira") ("txt" . "plain") ("json" . "json")
    ("texi" . "texinfo") ("1" . "man") ("man" . "man")
    ("bib" . "bibtex") ("ris" . "ris") ("xml" . "docbook"))
  "Map from lowercase file extension to default Weavon format name.")

(defconst office-reader-weavon--format-extensions
  '(("org" . "org")
    ("markdown" . "md") ("gfm" . "md") ("commonmark" . "md")
    ("commonmark_x" . "md") ("llm-markdown" . "md") ("markdown_strict" . "md")
    ("rst" . "rst") ("typst" . "typ") ("asciidoc" . "adoc") ("asciidoctor" . "adoc")
    ("djot" . "dj") ("latex" . "tex") ("beamer" . "tex")
    ("html" . "html") ("html5" . "html") ("html4" . "html")
    ("revealjs" . "html") ("slidy" . "html") ("dzslides" . "html") ("slideous" . "html")
    ("docx" . "docx") ("odt" . "odt") ("pptx" . "pptx") ("rtf" . "rtf")
    ("epub" . "epub") ("epub2" . "epub") ("epub3" . "epub")
    ("docbook" . "xml") ("docbook4" . "xml") ("docbook5" . "xml")
    ("jats" . "xml") ("tei" . "xml") ("opendocument" . "xml")
    ("mediawiki" . "wiki") ("dokuwiki" . "txt") ("jira" . "jira")
    ("ipynb" . "ipynb") ("man" . "1") ("ms" . "ms") ("texinfo" . "texi")
    ("bibtex" . "bib") ("biblatex" . "bib") ("csljson" . "json")
    ("plain" . "txt") ("json" . "json") ("native" . "native"))
  "Map from Weavon writer format name to default file extension.")

;;;; Backend dispatch (dynamic module primary, CLI fallback)

(defun office-reader-weavon-backend ()
  "Return `module' when `office-reader-weavon-dyn' is available, else `cli'.
Signal a `user-error' if neither is available."
  (cond
   ((or (featurep 'office-reader-weavon-dyn)
        (and (fboundp 'office-reader-module-path) (office-reader-module-path 'weavon)))
    (office-reader-require-module 'weavon)
    'module)
   ((and (stringp office-reader-weavon-program)
         (executable-find office-reader-weavon-program))
    'cli)
   (t
    (user-error
     "office-reader-weavon requires `office-reader-weavon-dyn' (run `make module-weavon') or `weavon' on PATH"))))

(defun office-reader-weavon--cli (args &optional input-string)
  "Run `office-reader-weavon-program' with ARGS and optional INPUT-STRING.
Return stdout as a UTF-8 string or signal an error on non-zero exit."
  (let ((program (executable-find office-reader-weavon-program))
        (stderr-file (make-temp-file "office-reader-weavon-err-")))
    (unwind-protect
        (with-temp-buffer
          (let ((coding-system-for-read 'utf-8-unix)
                (coding-system-for-write 'utf-8-unix)
                status)
            (if input-string
                (progn
                  (insert input-string)
                  (setq status (apply #'call-process-region (point-min) (point-max)
                                      program t (list t stderr-file) nil args)))
              (setq status (apply #'call-process program nil (list t stderr-file) nil args)))
            (unless (and (integerp status) (zerop status))
              (let ((err (with-temp-buffer
                           (insert-file-contents stderr-file)
                           (string-trim (buffer-string)))))
                (error "weavon exited with %s%s" status
                       (if (string-empty-p err) "" (concat ": " err)))))
            (buffer-string)))
      (when (file-exists-p stderr-file)
        (delete-file stderr-file)))))

;;;; Core conversion primitives

(defun office-reader-weavon-version ()
  "Return the Weavon version string."
  (pcase (office-reader-weavon-backend)
    ('module (office-reader-weavon-dyn-version))
    ('cli (string-trim (office-reader-weavon--cli '("--version"))))))

(defun office-reader-weavon-readers ()
  "Return a list of input format names supported by Weavon."
  (pcase (office-reader-weavon-backend)
    ('module
     (json-parse-string (office-reader-weavon-dyn-readers) :array-type 'list))
    ('cli
     (split-string (office-reader-weavon--cli '("--list-input-formats")) "\n" t))))

(defun office-reader-weavon-writers ()
  "Return a list of output format names supported by Weavon."
  (pcase (office-reader-weavon-backend)
    ('module
     (json-parse-string (office-reader-weavon-dyn-writers) :array-type 'list))
    ('cli
     (split-string (office-reader-weavon--cli '("--list-output-formats")) "\n" t))))

(defun office-reader-weavon-convert-string (text from to &optional standalone)
  "Convert UTF-8 string TEXT from format FROM to format TO via Weavon.
When STANDALONE is non-nil, emit standalone document headers/templates."
  (pcase (office-reader-weavon-backend)
    ('module
     (office-reader-weavon-dyn-convert-string text from to (and standalone t)))
    ('cli
     (office-reader-weavon--cli
      (append (list "-f" from "-t" to) (and standalone (list "-s")))
      text))))

(defun office-reader-weavon-convert-file (file &optional from to standalone)
  "Convert FILE from format FROM (nil to auto-detect) to text format TO (default \"org\")."
  (let ((path (expand-file-name file))
        (target (or to "org")))
    (pcase (office-reader-weavon-backend)
      ('module
       (office-reader-weavon-dyn-convert-file path from target (and standalone t)))
      ('cli
       (office-reader-weavon--cli
        (append (and from (not (string-empty-p from)) (list "-f" from))
                (list "-t" target)
                (and standalone (list "-s"))
                (list path)))))))

(defun office-reader-weavon-convert-file-to-file (in-file out-file &optional from to standalone)
  "Convert IN-FILE to OUT-FILE (text or binary) via Weavon.
FROM may be nil to auto-detect from IN-FILE.  TO defaults to format inferred from OUT-FILE.
Return the expanded OUT-FILE path."
  (let* ((src (expand-file-name in-file))
         (dst (expand-file-name out-file))
         (target (or to (office-reader-weavon-infer-format dst)
                     (user-error "office-reader-weavon: cannot infer target format for %s" out-file))))
    (unless (file-regular-p src)
      (user-error "office-reader-weavon: no such file %s" src))
    (make-directory (file-name-directory dst) t)
    (pcase (office-reader-weavon-backend)
      ('module
       (office-reader-weavon-dyn-convert-file-to-file src dst from target (and standalone t)))
      ('cli
       (office-reader-weavon--cli
        (append (and from (not (string-empty-p from)) (list "-f" from))
                (list "-t" target)
                (and standalone (list "-s"))
                (list "-o" dst src)))
       dst))))

(defun office-reader-weavon-convert-string-to-file (text out-file from to &optional standalone)
  "Convert UTF-8 string TEXT from FROM to TO and write it to OUT-FILE.
Supports both text and binary targets.  Return the expanded OUT-FILE path."
  (let ((dst (expand-file-name out-file)))
    (make-directory (file-name-directory dst) t)
    (pcase (office-reader-weavon-backend)
      ('module
       (office-reader-weavon-dyn-convert-string-to-file text dst from to (and standalone t)))
      ('cli
       (office-reader-weavon--cli
        (append (list "-f" from "-t" to)
                (and standalone (list "-s"))
                (list "-o" dst))
        text)
       dst))))

(defun office-reader-weavon-infer-format (file)
  "Infer a Weavon format name from FILE's extension, or nil."
  (when-let* ((ext (file-name-extension file)))
    (cdr (assoc (downcase ext) office-reader-weavon--extension-formats))))

(defun office-reader-weavon-extension-for (format)
  "Return the default file extension (without dot) for Weavon FORMAT."
  (let ((base (car (split-string (format "%s" format) "[+-]"))))
    (or (cdr (assoc (downcase base) office-reader-weavon--format-extensions))
        (downcase base))))

;;;; Document Importer (any of Weavon's 56 input formats -> Org or any target)

;;;###autoload
(cl-defun office-reader-import-file (file &key from to output (standalone t) open)
  "Import FILE using Weavon into format TO (default \"org\") at OUTPUT.
FROM overrides input format detection (nil lets Weavon detect from extension/content).
When OUTPUT is nil, writes beside FILE with TO's default extension (avoiding
overwriting FILE by appending `-imported' if extensions match).
When OPEN is non-nil (or called interactively), opens the imported file.
Returns a plist (:source SRC :from FROM :to TO :output OUTPUT)."
  (interactive
   (let* ((src (read-file-name "Import document with Weavon: " nil nil t))
          (writers (office-reader-weavon-writers))
          (target (completing-read "Import as format (default org): "
                                   writers nil nil nil nil "org"))
          (ext (office-reader-weavon-extension-for target))
          (default-out (concat (file-name-sans-extension src) "." ext))
          (out (read-file-name "Output file: " (file-name-directory src) nil nil
                               (file-name-nondirectory default-out))))
     (list src :to target :output out :standalone t :open t)))
  (let* ((src (expand-file-name file))
         (target (or (and to (not (string-empty-p (format "%s" to))) (format "%s" to))
                     (and output (office-reader-weavon-infer-format output))
                     "org"))
         (ext (office-reader-weavon-extension-for target))
         (dst (expand-file-name
               (or output
                   (let ((candidate (concat (file-name-sans-extension src) "." ext)))
                     (if (equal (expand-file-name candidate) src)
                         (concat (file-name-sans-extension src) "-imported." ext)
                       candidate)))))
         (written (office-reader-weavon-convert-file-to-file
                   src dst (and from (not (string-empty-p (format "%s" from))) (format "%s" from))
                   target standalone)))
    (when open
      (find-file written))
    (list :source src
          :from (or from (office-reader-weavon-infer-format src) "auto")
          :to target
          :output written)))

;;;###autoload
(defun office-reader-import-to-org (file &optional output from)
  "Import FILE (Markdown, HTML, LaTeX, RST, Typst, AsciiDoc, DOCX, EPUB, PDF...) to Org.
When called interactively, opens the resulting `.org' file."
  (interactive
   (let* ((src (read-file-name "Import to Org: " nil nil t))
          (default-out (concat (file-name-sans-extension src) ".org"))
          (out (read-file-name "Output Org file: " (file-name-directory src) nil nil
                               (file-name-nondirectory default-out))))
     (list src out nil)))
  (office-reader-import-file file :from from :to "org" :output output
                             :standalone t :open (called-interactively-p 'any)))

;;;###autoload
(defun office-reader-weavon-convert-buffer (from to &optional standalone)
  "Convert the current buffer's text from FROM to TO via Weavon in a new buffer.
When called interactively, guesses FROM from the buffer's file/mode and prompts for TO."
  (interactive
   (let* ((guess (or (and buffer-file-name (office-reader-weavon-infer-format buffer-file-name))
                     (cond ((derived-mode-p 'org-mode) "org")
                           ((derived-mode-p 'markdown-mode) "markdown")
                           ((derived-mode-p 'html-mode 'mhtml-mode) "html")
                           ((derived-mode-p 'latex-mode 'tex-mode) "latex")
                           ((derived-mode-p 'rst-mode) "rst")
                           (t "markdown"))))
          (in-fmt (completing-read (format "From format (default %s): " guess)
                                   (office-reader-weavon-readers) nil nil nil nil guess))
          (out-fmt (completing-read "To format (default org): "
                                    (office-reader-weavon-writers) nil nil nil nil "org")))
     (list in-fmt out-fmt t)))
  (let* ((text (buffer-substring-no-properties (point-min) (point-max)))
         (converted (office-reader-weavon-convert-string text from to standalone))
         (buf (generate-new-buffer (format "*weavon:%s->%s*" from to))))
    (with-current-buffer buf
      (insert converted)
      (goto-char (point-min))
      (when (and (equal to "org") (fboundp 'org-mode))
        (org-mode)))
    (pop-to-buffer buf)
    buf))

(provide 'office-reader-weavon)
;;; office-reader-weavon.el ends here
