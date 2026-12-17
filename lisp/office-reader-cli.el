;;; office-reader-cli.el --- Command line front end  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The Lisp side of tools/office-reader:
;;
;;   emacs --batch -Q -L lisp -l office-reader-cli -f office-reader-cli-main ARGS...
;;
;; Every subcommand opens the document, runs operations of `office-reader-ops'
;; and closes it again, so one invocation is one self-contained job.  Edits
;; are kept only with --save (write the document back) or --output FILE
;; (write the result elsewhere).  With --server the operations run in a
;; running Emacs (emacsclient); a file that is already open there is used as
;; it is, and --buffer NAME picks an open document buffer instead of a file.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'office-reader-ops)

(defvar office-reader-mcp-bridge)
(declare-function office-reader-mcp-serve "office-reader-mcp")

(defvar office-reader-cli--remote nil "Non-nil when operations run in a running Emacs.")
(defvar office-reader-cli--json nil "Non-nil when results print as JSON.")

(define-error 'office-reader-cli-usage "Usage error")

(defun office-reader-cli--usage-error (format-string &rest args)
  "Signal a usage error with a message made from FORMAT-STRING and ARGS."
  (signal 'office-reader-cli-usage (list (apply #'format-message format-string args))))

;;;; Command table

(defconst office-reader-cli--document-options
  '(("--password" :password string "Password of an encrypted document"))
  "Options of every command that opens a file.")

(defconst office-reader-cli--commands
  '(("info" "FILE" "Format, size, page count, metadata of a document." nil)
    ("text" "FILE" "Plain text of a document, or of some pages."
     (("--page" :page int "One page, slide, sheet or chapter (from 1)")
      ("--from" :from int "First page of a range")
      ("--to" :to int "Last page of a range")))
    ("structure" "FILE" "Outline: headings, sheets, slides or chapters." nil)
    ("render" "FILE" "Render a page, slide or sheet to a PNG."
     (("--page" :page int "Page to render (from 1, default 1)")
      ("--scale" :scale number "Zoom factor (default 1)")
      ("--dark" :dark flag "Invert colours")
      ("--rotation" :rotation int "0, 90, 180 or 270")
      ("--output" :output string "PNG file to write (default FILE-PAGE.png here)")
      ("--sheet" :sheet string "Grid: sheet name or number")
      ("--range" :range string "Grid: cell range such as A1:F20")))
    ("commands" "FILE" "List the engine commands of the document's format."
     (("--query" :query string "Words in the id or label")
      ("--menu" :menu string "Menu path prefix")
      ("--mode" :mode string "view, edit or both")
      ("--kind" :kind string "engine or ui")
      ("--enabled" :enabled_only flag "Only commands usable now")
      ("--limit" :limit int "Page size (default 50)")
      ("--offset" :offset int "Skip this many")
      ("--schema" :schema flag "Always include parameter schemas")))
    ("exec" "FILE COMMAND" "Run an engine command; keep the change with --save or --output."
     (("--params" :params json "Parameters: a JSON object, or @FILE to read one")
      ("--edit" :edit flag "Open for editing (required for commands that change the document)")
      ("--save" :save flag "Write the document back to FILE")
      ("--output" :output string "Write the result to this file, leaving FILE alone")))
    ("convert" "FILE OUTPUT" "Write FILE as another format (by OUTPUT's extension): docx, odt, pdf, png, txt, csv ..."
     (("--format" :format string "Format id from `formats' (default: by extension)")
      ("--options" :options json "Format options: a JSON object or @FILE")))
    ("print" "FILE OUTPUT" "Write the PDF used for printing FILE."
     (("--pages" :pages string "Page range such as 1-3,5")
      ("--options" :options json "PDF options: a JSON object or @FILE")))
    ("search" "FILE QUERY" "Find text in a document."
     (("--case-sensitive" :case_sensitive flag "Match case")
      ("--limit" :limit int "Most matches")))
    ("annotate" "FILE" "List the annotations of FILE, or add one (--note, --quote, --page)."
     (("--list" :list flag "List instead of adding")
      ("--kind" :kind string "highlight or note (default note)")
      ("--page" :page int "Page (from 1)")
      ("--quote" :quote string "Text the annotation marks")
      ("--note" :note string "Annotation text")
      ("--color" :color string "Colour name")
      ("--sheet" :sheet string "Grid: sheet")
      ("--range" :range string "Grid: cell range")
      ("--slide" :slide int "Deck: slide")
      ("--native" :native flag "Write into the document (needs --edit and --save or --output)")
      ("--edit" :edit flag "Open for editing")
      ("--save" :save flag "Write the document back")
      ("--output" :output string "Write the result to this file")))
    ("query" "FILE KIND" "Format-specific query (grid cells, deck slides, epub toc ...); `queries FILE' lists them."
     (("--args" :args json "Query arguments: a JSON object or @FILE")
      ("--edit" :edit flag "Open for editing")
      ("--save" :save flag "Write the document back")
      ("--output" :output string "Write the result to this file")))
    ("queries" "FILE" "List the format-specific queries FILE answers." nil)
    ("formats" "[FILE]" "Formats a document can be saved or exported as (all without FILE)." nil)
    ("document-formats" "" "Document formats this installation opens, and whether their engines are installed." nil)
    ("import" "FILE" "Import FILE via Weavon (Markdown, HTML, LaTeX, RST, Typst, AsciiDoc, IPYNB, DOCX, EPUB, PDF...) to Org or another format."
     (("--from" :from string "Input format name (default: auto-detect)")
      ("--to" :to string "Output format name (default: org, or inferred from --output)")
      ("--output" :output string "Output file path (default beside FILE)")
      ("--no-standalone" :no_standalone flag "Omit standalone document headers/template")))
    ("weavon-formats" "" "List all Weavon input (readers) and output (writers) formats." nil)
    ("org-export" "ORG-FILE FORMAT" "Export an Org file to docx, odt, pdf, pptx, xlsx, epub, hwpx, typst, rst, gfm ..."
     (("--output" :output string "File (folder for several files) to write; default beside the Org file")))
    ("org-template" "ORG-FILE" "Fill the document templates (#+TEMPLATE:) an Org file names."
     (("--force" :force flag "Regenerate up-to-date outputs")
      ("--dry-run" :dry_run flag "Report placeholders only")
      ("--babel" :babel flag "Allow source blocks to run")))
    ("merge" "ORG-FILE" "Alias of org-template."
     (("--force" :force flag "Regenerate up-to-date outputs")
      ("--dry-run" :dry_run flag "Report placeholders only")
      ("--babel" :babel flag "Allow source blocks to run")))
    ("mcp" "" "Run the MCP server on stdin and stdout." nil))
  "Subcommands: (NAME ARGS SUMMARY OPTIONS).")

