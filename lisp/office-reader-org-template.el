;;; office-reader-org-template.el --- Fill office templates from Org  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Org to documents through templates.  A template document (DOCX, DOTX,
;; ODT, OTT, PPTX, POTX, XLSX, XLTX, HWPX, HWP) holds `{{placeholders}}'; the
;; Org buffer holds the values (keywords, #+VAR:, properties, named tables
;; and lists, subtrees bound with :TEMPLATE_FIELD:).  The engines of this
;; package (wordcraft, deckcraft, gridcraft, rhwp) fill the template, one
;; document or one per record (mail merge), by hand, in batch, from make, on
;; save, with Babel evaluated first.  The syntax and the per-format reach are
;; in docs/specs/2026-12-12-org-template-design.md.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'org)
(require 'org-element)
(require 'ox-ascii)
(require 'ob-emacs-lisp)
(require 'office-reader)
(require 'office-reader-org-export)

(defgroup office-reader-org-template nil
  "Fill office templates from Org."
  :group 'office-reader)

(defcustom office-reader-org-template-date-format "%Y-%m-%d"
  "Format of an Org timestamp used as a value (`format-time-string')."
  :type 'string)

(defcustom office-reader-org-template-missing 'error
  "What a placeholder without an Org source does: `error', `leave' or `empty'.
#+TEMPLATE_MISSING: in the Org buffer overrides it."
  :type '(choice (const error) (const leave) (const empty)))

(defcustom office-reader-org-template-babel nil
  "Non-nil evaluates the named Babel source blocks before filling.
Evaluation happens in a copy of the buffer and respects
`org-confirm-babel-evaluate'.  #+TEMPLATE_BABEL: in the buffer enables it too."
  :type 'boolean)

(define-error 'office-reader-org-template-error "Org template" 'user-error)

(defun office-reader-org-template--error (format &rest args)
  "Signal an Org template error with the message FORMAT and ARGS."
  (signal 'office-reader-org-template-error (list (apply #'format-message format args))))

;;;; Template language

(defconst office-reader-org-template--token-regexp "\\(\\\\\\)?{{\\([^{}\n]*\\)}}"
  "A placeholder; a leading backslash makes it literal.")

(defconst office-reader-org-template--name-regexp "\\`\\(?:\\.\\|@?[[:alnum:]_.-]+\\)\\'"
  "A placeholder name: `.', or letters, digits, `_', `-' and `.', `@' first for counters.")

(defun office-reader-org-template--key (string)
  "Normalised name of STRING: lower case, runs of other characters one `_'."
  (let ((key (replace-regexp-in-string "[^[:alnum:]_]+" "_" (downcase (string-trim string)))))
    (string-trim key "_+" "_+")))

(defun office-reader-org-template--token (raw content)
  "The node for the placeholder RAW whose text between the braces is CONTENT."
  (let ((content (string-trim content)))
    (cond
     ((string-empty-p content)
      (office-reader-org-template--error "empty placeholder %s" raw))
     ((string-prefix-p "!" content) (list 'comment raw))
     ((string= content "else") (list 'else raw))
     ((string-match "\\`#\\(if\\|unless\\)[ \t]+\\(.+\\)\\'" content)
      (office-reader-org-template--checked-name raw (match-string 2 content))
      (list 'if-open raw (string-trim (match-string 2 content)) (equal (match-string 1 content) "unless")))
     ((string-match "\\`/\\(if\\|unless\\)\\'" content) (list 'if-close raw (match-string 1 content)))
     ((member content '("#if" "#unless"))
      (office-reader-org-template--error "%s needs a name" raw))
     ((string-prefix-p "#" content)
      (let ((name (string-trim (substring content 1))))
        (office-reader-org-template--checked-name raw name)
        (list 'section-open raw name)))
     ((string-prefix-p "/" content)
      (let ((name (string-trim (substring content 1))))
        (office-reader-org-template--checked-name raw name)
        (list 'section-close raw name)))
     ((string-prefix-p "img:" content)
      (let ((name (string-trim (substring content 4))))
        (office-reader-org-template--checked-name raw name)
        (list 'img raw name)))
     (t (office-reader-org-template--checked-name raw content)
        (list 'var raw content)))))

(defun office-reader-org-template--checked-name (raw name)
  "Signal unless NAME (of the placeholder RAW) is a valid placeholder name."
  (unless (string-match-p office-reader-org-template--name-regexp name)
    (office-reader-org-template--error
     "%s is not a placeholder (write \\{{ for literal braces)" raw)))

(defun office-reader-org-template--scan (string)
  "Flat list of nodes of STRING: (text S), (escape RAW) and placeholder tokens."
  (let ((pos 0) nodes)
    (while (string-match office-reader-org-template--token-regexp string pos)
      (let ((beg (match-beginning 0)) (end (match-end 0)))
        (when (> beg pos) (push (list 'text (substring string pos beg)) nodes))
        (push (if (match-beginning 1)
                  (list 'escape (match-string 0 string))
                (office-reader-org-template--token (match-string 0 string) (match-string 2 string)))
              nodes)
        (setq pos end)))
    (when (< pos (length string)) (push (list 'text (substring string pos)) nodes))
    (nreverse nodes)))

(defun office-reader-org-template--parse (string)
  "Parse the template text STRING into a tree.
Nodes: (text S) (escape RAW) (comment RAW) (var RAW NAME) (img RAW NAME)
(section RAW NAME CHILDREN CLOSE-RAW) and
\(if RAW NAME NEGATE THEN ELSE CLOSE-RAW ELSE-RAW)."
  (car (office-reader-org-template--parse-block
        (office-reader-org-template--scan string) nil)))

(defun office-reader-org-template--parse-block (flat open)
  "Parse the nodes FLAT up to the close of OPEN (nil: to the end).
Return (NODES REST CLOSE ELSE-RAW ELSE-NODES); NODES is the part before an else."
  (let (nodes then else-raw)
    (cl-block nil
      (while flat
        (let ((node (pop flat)))
          (pcase (car node)
            ('section-open
             (pcase-let ((`(,children ,rest ,close) (office-reader-org-template--parse-block flat node)))
               (push (list 'section (nth 1 node) (nth 2 node) children (nth 1 close)) nodes)
               (setq flat rest)))
            ('if-open
             (pcase-let ((`(,then-nodes ,rest ,close ,else-token ,else-nodes)
                          (office-reader-org-template--parse-block flat node)))
               (push (list 'if (nth 1 node) (nth 2 node) (nth 3 node) then-nodes else-nodes
                           (nth 1 close) else-token)
                     nodes)
               (setq flat rest)))
            ('else
             (unless (eq (car open) 'if-open)
               (office-reader-org-template--error "%s outside {{#if}}" (nth 1 node)))
             (when else-raw
               (office-reader-org-template--error "two %s in one {{#if}}" (nth 1 node)))
             (setq then (nreverse nodes) nodes nil else-raw (nth 1 node)))
            ('section-close
             (unless (eq (car open) 'section-open)
               (office-reader-org-template--error "%s closes nothing" (nth 1 node)))
             (unless (equal (nth 2 node) (nth 2 open))
               (office-reader-org-template--error "%s does not close %s" (nth 1 node) (nth 1 open)))
             (cl-return (list (nreverse nodes) flat node)))
            ('if-close
             (unless (eq (car open) 'if-open)
               (office-reader-org-template--error "%s closes nothing" (nth 1 node)))
             (unless (equal (nth 2 node) (if (nth 3 open) "unless" "if"))
               (office-reader-org-template--error "%s does not close %s" (nth 1 node) (nth 1 open)))
             (cl-return (if else-raw
                            (list then flat node else-raw (nreverse nodes))
                          (list (nreverse nodes) flat node nil nil))))
            (_ (push node nodes)))))
      (when open
        (office-reader-org-template--error "%s is never closed" (nth 1 open)))
      (list (nreverse nodes) nil))))

(defun office-reader-org-template--tokens (nodes)
  "Placeholder nodes of the tree NODES in document order, nested ones included."
  (cl-loop for node in nodes
           append (pcase (car node)
                    ((or 'var 'img) (list node))
                    ('section (cons node (office-reader-org-template--tokens (nth 3 node))))
                    ('if (append (list node)
                                 (office-reader-org-template--tokens (nth 4 node))
                                 (office-reader-org-template--tokens (nth 5 node)))))))

;;;; Context

(cl-defstruct (office-reader-org-template-ctx (:constructor office-reader-org-template--make-ctx)
                                              (:copier nil))
  "What an Org buffer offers a template.
VARS maps a normalised name to a value, ORIGINS to a description of its
source, GROUPS the normalised title of each headline with sub-headlines to
their records; FRAME is VARS as an alist; JOBS, MERGE and OPTIONS are the keyword
settings; DIRECTORY and FILE locate the Org buffer."
  (vars (make-hash-table :test #'equal))
  (origins (make-hash-table :test #'equal))
  (groups (make-hash-table :test #'equal))
  frame jobs merge options directory file)

;; Values: a string, (:records LIST-OF-ALISTS), (:record ALIST),
;; (:rich ORG-TEXT) or (:image FILE).

(defun office-reader-org-template--set (ctx name value origin)
  "Bind NAME to VALUE in CTX, found in ORIGIN."
  (let ((key (office-reader-org-template--key name)))
    (unless (string-empty-p key)
      (puthash key value (office-reader-org-template-ctx-vars ctx))
      (puthash key origin (office-reader-org-template-ctx-origins ctx)))))

(defun office-reader-org-template--plain-inline (objects)
  "Text of the Org OBJECTS without link syntax or text properties."
  (let ((text (string-trim (substring-no-properties (org-element-interpret-data objects)))))
    (setq text (replace-regexp-in-string "\\[\\[[^]]*\\]\\[\\([^]]*\\)\\]\\]" "\\1" text))
    (replace-regexp-in-string "\\[\\[\\([^]]*\\)\\]\\]" "\\1" text)))

(defun office-reader-org-template--timestamp (value)
  "VALUE with an Org timestamp turned into a formatted date."
  (if (string-match org-ts-regexp value)
      (format-time-string office-reader-org-template-date-format
                          (apply #'encode-time (org-parse-time-string (match-string 0 value))))
    value))

(defun office-reader-org-template--keyword-values (tree)
  "List of (KEY . VALUE) of the keywords of TREE in buffer order, keys upper case."
  (org-element-map tree 'keyword
    (lambda (k) (cons (upcase (org-element-property :key k))
                      (string-trim (org-element-property :value k))))))

(defun office-reader-org-template--truthy-word (value)
  "Whether the keyword VALUE reads as yes."
  (not (member (downcase value) '("" "nil" "no" "false" "0" "off"))))

(defun office-reader-org-template--var-split (value)
  "Name and value of the text of a #+VAR: line."
  (if (string-match "\\`\\([^ \t=]+\\)\\(?:[ \t]*=[ \t]*\\|[ \t]+\\)\\(.*\\)\\'" value)
      (let ((text (match-string 2 value)) (name (match-string 1 value)))
        (cons name (if (string-match "\\`\"\\(.*\\)\"\\'" text) (match-string 1 text) text)))
    (cons (string-trim value) "")))

(defun office-reader-org-template--link-file (text directory)
  "Absolute file of the first file link (or the bare path) in TEXT, or nil."
  (let ((path (cond ((string-match "\\[\\[\\(?:file:\\)?\\([^]:]+\\)\\(?:::[^]]*\\)?\\]\\(?:\\[[^]]*\\]\\)?\\]" text)
                     (match-string 1 text))
                    ((string-match "\\`file:\\(.+\\)\\'" (string-trim text)) (match-string 1 (string-trim text)))
                    (t nil))))
    (and path (expand-file-name path directory))))

(defun office-reader-org-template--table-records (table)
  "Records of the Org TABLE element: header row names the fields, else `col1'..."
  (let* ((rows (cl-remove-if-not (lambda (row) (eq (org-element-property :type row) 'standard))
                                 (org-element-contents table)))
         (all (org-element-contents table))
         (rule (cl-position-if (lambda (row) (eq (org-element-property :type row) 'rule)) all))
         (header (and rule (> rule 0) (car rows)))
         (data (if header (cdr rows) rows))
         (cells (lambda (row) (mapcar (lambda (cell) (office-reader-org-template--plain-inline
                                                      (org-element-contents cell)))
                                      (org-element-contents row))))
         (keys (if header
                   (cl-loop for text in (funcall cells header) for i from 1
                            collect (let ((key (office-reader-org-template--key text)))
                                      (if (string-empty-p key) (format "col%d" i) key)))
                 (cl-loop for _ in (funcall cells (or (car data) (car rows))) for i from 1
                          collect (format "col%d" i)))))
    (mapcar (lambda (row) (cl-mapcar #'cons keys (append (funcall cells row)
                                                         (make-list (max 0 (- (length keys) (length (funcall cells row)))) ""))))
            data)))

(defun office-reader-org-template--list-records (list)
  "Records of the top-level items of the Org plain LIST."
  (mapcar
   (lambda (item)
     (let* ((paragraph (cl-find 'paragraph (org-element-contents item) :key #'org-element-type))
            (text (if paragraph (office-reader-org-template--plain-inline (org-element-contents paragraph)) ""))
            (tag (org-element-property :tag item)))
       (if tag
           `(("." . ,text) ("item" . ,text)
             ("term" . ,(office-reader-org-template--plain-inline tag)))
         `(("." . ,text) ("item" . ,text)))))
   (org-element-contents list)))

(defun office-reader-org-template--element-source (element)
  "Org source text of the contents of ELEMENT."
  (string-trim-right
   (buffer-substring-no-properties (org-element-property :contents-begin element)
                                   (org-element-property :contents-end element))))

(defun office-reader-org-template--element-value (element directory)
  "The value an Org ELEMENT (named or a result) stands for, or nil."
  (pcase (org-element-type element)
    ('table (list :records (office-reader-org-template--table-records element)))
    ('plain-list (list :records (office-reader-org-template--list-records element)))
    ('fixed-width (string-trim-right (substring-no-properties (org-element-property :value element))))
    ('example-block (string-trim-right (substring-no-properties (org-element-property :value element))))
    ('paragraph
     (let* ((text (string-trim (buffer-substring-no-properties
                                (org-element-property :contents-begin element)
                                (org-element-property :contents-end element))))
            (file (and (string-match-p "\\`\\[\\[[^]]+\\]\\(?:\\[[^]]*\\]\\)?\\]\\'" text)
                       (office-reader-org-template--link-file text directory))))
       (if file (list :image file) (list :rich (concat text "\n")))))
    ('src-block (string-trim-right (substring-no-properties (org-element-property :value element))))
    ((or 'quote-block 'special-block 'center-block)
     (and (org-element-property :contents-begin element)
          (list :rich (concat (office-reader-org-template--element-source element) "\n"))))))

(defun office-reader-org-template--element-name (element)
  "The #+NAME: or #+RESULTS: name of ELEMENT, or nil."
  (or (org-element-property :name element)
      (car-safe (org-element-property :results element))))

(defun office-reader-org-template--describe (value)
  "Short description of the kind and size of VALUE."
  (pcase value
    (`(:records ,records) (format "%d record%s" (length records) (if (= (length records) 1) "" "s")))
    (`(:record . ,_) "record")
    (`(:rich . ,_) "formatted text")
    (`(:image . ,_) "picture")
    (_ "text")))

(defun office-reader-org-template--headline-properties (headline)
  "Alist (NAME . VALUE) of the property drawer of HEADLINE."
  (let ((section (cl-find 'section (org-element-contents headline) :key #'org-element-type)))
    (when-let* ((drawer (and section
                             (cl-find 'property-drawer (org-element-contents section) :key #'org-element-type))))
      (mapcar (lambda (p) (cons (org-element-property :key p) (or (org-element-property :value p) "")))
              (org-element-contents drawer)))))

(defun office-reader-org-template--headline-body (headline)
  "Org text of the section of HEADLINE after its drawers, without sub-headlines."
  (let* ((section (cl-find 'section (org-element-contents headline) :key #'org-element-type))
         (body (and section
                    (cl-find-if-not (lambda (e) (memq (org-element-type e) '(property-drawer planning drawer)))
                                    (org-element-contents section)))))
    (if body
        (concat (string-trim-right
                 (buffer-substring-no-properties (org-element-property :begin body)
                                                 (org-element-property :contents-end section)))
                "\n")
      "")))

(defun office-reader-org-template--headline-records (headlines)
  "Records of the HEADLINES: title, todo, tags, level, body, children and properties.
Every record gets every property name of its siblings, empty when absent."
  (let* ((records
          (mapcar
           (lambda (h)
             (append
              `(("title" . ,(substring-no-properties (org-element-property :raw-value h)))
                ("todo" . ,(substring-no-properties (or (org-element-property :todo-keyword h) "")))
                ("tags" . ,(mapconcat #'substring-no-properties (org-element-property :tags h) ", "))
                ("level" . ,(number-to-string (org-element-property :level h)))
                ("body" . (:rich ,(office-reader-org-template--headline-body h)))
                ("children" . (:records
                               ,(office-reader-org-template--headline-records
                                 (cl-remove-if-not (lambda (e) (eq (org-element-type e) 'headline))
                                                   (org-element-contents h))))))
              (mapcar (lambda (p) (cons (office-reader-org-template--key (car p)) (cdr p)))
                      (office-reader-org-template--headline-properties h))))
           headlines))
         (keys (delete-dups (cl-loop for r in records append (mapcar #'car r)))))
    (mapcar (lambda (r) (mapcar (lambda (key) (or (assoc key r) (cons key ""))) keys)) records)))

(defun office-reader-org-template--collect-jobs (ctx keywords)
  "Read the #+TEMPLATE: family of KEYWORDS (list of (KEY . VALUE)) into CTX."
  (let (jobs merge options pending-output)
    (dolist (kw keywords)
      (let ((value (cdr kw)))
        (pcase (car kw)
          ("TEMPLATE" (push (list :template value) jobs)
           (when pending-output (setf (plist-get (car jobs) :output) pending-output pending-output nil)))
          ("TEMPLATE_OUTPUT" (if jobs (setf (plist-get (car jobs) :output) value) (setq pending-output value)))
          ("MERGE_SOURCE" (setf (plist-get merge :source) value))
          ("MERGE_OUTPUT" (setf (plist-get merge :output) value))
          ("MERGE_COMBINE" (when (office-reader-org-template--truthy-word value)
                             (setf (plist-get merge :combine) t)))
          ("TEMPLATE_MISSING"
           (unless (member value '("error" "leave" "empty"))
             (office-reader-org-template--error "#+TEMPLATE_MISSING: %s is not error, leave or empty" value))
           (setf (plist-get options :missing) (intern value)))
          ("TEMPLATE_BABEL" (when (office-reader-org-template--truthy-word value)
                              (setf (plist-get options :babel) t))))))
    (setf (office-reader-org-template-ctx-jobs ctx) (nreverse jobs)
          (office-reader-org-template-ctx-merge ctx)
          (cl-loop for key in '(:source :output :combine)
                   when (plist-get merge key) append (list key (plist-get merge key)))
          (office-reader-org-template-ctx-options ctx) options)))

(defun office-reader-org-template--collect-values (ctx tree keywords)
  "Fill CTX with the values of the Org TREE (and its KEYWORDS)."
  (let ((directory (office-reader-org-template-ctx-directory ctx))
        (headlines (org-element-map tree 'headline #'identity)))
    (office-reader-org-template--set
     ctx "today" (format-time-string office-reader-org-template-date-format) "built in")
    (office-reader-org-template--set
     ctx "now" (format-time-string (concat office-reader-org-template-date-format " %H:%M")) "built in")
    (dolist (key '("TITLE" "AUTHOR" "DATE" "EMAIL" "DESCRIPTION" "LANGUAGE"))
      (when-let* ((values (cl-loop for kw in keywords when (equal (car kw) key) collect (cdr kw))))
        (office-reader-org-template--set
         ctx key (office-reader-org-template--timestamp (string-join values " ")) (format "#+%s:" key))))
    (let ((top (car (org-element-contents tree))))
      (when (eq (org-element-type top) 'section)
        (dolist (drawer (cl-remove-if-not (lambda (e) (eq (org-element-type e) 'property-drawer))
                                          (org-element-contents top)))
          (dolist (p (org-element-contents drawer))
            (office-reader-org-template--set
             ctx (org-element-property :key p) (or (org-element-property :value p) "")
             "file property")))))
    (dolist (kw keywords)
      (when (equal (car kw) "PROPERTY")
        (let ((pair (office-reader-org-template--var-split (cdr kw))))
          (office-reader-org-template--set ctx (car pair) (cdr pair) "#+PROPERTY:"))))
    (dolist (pass '(code named))
      (org-element-map tree '(table plain-list paragraph src-block example-block fixed-width
                              quote-block special-block center-block)
        (lambda (e)
          (when-let* ((name (office-reader-org-template--element-name e))
                      (value (and (eq (eq (org-element-type e) 'src-block) (eq pass 'code))
                                  (office-reader-org-template--element-value e directory))))
            (office-reader-org-template--set
             ctx name value
             (format "named %s `%s' (%s)"
                     (pcase (org-element-type e)
                       ('table "table") ('plain-list "list") ('paragraph "paragraph")
                       ('src-block "source block") (_ "block"))
                     name (office-reader-org-template--describe value)))))))
    (dolist (h headlines)
      (when-let* ((children (cl-remove-if-not (lambda (e) (eq (org-element-type e) 'headline))
                                              (org-element-contents h))))
        (puthash (office-reader-org-template--key (org-element-property :raw-value h))
                 (list :records (office-reader-org-template--headline-records children))
                 (office-reader-org-template-ctx-groups ctx)))
      (when-let* ((name (org-element-property :TEMPLATE_FIELD h)))
        (let ((record (car (office-reader-org-template--headline-records (list h)))))
          (office-reader-org-template--set
           ctx name (list :record record)
           (format "subtree `%s' (:TEMPLATE_FIELD: %s)"
                   (substring-no-properties (org-element-property :raw-value h)) name)))))
    (dolist (kw keywords)
      (when (equal (car kw) "VAR")
        (let* ((pair (office-reader-org-template--var-split (cdr kw)))
               (file (and (string-match-p "\\`\\[\\[" (cdr pair))
                          (office-reader-org-template--link-file (cdr pair) directory))))
          (office-reader-org-template--set
           ctx (car pair) (if file (list :image file) (cdr pair)) "#+VAR:"))))))

(defun office-reader-org-template--evaluate-babel ()
  "Run the named source blocks of the current buffer, which is a copy."
  (dolist (marker (mapcar #'copy-marker
                          (delq nil (org-element-map (org-element-parse-buffer) 'src-block
                                      (lambda (b) (and (org-element-property :name b)
                                                       (org-element-property :begin b)))))))
    (when (and noninteractive org-confirm-babel-evaluate)
      (office-reader-org-template--error
       "Babel evaluation needs `org-confirm-babel-evaluate' set to nil in batch"))
    (goto-char marker)
    (condition-case err
        (org-babel-execute-src-block)
      (user-error (office-reader-org-template--error "Babel: %s" (error-message-string err))))))

(defun office-reader-org-template-collect (&optional buffer babel)
  "Collect the template context of the Org BUFFER (default the current one).
With BABEL, or when `office-reader-org-template-babel' or #+TEMPLATE_BABEL:
asks for it, the named source blocks run first in a copy of the buffer."
  (with-current-buffer (or buffer (current-buffer))
    (let ((file buffer-file-name)
          (directory (file-name-as-directory (expand-file-name default-directory)))
          (text (buffer-substring-no-properties (point-min) (point-max))))
      (with-temp-buffer
        (insert text)
        (setq default-directory directory)
        (let ((org-inhibit-startup t)) (org-mode))
        (when (or babel office-reader-org-template-babel
                  (save-excursion
                    (goto-char (point-min))
                    (and (re-search-forward "^#\\+TEMPLATE_BABEL:[ \t]*\\(.*\\)$" nil t)
                         (office-reader-org-template--truthy-word (match-string 1)))))
          (office-reader-org-template--evaluate-babel))
        (let* ((tree (org-element-parse-buffer))
               (keywords (office-reader-org-template--keyword-values tree))
               (ctx (office-reader-org-template--make-ctx :directory directory :file file)))
          (office-reader-org-template--collect-jobs ctx keywords)
          (office-reader-org-template--collect-values ctx tree keywords)
          (setf (office-reader-org-template-ctx-frame ctx)
                (let (frame)
                  (maphash (lambda (key value) (push (cons key value) frame))
                           (office-reader-org-template-ctx-vars ctx))
                  frame))
          ctx)))))

;;;; Scopes and values

(defun office-reader-org-template--global-scope (ctx)
  "The scope holding only the document-level values of CTX."
  (list (office-reader-org-template-ctx-frame ctx)))

(defun office-reader-org-template--lookup (scope name)
  "Value of the placeholder NAME in SCOPE (a list of frames, innermost first), or nil."
  (cdr (office-reader-org-template--resolve scope name)))

(defun office-reader-org-template--segments (name)
  "Path segments of NAME: normalised keys, or the counter or `.' kept as written."
  (if (or (string-prefix-p "@" name) (equal name "."))
      (list name)
    (mapcar #'office-reader-org-template--key (split-string name "\\." t))))

(defun office-reader-org-template--resolve (scope name)
  "Cons (FRAME . VALUE) of NAME in SCOPE, or nil."
  (let* ((segments (office-reader-org-template--segments name))
         (frame (cl-find-if (lambda (f) (assoc (car segments) f)) scope))
         (value (and frame (cdr (assoc (car segments) frame)))))
    (dolist (segment (cdr segments))
      (setq value (pcase value
                    (`(:record ,alist) (cdr (assoc segment alist))))))
    (and value (cons frame value))))

(defun office-reader-org-template--truthy (value)
  "Whether VALUE counts as true in a condition."
  (pcase value
    ((pred stringp) (let ((v (downcase (string-trim value))))
                      (not (member v '("" "false" "no" "nil" "0" "off")))))
    (`(:records ,records) (and records t))
    (`nil nil)
    (_ t)))

(defun office-reader-org-template--org-plain (org)
  "Plain text of the Org text ORG."
  (string-trim
   (substring-no-properties
    (org-export-string-as org 'ascii t '(:with-toc nil :section-numbers nil :ascii-text-width 100000)))))

(defun office-reader-org-template--value-text (value name)
  "Text of VALUE, the value of NAME, where plain text is wanted."
  (pcase value
    ((pred stringp) value)
    (`(:rich ,org) (office-reader-org-template--org-plain org))
    (`(:record ,alist)
     (if-let* ((body (cdr (assoc "body" alist))))
         (office-reader-org-template--value-text body name)
       (office-reader-org-template--error "{{%s}} is a record; name one of its fields ({{%s.title}})" name name)))
    (`(:records . ,_)
     (office-reader-org-template--error "{{%s}} is a table or list; repeat it with {{#%s}} ... {{/%s}}" name name name))
    (`(:image ,file) (office-reader-org-template--error "{{%s}} is the picture %s; use {{img:%s}}" name file name))
    (_ (office-reader-org-template--error "{{%s}} has no text" name))))

(defun office-reader-org-template--source-of (frame name ctx)
  "Description of where NAME was found, in the scope FRAME."
  (let ((key (car (office-reader-org-template--segments name))))
    (if (eq frame (and ctx (office-reader-org-template-ctx-frame ctx)))
        (gethash key (office-reader-org-template-ctx-origins ctx) "")
      (or (cdr (assoc "@source" frame)) "record"))))

(defun office-reader-org-template--frames (value origin)
  "Frames a section over VALUE (found in ORIGIN) repeats over: one per record."
  (let* ((records (pcase value
                    (`(:records ,list) list)
                    (`(:record ,alist) (list alist))
                    ((pred stringp) (and (office-reader-org-template--truthy value)
                                         (list `(("." . ,value)))))
                    ('nil nil)
                    (_ (list nil))))
         (count (length records)))
    (cl-loop for record in records for i from 1
             collect (append `(("@index" . ,(number-to-string i))
                               ("@count" . ,(number-to-string count))
                               ("@first" . ,(if (= i 1) "yes" ""))
                               ("@last" . ,(if (= i count) "yes" ""))
                               ("@source" . ,(format "field of %s" origin)))
                             record))))

(defun office-reader-org-template--section-value (scope name ctx missing)
  "Value for the section or condition NAME in SCOPE, or `missing' handling.
Return (VALUE . ORIGIN); signal under MISSING `error' when NAME is unknown."
  (let ((found (office-reader-org-template--resolve scope name)))
    (cond (found (cons (cdr found) (office-reader-org-template--source-of (car found) name ctx)))
          ((eq missing 'error)
           (office-reader-org-template--error "unknown placeholder {{%s}}: no Org source gives it a value" name))
          (t (cons nil "")))))

;;;; Rendering in plain text

(defvar office-reader-org-template--value-transform nil
  "Function applied to every value `office-reader-org-template--render-string' inserts.")

(defun office-reader-org-template--render-string (string scope ctx &optional missing)
  "Render the template text STRING in SCOPE.
MISSING (`error', `leave' or `empty') says what an unknown placeholder does;
the default comes from CTX."
  (let ((missing (or missing (plist-get (office-reader-org-template-ctx-options ctx) :missing)
                     office-reader-org-template-missing)))
    (office-reader-org-template--render-nodes
     (office-reader-org-template--parse string) scope ctx missing)))

(defun office-reader-org-template--render-nodes (nodes scope ctx missing)
  "Text of NODES rendered in SCOPE under the MISSING policy."
  (mapconcat
   (lambda (node)
     (pcase (car node)
       ('text (nth 1 node))
       ('escape (substring (nth 1 node) 1))
       ('comment "")
       ('img (office-reader-org-template--error "%s is a picture, which text cannot hold" (nth 1 node)))
       ('var
        (let ((found (office-reader-org-template--resolve scope (nth 2 node))))
          (cond
           (found (let ((text (office-reader-org-template--value-text (cdr found) (nth 2 node))))
                    (if office-reader-org-template--value-transform
                        (funcall office-reader-org-template--value-transform text)
                      text)))
           ((eq missing 'error)
            (office-reader-org-template--error "unknown placeholder %s: no Org source gives it a value" (nth 1 node)))
           ((eq missing 'leave) (nth 1 node))
           (t ""))))
       ('section
        (pcase-let ((`(,value . ,origin) (office-reader-org-template--section-value
                                          scope (nth 2 node) ctx missing)))
          (mapconcat (lambda (frame)
                       (office-reader-org-template--render-nodes (nth 3 node) (cons frame scope) ctx missing))
                     (office-reader-org-template--frames value origin) "")))
       ('if
        (let* ((value (car (office-reader-org-template--section-value scope (nth 2 node) ctx missing)))
               (on (eq (office-reader-org-template--truthy value) (not (nth 3 node)))))
          (office-reader-org-template--render-nodes (if on (nth 4 node) (nth 5 node)) scope ctx missing)))))
   nodes ""))

;;;; Validation

(defun office-reader-org-template--validate-tree (tree ctx &optional scope)
  "Report on every placeholder of TREE against CTX: a list of plists.
Each has :placeholder, :kind (`var', `img', `section' or `if'), :status
\(`ok' or `missing') and :source, a description of the Org source."
  (let ((scope (or scope (office-reader-org-template--global-scope ctx)))
        report seen)
    (cl-labels
        ((note (placeholder kind source)
           (let ((entry (list :placeholder placeholder :kind kind
                              :status (if source 'ok 'missing) :source (or source ""))))
             (unless (member (list placeholder kind (and source t)) seen)
               (push (list placeholder kind (and source t)) seen)
               (push entry report))))
         (describe (scope name)
           (when-let* ((found (office-reader-org-template--resolve scope name)))
             (office-reader-org-template--source-of (car found) name ctx)))
         (walk (nodes scope)
           (dolist (node nodes)
             (pcase (car node)
               ('var (note (nth 2 node) 'var (describe scope (nth 2 node))))
               ('img (note (concat "img:" (nth 2 node)) 'img
                           (and (office-reader-org-template--image-file scope (nth 2 node) ctx)
                                (or (describe scope (nth 2 node)) "file"))))
               ('section
                (let* ((found (office-reader-org-template--resolve scope (nth 2 node)))
                       (origin (describe scope (nth 2 node))))
                  (note (nth 2 node) 'section origin)
                  (when found
                    (when-let* ((frame (car (office-reader-org-template--frames
                                             (cdr found) origin))))
                      (walk (nth 3 node) (cons frame scope))))))
               ('if
                (note (nth 2 node) 'if (describe scope (nth 2 node)))
                (walk (nth 4 node) scope)
                (walk (nth 5 node) scope))))))
      (walk tree scope))
    (nreverse report)))

;;;; Pictures

(defun office-reader-org-template--image-file (scope name ctx)
  "Absolute picture file the placeholder {{img:NAME}} stands for in SCOPE, or nil."
  (let* ((directory (office-reader-org-template-ctx-directory ctx))
         (found (cdr (office-reader-org-template--resolve scope name)))
         (file (pcase found
                 (`(:image ,file) file)
                 ((pred stringp) (or (office-reader-org-template--link-file found directory)
                                     (expand-file-name found directory)))
                 (`(:rich ,org) (office-reader-org-template--link-file org directory))
                 (`(:record ,alist)
                  (let ((body (cdr (assoc "body" alist))))
                    (and (eq (car-safe body) :rich)
                         (office-reader-org-template--link-file (cadr body) directory))))
                 (_ nil))))
    (or (and file (file-exists-p file) file)
        (and (null found) (let ((literal (expand-file-name name directory)))
                            (and (file-regular-p literal) literal))))))

;;;; Merge records and output names

(defun office-reader-org-template--merge-records (ctx source)
  "Records of the merge SOURCE of CTX: a name or the title of a headline."
  (let* ((key (office-reader-org-template--key source))
         (value (gethash key (office-reader-org-template-ctx-vars ctx)))
         (value (if (eq (car-safe value) :record)
                    (cdr (assoc "children" (cadr value)))
                  (or value (gethash key (office-reader-org-template-ctx-groups ctx))))))
    (pcase value
      (`(:records ,records) records)
      (_ (office-reader-org-template--error
          "#+MERGE_SOURCE: %s is no named table, named list or headline with sub-headlines" source)))))

(defun office-reader-org-template--safe-file-part (text)
  "TEXT made safe to sit inside a file name."
  (let ((safe (string-trim (replace-regexp-in-string "[/\\\\:*?\"<>|\n\r\t]+" "-" text) "[ -]+" "[ -]+")))
    (if (member safe '("" "." "..")) "_" safe)))

(defun office-reader-org-template--record-scope (ctx record index count)
  "Scope of CTX with RECORD (number INDEX of COUNT) in front."
  (cons (append `(("@index" . ,(number-to-string index))
                  ("@count" . ,(number-to-string count))
                  ("@source" . "merge record"))
                record)
        (office-reader-org-template--global-scope ctx)))

(defun office-reader-org-template--merge-outputs (ctx records pattern base)
  "Output files for RECORDS from PATTERN, relative to the directory BASE."
  (let ((seen (make-hash-table :test #'equal))
        (count (length records)))
    (cl-loop for record in records for i from 1
             collect
             (let* ((office-reader-org-template--value-transform #'office-reader-org-template--safe-file-part)
                    (name (expand-file-name
                           (office-reader-org-template--render-string
                            pattern (office-reader-org-template--record-scope ctx record i count) ctx 'error)
                           base)))
               (when-let* ((earlier (gethash name seen)))
                 (office-reader-org-template--error
                  "#+MERGE_OUTPUT: gives records %d and %d the same file %s" earlier i name))
               (puthash name i seen)
               name))))

(defconst office-reader-org-template--output-extensions
  '(("dotx" . "docx") ("dotm" . "docx") ("ott" . "odt") ("potx" . "pptx") ("potm" . "pptx")
    ("xltx" . "xlsx") ("xltm" . "xlsx"))
  "Output extension of a template extension that differs from it.")

(defun office-reader-org-template--default-output (org-file template)
  "Output file next to ORG-FILE for TEMPLATE: the Org name with the template's extension."
  (let ((ext (downcase (or (file-name-extension template) ""))))
    (concat (file-name-sans-extension org-file) "."
            (or (cdr (assoc ext office-reader-org-template--output-extensions)) ext))))

;;;; Engine access

(declare-function office-reader-word-dyn-open "office-reader-word-dyn")
(declare-function office-reader-word-dyn-execute "office-reader-word-dyn")
(declare-function office-reader-word-dyn-text "office-reader-word-dyn")
(declare-function office-reader-word-dyn-save "office-reader-word-dyn")

(defun office-reader-org-template--run (label execute doc id params)
  "Run the engine command ID with the plist PARAMS on DOC through EXECUTE.
LABEL names the engine in errors.  Return the parsed JSON answer."
  (condition-case err
      (let ((answer (funcall execute doc id
                             (and params (json-serialize params :null-object :null :false-object :false)))))
        (and (stringp answer) (not (string-empty-p answer)) (not (equal answer "null"))
             (json-parse-string answer :object-type 'plist :array-type 'array)))
    (rust-error (office-reader-org-template--error "%s: %s failed: %s" label id (error-message-string err)))))

;;;; Word

(cl-defstruct (office-reader-org-template--w (:constructor office-reader-org-template--make-w)
                                             (:copier nil))
  "A Word document being filled.
LEFT counts, per placeholder text, the ones left in the document (policy
`leave'), so that the first remaining occurrence stays the right one."
  doc ctx missing (left (make-hash-table :test #'equal)) (clips (make-hash-table :test #'equal)))

(defun office-reader-org-template--w-exec (w id &rest params)
  "Run word command ID with PARAMS on W's document; return the parsed answer."
  (office-reader-org-template--run "Word" #'office-reader-word-dyn-execute
                                   (office-reader-org-template--w-doc w) id params))

(defun office-reader-org-template--w-try (w id &rest params)
  "Like `office-reader-org-template--w-exec', but nil instead of an error."
  (condition-case nil (apply #'office-reader-org-template--w-exec w id params)
    (office-reader-org-template-error nil)))

(defun office-reader-org-template--w-find (w raw &optional ahead)
  "Select the first remaining RAW placeholder in the body of W, or return nil.
AHEAD others still precede it.  (A placeholder of a header or footer is not
in the body; `office-reader-org-template--w-global' fills those.)"
  (office-reader-org-template--w-try
   w "select.text" :text raw
   :occurrence (+ 1 (gethash raw (office-reader-org-template--w-left w) 0) (or ahead 0))))

(defun office-reader-org-template--w-select (w raw &optional ahead)
  "Select the first remaining RAW placeholder in the body of W; signal when absent."
  (or (office-reader-org-template--w-find w raw ahead)
      (office-reader-org-template--error
       "the template has no %s where the document text shows one; is it split by a field or a control?" raw)))

(defun office-reader-org-template--w-count (raw nodes)
  "How many of the placeholder tokens inside NODES (nested ones too) read RAW."
  (cl-flet ((is (token) (if (equal token raw) 1 0)))
    (cl-loop for node in nodes
             sum (pcase (car node)
                   ((or 'var 'img 'comment) (is (nth 1 node)))
                   ('section (+ (is (nth 1 node)) (is (nth 4 node))
                                (office-reader-org-template--w-count raw (nth 3 node))))
                   ('if (+ (is (nth 1 node)) (is (nth 6 node)) (is (nth 7 node))
                           (office-reader-org-template--w-count raw (nth 4 node))
                           (office-reader-org-template--w-count raw (nth 5 node))))
                   (_ 0)))))

(defun office-reader-org-template--w-path (selection key)
  "Paragraph path (a list) of the KEY end (`:anchor' or `:focus') of SELECTION."
  (append (plist-get (plist-get selection key) :path) nil))

(defun office-reader-org-template--w-pos (path offset)
  "Position plist in the body at PATH (a list) and OFFSET."
  (list :story "body" :path (vconcat path) :off offset))

(defun office-reader-org-template--w-next-paragraph (path)
  "Path of the paragraph after the one at PATH."
  (append (butlast path) (list (1+ (car (last path))))))

(defun office-reader-org-template--w-mode (open close raw-open)
  "Where the section markers OPEN and CLOSE (selections) sit: `inline', `paragraphs' or `row'.
RAW-OPEN names the opening marker in errors."
  (let ((a (office-reader-org-template--w-path open :anchor))
        (b (office-reader-org-template--w-path close :anchor)))
    (cond ((equal a b) 'inline)
          ((equal (butlast a) (butlast b)) 'paragraphs)
          ((and (>= (length a) 4) (>= (length b) 4) (equal (butlast a 2) (butlast b 2))) 'row)
          (t (office-reader-org-template--error
              "%s and its closing marker must sit in one paragraph run, one table cell or one table row" raw-open)))))

(defun office-reader-org-template--w-delete-token (w raw &optional ahead)
  "Delete the first remaining RAW of W."
  (office-reader-org-template--w-select w raw ahead)
  (office-reader-org-template--w-exec w "text.delete"))

(defun office-reader-org-template--w-remove-marker (w raw mode &optional ahead)
  "Remove the marker RAW; in MODE `paragraphs' a paragraph holding only it goes too."
  (office-reader-org-template--w-select w raw ahead)
  (if (and (eq mode 'paragraphs)
           (progn (office-reader-org-template--w-exec w "select.paragraph")
                  (equal (string-trim (or (plist-get (office-reader-org-template--w-exec w "edit.copy") :text) ""))
                         raw)))
      (office-reader-org-template--w-exec w "text.delete")
    (office-reader-org-template--w-select w raw ahead)
    (office-reader-org-template--w-exec w "text.delete")))

(defun office-reader-org-template--w-span-range (mode from to)
  "Anchor and focus positions spanning the markers FROM to TO (selections) in MODE."
  (pcase mode
    ('inline (cons (plist-get from :anchor) (plist-get to :focus)))
    (_ (let ((a (office-reader-org-template--w-path from :anchor))
             (b (office-reader-org-template--w-path to :anchor)))
         (cons (office-reader-org-template--w-pos a 0)
               (office-reader-org-template--w-pos (office-reader-org-template--w-next-paragraph b) 0))))))

(defun office-reader-org-template--w-delete-span (w mode from to)
  "Delete from the marker FROM through the marker TO (selections) of W in MODE."
  (pcase-let ((`(,anchor . ,focus) (office-reader-org-template--w-span-range mode from to)))
    (or (office-reader-org-template--w-try w "select.range" :anchor anchor :focus focus)
        (progn (office-reader-org-template--w-exec
                w "select.range" :anchor anchor :focus (plist-get to :focus))
               (office-reader-org-template--w-exec w "caret.end" :extend t)))
    (office-reader-org-template--w-exec w "text.delete")))

(defun office-reader-org-template--w-rich-html (w org)
  "HTML clipboard flavour of the Org text ORG, formatted by the exporter."
  (or (gethash org (office-reader-org-template--w-clips w))
      (puthash org (office-reader-org-template--rich-html (office-reader-org-template--w-ctx w) org)
               (office-reader-org-template--w-clips w))))

(defun office-reader-org-template--rich-html (ctx org)
  "Export the Org text ORG to a document with the exporter; return its HTML clipboard."
  (let* ((directory (make-temp-file "office-reader-org-template" t))
         (file (expand-file-name "rich.org" directory))
         docx)
    (unwind-protect
        (progn
          (with-temp-buffer
            (insert "#+OPTIONS: toc:nil num:nil\n" org)
            (let ((org-inhibit-startup t)) (org-mode))
            (setq buffer-file-name file)
            (setq default-directory (office-reader-org-template-ctx-directory ctx))
            (unwind-protect (setq docx (office-reader-org-export-to-file 'docx))
              (set-buffer-modified-p nil)
              (setq buffer-file-name nil)))
          (office-reader-require-module 'word)
          (let ((doc (office-reader-word-dyn-open docx)))
            (office-reader-org-template--run "Word" #'office-reader-word-dyn-execute doc "select.all" nil)
            (or (plist-get (office-reader-org-template--run "Word" #'office-reader-word-dyn-execute
                                                            doc "edit.copy" nil)
                           :html)
                (office-reader-org-template--error "the exporter gave no content for %s" org))))
      (delete-directory directory t))))

(defun office-reader-org-template--w-put-text (w text)
  "Replace the selection of W by TEXT."
  (if (string-empty-p text)
      (office-reader-org-template--w-exec w "text.delete")
    (apply #'office-reader-org-template--w-exec w "text.insert" :text text :raw t
           (and (string-match-p "\n" text) '(:paragraphs t)))))

(defun office-reader-org-template--w-picture-width (file)
  "Width in points of the picture FILE: its size, at most the text width."
  (min office-reader-org-export-text-width
       (* 0.75 (car (office-reader-org-export-image-size file)))))

(defun office-reader-org-template--w-var (w node scope)
  "Fill the variable placeholder NODE of W in SCOPE."
  (let* ((raw (nth 1 node)) (name (nth 2 node))
         (found (office-reader-org-template--resolve scope name))
         (value (cdr found)))
    (when (and (eq (car-safe value) :record) (assoc "body" (cadr value)))
      (setq value (cdr (assoc "body" (cadr value)))))
    (when (office-reader-org-template--w-find w raw)
      (cond
       ((and (null found) (eq (office-reader-org-template--w-missing w) 'leave))
        (cl-incf (gethash raw (office-reader-org-template--w-left w) 0)))
       ((null found) (office-reader-org-template--w-put-text w ""))
       ((eq (car-safe value) :rich)
        (office-reader-org-template--w-exec
         w "edit.paste" :html (office-reader-org-template--w-rich-html w (cadr value))))
       (t (office-reader-org-template--w-put-text
           w (office-reader-org-template--value-text value name)))))))

(defun office-reader-org-template--w-img (w node scope)
  "Fill the picture placeholder NODE of W in SCOPE."
  (let* ((raw (nth 1 node)) (name (nth 2 node))
         (file (office-reader-org-template--image-file scope name (office-reader-org-template--w-ctx w))))
    (when (office-reader-org-template--w-find w raw)
      (cond
       (file (office-reader-org-template--w-exec w "text.delete")
             (office-reader-org-template--w-exec
              w "insert.picture" :path file :alt name
              :width (office-reader-org-template--w-picture-width file)))
       ((eq (office-reader-org-template--w-missing w) 'leave)
        (cl-incf (gethash raw (office-reader-org-template--w-left w) 0)))
       (t (office-reader-org-template--w-put-text w ""))))))

(defun office-reader-org-template--w-frames (w node scope)
  "Frames of the section NODE of W, empty when its value is unknown or false."
  (pcase-let ((`(,value . ,origin)
               (office-reader-org-template--section-value
                scope (nth 2 node) (office-reader-org-template--w-ctx w)
                (office-reader-org-template--w-missing w))))
    (office-reader-org-template--frames value origin)))

(defun office-reader-org-template--w-section (w node scope)
  "Fill the section NODE of W in SCOPE: repeat its block once per record."
  (pcase-let* ((`(,_ ,open ,_name ,children ,close) node)
               (frames (office-reader-org-template--w-frames w node scope))
               (open-sel (office-reader-org-template--w-select w open))
               (close-sel (office-reader-org-template--w-select
                           w close (office-reader-org-template--w-count close children)))
               (mode (office-reader-org-template--w-mode open-sel close-sel open)))
    (cond
     ((null frames)
      (if (eq mode 'row)
          (progn (office-reader-org-template--w-select w open)
                 (office-reader-org-template--w-exec w "table.selectRow")
                 (office-reader-org-template--w-exec w "table.deleteRow"))
        (office-reader-org-template--w-delete-span w mode open-sel close-sel)))
     (t
      (when (cdr frames)
        (office-reader-org-template--w-replicate w mode open-sel close-sel (1- (length frames))))
      (dolist (frame frames)
        (office-reader-org-template--w-remove-marker w open mode)
        (office-reader-org-template--w-walk w children (cons frame scope))
        (office-reader-org-template--w-remove-marker w close mode))))))

(defun office-reader-org-template--w-replicate (w mode open close times)
  "Copy the block from the marker OPEN to CLOSE (selections) TIMES times after itself."
  (pcase mode
    ('row
     (office-reader-org-template--w-exec w "select.range" :anchor (plist-get open :anchor)
                                         :focus (plist-get open :anchor))
     (office-reader-org-template--w-exec w "table.selectRow")
     (office-reader-org-template--w-exec w "edit.copy")
     (dotimes (_ times)
       (office-reader-org-template--w-exec w "select.range" :anchor (plist-get open :anchor)
                                           :focus (plist-get open :anchor))
       (office-reader-org-template--w-exec w "edit.paste" :privateClipboard t)))
    (_
     (let ((anchor (car (office-reader-org-template--w-span-range mode open close)))
           (after (cdr (office-reader-org-template--w-span-range mode open close))))
       (when (and (eq mode 'paragraphs)
                  (not (office-reader-org-template--w-try
                        w "select.range" :anchor after :focus after)))
         (office-reader-org-template--w-exec w "select.range" :anchor (plist-get close :focus)
                                             :focus (plist-get close :focus))
         (office-reader-org-template--w-exec w "caret.end")
         (office-reader-org-template--w-exec w "text.newParagraph"))
       (let ((focus (if (eq mode 'inline) (plist-get close :focus) after)))
         (office-reader-org-template--w-exec w "select.range" :anchor anchor :focus focus)
         (office-reader-org-template--w-exec w "edit.copy")
         (office-reader-org-template--w-exec w "select.range" :anchor focus :focus focus)
         (dotimes (_ times)
           (office-reader-org-template--w-exec w "edit.paste" :privateClipboard t)))))))

(defun office-reader-org-template--w-if (w node scope)
  "Keep one branch of the condition NODE of W, evaluated in SCOPE."
  (pcase-let* ((`(,_ ,open ,name ,negate ,then ,else ,close ,else-raw) node)
               (value (car (office-reader-org-template--section-value
                            scope name (office-reader-org-template--w-ctx w)
                            (office-reader-org-template--w-missing w))))
               (on (eq (office-reader-org-template--truthy value) (not negate)))
               (open-sel (office-reader-org-template--w-select w open))
               (else-sel (and else-raw (office-reader-org-template--w-select
                                        w else-raw (office-reader-org-template--w-count else-raw then))))
               (close-sel (office-reader-org-template--w-select
                           w close (+ (office-reader-org-template--w-count close then)
                                      (office-reader-org-template--w-count close else))))
               (mode (office-reader-org-template--w-mode open-sel close-sel open)))
    (when (and (eq mode 'row) else-raw)
      (office-reader-org-template--error "%s cannot have an {{else}} inside a table row" open))
    (cond
     ((and (eq mode 'row) (not on))
      (office-reader-org-template--w-select w open)
      (office-reader-org-template--w-exec w "table.selectRow")
      (office-reader-org-template--w-exec w "table.deleteRow"))
     ((and on else-raw)
      (office-reader-org-template--w-delete-span w mode else-sel close-sel)
      (office-reader-org-template--w-remove-marker w open mode)
      (office-reader-org-template--w-walk w then scope))
     (on
      (office-reader-org-template--w-remove-marker w open mode)
      (office-reader-org-template--w-walk w then scope)
      (office-reader-org-template--w-remove-marker w close mode))
     (else-raw
      (office-reader-org-template--w-delete-span w mode open-sel else-sel)
      (office-reader-org-template--w-walk w else scope)
      (office-reader-org-template--w-remove-marker w close mode))
     (t (office-reader-org-template--w-delete-span w mode open-sel close-sel)))))

(defun office-reader-org-template--w-walk (w nodes scope)
  "Fill the placeholder NODES of W in document order in SCOPE."
  (dolist (node nodes)
    (pcase (car node)
      ('var (office-reader-org-template--w-var w node scope))
      ('img (office-reader-org-template--w-img w node scope))
      ('comment (office-reader-org-template--w-delete-token w (nth 1 node)))
      ('section (office-reader-org-template--w-section w node scope))
      ('if (office-reader-org-template--w-if w node scope)))))

(defun office-reader-org-template--w-entries (scope)
  "Alist (NAME . TEXT) of the scalar values of SCOPE: its text values and record fields."
  (let (entries)
    (dolist (frame (reverse scope))
      (dolist (entry frame)
        (unless (string-prefix-p "@" (format "%s" (car entry)))
          (pcase (cdr entry)
            ((pred stringp) (push (cons (car entry) (cdr entry)) entries))
            (`(:record ,alist)
             (dolist (field alist)
               (when (stringp (cdr field))
                 (push (cons (concat (car entry) "." (car field)) (cdr field)) entries))))))))
    entries))

(defun office-reader-org-template--w-regex-name (name)
  "Regexp matching the placeholder NAME with blanks inside the braces."
  (concat "\\{\\{\\s*" (replace-regexp-in-string "\\." "\\\\." name) "\\s*\\}\\}"))

(defun office-reader-org-template--w-regex-replacement (text)
  "TEXT as the replacement of a regexp replace."
  (replace-regexp-in-string "\n" "\\\\n" (replace-regexp-in-string "[$\\\\]" "\\\\\\&" text)))

(defun office-reader-org-template--w-global (w scope unescape)
  "Fill, wherever they are (headers, footers, notes, boxes), the values of SCOPE in W.
Also fill the content controls whose tag or title is a value's name, and with
UNESCAPE turn each `\\{{' into `{{'."
  (dolist (entry (office-reader-org-template--w-entries scope))
    (office-reader-org-template--w-exec
     w "edit.replaceAll" :text (office-reader-org-template--w-regex-name (car entry))
     :with (office-reader-org-template--w-regex-replacement (replace-regexp-in-string "\\$" "$$" (cdr entry)))
     :regex t :special :false)
    (when-let* ((control (office-reader-org-template--w-try w "developer.control" :control (car entry))))
      (office-reader-org-template--w-exec w "select.range" :anchor (plist-get control :start)
                                          :focus (plist-get control :end))
      (office-reader-org-template--w-put-selection w (cdr entry))))
  (when unescape
    (office-reader-org-template--w-exec
     w "edit.replaceAll" :text "\\\\\\{\\{" :with "{{" :regex t :special :false)))

(defun office-reader-org-template--w-put-selection (w text)
  "Replace the selection of W by TEXT."
  (if (string-empty-p text)
      (office-reader-org-template--w-exec w "text.delete")
    (office-reader-org-template--w-exec w "text.insert" :text text :raw t)))

(defun office-reader-org-template--w-merge-fields (w scopes)
  "Merge the «field» marks of W's document with the records of SCOPES.
The merged document replaces W's document."
  (let* ((text (office-reader-word-dyn-text (office-reader-org-template--w-doc w)))
         (names (let (found (pos 0))
                  (while (string-match "«\\([^»]+\\)»" text pos)
                    (cl-pushnew (match-string 1 text) found :test #'equal)
                    (setq pos (match-end 0)))
                  (nreverse found)))
         (file (make-temp-file "office-reader-org-template" nil ".docx")))
    (unwind-protect
        (progn
          (office-reader-org-template--w-exec
           w "mailings.recipients" :fields (vconcat names)
           :rows (vconcat
                  (mapcar
                   (lambda (scope)
                     (cl-loop for name in names
                              for found = (cdr (office-reader-org-template--resolve scope name))
                              append (list (intern (concat ":" name))
                                           (cond (found (office-reader-org-template--value-text found name))
                                                 ((eq (office-reader-org-template--w-missing w) 'error)
                                                  (office-reader-org-template--error
                                                   "the merge field «%s» has no Org source" name))
                                                 (t "")))))
                   scopes)))
          (office-reader-org-template--w-exec w "mailings.finish" :path file)
          (setf (office-reader-org-template--w-doc w) (office-reader-word-dyn-open file)))
      (ignore-errors (delete-file file)))))

(defun office-reader-org-template--w-copy-body (w times)
  "Append TIMES copies of W's body, each after a page break."
  (office-reader-org-template--w-exec w "select.all")
  (office-reader-org-template--w-exec w "edit.copy")
  (dotimes (_ times)
    (office-reader-org-template--w-exec w "caret.docEnd")
    (office-reader-org-template--w-exec w "insert.pageBreak")
    (office-reader-org-template--w-exec w "edit.paste" :privateClipboard t)))

(defun office-reader-org-template--missing-policy (ctx)
  "What an unknown placeholder does under CTX."
  (or (plist-get (office-reader-org-template-ctx-options ctx) :missing)
      office-reader-org-template-missing))

(defun office-reader-org-template--fill-word (template output ctx scopes)
  "Fill the Word TEMPLATE for SCOPES (one per document copy) and save it as OUTPUT."
  (office-reader-require-module 'word)
  (let* ((doc (office-reader-word-dyn-open template))
         (w (office-reader-org-template--make-w
             :doc doc :ctx ctx :missing (office-reader-org-template--missing-policy ctx)))
         (text (office-reader-word-dyn-text doc))
         (tree (office-reader-org-template--parse text))
         (merge-fields (string-match-p "«[^»]+»" text)))
    (when (member (downcase (file-name-extension template)) '("dotx" "dotm" "ott"))
      (office-reader-org-template--w-exec w "file.newFromTemplate" :path template))
    (unless merge-fields
      (when (cdr scopes)
        (office-reader-org-template--w-copy-body w (1- (length scopes)))))
    (dolist (scope (if merge-fields (list (car (last scopes))) scopes))
      (office-reader-org-template--w-walk w tree scope))
    (office-reader-org-template--w-global
     w (if (cdr scopes) (office-reader-org-template--global-scope ctx) (car scopes))
     (cl-some (lambda (node) (eq (car node) 'escape)) (office-reader-org-template--scan text)))
    (when merge-fields
      (office-reader-org-template--w-merge-fields w scopes))
    (make-directory (file-name-directory output) t)
    (condition-case err
        (office-reader-word-dyn-save (office-reader-org-template--w-doc w) output)
      (rust-error (office-reader-org-template--error "cannot write %s: %s" output (error-message-string err))))
    output))

;;;; PowerPoint

(declare-function office-reader-deck-dyn-open "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-execute "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-count "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-save "office-reader-deck-dyn")

(cl-defstruct (office-reader-org-template--d (:constructor office-reader-org-template--make-d)
                                             (:copier nil))
  "A presentation being filled."
  doc ctx missing)

(defun office-reader-org-template--d-exec (d id &rest params)
  "Run deck command ID with PARAMS on D's presentation; return the parsed answer."
  (office-reader-org-template--run "Deck" #'office-reader-deck-dyn-execute
                                   (office-reader-org-template--d-doc d) id params))

(defun office-reader-org-template--d-slide (d index)
  "Slide INDEX of D made current, and what it holds: a plist of its inspection."
  (office-reader-org-template--d-exec d "slide.go" :index index)
  (office-reader-org-template--d-exec d "slide.inspect" :index index))

(defun office-reader-org-template--d-containers (slide)
  "Text containers of the inspected SLIDE: plists with :text and :id/:cell or :notes."
  (let (found)
    (dolist (shape (append (plist-get slide :shapes) nil))
      (let ((text (plist-get shape :text)) (table (plist-get shape :table)))
        (when (and (stringp text) (not (string-empty-p text)))
          (push (list :id (plist-get shape :id) :text text :box (plist-get shape :box)) found))
        (when table
          (cl-loop for row across (plist-get table :cells) for r from 0
                   do (cl-loop for cell across row for c from 0
                               do (unless (string-empty-p cell)
                                    (push (list :id (plist-get shape :id) :cell (list r c) :text cell) found)))))))
    (let ((notes (plist-get slide :notes)))
      (when (and (stringp notes) (not (string-empty-p notes)))
        (push (list :notes t :text notes) found)))
    (nreverse found)))

(defun office-reader-org-template--d-matches (d slide-index raw)
  "Matches of the text RAW on slide SLIDE-INDEX of D, last in the text first."
  (let ((all (append (office-reader-org-template--d-exec d "text.find" :text raw :matchCase t) nil)))
    (sort (cl-remove-if-not (lambda (m) (eql (plist-get m :slide) slide-index)) all)
          (lambda (a b)
            (or (> (or (plist-get a :para) 0) (or (plist-get b :para) 0))
                (and (eql (plist-get a :para) (plist-get b :para))
                     (> (plist-get a :start) (plist-get b :start))))))))

(defun office-reader-org-template--d-replace (d slide-index raw with)
  "Replace every RAW on slide SLIDE-INDEX of D by WITH, keeping run formatting."
  (dolist (match (office-reader-org-template--d-matches d slide-index raw))
    (office-reader-org-template--d-exec d "text.replace" :text raw :with with :matchCase t :at match)))

(defun office-reader-org-template--d-structure-p (tree)
  "Whether the parse TREE has a section or a condition."
  (cl-some (lambda (node) (memq (car node) '(section if))) tree))

(defun office-reader-org-template--d-blank-p (nodes)
  "Whether NODES hold no text but blanks."
  (cl-every (lambda (node) (and (eq (car node) 'text) (string-blank-p (nth 1 node)))) nodes))

(defun office-reader-org-template--d-set-text (d container text)
  "Replace the whole text of CONTAINER of D's current slide by TEXT."
  (cond ((plist-get container :notes)
         (office-reader-org-template--d-exec d "slide.notes" :text text))
        ((plist-get container :cell)
         (office-reader-org-template--d-exec d "text.set" :id (plist-get container :id)
                                             :cell (vconcat (plist-get container :cell)) :text text))
        (t (office-reader-org-template--d-exec d "text.set" :id (plist-get container :id) :text text))))

(defun office-reader-org-template--d-picture (d container name scope)
  "Put the picture of {{img:NAME}} where the shape CONTAINER is, and delete the shape."
  (let ((file (office-reader-org-template--image-file scope name (office-reader-org-template--d-ctx d))))
    (unless file
      (office-reader-org-template--error "no picture for {{img:%s}}" name))
    (pcase-let* ((`(,x ,y ,w ,h) (append (plist-get container :box) nil))
                 (`(,pw . ,ph) (office-reader-org-export-image-size file))
                 (scale (min (/ w (float pw)) (/ h (float ph))))
                 (iw (* pw scale)) (ih (* ph scale)))
      (office-reader-org-template--d-exec
       d "insert.picture" :path file
       :rect (vector (+ x (/ (- w iw) 2)) (+ y (/ (- h ih) 2)) iw ih))
      (office-reader-org-template--d-exec d "edit.delete" :ids (vector (plist-get container :id))))))

(defun office-reader-org-template--d-fill-containers (d index scope)
  "Fill the placeholders of every text container of slide INDEX of D in SCOPE."
  (let ((ctx (office-reader-org-template--d-ctx d))
        (missing (office-reader-org-template--d-missing d)))
    (dolist (container (office-reader-org-template--d-containers
                        (office-reader-org-template--d-slide d index)))
      (let* ((text (plist-get container :text))
             (tree (and (string-match-p "{{" text) (office-reader-org-template--parse text))))
        (cond
         ((null tree))
         ((and (not (plist-get container :cell)) (not (plist-get container :notes))
               (cl-every (lambda (n) (or (eq (car n) 'img) (and (eq (car n) 'text) (string-blank-p (nth 1 n)))))
                         tree)
               (assq 'img tree))
          (office-reader-org-template--d-picture d container (nth 2 (assq 'img tree)) scope))
         ((office-reader-org-template--d-structure-p tree)
          (office-reader-org-template--d-set-text
           d container (office-reader-org-template--render-nodes tree scope ctx missing)))
         (t
          (dolist (node tree)
            (when (memq (car node) '(var escape comment))
              (let ((with (office-reader-org-template--render-nodes (list node) scope ctx missing)))
                (unless (equal with (nth 1 node))
                  (office-reader-org-template--d-replace d index (nth 1 node) with)))))))))))

(defun office-reader-org-template--d-row-loop (rows)
  "The row loop in ROWS (lists of cell texts): (ROW OPEN-RAW CLOSE-RAW NAME) or nil.
A loop is a row whose cells hold `{{#name}}' and, in this or a later cell, `{{/name}}'."
  (cl-loop for cells in rows for r from 0
           thereis (let ((tokens (cl-loop for cell in cells append (office-reader-org-template--scan cell))))
                     (when-let* ((open (cl-find 'section-open tokens :key #'car))
                                 (close (cl-find-if (lambda (n) (and (eq (car n) 'section-close)
                                                                     (equal (nth 2 n) (nth 2 open))))
                                                    tokens)))
                       (list r (nth 1 open) (nth 1 close) (nth 2 open))))))

(defun office-reader-org-template--d-fill-table-rows (d index scope)
  "Repeat the table rows of slide INDEX of D that hold a `{{#name}}' ... `{{/name}}' loop."
  (let ((ctx (office-reader-org-template--d-ctx d))
        (missing (office-reader-org-template--d-missing d)))
    (dolist (shape (append (plist-get (office-reader-org-template--d-slide d index) :shapes) nil))
      (when-let* ((table (plist-get shape :table)))
        (let ((id (plist-get shape :id)))
          (while-let ((rows (mapcar (lambda (row) (append row nil)) (append (plist-get table :cells) nil)))
                      (loop (office-reader-org-template--d-row-loop rows)))
            (pcase-let* ((`(,r ,open ,close ,name) loop)
                         (`(,value . ,origin) (office-reader-org-template--section-value scope name ctx missing))
                         (frames (office-reader-org-template--frames value origin))
                         (cells (nth r rows)))
              (if (null frames)
                  (office-reader-org-template--d-exec d "table.deleteRow" :row r :id id)
                (dotimes (_ (1- (length frames)))
                  (office-reader-org-template--d-exec d "table.insertRowBelow" :row r :id id))
                (cl-loop for frame in frames for row from r
                         do (cl-loop for cell in cells for c from 0
                                     do (office-reader-org-template--d-exec
                                         d "text.set" :id id :cell (vector row c)
                                         :text (office-reader-org-template--render-string
                                                (string-replace close "" (string-replace open "" cell))
                                                (cons frame scope) ctx missing)))))
              (setq table (plist-get (cl-find id (append (plist-get (office-reader-org-template--d-slide d index) :shapes) nil)
                                              :key (lambda (s) (plist-get s :id)))
                                     :table)))))))))

(defun office-reader-org-template--d-slide-tree (tree)
  "TREE of a slide's text with its marker nodes made to enclose the rest, as they do the slide."
  (let ((markers (cl-remove-if-not
                  (lambda (node)
                    (or (and (eq (car node) 'section) (office-reader-org-template--d-blank-p (nth 3 node)))
                        (and (eq (car node) 'if) (office-reader-org-template--d-blank-p (nth 4 node))
                             (office-reader-org-template--d-blank-p (nth 5 node)))))
                  tree))
        (rest nil))
    (setq rest (cl-remove-if (lambda (node) (memq node markers)) tree))
    (dolist (marker (reverse markers))
      (setq rest (list (if (eq (car marker) 'section)
                           (append (cl-subseq marker 0 3) (list rest) (nthcdr 4 marker))
                         (append (cl-subseq marker 0 4) (list rest (nth 5 marker)) (nthcdr 6 marker))))))
    rest))

(defun office-reader-org-template--d-slide-markers (d index)
  "Top-level section and condition nodes of slide INDEX of D that hold nothing: they mark the slide."
  (let* ((containers (office-reader-org-template--d-containers (office-reader-org-template--d-slide d index)))
         (text (mapconcat (lambda (c) (plist-get c :text)) containers "\n")))
    (cl-remove-if-not
     (lambda (node)
       (or (and (eq (car node) 'section) (office-reader-org-template--d-blank-p (nth 3 node)))
           (and (eq (car node) 'if) (office-reader-org-template--d-blank-p (nth 4 node))
                (office-reader-org-template--d-blank-p (nth 5 node)))))
     (and (string-match-p "{{" text) (office-reader-org-template--parse text)))))

(defun office-reader-org-template--d-fill-slide (d index scope)
  "Fill slide INDEX of D in SCOPE.  Return the number of slides it became."
  (let ((ctx (office-reader-org-template--d-ctx d))
        (missing (office-reader-org-template--d-missing d))
        (frames (list nil)) keep)
    (setq keep t)
    (dolist (marker (office-reader-org-template--d-slide-markers d index))
      (pcase (car marker)
        ('if (let ((value (car (office-reader-org-template--section-value scope (nth 2 marker) ctx missing))))
               (unless (eq (office-reader-org-template--truthy value) (not (nth 3 marker)))
                 (setq keep nil))
               (dolist (raw (delq nil (list (nth 1 marker) (nth 6 marker) (nth 7 marker))))
                 (office-reader-org-template--d-replace d index raw ""))))
        ('section
         (pcase-let ((`(,value . ,origin) (office-reader-org-template--section-value scope (nth 2 marker) ctx missing)))
           (setq frames (office-reader-org-template--frames value origin))
           (dolist (raw (list (nth 1 marker) (nth 4 marker)))
             (office-reader-org-template--d-replace d index raw ""))))))
    (cond
     ((or (not keep) (null frames))
      (office-reader-org-template--d-exec d "slide.delete" :index index)
      0)
     (t
      (dotimes (_ (1- (length frames)))
        (office-reader-org-template--d-exec d "slide.duplicate" :index index))
      (cl-loop for frame in frames for i from index
               do (let ((scope (if frame (cons frame scope) scope)))
                    (office-reader-org-template--d-fill-table-rows d i scope)
                    (office-reader-org-template--d-fill-containers d i scope)))
      (length frames)))))

(defun office-reader-org-template--fill-deck (template output ctx scopes)
  "Fill the PowerPoint TEMPLATE for SCOPES and save it as OUTPUT."
  (office-reader-require-module 'deck)
  (let* ((doc (office-reader-deck-dyn-open template))
         (d (office-reader-org-template--make-d
             :doc doc :ctx ctx :missing (office-reader-org-template--missing-policy ctx)))
         (count (office-reader-deck-dyn-slide-count doc))
         (index 0))
    (dotimes (_ (1- (length scopes)))
      (office-reader-org-template--d-exec d "slide.reuse" :path template :keepFormatting t
                                          :at (office-reader-deck-dyn-slide-count doc)))
    (dolist (scope scopes)
      (dotimes (_ count)
        (cl-incf index (office-reader-org-template--d-fill-slide d index scope))))
    (make-directory (file-name-directory output) t)
    (if (equal (downcase (file-name-extension output)) "pdf")
        (office-reader-org-template--d-exec d "file.export" :path output :format "pdf")
      (condition-case err
          (office-reader-deck-dyn-save doc output)
        (rust-error (office-reader-org-template--error "cannot write %s: %s" output (error-message-string err)))))
    output))

;;;; Excel

(declare-function office-reader-grid-dyn-open "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-execute "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-sheets "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-save "office-reader-grid-dyn")

(cl-defstruct (office-reader-org-template--g (:constructor office-reader-org-template--make-g)
                                             (:copier nil))
  "A workbook being filled."
  doc ctx missing)

(defun office-reader-org-template--g-exec (g id &rest params)
  "Run grid command ID with PARAMS on G's workbook; return the parsed answer."
  (office-reader-org-template--run "Grid" #'office-reader-grid-dyn-execute
                                   (office-reader-org-template--g-doc g) id params))

(defun office-reader-org-template--g-column (n)
  "Column letters of the 0-based column N."
  (let (letters)
    (setq n (1+ n))
    (while (> n 0)
      (push (+ ?A (mod (1- n) 26)) letters)
      (setq n (/ (1- n) 26)))
    (concat letters)))

(defun office-reader-org-template--g-column-index (letters)
  "0-based column of the column LETTERS."
  (1- (cl-reduce (lambda (acc ch) (+ (* acc 26) (- ch ?A -1))) letters :initial-value 0)))

(defun office-reader-org-template--g-read (g)
  "The used range of G's active sheet: plist :row :column (0-based top left) and :rows."
  (let* ((answer (office-reader-org-template--g-exec g "sheet.read" :formulas t))
         (range (plist-get answer :range)))
    (when (and (stringp range) (string-match "\\`\\([A-Z]+\\)\\([0-9]+\\)" range))
      (list :column (office-reader-org-template--g-column-index (match-string 1 range))
            :row (1- (string-to-number (match-string 2 range)))
            :rows (mapcar (lambda (row) (append row nil)) (append (plist-get answer :values) nil))))))

(defun office-reader-org-template--g-cell-name (column row)
  "A1 name of the 0-based COLUMN and ROW."
  (format "%s%d" (office-reader-org-template--g-column column) (1+ row)))

(defun office-reader-org-template--g-row-structure (cells)
  "The section or condition that opens and closes inside one row of CELLS, or nil.
Return (KIND NAME OPEN-RAW CLOSE-RAW) with KIND `section', `if' or `unless'."
  (let ((tokens (cl-loop for cell in cells when (stringp cell)
                         append (office-reader-org-template--scan cell))))
    (or (when-let* ((open (cl-find 'section-open tokens :key #'car))
                    (close (cl-find-if (lambda (n) (and (eq (car n) 'section-close) (equal (nth 2 n) (nth 2 open))))
                                       tokens)))
          (list 'section (nth 2 open) (nth 1 open) (nth 1 close)))
        (when-let* ((open (cl-find 'if-open tokens :key #'car))
                    (close (cl-find 'if-close tokens :key #'car)))
          (list (if (nth 3 open) 'unless 'if) (nth 2 open) (nth 1 open) (nth 1 close))))))

(defun office-reader-org-template--g-render-cell (cell scope ctx missing &optional strip)
  "CELL rendered in SCOPE (numbers stay); STRIP lists placeholder texts removed first."
  (if (not (and (stringp cell) (string-match-p "{{" cell)))
      cell
    (dolist (raw strip) (setq cell (string-replace raw "" cell)))
    (let ((text (office-reader-org-template--render-string cell scope ctx missing)))
      (if (and (string-match-p "\\`{{[^{}]+}}\\'" cell) (string-match-p "\\`-?[0-9]+\\(\\.[0-9]+\\)?\\'" text))
          (string-to-number text)
        text))))

(defun office-reader-org-template--g-write-row (g column row cells)
  "Write CELLS (values) along ROW of G's active sheet from COLUMN."
  (office-reader-org-template--g-exec
   g "range.setValues" :range (office-reader-org-template--g-cell-name column row)
   :values (vector (vconcat (mapcar (lambda (cell) (if (null cell) "" cell)) cells)))))

(defun office-reader-org-template--g-loop-rows (g scope)
  "Repeat or drop the rows of G's active sheet that hold a section or a condition."
  (let* ((ctx (office-reader-org-template--g-ctx g))
         (missing (office-reader-org-template--g-missing g))
         (sheet (office-reader-org-template--g-read g)))
    (when sheet
      (let ((column (plist-get sheet :column)) (top (plist-get sheet :row)))
        (cl-loop
         for cells in (reverse (plist-get sheet :rows))
         for row downfrom (+ top (length (plist-get sheet :rows)) -1)
         do (when-let* ((structure (office-reader-org-template--g-row-structure cells)))
              (pcase-let* ((`(,kind ,name ,open ,close) structure)
                           (value-origin (office-reader-org-template--section-value scope name ctx missing))
                           (frames (if (eq kind 'section)
                                       (office-reader-org-template--frames (car value-origin) (cdr value-origin))
                                     (and (eq (office-reader-org-template--truthy (car value-origin))
                                              (not (eq kind 'unless)))
                                          (list nil)))))
                (if (null frames)
                    (office-reader-org-template--g-exec g "home.deleteRows" :rows (format "%d:%d" (1+ row) (1+ row)))
                  (when (cdr frames)
                    (office-reader-org-template--g-exec
                     g "home.insertRows" :rows (format "%d:%d" (+ row 2) (+ row (length frames))))
                    (office-reader-org-template--g-exec
                     g "edit.copy" :range (format "%s:%s" (office-reader-org-template--g-cell-name column row)
                                                  (office-reader-org-template--g-cell-name (+ column (length cells) -1) row)))
                    (dotimes (i (1- (length frames)))
                      (office-reader-org-template--g-exec
                       g "edit.paste" :at (office-reader-org-template--g-cell-name column (+ row 1 i)))))
                  (cl-loop for frame in frames for r from row
                           do (office-reader-org-template--g-write-row
                               g column r
                               (mapcar (lambda (cell)
                                         (office-reader-org-template--g-render-cell
                                          cell (if frame (cons frame scope) scope) ctx missing (list open close)))
                                       cells)))))))))))

(defun office-reader-org-template--g-fill-cells (g scope)
  "Fill the placeholders left in the cells of G's active sheet in SCOPE."
  (let* ((ctx (office-reader-org-template--g-ctx g))
         (missing (office-reader-org-template--g-missing g))
         (sheet (office-reader-org-template--g-read g)))
    (when sheet
      (cl-loop for cells in (plist-get sheet :rows) for row from (plist-get sheet :row)
               do (cl-loop for cell in cells for column from (plist-get sheet :column)
                           do (when (and (stringp cell) (string-match-p "{{" cell))
                                (let ((tree (office-reader-org-template--parse cell)))
                                  (if-let* ((img (and (cl-every (lambda (n) (or (eq (car n) 'img)
                                                                                (and (eq (car n) 'text) (string-blank-p (nth 1 n)))))
                                                                tree)
                                                      (assq 'img tree))))
                                      (office-reader-org-template--g-picture g column row (nth 2 img) scope)
                                    (office-reader-org-template--g-write-row
                                     g column row
                                     (list (office-reader-org-template--g-render-cell cell scope ctx missing)))))))))))

(defun office-reader-org-template--g-picture (g column row name scope)
  "Replace the cell at COLUMN and ROW of G by the picture {{img:NAME}}."
  (let ((file (office-reader-org-template--image-file scope name (office-reader-org-template--g-ctx g))))
    (unless file (office-reader-org-template--error "no picture for {{img:%s}}" name))
    (pcase-let* ((`(,pw . ,ph) (office-reader-org-export-image-size file))
                 (scale (min 1.0 (/ 200.0 pw))))
      (office-reader-org-template--g-write-row g column row (list ""))
      (office-reader-org-template--g-exec
       g "insert.picture" :path file :at (office-reader-org-template--g-cell-name column row)
       :width (* pw scale) :height (* ph scale) :alt name))))

(defun office-reader-org-template--g-sheet-names (g)
  "Names of the sheets of G."
  (mapcar (lambda (sheet) (aref sheet 0))
          (append (office-reader-grid-dyn-sheets (office-reader-org-template--g-doc g)) nil)))

(defun office-reader-org-template--fill-grid (template output ctx scopes)
  "Fill the Excel TEMPLATE for SCOPES (one set of sheets each) and save it as OUTPUT."
  (office-reader-require-module 'grid)
  (let* ((doc (office-reader-grid-dyn-open template))
         (g (office-reader-org-template--make-g
             :doc doc :ctx ctx :missing (office-reader-org-template--missing-policy ctx)))
         (names (office-reader-org-template--g-sheet-names g))
         (jobs (if (cdr scopes)
                   (cl-loop for scope in scopes for k from 1
                            append (mapcar (lambda (name) (list name k scope)) names))
                 (mapcar (lambda (name) (list name nil (car scopes))) names))))
    (when (cdr scopes)
      (dolist (name names)
        (dotimes (k (1- (length scopes)))
          (office-reader-org-template--g-exec
           g "sheet.move" :sheet name :to (length (office-reader-org-template--g-sheet-names g)) :copy t)
          (let ((copy (car (last (office-reader-org-template--g-sheet-names g)))))
            (office-reader-org-template--g-exec g "sheet.rename" :sheet copy :name (format "%s %d" name (+ k 2)))))
        (office-reader-org-template--g-exec g "sheet.rename" :sheet name :name (format "%s 1" name))))
    (dolist (job jobs)
      (pcase-let ((`(,name ,k ,scope) job))
        (office-reader-org-template--g-exec g "sheet.activate" :sheet (if k (format "%s %d" name k) name))
        (office-reader-org-template--g-loop-rows g scope)
        (office-reader-org-template--g-fill-cells g scope)))
    (office-reader-org-template--g-exec g "sheet.activate" :sheet 0)
    (make-directory (file-name-directory output) t)
    (pcase (downcase (file-name-extension output))
      ("pdf" (office-reader-org-template--g-exec g "file.exportPdf" :path output :sheets "all"))
      (ext (condition-case err
               (office-reader-grid-dyn-save doc output ext)
             (rust-error (office-reader-org-template--error "cannot write %s: %s" output (error-message-string err))))))
    output))

;;;; Hangul

(declare-function office-reader-hwp-dyn-open "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-execute "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-text "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-save "office-reader-hwp-dyn")

(defvar office-reader-org-template--lenient nil
  "Non-nil while reporting: a template the engine cannot fill is described, not refused.")

(defun office-reader-org-template--hwp-check (tree template)
  "Signal when the parse TREE of the Hangul TEMPLATE uses what the engine cannot fill."
  (dolist (node tree)
    (when (and (not office-reader-org-template--lenient) (memq (car node) '(section if img)))
      (office-reader-org-template--error
       "%s: %s cannot be filled in a Hangul document (the engine replaces text only; repeat, condition and picture need Word, PowerPoint or Excel templates)"
       (file-name-nondirectory template) (nth 1 node)))))

(defun office-reader-org-template--fill-hwp (template output ctx scopes)
  "Fill the Hangul TEMPLATE for the one scope of SCOPES and save it as OUTPUT."
  (when (cdr scopes)
    (office-reader-org-template--error
     "%s: a combined merge needs a Word, PowerPoint or Excel template; give #+MERGE_OUTPUT: instead"
     (file-name-nondirectory template)))
  (unless (member (downcase (file-name-extension output)) '("hwp" "hwpx"))
    (office-reader-org-template--error "%s: a Hangul template writes .hwp or .hwpx, not %s"
                                       (file-name-nondirectory template) (file-name-nondirectory output)))
  (office-reader-require-module 'hwp)
  (let* ((doc (office-reader-hwp-dyn-open template nil))
         (tree (office-reader-org-template--parse (office-reader-hwp-dyn-text doc)))
         (scope (car scopes))
         (missing (office-reader-org-template--missing-policy ctx))
         (done nil))
    (office-reader-org-template--hwp-check tree template)
    (dolist (node tree)
      (when (and (memq (car node) '(var escape comment)) (not (member (nth 1 node) done)))
        (push (nth 1 node) done)
        (let ((with (office-reader-org-template--render-nodes (list node) scope ctx missing)))
          (unless (equal with (nth 1 node))
            (office-reader-org-template--run
             "Hangul" #'office-reader-hwp-dyn-execute doc "edit:replace-all"
             (list :query (nth 1 node) :replacement with :case_sensitive t))))))
    (make-directory (file-name-directory output) t)
    (condition-case err
        (office-reader-hwp-dyn-save doc output (downcase (file-name-extension output)))
      (rust-error (office-reader-org-template--error "cannot write %s: %s" output (error-message-string err))))
    output))

;;;; Plans: what to generate

(defconst office-reader-org-template--formats
  '(("docx" . word) ("dotx" . word) ("docm" . word) ("dotm" . word) ("odt" . word) ("ott" . word)
    ("pptx" . deck) ("potx" . deck) ("pptm" . deck) ("potm" . deck)
    ("xlsx" . grid) ("xltx" . grid) ("xlsm" . grid) ("xltm" . grid)
    ("hwpx" . hwp) ("hwp" . hwp))
  "Engine of each template file extension.")

(defun office-reader-org-template--format (file)
  "Engine symbol (`word', `deck', `grid' or `hwp') for the template FILE."
  (or (cdr (assoc (downcase (or (file-name-extension file) "")) office-reader-org-template--formats))
      (office-reader-org-template--error
       "%s is not a template format (one of %s)" file
       (mapconcat #'car office-reader-org-template--formats " "))))

(defun office-reader-org-template--plan (ctx)
  "The documents the jobs of CTX produce: a list of plists.
Each has :template, :output and :scopes (one per record the document holds)."
  (let* ((directory (office-reader-org-template-ctx-directory ctx))
         (merge (office-reader-org-template-ctx-merge ctx))
         (global (office-reader-org-template--global-scope ctx))
         (records (and (plist-get merge :source)
                       (office-reader-org-template--merge-records ctx (plist-get merge :source))))
         (count (length records))
         (scopes (cl-loop for record in records for i from 1
                          collect (office-reader-org-template--record-scope ctx record i count)))
         plan)
    (unless (office-reader-org-template-ctx-jobs ctx)
      (office-reader-org-template--error "no #+TEMPLATE: in the Org buffer"))
    (when (and merge (not (plist-get merge :output)) (not (plist-get merge :combine)))
      (office-reader-org-template--error "#+MERGE_SOURCE: needs #+MERGE_OUTPUT: or #+MERGE_COMBINE:"))
    (when (and (plist-get merge :output) (not (plist-get merge :source)))
      (office-reader-org-template--error "#+MERGE_OUTPUT: needs #+MERGE_SOURCE:"))
    (dolist (job (office-reader-org-template-ctx-jobs ctx))
      (let* ((template (expand-file-name (plist-get job :template) directory))
             (default (office-reader-org-template--default-output
                       (or (office-reader-org-template-ctx-file ctx)
                           (expand-file-name "template-output.org" directory))
                       template))
             (output (if (plist-get job :output)
                         (let ((office-reader-org-template--value-transform
                                #'office-reader-org-template--safe-file-part))
                           (expand-file-name (office-reader-org-template--render-string
                                              (plist-get job :output) global ctx 'error)
                                             directory))
                       default)))
        (unless (file-regular-p template)
          (office-reader-org-template--error "template %s does not exist" template))
        (office-reader-org-template--format template)
        (when (equal (file-truename output) (file-truename template))
          (office-reader-org-template--error "the output %s would overwrite its template" output))
        (cond
         ((not merge) (push (list :template template :output output :scopes (list global)) plan))
         (t
          (when (plist-get merge :output)
            (cl-mapc (lambda (file scope)
                       (push (list :template template :output file :scopes (list scope)) plan))
                     (office-reader-org-template--merge-outputs ctx records (plist-get merge :output) directory)
                     scopes))
          (when (plist-get merge :combine)
            (push (list :template template :output output :scopes scopes) plan))))))
    (nreverse plan)))

(defun office-reader-org-template--template-trees (template)
  "Parse trees of the placeholder text of TEMPLATE, one per place that holds some."
  (pcase (office-reader-org-template--format template)
    ('word (office-reader-require-module 'word)
           (list (office-reader-org-template--parse
                  (office-reader-word-dyn-text (office-reader-word-dyn-open template)))))
    ('deck (office-reader-require-module 'deck)
           (let* ((doc (office-reader-deck-dyn-open template))
                  (d (office-reader-org-template--make-d :doc doc)))
             (cl-loop for i below (office-reader-deck-dyn-slide-count doc)
                      collect (office-reader-org-template--d-slide-tree
                               (office-reader-org-template--parse
                                (mapconcat (lambda (c) (plist-get c :text))
                                           (office-reader-org-template--d-containers
                                            (office-reader-org-template--d-slide d i))
                                           "\n"))))))
    ('grid (office-reader-require-module 'grid)
           (let* ((doc (office-reader-grid-dyn-open template))
                  (g (office-reader-org-template--make-g :doc doc)))
             (cl-loop for name in (office-reader-org-template--g-sheet-names g)
                      append (progn
                               (office-reader-org-template--g-exec g "sheet.activate" :sheet name)
                               (let ((sheet (office-reader-org-template--g-read g)))
                                 (cl-loop for cells in (plist-get sheet :rows)
                                          for text = (mapconcat (lambda (cell) (if (stringp cell) cell "")) cells "\t")
                                          when (string-match-p "{{" text)
                                          collect (office-reader-org-template--parse text)))))))
    ('hwp (office-reader-require-module 'hwp)
          (let ((tree (office-reader-org-template--parse
                       (office-reader-hwp-dyn-text (office-reader-hwp-dyn-open template nil)))))
            (office-reader-org-template--hwp-check tree template)
            (list tree)))))

(defun office-reader-org-template--check-plan (ctx plan)
  "Signal one error listing every unknown placeholder of the templates of PLAN.
Nothing is checked under the `leave' and `empty' policies."
  (when (eq (office-reader-org-template--missing-policy ctx) 'error)
    (let (problems)
      (dolist (template (delete-dups (mapcar (lambda (item) (plist-get item :template)) plan)))
        (let* ((scope (car (plist-get (cl-find template plan :key (lambda (i) (plist-get i :template))
                                               :test #'equal)
                                      :scopes)))
               (names (delete-dups
                       (cl-loop for tree in (office-reader-org-template--template-trees template)
                                append (cl-loop for entry in (office-reader-org-template--validate-tree tree ctx scope)
                                                when (eq (plist-get entry :status) 'missing)
                                                collect (format "{{%s}}" (plist-get entry :placeholder)))))))
          (when names
            (push (format "%s: unknown %s" (file-name-nondirectory template) (string-join names ", ")) problems))))
      (when problems
        (office-reader-org-template--error
         "no Org source gives a value to %s (set #+TEMPLATE_MISSING: leave or empty to allow it)"
         (string-join (nreverse problems) "; "))))))

(defun office-reader-org-template--stale-p (ctx item)
  "Whether the output of the plan ITEM of CTX is missing or older than its inputs."
  (let ((output (plist-get item :output)))
    (or (not (file-exists-p output))
        (cl-some (lambda (input) (and input (file-newer-than-file-p input output)))
                 (list (office-reader-org-template-ctx-file ctx) (plist-get item :template))))))

(defun office-reader-org-template--fill (item ctx)
  "Generate the plan ITEM under CTX and return its output file."
  (let ((template (plist-get item :template))
        (output (plist-get item :output)))
    (make-directory (file-name-directory output) t)
    (pcase (office-reader-org-template--format template)
      ('word (office-reader-org-template--fill-word template output ctx (plist-get item :scopes)))
      ('deck (office-reader-org-template--fill-deck template output ctx (plist-get item :scopes)))
      ('grid (office-reader-org-template--fill-grid template output ctx (plist-get item :scopes)))
      ('hwp (office-reader-org-template--fill-hwp template output ctx (plist-get item :scopes))))))

(defun office-reader-org-template--run-plan (ctx plan only-stale)
  "Generate the documents of PLAN under CTX; return an alist (FILE . `written' or `current').
With ONLY-STALE, an output newer than the Org file and the template stays."
  (let ((todo (if only-stale
                  (cl-remove-if-not (lambda (item) (office-reader-org-template--stale-p ctx item)) plan)
                plan)))
    (office-reader-org-template--check-plan ctx todo)
    (mapcar (lambda (item)
              (cons (plist-get item :output)
                    (if (memq item todo)
                        (progn (office-reader-org-template--fill item ctx) 'written)
                      'current)))
            plan)))

(defun office-reader-org-template--written (results)
  "The files of RESULTS (from `office-reader-org-template--run-plan') that were written."
  (mapcar #'car (cl-remove-if-not (lambda (r) (eq (cdr r) 'written)) results)))

(defun office-reader-org-template-generate-buffer (&optional only-stale)
  "Generate the documents the #+TEMPLATE: keywords of the current Org buffer ask for.
With ONLY-STALE, skip those whose output is newer than the Org file and the
template.  Return the files written."
  (let ((ctx (office-reader-org-template-collect)))
    (office-reader-org-template--written
     (office-reader-org-template--run-plan ctx (office-reader-org-template--plan ctx) only-stale))))

;;;; Dry run

(defun office-reader-org-template--word-merge-field-names (template)
  "Names of the «field» marks of the Word TEMPLATE."
  (office-reader-require-module 'word)
  (let ((text (office-reader-word-dyn-text (office-reader-word-dyn-open template))) (pos 0) found)
    (while (string-match "«\\([^»]+\\)»" text pos)
      (cl-pushnew (match-string 1 text) found :test #'equal)
      (setq pos (match-end 0)))
    (nreverse found)))

(defun office-reader-org-template--report-entries (ctx template scope)
  "Validation entries of the TEMPLATE under SCOPE: the report of what fills each placeholder."
  (let* ((format (office-reader-org-template--format template))
         (trees (let ((office-reader-org-template--lenient t))
                  (office-reader-org-template--template-trees template)))
         (entries (cl-loop for tree in trees
                           append (office-reader-org-template--validate-tree tree ctx scope))))
    (when (eq format 'word)
      (dolist (name (office-reader-org-template--word-merge-field-names template))
        (let ((found (office-reader-org-template--resolve scope name)))
          (push (list :placeholder name :kind 'merge-field :status (if found 'ok 'missing)
                      :source (if found (office-reader-org-template--source-of (car found) name ctx) ""))
                entries))))
    (setq entries (nreverse (cl-remove-duplicates (nreverse entries) :test #'equal)))
    (if (eq format 'hwp)
        (mapcar (lambda (entry)
                  (if (memq (plist-get entry :kind) '(section if img))
                      (plist-put (copy-sequence entry) :status 'unsupported)
                    entry))
                entries)
      entries)))

(defun office-reader-org-template-validate (&optional buffer)
  "Report on the placeholders of the templates of the Org BUFFER (default: current).
Return a list of plists, one per template: :template, :outputs and :entries,
each entry having :placeholder, :kind, :status (`ok', `missing' or
`unsupported') and :source."
  (let* ((ctx (with-current-buffer (or buffer (current-buffer)) (office-reader-org-template-collect)))
         (plan (office-reader-org-template--plan ctx))
         result)
    (dolist (template (delete-dups (mapcar (lambda (item) (plist-get item :template)) plan)))
      (let ((items (cl-remove-if-not (lambda (item) (equal (plist-get item :template) template)) plan)))
        (push (list :template template
                    :outputs (mapcar (lambda (item) (plist-get item :output)) items)
                    :entries (office-reader-org-template--report-entries
                              ctx template (car (plist-get (car items) :scopes))))
              result)))
    (nreverse result)))

(defun office-reader-org-template--format-report (report)
  "REPORT (from `office-reader-org-template-validate') as text."
  (mapconcat
   (lambda (template)
     (concat
      (format "%s -> %s\n" (abbreviate-file-name (plist-get template :template))
              (mapconcat #'abbreviate-file-name (plist-get template :outputs) ", "))
      (mapconcat
       (lambda (entry)
         (format "  %-11s %-26s %s\n" (plist-get entry :status)
                 (format (pcase (plist-get entry :kind)
                           ('merge-field "«%s»") ('section "{{#%s}}") ('if "{{#if %s}}")
                           (_ "{{%s}}"))
                         (plist-get entry :placeholder))
                 (plist-get entry :source)))
       (plist-get template :entries) "")))
   report "\n"))

(defun office-reader-org-template--problems (report)
  "Number of entries of REPORT that are not `ok'."
  (cl-loop for template in report
           sum (cl-count-if-not (lambda (entry) (eq (plist-get entry :status) 'ok))
                                (plist-get template :entries))))

;;;###autoload
(defun office-reader-org-template-report ()
  "Show which Org source fills each placeholder of the templates of this buffer."
  (interactive)
  (let ((report (office-reader-org-template-validate)))
    (with-current-buffer (get-buffer-create "*Org Template Report*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (office-reader-org-template--format-report report))
        (goto-char (point-min))
        (special-mode))
      (pop-to-buffer (current-buffer)))
    report))

;;;; Interactive, batch, save hook

(defun office-reader-org-template--source-candidates (ctx)
  "Names of the record sources of CTX a merge can run over."
  (let (names)
    (maphash (lambda (key value)
               (when (or (eq (car-safe value) :records)
                         (and (eq (car-safe value) :record) (assoc "children" (cadr value))))
                 (push key names)))
             (office-reader-org-template-ctx-vars ctx))
    (maphash (lambda (key _) (push key names)) (office-reader-org-template-ctx-groups ctx))
    (sort (delete-dups names) #'string<)))

;;;###autoload
(defun office-reader-org-template-generate (&optional prompt)
  "Generate documents from the Org buffer and its templates.
The #+TEMPLATE: keywords decide; without them, or with a prefix argument
PROMPT, ask for a template and for a source of records (a merge)."
  (interactive "P")
  (let ((ctx (office-reader-org-template-collect)))
    (when (or prompt (null (office-reader-org-template-ctx-jobs ctx)))
      (let* ((template (read-file-name "Template: " nil nil t nil
                                       (lambda (name)
                                         (or (file-directory-p name)
                                             (assoc (downcase (or (file-name-extension name) ""))
                                                    office-reader-org-template--formats)))))
             (candidates (office-reader-org-template--source-candidates ctx))
             (source (and candidates (completing-read "Merge over (empty: one document): " candidates nil t)))
             (output (and source (not (string-empty-p source))
                          (read-string "Output of each record (empty: one combined document): "
                                       (concat "out/{{@index}}." (file-name-extension template))))))
        (setf (office-reader-org-template-ctx-jobs ctx)
              (list (list :template (file-relative-name (expand-file-name template)
                                                        (office-reader-org-template-ctx-directory ctx))))
              (office-reader-org-template-ctx-merge ctx)
              (and source (not (string-empty-p source))
                   (append (list :source source)
                           (if (string-empty-p output) (list :combine t) (list :output output)))))))
    (if (called-interactively-p 'any)
        (progn
          (office-reader-org-template-generate-async
           (office-reader-org-template-ctx-jobs ctx) (office-reader-org-template-ctx-merge ctx) nil
           (lambda (files) (message "Generated %s" (mapconcat #'abbreviate-file-name files ", "))))
          nil)
      (let ((files (office-reader-org-template--written
                    (office-reader-org-template--run-plan ctx (office-reader-org-template--plan ctx) nil))))
        (message "Generated %s" (mapconcat #'abbreviate-file-name files ", "))
        files))))

(defun office-reader-org-template--babel-p ()
  "Non-nil when the current buffer evaluates Babel blocks while collecting."
  (or office-reader-org-template-babel
      (save-excursion
        (goto-char (point-min))
        (re-search-forward "^#\\+TEMPLATE_BABEL:" nil t))))

(defun office-reader-org-template-generate-async (jobs merge only-stale &optional callback errback)
  "Generate the documents of the current Org buffer in a child Emacs; return the job.
JOBS and MERGE replace the buffer's #+TEMPLATE: jobs and merge when JOBS is
non-nil (what the prompts of `office-reader-org-template-generate' chose);
ONLY-STALE skips outputs newer than the Org file and the template.  CALLBACK is
called with the files written, ERRBACK with the message on failure.  Babel
blocks may ask for confirmation, so a buffer that evaluates them, a batch
session and `office-reader-synchronous' generate now instead: CALLBACK is
called and the value is nil."
  (if (or noninteractive office-reader-synchronous (not office-reader-async-save)
          (office-reader-org-template--babel-p)
          (not (office-reader-jobs-printable-p (list jobs merge))))
      (let ((ctx (office-reader-org-template-collect)))
        (when jobs
          (setf (office-reader-org-template-ctx-jobs ctx) jobs
                (office-reader-org-template-ctx-merge ctx) merge))
        (let ((files (office-reader-org-template--written
                      (office-reader-org-template--run-plan
                       ctx (office-reader-org-template--plan ctx) only-stale))))
          (when callback (funcall callback files))
          nil))
    (office-reader-org-export-run-in-copy
     (format "Generate %s" (file-name-nondirectory (or buffer-file-name (buffer-name))))
     nil (current-buffer)
     (lambda (text-file source position)
       (office-reader-org-export-copy-form
        text-file source position
        '(require 'office-reader-org-template)
        `(let ((ctx (office-reader-org-template-collect)))
           (when ',jobs
             (setf (office-reader-org-template-ctx-jobs ctx) ',jobs
                   (office-reader-org-template-ctx-merge ctx) ',merge))
           (office-reader-org-template--written
            (office-reader-org-template--run-plan
             ctx (office-reader-org-template--plan ctx) ,only-stale)))))
     :callback callback
     :errback (lambda (message _job) (when errback (funcall errback message))))))

(defun office-reader-org-template--batch-options ()
  "Pop the options of `office-reader-org-template-batch' off the command line."
  (let (options)
    (while (and command-line-args-left (string-prefix-p "--" (car command-line-args-left)))
      (let ((option (pop command-line-args-left)))
        (unless (member option '("--force" "--dry-run" "--babel"))
          (office-reader-org-template--error "unknown option %s (--force, --dry-run, --babel)" option))
        (push option options)))
    options))

;;;###autoload
(defun office-reader-org-template-batch ()
  "Generate the documents of the Org file of the current buffer in batch mode.
Use as
  emacs --batch -l office-reader-org-template FILE.org \\
        -f office-reader-org-template-batch [--force] [--dry-run] [--babel]
Outputs newer than the Org file and the templates stay unless --force.
--dry-run prints what fills each placeholder and writes nothing.  The status
is 1 when anything failed or, with --dry-run, when a placeholder is unfilled."
  (unless (derived-mode-p 'org-mode)
    (let ((org-inhibit-startup t)) (org-mode)))
  (condition-case err
      (let* ((options (office-reader-org-template--batch-options))
             (office-reader-org-template-babel (or office-reader-org-template-babel
                                                   (and (member "--babel" options) t))))
        (if (member "--dry-run" options)
            (let ((report (office-reader-org-template-validate)))
              (princ (office-reader-org-template--format-report report))
              (when (> (office-reader-org-template--problems report) 0)
                (kill-emacs 1)))
          (let ((ctx (office-reader-org-template-collect)))
            (dolist (result (office-reader-org-template--run-plan
                             ctx (office-reader-org-template--plan ctx)
                             (not (member "--force" options))))
              (princ (format "%s %s\n" (if (eq (cdr result) 'written) "written" "up to date") (car result)))))))
    (error
     (message "org-template: %s" (error-message-string err))
     (kill-emacs 1))))

(defun office-reader-org-template--auto-generate ()
  "Regenerate after a save when the buffer asks for templates; report, never signal."
  (when (and (derived-mode-p 'org-mode)
             (save-excursion (goto-char (point-min))
                             (re-search-forward "^#\\+TEMPLATE:" nil t)))
    (condition-case err
        (office-reader-org-template-generate-async
         nil nil nil
         (lambda (files)
           (message "Org template: wrote %s" (mapconcat #'abbreviate-file-name files ", ")))
         (lambda (text) (message "Org template: %s" text)))
      (error (message "Org template: %s" (error-message-string err))))))

;;;###autoload
(define-minor-mode office-reader-org-template-auto-mode
  "Regenerate the documents of #+TEMPLATE: each time the Org buffer is saved."
  :lighter " OrgTpl"
  (if office-reader-org-template-auto-mode
      (add-hook 'after-save-hook #'office-reader-org-template--auto-generate nil t)
    (remove-hook 'after-save-hook #'office-reader-org-template--auto-generate t)))

(provide 'office-reader-org-template)
;;; office-reader-org-template.el ends here
