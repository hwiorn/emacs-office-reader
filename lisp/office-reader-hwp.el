;;; office-reader-hwp.el --- HWP/HWPX view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-hwp-mode' shows Hangul (.hwp, .hwpx) documents with the
;; rhwp engine (module `office-reader-hwp-dyn') and edits them on the page.
;; It supersedes emacs-hwp-reader; the old `hwp-reader-*' names remain as
;; obsolete aliases.

;;; Code:

(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)

(declare-function office-reader-hwp-dyn-open "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-page-count "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-page-size "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-render-page "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-page-html "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-document-html "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-text "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-outline "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-search "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-info "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-editable-p "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-state "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-hit-test "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-selection-rects "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-insert-text "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-edit-command "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-execute "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-undo "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-redo "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-undo-history "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-modified-p "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-save "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-backend "office-reader-hwp-dyn")

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql hwp)) file password)
  (office-reader-hwp-dyn-open (expand-file-name file) password))
(cl-defmethod office-reader-backend-page-count ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-page-count doc))
(cl-defmethod office-reader-backend-page-size ((_ (eql hwp)) doc page)
  (office-reader-hwp-dyn-page-size doc page))
(cl-defmethod office-reader-backend-render-page ((_ (eql hwp)) doc page scale rotation invert)
  (office-reader-hwp-dyn-render-page doc page (float scale) rotation invert))
(cl-defmethod office-reader-backend-page-html ((_ (eql hwp)) doc page)
  (office-reader-hwp-dyn-page-html doc page))
(cl-defmethod office-reader-backend-document-html ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-document-html doc))
(cl-defmethod office-reader-backend-text ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-text doc))
(cl-defmethod office-reader-backend-outline ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-outline doc))
(cl-defmethod office-reader-backend-search ((_ (eql hwp)) doc query case-sensitive limit)
  (office-reader-hwp-dyn-search doc query case-sensitive limit))
(cl-defmethod office-reader-backend-info ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-info doc))
(cl-defmethod office-reader-backend-editable-p ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-editable-p doc))
(cl-defmethod office-reader-backend-state ((_ (eql hwp)) doc)
  (office-reader--parse-json (office-reader-hwp-dyn-state doc)))
(cl-defmethod office-reader-backend-hit-test ((_ (eql hwp)) doc page x y extend)
  (office-reader--parse-json
   (office-reader-hwp-dyn-hit-test doc page (float x) (float y) extend)))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql hwp)) doc)
  (office-reader--parse-json (office-reader-hwp-dyn-selection-rects doc)))
(cl-defmethod office-reader-backend-insert-text ((_ (eql hwp)) doc text)
  (office-reader--parse-json (office-reader-hwp-dyn-insert-text doc text)))
(cl-defmethod office-reader-backend-edit-command ((_ (eql hwp)) doc command)
  (office-reader--parse-json (office-reader-hwp-dyn-edit-command doc (json-serialize command))))
(cl-defmethod office-reader-backend-execute ((_ (eql hwp)) doc id params)
  (office-reader--parse-json
   (office-reader-hwp-dyn-execute doc id (and params (json-serialize params)))))
(cl-defmethod office-reader-backend-undo ((_ (eql hwp)) doc)
  (office-reader--parse-json (office-reader-hwp-dyn-undo doc)))
(cl-defmethod office-reader-backend-redo ((_ (eql hwp)) doc)
  (office-reader--parse-json (office-reader-hwp-dyn-redo doc)))
(cl-defmethod office-reader-backend-undo-history ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-undo-history doc))
(cl-defmethod office-reader-backend-modified-p ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql hwp)) doc file save-format)
  (office-reader-hwp-dyn-save doc (expand-file-name file) save-format))
(cl-defmethod office-reader-backend-save-format ((_ (eql hwp)) file)
  ;; rhwp writes HWP and HWPX only; any other name (an .hml it read, say)
  ;; must not receive HWPX bytes under the wrong extension.
  (pcase (downcase (or (file-name-extension file) ""))
    ("hwpx" "hwpx")
    ("hwp" "hwp")
    (ext (user-error "office-reader: cannot write .%s; save as HWP or HWPX with C-x C-w"
                     ext))))

;;;; Commands the engine id table maps to Emacs

(defun office-reader-hwp--save-as (extension)
  "Save the document under a name ending in EXTENSION."
  (let* ((base (and buffer-file-name (file-name-sans-extension
                                      (file-name-nondirectory buffer-file-name))))
         (file (read-file-name (format "Save as %s: " (upcase extension)) nil nil nil
                               (and base (concat base "." extension)))))
    (unless (string-equal (downcase (or (file-name-extension file) "")) extension)
      (setq file (concat file "." extension)))
    (office-reader-write-file file)))

(defun office-reader-hwp-save-as-hwp ()
  "Save the document as binary HWP."
  (interactive)
  (office-reader-hwp--save-as "hwp"))

(defun office-reader-hwp-save-as-hwpx ()
  "Save the document as HWPX."
  (interactive)
  (office-reader-hwp--save-as "hwpx"))

