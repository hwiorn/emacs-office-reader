;;; office-reader-ops.el --- Named operations shared by the CLI and the MCP server  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; One table of operations over `office-reader-api': each has a name, a
;; description, a JSON Schema for its arguments and a handler taking the
;; arguments as a plist (keys from the JSON object, so `:case_sensitive').
;; The MCP server lists them as tools; the CLI and the `--server' bridge call
;; them by name.  `office-reader-ops-call' validates the arguments against the
;; schema, runs the handler and returns a JSON-friendly value; failures
;; signal `office-reader-api-error'.
;;
;; A call can also run in another Emacs: `office-reader-ops-call-remote'
;; sends it through `emacsclient' to a running Emacs, which keeps its own
;; table of open documents.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'office-reader-api)

(defvar office-reader-ops--table nil "Alist of operation name to its spec plist.")

(defun office-reader-ops--arg (args key)
  "Value of KEY in ARGS, with JSON null and false read as nil."
  (let ((v (plist-get args key)))
    (if (memq v '(:null :false)) nil v)))

(defun office-reader-ops--prop (spec)
  "The schema entry (KEY . SCHEMA) for the property SPEC (NAME TYPE DESCRIPTION . EXTRA)."
  (cl-destructuring-bind (name type description &rest extra) spec
    (cons (intern (concat ":" name))
          (append (list :type type :description description) extra))))

(defun office-reader-ops--schema (props &optional required)
  "A JSON Schema object for PROPS, a list of (NAME TYPE DESCRIPTION . EXTRA), needing REQUIRED."
  (list :type "object"
        :properties (or (cl-loop for spec in props
                                 for (key . schema) = (office-reader-ops--prop spec)
                                 append (list key schema))
                        (make-hash-table :test 'equal))
        :required (vconcat required)
        :additionalProperties :false))

(cl-defmacro office-reader-ops-define (name description props required handler &key read-only destructive)
  "Define operation NAME.
PROPS are (NAME TYPE DESCRIPTION . EXTRA) for each argument, REQUIRED the names that
must be given, HANDLER a function of the argument plist.  READ-ONLY marks an operation that
changes nothing (not even a file) and DESTRUCTIVE one that can overwrite or change a document."
  (declare (indent 2))
  `(setf (alist-get ,name office-reader-ops--table nil nil #'equal)
         (list :description ,description
               :schema (office-reader-ops--schema ,props ,required)
               :handler ,handler
               :read-only ,read-only :destructive ,destructive)))

(defun office-reader-ops-list ()
  "The operations as MCP tool descriptions: (:name :description :inputSchema :annotations)."
  (vconcat
   (mapcar (lambda (cell)
             (let ((spec (cdr cell)))
               (list :name (car cell)
                     :description (plist-get spec :description)
                     :inputSchema (plist-get spec :schema)
                     :annotations (list :readOnlyHint (office-reader-api--bool (plist-get spec :read-only))
                                        :destructiveHint (office-reader-api--bool (plist-get spec :destructive))
                                        :openWorldHint :false))))
           (reverse office-reader-ops--table))))

;;;; Validation

