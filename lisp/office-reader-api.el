;;; office-reader-api.el --- Stable Lisp API for scripts and AI assistants  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A programmatic interface to every format office-reader opens.  It works
;; headless (`emacs --batch', no window) and on documents the user has open.
;; The CLI (tools/office-reader) and the MCP server (office-reader-mcp.el)
;; are thin layers over it; docs/specs/2026-12-13-automation-design.md has the
;; design.
;;
;; A *handle* names an open document (a buffer in an office-reader mode).
;; `office-reader-api-open' returns one as a plist whose :handle is its id
;; (a string); every other function takes that id, the plist, or a document
;; buffer.  Documents open read-only; `:edit t' (or `office-reader-api-edit')
;; allows changes.
;;
;; Return values are JSON-friendly: plists with keyword keys for objects,
;; vectors for arrays, strings, numbers, t, :false and nil (null), so that
;;   (json-serialize VALUE :null-object nil :false-object :false)
;; works on them.  PNG data is the one exception (see `office-reader-api-render').
;; Failures signal `office-reader-api-error' whose data is (CODE MESSAGE . PLIST).
;;
;; New formats plug in by registering: `office-reader-api-register-format'
;; describes one, `office-reader-api-define-query' adds format-specific
;; queries, and `cl-defmethod' on `office-reader-api--text' and friends
;; (dispatching on the format symbol) replaces an operation the backend
;; generics do not cover.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)
(require 'office-reader-params)
(require 'office-reader-formats)
(require 'office-reader-print)
(require 'office-reader-annotate)

(declare-function office-reader-grid-dyn-sheets "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-dims "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-cell-get "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-viewport "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-set-active-sheet "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-modified-p "office-reader-grid-dyn")
(declare-function office-reader-deck-dyn-slide-text "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-count "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-notes "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-sections "office-reader-deck-dyn")
(declare-function office-reader-pdf-dyn-text "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-page-count "office-reader-pdf-dyn")
(declare-function office-reader-epub-dyn-chapter-xhtml "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-spine "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-toc "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-metadata "office-reader-epub-dyn")
(declare-function office-reader-word-dyn-links "office-reader-word-dyn")
(declare-function office-reader-pdf--call "office-reader-pdf")
(declare-function office-reader-epub-set-metadata "office-reader-epub")
(declare-function office-reader-org-export-to-file "office-reader-org-export")
(declare-function office-reader-org-template-collect "office-reader-org-template")
(declare-function office-reader-org-template-validate "office-reader-org-template")
(declare-function office-reader-org-template--problems "office-reader-org-template")
(declare-function office-reader-org-template--plan "office-reader-org-template")
(declare-function office-reader-org-template--run-plan "office-reader-org-template")
(defvar office-reader-org-export-formats)
(defvar office-reader-org-export-last-files)
(defvar office-reader-org-template-babel)
(defvar office-reader--password)
(defvar org-inhibit-startup)

(defgroup office-reader-api nil
  "Lisp API of office-reader."
  :group 'office-reader
  :prefix "office-reader-api-")

(defcustom office-reader-api-make-backups nil
  "Non-nil makes `office-reader-api-save' leave a backup file (FILE~) beside the document."
  :type 'boolean :group 'office-reader-api)

(defcustom office-reader-api-validate-params t
  "Non-nil checks the required parameters of an engine command before running it.
The check reads the catalog signature (see `office-reader-params'); a command
whose signature the parser cannot read is not checked."
  :type 'boolean :group 'office-reader-api)

(defcustom office-reader-api-max-cells 200000
  "Largest number of grid cells one text or query call reads."
  :type 'integer :group 'office-reader-api)

;;;; Errors

(define-error 'office-reader-api-error "office-reader API error")

(defun office-reader-api--signal (code message &rest plist)
  "Signal `office-reader-api-error' with CODE (a symbol), MESSAGE and extra PLIST."
  (signal 'office-reader-api-error (cons code (cons message plist))))

(defun office-reader-api--fail (code format-string &rest args)
  "Signal an API error of CODE with a message made from FORMAT-STRING and ARGS."
  (office-reader-api--signal code (apply #'format-message format-string args)))

(defun office-reader-api-error-plist (err)
  "ERR, the data of an `office-reader-api-error' (or any error), as a plist.
The plist has :code (string), :message and any extra properties."
  (if (eq (car-safe err) 'office-reader-api-error)
      (let ((data (cdr err)))
        (append (list :code (symbol-name (car data)) :message (cadr data))
                (cddr data)))
    (list :code "failed" :message (error-message-string err))))

(defun office-reader-api--classify (message)
  "The error code a plain MESSAGE of the package stands for."
  (cond
   ((string-match-p "does not support\\|has no native\\|no PDF to print\\|has no engine tool" message)
    'unsupported)
   ((string-match-p "[Rr]ead-only\\|cannot be edited" message) 'read-only)
   ((string-match-p "module is not installed\\|did not provide" message) 'module-missing)
   ((string-match-p "\\`office-reader: [a-z]+ command .* failed" message) 'engine)
   (t 'failed)))

(defmacro office-reader-api--guard (&rest body)
  "Run BODY, turning every failure into an `office-reader-api-error'.
Saving and exporting wait for the file (`office-reader-synchronous'), because
a caller of the API reads the result as soon as the call returns."
  (declare (indent 0))
  `(condition-case err
       (let ((office-reader-synchronous t))
         ,@body)
     (office-reader-api-error (signal (car err) (cdr err)))
     (office-reader-password-required
      (office-reader-api--fail 'password-required "The document needs a password"))
     (file-missing
      (office-reader-api--signal 'file-not-found (error-message-string err)))
     (user-error
      (office-reader-api--signal (office-reader-api--classify (error-message-string err))
                                 (error-message-string err)))
     (error
      (office-reader-api--signal
       (if (eq (car err) 'rust-error) 'engine 'failed)
       (error-message-string err)))))

;;;; JSON-friendly values

(defun office-reader-api--plist-p (x)
  "Non-nil when X is a proper list that reads as a keyword plist."
  (and (consp x) (keywordp (car x)) (proper-list-p x) (cl-evenp (length x))))

(defun office-reader-api-json (x)
  "Convert X to a value `json-serialize' takes (nulls nil, false :false).
Lists become vectors, keyword plists stay objects, symbols become strings."
  (cond
   ((null x) nil)
   ((eq x t) t)
   ((eq x :false) :false)
   ((eq x :null) nil)
   ((keywordp x) (substring (symbol-name x) 1))
   ((symbolp x) (symbol-name x))
   ((stringp x) (if (or (multibyte-string-p x) (string-match-p "\\`[[:ascii:]]*\\'" x))
                    x
                  (decode-coding-string x 'utf-8 t)))
   ((integerp x) x)
   ((floatp x) (if (or (isnan x) (= x 1.0e+INF) (= x -1.0e+INF)) nil x))
   ((numberp x) (float x))
   ((vectorp x) (vconcat (mapcar #'office-reader-api-json x)))
   ((hash-table-p x)
    (let (plist)
      (maphash (lambda (k v)
                 (push (intern (concat ":" (if (symbolp k) (symbol-name k) (format "%s" k)))) plist)
                 (push (office-reader-api-json v) plist))
               x)
      (nreverse plist)))
   ((office-reader-api--plist-p x)
    (cl-loop for (key value) on x by #'cddr
             append (list key (office-reader-api-json value))))
   ((and (consp x) (not (proper-list-p x)))
    (vector (office-reader-api-json (car x)) (office-reader-api-json (cdr x))))
   ((proper-list-p x) (vconcat (mapcar #'office-reader-api-json x)))
   (t (format "%S" x))))

(defun office-reader-api--bool (x)
  "t when X is non-nil, else :false."
  (if x t :false))

(defun office-reader-api--list (x)
  "X (a vector, list or nil) as a list."
  (append x nil))

(defun office-reader-api--params (value)
  "VALUE as an engine parameter plist.
VALUE is nil, a keyword plist, an alist with string or symbol keys, a hash
table or a string holding a JSON object."
  (cond
   ((null value) nil)
   ((stringp value)
    (let ((parsed (condition-case nil
                      (json-parse-string value :object-type 'plist :array-type 'array
                                         :null-object :null :false-object :false)
                    (error (office-reader-api--fail 'invalid-params "Parameters are not valid JSON: %s" value)))))
      (unless (or (null parsed) (office-reader-api--plist-p parsed))
        (office-reader-api--fail 'invalid-params "Parameters must be a JSON object"))
      parsed))
   ((hash-table-p value)
    (let (plist)
      (maphash (lambda (k v) (setq plist (append plist (list (office-reader-api--key k) v)))) value)
      plist))
   ((office-reader-api--plist-p value) value)
   ((and (proper-list-p value) (cl-every #'consp value))
    (cl-loop for (k . v) in value append (list (office-reader-api--key k) v)))
   (t (office-reader-api--fail 'invalid-params "Parameters must be a plist, an alist or a JSON object: %S" value))))

(defun office-reader-api--key (name)
  "The keyword for the parameter NAME (a string, symbol or keyword)."
  (cond ((keywordp name) name)
        ((symbolp name) (intern (concat ":" (symbol-name name))))
        ((stringp name) (intern (concat ":" (string-remove-prefix ":" name))))
        (t (office-reader-api--fail 'invalid-params "Bad parameter name %S" name))))

;;;; Format descriptors

(defvar office-reader-api--descriptors nil
  "Alist of format symbol to its descriptor plist (see `office-reader-api-register-format').")

(cl-defun office-reader-api-register-format (format &key (unit 'page) (outline-pages t) (render t))
  "Describe FORMAT (a symbol registered with `office-reader-register-format').
UNIT is what its pages are: `page', `sheet', `slide' or `chapter'.
OUTLINE-PAGES nil says the engine's outline carries no usable page numbers.
RENDER nil says the format has no page images.  A format that is not
described gets the defaults (pages, render supported)."
  (setf (alist-get format office-reader-api--descriptors)
        (list :unit unit :outline-pages outline-pages :render render))
  format)

(defun office-reader-api--descriptor (format)
  "The descriptor plist of FORMAT."
  (or (alist-get format office-reader-api--descriptors)
      (list :unit 'page :outline-pages t :render t)))

(defun office-reader-api--unit (&optional format)
  "The unit name of FORMAT (default: the current document's), as a symbol."
  (plist-get (office-reader-api--descriptor (or format office-reader-format)) :unit))

(office-reader-api-register-format 'hwp)
(office-reader-api-register-format 'pdf)
(office-reader-api-register-format 'word :outline-pages nil)
(office-reader-api-register-format 'deck :unit 'slide)
(office-reader-api-register-format 'grid :unit 'sheet)
(office-reader-api-register-format 'epub :unit 'chapter :render nil)
(office-reader-api-register-format 'comic)

;;;; Handles

(cl-defstruct (office-reader-api--handle (:constructor office-reader-api--handle-make)
                                         (:copier nil))
  id buffer owned (revision 0) edit-by-api (refs 1))

(defvar office-reader-api--handles nil "Alist of handle id to `office-reader-api--handle'.")
(defvar office-reader-api--counter 0 "Last number given to a handle id.")

(defun office-reader-api--handle-for-buffer (buffer)
  "The registered handle of BUFFER, or nil."
  (cdr (cl-find buffer office-reader-api--handles
                :key (lambda (cell) (office-reader-api--handle-buffer (cdr cell))))))

(defun office-reader-api--register (buffer owned)
  "Register BUFFER (a document buffer) and return its handle struct."
  (if-let* ((existing (office-reader-api--handle-for-buffer buffer)))
      (progn
        (when (office-reader-api--handle-owned existing)
          (cl-incf (office-reader-api--handle-refs existing)))
        existing)
    (let* ((id (format "h%d" (cl-incf office-reader-api--counter)))
           (handle (office-reader-api--handle-make :id id :buffer buffer :owned owned)))
      (push (cons id handle) office-reader-api--handles)
      handle)))

(defun office-reader-api--prune ()
  "Forget handles whose buffer was killed."
  (setq office-reader-api--handles
        (cl-remove-if-not (lambda (cell) (buffer-live-p (office-reader-api--handle-buffer (cdr cell))))
                          office-reader-api--handles)))

(defun office-reader-api--resolve (handle)
  "The handle struct HANDLE names: an id string, a handle plist or a document buffer."
  (office-reader-api--prune)
  (cond
   ((office-reader-api--handle-p handle) handle)
   ((bufferp handle)
    (or (office-reader-api--handle-for-buffer handle)
        (progn (unless (buffer-local-value 'office-reader--doc handle)
                 (office-reader-api--fail 'invalid-params "Buffer %s holds no office document" (buffer-name handle)))
               (office-reader-api--register handle nil))))
   (t
    (let* ((id (cond ((stringp handle) handle)
                     ((office-reader-api--plist-p handle) (plist-get handle :handle))))
           (cell (and id (assoc id office-reader-api--handles))))
      (unless id
        (office-reader-api--fail 'invalid-params "Not a handle: %S" handle))
      (unless cell
        (office-reader-api--fail 'no-such-handle "No open document %s" id))
      (cdr cell)))))

(defmacro office-reader-api--with-handle (spec &rest body)
  "Run BODY in the document buffer of the handle named by SPEC, (VAR HANDLE).
VAR is bound to the handle struct."
  (declare (indent 1))
  `(let ((,(car spec) (office-reader-api--resolve ,(cadr spec))))
     (with-current-buffer (office-reader-api--handle-buffer ,(car spec))
       (ignore ,(car spec))
       (office-reader--require-doc)
       ,@body)))

(defun office-reader-api--summary (handle)
  "The short description of the handle struct HANDLE."
  (with-current-buffer (office-reader-api--handle-buffer handle)
    (list :handle (office-reader-api--handle-id handle)
          :file buffer-file-name
          :format (symbol-name office-reader-format)
          :edit (office-reader-api--bool (not buffer-read-only))
          :dirty (office-reader-api--bool (buffer-modified-p))
          :revision (office-reader-api--handle-revision handle))))

(defun office-reader-api--bump (handle)
  "Count one more change of HANDLE's document."
  (cl-incf (office-reader-api--handle-revision handle)))

(defun office-reader-api--detect-format (file format)
  "The registered format symbol of FILE, or FORMAT when given."
  (if format
      (let ((sym (if (symbolp format) format (intern format))))
        (unless (assq sym office-reader-formats)
          (office-reader-api--signal
           'invalid-params (format "Unknown format %s" format)
           :formats (vconcat (mapcar (lambda (f) (symbol-name (car f))) office-reader-formats))))
        sym)
    (or (car (cl-find-if (lambda (entry) (string-match-p (plist-get (cdr entry) :regexp) file))
                         office-reader-formats))
        (office-reader-api--fail 'invalid-params "No office-reader format opens %s" (file-name-nondirectory file)))))

(cl-defun office-reader-api-open (file &key format password (read-only t) edit)
  "Open FILE and return its handle plist.
FORMAT (a symbol or string) overrides the format chosen from the file name.
PASSWORD opens an encrypted document.  The document is read-only unless EDIT
is non-nil (or READ-ONLY is nil).  A file that is already open in Emacs
shares its buffer; closing the handle leaves that buffer alone."
  (office-reader-api--guard
    (let* ((file (expand-file-name file))
           (_ (unless (file-regular-p file)
                (office-reader-api--signal 'file-not-found (format "No such file: %s" file) :file file)))
           (fmt (office-reader-api--detect-format file format))
           (props (alist-get fmt office-reader-formats))
           (existing (get-file-buffer file))
           (default-password (default-value 'office-reader--password))
           (large-file-warning-threshold nil)
           (enable-local-variables nil)
           (auto-mode-alist (cons (cons (concat "\\`" (regexp-quote file) "\\'")
                                        (plist-get props :mode))
                                  auto-mode-alist))
           buffer)
      (require (intern (plist-get props :library)))
      (setq buffer
            (if (and existing (buffer-local-value 'office-reader--doc existing))
                existing
              (unwind-protect
                  (progn
                    (setq-default office-reader--password password)
                    (condition-case err
                        (let ((buf (find-file-noselect file t)))
                          ;; Emacs demotes errors of the major mode to a message;
                          ;; run the mode again to get the real one.
                          (unless (buffer-local-value 'office-reader--doc buf)
                            (with-current-buffer buf (funcall (plist-get props :mode))))
                          (unless (buffer-local-value 'office-reader--doc buf)
                            (office-reader-api--fail 'failed "Could not open %s as %s" file fmt))
                          buf)
                      (error
                       (let ((partial (get-file-buffer file)))
                         (when (and partial (not existing)) (kill-buffer partial)))
                       (signal (car err) (cdr err)))))
                (setq-default office-reader--password default-password))))
      (let ((handle (office-reader-api--register buffer (not existing))))
        (when (or edit (not read-only))
          (office-reader-api-edit (office-reader-api--handle-id handle)))
        (office-reader-api--summary handle)))))

(defun office-reader-api-attach (&optional buffer)
  "Register BUFFER (default: the current one), an open document, and return its handle plist."
  (office-reader-api--guard
    (let* ((buf (get-buffer (or buffer (current-buffer))))
           (existing (and (bufferp buf) (office-reader-api--handle-for-buffer buf)))
           (h (office-reader-api--resolve (or buf buffer (current-buffer)))))
      (when (and existing (office-reader-api--handle-owned h))
        (cl-incf (office-reader-api--handle-refs h)))
      (office-reader-api--summary h))))

(defun office-reader-api-handles ()
  "The handle plists of every open document."
  (office-reader-api--prune)
  (vconcat (mapcar (lambda (cell) (office-reader-api--summary (cdr cell)))
                   (reverse office-reader-api--handles))))

(cl-defun office-reader-api-close (handle &key discard)
  "Close HANDLE.  Unsaved changes make it fail unless DISCARD is non-nil.
A buffer the user already had open stays open."
  (office-reader-api--guard
    (let* ((h (office-reader-api--resolve handle))
           (buffer (office-reader-api--handle-buffer h)))
      (if (> (office-reader-api--handle-refs h) 1)
          (progn
            (cl-decf (office-reader-api--handle-refs h))
            (list :closed (office-reader-api--handle-id h)))
        (when (and (buffer-modified-p buffer) (not discard))
          (office-reader-api--fail 'failed "The document has unsaved changes; save it or pass :discard t"))
        (setq office-reader-api--handles (cl-remove (office-reader-api--handle-id h) office-reader-api--handles
                                                    :key #'car :test #'equal))
        (if (office-reader-api--handle-owned h)
            (progn (with-current-buffer buffer (set-buffer-modified-p nil))
                   (kill-buffer buffer))
          (when (office-reader-api--handle-edit-by-api h)
            (with-current-buffer buffer (read-only-mode 1))))
        (list :closed (office-reader-api--handle-id h))))))

(defun office-reader-api-edit (handle &optional disable)
  "Switch HANDLE's document to edit mode, or back to read-only with DISABLE."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (if disable
          (unless buffer-read-only (read-only-mode 1))
        (when buffer-read-only
          (read-only-mode -1)
          (when buffer-read-only
            (office-reader-api--fail 'read-only "This %s document cannot be edited" office-reader-format))
          (setf (office-reader-api--handle-edit-by-api h) t)))
      (office-reader-api--summary h))))

(defun office-reader-api--require-edit ()
  "Signal `read-only' unless the current document is in edit mode."
  (when buffer-read-only
    (office-reader-api--fail 'read-only "The document is read-only; open it with :edit t or call office-reader-api-edit")))

;;;; Info

(defun office-reader-api--parse-info (string)
  "STRING (the backend's info text: JSON or `key value' lines) as a plist."
  (let ((string (string-trim (or string ""))))
    (cond
     ((string-empty-p string) nil)
     ((string-prefix-p "{" string)
      (condition-case nil
          (office-reader-api-json
           (json-parse-string string :object-type 'plist :array-type 'list :null-object nil :false-object :false))
        (error (list :text string))))
     (t
      (let (plist)
        (dolist (line (split-string string "\n" t))
          (if (string-match "\\`\\([^ :]+\\):? +\\(.*\\)\\'" line)
              (setq plist (append plist (list (intern (concat ":" (match-string 1 line)))
                                              (match-string 2 line))))
            (setq plist (append plist (list :text line)))))
        plist)))))

(cl-defgeneric office-reader-api--count (_format)
  "Number of pages, slides, sheets or chapters of the current document."
  office-reader--page-count)

(cl-defmethod office-reader-api--count ((_ (eql grid)))
  (length (office-reader-grid-dyn-sheets office-reader--doc)))

(defun office-reader-api-info (handle)
  "Describe HANDLE's document: format, count, metadata, dirty state and revision."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let* ((unit (office-reader-api--unit))
             (count (office-reader-api--count office-reader-format))
             (info (condition-case nil
                       (office-reader-backend-info office-reader-format office-reader--doc)
                     (user-error nil))))
        (append (office-reader-api--summary h)
                (list :name (file-name-nondirectory buffer-file-name)
                      :size (file-attribute-size (file-attributes buffer-file-name))
                      :unit (symbol-name unit)
                      :count count
                      (intern (format ":%ss" unit)) count
                      :editable (office-reader-api--bool
                                 (office-reader-backend-editable-p office-reader-format office-reader--doc))
                      :render (office-reader-api--bool
                               (plist-get (office-reader-api--descriptor office-reader-format) :render))
                      :metadata (office-reader-api--parse-info info)))))))

;;;; Text

(defun office-reader-api--html-text (html)
  "Plain text of the HTML string, one line per block."
  (if (and (fboundp 'libxml-available-p) (libxml-available-p))
      (let ((dom (with-temp-buffer (insert html)
                                   (libxml-parse-html-region (point-min) (point-max))))
            (parts nil))
        (cl-labels ((walk (node)
                      (cond
                       ((stringp node) (push node parts))
                       ((consp node)
                        (let ((tag (car node)))
                          (unless (memq tag '(script style head))
                            (let ((block (memq tag '(p div h1 h2 h3 h4 h5 h6 li tr br section article table ul ol pre blockquote))))
                              (when block (push "\n" parts))
                              (mapc #'walk (cddr node))
                              (when (memq tag '(td th)) (push "\t" parts))
                              (when block (push "\n" parts)))))))))
          (walk dom))
        (string-trim (replace-regexp-in-string "\n\\{2,\\}" "\n"
                                               (replace-regexp-in-string "[ \t]*\n[ \t]*" "\n"
                                                                         (apply #'concat (nreverse parts))))))
    (string-trim (xml-substitute-special
                  (replace-regexp-in-string "<[^>]*>" "" (replace-regexp-in-string "</\\(p\\|div\\|h[1-6]\\|li\\)>\\|<br */?>" "\n" html))))))

(defun office-reader-api--range (page from to count)
  "The 0-based inclusive range (FIRST . LAST) the 1-based PAGE or FROM and TO name.
Nil when none is given.  COUNT is the number of units."
  (let ((from (or page from)) (to (or page to from)))
    (when (or from to)
      (let ((from (or from 1)) (to (or to count)))
        (unless (and (integerp from) (integerp to) (<= 1 from to count))
          (office-reader-api--signal 'invalid-params (format "Range %s-%s is outside 1-%d" from to count)
                                     :count count))
        (cons (1- from) (1- to))))))

(cl-defgeneric office-reader-api--text (format range)
  "Plain text of the current document of FORMAT; RANGE is nil or (FIRST . LAST), 0-based.")

(cl-defmethod office-reader-api--text (format range)
  (if (null range)
      (office-reader-backend-text format office-reader--doc)
    (mapconcat (lambda (page)
                 (office-reader-api--html-text
                  (office-reader-backend-page-html format office-reader--doc page)))
               (number-sequence (car range) (cdr range)) "\n\n")))

(cl-defmethod office-reader-api--text ((_ (eql pdf)) range)
  (let ((range (or range (cons 0 (1- office-reader--page-count)))))
    (mapconcat (lambda (page) (office-reader-pdf-dyn-text office-reader--doc page))
               (number-sequence (car range) (cdr range)) "\n")))

(cl-defmethod office-reader-api--text ((_ (eql deck)) range)
  (let ((range (or range (cons 0 (1- office-reader--page-count)))))
    (mapconcat (lambda (i) (office-reader-deck-dyn-slide-text office-reader--doc i))
               (number-sequence (car range) (cdr range)) "\n\n")))

(cl-defmethod office-reader-api--text ((_ (eql epub)) range)
  (if (null range)
      (office-reader-backend-text 'epub office-reader--doc)
    (mapconcat (lambda (i)
                 (office-reader-api--html-text (office-reader-epub-dyn-chapter-xhtml office-reader--doc i)))
               (number-sequence (car range) (cdr range)) "\n\n")))

(cl-defmethod office-reader-api--text ((_ (eql grid)) range)
  (let* ((sheets (office-reader-api--grid-sheets))
         (range (or range (cons 0 (1- (length sheets))))))
    (mapconcat (lambda (i)
                 (format "## %s\n%s" (plist-get (nth i sheets) :name)
                         (mapconcat (lambda (row) (mapconcat #'identity row "\t"))
                                    (plist-get (office-reader-api--grid-cells i nil) :values) "\n")))
               (number-sequence (car range) (cdr range)) "\n\n")))

(cl-defun office-reader-api-text (handle &key page from to)
  "Plain text of HANDLE's document.
PAGE (1-based page, slide, sheet or chapter) or FROM and TO limit it.  Returns
a plist (:text STRING :range [FROM TO] ...)."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let* ((count (office-reader-api--count office-reader-format))
             (range (office-reader-api--range page from to count))
             (text (office-reader-api--text office-reader-format range)))
        (list :text text
              :unit (symbol-name (office-reader-api--unit))
              :range (if range (vector (1+ (car range)) (1+ (cdr range))) (vector 1 count))
              :count count)))))

;;;; Structure

(cl-defgeneric office-reader-api--structure (format)
  "Outline items of the current FORMAT document: a list of (:level :title :page).")

(cl-defmethod office-reader-api--structure (format)
  (let ((pages (plist-get (office-reader-api--descriptor format) :outline-pages)))
    (mapcar (lambda (item)
              (list :level (nth 0 item) :title (nth 1 item)
                    :page (and pages (integerp (nth 2 item)) (1+ (nth 2 item)))))
            (office-reader-backend-outline format office-reader--doc))))

(cl-defmethod office-reader-api--structure ((_ (eql grid)))
  (mapcar (lambda (sheet) (list :level 1 :title (plist-get sheet :name) :page (plist-get sheet :index)
                                :visible (office-reader-api--bool (plist-get sheet :visible))))
          (office-reader-api--grid-sheets)))

(defun office-reader-api-structure (handle)
  "The outline of HANDLE's document: headings, sheets, slides or chapters.
Returns (:unit U :items [(:level N :title S :page N)...])."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (list :unit (symbol-name (office-reader-api--unit))
            :items (office-reader-api-json (office-reader-api--structure office-reader-format))))))

;;;; Search

(cl-defgeneric office-reader-api--search (format query case-sensitive limit)
  "Matches of QUERY in the current FORMAT document: a list of plists.")

(defun office-reader-api--rect (rect)
  "RECT, a selection plist (:page :bounds), as a flat plist with 1-based page."
  (let ((b (plist-get rect :bounds)))
    (list :page (1+ (or (plist-get rect :page) 0))
          :x (plist-get b :x) :y (plist-get b :y)
          :width (plist-get b :width) :height (plist-get b :height))))

(cl-defmethod office-reader-api--search (format query case-sensitive limit)
  (let ((case-fold-search nil))
    (mapcar (lambda (hit)
              (let ((rects (cl-remove-if-not #'office-reader-api--plist-p (nth 3 hit))))
                (append (list :page (1+ (nth 0 hit)) :text (nth 1 hit) :context (nth 2 hit))
                        (and rects (list :rects (mapcar #'office-reader-api--rect rects))))))
            ;; Some engines ignore the case flag, so the match is checked again here.
            (cl-remove-if-not
             (lambda (hit) (or (not case-sensitive)
                               (string-match-p (regexp-quote query) (or (nth 2 hit) (nth 1 hit) ""))))
             (office-reader-backend-search format office-reader--doc query case-sensitive limit)))))

(cl-defun office-reader-api--search-lines (query case-sensitive limit &optional (unit-fn #'identity))
  "Lines of every unit's text containing QUERY, as match plists.
UNIT-FN maps the 0-based unit index to a plist of extra properties."
  (let ((case-fold-search (not case-sensitive)) hits)
    (catch 'done
      (dotimes (i (office-reader-api--count office-reader-format))
        (dolist (line (split-string (office-reader-api--text office-reader-format (cons i i)) "\n" t))
          (when (string-match-p (regexp-quote query) line)
            (push (append (funcall unit-fn i) (list :text line :context line)) hits)
            (when (>= (length hits) limit) (throw 'done nil))))))
    (nreverse hits)))

(cl-defmethod office-reader-api--search ((_ (eql epub)) query case-sensitive limit)
  (office-reader-api--search-lines query case-sensitive limit (lambda (i) (list :page (1+ i)))))

(cl-defmethod office-reader-api--search ((_ (eql grid)) query case-sensitive limit)
  (let* ((result (office-reader-backend-execute
                  'grid office-reader--doc "edit.find"
                  (list :what query :matchCase (if case-sensitive t :false) :all t :within "workbook")))
         (hits (plist-get result :results)))
    (mapcar (lambda (hit) (list :sheet (plist-get hit :sheet) :cell (plist-get hit :cell)
                                :text (format "%s" (or (plist-get hit :value) ""))))
            (seq-take hits limit))))

(cl-defun office-reader-api-search (handle query &key case-sensitive limit)
  "Find QUERY in HANDLE's document.
Returns (:query Q :matches [(:page N :text S :context S :rects [...])...])."
  (office-reader-api--guard
    (when (string-empty-p (or query ""))
      (office-reader-api--fail 'invalid-params "The search text is empty"))
    (office-reader-api--with-handle (h handle)
      (let ((matches (office-reader-api--search office-reader-format query case-sensitive
                                                (or limit office-reader-search-limit))))
        (list :query query :count (length matches) :matches (office-reader-api-json matches))))))

;;;; Render

(cl-defgeneric office-reader-api--render (format page scale rotation dark options)
  "Render the current FORMAT document's 1-based PAGE; return (IMAGE-TYPE . DATA).
OPTIONS is the plist of the extra keys `office-reader-api-render' took.")

(cl-defmethod office-reader-api--render (format page scale rotation dark _options)
  (office-reader-backend-render-page format office-reader--doc (1- page) scale rotation dark))

(cl-defmethod office-reader-api--render ((_ (eql grid)) page scale rotation dark options)
  (require 'office-reader-pdf)
  (office-reader-require-module 'pdf)
  (let* ((sheet (plist-get options :sheet))
         (index (office-reader-api--grid-sheet-index sheet))
         (pdf (make-temp-file "office-reader-api-grid-" nil ".pdf")))
    (unwind-protect
        (progn
          (office-reader-grid-dyn-set-active-sheet office-reader--doc index)
          (office-reader-save-format-write
           (office-reader-save-format-get 'grid-pdf) pdf
           (list :sheets 'active :range (or (plist-get options :range) "") :fit t))
          (office-reader-formats-call-with-pdf
           pdf (lambda (doc)
                 (let ((last (office-reader-pdf-dyn-page-count doc)))
                   (when (> page last)
                     (office-reader-api--signal 'invalid-params (format "The sheet prints on %d page(s)" last)
                                                :count last))
                   (office-reader-backend-render-page 'pdf doc (1- page) scale rotation dark)))))
      (delete-file pdf))))

(cl-defun office-reader-api-render (handle &key (page 1) (scale 1.0) dark output (rotation 0) sheet range base64)
  "Render PAGE (a page, slide, sheet range or chapter, 1-based) of HANDLE to PNG.
SCALE multiplies the page's natural size; DARK inverts colours; ROTATION is 0,
90, 180 or 270.  For a grid, SHEET picks the sheet (name or 1-based index; PAGE
then counts its printed pages) and RANGE a cell range such as \"A1:F20\".
OUTPUT is a file to write; without it the image is returned as :data, a unibyte
string (as base64 text with BASE64).  Formats without page images signal
`unsupported'."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (unless (plist-get (office-reader-api--descriptor office-reader-format) :render)
        (office-reader-api--fail 'unsupported "%s documents have no page images; use text or structure instead"
                                 office-reader-format))
      (let ((count (if (eq office-reader-format 'grid) 1000 (office-reader-api--count office-reader-format))))
        (unless (and (integerp page) (<= 1 page count))
          (office-reader-api--signal 'invalid-params (format "Page %s is outside 1-%d" page count) :count count)))
      (unless (and (numberp scale) (> scale 0) (<= scale 8))
        (office-reader-api--fail 'invalid-params "Scale must be between 0 and 8"))
      (unless (memq rotation '(0 90 180 270))
        (office-reader-api--fail 'invalid-params "Rotation must be 0, 90, 180 or 270"))
      (let* ((image (office-reader-api--render office-reader-format page (float scale) rotation (and dark t)
                                               (list :sheet sheet :range range)))
             (type (car image))
             (data (cdr image))
             (size (and (eq type 'png) (office-reader--png-size data))))
        (when output
          (let ((output (expand-file-name output)))
            (unless (file-directory-p (file-name-directory output))
              (office-reader-api--fail 'invalid-params "No folder %s" (file-name-directory output)))
            (let ((coding-system-for-write 'no-conversion))
              (with-temp-file output
                (set-buffer-multibyte nil)
                (insert data)))))
        (append (list :page page :mime (if (eq type 'svg) "image/svg+xml" "image/png")
                      :bytes (length data))
                (and size (list :width (car size) :height (cdr size)))
                (if output
                    (list :file (expand-file-name output))
                  (list :data (if base64 (base64-encode-string data t) data))))))))

;;;; Commands

(defvar office-reader-api--engine-cache (make-hash-table :test #'eq)
  "FORMAT -> hash of engine command id to its catalog alist.")

(defun office-reader-api--engine-index (format)
  "Hash table of FORMAT's engine catalog commands by id."
  (or (gethash format office-reader-api--engine-cache)
      (puthash format
               (let ((index (make-hash-table :test #'equal)))
                 (dolist (cmd (office-reader-command-map--engine-commands
                               (office-reader-command-map--read-engine format)))
                   (puthash (alist-get 'id cmd) cmd index))
                 index)
               office-reader-api--engine-cache)))

(defvar office-reader-api--schema-cache (make-hash-table :test #'equal))

(defun office-reader-api--schema (format id)
  "Parsed parameter schema of engine command ID of FORMAT."
  (let ((key (cons format id)))
    (or (gethash key office-reader-api--schema-cache)
        (puthash key (office-reader-params-parse
                      (alist-get 'params (gethash id (office-reader-api--engine-index format))))
                 office-reader-api--schema-cache))))

(defun office-reader-api--schema-json (schema)
  "SCHEMA, from `office-reader-params-parse', as a JSON-friendly plist."
  (if (plist-get schema :alternatives)
      (list :alternatives (vconcat (mapcar #'office-reader-api--schema-json (plist-get schema :alternatives)))
            :note (plist-get schema :note))
    (list :fields (vconcat
                   (mapcar (lambda (f)
                             (list :name (plist-get f :name)
                                   :required (office-reader-api--bool (plist-get f :required))
                                   :type (symbol-name (or (plist-get f :type) 'any))
                                   :choices (and (plist-get f :choices)
                                                 (vconcat (mapcar (lambda (c) (format "%s" c)) (plist-get f :choices))))
                                   :items (and (plist-get f :items) (symbol-name (plist-get f :items)))
                                   :nullable (and (plist-get f :nullable) t)))
                           (plist-get schema :fields)))
          :one-of (and (plist-get schema :one-of)
                       (vconcat (mapcar #'vconcat (plist-get schema :one-of))))
          :note (plist-get schema :note))))

(defun office-reader-api--label-table (format)
  "Hash of command id to (EN . KO) labels from FORMAT's command map."
  (let ((table (make-hash-table :test #'equal)) (index (office-reader-api--engine-index format)))
    (dolist (row (office-reader-command-map-rows format))
      (let ((id (plist-get row :id)))
        (puthash id (cons (or (plist-get row :en) (alist-get 'label (gethash id index)))
                          (plist-get row :ko))
                 table)))
    table))

(defun office-reader-api--command-entries (format table index)
  "Every engine and ui command of FORMAT as plists (:id :mode :menu).
TABLE is the command table, INDEX the engine catalog.  The command map lists
only the commands the interface binds; the catalog has more."
  (let ((modes (plist-get table :modes)) (seen (make-hash-table :test #'equal)) entries)
    (ignore format)
    (maphash (lambda (id cmd)
               (puthash id t seen)
               (push (list :id id
                           :mode (or (gethash id modes) (if (eq (alist-get 'mutates cmd) t) 'edit 'both))
                           :menu (append (alist-get 'menu cmd) nil))
                     entries))
             index)
    (dolist (entry (plist-get table :entries))
      (unless (gethash (plist-get entry :id) seen)
        (push (list :id (plist-get entry :id) :mode (plist-get entry :mode)
                    :menu (append (plist-get entry :menu) nil))
              entries)))
    (nreverse entries)))

(cl-defun office-reader-api-commands (handle &key query menu enabled-only mode kind (limit nil) (offset 0) (schema 'auto))
  "List the commands of HANDLE's format that can be run with `office-reader-api-execute'.
QUERY matches ids and labels (case-insensitive substring), MENU a menu path
prefix such as \"Home\", MODE is `view', `edit' or `both', KIND `engine' or
`ui'.  ENABLED-ONLY drops commands the engine disables right now.  LIMIT and
OFFSET page the result.  SCHEMA t adds each command's parameter schema, nil
omits it, `auto' (the default) adds it when at most 50 commands are returned.
Returns (:total N :offset N :commands [...])."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let* ((fmt office-reader-format)
             (table (office-reader-commands-table fmt))
             (labels (office-reader-api--label-table fmt))
             (index (office-reader-api--engine-index fmt))
             (enabled (condition-case nil
                          (office-reader-backend-command-enabled fmt office-reader--doc)
                        (error nil)))
             (needle (and query (downcase query)))
             (mode (and mode (if (symbolp mode) mode (intern mode))))
             (kind (and kind (if (symbolp kind) kind (intern kind))))
             (found nil))
        (dolist (entry (office-reader-api--command-entries fmt table index))
          (let* ((id (plist-get entry :id))
                 (ui (string-prefix-p "ui." id))
                 (label (gethash id labels))
                 (menu-path (plist-get entry :menu))
                 (on (or (null enabled) (not (eq (gethash id enabled 'missing) nil)))))
            (when (and (or (null needle)
                           (string-match-p (regexp-quote needle)
                                           (downcase (string-join (delq nil (list id (car label) (cdr label))) " "))))
                       (or (null menu) (and menu-path (string-prefix-p (downcase menu) (downcase (string-join menu-path "/")))))
                       (or (null mode) (eq mode (plist-get entry :mode)))
                       (or (null kind) (eq kind (if ui 'ui 'engine)))
                       (or (not enabled-only) on))
              (push (list :id id
                          :kind (if ui "ui" "engine")
                          :label (car label) :label-ko (cdr label)
                          :menu (vconcat menu-path)
                          :mode (symbol-name (plist-get entry :mode))
                          :enabled (office-reader-api--bool on)
                          :signature (and (not ui) (alist-get 'params (gethash id index))))
                    found))))
        (setq found (nreverse found))
        (let* ((total (length found))
               (page (seq-take (nthcdr offset found) (or limit total)))
               (with-schema (if (eq schema 'auto) (<= (length page) 50) schema)))
          (list :total total :offset offset
                :commands (vconcat
                           (mapcar (lambda (c)
                                     (if (and with-schema (equal (plist-get c :kind) "engine"))
                                         (append c (list :params (office-reader-api--schema-json
                                                                  (office-reader-api--schema fmt (plist-get c :id)))))
                                       c))
                                   page))))))))

(defun office-reader-api--satisfies (schema params)
  "Non-nil when PARAMS (a plist) provide what the plain SCHEMA requires."
  (let ((names (mapcar (lambda (f) (plist-get f :name))
                       (cl-remove-if-not (lambda (f) (plist-get f :required)) (plist-get schema :fields)))))
    (and (cl-every (lambda (n) (plist-member params (office-reader-params-key n))) names)
         (or (null (plist-get schema :one-of))
             (cl-every (lambda (group)
                         (cl-some (lambda (n) (plist-member params (office-reader-params-key n))) group))
                       (plist-get schema :one-of))))))

(defun office-reader-api--validate (format id params)
  "Signal `invalid-params' when PARAMS lack what command ID of FORMAT requires."
  (when office-reader-api-validate-params
    (let ((schema (office-reader-api--schema format id)))
      (unless (if (plist-get schema :alternatives)
                  (cl-some (lambda (alt) (office-reader-api--satisfies alt params)) (plist-get schema :alternatives))
                (office-reader-api--satisfies schema params))
        (office-reader-api--signal
         'invalid-params
         (format "Command %s needs parameters %s" id
                 (or (alist-get 'params (gethash id (office-reader-api--engine-index format))) "(see list_commands)"))
         :command id :schema (office-reader-api-json (office-reader-api--schema-json schema)))))))

(defun office-reader-api--mutating-p (format id)
  "Non-nil when command ID of FORMAT is known to change the document."
  (or (eq (gethash id (plist-get (office-reader-commands-table format) :modes)) 'edit)
      (eq (alist-get 'mutates (gethash id (office-reader-api--engine-index format))) t)))

(defun office-reader-api--after-edit (handle)
  "Record that HANDLE's document changed: counter and modified flag."
  (office-reader-api--bump handle)
  (set-buffer-modified-p (or (condition-case nil
                                 (office-reader-backend-modified-p office-reader-format office-reader--doc)
                               (error t))
                             t)))

(defun office-reader-api-execute (handle id &optional params)
  "Run engine command ID with PARAMS on HANDLE's document.
PARAMS is a plist, an alist or a JSON object string.  Commands that change the
document need an edit-mode handle.  Returns (:command ID :result R :ui-requests [...]
:dirty B :revision N); R is the engine's result.  `office-reader-api-commands'
lists ids and parameters."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let* ((fmt office-reader-format)
             (params (office-reader-api--params params)))
        (when (string-prefix-p "ui." id)
          (office-reader-api--fail 'unsupported "%s is an interactive command; only engine commands run through the API" id))
        (unless (gethash id (office-reader-api--engine-index fmt))
          (office-reader-api--fail 'invalid-params "%s has no engine command %s" fmt id))
        (office-reader-api--validate fmt id params)
        (when (and buffer-read-only (office-reader-api--mutating-p fmt id))
          (office-reader-api--fail 'read-only "%s changes the document; open it with :edit t" id))
        (let* ((requests nil)
               (office-reader-execute-functions
                (list (lambda (_id _params _result reqs) (setq requests reqs))))
               (result (office-reader-execute id params))
               (changed (not (and buffer-read-only (not (office-reader-api--changed-p)))))
               (_ (when (and buffer-read-only (office-reader-api--changed-p))
                    (condition-case nil (office-reader-backend-undo fmt office-reader--doc) (error nil))
                    (set-buffer-modified-p nil)
                    (office-reader-api--fail 'read-only "%s changed the document, which is read-only; undone" id))))
          (when (and changed (not buffer-read-only) (not (eq (gethash id (plist-get (office-reader-commands-table fmt) :modes)) 'view)))
            (office-reader-api--after-edit h))
          (list :command id
                :result (office-reader-api-json result)
                :ui-requests (office-reader-api-json requests)
                :dirty (office-reader-api--bool (buffer-modified-p))
                :revision (office-reader-api--handle-revision h)))))))

(defun office-reader-api--changed-p ()
  "Non-nil when the engine says the current document has unsaved changes."
  (condition-case nil
      (office-reader-backend-modified-p office-reader-format office-reader--doc)
    (error nil)))

;;;; Undo, redo, history

(defun office-reader-api--history-labels ()
  "Undo labels, most recent first; nil when the engine keeps none."
  (condition-case nil
      (office-reader-api--list (office-reader-backend-undo-history office-reader-format office-reader--doc))
    (error nil)))

(defun office-reader-api--can-step-p (direction)
  "Non-nil unless the engine says the current document has nothing to DIRECTION (undo or redo).
An engine that reports neither state nor history is assumed able to."
  (let* ((state (condition-case nil
                    (office-reader-backend-state office-reader-format office-reader--doc)
                  (error nil)))
         (key (if (eq direction 'undo) :canUndo :canRedo)))
    (cond
     ((and state (plist-member state key)) (and (plist-get state key) t))
     ((and (eq direction 'undo) (office-reader-api--history-labels-known-p))
      (and (office-reader-api--history-labels) t))
     (t t))))

(defun office-reader-api--history-labels-known-p ()
  "Non-nil when the engine of the current document reports an undo history."
  (condition-case nil
      (progn (office-reader-backend-undo-history office-reader-format office-reader--doc) t)
    (error nil)))

(defun office-reader-api--step (handle direction)
  "Undo or redo (DIRECTION `undo' or `redo') one step in HANDLE's document."
  (office-reader-api--with-handle (h handle)
    (office-reader-api--require-edit)
    (unless (office-reader-api--can-step-p direction)
      (office-reader-api--fail 'failed "Nothing to %s" direction))
    (let ((result (condition-case err
                      (funcall office-reader-apply-result-function
                               (if (eq direction 'undo)
                                   (office-reader-backend-undo office-reader-format office-reader--doc)
                                 (office-reader-backend-redo office-reader-format office-reader--doc)))
                    (rust-error
                     (office-reader-api--fail 'failed "Nothing to %s (%s)" direction (error-message-string err))))))
      (office-reader-api--bump h)
      (set-buffer-modified-p (office-reader-api--changed-p))
      (list :done (symbol-name direction) :result (office-reader-api-json result)
            :dirty (office-reader-api--bool (buffer-modified-p))
            :revision (office-reader-api--handle-revision h)
            :history (vconcat (office-reader-api--history-labels))))))

(defun office-reader-api-undo (handle)
  "Undo the last change in HANDLE's document (edit mode)."
  (office-reader-api--guard
    (office-reader-api--step handle 'undo)))

(defun office-reader-api-redo (handle)
  "Redo the last undone change in HANDLE's document (edit mode)."
  (office-reader-api--guard
    (office-reader-api--step handle 'redo)))

(defun office-reader-api-history (handle)
  "The undo history of HANDLE's document: (:undo [LABEL...] :dirty B :revision N)."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (list :undo (vconcat (office-reader-api--history-labels))
            :dirty (office-reader-api--bool (buffer-modified-p))
            :revision (office-reader-api--handle-revision h)))))

;;;; Saving, saving as, exporting, printing

(defun office-reader-api-save (handle)
  "Write HANDLE's document to its own file in its own format (edit mode only).
Returns (:file F :saved t :bytes N :dirty B)."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (office-reader-api--require-edit)
      (let ((backup-inhibited (not office-reader-api-make-backups))
            (inhibit-message t))
        (office-reader-save))
      (list :file buffer-file-name :saved t
            :bytes (file-attribute-size (file-attributes buffer-file-name))
            :dirty (office-reader-api--bool (buffer-modified-p))))))

(defun office-reader-api--entry-for (kinds file format-id)
  "The registry entry of the current format that FORMAT-ID or FILE's extension names.
KINDS limits the entries to those kinds (a list of `save' and `export')."
  (let ((candidates (cl-remove-if-not
                     (lambda (e) (memq (office-reader-save-format-kind e) kinds))
                     (office-reader-save-formats-for office-reader-format))))
    (if format-id
        (let ((entry (cl-find (if (symbolp format-id) format-id (intern format-id)) candidates
                              :key #'office-reader-save-format-id)))
          (or entry
              (office-reader-api--signal
               'invalid-params (format "%s has no %s format %s" office-reader-format
                                       (string-join (mapcar #'symbol-name kinds) "/") format-id)
               :formats (vconcat (mapcar (lambda (e) (symbol-name (office-reader-save-format-id e))) candidates)))))
      (let ((ext (downcase (or (file-name-extension file) ""))))
        (or (cl-find-if (lambda (e) (member ext (office-reader-save-format-extensions e))) candidates)
            (office-reader-api--signal
             'invalid-params (format "No %s format writes .%s files" office-reader-format ext)
             :formats (vconcat (mapcar (lambda (e) (symbol-name (office-reader-save-format-id e))) candidates))))))))

(defun office-reader-api--guard-target (h file)
  "Refuse FILE when it is the source of the read-only handle H."
  (when (and buffer-read-only buffer-file-name (file-exists-p file)
             (file-equal-p file buffer-file-name))
    (office-reader-api--fail 'read-only "%s is the open document, which is read-only" file))
  h)

(cl-defun office-reader-api-save-as (handle file &key format options)
  "Save HANDLE's document as FILE in another document format; the handle then visits FILE.
FORMAT is a registry id (see `office-reader-api-formats'); without it the
extension of FILE decides.  Formats that only write a copy leave the handle on
its own file.  OPTIONS is the format's option plist.  Returns (:files [...] :format ID)."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let* ((file (expand-file-name file))
             (entry (office-reader-api--entry-for '(save) file format)))
        (office-reader-api--guard-target h file)
        (let ((files (office-reader-formats-save (office-reader-save-format-id entry) file
                                                 (office-reader-api--params options))))
          (list :files (vconcat files) :format (symbol-name (office-reader-save-format-id entry))
                :file buffer-file-name))))))

(cl-defun office-reader-api-export (handle file &key format options)
  "Write a copy of HANDLE's document to FILE: PDF, images, text, HTML or another document format.
FORMAT is a registry id; without it the extension of FILE decides.  The handle
keeps its file and its unsaved changes.  A format that writes one file per page
or slide takes FILE as a base name and adds -N.  Returns (:files [...] :format ID)."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let* ((file (expand-file-name file))
             (entry (office-reader-api--entry-for '(export save) file format))
             (file (office-reader-formats--with-extension entry file)))
        (office-reader-api--guard-target h file)
        (let ((office-reader-formats--force-copy t))
          (list :files (vconcat (office-reader-save-format-write entry file (office-reader-api--params options)))
                :format (symbol-name (office-reader-save-format-id entry))))))))

(defun office-reader-api--option-json (opt)
  "Registry option plist OPT as a JSON-friendly plist."
  (let ((pick (lambda (pair) (if (consp pair) (cdr pair) pair))))
    (list :key (substring (symbol-name (plist-get opt :key)) 1)
          :type (format "%s" (plist-get opt :type))
          :label (funcall pick (plist-get opt :label))
          :default (let ((d (plist-get opt :default))) (if (eq d nil) nil d))
          :required (and (plist-get opt :required) t)
          :choices (and (plist-get opt :choices)
                        (vconcat (mapcar (lambda (c) (format "%s" (if (consp c) (car c) c)))
                                         (plist-get opt :choices)))))))

(defun office-reader-api-formats (&optional handle)
  "The formats documents can be saved or exported as.
With HANDLE only those of its format.  Each entry has :id, :format, :kind
(`save' or `export'), :extensions, :label, :label-ko, :description, :output
(`file' or `numbered') and :options."
  (office-reader-api--guard
    (let ((fmt (and handle (office-reader-api--with-handle (h handle) office-reader-format))))
      (office-reader-api-json
       (mapcar (lambda (e)
                 (let ((label (office-reader-save-format-label e))
                       (desc (office-reader-save-format-description e)))
                   (list :id (symbol-name (office-reader-save-format-id e))
                         :format (symbol-name (office-reader-save-format-format e))
                         :kind (symbol-name (office-reader-save-format-kind e))
                         :extensions (vconcat (office-reader-save-format-extensions e))
                         :label (if (consp label) (cdr label) label)
                         :label-ko (if (consp label) (car label) label)
                         :description (if (consp desc) (cdr desc) desc)
                         :output (symbol-name (office-reader-save-format-output e))
                         :options (vconcat (mapcar #'office-reader-api--option-json
                                                   (office-reader-save-format-options e))))))
               (if fmt
                   (office-reader-save-formats-for fmt)
                 office-reader-save-formats))))))

(cl-defun office-reader-api-print-pdf (handle file &key pages options)
  "Write the PDF used for printing HANDLE's document to FILE.
PAGES is a range such as \"1-3,5\".  Sending it to a printer is left to the caller.
Returns (:file F)."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let ((file (expand-file-name file)))
        (office-reader-api--guard-target h file)
        (list :file (office-reader-print-pdf file pages (office-reader-api--params options)))))))

;;;; Annotations

(defun office-reader-api--annotation-json (record)
  "External annotation RECORD as a JSON-friendly plist."
  (append (cl-loop for key in '(:id :kind :quote :note :color :author :created :modified)
                   append (list key (plist-get record key)))
          (list :location (plist-get record :location)
                :position (office-reader-api-json
                           (ignore-errors
                             (office-reader-annotation-parse-location (plist-get record :location)))))))

(defun office-reader-api-annotations (handle)
  "The sidecar annotations of HANDLE's document: (:count N :annotations [...])."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let ((records (office-reader-annotation-records)))
        (list :count (length records)
              :sidecars (vconcat (mapcar #'office-reader-annotation-sidecar-file office-reader-annotation--sidecars))
              :annotations (vconcat (mapcar #'office-reader-api--annotation-json records)))))))

(defconst office-reader-api--native-annotations
  '(((pdf . highlight) "comment.highlight" nil)
    ((pdf . note) "comment.note" nil)
    ((word . note) "review.newComment" :text)
    ((deck . note) "comment.add" :text)
    ((grid . note) "review.newNote" :text)
    ((hwp . note) "insert:comment" nil))
  "Engine command written by a native annotation: ((FORMAT . KIND) COMMAND TEXT-KEY).")

(cl-defun office-reader-api-annotate (handle &key (kind 'note) page quote note color native sheet range slide)
  "Add an annotation to HANDLE's document.
KIND is `highlight' or `note'.  The annotation anchors to PAGE (1-based) and
QUOTE (the text it marks), or for a grid to SHEET and RANGE, for a deck to
SLIDE.  It goes into the sidecar file beside the document (created in the
format of `office-reader-annotation-format') and never changes the document;
NOTE is its text and COLOR a name from `office-reader-annotation-colors'.
With NATIVE the annotation is written into the document with the format's own
feature (PDF note and highlight, Word comment, slide comment, cell note); that
needs an edit-mode handle and acts on the engine's caret or selection.
Returns the annotation record."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let ((kind (if (symbolp kind) kind (intern kind))))
        (unless (memq kind '(highlight note))
          (office-reader-api--fail 'invalid-params "Kind must be highlight or note"))
        (if native
            (let ((spec (cdr (assoc (cons office-reader-format kind) office-reader-api--native-annotations))))
              (unless spec
                (office-reader-api--fail 'unsupported "%s documents have no native %s" office-reader-format kind))
              (office-reader-api--require-edit)
              (let ((result (office-reader-execute (car spec)
                                                   (and (cadr spec) (list (cadr spec) (or note ""))))))
                (office-reader-api--bump h)
                (list :native t :command (car spec) :result (office-reader-api-json result))))
          (let* ((location (office-reader-annotation-format-location
                            (append (and page (list :page page)) (and sheet (list :sheet sheet))
                                    (and range (list :range range)) (and slide (list :slide slide)))))
                 (record (office-reader-annotation-new kind location (or quote "") note color))
                 (inhibit-message t))
            (when (string-empty-p location)
              (office-reader-api--fail 'invalid-params "Give :page (or :sheet and :range, or :slide) to anchor the annotation"))
            (office-reader-annotation--add record)
            (office-reader-api--annotation-json record)))))))

;;;; Format specific queries

(defvar office-reader-api--queries nil
  "Alist of format to a list of (KIND FUNCTION DOC EDIT).")

(cl-defun office-reader-api-define-query (format kind function doc &key edit)
  "Make KIND (a symbol) a query of FORMAT documents.
FUNCTION takes the query's keyword arguments and runs in the document's buffer.
DOC describes it for `office-reader-api-queries'.  EDIT non-nil marks a query that
changes the document."
  (let ((cell (assq format office-reader-api--queries))
        (spec (list kind function doc edit)))
    (if cell
        (setf (cdr cell) (append (cl-remove kind (cdr cell) :key #'car) (list spec)))
      (push (list format spec) office-reader-api--queries))
    kind))

(defun office-reader-api-queries (handle)
  "The format-specific queries HANDLE's format answers."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (vconcat (mapcar (lambda (spec)
                         (list :kind (symbol-name (nth 0 spec)) :doc (nth 2 spec)
                               :edit (office-reader-api--bool (nth 3 spec))))
                       (cdr (assq office-reader-format office-reader-api--queries)))))))

(defun office-reader-api-query (handle kind &rest args)
  "Ask HANDLE's document the format-specific query KIND with keyword ARGS.
`office-reader-api-queries' lists the kinds.  Queries that change the document
need an edit-mode handle.  Returns the query's JSON-friendly result."
  (office-reader-api--guard
    (office-reader-api--with-handle (h handle)
      (let* ((kind (if (symbolp kind) kind (intern kind)))
             (spec (assq kind (cdr (assq office-reader-format office-reader-api--queries))))
             (args (if (and (= (length args) 1) (office-reader-api--plist-p (car args))) (car args) args)))
        (unless spec
          (office-reader-api--signal
           'unsupported (format "%s documents have no query %s" office-reader-format kind)
           :queries (vconcat (mapcar (lambda (s) (symbol-name (car s)))
                                     (cdr (assq office-reader-format office-reader-api--queries))))))
        (when (nth 3 spec)
          (office-reader-api--require-edit))
        (prog1 (office-reader-api-json (apply (nth 1 spec) args))
          (when (nth 3 spec)
            (office-reader-api--after-edit h)))))))

;;;;; Grid

(defun office-reader-api--grid-sheets ()
  "The sheets of the current grid document as plists (:index :name :visible :active)."
  (let ((i 0))
    (mapcar (lambda (s)
              (prog1 (list :index (1+ i) :name (aref s 0) :visible (equal (format "%s" (aref s 1)) "visible")
                           :active (and (aref s 2) t))
                (cl-incf i)))
            (office-reader-grid-dyn-sheets office-reader--doc))))

(defun office-reader-api--grid-sheet-index (sheet)
  "The 0-based index of SHEET (a name, a 1-based number or nil for the active one)."
  (let ((sheets (office-reader-api--grid-sheets)))
    (cond
     ((null sheet) (or (cl-position-if (lambda (s) (plist-get s :active)) sheets) 0))
     ((integerp sheet)
      (unless (<= 1 sheet (length sheets))
        (office-reader-api--fail 'invalid-params "No sheet %d (1-%d)" sheet (length sheets)))
      (1- sheet))
     (t (or (cl-position sheet sheets :key (lambda (s) (plist-get s :name)) :test #'equal)
            (office-reader-api--signal 'invalid-params (format "No sheet named %s" sheet)
                                       :sheets (vconcat (mapcar (lambda (s) (plist-get s :name)) sheets))))))))

(defun office-reader-api--col-number (letters)
  "0-based column number of the column LETTERS."
  (1- (cl-reduce (lambda (acc c) (+ (* acc 26) (- (upcase c) ?A -1))) letters :initial-value 0)))

(defun office-reader-api--col-letters (n)
  "Column letters of the 0-based column N."
  (let ((s ""))
    (setq n (1+ n))
    (while (> n 0)
      (setq s (concat (string (+ ?A (% (1- n) 26))) s)
            n (/ (1- n) 26)))
    s))

(defun office-reader-api--a1 (ref)
  "The (ROW . COL), 0-based, of the A1 reference REF."
  (unless (string-match "\\`\\$?\\([A-Za-z]+\\)\\$?\\([0-9]+\\)\\'" (or ref ""))
    (office-reader-api--fail 'invalid-params "Not a cell reference: %s" ref))
  (cons (1- (string-to-number (match-string 2 ref)))
        (office-reader-api--col-number (match-string 1 ref))))

(defun office-reader-api--a1-range (range)
  "The (ROW0 COL0 ROW1 COL1), 0-based, of RANGE such as \"A1:C3\" or \"B2\"."
  (let* ((parts (split-string (or range "") ":"))
         (a (office-reader-api--a1 (car parts)))
         (b (office-reader-api--a1 (or (cadr parts) (car parts)))))
    (list (min (car a) (car b)) (min (cdr a) (cdr b)) (max (car a) (car b)) (max (cdr a) (cdr b)))))

(defun office-reader-api--grid-used (index)
  "Used range (ROW0 COL0 ROW1 COL1) of sheet INDEX, or nil when empty."
  (when-let* ((dims (office-reader-grid-dyn-dims office-reader--doc index)))
    (append dims nil)))

(defun office-reader-api--grid-cells (index range)
  "Cells of sheet INDEX in RANGE (an A1 range, or nil for the used range).
Return (:range R :values ROWS :inputs ROWS) with every cell a string."
  (let* ((box (if range (office-reader-api--a1-range range) (office-reader-api--grid-used index))))
    (if (null box)
        (list :range nil :values nil :inputs nil)
      (cl-destructuring-bind (r0 c0 r1 c1) box
        (let ((nrows (1+ (- r1 r0))) (ncols (1+ (- c1 c0))))
          (when (> (* nrows ncols) office-reader-api-max-cells)
            (office-reader-api--signal 'invalid-params
                                       (format "%d cells is more than office-reader-api-max-cells (%d); read a smaller range"
                                               (* nrows ncols) office-reader-api-max-cells)))
          (let (values inputs (row r0))
            (while (<= row r1)
              (let* ((chunk (min 200 (1+ (- r1 row))))
                     (vp (office-reader-grid-dyn-viewport office-reader--doc index row c0 chunk ncols)))
                (dotimes (i chunk)
                  (let ((cells (aref (aref vp 4) i)) vals ins)
                    (dotimes (j ncols)
                      (let ((cell (and (< j (length cells)) (aref cells j))))
                        (push (if cell (aref cell 0) "") vals)
                        (push (if cell (aref cell 1) "") ins)))
                    (push (nreverse vals) values)
                    (push (nreverse ins) inputs)))
                (setq row (+ row chunk))))
            (list :range (format "%s%d:%s%d" (office-reader-api--col-letters c0) (1+ r0)
                                 (office-reader-api--col-letters c1) (1+ r1))
                  :values (nreverse values) :inputs (nreverse inputs))))))))

(cl-defun office-reader-api--q-grid-sheets ()
  "Sheets of the workbook."
  (list :sheets (office-reader-api--grid-sheets)))

(cl-defun office-reader-api--q-grid-used-range (&key sheet)
  "Used range of SHEET."
  (let* ((index (office-reader-api--grid-sheet-index sheet))
         (box (office-reader-api--grid-used index)))
    (list :sheet (plist-get (nth index (office-reader-api--grid-sheets)) :name)
          :range (and box (format "%s%d:%s%d" (office-reader-api--col-letters (nth 1 box)) (1+ (nth 0 box))
                                  (office-reader-api--col-letters (nth 3 box)) (1+ (nth 2 box)))))))

(cl-defun office-reader-api--q-grid-cell (&key ref sheet style)
  "Cell REF of SHEET: input, formula, display text; STYLE adds its formatting."
  (office-reader-api--a1 ref)
  (let* ((index (office-reader-api--grid-sheet-index sheet))
         (info (office-reader--parse-json
                (office-reader-grid-dyn-cell-get office-reader--doc ref index))))
    (if style info (cl-loop for (k v) on info by #'cddr unless (eq k :style) append (list k v)))))

(cl-defun office-reader-api--q-grid-cells (&key range sheet)
  "Display values and inputs of RANGE (default the used range) of SHEET."
  (let ((index (office-reader-api--grid-sheet-index sheet)))
    (append (list :sheet (plist-get (nth index (office-reader-api--grid-sheets)) :name))
            (office-reader-api--grid-cells index range))))

(cl-defun office-reader-api--q-grid-set-cell (&key ref input sheet)
  "Enter INPUT (text, number or =formula) in cell REF of SHEET."
  (office-reader-grid-dyn-set-active-sheet office-reader--doc (office-reader-api--grid-sheet-index sheet))
  (office-reader-backend-execute 'grid office-reader--doc "cell.set"
                                 (list :cell ref :input (format "%s" input))))

(cl-defun office-reader-api--q-grid-set-cells (&key range values sheet (parse t))
  "Enter the rows of VALUES (a list of lists) into RANGE of SHEET.
Strings starting with = are formulas; PARSE nil keeps every string as text."
  (office-reader-grid-dyn-set-active-sheet office-reader--doc (office-reader-api--grid-sheet-index sheet))
  (office-reader-backend-execute 'grid office-reader--doc "range.setValues"
                                 (list :range range :values (vconcat (mapcar #'vconcat values))
                                       :parse (if parse t :false))))

;;;;; Deck

(defun office-reader-api--deck-slides ()
  "Every slide of the current deck: (:index :title :text :notes)."
  (cl-loop for i below (office-reader-deck-dyn-slide-count office-reader--doc)
           collect (let ((text (office-reader-deck-dyn-slide-text office-reader--doc i)))
                     (list :index (1+ i) :title (or (car (split-string text "\n" t)) "")
                           :text text :notes (or (office-reader-deck-dyn-notes office-reader--doc i) "")))))

(cl-defun office-reader-api--q-deck-slides ()
  "Slides with title, text and speaker notes."
  (list :slides (office-reader-api--deck-slides)))

(cl-defun office-reader-api--q-deck-slide (&key index)
  "Slide INDEX (1-based)."
  (let ((slides (office-reader-api--deck-slides)))
    (unless (and (integerp index) (<= 1 index (length slides)))
      (office-reader-api--fail 'invalid-params "Slide %s is outside 1-%d" index (length slides)))
    (nth (1- index) slides)))

(cl-defun office-reader-api--q-deck-sections ()
  "Sections and their slides."
  (list :sections (mapcar (lambda (s) (list :name (plist-get s :name)
                                            :slides (mapcar #'1+ (office-reader-api--list (plist-get s :slides)))))
                          (office-reader-api--list (office-reader-deck-dyn-sections office-reader--doc)))))

;;;;; Word, HWP and PDF

(defun office-reader-api--paragraphs ()
  "The non-empty lines of the current document's text as (:index N :text S)."
  (let ((i 0))
    (cl-loop for line in (split-string (office-reader-backend-text office-reader-format office-reader--doc) "\n")
             do (cl-incf i)
             unless (string-empty-p (string-trim line))
             collect (list :index i :text line))))

(cl-defun office-reader-api--q-paragraphs ()
  "Paragraphs (lines of text) with their 1-based index."
  (list :paragraphs (office-reader-api--paragraphs)))

(cl-defun office-reader-api--q-word-links ()
  "Hyperlinks of the document."
  (list :links (office-reader-word-dyn-links office-reader--doc)))

(cl-defun office-reader-api--q-pdf-page-text (&key page)
  "Text of PAGE (1-based)."
  (list :page page :text (office-reader-api--text 'pdf (let ((r (office-reader-api--range page nil nil office-reader--page-count))) r))))

(cl-defun office-reader-api--q-pdf-form-fields ()
  "Form fields of the PDF."
  (list :fields (plist-get (office-reader-pdf--call office-reader--doc "form_fields" nil) :fields)))

;;;;; EPUB

(cl-defun office-reader-api--q-epub-metadata ()
  "Dublin Core metadata of the book."
  (office-reader-epub-dyn-metadata office-reader--doc))

(cl-defun office-reader-api--q-epub-toc ()
  "The table of contents."
  (list :toc (office-reader-epub-dyn-toc office-reader--doc)))

(cl-defun office-reader-api--q-epub-spine ()
  "The reading order: the chapters of the book."
  (list :spine (office-reader-epub-dyn-spine office-reader--doc)))

(cl-defun office-reader-api--q-epub-chapter-source (&key index)
  "The XHTML source of chapter INDEX (1-based)."
  (let ((count office-reader--page-count))
    (unless (and (integerp index) (<= 1 index count))
      (office-reader-api--fail 'invalid-params "Chapter %s is outside 1-%d" index count))
    (list :index index :xhtml (office-reader-epub-dyn-chapter-xhtml office-reader--doc (1- index)))))

(cl-defun office-reader-api--q-epub-set-metadata (&key key values)
  "Set Dublin Core element KEY (title, creator, ...) to the list VALUES; nil removes it."
  (office-reader-epub-set-metadata key (office-reader-api--list values))
  (list :key key :values values))

(dolist (spec
         '((grid sheets office-reader-api--q-grid-sheets "Sheets of the workbook" nil)
           (grid used-range office-reader-api--q-grid-used-range "Used range of a sheet (:sheet)" nil)
           (grid cell office-reader-api--q-grid-cell "One cell (:ref :sheet :style)" nil)
           (grid cells office-reader-api--q-grid-cells "Values and inputs of a range (:range :sheet)" nil)
           (grid set-cell office-reader-api--q-grid-set-cell "Enter a value or formula (:ref :input :sheet)" t)
           (grid set-cells office-reader-api--q-grid-set-cells "Enter rows of values (:range :values :sheet :parse)" t)
           (deck slides office-reader-api--q-deck-slides "Slides with title, text and notes" nil)
           (deck slide office-reader-api--q-deck-slide "One slide (:index)" nil)
           (deck sections office-reader-api--q-deck-sections "Sections and their slides" nil)
           (word paragraphs office-reader-api--q-paragraphs "Paragraphs with their index" nil)
           (word links office-reader-api--q-word-links "Hyperlinks" nil)
           (hwp paragraphs office-reader-api--q-paragraphs "Paragraphs with their index" nil)
           (pdf page-text office-reader-api--q-pdf-page-text "Text of one page (:page)" nil)
           (pdf form-fields office-reader-api--q-pdf-form-fields "Form fields" nil)
           (epub metadata office-reader-api--q-epub-metadata "Dublin Core metadata" nil)
           (epub toc office-reader-api--q-epub-toc "Table of contents" nil)
           (epub spine office-reader-api--q-epub-spine "Reading order" nil)
           (epub chapter-source office-reader-api--q-epub-chapter-source "XHTML source of a chapter (:index)" nil)
           (epub set-metadata office-reader-api--q-epub-set-metadata "Set a metadata element (:key :values)" t)))
  (cl-destructuring-bind (format kind fn doc edit) spec
    (office-reader-api-define-query format kind fn doc :edit edit)))

;;;; Org

(defun office-reader-api--org-source (source)
  "The (TEXT DIR FILE) of the Org SOURCE, a file name or a buffer.  FILE is nil for a buffer without one."
  (if (bufferp source)
      (with-current-buffer source
        (list (buffer-substring-no-properties (point-min) (point-max))
              (or (and buffer-file-name (file-name-directory buffer-file-name)) default-directory)
              buffer-file-name))
    (let ((file (expand-file-name source)))
      (unless (file-regular-p file)
        (office-reader-api--signal 'file-not-found (format "No such file: %s" file) :file file))
      (list (with-temp-buffer (insert-file-contents file) (buffer-string))
            (file-name-directory file) file))))

(cl-defun office-reader-api-org-export (source format &key output)
  "Export the Org SOURCE (a file or a buffer) to FORMAT (docx, pptx, xlsx, pdf, epub, hwpx ...).
FORMAT is one of `office-reader-org-export-formats'.  Without OUTPUT the files
land beside the Org file, as `org-export' does; with OUTPUT they go there: a
file name for a single output, a directory when the format writes several
files.  Returns (:format F :files [...])."
  (office-reader-api--guard
    (require 'org)
    (require 'office-reader-org-export)
    (let* ((format (if (symbolp format) format (intern format)))
           (_ (unless (assq format office-reader-org-export-formats)
                (office-reader-api--signal 'invalid-params (format "Unknown Org export format %s" format)
                                           :formats (vconcat (mapcar (lambda (f) (symbol-name (car f)))
                                                                     office-reader-org-export-formats)))))
           (parts (office-reader-api--org-source source))
           (text (nth 0 parts)) (dir (nth 1 parts)) (file (nth 2 parts))
           (stage (and output (make-temp-file "office-reader-api-org-" t)))
           (name (if file (file-name-nondirectory file) "export.org")))
      (unless (or file output)
        (office-reader-api--fail 'invalid-params "A buffer without a file needs :output"))
      (unwind-protect
          (let ((files
                 (with-temp-buffer
                   (insert text)
                   (setq default-directory dir
                         buffer-file-name (if stage (expand-file-name name stage) file))
                   (let ((org-inhibit-startup t) (inhibit-message t)) (org-mode))
                   (set-buffer-modified-p nil)
                   (office-reader-org-export-to-file format)
                   (copy-sequence office-reader-org-export-last-files))))
            (when output
              (let ((output (expand-file-name output)))
                (if (cdr files)
                    (progn (make-directory output t)
                           (setq files (mapcar (lambda (f) (rename-file f (expand-file-name (file-name-nondirectory f) output) t)
                                                 (expand-file-name (file-name-nondirectory f) output))
                                               files)))
                  (make-directory (file-name-directory output) t)
                  (rename-file (car files) output t)
                  (setq files (list output)))))
            (list :format (symbol-name format) :files (vconcat files)))
        (when stage (delete-directory stage t))))))

(cl-defun office-reader-api-org-template (source &key force dry-run babel)
  "Generate the documents the #+TEMPLATE: keywords of the Org file SOURCE ask for.
Outputs newer than the Org file and the template are kept unless FORCE.
DRY-RUN writes nothing and reports what fills each placeholder.  BABEL
allows source blocks to run.  Returns (:written [...] :current [...]), or with
DRY-RUN (:report [...] :problems N)."
  (office-reader-api--guard
    (require 'org)
    (require 'office-reader-org-template)
    (let* ((file (expand-file-name (if (bufferp source) (or (buffer-file-name source) "") source)))
           (created (not (find-buffer-visiting file)))
           (buffer (or (find-buffer-visiting file)
                       (progn (unless (file-regular-p file)
                                (office-reader-api--signal 'file-not-found (format "No such file: %s" file) :file file))
                              (let ((org-inhibit-startup t) (enable-local-variables nil)) (find-file-noselect file))))))
      (unwind-protect
          (with-current-buffer buffer
            (unless (derived-mode-p 'org-mode) (let ((org-inhibit-startup t)) (org-mode)))
            (let ((office-reader-org-template-babel (or babel (bound-and-true-p office-reader-org-template-babel))))
              (if dry-run
                  (let ((report (office-reader-org-template-validate)))
                    (list :report (office-reader-api-json report)
                          :problems (office-reader-org-template--problems report)))
                (let* ((ctx (office-reader-org-template-collect))
                       (results (office-reader-org-template--run-plan ctx (office-reader-org-template--plan ctx) (not force))))
                  (list :written (vconcat (mapcar #'car (cl-remove-if-not (lambda (r) (eq (cdr r) 'written)) results)))
                        :current (vconcat (mapcar #'car (cl-remove-if-not (lambda (r) (eq (cdr r) 'current)) results))))))))
        (when created (with-current-buffer buffer (set-buffer-modified-p nil)) (kill-buffer buffer))))))

;;;; Weavon importer

(cl-defun office-reader-api-import (source &key from to output (standalone t))
  "Import SOURCE file via Weavon into format TO (default \"org\") at OUTPUT.
FROM overrides input format detection (nil lets Weavon auto-detect).
STANDALONE non-nil emits standalone document metadata/templates.
Returns (:source SRC :from FROM :to TO :output OUTPUT)."
  (office-reader-api--guard
    (require 'office-reader-weavon)
    (let ((file (expand-file-name source)))
      (unless (file-regular-p file)
        (office-reader-api--signal 'file-not-found (format "No such file: %s" file) :file file))
      (office-reader-import-file file :from from :to to :output output :standalone standalone))))

(defun office-reader-api-weavon-formats ()
  "Input (readers) and output (writers) formats supported by Weavon."
  (office-reader-api--guard
    (require 'office-reader-weavon)
    (list :version (office-reader-weavon-version)
          :readers (vconcat (office-reader-weavon-readers))
          :writers (vconcat (office-reader-weavon-writers)))))

;;;; Modules and document formats

(defun office-reader-api-document-formats ()
  "The document formats office-reader opens and whether their engine module is installed."
  (vconcat
   (mapcar (lambda (entry)
             (let ((fmt (car entry)))
               (list :format (symbol-name fmt) :name (plist-get (cdr entry) :name)
                     :unit (symbol-name (office-reader-api--unit fmt))
                     :render (office-reader-api--bool (plist-get (office-reader-api--descriptor fmt) :render))
                     :module (office-reader-module-path fmt)
                     :available (office-reader-api--bool (office-reader-module-path fmt)))))
           (reverse office-reader-formats))))

(provide 'office-reader-api)
;;; office-reader-api.el ends here