(defconst office-reader-cli--global-options
  '(("--json" nil "Print results as JSON")
    ("--server" "[NAME]" "Run in a running Emacs through emacsclient (server NAME or socket)")
    ("--buffer" "NAME" "With --server: use the open document buffer NAME instead of a file")
    ("--help" nil "Show this help"))
  "Options every subcommand takes: (FLAG VALUE-NAME HELP).")

;;;; Help

(defun office-reader-cli--usage (&optional command)
  "The help text, of COMMAND (a name) or of the whole tool."
  (if-let* ((spec (and command (assoc command office-reader-cli--commands))))
      (concat
       (format "Usage: office-reader %s %s [OPTIONS]\n\n%s\n\nOptions:\n" (car spec) (nth 1 spec) (nth 2 spec))
       (mapconcat (lambda (o) (format "  %-18s %s" (car o) (nth 3 o)))
                  (append (and (string-match-p "\\`\\[?FILE" (nth 1 spec)) office-reader-cli--document-options)
                          (nth 3 spec))
                  "\n")
       "\n\nGlobal options:\n"
       (mapconcat (lambda (o) (format "  %-18s %s" (concat (car o) (and (nth 1 o) (concat " " (nth 1 o)))) (nth 2 o)))
                  office-reader-cli--global-options "\n")
       "\n")
    (concat
     "Usage: office-reader SUBCOMMAND [OPTIONS] ARGS\n\n"
     "Read, search, render, edit and convert office documents (docx, xlsx, pptx, pdf, hwp, epub ...).\n\n"
     "Subcommands:\n"
     (mapconcat (lambda (c) (format "  %-17s %s" (car c) (nth 2 c))) office-reader-cli--commands "\n")
     "\n\nGlobal options:\n"
     (mapconcat (lambda (o) (format "  %-18s %s" (concat (car o) (and (nth 1 o) (concat " " (nth 1 o)))) (nth 2 o)))
                office-reader-cli--global-options "\n")
     "\n\nEnvironment: OFFICE_READER_EMACS (emacs program), OFFICE_READER_MODULE_DIR (engine modules),\n"
     "OFFICE_READER_EMACSCLIENT and OFFICE_READER_SERVER (for --server).\n"
     "`office-reader SUBCOMMAND --help' describes one subcommand.\n")))

