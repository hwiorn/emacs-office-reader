;;; office-reader-executability-test.el --- Every visible engine row must run  -*- lexical-binding: t; -*-

;;; Commentary:

;; The command-map validator proves a row is reachable, not that it runs.  This
;; sweep opens a fixture of each format in edit mode and runs every visible
;; engine row of its command map through `office-reader-run-engine-command',
;; each on a freshly opened document with something selected.  Prompts are
;; answered from the parameter schema (`office-reader-params-field-reader'),
;; forms that open are filled from their schema and confirmed, and file and
;; yes/no prompts are stubbed.
;;
;; A row fails when running it ends in "not implemented", "has no engine tool",
;; an unknown command, a missing or invalid parameter, or a dialog that no
;; form opens (`has no form', `has no handler').  An engine that merely
;; refuses the call (disabled in this state, a value out of range) is counted
;; as refused, not failed.  Every visible `ui.*' row must resolve to a real
;; command.
;;
;; `office-reader-executability-formats' lists the formats that must pass
;; (all six).  A format left out of it is skipped unless
;; OFFICE_READER_SWEEP_LIST_ALL is set; then it runs and only reports its
;; failing list (messages and, when
;; OFFICE_READER_SWEEP_REPORT names a directory, FORMAT.txt there), so they
;; can be enabled when their rows are fixed.  OFFICE_READER_SWEEP_FORMATS
;; (e.g. "hwp pdf") overrides the list of formats that must pass.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-grid)
(require 'office-reader-deck)
(require 'office-reader-word)
(require 'office-reader-epub)
(require 'office-reader-hwp)
(require 'office-reader-pdf)
(require 'office-reader-photo)
(require 'office-reader-vector)
(require 'office-reader-results)

(defvar office-reader-executability-formats
  (if-let* ((env (getenv "OFFICE_READER_SWEEP_FORMATS")))
      (mapcar #'intern (split-string env "[ ,]+" t))
    '(grid deck word epub hwp pdf photo vector))
  "Formats whose sweep must pass; others only report their failing rows.")

(defconst oex--fixtures
  (expand-file-name "fixtures/" (file-name-directory (or load-file-name buffer-file-name))))

(defconst oex--fixture-files
  '((grid . "grid/ext.xlsx") (deck . "deck/sample.pptx") (word . "word/sample.docx")
    (epub . "epub/epub3-ko.epub") (hwp . "hwp/sample.hwpx") (pdf . "pdf/korean-chrome.pdf")
    (photo . "photo/sample.psd")
    (vector . "vector/dusk-poster.vectorcraft"))
  "The fixture each format's sweep opens.")

(defconst oex--failure-patterns
  (rx (or "not implemented" "has no engine tool" "unknown command" "no engine command"
          "missing `" "is required" (seq "has no form" eos) "has no handler" "does not support"
          "did not finish" "waits for key input"))
  "Messages that mean a row does not run.
A value the engine refuses (`invalid parameters ...: no such object') or a state
it cannot act in is a refusal, not a failure.")

(defconst oex--skipped
  '("file.close" "file.exit" "file.quit" "app.quit" "window.close" "window.new" "file.new"
    "file.open" "file.saveChanges" "file.recovery.open" "file.recovery.discard"
    ;; Pointer tools that wait for the next mouse drag; their own tests drive them
    ;; with synthetic events (orp-marquee-zoom-...).
    "view.marquee_zoom")
  "Rows that end or replace the session, or wait for a mouse drag; they are not run.")

;;;; Sample values

(defun oex--png-file ()
  "A small PNG file for commands that take a picture path."
  (let ((file (expand-file-name "sample.png" (make-temp-file "oex" t))))
    (let ((coding-system-for-write 'no-conversion))
      (with-temp-file file
        (set-buffer-multibyte nil)
        (insert (base64-decode-string
                 "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="))))
    file))

(defvar oex--png nil "Path of the sample PNG for the current sweep.")

(defconst oex--sample-strings
  `((,(rx bos (or "path" "file" "image" "picture") eos) . :png)
    (,(rx bos (or "source" "sources") eos) . "A1:A2")
    (,(rx bos (or "target" "destination") eos) . "D1:D3")
    (,(rx bos (or "range" "cell" "at" "ref" "reference" "to" "set" "changing" "anchor") eos) . "B2")
    (,(rx bos (or "column" "col") eos) . "B")
    (,(rx (or "color" "colour" "fill")) . "FF0000")
    (,(rx (or "base64" "data")) . "QUJD")
    (,(rx (or "url" "link" "href")) . "https://example.org/")
    (,(rx "latex") . "x^2")
    (,(rx "field") . "Item")
    (,(rx (or "name" "title" "text" "word" "what" "find" "with" "label" "tag" "formula")) . "Sample"))
  "Sample strings by parameter name.")

(defun oex--sample-string (name)
  "A plausible string for the parameter NAME."
  (let ((hit (cl-find-if (lambda (entry) (string-match-p (car entry) name)) oex--sample-strings)))
    (pcase (cdr hit)
      (:png oex--png)
      ('nil "1")
      (value value))))

(defun oex--sample (field _default)
  "A value for FIELD, as the engine takes it."
  (let ((name (plist-get field :name)))
    (pcase (plist-get field :type)
      ('bool t)
      ('enum (car (plist-get field :choices)))
      ('int 1)
      ('number 12)
      ('array (if (eq (plist-get field :items) 'string) ["Sample"] [1 2]))
      ('json (cond ((equal name "keys") [(:column "A" :order "asc")])
                   ((string-match-p "values\\|rows" name) [["a"]])
                   (t '(:x 1))))
      ('any (if (string-match-p (rx bos (or "sheet" "id" "ids" "index" "slide" "page") eos) name)
                0
              (oex--sample-string name)))
      (_ (oex--sample-string name)))))

(defun oex--sample-text (field)
  "The text that fills FIELD in a form."
  (let ((value (oex--sample field nil)))
    (cond ((eq value t) "true")
          ((stringp value) value)
          ((numberp value) (number-to-string value))
          (t (json-serialize value)))))

;;;; Running one row

(defun oex--forms ()
  "The open parameter form buffers."
  (cl-remove-if-not (lambda (b) (with-current-buffer b (derived-mode-p 'office-reader-dialog-mode)))
                    (buffer-list)))

(defun oex--fill-and-confirm (form)
  "Fill the required fields of FORM (and the first member of a one-of) and press OK."
  (with-current-buffer form
    (let ((schema office-reader-dialog--schema) (names nil))
      (dolist (field (plist-get schema :fields))
        (when (plist-get field :required) (push field names)))
      (dolist (group (plist-get schema :one-of))
        (push (office-reader-params--field-named schema (car group)) names))
      (dolist (field (nreverse names))
        (office-reader-dialog-set form (plist-get field :name) (oex--sample-text field))))
    (office-reader-dialog-ok form)))

(defun oex--no-key (&rest _)
  "Stand-in for the key readers: a row that waits for a key press cannot be swept."
  (error "waits for key input"))

(defun oex--run-row (format id)
  "Run engine row ID of FORMAT; return nil, `refused' or a failure message."
  (let ((outcome nil))
    (cl-letf (((symbol-function 'read-string) (lambda (_prompt &optional initial &rest _) (or initial "1")))
              ((symbol-function 'read-number) (lambda (_prompt &optional default &rest _) (or default 1)))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (let ((candidates (if (functionp collection) nil (mapcar (lambda (c) (if (consp c) (car c) c)) collection))))
                   (if candidates (format "%s" (car candidates)) "1"))))
              ((symbol-function 'read-file-name) (lambda (&rest _) oex--png))
              ((symbol-function 'y-or-n-p) (lambda (&rest _) nil))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) nil))
              ((symbol-function 'read-passwd) (lambda (&rest _) "secret"))
              ((symbol-function 'read-from-minibuffer) (lambda (_prompt &optional initial &rest _) (or initial "1")))
              ((symbol-function 'read-char) #'oex--no-key)
              ((symbol-function 'read-key) #'oex--no-key)
              ((symbol-function 'read-event) #'oex--no-key)
              ((symbol-function 'read-char-choice) (lambda (_prompt chars &rest _) (car chars)))
              ((symbol-function 'read-directory-name) (lambda (&rest _) temporary-file-directory))
              ((symbol-function 'completing-read-multiple) (lambda (&rest _) nil))
              ((symbol-function 'browse-url) #'ignore)
              ((symbol-function 'find-file) #'ignore)
              ((symbol-function 'pop-to-buffer) (lambda (buffer &rest _) (set-buffer buffer)))
              ((symbol-function 'message) #'ignore))
      (let ((office-reader-params-field-reader #'oex--sample)
            (overriding-terminal-local-map nil))  ; rows that arm a repeat map must not leave it
        (condition-case err
            (with-timeout (20 (setq outcome "the row did not finish in 20 s (waiting for input?)"))
              (office-reader-run-engine-command format id)
              (dotimes (_ 3)
                (dolist (form (oex--forms))
                  (oex--fill-and-confirm form))))
          (error (setq outcome (error-message-string err))))))
    (dolist (form (oex--forms)) (kill-buffer form))
    (cond ((null outcome) nil)
          ((string-match-p oex--failure-patterns outcome) outcome)
          (t 'refused))))

;;;; Preparing a document

(defun oex--prepare (format)
  "Put something in the open document of FORMAT that rows can act on."
  (pcase format
    ('grid (office-reader-execute "selection.set" '(:range "A1:B3")))
    ('deck (office-reader-execute "slide.go" '(:index 1))
           (office-reader-execute "selection.select" '(:ids [263])))
    ('word (office-reader-run-command "caret.docStart")
           (office-reader-select-word))
    (_ nil)))

(defmacro oex--with-document (format &rest body)
  "Open FORMAT's fixture in edit mode, run BODY, and clean up."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "oex" t))
          (name (cdr (assq ,format oex--fixture-files)))
          (file (expand-file-name (file-name-nondirectory name) dir))
          (large-file-warning-threshold nil)
          (office-reader-deck-recovery-directory (expand-file-name "recovery" dir))
          (office-reader-places-file (expand-file-name "places.eld" dir))
          (office-reader--places nil)
          (existing (buffer-list))
          (timers (append timer-list timer-idle-list))
          buf)
     (copy-file (expand-file-name name oex--fixtures) file)
     (setq buf (find-file file))
     (unwind-protect
         (with-current-buffer buf
           (when (office-reader-backend-editable-p office-reader-format office-reader--doc)
             (office-reader-toggle-read-only 1))
           ,@body)
       (when (buffer-live-p buf)
         (with-current-buffer buf (set-buffer-modified-p nil))
         (kill-buffer buf))
       (dolist (b (buffer-list))
         (unless (memq b existing) (kill-buffer b)))
       (dolist (timer (append timer-list timer-idle-list))
         (unless (memq timer timers) (cancel-timer timer)))
       (setq unread-command-events nil)
       ;; A row that opens a ribbon prefix must not leave it active for the
       ;; tests that run after the sweep.  `transient-quit-all' only marks the
       ;; exit, which `post-command-hook' finishes; batch Emacs runs no command
       ;; loop, so exit the way transient does after an error.
       (when (and (featurep 'transient) (bound-and-true-p transient--prefix))
         (transient--emergency-exit))
       (delete-other-windows)
       (switch-to-buffer "*scratch*")
       (delete-directory dir t))))

;;;; The sweep

(defun oex--module-ready-p (format)
  "Non-nil when FORMAT's module is built; skips the test unless it is required."
  (let ((ready (or (featurep (intern (format "office-reader-%s-dyn" format)))
                   (office-reader-module-path format))))
    (if (member (symbol-name format)
                (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready (ert-skip (format "office-reader-%s-dyn is not built" format))))
    (office-reader-require-module format)
    t))

(defun oex--engine-ids (format)
  "Ids of the visible engine rows of FORMAT that are offered while editing."
  (cl-loop for entry in (office-reader-commands-entries format)
           for id = (plist-get entry :id)
           when (and (not (string-prefix-p "ui." id))
                     (not (eq (plist-get entry :mode) 'view)))
           collect id))

(defun oex--ui-failures (format)
  "Failure messages of the visible `ui.*' rows of FORMAT that have no command."
  (cl-loop for entry in (office-reader-commands-entries format)
           for id = (plist-get entry :id)
           when (and (string-prefix-p "ui." id)
                     (not (office-reader-commands-ui-command format id)))
           collect (cons id "ui row is not implemented")))

(defun oex--sweep (format)
  "Run the sweep for FORMAT; return (:ran N :refused N :skipped N :failures ALIST)."
  (let ((oex--png (oex--png-file)) (ran 0) (refused 0) (skipped 0)
        (failures (oex--ui-failures format)))
    (dolist (id (oex--engine-ids format))
      (if (member id oex--skipped)
          (cl-incf skipped)
        (oex--with-document format
          (oex--prepare format)
          (let ((outcome (oex--run-row format id)))
            (cl-incf ran)
            (cond ((eq outcome 'refused) (cl-incf refused))
                  (outcome (push (cons id outcome) failures)))))))
    (list :ran ran :refused refused :skipped skipped :failures (nreverse failures))))

(defun oex--report (format result)
  "Print the RESULT of FORMAT's sweep and write it to the report directory."
  (let ((lines (cl-loop for (id . message) in (plist-get result :failures)
                        collect (format "%s: %s" id (truncate-string-to-width message 160)))))
    (message "sweep %s: %d ran, %d refused by the engine, %d skipped, %d failed"
             format (plist-get result :ran) (plist-get result :refused)
             (plist-get result :skipped) (length lines))
    (dolist (line lines) (message "  FAIL %s" line))
    (when-let* ((dir (getenv "OFFICE_READER_SWEEP_REPORT")))
      (make-directory dir t)
      (with-temp-file (expand-file-name (format "%s.txt" format) dir)
        (insert (format "ran %d refused %d skipped %d failed %d\n"
                        (plist-get result :ran) (plist-get result :refused)
                        (plist-get result :skipped) (length lines))
                (mapconcat #'identity lines "\n") "\n")))
    lines))

(defmacro oex--define-sweep (format)
  "Define the sweep test of FORMAT."
  `(ert-deftest ,(intern (format "oex-%s-every-visible-row-runs" format)) ()
     (unless (or (memq ',format office-reader-executability-formats)
                 (getenv "OFFICE_READER_SWEEP_LIST_ALL"))
       (ert-skip (format "%s is not enabled yet; set OFFICE_READER_SWEEP_LIST_ALL=1 to list its failing rows"
                         ',format)))
     (oex--module-ready-p ',format)
     (let ((lines (oex--report ',format (oex--sweep ',format))))
       (if (memq ',format office-reader-executability-formats)
           (should-not lines)
         (when lines (ert-skip (format "%d failing rows listed above" (length lines))))))))

(oex--define-sweep grid)
(oex--define-sweep deck)
(oex--define-sweep word)
(oex--define-sweep epub)
(oex--define-sweep hwp)
(oex--define-sweep pdf)
(oex--define-sweep photo)
(oex--define-sweep vector)

(provide 'office-reader-executability-test)
;;; office-reader-executability-test.el ends here
