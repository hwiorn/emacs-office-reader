;;; office-reader-word.el --- Word (DOCX) view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-word-mode' shows Word documents (.docx, and .doc read-only)
;; with the wordcraft engine (module `office-reader-word-dyn') and edits them
;; on the page: the caret is placed by the engine's hit test, moves on the
;; engine's layout, typing goes to the engine with Office undo steps (a
;; boundary on a pause, around paste and other commands, and on caret moves;
;; wordcraft itself ends a step after a space), and only the pages the engine reports changed are drawn
;; again.  Command map ids run the engine command of the same id.

;;; Code:

(require 'json)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)
(require 'office-reader-word-dialogs)
(require 'office-reader-word-panes)
(require 'office-reader-word-markup)
(require 'office-reader-word-objects)
(require 'office-reader-word-results)

(declare-function office-reader-word-dyn-open "office-reader-word-dyn")
(declare-function office-reader-word-dyn-save-async "office-reader-word-dyn")
(declare-function office-reader-word-dyn-save-commit "office-reader-word-dyn")
(declare-function office-reader-word-dyn-page-count "office-reader-word-dyn")
(declare-function office-reader-word-dyn-page-size "office-reader-word-dyn")
(declare-function office-reader-word-dyn-render-page-view "office-reader-word-dyn")
(declare-function office-reader-word-dyn-text "office-reader-word-dyn")
(declare-function office-reader-word-dyn-outline "office-reader-word-dyn")
(declare-function office-reader-word-dyn-preedit "office-reader-word-dyn" (doc text))
(declare-function office-reader-word-dyn-take-ui-requests "office-reader-word-dyn")
(declare-function office-reader-word-dyn-revision "office-reader-word-dyn")
(declare-function office-reader-word-dyn-content-revision "office-reader-word-dyn")
(declare-function office-reader-word-dyn-object-at "office-reader-word-dyn")
(declare-function office-reader-word-dyn-selected-object "office-reader-word-dyn")
(declare-function office-reader-word-dyn-press-target "office-reader-word-dyn")
(declare-function office-reader-word-dyn-hit "office-reader-word-dyn")
(declare-function office-reader-word-dyn-caret-rect "office-reader-word-dyn")
(declare-function office-reader-word-dyn-selection-rects "office-reader-word-dyn")
(declare-function office-reader-word-dyn-set-selection "office-reader-word-dyn")
(declare-function office-reader-word-dyn-selection "office-reader-word-dyn")
(declare-function office-reader-word-dyn-move-caret "office-reader-word-dyn")
(declare-function office-reader-word-dyn-execute "office-reader-word-dyn")
(declare-function office-reader-word-dyn-insert-text "office-reader-word-dyn")
(declare-function office-reader-word-dyn-commands "office-reader-word-dyn")
(declare-function office-reader-word-dyn-undo "office-reader-word-dyn")
(declare-function office-reader-word-dyn-redo "office-reader-word-dyn")
(declare-function office-reader-word-dyn-undo-history "office-reader-word-dyn")
(declare-function office-reader-word-dyn-undo-boundary "office-reader-word-dyn")
(declare-function office-reader-word-dyn-changed-pages "office-reader-word-dyn")
(declare-function office-reader-word-dyn-modified-p "office-reader-word-dyn")
(declare-function office-reader-word-dyn-save "office-reader-word-dyn")

(defcustom office-reader-word-typing-pause 1.0
  "Seconds without typing after which typed text starts a new undo step."
  :type 'number :group 'office-reader)

(defvar office-reader-word--last-typing nil
  "Time of the last text typed into a Word document, or nil.")

(defvar-local office-reader-word--note-return nil
  "Body position the caret left when a command took it into a note, or nil.")

;;;; Engine calls

(defun office-reader-word--json (string)
  "Parse module JSON STRING into plists and lists."
  (json-parse-string string :object-type 'plist :array-type 'list
                     :null-object nil :false-object nil))

(defun office-reader-word--call (doc id &optional params)
  "Run engine command ID on DOC with PARAMS and parse the result.
PARAMS is a plist with vectors for arrays, or nil."
  (office-reader-word--json
   (office-reader-word-dyn-execute doc id (and params (json-serialize params)))))

(defun office-reader-word--in-table-p (pos)
  "Non-nil when position POS is inside a table cell."
  (>= (length (aref pos 1)) 4))

(defun office-reader-word--state (doc)
  "Edit-state plist of DOC for the core: caret, selection and history flags."
  (let* ((sel (office-reader-word-dyn-selection doc))
         (focus (cdr sel))
         (rect (office-reader-word-dyn-caret-rect doc focus))
         (history (office-reader-word--call doc "edit.undoHistory")))
    (list :caret (and rect (list :page (nth 0 rect) :x (nth 1 rect) :y (nth 2 rect)
                                 :height (nth 4 rect)
                                 :cellBounds (office-reader-word--in-table-p focus)))
          :collapsed (equal (car sel) focus)
          :canUndo (and (plist-get history :undo) t)
          :canRedo (and (plist-get history :redo) t))))

(defun office-reader-word--result (doc &rest extra)
  "Result plist after a change of DOC, EXTRA first.
It holds the changed pages, the page count and the edit state."
  (append extra
          (list :changedPages (office-reader-word-dyn-changed-pages doc)
                :pageCount (office-reader-word-dyn-page-count doc))
          (office-reader-word--state doc)))

(defun office-reader-word--rect-plist (rect)
  "Selection-shaped plist of engine RECT (PAGE X Y W H)."
  (pcase-let ((`(,page ,x ,y ,w ,h) rect))
    (list :page page :bounds (list :x x :y y :width w :height h))))

