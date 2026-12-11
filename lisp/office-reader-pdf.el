;;; office-reader-pdf.el --- PDF view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-pdf-mode' shows PDF documents with the pdfcraft engine
;; (module `office-reader-pdf-dyn') and edits them: annotations, existing
;; text, form fields, pages, redaction and the rest of the engine's tools.
;;
;; A PDF has no text caret.  The mouse selects text glyph by glyph (in view
;; and edit mode), a drag also gives the geometry of drawn comments and
;; fields, and a click in edit mode on a form field fills it.  Command map
;; ids run the engine tool that automates them; `office-reader-pdf-command-tools'
;; adapts the ids the engine has no headless tool for, and tool arguments
;; nobody supplied are read from the tool's JSON Schema.

;;; Code:

(require 'json)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)

(declare-function office-reader-pdf-dyn-open "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-open-with-password "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-page-count "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-page-size "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-render-page-view "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-text "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-glyph-rects "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-glyph-at "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-word-at "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-line-rects "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-find "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-outline "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-info "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-execute "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-tools "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-undo "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-redo "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-undo-label "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-redo-label "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-modified-p "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-save "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-hit-test "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-prepare-page "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-set-script-font "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-script-fonts "office-reader-pdf-dyn")

;;;; Per-document state

(cl-defstruct (office-reader-pdf--state (:constructor office-reader-pdf--state-create))
  "What the PDF adapter keeps beside the engine document."
  (selection nil :documentation "Text selection (PAGE ANCHOR FOCUS) in glyph indexes, or nil.")
  (click nil :documentation "Last mouse press (PAGE X Y) in page points, or nil.")
  (drag nil :documentation "Points (X . Y) of the last drag on its page, in order.")
  (undo nil :documentation "Labels of the engine's undo steps, newest first.")
  (redo nil :documentation "Labels of undone steps, newest first."))

(defvar office-reader-pdf--states (make-hash-table :test #'eq :weakness 'key)
  "Adapter state of each open document.")

(defun office-reader-pdf--state (doc)
  "Adapter state of DOC."
  (or (gethash doc office-reader-pdf--states)
      (puthash doc (office-reader-pdf--state-create) office-reader-pdf--states)))

;;;; Engine calls

(defun office-reader-pdf--json (string)
  "Parse module JSON STRING into plists and lists."
  (json-parse-string string :object-type 'plist :array-type 'list
                     :null-object nil :false-object nil))

(defun office-reader-pdf--call (doc tool params)
  "Run engine TOOL on DOC with PARAMS and parse the result.
PARAMS is a plist with vectors for arrays."
  (office-reader-pdf--json
   (office-reader-pdf-dyn-execute doc tool (if params (json-serialize params) "{}"))))

(defvar office-reader-pdf--tools nil
  "Engine tools by name: plists (:command :read_only :input_schema ...).")

(defun office-reader-pdf--tools ()
  "Hash table of the engine's tools by name."
  (or office-reader-pdf--tools
      (let ((table (make-hash-table :test #'equal)))
        (dolist (tool (office-reader-pdf--json (office-reader-pdf-dyn-tools)))
          (puthash (plist-get tool :name) tool table))
        (setq office-reader-pdf--tools table))))

(defun office-reader-pdf--tool (name)
  "The engine tool called NAME, or nil."
  (gethash name (office-reader-pdf--tools)))

(defun office-reader-pdf--rect-plist (page rect)
  "Selection-shaped plist of RECT (X0 Y0 X1 Y1) on 0-based PAGE."
  (pcase-let ((`(,x0 ,y0 ,x1 ,y1) rect))
    (list :page page :bounds (list :x x0 :y y0 :width (- x1 x0) :height (- y1 y0)))))

(defun office-reader-pdf--rect-contains (rect x y)
  "Non-nil when RECT (X0 Y0 X1 Y1) contains X Y."
  (pcase-let ((`(,x0 ,y0 ,x1 ,y1) rect))
    (and (<= (min x0 x1) x (max x0 x1)) (<= (min y0 y1) y (max y0 y1)))))

;;;; Selection

(defun office-reader-pdf--range (selection)
  "Glyph range (PAGE START END) of SELECTION, END exclusive, or nil when empty."
  (pcase-let ((`(,page ,anchor ,focus) selection))
    (when (and selection (/= anchor focus))
      (list page (min anchor focus) (1+ (max anchor focus))))))

(defun office-reader-pdf--selected (doc)
  "Text and line rectangles of DOC's selection: plist (:page :text :rects), or nil."
  (when-let* ((range (office-reader-pdf--range
                      (office-reader-pdf--state-selection (office-reader-pdf--state doc)))))
    (pcase-let ((`(,page ,start ,end) range))
      (let ((lines (office-reader-pdf--json
                    (office-reader-pdf-dyn-line-rects doc page start end))))
        (list :page page :text (plist-get lines :text) :rects (plist-get lines :rects))))))

(defun office-reader-pdf--state-plist (doc)
  "Edit-state plist of DOC for the core: no caret, selection and history flags."
  (list :caret nil
        :collapsed (null (office-reader-pdf--range
                          (office-reader-pdf--state-selection (office-reader-pdf--state doc))))
        :canUndo (and (office-reader-pdf-dyn-undo-label doc) t)
        :canRedo (and (office-reader-pdf-dyn-redo-label doc) t)))

(defun office-reader-pdf--changed (doc state)
  "Result plist after DOC changed: every page re-renders; STATE plist merged in."
  (let ((count (office-reader-pdf-dyn-page-count doc)))
    (setf (office-reader-pdf--state-selection (office-reader-pdf--state doc)) nil)
    (append (list :changedPages (number-sequence 0 (1- (max count office-reader--page-count 1)))
                  :pageCount count)
            state
            (office-reader-pdf--state-plist doc))))

;;;; Command ids to engine tools

(defun office-reader-pdf--page-arg ()
  "The current page, 1-based as engine tools count."
  (1+ (office-reader-current-page)))

(defun office-reader-pdf--click-point ()
  "Last click [X Y] on the current page; signal when there is none."
  (pcase (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc))
    ((and `(,page ,x ,y) (guard (= page (office-reader-current-page)))) (vector x y))
    (_ (user-error "Click on the page first to place it"))))

(defun office-reader-pdf--drag-points ()
  "Points of the last drag on the current page; signal when there was none."
  (let* ((state (office-reader-pdf--state office-reader--doc))
         (points (office-reader-pdf--state-drag state)))
    (unless (and (cdr points)
                 (eql (car (office-reader-pdf--state-click state)) (office-reader-current-page)))
      (user-error "Drag on the page first to give the shape"))
    points))

(defun office-reader-pdf--drag-rect ()
  "Bounding box [X0 Y0 X1 Y1] of the last drag on the current page."
  (let ((points (office-reader-pdf--drag-points)))
    (vector (apply #'min (mapcar #'car points)) (apply #'min (mapcar #'cdr points))
            (apply #'max (mapcar #'car points)) (apply #'max (mapcar #'cdr points)))))

(defun office-reader-pdf--drag-ends ()
  "Start and end [X Y] of the last drag on the current page."
  (let ((points (office-reader-pdf--drag-points)))
    (cons (vector (caar points) (cdar points))
          (let ((last (car (last points)))) (vector (car last) (cdr last))))))

(defun office-reader-pdf--selection-quads ()
  "Quadrilaterals of the selected text on the current page; signal without one."
  (let ((sel (office-reader-pdf--selected office-reader--doc)))
    (unless (and sel (= (plist-get sel :page) (office-reader-current-page)))
      (user-error "Select text on this page first"))
    (apply #'vector
           (mapcar (pcase-lambda (`(,x0 ,y0 ,x1 ,y1)) (vector x0 y0 x1 y0 x0 y1 x1 y1))
                   (plist-get sel :rects)))))

(defun office-reader-pdf--markup (type)
  "Params of a text markup comment of TYPE on the selection."
  (list :page (office-reader-pdf--page-arg) :type type :quads (office-reader-pdf--selection-quads)))

(defun office-reader-pdf--shape (type)
  "Params of a comment of TYPE shaped by the last drag."
  (let ((page (office-reader-pdf--page-arg)))
    (pcase type
      ((or "rectangle" "oval")
       (list :page page :type type :rect (office-reader-pdf--drag-rect)))
      ((or "line" "arrow")
       (let ((ends (office-reader-pdf--drag-ends)))
         (list :page page :type type :from (car ends) :to (cdr ends))))
      ((or "polygon" "polyline" "cloud")
       (list :page page :type type
             :points (apply #'vector (mapcar (lambda (p) (vector (car p) (cdr p)))
                                             (office-reader-pdf--drag-points)))))
      ("ink"
       (list :page page :type type
             :strokes (vector (apply #'vector (mapcar (lambda (p) (vector (car p) (cdr p)))
                                                      (office-reader-pdf--drag-points)))))))))

