;;; office-reader-results.el --- UI requests and data results of engine commands  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; An engine command can do more than edit: it can ask the host to open a
;; dialog (Format Cells, Sort, Font, ...), show a message or start editing a
;; cell, and it can return data instead of an edit (spelling issues, a print
;; PDF, the document properties).  `office-reader-execute' passes every
;; result to `office-reader-results-handle', which
;;
;; - opens the form of each dialog request: the form of the command's own
;;   parameter schema (seeded with the request's values and previewed live
;;   when the command edits), or the function registered for the dialog in
;;   `office-reader-dialog-kinds'; a dialog nothing can open is an error,
;;   never dropped;
;; - shows data results: the issues list with jumps, the print PDF written
;;   to a file and offered, the properties and options in a describe buffer.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-params)
(require 'office-reader-dialog)

(declare-function office-reader-run-command "office-reader-commands")
(declare-function office-reader-deck-goto "office-reader-deck")

(defvar office-reader-results-inhibit nil
  "Non-nil while a form previews a command: results are not shown.")

(defvar office-reader-dialog-kinds nil
  "Alist of dialog id to a function opening that dialog.
The function takes (FORMAT COMMAND-ID PARAMS REQUEST RESULT): the command that
asked, the params it ran with, the engine's request plist and the command's
result.  A dialog without an entry gets the form of its command's schema.")

(defvar office-reader-dialog-schema-function nil
  "Function (FORMAT COMMAND-ID) returning the parameter schema of an engine command.
`office-reader-commands' sets it; the schema comes from the format's catalog.")

(defvar office-reader-dialog-mutating-function nil
  "Function (FORMAT COMMAND-ID) telling whether the command edits the document.")

;;;; Requests

(defun office-reader-results--known-params (schema params)
  "The entries of the plist PARAMS that SCHEMA has a field for."
  (let ((names (mapcar (lambda (f) (office-reader-params-key (plist-get f :name)))
                       (plist-get schema :fields)))
        known)
    (cl-loop for (key value) on params by #'cddr
             when (memq key names) do (setq known (plist-put known key value)))
    known))

(defun office-reader-results-open-form (format id params title schema &optional defaults build)
  "Open the form for SCHEMA that runs command ID of FORMAT with PARAMS plus its values.
TITLE labels the form; DEFAULTS seeds its fields; BUILD, when given, turns the
form's plist into the command's params (default: the plist itself).  A command
that edits the document previews live."
  (let* ((merge (lambda (form) (append (if build (funcall build form) form) params)))
         (mutating (and office-reader-dialog-mutating-function
                        (funcall office-reader-dialog-mutating-function format id)))
         (buffer (current-buffer)))
    (office-reader-dialog-open
     title schema
     :defaults defaults
     :source buffer
     :on-ok (lambda (form)
              (condition-case err
                  (office-reader-execute id (funcall merge form))
                (user-error
                 (if-let* ((asked (office-reader-params-require-missing schema (cadr err))))
                     (office-reader-results-open-form format id params title asked
                                                      (funcall merge form) build)
                   (signal (car err) (cdr err))))))
     :preview (and mutating
                   (list :apply (lambda (form)
                                  (let ((office-reader-results-inhibit t))
                                    (office-reader-execute id (funcall merge form))))
                         :undo (lambda ()
                                 (let ((office-reader-results-inhibit t))
                                   (office-reader-run-command "edit.undo"))))))))

(defun office-reader-results--schema-dialog (format id params request)
  "Open the form of command ID's own schema for the dialog REQUEST."
  (let* ((schema (and office-reader-dialog-schema-function
                      (funcall office-reader-dialog-schema-function format id)))
         (schema (if-let* ((alternatives (plist-get schema :alternatives)))
                     (car alternatives)
                   schema)))
    (unless (plist-get schema :fields)
      (user-error "office-reader: the %s dialog of %s has no form" (plist-get request :id) id))
    (office-reader-results-open-form
     format id params (or (plist-get request :id) id) schema
     (append (office-reader-results--known-params schema (plist-get request :params))
             (office-reader-results--known-params schema params)))))