;;;; Argument parsing

(defun office-reader-cli--read-json-arg (value)
  "The parsed JSON of VALUE, or of the file when VALUE is @FILE."
  (let ((text (if (string-prefix-p "@" value)
                  (let ((file (expand-file-name (substring value 1))))
                    (unless (file-readable-p file)
                      (office-reader-cli--usage-error "Cannot read %s" file))
                    (with-temp-buffer (insert-file-contents file) (buffer-string)))
                value)))
    (condition-case nil
        (json-parse-string text :object-type 'plist :array-type 'array :null-object :null :false-object :false)
      (error (office-reader-cli--usage-error "Not valid JSON: %s" value)))))

(defun office-reader-cli--parse (spec args)
  "Parse ARGS of the subcommand SPEC into (POSITIONAL . OPTIONS plist)."
  (let ((table (append office-reader-cli--document-options (nth 3 spec)))
        positional options)
    (while args
      (let ((arg (pop args)))
        (cond
         ((equal arg "--") (setq positional (append (reverse args) positional) args nil))
         ((and (string-prefix-p "--" arg) (> (length arg) 2))
          (let* ((name (car (split-string arg "=")))
                 (inline (and (string-match-p "=" arg) (substring arg (1+ (string-search "=" arg)))))
                 (opt (assoc name table)))
            (unless opt
              (office-reader-cli--usage-error "Unknown option %s (see --help)" name))
            (pcase-let ((`(,_ ,key ,type ,_) opt))
              (if (eq type 'flag)
                  (setq options (plist-put options key t))
                (let ((value (or inline (pop args))))
                  (unless value
                    (office-reader-cli--usage-error "%s needs a value" name))
                  (setq options
                        (plist-put options key
                                   (pcase type
                                     ('int (if (string-match-p "\\`-?[0-9]+\\'" value) (string-to-number value)
                                             (office-reader-cli--usage-error "%s needs a whole number" name)))
                                     ('number (if (string-match-p "\\`-?[0-9]+\\(?:\\.[0-9]+\\)?\\'" value) (string-to-number value)
                                                (office-reader-cli--usage-error "%s needs a number" name)))
                                     ('json (office-reader-cli--read-json-arg value))
                                     (_ value)))))))))
         (t (push arg positional)))))
    (cons (nreverse positional) options)))