(defun office-reader-pdf--comment-at-click ()
  "The comment under the last click on the current page; signal when none."
  (let ((point (office-reader-pdf--click-point)))
    (or (car (plist-get (office-reader-pdf--json
                         (office-reader-pdf-dyn-hit-test office-reader--doc
                                                         (office-reader-current-page)
                                                         (float (aref point 0))
                                                         (float (aref point 1))))
                        :annotations))
        (user-error "No comment under the last click"))))

(defun office-reader-pdf--form-field (type)
  "Params of a form field of TYPE over the last drag."
  (list :page (office-reader-pdf--page-arg) :type type :rect (office-reader-pdf--drag-rect)))

(defun office-reader-pdf--fill-sign (type)
  "Params of a Fill & Sign mark of TYPE at the last click."
  (append (list :page (office-reader-pdf--page-arg) :type type :at (office-reader-pdf--click-point))
          (pcase type
            ("text" (list :text (read-string "Text: ")))
            ((or "signature" "initials") (list :text (read-string (format "%s: " (capitalize type)))))
            (_ nil))))

(defconst office-reader-pdf--stamps
  '("approved" "completed" "confidential" "draft" "final" "for comment" "for public release"
    "information only" "not approved" "not for public release" "preliminary results" "void"
    "accepted" "initial here" "rejected" "sign here" "witness")
  "Standard stamp names of the engine's `comment_add'.")