(defun office-reader-results--dialog (format id params request result)
  "Open the dialog REQUEST asked by command ID."
  (let ((opener (alist-get (plist-get request :id) office-reader-dialog-kinds
                           nil nil #'equal)))
    (if opener
        (funcall opener format id params request result)
      (office-reader-results--schema-dialog format id params request))))

(defun office-reader-results--request (format id params request result)
  "Handle one UI REQUEST of command ID."
  (pcase (plist-get request :kind)
    ("dialog" (office-reader-results--dialog format id params request result))
    ("message" (message "%s" (plist-get request :text)))
    ("openUrl" (browse-url (plist-get request :url)))
    ("editCell" (office-reader-results--edit-cell request))
    ("insertName" (office-reader-results--insert-name request))
    ("scrollTo" (office-reader--redisplay))
    ((or "pane" "media" "windows" "toggle" "interfaceTheme" "focus")
     (message "office-reader: %s asks for the %s of the desktop app, which Emacs does not have"
              id (plist-get request :kind)))
    ("startShow" (office-reader-results--start-show id))
    (kind (user-error "office-reader: %s asked for \"%s\", which has no handler" id kind))))

(defvar office-reader-results-edit-cell-function nil
  "Function (TEXT) that starts editing the active cell with TEXT, or nil.")

(defun office-reader-results--edit-cell (request)
  "Start editing the active cell as REQUEST asks."
  (if office-reader-results-edit-cell-function
      (funcall office-reader-results-edit-cell-function (plist-get request :text))
    (user-error "office-reader: this document has no cell to edit")))

(defvar office-reader-results-insert-name-function nil
  "Function (NAME) that puts the defined NAME into the cell being edited, or nil.")

(defun office-reader-results--insert-name (request)
  "Put the defined name REQUEST asks for into the cell being edited."
  (if office-reader-results-insert-name-function
      (funcall office-reader-results-insert-name-function (plist-get request :name))
    (user-error "office-reader: this document has no cell to put a name in")))

(defun office-reader-results--start-show (id)
  "Start the slide show for command ID."
  (if-let* ((command (cl-find-if #'commandp '(office-reader-deck-show-from-current
                                              office-reader-presentation-mode))))
      (call-interactively command)
    (user-error "office-reader: %s cannot start a slide show here" id)))

;;;; Data

(defvar office-reader-results-describe-ids
  '("file.properties" "file.options" "file.info" "review.wordCount" "review.proofing"
    "proof.packs" "outline.state" "view.state" "format.state" "file.recovery.list"
    "document.inspect" "document.pixel" "document.sampleColor" "file.fileInfo")
  "Commands whose result is data to read: shown in a describe buffer.")

(defun office-reader-results--plist-p (value)
  "Non-nil when VALUE is a non-empty plist with keyword keys."
  (and (consp value) (keywordp (car value)) (zerop (% (length value) 2))))

(defun office-reader-results--insert-value (value indent)
  "Insert VALUE, a result tree of plists and lists, indented by INDENT."
  (cond
   ((office-reader-results--plist-p value)
    (cl-loop for (key val) on value by #'cddr
             do (insert (make-string indent ?\s) (propertize (substring (symbol-name key) 1)
                                                             'face 'font-lock-keyword-face)
                        ":")
             (if (or (office-reader-results--plist-p val) (and (consp val) (listp (car val))))
                 (progn (insert "\n") (office-reader-results--insert-value val (+ indent 2)))
               (insert " ")
               (office-reader-results--insert-value val 0)
               (insert "\n"))))
   ((and (consp value) (listp (car value)))
    (dolist (item value)
      (insert (make-string indent ?\s) "-\n")
      (office-reader-results--insert-value item (+ indent 2))))
   ((consp value) (insert (mapconcat (lambda (v) (format "%s" v)) value ", ")))
   ((null value) (insert "none"))
   ((eq value :false) (insert "no"))
   ((eq value t) (insert "yes"))
   (t (insert (format "%s" value)))))

(defun office-reader-results-describe (title result)
  "Show RESULT, a plist or list of plists, in a read-only buffer named after TITLE."
  (let ((buffer (get-buffer-create (format "*Office Reader: %s*" title))))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (propertize title 'face 'bold) "\n\n")
        (office-reader-results--insert-value result 0)
        (goto-char (point-min)))
      (special-mode))
    (pop-to-buffer buffer)
    buffer))