(defun office-reader-cli--split-global (args)
  "Split the global options off ARGS: (REST . plist of :json :server :buffer :help)."
  (let (rest globals)
    (while args
      (let ((arg (pop args)))
        (cond
         ((equal arg "--json") (setq globals (plist-put globals :json t)))
         ((member arg '("--cli-help" "--help" "-h")) (setq globals (plist-put globals :help t)))
         ((equal arg "--cli-version") (setq globals (plist-put globals :version t)))
         ((equal arg "--server")
          (setq globals (plist-put globals :server (if (and args (not (string-prefix-p "-" (car args)))
                                                             (not (assoc (car args) office-reader-cli--commands)))
                                                        (pop args) t))))
         ((string-prefix-p "--server=" arg) (setq globals (plist-put globals :server (substring arg 9))))
         ((equal arg "--buffer") (setq globals (plist-put globals :buffer (or (pop args) (office-reader-cli--usage-error "--buffer needs a name")))))
         (t (push arg rest)))))
    (cons (nreverse rest) globals)))

;;;; Operations

(defun office-reader-cli--op (name args)
  "Run operation NAME with ARGS locally or in the running Emacs."
  (if office-reader-cli--remote
      (office-reader-ops-call-remote name args)
    (office-reader-ops-call name args)))

(defun office-reader-cli--abs (file)
  "FILE as an absolute name relative to the directory the tool was started in."
  (expand-file-name file))

(defun office-reader-cli--open (file opts &optional edit)
  "Open FILE (or the buffer named by --buffer) with OPTS; return the handle id."
  (let ((result
         (if-let* ((buffer (plist-get opts :buffer)))
             (office-reader-cli--op "attach_buffer" (list :buffer buffer))
           (office-reader-cli--op
            "open_document"
            (append (list :file (office-reader-cli--abs file))
                    (and (plist-get opts :password) (list :password (plist-get opts :password)))
                    (and edit (list :edit t)))))))
    (let ((handle (plist-get result :handle)))
      (when (and edit (plist-get opts :buffer))
        (office-reader-cli--op "set_edit_mode" (list :handle handle)))
      handle)))

(defun office-reader-cli--with-document (file opts edit function)
  "Open FILE, call FUNCTION with its handle, close it, and return FUNCTION's value."
  (let ((handle (office-reader-cli--open file opts edit)))
    (unwind-protect (funcall function handle)
      (ignore-errors (office-reader-cli--op "close_document" (list :handle handle :discard t))))))

(defun office-reader-cli--finish-edit (handle opts result)
  "After an edit on HANDLE: save or write elsewhere per OPTS; add the outcome to RESULT."
  (cond
   ((plist-get opts :save)
    (append result (list :saved (office-reader-cli--op "save" (list :handle handle)))))
   ((plist-get opts :output)
    (append result (list :saved (office-reader-cli--op "save_as"
                                                       (list :handle handle
                                                             :file (office-reader-cli--abs (plist-get opts :output)))))))
   (t (append result (list :saved :false
                           :note "Changes were not written: pass --save or --output FILE")))))

(defun office-reader-cli--command-result (command positional opts)
  "Run subcommand COMMAND on POSITIONAL arguments and OPTS; return its result."
  (let ((file (car positional)))
    (pcase command
      ("info" (office-reader-cli--with-document file opts nil
                (lambda (h) (office-reader-cli--op "document_info" (list :handle h)))))
      ("text" (office-reader-cli--with-document file opts nil
                (lambda (h) (office-reader-cli--op "get_text" (append (list :handle h) (office-reader-cli--pick opts '(:page :from :to)))))))
      ("structure" (office-reader-cli--with-document file opts nil
                     (lambda (h) (office-reader-cli--op "get_structure" (list :handle h)))))
      ("render"
       (let ((output (office-reader-cli--abs
                      (or (plist-get opts :output)
                          (format "%s-%d.png" (file-name-sans-extension (file-name-nondirectory (or file "document")))
                                  (or (plist-get opts :page) 1))))))
         (office-reader-cli--with-document file opts nil
           (lambda (h) (office-reader-cli--op "render"
                                              (append (list :handle h :output output)
                                                      (office-reader-cli--pick opts '(:page :scale :dark :rotation :sheet :range))))))))
      ("commands" (office-reader-cli--with-document file opts nil
                    (lambda (h)
                      (office-reader-cli--op
                       "list_commands"
                       (append (list :handle h)
                               (office-reader-cli--pick opts '(:query :menu :mode :kind :enabled_only :limit :offset))
                               (and (plist-get opts :schema) (list :schema t)))))))
      ("exec"
       (unless (nth 1 positional) (office-reader-cli--usage-error "exec needs FILE and COMMAND"))
       (office-reader-cli--with-document file opts (plist-get opts :edit)
         (lambda (h)
           (office-reader-cli--finish-edit
            h opts
            (office-reader-cli--op "execute_command"
                                   (append (list :handle h :command (nth 1 positional))
                                           (and (plist-get opts :params) (list :params (plist-get opts :params))))))))
       )
      ("convert"
       (unless (nth 1 positional) (office-reader-cli--usage-error "convert needs FILE and OUTPUT"))
       (office-reader-cli--with-document file opts nil
         (lambda (h)
           (office-reader-cli--op "export" (append (list :handle h :file (office-reader-cli--abs (nth 1 positional)))
                                                   (office-reader-cli--pick opts '(:format :options)))))))
      ("print"
       (unless (nth 1 positional) (office-reader-cli--usage-error "print needs FILE and OUTPUT"))
       (office-reader-cli--with-document file opts nil
         (lambda (h)
           (office-reader-cli--op "print_pdf" (append (list :handle h :file (office-reader-cli--abs (nth 1 positional)))
                                                      (office-reader-cli--pick opts '(:pages :options)))))))
      ("search"
       (unless (nth 1 positional) (office-reader-cli--usage-error "search needs FILE and QUERY"))
       (office-reader-cli--with-document file opts nil
         (lambda (h) (office-reader-cli--op "search" (append (list :handle h :query (nth 1 positional))
                                                             (office-reader-cli--pick opts '(:case_sensitive :limit)))))))
      ("annotate"
       (office-reader-cli--with-document
        file opts (plist-get opts :edit)
        (lambda (h)
          (if (or (plist-get opts :list)
                  (not (cl-some (lambda (k) (plist-get opts k)) '(:note :quote :page :sheet :slide :native))))
              (office-reader-cli--op "annotations" (list :handle h))
            (let ((result (office-reader-cli--op
                           "annotate" (append (list :handle h)
                                              (office-reader-cli--pick opts '(:kind :page :quote :note :color :native :sheet :range :slide))))))
              (if (plist-get opts :native)
                  (office-reader-cli--finish-edit h opts result)
                result))))))
      ("query"
       (unless (nth 1 positional) (office-reader-cli--usage-error "query needs FILE and KIND"))
       (office-reader-cli--with-document file opts (plist-get opts :edit)
         (lambda (h)
           (let ((result (office-reader-cli--op "query" (append (list :handle h :kind (nth 1 positional))
                                                                (and (plist-get opts :args) (list :args (plist-get opts :args)))))))
             (if (plist-get opts :edit)
                 (office-reader-cli--finish-edit h opts (list :result result))
               result)))))
      ("queries" (office-reader-cli--with-document file opts nil
                   (lambda (h) (office-reader-cli--op "list_queries" (list :handle h)))))
      ("formats"
       (if (or file (plist-get opts :buffer))
           (office-reader-cli--with-document file opts nil
             (lambda (h) (office-reader-cli--op "list_formats" (list :handle h))))
         (office-reader-cli--op "list_formats" nil)))
      ("document-formats" (office-reader-cli--op "list_document_formats" nil))
      ("import"
       (office-reader-cli--op "import_document"
                              (append (list :source (office-reader-cli--abs file))
                                      (office-reader-cli--pick opts '(:from :to))
                                      (and (plist-get opts :output)
                                           (list :output (office-reader-cli--abs (plist-get opts :output))))
                                      (and (plist-get opts :no_standalone)
                                           (list :standalone :false)))))
      ("weavon-formats" (office-reader-cli--op "list_weavon_formats" nil))
      ("org-export"
       (unless (nth 1 positional) (office-reader-cli--usage-error "org-export needs ORG-FILE and FORMAT"))
       (office-reader-cli--op "org_export"
                              (append (list :source (office-reader-cli--abs file) :format (nth 1 positional))
                                      (and (plist-get opts :output) (list :output (office-reader-cli--abs (plist-get opts :output)))))))
      ((or "org-template" "merge")
       (office-reader-cli--op "org_template"
                              (append (list :source (office-reader-cli--abs file))
                                      (office-reader-cli--pick opts '(:force :dry_run :babel)))))
      (_ (office-reader-cli--usage-error "Unknown subcommand %s" command)))))

(defun office-reader-cli--pick (opts keys)
  "The entries of OPTS named by KEYS as a plist."
  (cl-loop for key in keys when (plist-member opts key) append (list key (plist-get opts key))))

;;;; Output

(defun office-reader-cli--scalar (value)
  "VALUE, a string, number, boolean or nil, as one piece of text."
  (cond ((null value) "-") ((eq value t) "yes") ((eq value :false) "no") (t (format "%s" value))))

(defun office-reader-cli--human (value &optional indent)
  "VALUE (JSON-friendly) as readable text, nested with INDENT spaces."
  (let* ((indent (or indent 0)) (pad (make-string indent ?\s)))
    (cond
     ((office-reader-api--plist-p value)
      (cl-loop for (k v) on value by #'cddr
               concat (let ((key (substring (symbol-name k) 1)))
                        (if (or (null v) (symbolp v) (stringp v) (numberp v))
                            (format "%s%s: %s\n" pad key (office-reader-cli--scalar v))
                          (concat pad key ":\n" (office-reader-cli--human v (+ indent 2)))))))
     ((vectorp value)
      (cl-loop for item across value
               concat (if (or (symbolp item) (stringp item) (numberp item))
                          (format "%s- %s\n" pad (office-reader-cli--scalar item))
                        (let ((text (office-reader-cli--human item (+ indent 2))))
                          (concat pad "- " (substring text (min (length text) (+ indent 2))))))))
     (t (format "%s%s\n" pad (office-reader-cli--scalar value))))))

(defun office-reader-cli--emit (string)
  "Write STRING to stdout as UTF-8 bytes (a unibyte STRING is taken to be UTF-8 already)."
  (send-string-to-terminal (if (multibyte-string-p string)
                               (encode-coding-string string 'utf-8-unix)
                             string)))

(defun office-reader-cli--print (command result)
  "Print RESULT of COMMAND to stdout."
  (let ((json (office-reader-api-json result)))
    (cond
     (office-reader-cli--json
      (office-reader-cli--emit (concat (office-reader-ops-encode-json json) "\n")))
     ((and (equal command "text") (plist-get json :text))
      (office-reader-cli--emit (concat (plist-get json :text) "\n")))
     (t (office-reader-cli--emit (office-reader-cli--human json))))))

;;;; Entry points

(defun office-reader-cli-run (args)
  "Run the command line ARGS (a list of strings); return the exit status."
  (set-keyboard-coding-system 'utf-8-unix)
  (set-terminal-coding-system 'utf-8-unix)
  (setq locale-coding-system 'utf-8-unix)
  (when-let* ((dir (getenv "OFFICE_READER_MODULE_DIR")))
    (setq office-reader-module-directory (expand-file-name dir)))
  (setq office-reader-cli--json nil office-reader-cli--remote nil)
  (condition-case err
      (let* ((split (office-reader-cli--split-global args))
             (rest (car split)) (globals (cdr split))
             (command (car rest)))
        (setq office-reader-cli--json (plist-get globals :json))
        (cond
         ((plist-get globals :version)
          (princ (format "office-reader %s\n" office-reader-version))
          0)
         ((null command)
          (princ (office-reader-cli--usage))
          (if (plist-get globals :help) 0 2))
         ((plist-get globals :help)
          (princ (office-reader-cli--usage command))
          0)
         ((not (assoc command office-reader-cli--commands))
          (office-reader-cli--usage-error "Unknown subcommand %s" command))
         (t
          (when-let* ((server (plist-get globals :server)))
            (setq office-reader-cli--remote t)
            (when (stringp server) (setq office-reader-ops-remote-socket server)))
          (let* ((spec (assoc command office-reader-cli--commands))
                 (parsed (office-reader-cli--parse spec (cdr rest)))
                 (positional (if (plist-get globals :buffer) (cons nil (car parsed)) (car parsed)))
                 (opts (append (cdr parsed) (and (plist-get globals :buffer) (list :buffer (plist-get globals :buffer))))))
            (when (and (plist-get globals :buffer) (not office-reader-cli--remote))
              (office-reader-cli--usage-error "--buffer needs --server"))
            (cond
             ((equal command "mcp")
              (require 'office-reader-mcp)
              (setq office-reader-mcp-bridge office-reader-cli--remote)
              (office-reader-mcp-serve)
              0)
             (t
              (unless (or (member command '("formats" "document-formats" "weavon-formats")) (car positional)
                          (plist-get opts :buffer))
                (office-reader-cli--usage-error "%s needs %s" command (nth 1 spec)))
              (office-reader-cli--print command (office-reader-cli--command-result command positional opts))
              0))))))
    (office-reader-cli-usage
     (message "office-reader: %s\nTry `office-reader --help'." (cadr err))
     2)
    (office-reader-api-error
     (let ((plist (office-reader-api-error-plist err)))
       (message "office-reader: %s" (plist-get plist :message))
       (when office-reader-cli--json
         (message "%s" (office-reader-ops-encode-json (list :error plist)))))
     1)
    (error
     (message "office-reader: %s" (error-message-string err))
     1)))

(defun office-reader-cli-main ()
  "Run the command line given after -f on the Emacs command line, then exit."
  (let ((args command-line-args-left))
    (setq command-line-args-left nil)
    (kill-emacs (office-reader-cli-run args))))

(provide 'office-reader-cli)
;;; office-reader-cli.el ends here