(defun office-reader-ops--type-ok (type value)
  "Non-nil when VALUE has the JSON Schema TYPE (a string or a vector of them)."
  (if (vectorp type)
      (cl-some (lambda (ty) (office-reader-ops--type-ok ty value)) type)
    (pcase type
      ("string" (stringp value))
      ("integer" (integerp value))
      ("number" (numberp value))
      ("boolean" (memq value '(t :false)))
      ("array" (vectorp value))
      ("object" (or (null value) (office-reader-api--plist-p value)))
      (_ t))))

(defun office-reader-ops--validate (name schema args)
  "Signal `invalid-params' when ARGS do not fit SCHEMA, the arguments of operation NAME."
  (let ((props (let ((p (plist-get schema :properties))) (and (listp p) p))))
    (dolist (req (append (plist-get schema :required) nil))
      (unless (and (plist-member args (intern (concat ":" req)))
                   (not (eq (plist-get args (intern (concat ":" req))) :null)))
        (office-reader-api--signal 'invalid-params (format "%s needs the argument %s" name req)
                                   :argument req)))
    (cl-loop for (key value) on args by #'cddr
             do (let ((prop (plist-get props key)))
                  (cond
                   ((null prop)
                    (office-reader-api--signal 'invalid-params
                                               (format "%s has no argument %s" name (substring (symbol-name key) 1))
                                               :argument (substring (symbol-name key) 1)))
                   ((eq value :null) nil)
                   ((not (office-reader-ops--type-ok (plist-get prop :type) value))
                    (office-reader-api--signal
                     'invalid-params
                     (format "Argument %s of %s must be of type %s" (substring (symbol-name key) 1) name
                             (plist-get prop :type))
                     :argument (substring (symbol-name key) 1))))))))

(defun office-reader-ops--strip-nulls (args)
  "Return a copy of plist ARGS with JSON `:null' values replaced by nil."
  (cl-loop for (k v) on args by #'cddr
           append (list k (if (eq v :null) nil v))))

(defun office-reader-ops-call (name args)
  "Run operation NAME with ARGS (a plist as parsed from a JSON object); return its result."
  (let ((spec (cdr (assoc name office-reader-ops--table))))
    (unless spec
      (office-reader-api--signal 'invalid-params (format "Unknown operation %s" name)))
    (office-reader-ops--validate name (plist-get spec :schema) args)
    (funcall (plist-get spec :handler) (office-reader-ops--strip-nulls args))))

;;;; JSON

(defun office-reader-ops-parse-json (string)
  "Parse the JSON STRING into plists and vectors; signal `invalid-params' on bad JSON."
  (condition-case nil
      (json-parse-string string :object-type 'plist :array-type 'array
                         :null-object :null :false-object :false)
    (error (office-reader-api--signal 'invalid-params "Not valid JSON"))))

(defun office-reader-ops-encode-json (value)
  "VALUE (from this package's API) as a JSON string (multibyte, so it can be embedded again)."
  (decode-coding-string (json-serialize (office-reader-api-json value) :null-object nil :false-object :false)
                        'utf-8-unix))

(defun office-reader-ops-call-json (name json)
  "Run operation NAME with the JSON object string JSON; return the result as JSON.
A failure returns {\"error\": {...}} instead of signalling."
  (condition-case err
      (office-reader-ops-encode-json
       (list :ok t :result (office-reader-ops-call name (or (office-reader-ops-parse-json json) nil))))
    (office-reader-api-error
     (office-reader-ops-encode-json (list :ok :false :error (office-reader-api-error-plist err))))
    (error
     (office-reader-ops-encode-json (list :ok :false :error (office-reader-api-error-plist err))))))

;;;; Operations

(defun office-reader-ops--handle (args)
  "The handle argument of ARGS."
  (office-reader-ops--arg args :handle))

(defun office-reader-ops--options (args key)
  "The object argument KEY of ARGS as an option plist."
  (let ((v (office-reader-ops--arg args key)))
    (if (or (null v) (office-reader-api--plist-p v)) v
      (office-reader-api--fail 'invalid-params "%s must be an object" (substring (symbol-name key) 1)))))

(defconst office-reader-ops--handle-prop
  '("handle" "string" "Document handle from open_document"))

(defmacro office-reader-ops--kw (args &rest keys)
  "A plist of the non-nil values of KEYS in ARGS, as keyword arguments."
  `(append ,@(mapcar (lambda (k)
                       `(let ((v (office-reader-ops--arg ,args ,k))) (and v (list ,k v))))
                     keys)))

(office-reader-ops-define "open_document"
    "Open an office document (docx, xlsx, pptx, pdf, hwp, hwpx, epub, odt, ods, odp, csv ...). Read-only unless edit is true. Returns a handle for the other tools."
  (list '("file" "string" "Path of the document")
        '("format" "string" "Force a format (word, grid, deck, pdf, hwp, epub) instead of detecting it from the file name")
        '("password" "string" "Password of an encrypted document")
        '("edit" "boolean" "Open for editing (changes stay in memory until save)"))
  '("file")
  (lambda (args)
    (apply #'office-reader-api-open (office-reader-ops--arg args :file)
           (append (office-reader-ops--kw args :format :password)
                   (list :edit (and (office-reader-ops--arg args :edit) t))))))

(office-reader-ops-define "close_document" "Close an open document, freeing it."
  (list office-reader-ops--handle-prop
        '("discard" "boolean" "Close even with unsaved changes"))
  '("handle")
  (lambda (args)
    (office-reader-api-close (office-reader-ops--handle args) :discard (and (office-reader-ops--arg args :discard) t)))
  :destructive t)

(office-reader-ops-define "attach_buffer"
    "Use a document buffer that is already open in this Emacs (only useful with a running Emacs)."
  (list '("buffer" "string" "Buffer name"))
  '("buffer")
  (lambda (args)
    (let ((buffer (get-buffer (office-reader-ops--arg args :buffer))))
      (unless buffer
        (office-reader-api--fail 'invalid-params "No buffer %s" (office-reader-ops--arg args :buffer)))
      (office-reader-api-attach buffer))))

(office-reader-ops-define "list_documents" "List the open documents and their handles." nil nil
  (lambda (_args) (list :documents (office-reader-api-handles)))
  :read-only t)

(office-reader-ops-define "set_edit_mode" "Switch an open document to edit mode (or back to read-only with enable false)."
  (list office-reader-ops--handle-prop '("enable" "boolean" "true (default) to edit, false for read-only"))
  '("handle")
  (lambda (args)
    (office-reader-api-edit (office-reader-ops--handle args)
                            (eq (plist-get args :enable) :false))))

(office-reader-ops-define "document_info"
    "Format, size, page/sheet/slide/chapter count, metadata, whether it has unsaved changes and its revision counter."
  (list office-reader-ops--handle-prop) '("handle")
  (lambda (args) (office-reader-api-info (office-reader-ops--handle args)))
  :read-only t)

(office-reader-ops-define "get_text"
    "Plain text of the document, or of one page, slide, sheet or chapter (1-based), or a range."
  (list office-reader-ops--handle-prop
        '("page" "integer" "One page, slide, sheet or chapter, counted from 1")
        '("from" "integer" "First page of a range")
        '("to" "integer" "Last page of a range"))
  '("handle")
  (lambda (args)
    (apply #'office-reader-api-text (office-reader-ops--handle args)
           (office-reader-ops--kw args :page :from :to)))
  :read-only t)

(office-reader-ops-define "get_structure"
    "Outline: headings of a document, sheets of a workbook, sections and slides of a deck, chapters of a book."
  (list office-reader-ops--handle-prop) '("handle")
  (lambda (args) (office-reader-api-structure (office-reader-ops--handle args)))
  :read-only t)

(office-reader-ops-define "render"
    "Render a page, slide or grid sheet to a PNG. Returns the image (base64) unless output names a file to write."
  (list office-reader-ops--handle-prop
        '("page" "integer" "Page, slide or printed page of a sheet, counted from 1")
        '("scale" "number" "Zoom factor, default 1")
        '("dark" "boolean" "Invert colours")
        '("rotation" "integer" "0, 90, 180 or 270")
        '("output" "string" "File to write the PNG to")
        '("sheet" "string" "Grid only: sheet name or number")
        '("range" "string" "Grid only: cell range such as A1:F20"))
  '("handle")
  (lambda (args)
    (let ((sheet (office-reader-ops--arg args :sheet)))
      (apply #'office-reader-api-render (office-reader-ops--handle args)
             :base64 t
             :dark (and (office-reader-ops--arg args :dark) t)
             (append (office-reader-ops--kw args :page :scale :output :rotation :range)
                     (and sheet (list :sheet (if (and (stringp sheet) (string-match-p "\\`[0-9]+\\'" sheet))
                                                 (string-to-number sheet)
                                               sheet)))))))
  :destructive t)

(office-reader-ops-define "search" "Find text in the document; returns pages, context and positions."
  (list office-reader-ops--handle-prop
        '("query" "string" "Text to find")
        '("case_sensitive" "boolean" "Match case")
        '("limit" "integer" "Most matches to return"))
  '("handle" "query")
  (lambda (args)
    (apply #'office-reader-api-search (office-reader-ops--handle args) (office-reader-ops--arg args :query)
           :case-sensitive (and (office-reader-ops--arg args :case_sensitive) t)
           (office-reader-ops--kw args :limit)))
  :read-only t)

(office-reader-ops-define "list_commands"
    "List the editing commands of the document's format (hundreds), with labels, menu, whether they edit and their parameter schema. Filter with query/menu/mode."
  (list office-reader-ops--handle-prop
        '("query" "string" "Words to find in the command id or label")
        '("menu" "string" "Menu path prefix, e.g. Home or Insert")
        '("mode" "string" "view, edit or both")
        '("kind" "string" "engine (default: all) or ui")
        '("enabled_only" "boolean" "Only commands usable right now")
        '("limit" "integer" "Page size (default 50)")
        '("offset" "integer" "Skip this many")
        '("schema" "boolean" "Include parameter schemas (default: when at most 50 are listed)"))
  '("handle")
  (lambda (args)
    (let ((schema (plist-member args :schema)))
      (apply #'office-reader-api-commands (office-reader-ops--handle args)
             :enabled-only (and (office-reader-ops--arg args :enabled_only) t)
             :limit (or (office-reader-ops--arg args :limit) 50)
             (append (office-reader-ops--kw args :query :menu :mode :kind :offset)
                     (and schema (list :schema (eq (plist-get args :schema) t)))))))
  :read-only t)

(office-reader-ops-define "execute_command"
    "Run an engine command by id (see list_commands) with its parameters. Commands that change the document need edit mode; changes stay in memory until save."
  (list office-reader-ops--handle-prop
        '("command" "string" "Command id, e.g. text.insert or cell.set")
        '("params" "object" "Parameters as listed by list_commands"))
  '("handle" "command")
  (lambda (args)
    (office-reader-api-execute (office-reader-ops--handle args) (office-reader-ops--arg args :command)
                               (office-reader-ops--options args :params)))
  :destructive t)

(office-reader-ops-define "undo" "Undo the last change (edit mode)."
  (list office-reader-ops--handle-prop) '("handle")
  (lambda (args) (office-reader-api-undo (office-reader-ops--handle args)))
  :destructive t)

(office-reader-ops-define "redo" "Redo the last undone change (edit mode)."
  (list office-reader-ops--handle-prop) '("handle")
  (lambda (args) (office-reader-api-redo (office-reader-ops--handle args)))
  :destructive t)

(office-reader-ops-define "history" "Undo history labels, unsaved state and revision counter."
  (list office-reader-ops--handle-prop) '("handle")
  (lambda (args) (office-reader-api-history (office-reader-ops--handle args)))
  :read-only t)

(office-reader-ops-define "save" "Write the document to its own file (edit mode)."
  (list office-reader-ops--handle-prop) '("handle")
  (lambda (args) (office-reader-api-save (office-reader-ops--handle args)))
  :destructive t)

(office-reader-ops-define "save_as"
    "Save the document as another document format (docx, odt, xlsx, csv, pptx, hwpx ...); the handle then points at the new file."
  (list office-reader-ops--handle-prop
        '("file" "string" "File to write")
        '("format" "string" "Format id from list_formats (default: by extension)")
        '("options" "object" "Format options from list_formats"))
  '("handle" "file")
  (lambda (args)
    (apply #'office-reader-api-save-as (office-reader-ops--handle args) (office-reader-ops--arg args :file)
           :options (office-reader-ops--options args :options)
           (office-reader-ops--kw args :format)))
  :destructive t)

(office-reader-ops-define "export"
    "Write a copy as PDF, PNG/JPEG images (one per page), text, HTML or Markdown. The open document is unchanged."
  (list office-reader-ops--handle-prop
        '("file" "string" "File to write (a base name for per-page images)")
        '("format" "string" "Format id from list_formats (default: by extension)")
        '("options" "object" "Format options from list_formats, e.g. pages or dpi"))
  '("handle" "file")
  (lambda (args)
    (apply #'office-reader-api-export (office-reader-ops--handle args) (office-reader-ops--arg args :file)
           :options (office-reader-ops--options args :options)
           (office-reader-ops--kw args :format)))
  :destructive t)

(office-reader-ops-define "list_formats" "Formats a document can be saved or exported as, with their options."
  (list '("handle" "string" "Limit to the format of this document"))
  nil
  (lambda (args) (list :formats (office-reader-api-formats (office-reader-ops--handle args))))
  :read-only t)

(office-reader-ops-define "list_document_formats" "Document formats this server opens and whether their engine is installed."
  nil nil
  (lambda (_args) (list :formats (office-reader-api-document-formats)))
  :read-only t)

(office-reader-ops-define "print_pdf" "Write the PDF used for printing the document (does not print)."
  (list office-reader-ops--handle-prop
        '("file" "string" "PDF file to write")
        '("pages" "string" "Page range such as 1-3,5")
        '("options" "object" "PDF options of the format"))
  '("handle" "file")
  (lambda (args)
    (apply #'office-reader-api-print-pdf (office-reader-ops--handle args) (office-reader-ops--arg args :file)
           :options (office-reader-ops--options args :options)
           (office-reader-ops--kw args :pages)))
  :destructive t)

(office-reader-ops-define "annotations" "List the annotations kept in the document's sidecar files."
  (list office-reader-ops--handle-prop) '("handle")
  (lambda (args) (office-reader-api-annotations (office-reader-ops--handle args)))
  :read-only t)

(office-reader-ops-define "annotate"
    "Add a highlight or note. By default it goes in a sidecar file beside the document; native writes it into the document (edit mode)."
  (list office-reader-ops--handle-prop
        '("kind" "string" "highlight or note (default note)")
        '("page" "integer" "Page, counted from 1")
        '("quote" "string" "The text the annotation marks")
        '("note" "string" "The annotation text")
        '("color" "string" "Colour name, e.g. yellow")
        '("native" "boolean" "Write into the document instead of a sidecar")
        '("sheet" "string" "Grid: sheet name")
        '("range" "string" "Grid: cell range")
        '("slide" "integer" "Deck: slide number"))
  '("handle")
  (lambda (args)
    (apply #'office-reader-api-annotate (office-reader-ops--handle args)
           :native (and (office-reader-ops--arg args :native) t)
           (office-reader-ops--kw args :kind :page :quote :note :color :sheet :range :slide)))
  :destructive t)

(office-reader-ops-define "list_queries" "Format-specific queries the document answers (cells, slides, paragraphs, metadata ...)."
  (list office-reader-ops--handle-prop) '("handle")
  (lambda (args) (list :queries (office-reader-api-queries (office-reader-ops--handle args))))
  :read-only t)

(office-reader-ops-define "query"
    "Run a format-specific query; see list_queries. Examples: grid cells {range:A1:C3}, deck slides, epub toc."
  (list office-reader-ops--handle-prop
        '("kind" "string" "Query kind from list_queries")
        '("args" "object" "Arguments of the query"))
  '("handle" "kind")
  (lambda (args)
    (apply #'office-reader-api-query (office-reader-ops--handle args) (office-reader-ops--arg args :kind)
           (office-reader-ops--options args :args)))
  :destructive t)

(office-reader-ops-define "org_export"
    "Export an Org file to a document: docx, odt, pdf, pptx, xlsx, epub, hwpx and more."
  (list '("source" "string" "Org file")
        '("format" "string" "Target format, e.g. docx")
        '("output" "string" "File (or folder for several files) to write; default beside the Org file"))
  '("source" "format")
  (lambda (args)
    (apply #'office-reader-api-org-export (office-reader-ops--arg args :source) (office-reader-ops--arg args :format)
           (office-reader-ops--kw args :output)))
  :destructive t)

(office-reader-ops-define "org_template"
    "Fill the document templates an Org file names with #+TEMPLATE: (mail merge). dry_run reports placeholders only."
  (list '("source" "string" "Org file")
        '("force" "boolean" "Regenerate outputs that are up to date")
        '("dry_run" "boolean" "Report placeholders, write nothing")
        '("babel" "boolean" "Allow source blocks to run"))
  '("source")
  (lambda (args)
    (office-reader-api-org-template (office-reader-ops--arg args :source)
                                    :force (and (office-reader-ops--arg args :force) t)
                                    :dry-run (and (office-reader-ops--arg args :dry_run) t)
                                    :babel (and (office-reader-ops--arg args :babel) t)))
  :destructive t)

(office-reader-ops-define "import_document"
    "Import any Weavon-supported document (Markdown, GFM, Obsidian, Notion, Confluence, HTML, LaTeX, RST, Typst, AsciiDoc, Djot, IPYNB, DOCX, ODT, PPTX, XLSX, EPUB, PDF...) to Org (.org) or another target format."
  (list '("source" "string" "Input file path")
        '("from" "string" "Input format name (omit to auto-detect)")
        '("to" "string" "Output format name (default org, or inferred from output extension)")
        '("output" "string" "Output file path (default beside source)")
        '("standalone" "boolean" "Emit standalone headers/templates (default true)"))
  '("source")
  (lambda (args)
    (let ((standalone (if (plist-member args :standalone)
                          (not (eq (plist-get args :standalone) :false))
                        t)))
      (apply #'office-reader-api-import (office-reader-ops--arg args :source)
             :standalone standalone
             (office-reader-ops--kw args :from :to :output))))
  :destructive t)

(office-reader-ops-define "list_weavon_formats"
    "List all input (readers) and output (writers) formats supported by the embedded Weavon converter."
  nil nil
  (lambda (_args) (office-reader-api-weavon-formats))
  :read-only t)

;;;; Another Emacs

(defcustom office-reader-ops-emacsclient "emacsclient"
  "The emacsclient program `office-reader-ops-call-remote' runs."
  :type 'string :group 'office-reader-api)

(defvar office-reader-ops-remote-socket nil
  "Server name or socket file given to emacsclient (-s), or nil for the default.")

(defun office-reader-ops--remote-eval (form)
  "Evaluate FORM (a string of Lisp) in the running Emacs; return its string value."
  (let* ((program (or (getenv "OFFICE_READER_EMACSCLIENT") office-reader-ops-emacsclient))
         (socket (or office-reader-ops-remote-socket (getenv "OFFICE_READER_SERVER")))
         (args (append (and socket (list "-s" socket)) (list "--eval" form))))
    (with-temp-buffer
      (let ((status (condition-case err
                        (apply #'call-process program nil (current-buffer) nil args)
                      (file-missing
                       (office-reader-api--fail 'failed "emacsclient not found (%s): %s" program (error-message-string err))))))
        (unless (eql status 0)
          (office-reader-api--fail 'failed "emacsclient failed (status %s): %s" status (string-trim (buffer-string))))
        (let ((value (condition-case nil (read (buffer-string)) (error nil))))
          (unless (stringp value)
            (office-reader-api--fail 'failed "Unexpected answer of the running Emacs: %s" (string-trim (buffer-string))))
          value)))))

(defun office-reader-ops-remote-call (name json-base64)
  "Run operation NAME with the base64 JSON arguments JSON-BASE64; return the result as base64 JSON.
This is what a bridge evaluates in the running Emacs."
  (base64-encode-string
   (encode-coding-string
    (office-reader-ops-call-json name (decode-coding-string (base64-decode-string json-base64) 'utf-8))
    'utf-8)
   t))

(defun office-reader-ops-call-remote (name args)
  "Run operation NAME with ARGS in the running Emacs and return the result.
Failures there signal `office-reader-api-error' here."
  (let* ((lisp-dir (file-name-directory (locate-library "office-reader-ops")))
         (payload (base64-encode-string (encode-coding-string (json-serialize args :null-object :null :false-object :false) 'utf-8) t))
         (form (format "(progn (add-to-list 'load-path %S) (require 'office-reader-ops) (office-reader-ops-remote-call %S %S))"
                       lisp-dir name payload))
         (answer (decode-coding-string (base64-decode-string (office-reader-ops--remote-eval form)) 'utf-8))
         (parsed (json-parse-string answer :object-type 'plist :array-type 'array :null-object nil :false-object :false)))
    (if (eq (plist-get parsed :ok) t)
        (plist-get parsed :result)
      (let ((err (plist-get parsed :error)))
        (signal 'office-reader-api-error
                (list (intern (or (plist-get err :code) "failed")) (or (plist-get err :message) "failed")))))))

(provide 'office-reader-ops)
;;; office-reader-ops.el ends here