;;;; Document structure for the text view and search

(defun office-reader-word--blocks (doc)
  "Top-level blocks of DOC's body as the engine inspects them."
  (plist-get (office-reader-word--call doc "document.inspect") :blocks))

(defun office-reader-word--paragraphs (doc)
  "Paragraphs of DOC's body and table cells: list of (PATH . TEXT)."
  (cl-loop for block in (office-reader-word--blocks doc)
           for index = (plist-get block :index)
           append (if (equal (plist-get block :type) "table")
                      (cl-loop for row in (plist-get block :cells) for r from 0
                               append (cl-loop for cell in row for c from 0
                                               append (cl-loop for line in (split-string (or cell "") "\n")
                                                               for k from 0
                                                               collect (cons (vector index r c k) line))))
                    (list (cons (vector index) (or (plist-get block :text) ""))))))

(defun office-reader-word--block-html (block)
  "HTML of one inspected BLOCK."
  (let ((text (office-reader--xml-escape (or (plist-get block :text) ""))))
    (pcase (plist-get block :type)
      ("table"
       (concat "<table border=\"1\">"
               (mapconcat (lambda (row)
                            (concat "<tr>"
                                    (mapconcat (lambda (cell)
                                                 (format "<td>%s</td>"
                                                         (office-reader--xml-escape (or cell ""))))
                                               row "")
                                    "</tr>"))
                          (plist-get block :cells) "")
               "</table>"))
      (_ (let ((style (or (plist-get block :style) "")))
           (cond ((string-match "\\`Heading\\([1-6]\\)\\'" style)
                  (format "<h%s>%s</h%s>" (match-string 1 style) text (match-string 1 style)))
                 ((equal style "Title") (format "<h1>%s</h1>" text))
                 ((equal style "Subtitle") (format "<h2>%s</h2>" text))
                 (t (format "<p>%s</p>" text))))))))

(defun office-reader-word--page-blocks (doc)
  "Blocks of DOC grouped by the page they start on: a vector of lists."
  (let* ((pages (plist-get (office-reader-word--call doc "document.layout") :pages))
         (firsts (mapcar (lambda (p) (plist-get p :firstBlock)) pages))
         (groups (make-vector (max 1 (length pages)) nil)))
    (dolist (block (office-reader-word--blocks doc))
      (let ((index (plist-get block :index))
            (page 0))
        (cl-loop for first in firsts for i from 0
                 when (and first (<= first index)) do (setq page i))
        (push block (aref groups page))))
    (cl-map 'vector #'nreverse groups)))

(defun office-reader-word--html (body)
  "An HTML document around BODY that libxml reads as UTF-8."
  (concat "<html><head><meta charset=\"utf-8\"></head><body>\n" body "\n</body></html>"))

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql word)) file _password)
  (office-reader-word-dyn-open (expand-file-name file)))
(cl-defmethod office-reader-backend-page-count ((_ (eql word)) doc)
  (office-reader-word-dyn-page-count doc))
(cl-defmethod office-reader-backend-page-size ((_ (eql word)) doc page)
  (office-reader-word-dyn-page-size doc page))