(defvar office-reader-pdf-command-tools
  `(("page.rotate" "page_rotate"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)) :degrees 90)))
    ("page.rotate_ccw" "page_rotate"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)) :degrees -90)))
    ("page.delete" "page_delete" ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)))))
    ("page.duplicate" "page_duplicate"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)))))
    ("page.insert_blank" "page_insert_blank"
     ,(lambda () (list :at (1+ (office-reader-pdf--page-arg)))))
    ("page.insert" "page_insert_file"
     ,(lambda () (list :path (expand-file-name (read-file-name "Insert pages from PDF: "))
                       :at (1+ (office-reader-pdf--page-arg)))))
    ("page.organize" "page_move"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg))
                       :to (read-number (format "Move page %d to position: "
                                                (office-reader-pdf--page-arg))))))
    ("page.crop" "page_set_box" ,(lambda () (list :pages (vector (office-reader-pdf--page-arg))
                                                  :rect (office-reader-pdf--drag-rect))))
    ("comment.note" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "note"
                       :at (office-reader-pdf--click-point) :contents (read-string "Note: "))))
    ("comment.freetext" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "textbox"
                       :rect (office-reader-pdf--drag-rect) :contents (read-string "Text: "))))
    ("comment.highlight" "comment_add" ,(lambda () (office-reader-pdf--markup "highlight")))
    ("comment.underline" "comment_add" ,(lambda () (office-reader-pdf--markup "underline")))
    ("comment.strikeout" "comment_add" ,(lambda () (office-reader-pdf--markup "strikeout")))
    ("comment.squiggly" "comment_add" ,(lambda () (office-reader-pdf--markup "squiggly")))
    ("comment.replace" "comment_add"
     ,(lambda () (append (office-reader-pdf--markup "replace")
                         (list :contents (read-string "Replace with: ")))))
    ("comment.caret" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "caret"
                       :at (office-reader-pdf--click-point) :contents (read-string "Insert: "))))
    ("comment.square" "comment_add" ,(lambda () (office-reader-pdf--shape "rectangle")))
    ("comment.circle" "comment_add" ,(lambda () (office-reader-pdf--shape "oval")))
    ("comment.line" "comment_add" ,(lambda () (office-reader-pdf--shape "line")))
    ("comment.arrow" "comment_add" ,(lambda () (office-reader-pdf--shape "arrow")))
    ("comment.polygon" "comment_add" ,(lambda () (office-reader-pdf--shape "polygon")))
    ("comment.polyline" "comment_add" ,(lambda () (office-reader-pdf--shape "polyline")))
    ("comment.cloud" "comment_add" ,(lambda () (office-reader-pdf--shape "cloud")))
    ("comment.ink" "comment_add" ,(lambda () (office-reader-pdf--shape "ink")))
    ("comment.freehand_highlight" "comment_add"
     ,(lambda () (append (office-reader-pdf--shape "ink") (list :color "yellow" :opacity 0.5))))
    ("comment.callout" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "callout"
                       :rect (office-reader-pdf--drag-rect)
                       :to (car (office-reader-pdf--drag-ends))
                       :contents (read-string "Callout: "))))
    ("comment.stamp" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "stamp"
                       :at (office-reader-pdf--click-point)
                       :stamp (completing-read "Stamp: " office-reader-pdf--stamps nil t))))
    ("comment.attach" "comment_add"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :type "attachment"
                       :at (office-reader-pdf--click-point)
                       :path (expand-file-name (read-file-name "Attach file: ")))))
    ("comment.list" "comment_list" nil)
    ("comment.copy" "comments_copy"
     ,(lambda () (let ((c (office-reader-pdf--comment-at-click)))
                   (list :comments (vector (vector (1+ (plist-get c :page))
                                                   (plist-get c :index)))))))
    ("comment.paste" "comments_paste"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :xfdf (current-kill 0))))
    ("comment.flatten" "doc_flatten" ,(lambda () (list :comments t :fields :false)))
    ("form.flatten" "doc_flatten" ,(lambda () (list :comments :false :fields t)))
    ("form.clear" "form_reset" nil)
    ("form.add.text" "form_add_field" ,(lambda () (office-reader-pdf--form-field "text")))
    ("form.add.checkbox" "form_add_field" ,(lambda () (office-reader-pdf--form-field "checkbox")))
    ("form.add.radio" "form_add_field" ,(lambda () (office-reader-pdf--form-field "radio")))
    ("form.add.combo" "form_add_field"
     ,(lambda () (append (office-reader-pdf--form-field "combo")
                         (list :options (vconcat (split-string (read-string "Items (comma separated): ")
                                                               "," t " "))))))
    ("form.add.list" "form_add_field"
     ,(lambda () (append (office-reader-pdf--form-field "list")
                         (list :options (vconcat (split-string (read-string "Items (comma separated): ")
                                                               "," t " "))))))
    ("form.add.button" "form_add_field"
     ,(lambda () (append (office-reader-pdf--form-field "button")
                         (list :caption (read-string "Button label: ")))))
    ("form.add.image" "form_add_field" ,(lambda () (office-reader-pdf--form-field "image")))
    ("form.add.date" "form_add_field" ,(lambda () (office-reader-pdf--form-field "date")))
    ("form.add.signature" "form_add_field" ,(lambda () (office-reader-pdf--form-field "signature")))
    ("form.tab_order.row" "form_tab_order" ,(lambda () (list :order "row")))
    ("form.tab_order.column" "form_tab_order" ,(lambda () (list :order "column")))
    ("form.tab_order.structure" "form_tab_order" ,(lambda () (list :order "structure")))
    ("form.import_data" "doc_import_data"
     ,(lambda () (list :path (expand-file-name (read-file-name "Import form data: ")))))
    ("form.export_data" "doc_export_data"
     ,(lambda () (list :path (expand-file-name (read-file-name "Export form data to: ")))))
    ("sign.fill.text" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "text")))
    ("sign.fill.signature" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "signature")))
    ("sign.fill.initials" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "initials")))
    ("sign.fill.check" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "check")))
    ("sign.fill.cross" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "cross")))
    ("sign.fill.dot" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "dot")))
    ("sign.fill.line" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "line")))
    ("sign.fill.date" "fill_sign_add" ,(lambda () (office-reader-pdf--fill-sign "date")))
    ("sign.validate" "sign_list" nil)
    ("sign.panel" "sign_list" nil)
    ("redact.mark" "redact_mark"
     ,(lambda () (list :page (office-reader-pdf--page-arg) :rect (office-reader-pdf--drag-rect))))
    ("redact.pages" "redact_mark"
     ,(lambda () (list :pages (vector (office-reader-pdf--page-arg)) :whole_pages t)))
    ("redact.search" "redact_mark" ,(lambda () (list :find (read-string "Redact text: "))))
    ("redact.apply" "redact_apply" nil)
    ("redact.clear" "redact_clear" nil)
    ("redact.sanitize" "doc_remove_hidden" nil)
    ("protect.remove_hidden" "doc_remove_hidden" nil)
    ("bookmark.add" "bookmark_add"
     ,(lambda () (list :title (read-string "Bookmark title: ") :page (office-reader-pdf--page-arg))))
    ("bookmark.from_structure" "bookmark_from_structure" nil)
    ("edit.header_footer.remove" "doc_remove_marks" ,(lambda () (list :kind "header_footer")))
    ("edit.watermark.remove" "doc_remove_marks" ,(lambda () (list :kind "watermark")))
    ("edit.background.remove" "doc_remove_marks" ,(lambda () (list :kind "background")))
    ("prepress.marks.remove" "doc_remove_marks" ,(lambda () (list :kind "printer_marks")))
    ("a11y.autotag" "accessibility_autotag_apply" nil)
    ("print.dialog" "doc_print" nil))
  "Command map ids the engine has no headless tool for, or whose tool needs
arguments from the page: entries (ID TOOL PARAMS-FUNCTION).  PARAMS-FUNCTION
runs in the document buffer and returns the tool's arguments as a plist, or
is nil when the tool needs none.")

(defun office-reader-pdf--tool-for (id)
  "Engine tool that runs command map ID, or nil.
ID itself is the tool when it names one."
  (cond ((office-reader-pdf--tool id) id)
        ((nth 1 (assoc id office-reader-pdf-command-tools)))
        (t (let ((tools nil))
             (maphash (lambda (name tool)
                        (when (equal (plist-get tool :command) id) (push (cons name tool) tools)))
                      (office-reader-pdf--tools))
             (car (or (cl-find-if-not (lambda (c) (plist-get (cdr c) :read_only)) tools)
                      (car tools)))))))

(defun office-reader-pdf--read-value (name schema)
  "Read argument NAME of an engine tool as its JSON SCHEMA describes."
  (let ((prompt (format "%s%s: " name (if-let* ((d (plist-get schema :description)))
                                          (format " (%s)" (truncate-string-to-width d 60 nil nil "…"))
                                        "")))
        (enum (plist-get schema :enum)))
    (cond
     ((member name '("page" "at"))
      (if (equal (plist-get schema :type) "integer")
          (office-reader-pdf--page-arg)
        (office-reader-pdf--click-point)))
     ((equal name "pages") (vector (office-reader-pdf--page-arg)))
     ((equal name "rect") (office-reader-pdf--drag-rect))
     ((equal name "point") (office-reader-pdf--click-point))
     ((member name '("path" "out" "out_dir" "folder" "file"))
      (expand-file-name (read-file-name prompt)))
     ((member name '("paths" "files")) (vector (expand-file-name (read-file-name prompt))))
     (enum (completing-read prompt enum nil t))
     (t (pcase (plist-get schema :type)
          ("integer" (truncate (read-number prompt)))
          ("number" (read-number prompt))
          ("boolean" (if (y-or-n-p prompt) t :false))
          ("string" (read-string prompt))
          (_ (json-parse-string (read-string (concat prompt "(JSON) "))
                                :object-type 'plist :array-type 'array
                                :null-object :null :false-object :false)))))))

(defun office-reader-pdf--schema-params (tool)
  "Arguments of engine TOOL: each required one but `doc', read from its schema."
  (let* ((schema (plist-get (office-reader-pdf--tool tool) :input_schema))
         (props (plist-get schema :properties)))
    (cl-loop for name in (plist-get schema :required)
             unless (equal name "doc")
             append (list (intern (concat ":" name))
                          (office-reader-pdf--read-value
                           name (plist-get props (intern (concat ":" name))))))))

