;;; office-reader-org-template-util.el --- Helpers of the Org template tests  -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org)
(require 'office-reader-org-template)

(defconst ort-test--fixtures
  (expand-file-name "fixtures/org-template/" (file-name-directory (or load-file-name buffer-file-name)))
  "Directory of the Org template fixtures.")

(defun ort-test--context (text &optional babel)
  "Template context of the Org TEXT; BABEL evaluates the named source blocks."
  (with-temp-buffer
    (insert text)
    (let ((org-inhibit-startup t)) (org-mode))
    (setq default-directory (file-name-as-directory temporary-file-directory))
    (office-reader-org-template-collect nil babel)))

(defun ort-test--module (format)
  "Load the module of FORMAT (a symbol), or skip unless its use is required."
  (let ((ready (or (featurep (office-reader-module-feature format)) (office-reader-module-path format))))
    (if (member (symbol-name format)
                (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready (ert-skip (format "the %s module is not built" format))))
    (office-reader-require-module format)))

(defvar ort-test--dir nil "Scratch directory of the running test.")

(defmacro ort-test--with-dir (&rest body)
  "Run BODY with `ort-test--dir' a fresh directory that is removed afterwards."
  (declare (indent 0))
  `(let ((ort-test--dir (file-name-as-directory (make-temp-file "ort-test" t))))
     (unwind-protect (progn ,@body) (delete-directory ort-test--dir t))))

(defun ort-test--file (name)
  "Absolute NAME inside `ort-test--dir'."
  (expand-file-name name ort-test--dir))

(defun ort-test--fixture (name)
  "Copy the fixture NAME into `ort-test--dir'; return the copy."
  (let ((target (ort-test--file name)))
    (make-directory (file-name-directory target) t)
    (copy-file (expand-file-name name ort-test--fixtures) target t)
    target))

(defun ort-test--org (name text)
  "Write the Org TEXT to NAME in `ort-test--dir'; return the file."
  (let ((file (ort-test--file name)))
    (make-directory (file-name-directory file) t)
    (with-temp-file file (insert text))
    file))

(defun ort-test--generate (org-text &optional name)
  "Write ORG-TEXT as NAME (default t.org) and generate its jobs; return the files."
  (let ((file (ort-test--org (or name "t.org") org-text)))
    (with-current-buffer (find-file-noselect file)
      (unwind-protect (office-reader-org-template-generate-buffer)
        (kill-buffer)))))

;;;; Template builders (made with the engines themselves)

(defun ort-test--word-exec (doc id &rest params)
  "Run word command ID with PARAMS on DOC; return the parsed answer."
  (let ((answer (office-reader-word-dyn-execute
                 doc id (and params (json-serialize params :null-object :null :false-object :false)))))
    (and (stringp answer) (not (string-empty-p answer))
         (json-parse-string answer :object-type 'plist :array-type 'array))))

(defun ort-test--make-docx (file &rest items)
  "Write the Word template FILE built from ITEMS.
An item is a string (a paragraph), (:table ROWS) with ROWS lists of cell
texts, (:fields NAME...) a paragraph of merge fields, or (:control TITLE TAG)
a paragraph holding a content control."
  (ort-test--module 'word)
  (let ((doc (office-reader-word-dyn-open (expand-file-name "../word/sample.docx" ort-test--fixtures)))
        (index 0))
    (ort-test--word-exec doc "file.new" :template "blank")
    (dolist (item items)
      (pcase item
        ((pred stringp)
         (ort-test--word-exec doc "text.insert" :text item :raw t)
         (ort-test--word-exec doc "text.newParagraph")
         (cl-incf index))
        (`(:table ,rows)
         (ort-test--word-exec doc "insert.table" :rows (length rows) :cols (length (car rows)))
         (cl-loop for row in rows for r from 0
                  do (cl-loop for text in row for c from 0
                              do (let ((pos (list :story "body" :path (vector index r c 0) :off 0)))
                                   (ort-test--word-exec doc "select.range" :anchor pos :focus pos)
                                   (ort-test--word-exec doc "text.insert" :text text :raw t))))
         (ort-test--word-exec doc "caret.docEnd")
         (cl-incf index))
        (`(:fields . ,names)
         (ort-test--word-exec doc "mailings.start" :kind "letters")
         (dolist (name names)
           (ort-test--word-exec doc "text.insert" :text "[" :raw t)
           (ort-test--word-exec doc "mailings.insertField" :field name)
           (ort-test--word-exec doc "text.insert" :text "] " :raw t))
         (ort-test--word-exec doc "text.newParagraph")
         (cl-incf index))
        (`(:header ,text)
         (ort-test--word-exec doc "insert.header" :text text)
         (ort-test--word-exec doc "select.range" :anchor (list :story "body" :path (vector index) :off 0)
                              :focus (list :story "body" :path (vector index) :off 0)))
        (`(:control ,title ,tag)
         (ort-test--word-exec doc "text.insert" :text "City: " :raw t)
         (ort-test--word-exec doc "developer.plainText" :title title :tag tag)
         (ort-test--word-exec doc "text.insert" :text "x" :raw t)
         (ort-test--word-exec doc "text.newParagraph")
         (cl-incf index))))
    (make-directory (file-name-directory file) t)
    (office-reader-word-dyn-save doc file)
    file))

(defun ort-test--unzip (file member)
  "Contents of MEMBER in the zip FILE, or the empty string."
  (with-temp-buffer
    (call-process "unzip" nil t nil "-p" file member)
    (buffer-string)))

(defun ort-test--unzip-list (file)
  "Member names of the zip FILE."
  (with-temp-buffer
    (call-process "unzip" nil t nil "-Z1" file)
    (split-string (buffer-string) "\n" t)))

(defun ort-test--word-html (file)
  "HTML clipboard flavour of the whole Word document FILE (formatting visible)."
  (ort-test--module 'word)
  (let ((doc (office-reader-word-dyn-open file)))
    (ort-test--word-exec doc "select.all")
    (plist-get (ort-test--word-exec doc "edit.copy") :html)))

(defun ort-test--word-text (file)
  "Plain text of the Word document FILE."
  (ort-test--module 'word)
  (office-reader-word-dyn-text (office-reader-word-dyn-open file)))

(defun ort-test--deck-exec (doc id &rest params)
  "Run deck command ID with PARAMS on DOC; return the parsed answer."
  (let ((answer (office-reader-deck-dyn-execute
                 doc id (and params (json-serialize params :null-object :null :false-object :false)))))
    (and (stringp answer) (not (string-empty-p answer))
         (json-parse-string answer :object-type 'plist :array-type 'list))))

(defun ort-test--make-pptx (file &rest slides)
  "Write the PowerPoint template FILE made of SLIDES.
A slide is a plist with :title, :body, :notes and :table (rows of cell texts)."
  (ort-test--module 'deck)
  (let ((doc (office-reader-deck-dyn-new)))
    (ort-test--deck-exec doc "file.new" :blank t)
    (dolist (slide slides)
      (ort-test--deck-exec doc "slide.new" :layout (if (plist-get slide :body) "titleAndContent" "titleOnly")
                           :title (plist-get slide :title) :body (plist-get slide :body))
      (when-let* ((notes (plist-get slide :notes)))
        (ort-test--deck-exec doc "slide.notes" :text notes))
      (when-let* ((rows (plist-get slide :table)))
        (let ((id (plist-get (ort-test--deck-exec doc "insert.table" :rows (length rows) :cols (length (car rows)))
                             :id)))
          (cl-loop for row in rows for r from 0
                   do (cl-loop for text in row for c from 0
                               do (ort-test--deck-exec doc "text.set" :id id :cell (vector r c) :text text)))))
      (when (plist-get slide :picture)
        (ort-test--deck-exec doc "insert.textBox" :rect [100 100 200 100] :text "{{img:logo}}")))
    (make-directory (file-name-directory file) t)
    (office-reader-deck-dyn-save doc file)
    file))

(defun ort-test--deck-slides (file)
  "List with one plist per slide of FILE: :texts (every text container) and :notes."
  (ort-test--module 'deck)
  (let ((doc (office-reader-deck-dyn-open file)))
    (cl-loop for i below (office-reader-deck-dyn-slide-count doc)
             collect (let ((slide (ort-test--deck-exec doc "slide.inspect" :index i)))
                       (list :texts (cl-loop for shape in (plist-get slide :shapes)
                                             append (append
                                                     (and (stringp (plist-get shape :text)) (list (plist-get shape :text)))
                                                     (cl-loop for row in (append (plist-get (plist-get shape :table) :cells) nil)
                                                              append (append row nil))))
                             :notes (plist-get slide :notes)
                             :kinds (mapcar (lambda (shape) (plist-get shape :kind)) (plist-get slide :shapes)))))))

(defun ort-test--grid-exec (doc id &rest params)
  "Run grid command ID with PARAMS on DOC; return the parsed answer."
  (let ((answer (office-reader-grid-dyn-execute
                 doc id (and params (json-serialize params :null-object :null :false-object :false)))))
    (and (stringp answer) (not (string-empty-p answer))
         (json-parse-string answer :object-type 'plist :array-type 'list))))

(defun ort-test--make-xlsx (file &rest sheets)
  "Write the Excel template FILE: SHEETS are (NAME ROWS) with ROWS lists of cell values."
  (ort-test--module 'grid)
  (let ((doc (office-reader-grid-dyn-new)) (first t))
    (dolist (sheet sheets)
      (if first
          (progn (ort-test--grid-exec doc "sheet.rename" :name (car sheet)) (setq first nil))
        (ort-test--grid-exec doc "home.insertSheet" :name (car sheet)))
      (ort-test--grid-exec doc "range.setValues" :range "A1"
                           :values (vconcat (mapcar #'vconcat (cadr sheet))))
      (when (plist-get (cddr sheet) :bold-row)
        (ort-test--grid-exec doc "home.bold" :range (format "A%d:B%d" (plist-get (cddr sheet) :bold-row)
                                                            (plist-get (cddr sheet) :bold-row)))))
    (make-directory (file-name-directory file) t)
    (office-reader-grid-dyn-save doc file "xlsx")
    file))

(defun ort-test--xlsx-sheets (file)
  "Alist (NAME . ROWS) of every sheet of FILE (values as read)."
  (ort-test--module 'grid)
  (let ((doc (office-reader-grid-dyn-open file)))
    (mapcar (lambda (sheet)
              (let ((name (aref sheet 0)))
                (ort-test--grid-exec doc "sheet.activate" :sheet name)
                (cons name (mapcar (lambda (row) (mapcar (lambda (cell) (if (eq cell :null) "" cell)) row))
                                       (plist-get (ort-test--grid-exec doc "sheet.read") :values)))))
            (append (office-reader-grid-dyn-sheets doc) nil))))

(defun ort-test--make-hwpx (file &rest paragraphs)
  "Write the Hangul template FILE whose body is PARAGRAPHS (strings)."
  (ort-test--module 'hwp)
  (make-directory (file-name-directory file) t)
  (office-reader-hwp-dyn-write-blank file)
  (let ((doc (office-reader-hwp-dyn-open file nil)) (first t))
    (dolist (text paragraphs)
      (unless first
        (office-reader-hwp-dyn-edit-command doc (json-serialize '(:command "splitParagraph"))))
      (setq first nil)
      (office-reader-hwp-dyn-insert-text doc text))
    (office-reader-hwp-dyn-save doc file (file-name-extension file))
    file))

(defun ort-test--hwp-text (file)
  "Plain text of the Hangul document FILE."
  (ort-test--module 'hwp)
  (office-reader-hwp-dyn-text (office-reader-hwp-dyn-open file nil)))

(defun ort-test--run-batch (org &rest args)
  "Run the batch entry on ORG with ARGS in a fresh Emacs; return (STATUS . OUTPUT)."
  (let ((lisp (file-name-directory (locate-library "office-reader-org-template"))))
    (with-temp-buffer
      (let ((status (apply #'call-process (expand-file-name invocation-name invocation-directory)
                           nil t nil "--batch" "-Q" "-L" lisp
                           "-l" "office-reader-org-template" org
                           "-f" "office-reader-org-template-batch" args)))
        (cons status (buffer-string))))))

(defun ort-test--run-script (&rest args)
  "Run tools/org2office-merge with ARGS; return (STATUS . OUTPUT)."
  (let ((script (expand-file-name "../tools/org2office-merge"
                                  (file-name-directory (locate-library "office-reader-org-template")))))
    (with-temp-buffer
      (let ((status (apply #'call-process script nil t nil args)))
        (cons status (buffer-string))))))

(provide 'office-reader-org-template-util)
;;; office-reader-org-template-util.el ends here