(cl-defmethod office-reader-backend-render-page ((_ (eql word)) doc page scale rotation invert)
  (cons 'png (office-reader-word-dyn-render-page-view
              doc page (max 1 (round (* scale (car (office-reader-word-dyn-page-size doc page)))))
              rotation invert)))
(cl-defmethod office-reader-backend-page-html ((_ (eql word)) doc page)
  (office-reader-word--html
   (mapconcat #'office-reader-word--block-html
              (aref (office-reader-word--page-blocks doc) page) "\n")))
(cl-defmethod office-reader-backend-document-html ((_ (eql word)) doc)
  (let* ((groups (office-reader-word--page-blocks doc))
         (count (length groups)))
    (office-reader-word--html
     (mapconcat (lambda (page)
                  (format "<h2>Page %d / %d</h2>\n%s" (1+ page) count
                          (mapconcat #'office-reader-word--block-html (aref groups page) "\n")))
                (number-sequence 0 (1- count)) "\n"))))
(cl-defmethod office-reader-backend-text ((_ (eql word)) doc)
  (office-reader-word-dyn-text doc))
(cl-defmethod office-reader-backend-outline ((_ (eql word)) doc)
  (mapcar (pcase-lambda (`(,level ,title ,_pos ,page)) (list level title page))
          (office-reader-word-dyn-outline doc)))
(cl-defmethod office-reader-backend-search ((_ (eql word)) doc query case-sensitive limit)
  (let ((case-fold-search (not case-sensitive))
        (hits nil))
    (cl-loop for (path . text) in (office-reader-word--paragraphs doc)
             while (< (length hits) limit)
             do (let ((start 0))
                  (while (and (< (length hits) limit)
                              (string-match (regexp-quote query) text start))
                    (let* ((from (vector nil path (match-beginning 0)))
                           (to (vector nil path (match-end 0)))
                           (rects (office-reader-word-dyn-selection-rects doc from to)))
                      (setq start (max (1+ (match-beginning 0)) (match-end 0)))
                      (when rects
                        (push (list (car (car rects)) (match-string 0 text) text
                                    (mapcar #'office-reader-word--rect-plist rects)
                                    (cons from to))
                              hits))))))
    (nreverse hits)))
(cl-defmethod office-reader-backend-info ((_ (eql word)) doc)
  (let ((props (office-reader-word--call doc "file.properties"))
        (count (office-reader-word--call doc "review.wordCount")))
    (concat
     (cl-loop for (key value) on (append props count) by #'cddr
              unless (or (null value) (equal value "") (equal value '()))
              concat (format "%-16s %s\n" (substring (symbol-name key) 1)
                             (if (stringp value) value (format "%S" value)))))))
(cl-defmethod office-reader-backend-editable-p ((_ (eql word)) _doc)
  (string-match-p "\\.docx\\'" (downcase (or buffer-file-name ""))))
(cl-defmethod office-reader-backend-state ((_ (eql word)) doc)
  (office-reader-word--state doc))

(cl-defmethod office-reader-backend-preedit-layout ((_ (eql word)) doc text)
  (when-let* ((json (office-reader-word-dyn-preedit doc text)))
    (let ((layout (json-parse-string json :object-type 'plist :array-type 'array)))
      (list :page (plist-get layout :page) :x (plist-get layout :x)
            :baseline (plist-get layout :baseline) :size (plist-get layout :size)
            :family (plist-get layout :family) :weight (plist-get layout :weight)
            :italic (eq (plist-get layout :italic) t)
            :advances (plist-get layout :advances)))))

(cl-defmethod office-reader-backend-hit-test ((_ (eql word)) doc page x y extend)
  (when-let* ((pos (office-reader-word-dyn-hit doc page (float x) (float y)
                                               (round (car (office-reader-word-dyn-page-size doc page))))))
    (office-reader-word-dyn-set-selection
     doc (if extend (car (office-reader-word-dyn-selection doc)) pos) pos))
  (office-reader-word--state doc))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql word)) doc)
  (let ((sel (office-reader-word-dyn-selection doc)))
    (mapcar #'office-reader-word--rect-plist
            (office-reader-word-dyn-selection-rects doc (car sel) (cdr sel)))))

(cl-defmethod office-reader-backend-insert-text ((_ (eql word)) doc text)
  (let ((now (float-time)))
    ;; Office steps: wordcraft starts one after a space; a pause starts one too.
    (when (and office-reader-word--last-typing
               (> (- now office-reader-word--last-typing) office-reader-word-typing-pause))
      (office-reader-word-dyn-undo-boundary doc))
    (office-reader-word-dyn-insert-text doc text)
    (setq office-reader-word--last-typing now)
    (office-reader-word--result doc)))

(defun office-reader-word--move (doc direction unit extend)
  "Move DOC's caret towards DIRECTION by UNIT on the layout; EXTEND the selection."
  (office-reader-word-dyn-undo-boundary doc)
  (office-reader-word-dyn-move-caret doc direction unit extend)
  (office-reader-word--state doc))

(defconst office-reader-word--motions
  '(("moveRight" right char) ("moveLeft" left char) ("moveDown" down line) ("moveUp" up line)
    ("wordForward" right word) ("wordBackward" left word) ("wordEnd" right word)
    ("lineStart" left line) ("lineEnd" right line)
    ("paragraphForward" right paragraph) ("paragraphBackward" left paragraph)
    ("pageDown" down page) ("pageUp" up page)
    ("documentStart" left document) ("documentEnd" right document))
  "Core caret commands as (COMMAND DIRECTION UNIT) of the engine's layout motion.")

(defconst office-reader-word--edit-commands
  '(("selectWord" . "select.word") ("selectParagraph" . "select.paragraph")
    ("splitParagraph" . "text.newParagraph") ("deleteBackward" . "text.backspace")
    ("deleteForward" . "text.delete") ("selectAll" . "select.all"))
  "Core edit commands and the engine commands that do them.")

(cl-defmethod office-reader-backend-edit-command ((_ (eql word)) doc command)
  (let ((name (plist-get command :command)))
    (pcase name
      ((pred (lambda (n) (assoc n office-reader-word--motions)))
       (pcase-let ((`(,_ ,direction ,unit) (assoc name office-reader-word--motions)))
         (office-reader-word--move doc direction unit (eq (plist-get command :extendSelection) t))))
      ("collapse"
       (let ((focus (cdr (office-reader-word-dyn-selection doc))))
         (office-reader-word-dyn-set-selection doc focus focus)
         (office-reader-word--state doc)))
      ("navigateTableCell"
       (office-reader-backend-execute 'word doc (if (equal (plist-get command :direction) "previous")
                                                    "text.backTab" "text.tab")
                                      nil))
      (_ (office-reader-backend-execute
          'word doc (or (cdr (assoc name office-reader-word--edit-commands))
                        (user-error "office-reader: word has no caret command %s" name))
          nil)))))