(defun office-reader-results--write-pdf (base64)
  "Write the PDF in BASE64 to a file the user names and offer to open it."
  (let* ((default (and buffer-file-name (concat (file-name-sans-extension buffer-file-name)
                                                ".pdf")))
         (file (expand-file-name (read-file-name "Save PDF as: " nil default nil
                                                 (and default (file-name-nondirectory default))))))
    (let ((coding-system-for-write 'no-conversion))
      (with-temp-file file
        (set-buffer-multibyte nil)
        (insert (base64-decode-string base64))))
    (message "Wrote %s" file)
    (when (y-or-n-p (format "Open %s? " (file-name-nondirectory file)))
      (find-file file))
    file))

;;;; Issues

(defvar-local office-reader-results--issues-source nil "Document buffer of an issues list.")
(defvar-local office-reader-results--issues nil "Issues of an issues list buffer, by line.")

(defvar office-reader-results-issue-jumpers nil
  "Alist of format to a function (ISSUE) that goes to where ISSUE is.")

(defun office-reader-results--issue-line (issue)
  "One line describing ISSUE."
  (let ((where (or (plist-get issue :cell)
                   (and (plist-get issue :slide) (format "slide %d" (1+ (plist-get issue :slide))))
                   (and (plist-get issue :page) (format "page %d" (1+ (plist-get issue :page))))
                   "")))
    (format "%-10s %s%s" where
            (or (plist-get issue :word) (plist-get issue :message) (plist-get issue :text) "")
            (if-let* ((suggestions (plist-get issue :suggestions)))
                (format "  ->  %s" (mapconcat #'identity suggestions ", "))
              ""))))

(defun office-reader-results-issue-visit ()
  "Go to the issue on this line in the document."
  (interactive)
  (let ((issue (nth (1- (line-number-at-pos)) office-reader-results--issues))
        (source office-reader-results--issues-source))
    (unless issue (user-error "No issue on this line"))
    (unless (buffer-live-p source) (user-error "The document is gone"))
    (pop-to-buffer source)
    (if-let* ((jumper (alist-get office-reader-format office-reader-results-issue-jumpers)))
        (funcall jumper issue)
      (user-error "office-reader: %s cannot jump to an issue" office-reader-format))))

(defun office-reader-results--jump-to-slide (issue)
  "Show the slide of the spelling ISSUE."
  (office-reader-deck-goto (or (plist-get issue :slide) 0)))

(setf (alist-get 'deck office-reader-results-issue-jumpers)
      #'office-reader-results--jump-to-slide)

(defvar-keymap office-reader-results-issues-mode-map
  :doc "Keys of the issues list."
  "RET" #'office-reader-results-issue-visit)

(define-derived-mode office-reader-results-issues-mode special-mode "Office-Issues"
  "List of issues found in a document; \\[office-reader-results-issue-visit] jumps to one.")

(defun office-reader-results-show-issues (title issues)
  "Show ISSUES (a list of plists) of the current document in a list named TITLE."
  (let ((source (current-buffer))
        (buffer (get-buffer-create (format "*Office Reader: %s*" title))))
    (with-current-buffer buffer
      (office-reader-results-issues-mode)
      (setq office-reader-results--issues-source source
            office-reader-results--issues issues)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (dolist (issue issues)
          (insert (office-reader-results--issue-line issue) "\n"))
        (goto-char (point-min))))
    (pop-to-buffer buffer)
    buffer))

;;;; Entry point

(defun office-reader-results--issues-of (result)
  "The issue plists in RESULT, or nil when it has none."
  (cond ((and (office-reader-results--plist-p result) (plist-member result :issues))
         (or (plist-get result :issues) 'none))
        ((and (consp result) (office-reader-results--plist-p (car result))
              (or (plist-member (car result) :word) (plist-member (car result) :issues)))
         result)))

(defun office-reader-results--data (id result)
  "Show the data RESULT of command ID, if it is data.
A backend that wraps the engine's value with an edit state keeps it in `:result'."
  (let* ((result (if (and (consp result) (plist-member result :result))
                     (plist-get result :result)
                   result))
         (issues (office-reader-results--issues-of result)))
    (cond
     ((and (office-reader-results--plist-p result) (stringp (plist-get result :base64))
           (string-prefix-p "file.print" id))
      (office-reader-results--write-pdf (plist-get result :base64)))
     (issues
      (if (eq issues 'none)
          (message "No issues found")
        (office-reader-results-show-issues (format "Issues (%s)" id) issues)))
     ((and (member id office-reader-results-describe-ids) result
           (or (office-reader-results--plist-p result) (consp result)))
      (office-reader-results-describe id result)))))

(defun office-reader-results-handle (id params result requests)
  "Show what command ID with PARAMS asked for (REQUESTS) and returned in RESULT."
  (unless office-reader-results-inhibit
    (dolist (request requests)
      (office-reader-results--request office-reader-format id params request result))
    (office-reader-results--data id result)))

(add-hook 'office-reader-execute-functions #'office-reader-results-handle)

(provide 'office-reader-results)
;;; office-reader-results.el ends here