(dolist (pct '(50 75 100 125 150 200 300 500))
  (defalias (intern (format "office-reader-zoom-%d" pct))
    (lambda () (interactive) (office-reader-set-scale (/ pct 100.0)))
    (format "Zoom to %d%%." pct)))

(setf (alist-get 'hwp office-reader-engine-overrides)
      '(("file:save" . office-reader-save)
        ("file:save-as" . office-reader-write-file)
        ("file:save-as-hwp" . office-reader-hwp-save-as-hwp)
        ("file:save-as-hwpx" . office-reader-hwp-save-as-hwpx)
        ("edit:undo" . office-reader-undo)
        ("edit:redo" . office-reader-redo)
        ("edit:copy" . office-reader-copy)
        ("edit:paste" . office-reader-yank)
        ("edit:find" . office-reader-occur)
        ("edit:find-again" . office-reader-search-next)
        ("edit:goto" . office-reader-goto-page)
        ("view:zoom-in" . office-reader-zoom-in-quick)
        ("view:zoom-out" . office-reader-zoom-out-quick)
        ("view:zoom-dialog" . office-reader-set-scale)
        ("view:zoom-fit-page" . office-reader-fit-page)
        ("view:zoom-fit-width" . office-reader-fit-width)
        ("view:zoom-50" . office-reader-zoom-50)
        ("view:zoom-75" . office-reader-zoom-75)
        ("view:zoom-100" . office-reader-zoom-100)
        ("view:zoom-125" . office-reader-zoom-125)
        ("view:zoom-150" . office-reader-zoom-150)
        ("view:zoom-200" . office-reader-zoom-200)
        ("view:zoom-300" . office-reader-zoom-300)
        ("view:zoom-500" . office-reader-zoom-500)))

;;;; Prompts for commands that need input

(declare-function office-reader-hwp-dyn-query "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-object-at "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-select-object "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-write-blank "office-reader-hwp-dyn")

(defvar office-reader-position-function)
(defvar office-reader-restore-position-function)

(defun office-reader-hwp--query (name)
  "Answer of the engine query NAME as a plist (or list of plists)."
  (office-reader--parse-json (office-reader-hwp-dyn-query office-reader--doc name)))

;;;; Remembered caret

(defun office-reader-hwp--position ()
  "Caret position for bookmarks and remembered places, as a plist."
  (when office-reader--doc
    (let ((caret (office-reader-hwp--query "caret")))
      (plist-put caret :cellPath (vconcat (plist-get caret :cellPath))))))

(defun office-reader-hwp--restore-position (position)
  "Put the caret back at POSITION (see `office-reader-hwp--position')."
  (condition-case err
      (office-reader-backend-edit-command 'hwp office-reader--doc
                                          (list :command "setCaret"
                                                :position (plist-put (copy-sequence position) :cellPath
                                                                     (vconcat (plist-get position :cellPath)))))
    (rust-error
     (message "office-reader: the remembered caret position no longer exists (%s)"
              (error-message-string err)))))

(defconst office-reader-hwp--hu-per-mm 283.465
  "HWPUNIT per millimetre.")

(defun office-reader-hwp--mm (text)
  "HWPUNIT for TEXT, a length in millimetres."
  (round (* (string-to-number text) office-reader-hwp--hu-per-mm)))

(defun office-reader-hwp--color (text)
  "Hex colour (#rrggbb) of TEXT, a colour name or hex value."
  (let ((rgb (color-name-to-rgb text)))
    (unless rgb
      (user-error "Not a colour: %s" text))
    (apply #'color-rgb-to-hex (append rgb '(2)))))

(defun office-reader-hwp--ask (specs)
  "Prompt for each of SPECS and return the answers as a plist.
A spec is (KEY PROMPT TYPE [ARG]); TYPE is `number' (ARG multiplies it),
`mm' (millimetres to HWPUNIT), `string', `color' or `choice' (ARG is an alist
of label and value).  An empty answer keeps the current value and is left out."
  (let (plist)
    (dolist (spec specs)
      (pcase-let* ((`(,key ,prompt ,type ,arg) spec)
                   (answer (if (eq type 'choice)
                               (completing-read (concat prompt " (empty keeps): ")
                                                (mapcar #'car arg) nil t)
                             (read-string (concat prompt " (empty keeps): ")))))
        (unless (string-empty-p answer)
          (setq plist
                (plist-put plist key
                           (pcase type
                             ('number (round (* (string-to-number answer) (or arg 1))))
                             ('mm (office-reader-hwp--mm answer))
                             ('color (office-reader-hwp--color answer))
                             ('choice (cdr (assoc answer arg)))
                             (_ answer)))))))
    plist))

(defun office-reader-hwp--selection-p ()
  "Non-nil when the engine reports a selection."
  (not (plist-get office-reader--edit-state :collapsed)))

(defun office-reader-hwp--objects ()
  "Objects in the document as an alist of label and (:section :paragraph :control)."
  (let ((counts (make-hash-table :test #'equal)))
    (mapcar (lambda (o)
              (let* ((kind (plist-get o :kind))
                     (n (puthash kind (1+ (gethash kind counts 0)) counts)))
                (cons (format "%s %d (page %s)" kind n (let ((p (plist-get o :page))) (if p (1+ p) "?")))
                      (list :section (plist-get o :section)
                            :paragraph (plist-get o :paragraph)
                            :control (plist-get o :control)))))
            (office-reader-hwp--query "objects"))))

(defun office-reader-hwp--object-param (&optional kinds)
  "Params naming the object to act on: the selected one, else ask.
KINDS, when given, restricts the choice to objects whose label starts with
one of those words."
  (if (office-reader-hwp--query "selected-object")
      nil
    (let ((objects (cl-remove-if-not
                    (lambda (entry)
                      (or (null kinds)
                          (cl-some (lambda (kind) (string-prefix-p kind (car entry))) kinds)))
                    (office-reader-hwp--objects))))
      (unless objects
        (user-error "The document has no%s object to act on"
                    (if kinds (format " %s" (string-join kinds "/")) "")))
      (list :object (cdr (assoc (completing-read "Object: " (mapcar #'car objects) nil t)
                                objects))))))

(defun office-reader-hwp-select-object ()
  "Select a picture, shape, equation, chart or table of the document."
  (interactive)
  (office-reader--require-doc)
  (let ((o (plist-get (office-reader-hwp--object-param) :object)))
    (when o
      (office-reader-hwp-dyn-select-object office-reader--doc (plist-get o :section)
                                           (plist-get o :paragraph) (plist-get o :control)))
    (message "Object selected; object commands act on it")))

(defun office-reader-hwp--with-object (&optional kinds extra)
  "Params of an object command: the object and EXTRA.
The object comes from `office-reader-hwp--object-param' (KINDS limits it)."
  (append (office-reader-hwp--object-param kinds) extra))

(defconst office-reader-hwp--bullets '("●" "○" "■" "□" "◆" "◇" "★" "☆" "▶" "▷" "※" "-")
  "Bullet characters offered by the bullet commands.")

(defconst office-reader-hwp--numbering-styles
  '(("1. 2. 3." "^1." . 0) ("1) 2) 3)" "^1)" . 0) ("(1) (2) (3)" "(^1)" . 0)
    ("가. 나. 다." "^1." . 8) ("가) 나) 다)" "^1)" . 8)
    ("A. B. C." "^1." . 4) ("a. b. c." "^1." . 5)
    ("I. II. III." "^1." . 2) ("i. ii. iii." "^1." . 3)
    ("① ② ③" "^1" . 1))
  "Numbering styles: label, format string and HWP number format code.")

(defun office-reader-hwp--paper-sizes ()
  "Paper sizes in HWPUNIT: label, width and height."
  (mapcar (lambda (p)
            (list (car p) (office-reader-hwp--mm (number-to-string (nth 1 p)))
                  (office-reader-hwp--mm (number-to-string (nth 2 p)))))
          '(("A3" 297 420) ("A4" 210 297) ("A5" 148 210) ("B4" 257 364) ("B5" 182 257)
            ("Letter" 215.9 279.4) ("Legal" 215.9 355.6))))

(defun office-reader-hwp--page-setup-params ()
  "Prompt for page setup values; the current ones are the defaults."
  (let* ((current (office-reader-hwp--query "page-setup"))
         (papers (office-reader-hwp--paper-sizes))
         (paper (completing-read "Paper (empty keeps): " (mapcar #'car papers) nil t))
         (orientation (completing-read "Orientation (empty keeps): " '("portrait" "landscape") nil t))
         (settings nil))
    (let* ((size (cdr (assoc paper papers)))
           (landscape (if (string-empty-p orientation)
                          (eq (plist-get current :landscape) t)
                        (equal orientation "landscape")))
           (w (if size (car size) (min (plist-get current :width) (plist-get current :height))))
           (h (if size (cadr size) (max (plist-get current :width) (plist-get current :height)))))
      (when (or size (not (string-empty-p orientation)))
        (setq settings (list :width (if landscape h w) :height (if landscape w h)
                             :landscape (if landscape t :false)))))
    (dolist (spec '((:marginLeft "Left margin (mm)") (:marginRight "Right margin (mm)")
                    (:marginTop "Top margin (mm)") (:marginBottom "Bottom margin (mm)")
                    (:marginHeader "Header margin (mm)") (:marginFooter "Footer margin (mm)")
                    (:marginGutter "Gutter (mm)")))
      (let ((answer (read-string (concat (cadr spec) " (empty keeps): "))))
        (unless (string-empty-p answer)
          (setq settings (plist-put settings (car spec) (office-reader-hwp--mm answer))))))
    (list :settings settings)))

(defun office-reader-hwp--edge-props (type width color edges)
  "Border property plist for EDGES (a list of border key keywords)."
  (let (props)
    (dolist (edge edges props)
      (setq props (plist-put props edge (list :type type :width width :color color))))))

(defun office-reader-hwp--border-params ()
  "Prompt for a cell border and optional fill."
  (let* ((edges (completing-read-multiple
                 "Edges (comma separated: left,right,top,bottom; empty = all): "
                 '("left" "right" "top" "bottom")))
         (type (read-number "Line type (0 none, 1 solid, 2 dashed, 3 dotted): " 1))
         (width (read-number "Line width (0 thin .. 15 thick): " 3))
         (color (office-reader-hwp--color (read-string "Line colour: " "black")))
         (fill (read-string "Fill colour (empty keeps): "))
         (keys (mapcar (lambda (e) (intern (format ":border%s" (capitalize e))))
                       (or edges '("left" "right" "top" "bottom"))))
         (props (office-reader-hwp--edge-props type width color keys)))
    (list :properties
          (if (string-empty-p fill)
              props
            (append props (list :fillType "solid" :fillColor (office-reader-hwp--color fill)))))))

(defun office-reader-hwp--hide-flags ()
  "Prompt for the page parts to hide."
  (list :flags (apply #'vector
                      (completing-read-multiple
                       "Hide (comma separated): "
                       '("header" "footer" "master-page" "border" "fill" "page-number") nil t))))

(defun office-reader-hwp--which ()
  "Prompt for header or footer."
  (list :which (completing-read "Header or footer: " '("header" "footer") nil t)))

(defconst office-reader-hwp--apply-to '(("both pages" . 0) ("even pages" . 1) ("odd pages" . 2))
  "Pages a header or footer applies to.")

(defun office-reader-hwp--apply-to ()
  "Prompt for the pages a header or footer applies to."
  (cdr (assoc (completing-read "Applies to: " (mapcar #'car office-reader-hwp--apply-to) nil t "both pages")
              office-reader-hwp--apply-to)))

(defun office-reader-hwp--style-params ()
  "Prompt for a paragraph style of the document."
  (let* ((styles (plist-get (office-reader-hwp--query "styles") :styles))
         (names (mapcar (lambda (s) (cons (plist-get s :name) (plist-get s :id))) styles)))
    (list :style_id (cdr (assoc (completing-read "Style: " (mapcar #'car names) nil t) names)))))

(setf (alist-get 'hwp office-reader-engine-params)
      `(("table:create" . ,(lambda ()
                              (list :rows (read-number "Rows: " 2)
                                    :columns (read-number "Columns: " 2))))
        ("insert:equation" . ,(lambda () (list :script (read-string "Equation: "))))
        ("format:apply-style" . ,#'office-reader-hwp--style-params)
        ("format:style-dialog" . ,#'office-reader-hwp--style-params)
        ("insert:shape" . ,(lambda ()
                              (list :shape (completing-read "Shape: "
                                                            '("rectangle" "ellipse" "line")
                                                            nil t))))
        ("edit:find-replace"
         . ,(lambda ()
              (list :query (read-string "Find: ")
                    :replacement (read-string "Replace with: ")
                    :case_sensitive (if (y-or-n-p "Match case? ") t :false)
                    :all (if (y-or-n-p "Replace all? (no = next match only) ") t :false))))
        ("edit:compare-documents"
         . ,(lambda () (list :path (expand-file-name (read-file-name "Compare with: " nil nil t)))))
        ("format:char-shape"
         . ,(lambda ()
              (let ((answers (office-reader-hwp--ask
                              '((:fontSize "Font size (pt)" number 100)
                                (:fontName "Font name" string)
                                (:textColor "Text colour" color)
                                (:shadeColor "Shade colour" color)
                                (:ratio "Width ratio (%)" number)
                                (:spacing "Letter spacing (%)" number)))))
                (list :properties (office-reader-hwp--char-properties answers)))))
        ("format:para-shape"
         . ,(lambda ()
              (list :properties
                    (office-reader-hwp--ask
                     '((:alignment "Alignment" choice
                                   (("left" . "left") ("center" . "center") ("right" . "right")
                                    ("justify" . "justify") ("distribute" . "distribute")))
                       (:lineSpacing "Line spacing (%)" number)
                       (:indent "First line indent (HWPUNIT)" number)
                       (:marginLeft "Left margin (HWPUNIT)" number)
                       (:marginRight "Right margin (HWPUNIT)" number)
                       (:spacingBefore "Space before (HWPUNIT)" number)
                       (:spacingAfter "Space after (HWPUNIT)" number))))))
        ("format:line-spacing"
         . ,(lambda () (list :percent (read-number "Line spacing (%): " 160))))
        ("format:apply-bullet"
         . ,(lambda () (list :char (completing-read "Bullet: " office-reader-hwp--bullets))))
        ("format:bullet-shape"
         . ,(lambda () (list :char (completing-read "Bullet: " office-reader-hwp--bullets))))
        ("format:para-num-shape"
         . ,(lambda ()
              (let ((style (cdr (assoc (completing-read "Numbering: "
                                                        (mapcar #'car office-reader-hwp--numbering-styles)
                                                        nil t)
                                       office-reader-hwp--numbering-styles))))
                (list :format (car style) :number_format (cdr style)))))
        ("insert:hyperlink"
         . ,(lambda ()
              (let ((uri (read-string "Link target (URL or file): ")))
                (if (office-reader-hwp--selection-p)
                    (list :uri uri)
                  (list :uri uri :text (read-string "Link text: " uri))))))
        ("hyperlink:edit"
         . ,(lambda ()
              (list :uri (read-string "Link target: "
                                      (plist-get (office-reader-hwp--query "hyperlink") :uri)))))
        ("insert:image"
         . ,(lambda () (list :path (expand-file-name (read-file-name "Picture: " nil nil t)))))
        ("insert:field"
         . ,(lambda () (list :name (read-string "Field name: ") :guide (read-string "Guide text: "))))
        ("field:edit" . ,(lambda () (list :value (read-string "Field value: "))))
        ("insert:footnote" . ,(lambda () (list :text (read-string "Footnote text: "))))
        ("insert:endnote" . ,(lambda () (list :text (read-string "Endnote text: "))))
        ("insert:endnote-shape"
         . ,(lambda ()
              (list :endnote (if (y-or-n-p "Endnotes? (no = footnotes) ") t :false)
                    :properties (office-reader-hwp--ask
                                 '((:startNumber "Start number" number)
                                   (:suffixChar "Suffix character" string)
                                   (:numbering "Numbering" choice
                                               (("continue" . "continue") ("per section" . "section")
                                                ("per page" . "page"))))))))
        ("insert:symbols"
         . ,(lambda () (list :text (completing-read "Symbol: " office-reader-hwp--bullets))))
        ("insert:bookmark" . ,(lambda () (list :name (read-string "Bookmark name: "))))
        ("insert:comment" . ,(lambda () (list :text (read-string "Memo: ") :author (user-full-name))))
        ("insert:memo-here" . ,(lambda () (list :text (read-string "Memo: ") :author (user-full-name))))
        ("insert:picture-props"
         . ,(lambda ()
              (office-reader-hwp--with-object
               '("picture" "shape" "chart" "table")
               (list :properties (office-reader-hwp--ask
                                  '((:width "Width (mm)" mm) (:height "Height (mm)" mm)
                                    (:rotationAngle "Rotation (degrees)" number)))))))
        ("format:object-properties"
         . ,(lambda ()
              (office-reader-hwp--with-object
               nil
               (list :properties (office-reader-hwp--ask
                                  '((:width "Width (mm)" mm) (:height "Height (mm)" mm)
                                    (:rotationAngle "Rotation (degrees)" number)))))))
        ("insert:equation-edit"
         . ,(lambda () (office-reader-hwp--with-object '("equation") (list :script (read-string "Equation: ")))))
        ("insert:chart-data-edit"
         . ,(lambda ()
              (office-reader-hwp--with-object
               '("chart")
               (list :edits (json-parse-string (read-string "Chart edits (JSON): ")
                                               :object-type 'plist)))))
        ("insert:caption-toggle" . ,(lambda () (office-reader-hwp--with-object '("picture" "shape" "chart"))))
        ("insert:arrange-front" . ,(lambda () (office-reader-hwp--with-object '("shape" "picture" "chart" "equation"))))
        ("insert:arrange-forward" . ,(lambda () (office-reader-hwp--with-object '("shape" "picture" "chart" "equation"))))
        ("insert:arrange-backward" . ,(lambda () (office-reader-hwp--with-object '("shape" "picture" "chart" "equation"))))
        ("insert:arrange-back" . ,(lambda () (office-reader-hwp--with-object '("shape" "picture" "chart" "equation"))))
        ("insert:picture-delete" . ,(lambda () (office-reader-hwp--with-object)))
        ("insert:ungroup-shapes" . ,(lambda () (office-reader-hwp--with-object '("shape"))))
        ("insert:rotate-cw" . ,(lambda () (office-reader-hwp--with-object '("shape" "picture" "chart"))))
        ("insert:rotate-ccw" . ,(lambda () (office-reader-hwp--with-object '("shape" "picture" "chart"))))
        ("insert:flip-horz" . ,(lambda () (office-reader-hwp--with-object '("shape" "picture" "chart"))))
        ("insert:flip-vert" . ,(lambda () (office-reader-hwp--with-object '("shape" "picture" "chart"))))
        ("insert:group-shapes"
         . ,(lambda ()
              (let* ((objects (cl-remove-if-not (lambda (e) (string-prefix-p "shape" (car e)))
                                                (office-reader-hwp--objects)))
                     (chosen (completing-read-multiple "Objects to group (comma separated): "
                                                       (mapcar #'car objects) nil t)))
                (list :objects (apply #'vector (mapcar (lambda (c) (cdr (assoc c objects))) chosen))))))
        ("page:setup" . ,#'office-reader-hwp--page-setup-params)
        ("page:page-border" . ,#'office-reader-hwp--border-params)
        ("page:header-create"
         . ,(lambda () (list :text (read-string "Header text: ") :apply_to (office-reader-hwp--apply-to))))
        ("page:footer-create"
         . ,(lambda () (list :text (read-string "Footer text: ") :apply_to (office-reader-hwp--apply-to))))
        ("page:headerfooter-delete"
         . ,(lambda () (append (office-reader-hwp--which) (list :apply_to (office-reader-hwp--apply-to)))))
        ("page:new-page-num" . ,(lambda () (list :start (read-number "Start numbering at: " 1))))
        ("page:hide-headerfooter" . ,#'office-reader-hwp--which)
        ("page:hide-current" . ,#'office-reader-hwp--hide-flags)
        ("page:hide" . ,#'office-reader-hwp--hide-flags)
        ("page:insert-field-pagenum" . ,#'office-reader-hwp--which)
        ("page:insert-field-totalpage" . ,#'office-reader-hwp--which)
        ("page:insert-field-filename" . ,#'office-reader-hwp--which)
        ("page:apply-hf-template"
         . ,(lambda ()
              (append (office-reader-hwp--which)
                      (list :apply_to (office-reader-hwp--apply-to)
                            :template_id (read-number "Template number: " 1)))))
        ("page:col-settings"
         . ,(lambda ()
              (list :count (read-number "Columns: " 2)
                    :type (cdr (assoc (completing-read "Type: " '("normal" "distribute" "parallel") nil t "normal")
                                      '(("normal" . 0) ("distribute" . 1) ("parallel" . 2))))
                    :spacing (office-reader-hwp--mm (read-string "Spacing (mm): " "3")))))
        ("page:section-settings"
         . ,(lambda ()
              (list :properties (office-reader-hwp--ask
                                 '((:columnSpacing "Column spacing (HWPUNIT)" number)
                                   (:defaultTabSpacing "Default tab spacing (HWPUNIT)" number)
                                   (:pageNum "First page number" number))))))
        ("table:insert-row-col"
         . ,(lambda ()
              (list :kind (completing-read "Insert: " '("row" "column") nil t "row")
                    :after (if (y-or-n-p "After the current cell (no = before)? ") t :false)
                    :count (read-number "How many: " 1))))
        ("table:delete-row-col"
         . ,(lambda () (list :kind (completing-read "Delete: " '("row" "column") nil t "row"))))
        ("table:cell-split"
         . ,(lambda ()
              (list :rows (read-number "Rows: " 1) :columns (read-number "Columns: " 2)
                    :equal_row_height (if (y-or-n-p "Equal row heights? ") t :false))))
        ("table:cell-props"
         . ,(lambda ()
              (list :properties
                    (office-reader-hwp--ask
                     '((:width "Cell width (mm)" mm) (:height "Cell height (mm)" mm)
                       (:verticalAlign "Vertical alignment" choice
                                       (("top" . 0) ("middle" . 1) ("bottom" . 2)))
                       (:paddingLeft "Left padding (mm)" mm) (:paddingRight "Right padding (mm)" mm)
                       (:paddingTop "Top padding (mm)" mm) (:paddingBottom "Bottom padding (mm)" mm))))))
        ("table:border-each" . ,#'office-reader-hwp--border-params)
        ("table:border-one" . ,#'office-reader-hwp--border-params)
        ("table:formula"
         . ,(lambda () (list :formula (read-string "Formula (for example =SUM(A1:A3)): "))))
        ("table:block-formula"
         . ,(lambda () (list :formula (read-string "Formula for the block (for example =MAX(A1:B3)): "))))
        ("view:grid-settings"
         . ,(lambda ()
              (list :width_mm (read-number "Grid width (mm): " 5)
                    :height_mm (read-number "Grid height (mm): " 5))))))

(defun office-reader-hwp--char-properties (answers)
  "Engine character properties from the prompt ANSWERS plist."
  (let ((props (cl-loop for (key value) on answers by #'cddr
                        unless (memq key '(:ratio :spacing))
                        append (list key value))))
    (when-let* ((ratio (plist-get answers :ratio)))
      (setq props (plist-put props :ratios (make-vector 7 ratio))))
    (when-let* ((spacing (plist-get answers :spacing)))
      (setq props (plist-put props :spacings (make-vector 7 spacing))))
    props))

;;;; Commands that show or write files

(defun office-reader-hwp--show (title text)
  "Show TEXT in a help buffer named TITLE."
  (with-current-buffer (get-buffer-create (format "*Office Reader HWP: %s*" title))
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert text "\n")
      (goto-char (point-min))
      (special-mode))
    (pop-to-buffer (current-buffer))))

(defun office-reader-hwp--output-file (prompt extension)
  "File name read with PROMPT, defaulting to the document name with EXTENSION."
  (expand-file-name
   (read-file-name prompt nil nil nil
                   (and buffer-file-name
                        (concat (file-name-base buffer-file-name) "." extension)))))

(defun office-reader-hwp-print-to-pdf (&optional file)
  "Write the document as a PDF to FILE."
  (interactive)
  (office-reader-execute
   "file:print-to-pdf"
   (list :path (or file (office-reader-hwp--output-file "Save PDF as: " "pdf")))))

(defun office-reader-hwp-export-html (&optional file)
  "Write the document as HTML to FILE."
  (interactive)
  (office-reader-execute
   "file:export-html"
   (list :path (or file (office-reader-hwp--output-file "Export HTML as: " "html")))))

(defun office-reader-hwp-print ()
  "Print the document through `lpr-command' (as a PDF made by the engine)."
  (interactive)
  (let ((pdf (make-temp-file "office-reader-print" nil ".pdf")))
    (unwind-protect
        (progn
          (office-reader-execute "file:print-to-pdf" (list :path pdf))
          (when (y-or-n-p (format "Print %d page(s) with %s? "
                                  (office-reader-page-count) lpr-command))
            (let ((status (apply #'call-process lpr-command nil nil nil
                                 (append (and (boundp 'lpr-switches) lpr-switches) (list pdf)))))
              (unless (eq status 0)
                (user-error "%s failed (exit status %s)" lpr-command status)))))
      (delete-file pdf))))

(defun office-reader-hwp-new-document (&optional file)
  "Create an empty document in FILE (*.hwp or *.hwpx) and visit it."
  (interactive)
  (office-reader-require-module 'hwp)
  (let ((file (or file (expand-file-name
                        (read-file-name "New document: " nil nil nil "untitled.hwpx")))))
    (when (file-exists-p file)
      (user-error "%s already exists" file))
    (office-reader-hwp-dyn-write-blank file)
    (find-file file)))

(defun office-reader-hwp-compare-documents ()
  "Compare the document with another file and list the differences."
  (interactive)
  (let* ((path (expand-file-name (read-file-name "Compare with: " nil nil t)))
         (result (plist-get (office-reader-execute "edit:compare-documents" (list :path path))
                            :result)))
    (office-reader-hwp--show
     "Compare"
     (if (eq (plist-get result :identical) t)
         (format "No differences from %s" path)
       (concat (format "%d difference(s) from %s%s\n\n" (plist-get result :findingCount) path
                       (if (eq (plist-get result :truncated) t) " (list truncated)" ""))
               (mapconcat (lambda (f) (format "%S" f)) (plist-get result :findings) "\n"))))))

(defun office-reader-hwp-memo-list ()
  "List the memos of the document."
  (interactive)
  (let ((memos (plist-get (office-reader-execute "view:memo-list") :result)))
    (office-reader-hwp--show
     "Memos"
     (if memos
         (mapconcat (lambda (m)
                      (format "%s: %s" (or (plist-get m :author) "?") (or (plist-get m :text) "")))
                    memos "\n")
       "The document has no memos."))))

;;;; Stories: header, footer, note, text box, master page

(defun office-reader-hwp-header-edit ()
  "Edit the header of the current page on the page."
  (interactive)
  (office-reader-execute "page:header-edit"))

(defun office-reader-hwp-footer-edit ()
  "Edit the footer of the current page on the page."
  (interactive)
  (office-reader-execute "page:footer-edit"))

(defun office-reader-hwp-note-edit ()
  "Edit the footnote or endnote nearest before the caret."
  (interactive)
  (office-reader-execute "insert:note-edit"))

(defun office-reader-hwp-textbox-edit ()
  "Edit the text box nearest before the caret."
  (interactive)
  (office-reader-execute "insert:textbox-edit"))

(defconst office-reader-hwp--master-kinds
  '(("both pages" . "both") ("odd pages" . "odd") ("even pages" . "even")
    ("last page" . "last") ("one page of the section" . "page"))
  "Kinds of master page (바탕쪽) and the engine names for them.")

(defun office-reader-hwp-master-page-create ()
  "Create a master page (바탕쪽) and edit it on the page."
  (interactive)
  (let* ((label (completing-read "Master page for: " (mapcar #'car office-reader-hwp--master-kinds) nil t))
         (kind (cdr (assoc label office-reader-hwp--master-kinds)))
         (params (list :kind kind)))
    (when (equal kind "page")
      (setq params (append params (list :page_number (read-number "Page number in the section: " 2)))))
    (when (member kind '("last" "page"))
      (setq params (append params (list :overlap (y-or-n-p "Draw over the base master page? ")))))
    (office-reader-execute "page:master-create" params)))

(defun office-reader-hwp-master-page-edit ()
  "Edit the master page that draws on the current page."
  (interactive)
  (office-reader-execute "page:master-edit"))

(defun office-reader-hwp-master-page-delete ()
  "Delete one master page of the section."
  (interactive)
  (let* ((listed (plist-get (office-reader-execute "page:master-list") :result))
         (pages (append (plist-get listed :masterPages) nil)))
    (unless pages
      (user-error "This section has no master page"))
    (let* ((choices (mapcar (lambda (m)
                              (cons (format "%d: %s%s" (plist-get m :index)
                                            (pcase (plist-get m :applyTo) (0 "both") (1 "even") (2 "odd") (_ "?"))
                                            (if (eq (plist-get m :isExtension) t) " (extension)" ""))
                                    (+ 16 (plist-get m :index))))
                            pages))
           (label (completing-read "Delete master page: " (mapcar #'car choices) nil t)))
      (office-reader-execute "page:master-delete" (list :apply_to (cdr (assoc label choices)))))))

;;;; Find, memo, bookmark, numbering, tables, composed text

(defun office-reader-hwp-replace-all ()
  "Replace every occurrence of a text in the document and report the count."
  (interactive)
  (let* ((query (read-string "Replace all: "))
         (replacement (read-string (format "Replace all %s with: " query)))
         (result (plist-get (office-reader-execute
                             "edit:replace-all"
                             (list :query query :replacement replacement
                                   :case_sensitive (if (y-or-n-p "Match case? ") t :false)))
                            :result)))
    (message "Replaced %s occurrence(s)" (or (plist-get result :count) 0))))

(defun office-reader-hwp-memo-reply ()
  "Reply to a memo chosen from the document's memos."
  (interactive)
  (let* ((memos (append (plist-get (office-reader-execute "view:memo-list") :result) nil))
         (choices (mapcar (lambda (m)
                            (cons (format "%s: %s" (or (plist-get m :author) "?") (or (plist-get m :text) ""))
                                  (plist-get m :id)))
                          memos)))
    (unless choices
      (user-error "The document has no memos"))
    (let ((parent (cdr (assoc (completing-read "Reply to memo: " (mapcar #'car choices) nil t) choices))))
      (office-reader-execute "insert:memo-reply"
                             (list :parent parent :text (read-string "Reply: ")
                                   :author (read-string "Author: " user-full-name))))))

(defun office-reader-hwp-bookmark-manage ()
  "List the bookmarks and rename or delete the chosen one."
  (interactive)
  (let* ((names (mapcar (lambda (b) (plist-get b :name))
                        (append (plist-get (office-reader-execute "insert:bookmark-list") :result) nil))))
    (unless names
      (user-error "The document has no bookmarks"))
    (let ((name (completing-read "Bookmark: " names nil t))
          (action (completing-read "Action: " '("rename" "delete") nil t)))
      (if (equal action "rename")
          (office-reader-execute "insert:bookmark-rename"
                                 (list :name name :new_name (read-string (format "Rename %s to: " name))))
        (office-reader-execute "insert:bookmark-delete" (list :name name))))))

(defun office-reader-hwp-numbering-restart ()
  "Set how the numbering of the caret's paragraph starts."
  (interactive)
  (let* ((modes '(("continue the previous list" . 0) ("continue the list before that" . 1) ("start a new list" . 2)))
         (mode (cdr (assoc (completing-read "Numbering: " (mapcar #'car modes) nil t) modes))))
    (office-reader-execute "format:numbering-restart"
                           (list :mode mode :start (if (= mode 2) (read-number "Start at: " 1) 1)))))

(defun office-reader-hwp-nested-table ()
  "Insert a table inside the table cell at the caret."
  (interactive)
  (office-reader-execute "table:nested-create"
                         (list :rows (read-number "Rows: " 2) :columns (read-number "Columns: " 2))))

(defun office-reader-hwp-table-fit-page ()
  "Shrink the table at the caret to the text width of the page."
  (interactive)
  (office-reader-execute "table:fit-page"))

(defun office-reader-hwp-table-column-widths ()
  "Set the width of every column of the table at the caret, in millimetres."
  (interactive)
  (let* ((answer (read-string "Column widths in mm, separated by spaces: "))
         (widths (mapcar #'office-reader-hwp--mm (split-string answer))))
    (unless widths
      (user-error "Give one width per column"))
    (office-reader-execute "table:column-widths" (list :widths (apply #'vector widths)))))

(defun office-reader-hwp-ruby ()
  "Insert ruby text (덧말) above or below a base text at the caret."
  (interactive)
  (office-reader-execute "insert:ruby"
                         (list :main (read-string "Base text: ")
                               :ruby (read-string "Ruby text: ")
                               :below (if (y-or-n-p "Ruby below the base text? ") t :false))))

(defun office-reader-hwp-char-overlap ()
  "Insert overlapped characters (글자 겹침) at the caret."
  (interactive)
  (office-reader-execute "insert:char-overlap"
                         (list :text (read-string "Characters to overlap: ")
                               :shape (read-number "Frame shape 0-13 (0 none, 1 circle, 2 square...): " 1)
                               :inner_size (read-number "Inner character size -8 to 2: " 0)
                               :overlap (if (y-or-n-p "Overlap the characters? ") t :false))))

(defun office-reader-hwp-document-history ()
  "List the edits that can be undone, most recent first."
  (interactive)
  (office-reader--require-doc)
  (let ((history (office-reader-backend-undo-history 'hwp office-reader--doc)))
    (office-reader-hwp--show
     "History"
     (if history
         (mapconcat (lambda (label) (format "- %s" label)) history "\n")
       "Nothing to undo."))))

(dolist (entry '(("file:new-doc" . office-reader-hwp-new-document)
                 ("file:print" . office-reader-hwp-print)
                 ("file:print-to-pdf" . office-reader-hwp-print-to-pdf)
                 ("file:export-html" . office-reader-hwp-export-html)
                 ("edit:compare-documents" . office-reader-hwp-compare-documents)
                 ("edit:document-history" . office-reader-hwp-document-history)
                 ("view:memo-list" . office-reader-hwp-memo-list)))
  (setf (alist-get (car entry) (alist-get 'hwp office-reader-engine-overrides)
                   nil nil #'equal)
        (cdr entry)))

;;;; Context targets

(defun office-reader-hwp--pointer-object ()
  "Engine answer for what is under the mouse click, or at the caret."
  (let* ((event last-input-event)
         (xy (and (mouse-event-p event) (office-reader--event-page-coords event)))
         (page (if xy
                   (office-reader-current-page (posn-window (event-start event)))
                 (plist-get (plist-get office-reader--edit-state :caret) :page)))
         (caret (plist-get office-reader--edit-state :caret))
         (x (if xy (car xy) (plist-get caret :x)))
         (y (if xy (cdr xy) (and (plist-get caret :y) (+ (plist-get caret :y)
                                                         (/ (or (plist-get caret :height) 0) 2.0))))))
    (when (and page x y)
      (office-reader--parse-json
       (office-reader-hwp-dyn-object-at office-reader--doc page (float x) (float y))))))

(defun office-reader-hwp--context-target ()
  "Context target of the object under the mouse, from command-map/targets.eld."
  (if (or buffer-read-only (null office-reader--edit-state))
      'page
    (let ((kind (plist-get (office-reader-hwp--pointer-object) :kind)))
      (cond ((member kind '("picture" "shape" "equation" "chart" "table" "table-cell"
                            "cell-block" "field" "hyperlink"))
             (intern kind))
            ((equal kind "page") 'page)
            ((not (plist-get office-reader--edit-state :collapsed)) 'selection)
            (t 'text)))))

;;;; Mode

(define-obsolete-variable-alias 'hwp-reader-mode-hook 'office-reader-hwp-mode-hook "office-reader 0.1.0")
(define-obsolete-variable-alias 'hwp-reader-mode-map 'office-reader-hwp-mode-map "office-reader 0.1.0")

(defvar-keymap office-reader-hwp-edit-map
  :doc "User bindings for HWP edit mode; they take precedence over generated keys.")

;;;###autoload
(define-derived-mode office-reader-hwp-mode office-reader-mode "HWP"
  "Major mode for Hangul (.hwp, .hwpx) documents.
Opens read-only; \\[office-reader-toggle-read-only] edits on the page and
\\[save-buffer] saves through rhwp.  Keys, menus and the context menu come
from command-map/hwp.eld; `office-reader-hwp-mode-map' and
`office-reader-hwp-edit-map' hold user bindings that win over them."
  (setq-local office-reader-context-target-function #'office-reader-hwp--context-target
              office-reader-position-function #'office-reader-hwp--position
              office-reader-restore-position-function #'office-reader-hwp--restore-position)
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'hwp)))
    (office-reader-setup 'hwp
                         (make-composed-keymap office-reader-hwp-mode-map view)
                         (make-composed-keymap office-reader-hwp-edit-map edit))))

;; The format maps carry their own bindings; do not inherit `special-mode-map'.
(set-keymap-parent office-reader-mode-map nil)

(defun office-reader-hwp-download-module ()
  "Download the prebuilt HWP module."
  (interactive)
  (office-reader-download-module 'hwp))

(defun office-reader-hwp-build-module ()
  "Build the HWP module from source."
  (interactive)
  (office-reader-build-module 'hwp))

(defun office-reader-hwp-version ()
  "Show the package version and the HWP rendering backend."
  (interactive)
  (office-reader-require-module 'hwp)
  (message "office-reader %s (hwp backend: %s)" office-reader-version
           (office-reader-hwp-dyn-backend)))

;;;; Obsolete hwp-reader names


(dolist (pair '((hwp-reader-mode . office-reader-hwp-mode)
                (hwp-reader-download-module . office-reader-hwp-download-module)
                (hwp-reader-build . office-reader-hwp-build-module)
                (hwp-reader-version . office-reader-hwp-version)
                (hwp-reader-page-count . office-reader-page-count)
                (hwp-reader-current-page . office-reader-current-page)
                (hwp-reader-current-scale . office-reader-current-scale)
                (hwp-reader-current-rotation . office-reader-current-rotation)
                (hwp-reader-goto-page . office-reader-goto-page)
                (hwp-reader-next-page . office-reader-page-next)
                (hwp-reader-previous-page . office-reader-page-previous)
                (hwp-reader-first-page . office-reader-page-first)
                (hwp-reader-last-page . office-reader-page-last)
                (hwp-reader-scroll-down . office-reader-scroll-down)
                (hwp-reader-scroll-up . office-reader-scroll-up)
                (hwp-reader-scroll-right . office-reader-scroll-right)
                (hwp-reader-scroll-left . office-reader-scroll-left)
                (hwp-reader-set-scale . office-reader-set-scale)
                (hwp-reader-enlarge . office-reader-zoom-in-quick)
                (hwp-reader-shrink . office-reader-zoom-out-quick)
                (hwp-reader-reset-scale . office-reader-zoom-reset)
                (hwp-reader-fit-to-width . office-reader-fit-width)
                (hwp-reader-fit-to-height . office-reader-fit-height)
                (hwp-reader-fit-to-page . office-reader-fit-page)
                (hwp-reader-set-rotation . office-reader-set-rotation)
                (hwp-reader-rotate-clockwise . office-reader-rotate-cw)
                (hwp-reader-rotate-counter-clockwise . office-reader-rotate-ccw)
                (hwp-reader-set-view-mode . office-reader-set-view-mode)
                (hwp-reader-toggle-view-mode . office-reader-toggle-text-view)
                (hwp-reader-show-info . office-reader-document-info)
                (hwp-reader-dark-mode . office-reader-dark-mode)
                (hwp-reader-global-dark-mode . office-reader-global-dark-mode)
                (hwp-reader-presentation-mode . office-reader-presentation-mode)
                (hwp-reader-text-render . office-reader-text-render)
                (hwp-reader-text-toggle-scope . office-reader-text-view-scope)
                (hwp-reader-copy-page-text . office-reader-copy-page-text)
                (hwp-reader-outline-show . office-reader-outline)
                (hwp-reader-outline-mode . office-reader-outline-mode)
                (hwp-reader-outline-visit . office-reader-outline-visit)
                (hwp-reader-outline-visit-other-window . office-reader-outline-visit-other-window)
                (hwp-reader-imenu-create-index . office-reader-imenu-create-index)
                (hwp-reader-imenu-goto-function . office-reader-imenu-goto)
                (hwp-reader-occur . office-reader-occur)
                (hwp-reader-occur-mode . office-reader-occur-mode)
                (hwp-reader-occur-visit . office-reader-occur-visit)
                (hwp-reader-occur-visit-other-window . office-reader-occur-visit-other-window)
                (hwp-reader-search-next . office-reader-search-next)
                (hwp-reader-search-previous . office-reader-search-previous)
                (hwp-reader-bookmark-make-record . office-reader-bookmark-make-record)
                (hwp-reader-bookmark-jump . office-reader-bookmark-jump)
                (hwp-reader-saveplace-mode . office-reader-saveplace-mode)))
  (define-obsolete-function-alias (car pair) (cdr pair) "office-reader 0.1.0"))

(provide 'office-reader-hwp)

(require 'office-reader-hwp-props)
;;; office-reader-hwp.el ends here