(cl-defmethod office-reader-backend-execute ((_ (eql word)) doc id params)
  (office-reader-word-dyn-undo-boundary doc)
  (let* ((before (cdr (office-reader-word-dyn-selection doc)))
         (result (office-reader-word--call doc id params))
         (story (aref (cdr (office-reader-word-dyn-selection doc)) 0)))
    (office-reader-word-dyn-undo-boundary doc)
    (when (and story (not (aref before 0))
               (not (office-reader-word--header-footer-story-p doc story)))
      (setq office-reader-word--note-return before))
    (apply #'office-reader-word--result doc :result result
           (and (member id '("edit.copy" "edit.cut")) (list :text (plist-get result :text))))))
(cl-defmethod office-reader-backend-ui-requests ((_ (eql word)) doc)
  (mapcar (lambda (request)
            (if (plist-member request :open)
                (list :kind "dialog" :id (plist-get request :open)
                      :params (cl-loop for (key value) on request by #'cddr
                                       unless (eq key :open) append (list key value)))
              (cl-list* :kind (substring (symbol-name (car request)) 1) request)))
          (office-reader-word--json (office-reader-word-dyn-take-ui-requests doc))))
(cl-defmethod office-reader-backend-toggle-source ((_ (eql word)) doc)
  (office-reader-word--call doc "format.state"))
(cl-defmethod office-reader-backend-status ((_ (eql word)) doc)
  (let ((count (plist-get (office-reader-word--call doc "review.wordCount") :words))
        (lang (plist-get (office-reader-word--call doc "format.state") :lang)))
    (format "%d words%s%s" count (if lang (concat " " lang) "")
            (or (office-reader-word-results-merge-status) ""))))
(cl-defmethod office-reader-backend-undo ((_ (eql word)) doc)
  (office-reader-word-dyn-undo doc)
  (office-reader-word--result doc))
(cl-defmethod office-reader-backend-redo ((_ (eql word)) doc)
  (office-reader-word-dyn-redo doc)
  (office-reader-word--result doc))
(cl-defmethod office-reader-backend-undo-history ((_ (eql word)) doc)
  (office-reader-word-dyn-undo-history doc))
(cl-defmethod office-reader-backend-modified-p ((_ (eql word)) doc)
  (office-reader-word-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql word)) doc file _save-format)
  (office-reader-word-dyn-save doc (expand-file-name file)))
(cl-defmethod office-reader-backend-async-save-p ((_ (eql word)) file)
  (member (downcase (or (file-name-extension file) ""))
          '("docx" "docm" "dotx" "dotm" "odt" "ott" "rtf")))
(cl-defmethod office-reader-backend-save-async ((_ (eql word)) doc file _save-format)
  (when-let* ((id (office-reader-word-dyn-save-async doc (expand-file-name file))))
    (cons id (lambda () (office-reader-word-dyn-save-commit doc id)))))

;;;; Caret, clipboard and search commands

(defmacro office-reader-word--define-carets (&rest specs)
  "Define caret commands from SPECS (NAME DIRECTION UNIT DOC)."
  `(progn
     ,@(cl-loop for (name direction unit doc) in specs
                collect `(defun ,(intern (format "office-reader-word-caret-%s" name)) ()
                           ,(format "Move the caret %s on the page layout.
With Shift (or an active mark) extend the selection." doc)
                           (interactive)
                           (office-reader--require-editing)
                           (office-reader--apply-result
                            (office-reader-word--move office-reader--doc ',direction ',unit
                                                      (or this-command-keys-shift-translated
                                                          office-reader--mark-active)))))))

(office-reader-word--define-carets
 (left left char "one character left")
 (right right char "one character right")
 (up up line "one line up")
 (down down line "one line down")
 (word-left left word "to the previous word")
 (word-right right word "to the next word")
 (home left line "to the start of the line")
 (end right line "to the end of the line")
 (para-up left paragraph "to the start of the paragraph")
 (para-down right paragraph "to the end of the paragraph")
 (doc-start left document "to the start of the document")
 (doc-end right document "to the end of the document")
 (page-up up page "one screen up")
 (page-down down page "one screen down"))

(defun office-reader-word-yank ()
  "Paste the latest kill at the caret."
  (interactive)
  (office-reader--require-editing)
  (office-reader-execute "edit.paste" (list :text (current-kill 0))))

(defun office-reader-word-kill-line ()
  "Cut from the caret to the end of the line; at the end, the line break."
  (interactive)
  (office-reader--require-editing)
  (let* ((doc office-reader--doc)
         (start (cdr (office-reader-word-dyn-selection doc))))
    (office-reader-word-dyn-set-selection doc start start)
    (office-reader-word-dyn-move-caret doc 'right 'line t)
    (when (equal (cdr (office-reader-word-dyn-selection doc)) start)
      (office-reader-word-dyn-move-caret doc 'right 'char t))
    (when (equal (cdr (office-reader-word-dyn-selection doc)) start)
      (user-error "End of document"))
    (office-reader-execute "edit.cut")))

(defvar office-reader-word--last-query nil "Last text searched in a Word document.")

(defun office-reader-word--select-hit ()
  "In edit mode, select the current search match in the engine."
  (when (office-reader-editing-p)
    (pcase-let ((`(,from . ,to) (nth 4 (nth office-reader-search--index office-reader-search--hits))))
      (office-reader-word-dyn-set-selection office-reader--doc from to)
      (office-reader--apply-result (office-reader-word--state office-reader--doc)))))

(defun office-reader-word-find (query)
  "Find QUERY: highlight every match and go to the next one.
In edit mode the match is selected."
  (interactive (list (read-string "Find: " nil nil office-reader-word--last-query)))
  (office-reader--require-doc)
  (when (string-empty-p query)
    (user-error "Empty search query"))
  (let* ((hits (office-reader-backend-search 'word office-reader--doc query nil
                                             office-reader-search-limit))
         (page (office-reader-current-page)))
    (unless hits
      (user-error "No match for \"%s\"" query))
    (setq office-reader-word--last-query query
          office-reader-search--hits hits
          office-reader-search--index (1- (or (cl-position-if (lambda (h) (>= (car h) page)) hits) 0))
          office-reader--highlight-rects (cl-loop for hit in hits append (nth 3 hit)))
    (office-reader-search-next)
    (office-reader-word--select-hit)))

(defun office-reader-word-find-next ()
  "Go to the next match of the last search."
  (interactive)
  (if office-reader-search--hits
      (progn (office-reader-search-next) (office-reader-word--select-hit))
    (call-interactively #'office-reader-word-find)))

(defun office-reader-word-find-previous ()
  "Go to the previous match of the last search."
  (interactive)
  (if office-reader-search--hits
      (progn (office-reader-search-previous) (office-reader-word--select-hit))
    (call-interactively #'office-reader-word-find)))

;;;; Objects at a position

(defun office-reader-word--paragraph (doc pos)
  "Engine details of the paragraph holding position POS of DOC."
  (office-reader-word--call doc "document.paragraph"
                            (append (list :path (aref pos 1))
                                    (and (aref pos 0) (list :story (list :part (aref pos 0)))))))

(defun office-reader-word--link-at (doc pos)
  "Hyperlink target at position POS of DOC, or nil."
  (let ((off (aref pos 2))
        (start 0))
    (cl-loop for run in (plist-get (plist-get (office-reader-word--paragraph doc pos) :paragraph) :runs)
             for len = (plist-get run :len)
             for link = (plist-get (plist-get run :props) :link)
             when (and link (or (and (<= start off) (< off (+ start len)))
                                (and (> off 0) (<= start (1- off)) (< (1- off) (+ start len)))))
             return link
             do (setq start (+ start len)))))

(defun office-reader-word--header-footer-story-p (doc story)
  "Non-nil when STORY of DOC is a header or footer."
  (cl-some (lambda (page) (memql story (list (plist-get page :header) (plist-get page :footer))))
           (plist-get (office-reader-word--call doc "document.layout") :pages)))

(defun office-reader-word--targets-at (doc pos)
  "Context targets of position POS of DOC, nearest first."
  (let ((story (aref pos 0))
        (targets nil))
    (when (office-reader-word--link-at doc pos) (push 'hyperlink targets))
    (when (office-reader-word--in-table-p pos) (setq targets (append '(cell-block table-cell table) targets)))
    (when story
      (setq targets (append (if (office-reader-word--header-footer-story-p doc story)
                                '(header-footer)
                              '(endnote footnote))
                            targets)))
    (when (plist-get (plist-get (office-reader-word--paragraph doc pos) :resolved) :numbering)
      (push 'list-item targets))
    (delete-dups (append (office-reader-word-objects-targets doc pos)
                         (nreverse targets) '(text paragraph)))))

(defun office-reader-word-context-targets (page x y)
  "Context targets at X Y of PAGE, nearest first.
In edit mode a click outside the selection moves the caret there first, or
selects the picture, shape or text box it is on."
  (let* ((doc office-reader--doc)
         (object (office-reader-word-dyn-object-at doc page (float x) (float y)))
         (pos (office-reader-word-dyn-hit doc page (float x) (float y)
                                          (round (car (office-reader-word-dyn-page-size doc page)))))
         (inside (and (not object) (office-reader-editing-p)
                      (not (plist-get (office-reader-word--state doc) :collapsed))
                      (cl-some (lambda (r) (and (= (nth 0 r) page)
                                                (<= (nth 1 r) x (+ (nth 1 r) (nth 3 r)))
                                                (<= (nth 2 r) y (+ (nth 2 r) (nth 4 r)))))
                               (let ((sel (office-reader-word-dyn-selection doc)))
                                 (office-reader-word-dyn-selection-rects doc (car sel) (cdr sel)))))))
    (cond
     (object
      (when (office-reader-editing-p) (office-reader-word-objects-select object))
      (append (office-reader-word-objects-object-targets object)
              (office-reader-word--targets-at doc (plist-get object :pos))))
     (t
      (when (and pos (office-reader-editing-p) (not inside))
        (office-reader-word-dyn-set-selection doc pos pos)
        (office-reader--apply-result (office-reader-word--state doc)))
      (append (and inside '(selection))
              (and pos (office-reader-word--targets-at
                        doc (if inside (cdr (office-reader-word-dyn-selection doc)) pos))))))))

(defun office-reader-word-context-entries (targets)
  "Command entries offered for TARGETS in this buffer state, without duplicates."
  (let ((seen (make-hash-table :test #'equal)))
    (cl-loop for target in targets
             append (cl-loop for entry in (office-reader-commands-context-entries 'word target)
                             unless (gethash (plist-get entry :id) seen)
                             do (puthash (plist-get entry :id) t seen)
                             and collect entry))))

(defun office-reader-word-context-menu (&optional event)
  "Pop up the commands for the text, table, link or note under EVENT."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader--require-doc)
  (let* ((xy (and event (office-reader--event-page-coords event)))
         (targets (cond (xy (office-reader-word-context-targets (office-reader-current-page)
                                                                (car xy) (cdr xy)))
                        ((and (office-reader-editing-p)
                              (not (plist-get (office-reader-word--state office-reader--doc) :collapsed)))
                         (cons 'selection (office-reader-word--targets-at
                                           office-reader--doc
                                           (cdr (office-reader-word-dyn-selection office-reader--doc)))))
                        ((office-reader-editing-p)
                         (office-reader-word--targets-at
                          office-reader--doc (cdr (office-reader-word-dyn-selection office-reader--doc))))
                        (t '(page-thumbnail)))))
    (popup-menu (easy-menu-create-menu
                 (symbol-name (car targets))
                 (mapcar #'office-reader-commands--menu-item
                         (office-reader-word-context-entries targets)))
                event)))

;;;; Commands of the ui ids

(defun office-reader-word-page-prev (&optional n)
  "Go back N pages."
  (interactive "p")
  (office-reader-page-previous n))

(defun office-reader-word-page-goto (page)
  "Go to 1-based PAGE."
  (interactive "nGo to page: ")
  (office-reader-goto-page page))

(defun office-reader-word-zoom-in ()
  "Zoom in."
  (interactive)
  (office-reader-zoom-in-quick))

(defun office-reader-word-zoom-out ()
  "Zoom out."
  (interactive)
  (office-reader-zoom-out-quick))

(defun office-reader-word-zoom-fit-width ()
  "Fit the page width to the window."
  (interactive)
  (office-reader-fit-width))

(defun office-reader-word-zoom-fit-page ()
  "Fit one whole page in the window."
  (interactive)
  (office-reader-fit-page))

(defun office-reader-word--caret-link ()
  "Hyperlink target at the caret; signal when there is none."
  (or (office-reader-word--link-at office-reader--doc
                                   (cdr (office-reader-word-dyn-selection office-reader--doc)))
      (user-error "No hyperlink at the caret")))

(defun office-reader-word-follow-link ()
  "Open the hyperlink at the caret."
  (interactive)
  (office-reader--require-doc)
  (browse-url (office-reader-word--caret-link)))

(defun office-reader-word-copy-link ()
  "Copy the target of the hyperlink at the caret."
  (interactive)
  (office-reader--require-doc)
  (let ((link (office-reader-word--caret-link)))
    (kill-new link)
    (message "Copied %s" link)))

(defun office-reader-word-go-to-note ()
  "Go between a footnote or endnote and the text.
In a note, return to the text where the caret entered it; in the text, go
to the next note reference.  In view mode, list the notes."
  (interactive)
  (office-reader--require-doc)
  (let ((story (aref (cdr (office-reader-word-dyn-selection office-reader--doc)) 0)))
    (cond ((not (office-reader-editing-p))
           (let ((notes (office-reader-word--call office-reader--doc "references.notes")))
             (unless notes
               (user-error "This document has no footnotes or endnotes"))
             (with-help-window "*Word notes*"
               (dolist (note notes)
                 (princ (format "%s %s:%s\n" (plist-get note :kind) (plist-get note :id)
                                (plist-get note :text)))))))
          ((and story (not (office-reader-word--header-footer-story-p office-reader--doc story)))
           (if office-reader-word--note-return
               (progn (office-reader-word-dyn-set-selection office-reader--doc
                                                            office-reader-word--note-return
                                                            office-reader-word--note-return)
                      (setq office-reader-word--note-return nil)
                      (office-reader--apply-result (office-reader-word--state office-reader--doc)))
             (office-reader-execute "edit.goBack")))
          (t (office-reader-execute "references.nextFootnote")))))

(defun office-reader-word-edit-header-footer ()
  "Put the caret in the header of the page shown, creating it when missing."
  (interactive)
  (office-reader--require-editing)
  (office-reader-execute "insert.editHeader" (list :page (office-reader-current-page))))

;;;; Command ids

(setf (alist-get 'word office-reader-engine-overrides)
      '(("caret.left" . office-reader-word-caret-left)
        ("caret.right" . office-reader-word-caret-right)
        ("caret.up" . office-reader-word-caret-up)
        ("caret.down" . office-reader-word-caret-down)
        ("caret.wordLeft" . office-reader-word-caret-word-left)
        ("caret.wordRight" . office-reader-word-caret-word-right)
        ("caret.home" . office-reader-word-caret-home)
        ("caret.end" . office-reader-word-caret-end)
        ("caret.paraUp" . office-reader-word-caret-para-up)
        ("caret.paraDown" . office-reader-word-caret-para-down)
        ("caret.docStart" . office-reader-word-caret-doc-start)
        ("caret.docEnd" . office-reader-word-caret-doc-end)
        ("caret.pageUp" . office-reader-word-caret-page-up)
        ("caret.pageDown" . office-reader-word-caret-page-down)
        ("edit.undo" . office-reader-undo)
        ("edit.redo" . office-reader-redo)
        ("edit.paste" . office-reader-word-yank)
        ("edit.find" . office-reader-word-find)
        ("edit.findNext" . office-reader-word-find-next)
        ("edit.findPrevious" . office-reader-word-find-previous)
        ("file.save" . office-reader-save)
        ("file.saveAs" . office-reader-write-file)
        ("file.info" . office-reader-document-info)
        ("view.darkMode" . office-reader-dark-mode)
        ("view.commentsPane" . office-reader-word-comments-pane)
        ("review.comments" . office-reader-word-comments-pane)
        ("review.issues" . office-reader-word-issues-pane)
        ("review.changes" . office-reader-word-changes-pane)
        ("view.stylesPane" . office-reader-word-styles-pane)
        ("styles.pane" . office-reader-word-styles-pane)
        ("view.navigationPane" . office-reader-word-navigation-pane)
        ("mailings.finish" . office-reader-word-mailings-finish)))

;;;; Remembered caret

(defun office-reader-word--position ()
  "The caret as a plist (story, path and offset) for bookmarks and remembered places."
  (when office-reader--doc
    (let ((focus (cdr (office-reader-word-dyn-selection office-reader--doc))))
      (list :story (aref focus 0) :path (aref focus 1) :off (aref focus 2)))))

(defun office-reader-word--restore-position (position)
  "Put the caret where POSITION, from `office-reader-word--position', says."
  (let ((pos (vector (plist-get position :story) (plist-get position :path)
                     (plist-get position :off))))
    (condition-case err
        (office-reader-word-dyn-set-selection office-reader--doc pos pos)
      (rust-error (message "office-reader: the remembered caret no longer fits the document: %s"
                           (error-message-string err))))))

;;;; Mode

(defvar-keymap office-reader-word-mode-map
  :doc "User bindings for Word view mode; they take precedence over generated keys."
  "<down-mouse-3>" #'office-reader-word-context-menu
  "<mouse-3>" #'ignore)

(defvar-keymap office-reader-word-edit-map
  :doc "User bindings for Word edit mode; they take precedence over generated keys."
  :parent office-reader-word-mode-map
  "<remap> <yank>" #'office-reader-word-yank
  "<down-mouse-1>" #'office-reader-word-mouse-down)

;;;###autoload
(define-derived-mode office-reader-word-mode office-reader-mode "Word"
  "Major mode for Word documents (.docx; .doc read-only).
Opens read-only; \\[office-reader-toggle-read-only] edits on the page and
\\[save-buffer] saves through wordcraft.  Keys, menus and the context menu
come from command-map/word.eld; `office-reader-word-mode-map' and
`office-reader-word-edit-map' hold user bindings that win over them."
  ;; A Word file visits as binary, leaving a unibyte buffer; the text view needs a
  ;; multibyte one.
  (set-buffer-multibyte t)
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'word)))
    (office-reader-setup 'word
                         (make-composed-keymap office-reader-word-mode-map view)
                         (make-composed-keymap office-reader-word-edit-map edit)))
  (office-reader-setup-input-method)
  (add-hook 'office-reader-page-decoration-functions #'office-reader-word-markup-decorations nil t)
  (add-hook 'office-reader-page-decoration-functions #'office-reader-word-objects-decorations nil t)
  (setq-local office-reader-position-function #'office-reader-word--position
              office-reader-restore-position-function #'office-reader-word--restore-position))

(defun office-reader-word-download-module ()
  "Download the prebuilt Word module."
  (interactive)
  (office-reader-download-module 'word))

(defun office-reader-word-build-module ()
  "Build the Word module from source."
  (interactive)
  (office-reader-build-module 'word))

(provide 'office-reader-word)
;;; office-reader-word.el ends here