(defun office-reader-pdf--params (id)
  "Arguments for command map ID, built from the page or read from the user."
  (let ((entry (assoc id office-reader-pdf-command-tools)))
    (cond (entry (and (nth 2 entry) (funcall (nth 2 entry))))
          ((office-reader-pdf--tool-for id)
           (office-reader-pdf--schema-params (office-reader-pdf--tool-for id))))))

(defun office-reader-pdf--show-result (id result)
  "Show the RESULT of read-only command ID."
  (let ((text (with-temp-buffer
                (insert (json-serialize result :null-object nil :false-object :false))
                (json-pretty-print-buffer)
                (buffer-string))))
    (if noninteractive
        (message "%s: %s" id text)
      (with-help-window (format "*PDF %s*" id)
        (princ text)))))

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql pdf)) file password)
  (condition-case err
      (if password
          (office-reader-pdf-dyn-open-with-password (expand-file-name file) password)
        (office-reader-pdf-dyn-open (expand-file-name file)))
    (rust-error
     (if (string-match-p "password\\|encrypt" (error-message-string err))
         (signal 'office-reader-password-required (list file))
       (signal (car err) (cdr err))))))
(cl-defmethod office-reader-backend-page-count ((_ (eql pdf)) doc)
  (office-reader-pdf-dyn-page-count doc))
(cl-defmethod office-reader-backend-page-size ((_ (eql pdf)) doc page)
  (office-reader-pdf-dyn-page-size doc page))
(cl-defmethod office-reader-backend-render-page ((_ (eql pdf)) doc page scale rotation invert)
  (cons 'png (office-reader-pdf-dyn-render-page-view
              doc page (max 1 (round (* scale (car (office-reader-pdf-dyn-page-size doc page)))))
              rotation invert)))

(defun office-reader-pdf--page-html (doc page)
  "HTML paragraphs of the text lines of PAGE of DOC."
  (mapconcat (lambda (line) (format "<p>%s</p>" (office-reader--xml-escape line)))
             (split-string (office-reader-pdf-dyn-text doc page) "\n" t "[ \t\r]+")
             "\n"))

(defun office-reader-pdf--html (body)
  "An HTML document around BODY that libxml reads as UTF-8."
  (concat "<html><head><meta charset=\"utf-8\"></head><body>\n" body "\n</body></html>"))

(cl-defmethod office-reader-backend-page-html ((_ (eql pdf)) doc page)
  (office-reader-pdf--html (office-reader-pdf--page-html doc page)))
(cl-defmethod office-reader-backend-document-html ((_ (eql pdf)) doc)
  (let ((count (office-reader-pdf-dyn-page-count doc)))
    (office-reader-pdf--html
     (mapconcat (lambda (page)
                  (format "<h2>Page %d / %d</h2>\n%s" (1+ page) count
                          (office-reader-pdf--page-html doc page)))
                (number-sequence 0 (1- count))
                "\n"))))
(cl-defmethod office-reader-backend-text ((_ (eql pdf)) doc)
  (mapconcat (lambda (page) (office-reader-pdf-dyn-text doc page))
             (number-sequence 0 (1- (office-reader-pdf-dyn-page-count doc)))
             "\n"))
(cl-defmethod office-reader-backend-outline ((_ (eql pdf)) doc)
  (cl-labels ((walk (items level)
                (cl-loop for item in items
                         append (cons (list level (plist-get item :title)
                                            (or (plist-get item :page) 0))
                                      (walk (plist-get item :children) (1+ level))))))
    (walk (office-reader-pdf--json (office-reader-pdf-dyn-outline doc)) 1)))
(cl-defmethod office-reader-backend-search ((_ (eql pdf)) doc query _case-sensitive limit)
  (mapcar (lambda (hit)
            (let ((page (plist-get hit :page)))
              (list page (plist-get hit :text) (plist-get hit :text)
                    (mapcar (lambda (r) (office-reader-pdf--rect-plist page r))
                            (plist-get hit :rects)))))
          (seq-take (office-reader-pdf--json (office-reader-pdf-dyn-find doc query)) limit)))
(cl-defmethod office-reader-backend-info ((_ (eql pdf)) doc)
  (let ((info (office-reader-pdf--json (office-reader-pdf-dyn-info doc))))
    (cl-loop for (key value) on info by #'cddr
             concat (format "%-12s %s\n" (substring (symbol-name key) 1)
                            (if (stringp value) value (format "%S" value))))))
(cl-defmethod office-reader-backend-editable-p ((_ (eql pdf)) doc)
  (plist-get (office-reader-pdf--json (office-reader-pdf-dyn-info doc)) :editable))
(cl-defmethod office-reader-backend-state ((_ (eql pdf)) doc)
  (office-reader-pdf--state-plist doc))

(cl-defmethod office-reader-backend-hit-test ((_ (eql pdf)) doc page x y extend)
  (let* ((state (office-reader-pdf--state doc))
         (glyph (office-reader-pdf-dyn-glyph-at doc page (float x) (float y)))
         (old (office-reader-pdf--state-selection state)))
    (setf (office-reader-pdf--state-selection state)
          (and glyph (if (and extend old (= (car old) page))
                         (list page (nth 1 old) glyph)
                       (list page glyph glyph))))
    (office-reader-pdf--state-plist doc)))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql pdf)) doc)
  (when-let* ((sel (office-reader-pdf--selected doc)))
    (mapcar (lambda (r) (office-reader-pdf--rect-plist (plist-get sel :page) r))
            (plist-get sel :rects))))

(cl-defmethod office-reader-backend-execute ((_ (eql pdf)) doc id params)
  (let ((tool (office-reader-pdf--tool-for id)))
    (unless tool
      (user-error "office-reader: pdf command %s has no engine tool" id))
    (let* ((read-only (plist-get (office-reader-pdf--tool tool) :read_only))
           (before (office-reader-pdf-dyn-undo-label doc))
           (result (office-reader-pdf--call doc tool params)))
      (if read-only
          (progn (office-reader-pdf--show-result id result)
                 (append (list :result result) (office-reader-pdf--state-plist doc)))
        (let ((state (office-reader-pdf--state doc))
              (label (plist-get result :undo)))
          (when (and label (or (not (equal label before)) (plist-get result :dirty)))
            (push label (office-reader-pdf--state-undo state))
            (setf (office-reader-pdf--state-redo state) nil))
          (office-reader-pdf--changed doc (list :result result)))))))

(defun office-reader-pdf--history-step (doc from to)
  "Move the newest label of history slot FROM of DOC's state onto slot TO."
  (let ((state (office-reader-pdf--state doc)))
    (when-let* ((label (pop (cl-struct-slot-value 'office-reader-pdf--state from state))))
      (push label (cl-struct-slot-value 'office-reader-pdf--state to state)))))

(cl-defmethod office-reader-backend-undo ((_ (eql pdf)) doc)
  (let ((label (office-reader-pdf-dyn-undo doc)))
    (office-reader-pdf--history-step doc 'undo 'redo)
    (office-reader-pdf--changed doc (list :label label))))
(cl-defmethod office-reader-backend-redo ((_ (eql pdf)) doc)
  (let ((label (office-reader-pdf-dyn-redo doc)))
    (office-reader-pdf--history-step doc 'redo 'undo)
    (office-reader-pdf--changed doc (list :label label))))
(cl-defmethod office-reader-backend-undo-history ((_ (eql pdf)) doc)
  (or (office-reader-pdf--state-undo (office-reader-pdf--state doc))
      (when-let* ((label (office-reader-pdf-dyn-undo-label doc))) (list label))))
(cl-defmethod office-reader-backend-modified-p ((_ (eql pdf)) doc)
  (office-reader-pdf-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql pdf)) doc file _save-format)
  (office-reader-pdf-dyn-save doc (expand-file-name file) nil))

;;;; Mouse

(defun office-reader-pdf--field-at (page x y)
  "The form field under X Y of PAGE, or nil."
  (car (plist-get (office-reader-pdf--json
                   (office-reader-pdf-dyn-hit-test office-reader--doc page (float x) (float y)))
                  :fields)))

(defun office-reader-pdf--press (event extend)
  "Start a selection, or EXTEND it, at mouse EVENT; return its page point or nil."
  (when-let* ((xy (office-reader--event-page-coords event)))
    (let ((page (office-reader-current-page (posn-window (event-start event))))
          (state (office-reader-pdf--state office-reader--doc)))
      (setf (office-reader-pdf--state-click state) (list page (car xy) (cdr xy))
            (office-reader-pdf--state-drag state) (list xy))
      (office-reader--apply-result
       (office-reader-backend-hit-test 'pdf office-reader--doc page (car xy) (cdr xy) extend))
      xy)))

(defun office-reader-pdf-mouse-select (event)
  "Select text by dragging from EVENT; the drag also shapes drawn comments.
In edit mode, a click on a form field fills the field instead."
  (interactive "e")
  (office-reader--require-doc)
  (let* ((xy (office-reader--event-page-coords event))
         (page (office-reader-current-page (posn-window (event-start event))))
         (field (and xy (office-reader-editing-p)
                     (office-reader-pdf--field-at page (car xy) (cdr xy)))))
    (if field
        (office-reader-pdf-fill-field (plist-get field :name))
      (when (office-reader-pdf--press event nil)
        (let ((state (office-reader-pdf--state office-reader--doc)))
          (track-mouse
            (let (ev)
              (while (progn (setq ev (read-event)) (mouse-movement-p ev))
                (when-let* ((point (office-reader--event-page-coords ev)))
                  (setf (office-reader-pdf--state-drag state)
                        (append (office-reader-pdf--state-drag state) (list point)))
                  (office-reader--apply-result
                   (office-reader-backend-hit-test 'pdf office-reader--doc page
                                                   (car point) (cdr point) t)))))))))))

(defun office-reader-pdf-mouse-extend-selection (event)
  "Extend the text selection to EVENT."
  (interactive "e")
  (office-reader--require-doc)
  (office-reader-pdf--press event t))

(defun office-reader-pdf-mouse-select-word (event)
  "Select the word under EVENT."
  (interactive "e")
  (office-reader--require-doc)
  (when-let* ((xy (office-reader--event-page-coords event))
              (page (office-reader-current-page (posn-window (event-start event))))
              (word (office-reader-pdf--json
                     (office-reader-pdf-dyn-word-at office-reader--doc page
                                                    (float (car xy)) (float (cdr xy))))))
    (setf (office-reader-pdf--state-selection (office-reader-pdf--state office-reader--doc))
          (list page (plist-get word :start) (1- (plist-get word :end))))
    (office-reader--apply-result (office-reader-pdf--state-plist office-reader--doc))))

;;;; Context menu

(defun office-reader-pdf-context-targets (page x y)
  "Context targets (command map `:context' symbols) at X Y of PAGE, nearest first."
  (let* ((doc office-reader--doc)
         (hit (office-reader-pdf--json (office-reader-pdf-dyn-hit-test doc page (float x) (float y))))
         (targets nil))
    (dolist (annot (plist-get hit :annotations))
      (pcase (downcase (or (plist-get annot :type) ""))
        ((or "highlight" "underline" "strikeout" "squiggly") (push 'highlight targets))
        ("redact" (push 'redaction targets))
        ("fileattachment" (push 'attachment targets))
        (_ (push 'comment targets)))
      (push 'annotation targets))
    (dolist (field (plist-get hit :fields))
      (push (if (equal (plist-get field :type) "signature") 'signature-field 'form-field) targets))
    (when (cl-some (lambda (link) (and (eql (plist-get link :page) (1+ page))
                                       (office-reader-pdf--rect-contains (plist-get link :rect) x y)))
                   (plist-get (office-reader-pdf--call doc "link_list" nil) :links))
      (push 'link targets))
    (when (plist-get (office-reader-pdf--call doc "image_hit" (list :page (1+ page) :point (vector x y)))
                     :images)
      (push 'image targets))
    (when-let* ((sel (office-reader-pdf--selected doc)))
      (when (and (= (plist-get sel :page) page)
                 (cl-some (lambda (r) (office-reader-pdf--rect-contains r x y)) (plist-get sel :rects)))
        (push 'selection targets)))
    (when-let* ((glyph (office-reader-pdf-dyn-glyph-at doc page (float x) (float y))))
      (when (office-reader-pdf--rect-contains
             (plist-get (nth glyph (office-reader-pdf--json (office-reader-pdf-dyn-glyph-rects doc page)))
                        :rect)
             x y)
        (push 'text targets)))
    (append (delete-dups (nreverse targets)) '(page))))

(defun office-reader-pdf-context-entries (targets)
  "Command entries offered for TARGETS in this buffer state, without duplicates."
  (let ((seen (make-hash-table :test #'equal)))
    (cl-loop for target in targets
             append (cl-loop for entry in (office-reader-commands-context-entries 'pdf target)
                             unless (gethash (plist-get entry :id) seen)
                             do (puthash (plist-get entry :id) t seen)
                             and collect entry))))

(defun office-reader-pdf-context-menu (&optional event)
  "Pop up the commands for the annotation, field, text or page under EVENT."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader--require-doc)
  (let* ((xy (and event (office-reader--event-page-coords event)))
         (page (office-reader-current-page))
         (state (office-reader-pdf--state office-reader--doc))
         (targets (cond (xy (setf (office-reader-pdf--state-click state) (list page (car xy) (cdr xy)))
                            (office-reader-pdf-context-targets page (car xy) (cdr xy)))
                        ((office-reader-pdf--selected office-reader--doc) '(selection page))
                        (t '(page)))))
    (popup-menu (easy-menu-create-menu
                 (symbol-name (car targets))
                 (mapcar #'office-reader-commands--menu-item
                         (office-reader-pdf-context-entries targets)))
                event)))

;;;; Commands

(defun office-reader-pdf-next-page (&optional n)
  "Go forward N pages."
  (interactive "p")
  (office-reader-page-next n))

(defun office-reader-pdf-previous-page (&optional n)
  "Go back N pages."
  (interactive "p")
  (office-reader-page-previous n))

(defun office-reader-pdf-first-page ()
  "Go to the first page."
  (interactive)
  (office-reader-page-first))

(defun office-reader-pdf-last-page ()
  "Go to the last page."
  (interactive)
  (office-reader-page-last))

(defun office-reader-pdf-scroll-forward ()
  "Scroll down a window height; at the bottom go to the next page."
  (interactive)
  (office-reader-scroll-down (max office-reader-vscroll-step (- (window-body-height nil t) 40))))

(defun office-reader-pdf-scroll-backward ()
  "Scroll up a window height; at the top go to the previous page."
  (interactive)
  (office-reader-scroll-up (max office-reader-vscroll-step (- (window-body-height nil t) 40))))

(defun office-reader-pdf-scroll-line-down ()
  "Scroll down a step."
  (interactive)
  (office-reader-scroll-down))

(defun office-reader-pdf-scroll-line-up ()
  "Scroll up a step."
  (interactive)
  (office-reader-scroll-up))

(defun office-reader-pdf-zoom-in ()
  "Zoom in."
  (interactive)
  (office-reader-zoom-in-quick))

(defun office-reader-pdf-zoom-out ()
  "Zoom out."
  (interactive)
  (office-reader-zoom-out-quick))

(defun office-reader-pdf-invert-pages ()
  "Toggle dark pages (inverted colours)."
  (interactive)
  (office-reader-dark-mode 'toggle))

(defun office-reader-pdf-quit-window ()
  "Quit the window showing the document."
  (interactive)
  (office-reader-quit))

(defun office-reader-pdf-bookmark-list ()
  "List Emacs bookmarks."
  (interactive)
  (bookmark-bmenu-list)
  (pop-to-buffer "*Bookmark List*"))

(defvar office-reader-pdf--last-query nil "Last text searched with `office-reader-pdf-isearch-forward'.")

(defun office-reader-pdf--find (query backward)
  "Highlight every match of QUERY and go to the first one after this page.
BACKWARD goes to the last one before it."
  (office-reader--require-doc)
  (when (string-empty-p query)
    (user-error "Empty search query"))
  (let* ((hits (office-reader-backend-search 'pdf office-reader--doc query nil office-reader-search-limit))
         (page (office-reader-current-page))
         (index (if backward
                    (or (cl-position-if (lambda (h) (< (car h) page)) hits :from-end t)
                        (1- (length hits)))
                  (or (cl-position-if (lambda (h) (>= (car h) page)) hits) 0))))
    (unless hits
      (user-error "No match for \"%s\"" query))
    (setq office-reader-pdf--last-query query
          office-reader-search--hits hits
          office-reader-search--index (1- index)
          office-reader--highlight-rects (cl-loop for hit in hits append (nth 3 hit)))
    (office-reader-search-next)))

(defun office-reader-pdf-isearch-forward (query)
  "Find QUERY: highlight every match and go to the next page holding one."
  (interactive (list (read-string "Find: " nil nil office-reader-pdf--last-query)))
  (office-reader-pdf--find query nil))

(defun office-reader-pdf-isearch-backward (query)
  "Find QUERY: highlight every match and go to the previous page holding one."
  (interactive (list (read-string "Find backward: " nil nil office-reader-pdf--last-query)))
  (office-reader-pdf--find query t))

(defun office-reader-pdf-copy ()
  "Copy the selected text, or the page text without a selection."
  (interactive)
  (office-reader--require-doc)
  (if-let* ((sel (office-reader-pdf--selected office-reader--doc)))
      (progn (kill-new (plist-get sel :text))
             (message "Copied %d characters" (length (plist-get sel :text))))
    (office-reader-copy-page-text)))

(defun office-reader-pdf--lines (page)
  "Text lines of 0-based PAGE; Form XObject text is made editable first when none."
  (let ((lines (plist-get (office-reader-pdf--call office-reader--doc "text_lines"
                                                   (list :page (1+ page)))
                          :lines)))
    (if (or lines (zerop (office-reader-pdf-dyn-prepare-page office-reader--doc page)))
        lines
      (office-reader--apply-result (office-reader-pdf--changed office-reader--doc nil))
      (plist-get (office-reader-pdf--call office-reader--doc "text_lines" (list :page (1+ page)))
                 :lines))))

(defun office-reader-pdf--line-at (lines x y)
  "The line of LINES under X Y, else the one vertically nearest Y."
  (or (cl-find-if (lambda (l) (office-reader-pdf--rect-contains (plist-get l :rect) x y)) lines)
      (car (cl-sort (copy-sequence lines) #'<
                    :key (lambda (l) (pcase-let ((`(,_ ,y0 ,_ ,y1) (plist-get l :rect)))
                                       (abs (- y (/ (+ y0 y1) 2.0)))))))))

(defun office-reader-pdf-edit-text ()
  "Replace the existing text line at the last click, read in the minibuffer."
  (interactive)
  (office-reader--require-editing)
  (let* ((page (office-reader-current-page))
         (lines (or (office-reader-pdf--lines page)
                    (user-error "No editable text on page %d" (1+ page))))
         (click (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc)))
         (line (if (eql (car click) page)
                   (office-reader-pdf--line-at lines (nth 1 click) (nth 2 click))
                 (let ((choices (mapcar (lambda (l) (cons (format "%d: %s" (plist-get l :line)
                                                                  (plist-get l :text))
                                                          l))
                                        lines)))
                   (cdr (assoc (completing-read "Edit line: " choices nil t) choices)))))
         (text (read-string (format "Line %d: " (plist-get line :line)) (plist-get line :text))))
    (office-reader-execute "text_edit" (list :page (1+ page) :line (plist-get line :line) :text text))))

(defun office-reader-pdf--field-value (field)
  "Read a new value for form FIELD (a plist from the engine)."
  (let ((name (plist-get field :name))
        (options (plist-get field :options)))
    (pcase (plist-get field :type)
      ("checkbox" (if (y-or-n-p (format "Check %s? " name)) t :false))
      ((or "combo" "radio") (completing-read (format "%s: " name) options nil t))
      ("list" (vconcat (completing-read-multiple (format "%s: " name) options nil t)))
      (_ (read-string (format "%s: " name) (plist-get field :value))))))

(defun office-reader-pdf-fill-field (name)
  "Fill the form field called NAME."
  (interactive
   (list (completing-read "Field: "
                          (mapcar (lambda (f) (plist-get f :name))
                                  (plist-get (office-reader-pdf--call office-reader--doc "form_fields" nil)
                                             :fields))
                          nil t)))
  (office-reader--require-editing)
  (let* ((field (or (cl-find name (plist-get (office-reader-pdf--call office-reader--doc "form_fields" nil)
                                             :fields)
                             :key (lambda (f) (plist-get f :name)) :test #'equal)
                    (user-error "No form field %s" name)))
         (values (make-hash-table :test #'equal)))
    (when (plist-get field :read_only)
      (user-error "Form field %s is read-only" name))
    (puthash name (office-reader-pdf--field-value field) values)
    (office-reader-execute "form_fill" (list :values values))))

(defun office-reader-pdf-form-fields ()
  "Fill a form field in edit mode; list the fields in view mode."
  (interactive)
  (office-reader--require-doc)
  (if (office-reader-editing-p)
      (call-interactively #'office-reader-pdf-fill-field)
    (office-reader-execute "form_fields")))

;; Must match `Script::name' in rust/pdf-dyn/src/fonts.rs.
(defconst office-reader-pdf-scripts
  '("korean" "japanese" "chinese-simplified" "chinese-traditional"
    "arabic" "hebrew" "thai" "devanagari" "other")
  "Scripts that `office-reader-pdf-script-font' sets an installed font for.")

(defun office-reader-pdf-script-font (script file style)
  "Use the font FILE for new text of SCRIPT in STYLE (`sans' or `serif') in edits.
SCRIPT is one of `office-reader-pdf-scripts'.  Without a choice, edits use
the first installed font of the script that has every character written."
  (interactive (list (completing-read "Script: " office-reader-pdf-scripts nil t nil nil "korean")
                     (read-file-name "Font file: " nil nil t)
                     (completing-read "Style: " '("sans" "serif") nil t nil nil "sans")))
  (office-reader--require-doc)
  (let ((font (condition-case err
                  (office-reader-pdf--json
                   (office-reader-pdf-dyn-set-script-font script (expand-file-name file) nil style))
                (rust-error (user-error "office-reader: %s is not a usable %s font: %s"
                                        file script (error-message-string err))))))
    (office-reader--cache-clear office-reader--cache)
    (office-reader--redisplay)
    (message "%s %s font: %s" (capitalize script) style (plist-get font :name))
    font))

(defun office-reader-pdf-korean-font (file style)
  "Use the font FILE for Korean text of STYLE (`sans' or `serif') in edits."
  (interactive (list (read-file-name "Korean font file: " nil nil t)
                     (completing-read "Style: " '("sans" "serif") nil t nil nil "sans")))
  (office-reader-pdf-script-font "korean" file style))
(make-obsolete 'office-reader-pdf-korean-font 'office-reader-pdf-script-font "0.2.0")

(defun office-reader-pdf-version ()
  "Show the package version and the installed fonts PDF edits use per script."
  (interactive)
  (office-reader-require-module 'pdf)
  (let ((fonts (office-reader-pdf--json (office-reader-pdf-dyn-script-fonts))))
    (message "office-reader %s (pdf engine pdfcraft; fonts %s)" office-reader-version
             (mapconcat (lambda (script)
                          (let ((sans (plist-get (plist-get fonts (intern (concat ":" script))) :sans)))
                            (format "%s: %s" script (or (plist-get sans :name) "none"))))
                        (butlast office-reader-pdf-scripts) ", "))))

(setf (alist-get 'pdf office-reader-engine-overrides)
      '(("view.rotate.cw" . office-reader-rotate-cw)
        ("view.rotate.ccw" . office-reader-rotate-ccw)
        ("view.fit_visible" . office-reader-fit-page)
        ("view.fit_one_page" . office-reader-fit-page)
        ("view.fit_width_scrolling" . office-reader-fit-width)
        ("view.full_screen" . office-reader-presentation-mode)
        ("view.full_screen_with_menu_bar" . toggle-frame-fullscreen)
        ("view.side_panel" . office-reader-outline)
        ("view.tools_pane" . office-reader-ribbon)
        ("file.open" . find-file)
        ("file.close" . kill-current-buffer)
        ("file.save" . office-reader-save)
        ("file.save_as" . office-reader-write-file)
        ("file.revert" . office-reader-revert)
        ("file.properties" . office-reader-document-info)
        ("edit.undo" . office-reader-undo)
        ("edit.redo" . office-reader-redo)
        ("edit.copy" . office-reader-pdf-copy)
        ("edit.edit_text" . office-reader-pdf-edit-text)
        ("form.fields" . office-reader-pdf-form-fields)
        ("help.shortcuts" . describe-mode)
        ("help.about" . office-reader-pdf-version)))

(setf (alist-get 'pdf office-reader-engine-params)
      (cl-loop for row in (office-reader-command-map-rows 'pdf)
               for id = (plist-get row :id)
               unless (or (plist-get row :hidden) (string-prefix-p "ui." id))
               collect (let ((id id)) (cons id (lambda () (office-reader-pdf--params id))))))

;;;; Mode

(defvar-keymap office-reader-pdf-mode-map
  :doc "User bindings for PDF view mode; they take precedence over generated keys."
  "<down-mouse-1>" #'office-reader-pdf-mouse-select
  "<mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "S-<down-mouse-1>" #'office-reader-pdf-mouse-extend-selection
  "<double-mouse-1>" #'office-reader-pdf-mouse-select-word
  "<down-mouse-3>" #'office-reader-pdf-context-menu
  "<mouse-3>" #'ignore
  "<remap> <kill-ring-save>" #'office-reader-pdf-copy)

(defvar-keymap office-reader-pdf-edit-map
  :doc "User bindings for PDF edit mode; they take precedence over generated keys."
  :parent office-reader-pdf-mode-map)

;;;###autoload
(define-derived-mode office-reader-pdf-mode office-reader-mode "PDF"
  "Major mode for PDF documents.
Opens read-only; \\[office-reader-toggle-read-only] edits: annotations, existing
text (\\[office-reader-pdf-edit-text] at the clicked line), form fields, pages
and the engine's other tools; \\[save-buffer] saves through pdfcraft.  Keys,
menus and the context menu come from command-map/pdf.eld;
`office-reader-pdf-mode-map' and `office-reader-pdf-edit-map' hold user
bindings that win over them."
  ;; A PDF visits with `no-conversion', leaving a unibyte buffer; the text view needs
  ;; a multibyte one.
  (set-buffer-multibyte t)
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'pdf)))
    (office-reader-setup 'pdf
                         (make-composed-keymap office-reader-pdf-mode-map view)
                         (make-composed-keymap office-reader-pdf-edit-map edit))))

(defun office-reader-pdf-download-module ()
  "Download the prebuilt PDF module."
  (interactive)
  (office-reader-download-module 'pdf))

(defun office-reader-pdf-build-module ()
  "Build the PDF module from source."
  (interactive)
  (office-reader-build-module 'pdf))

(provide 'office-reader-pdf)
;;; office-reader-pdf.el ends here
