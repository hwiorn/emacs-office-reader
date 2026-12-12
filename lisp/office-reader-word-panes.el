;;; office-reader-word-panes.el --- Side panes of Word documents  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Panes are lists in a side window beside the page: comments, spelling and
;; grammar issues, styles, navigation (headings, pages, search results) and
;; the properties of the selection.  Each one is a `tabulated-list-mode'
;; buffer that belongs to a document buffer, refreshes after the document or
;; the selection changed, and acts on the document through engine commands, so
;; every change is one undo step.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'office-reader-core)
(require 'office-reader-dialog)
(require 'office-reader-params)

(declare-function office-reader-word--call "office-reader-word")
(declare-function office-reader-word--state "office-reader-word")
(declare-function office-reader-word--paragraph "office-reader-word")
(declare-function office-reader-word-dyn-selected-object "office-reader-word-dyn")
(declare-function office-reader-word-dyn-content-revision "office-reader-word-dyn")
(declare-function office-reader-word-dyn-revision "office-reader-word-dyn")
(declare-function office-reader-word-dyn-set-selection "office-reader-word-dyn")
(declare-function office-reader-word-dyn-selection "office-reader-word-dyn")
(declare-function office-reader-word-dyn-caret-rect "office-reader-word-dyn")
(declare-function office-reader-word-dyn-outline "office-reader-word-dyn")
(defvar office-reader-search--hits)
(defvar office-reader-search--index)

(defgroup office-reader-word-pane nil "Side panes of Word documents."
  :group 'office-reader :prefix "office-reader-word-pane-")

(defcustom office-reader-word-pane-side 'right
  "Side of the frame the Word panes open on."
  :type '(choice (const left) (const right)) :group 'office-reader-word-pane)

(defcustom office-reader-word-pane-width 44
  "Width of a Word pane in columns."
  :type 'natnum :group 'office-reader-word-pane)

(defcustom office-reader-word-pane-delay 0.2
  "Seconds of idle time after which open panes catch up with the document."
  :type 'number :group 'office-reader-word-pane)

(defvar-local office-reader-word-pane--source nil "The document buffer a pane shows.")
(defvar-local office-reader-word-pane--kind nil "Symbol naming the kind of pane.")
(defvar-local office-reader-word-pane--revision nil "Document revision the pane shows.")
(defvar-local office-reader-word-pane--rows nil "Alist of entry id to its data, for the actions.")
(defvar-local office-reader-word-pane--panes nil "In a document buffer: its open pane buffers.")
(defvar-local office-reader-word-pane--timer nil "Idle timer that refreshes the panes.")

(defconst office-reader-word-pane-kinds
  '((comments :title "Comments" :revision content)
    (issues :title "Spelling" :revision content)
    (styles :title "Styles" :revision content)
    (navigation :title "Navigation" :revision content)
    (changes :title "Reviewing" :revision content)
    (properties :title "Properties" :revision selection))
  "Pane kinds: a title and which document revision makes a pane stale.")

;;;; Positions and the document

(defun office-reader-word--pos-vector (pos)
  "Position vector [STORY PATH CHAR] of the engine's JSON position plist POS."
  (let ((story (plist-get pos :story)))
    (vector (and (consp story) (plist-get story :part))
            (vconcat (plist-get pos :path))
            (plist-get pos :off))))

(defun office-reader-word-goto-range (from &optional to)
  "Select the range FROM to TO (position vectors) and show it.
The caret goes to FROM alone when TO is nil."
  (let* ((doc office-reader--doc)
         (rect (office-reader-word-dyn-caret-rect doc from)))
    (office-reader-word-dyn-set-selection doc from (or to from))
    (if (office-reader-editing-p)
        (office-reader--apply-result (office-reader-word--state doc))
      (when rect (office-reader-goto-page (1+ (car rect)))))))

(defun office-reader-word-pane--source ()
  "The live document buffer of the current pane, or an error."
  (if (buffer-live-p office-reader-word-pane--source)
      office-reader-word-pane--source
    (user-error "The document of this pane is gone")))

(defun office-reader-word-pane--in-source (fn)
  "Call FN in the document buffer of the current pane."
  (with-current-buffer (office-reader-word-pane--source) (funcall fn)))

(defun office-reader-word-pane--run (id &optional params)
  "Run engine command ID with PARAMS in the document buffer, which must be editable."
  (office-reader-word-pane--in-source
   (lambda ()
     (office-reader--require-editing)
     (office-reader-execute id params))))

(defun office-reader-word-pane--focus-source ()
  "Select the window showing the document, if any."
  (when-let* ((win (get-buffer-window (office-reader-word-pane--source) t)))
    (select-window win)))

(defun office-reader-word-pane--entry-id ()
  "The id of the entry at point."
  (or (tabulated-list-get-id) (user-error "No entry here")))

(defun office-reader-word-pane--row (&optional id)
  "The data of the entry ID, or of the one at point."
  (cdr (assoc (or id (office-reader-word-pane--entry-id)) office-reader-word-pane--rows)))

;;;; Pane buffers

(defvar-keymap office-reader-word-pane-mode-map
  :doc "Keys every Word pane has."
  :parent tabulated-list-mode-map
  "g" #'office-reader-word-pane-refresh
  "q" #'quit-window)

(define-derived-mode office-reader-word-pane-mode tabulated-list-mode "Word-Pane"
  "Base mode of the Word side panes."
  (setq tabulated-list-padding 1))

(defun office-reader-word-pane--live ()
  "The open pane buffers of the current document buffer."
  (setq office-reader-word-pane--panes
        (cl-remove-if-not #'buffer-live-p office-reader-word-pane--panes)))

(defun office-reader-word-pane--find (kind)
  "The pane buffer of KIND of the current document buffer, or nil."
  (cl-find kind (office-reader-word-pane--live)
           :key (lambda (buf) (buffer-local-value 'office-reader-word-pane--kind buf))))

(defun office-reader-word-pane--revision (kind)
  "The document revision that decides when a pane of KIND is stale."
  (let ((doc office-reader--doc))
    (pcase (plist-get (alist-get kind office-reader-word-pane-kinds) :revision)
      ('selection (office-reader-word-dyn-revision doc))
      (_ (office-reader-word-dyn-content-revision doc)))))

(defun office-reader-word-pane-refresh (&optional force)
  "Redraw the current pane when the document changed since, or when FORCE."
  (interactive '(t))
  (when (buffer-live-p office-reader-word-pane--source)
    (let* ((kind office-reader-word-pane--kind)
           (revision (with-current-buffer office-reader-word-pane--source
                       (office-reader-word-pane--revision kind))))
      (when (or force (not (equal revision office-reader-word-pane--revision)))
        (setq office-reader-word-pane--revision revision)
        (let ((inhibit-read-only t))
          (pcase-let ((`(,format ,rows ,data)
                       (let ((pane (current-buffer)))
                         (with-current-buffer office-reader-word-pane--source
                           (funcall (intern (format "office-reader-word-pane--%s-rows" kind)) pane)))))
            (setq tabulated-list-format format
                  tabulated-list-entries rows
                  office-reader-word-pane--rows data
                  ;; The queries that built the rows count too: they changed nothing.
                  office-reader-word-pane--revision
                  (with-current-buffer office-reader-word-pane--source
                    (office-reader-word-pane--revision kind)))
            (tabulated-list-init-header)
            (tabulated-list-print t)))))))

(defun office-reader-word-pane--run-timer (source)
  "Refresh the panes of SOURCE, the timer's work."
  (when (buffer-live-p source)
    (with-current-buffer source
      (setq office-reader-word-pane--timer nil)
      (dolist (pane (office-reader-word-pane--live))
        (with-current-buffer pane (office-reader-word-pane-refresh))))))

(defun office-reader-word-pane--schedule ()
  "After a command in a document buffer: refresh its panes once Emacs is idle."
  (when (and (office-reader-word-pane--live) (not office-reader-word-pane--timer))
    (setq office-reader-word-pane--timer
          (run-with-idle-timer office-reader-word-pane-delay nil
                               #'office-reader-word-pane--run-timer (current-buffer)))))

(defun office-reader-word-pane-open (kind)
  "Show the pane of KIND beside the current document and return its buffer."
  (office-reader--require-doc)
  (let* ((source (current-buffer))
         (buf (or (office-reader-word-pane--find kind)
                  (generate-new-buffer
                   (format "*Word %s: %s*"
                           (plist-get (alist-get kind office-reader-word-pane-kinds) :title)
                           (buffer-name source))))))
    (with-current-buffer buf
      (unless (eq major-mode (intern (format "office-reader-word-%s-mode" kind)))
        (funcall (intern (format "office-reader-word-%s-mode" kind)))
        (setq office-reader-word-pane--source source
              office-reader-word-pane--kind kind))
      (office-reader-word-pane-refresh t))
    (cl-pushnew buf office-reader-word-pane--panes)
    (add-hook 'post-command-hook #'office-reader-word-pane--schedule nil t)
    (display-buffer-in-side-window
     buf `((side . ,office-reader-word-pane-side) (slot . 1)
           (window-width . ,office-reader-word-pane-width)
           (preserve-size . (t . nil))))
    buf))

(defun office-reader-word-pane-toggle (kind)
  "Close the pane of KIND when it shows, else open it."
  (if-let* ((buf (office-reader-word-pane--find kind))
            (win (get-buffer-window buf)))
      (progn (delete-window win) (kill-buffer buf))
    (office-reader-word-pane-open kind)))

;;;; Comments

(defvar-keymap office-reader-word-comments-mode-map
  :doc "Keys of the comments pane."
  :parent office-reader-word-pane-mode-map
  "RET" #'office-reader-word-comments-goto
  "r" #'office-reader-word-comments-reply
  "e" #'office-reader-word-comments-edit
  "x" #'office-reader-word-comments-resolve
  "d" #'office-reader-word-comments-delete
  "c" #'office-reader-word-comments-new)

(define-derived-mode office-reader-word-comments-mode office-reader-word-pane-mode "Word-Comments"
  "Comments of a Word document: RET goes to one, r replies, e edits, x resolves, d deletes.")

(defun office-reader-word-pane--comment-line (text)
  "TEXT on one line."
  (string-join (split-string text "\n" t) " "))

(defun office-reader-word-pane--comments-rows (_pane)
  "Format, entries and data of the comments pane, run in the document buffer."
  (let* ((comments (office-reader-word--call office-reader--doc "review.comments"))
         (roots (cl-remove-if (lambda (c) (plist-get c :parent)) comments))
         (rows nil))
    (dolist (root roots)
      (dolist (c (cons root (cl-remove-if-not
                             (lambda (r) (eql (plist-get r :parent) (plist-get root :id)))
                             comments)))
        (let ((reply (plist-get c :parent)))
          (push (cons (plist-get c :id)
                      (list c (vector (propertize (plist-get c :author) 'face 'bold)
                                      (substring (or (plist-get c :date) "") 0
                                                 (min 10 (length (or (plist-get c :date) ""))))
                                      (if (plist-get c :resolved) "done" "")
                                      (concat (if reply "  > " "")
                                              (office-reader-word-pane--comment-line
                                               (plist-get c :text))))))
                rows))))
    (setq rows (nreverse rows))
    (list [("Author" 14 t) ("Date" 10 t) ("State" 5 nil) ("Comment" 0 nil)]
          (mapcar (lambda (r) (list (car r) (nth 1 (cdr r)))) rows)
          (mapcar (lambda (r) (cons (car r) (nth 0 (cdr r)))) rows))))

(defun office-reader-word-comments-goto ()
  "Go to the text the comment at point is attached to."
  (interactive)
  (let ((comment (office-reader-word-pane--row)))
    (office-reader-word-pane--in-source
     (lambda ()
       (office-reader-word-goto-range
        (office-reader-word--pos-vector (plist-get comment :anchor)))))
    (office-reader-word-pane--focus-source)))

(defun office-reader-word-comments-reply ()
  "Reply to the comment at point."
  (interactive)
  (let ((id (office-reader-word-pane--entry-id)))
    (office-reader-word-pane--run "review.reply" (list :id id :text (read-string "Reply: ")))
    (office-reader-word-pane-refresh t)))

(defun office-reader-word-comments-edit ()
  "Edit the text of the comment at point."
  (interactive)
  (let* ((id (office-reader-word-pane--entry-id))
         (comment (office-reader-word-pane--row id)))
    (office-reader-word-pane--run
     "review.editComment"
     (list :id id :text (read-string "Comment: " (plist-get comment :text))))
    (office-reader-word-pane-refresh t)))

(defun office-reader-word-comments-resolve ()
  "Resolve the thread of the comment at point, or reopen it."
  (interactive)
  (office-reader-word-pane--run "review.resolveComment" (list :id (office-reader-word-pane--entry-id)))
  (office-reader-word-pane-refresh t))

(defun office-reader-word-comments-delete ()
  "Delete the comment at point."
  (interactive)
  (let ((id (office-reader-word-pane--entry-id)))
    (when (y-or-n-p "Delete this comment? ")
      (office-reader-word-pane--run "review.deleteComment" (list :id id))
      (office-reader-word-pane-refresh t))))

(defun office-reader-word-comments-new ()
  "Comment on the selection of the document."
  (interactive)
  (office-reader-word-pane--run "review.newComment" (list :text (read-string "Comment: ")))
  (office-reader-word-pane-refresh t))

;;;; Spelling and grammar issues

(defvar-keymap office-reader-word-issues-mode-map
  :doc "Keys of the spelling pane."
  :parent office-reader-word-pane-mode-map
  "RET" #'office-reader-word-issues-goto
  "a" #'office-reader-word-issues-apply
  "i" #'office-reader-word-issues-ignore
  "A" #'office-reader-word-issues-add)

(define-derived-mode office-reader-word-issues-mode office-reader-word-pane-mode "Word-Issues"
  "Spelling and grammar issues of a Word document: RET goes to one, a applies a suggestion.")

(defun office-reader-word-pane--issues-rows (_pane)
  "Format, entries and data of the spelling pane, run in the document buffer."
  (let* ((issues (office-reader-word--call office-reader--doc "review.issues"))
         (index -1)
         (rows (mapcar (lambda (issue)
                         (cons (cl-incf index) issue))
                       issues)))
    (list [("Kind" 9 t) ("Text" 16 t) ("Suggestions" 0 nil)]
          (mapcar (lambda (r)
                    (let ((issue (cdr r)))
                      (list (car r)
                            (vector (plist-get issue :kind)
                                    (propertize (plist-get issue :text) 'face 'error)
                                    (string-join (seq-take (plist-get issue :suggestions) 4) ", ")))))
                  rows)
          rows)))

(defun office-reader-word-pane--select-issue (issue)
  "Select the text of ISSUE in the document."
  (office-reader-word-pane--in-source
   (lambda ()
     (office-reader-word-goto-range
      (office-reader-word--pos-vector (plist-get issue :start))
      (office-reader-word--pos-vector (plist-get issue :end))))))

(defun office-reader-word-issues-goto ()
  "Select the text of the issue at point in the document."
  (interactive)
  (office-reader-word-pane--select-issue (office-reader-word-pane--row))
  (office-reader-word-pane--focus-source))

(defun office-reader-word-issues-apply ()
  "Replace the text of the issue at point with a suggestion you choose."
  (interactive)
  (let* ((issue (office-reader-word-pane--row))
         (suggestion (completing-read
                      (format "Replace \"%s\" with: " (plist-get issue :text))
                      (or (plist-get issue :suggestions) (user-error "No suggestions")) nil t)))
    (office-reader-word-pane--select-issue issue)
    (office-reader-word-pane--run "review.applySuggestion" (list :text suggestion))
    (office-reader-word-pane-refresh t)))

(defun office-reader-word-issues-ignore ()
  "Ignore every occurrence of the word of the issue at point."
  (interactive)
  (office-reader-word-pane--select-issue (office-reader-word-pane--row))
  (office-reader-word-pane--run "review.ignoreAll")
  (office-reader-word-pane-refresh t))

(defun office-reader-word-issues-add ()
  "Add the word of the issue at point to the dictionary."
  (interactive)
  (let ((issue (office-reader-word-pane--row)))
    (office-reader-word-pane--run "review.addToDictionary" (list :word (plist-get issue :text)))
    (office-reader-word-pane-refresh t)))

;;;; Styles

(defvar-keymap office-reader-word-styles-mode-map
  :doc "Keys of the styles pane."
  :parent office-reader-word-pane-mode-map
  "RET" #'office-reader-word-styles-apply
  "m" #'office-reader-word-styles-modify
  "n" #'office-reader-word-styles-new
  "d" #'office-reader-word-styles-delete)

(define-derived-mode office-reader-word-styles-mode office-reader-word-pane-mode "Word-Styles"
  "Styles of a Word document: RET applies one, m modifies it, n makes a new one from the selection.")

(defun office-reader-word-pane--styles-rows (_pane)
  "Format, entries and data of the styles pane, run in the document buffer."
  (let ((styles (cl-remove-if (lambda (s) (plist-get s :hidden))
                              (office-reader-word--call office-reader--doc "styles.manage"))))
    (list [("Style" 24 t) ("Type" 10 t) ("Based on" 0 nil)]
          (mapcar (lambda (s)
                    (list (plist-get s :id)
                          (vector (propertize (plist-get s :name)
                                              'face (and (not (plist-get s :builtIn)) 'bold))
                                  (plist-get s :type)
                                  (or (plist-get s :basedOn) ""))))
                  styles)
          (mapcar (lambda (s) (cons (plist-get s :id) s)) styles))))

(defun office-reader-word-styles-apply ()
  "Apply the style at point to the selection of the document."
  (interactive)
  (office-reader-word-pane--run "styles.apply" (list :style (office-reader-word-pane--entry-id)))
  (office-reader-word-pane-refresh t))

(defconst office-reader-word-pane--style-schema
  (office-reader-params-parse
   (concat "{name?: string, font?: string, size?: pt, bold?: bool, italic?: bool,"
           " color?: string, align?: left|center|right|justify, before?: pt, after?: pt}"))
  "The fields of the style form.")

(defun office-reader-word-pane--style-steps (form)
  "The `styles.modify' parameters (without the style) the style FORM asks for."
  (let ((chr (append (and (plist-member form :font) (list :font (plist-get form :font)))
                     (and (plist-member form :size) (list :size (plist-get form :size)))
                     (and (plist-member form :bold) (list :bold (plist-get form :bold)))
                     (and (plist-member form :italic) (list :italic (plist-get form :italic)))
                     (and (plist-member form :color) (list :color (plist-get form :color)))))
        (para (append (and (plist-member form :align) (list :align (plist-get form :align)))
                      (and (plist-member form :before) (list :spaceBefore (plist-get form :before)))
                      (and (plist-member form :after) (list :spaceAfter (plist-get form :after))))))
    (append (and chr (list :chr chr)) (and para (list :para para))
            (and (plist-member form :name) (list :name (plist-get form :name))))))

(defun office-reader-word-styles-modify ()
  "Open a form for the formatting of the style at point."
  (interactive)
  (let* ((id (office-reader-word-pane--entry-id))
         (pane (current-buffer))
         (source (office-reader-word-pane--source)))
    (office-reader-dialog-open
     (format "Modify style %s" id) office-reader-word-pane--style-schema
     :source source
     :on-ok (lambda (form)
              (with-current-buffer source
                (office-reader--require-editing)
                (office-reader-execute
                 "styles.modify"
                 (cons :style (cons id (office-reader-word-pane--style-steps form)))))
              (when (buffer-live-p pane)
                (with-current-buffer pane (office-reader-word-pane-refresh t)))))))

(defun office-reader-word-styles-new ()
  "Make a style from the formatting of the selection."
  (interactive)
  (office-reader-word-pane--run
   "styles.create" (list :name (read-string "New style name: ") :fromSelection t))
  (office-reader-word-pane-refresh t))

(defun office-reader-word-styles-delete ()
  "Delete the custom style at point."
  (interactive)
  (let ((style (office-reader-word-pane--row)))
    (when (plist-get style :builtIn)
      (user-error "Built-in styles cannot be deleted"))
    (when (y-or-n-p (format "Delete style %s? " (plist-get style :name)))
      (office-reader-word-pane--run "styles.delete" (list :style (plist-get style :id)))
      (office-reader-word-pane-refresh t))))

;;;; Navigation

(defvar-local office-reader-word-pane--navigation-tab 'headings
  "What the navigation pane lists: headings, pages or results.")

(defvar-keymap office-reader-word-navigation-mode-map
  :doc "Keys of the navigation pane."
  :parent office-reader-word-pane-mode-map
  "RET" #'office-reader-word-navigation-goto
  "h" #'office-reader-word-navigation-headings
  "p" #'office-reader-word-navigation-pages
  "s" #'office-reader-word-navigation-results)

(define-derived-mode office-reader-word-navigation-mode office-reader-word-pane-mode "Word-Navigation"
  "Navigation of a Word document: h lists headings, p pages, s search results; RET goes to one.")

(defun office-reader-word-pane--navigation-rows (pane)
  "Format, entries and data of the navigation PANE, run in the document buffer."
  (let* ((tab (buffer-local-value 'office-reader-word-pane--navigation-tab pane))
         (doc office-reader--doc)
         (entries
          (pcase tab
            ('headings
             (cl-loop for (level title pos page) in (office-reader-word-dyn-outline doc)
                      for i from 0
                      collect (list i (vector (format "%d" (1+ page))
                                              (concat (make-string (* 2 (1- level)) ?\s) title))
                                    (list :page page :from pos :to pos))))
            ('pages
             (let ((blocks (plist-get (office-reader-word--call doc "document.inspect") :blocks)))
               (cl-loop for page in (plist-get (office-reader-word--call doc "document.layout") :pages)
                        for i from 0
                        for first = (nth (plist-get page :firstBlock) blocks)
                        collect (list i (vector (format "%d" (1+ i))
                                                (truncate-string-to-width
                                                 (or (plist-get first :text) "") 40 nil nil "…"))
                                      (list :page i :from (vector nil (vector (or (plist-get page :firstBlock) 0)) 0)
                                            :to nil)))))
            ('results
             (cl-loop for hit in office-reader-search--hits
                      for i from 0
                      collect (list i (vector (format "%d" (1+ (nth 0 hit)))
                                              (truncate-string-to-width (nth 2 hit) 40 nil nil "…"))
                                    (list :page (nth 0 hit) :from (car (nth 4 hit)) :to (cdr (nth 4 hit)))))))))
    (list (vector (list "Page" 5 nil) (list (capitalize (symbol-name tab)) 0 nil))
          (mapcar (lambda (e) (list (nth 0 e) (nth 1 e))) entries)
          (mapcar (lambda (e) (cons (nth 0 e) (nth 2 e))) entries))))

(defun office-reader-word-navigation-goto ()
  "Go to the heading, page or search result at point."
  (interactive)
  (let ((target (office-reader-word-pane--row)))
    (office-reader-word-pane--in-source
     (lambda ()
       (if (and (plist-get target :from) (office-reader-editing-p))
           (office-reader-word-goto-range (plist-get target :from) (plist-get target :to))
         (office-reader-goto-page (1+ (plist-get target :page))))))
    (office-reader-word-pane--focus-source)))

(defun office-reader-word-pane--navigation-tab (tab)
  "Show TAB (headings, pages or results) in the navigation pane."
  (setq office-reader-word-pane--navigation-tab tab)
  (office-reader-word-pane-refresh t))

(defun office-reader-word-navigation-headings ()
  "List the headings."
  (interactive)
  (office-reader-word-pane--navigation-tab 'headings))

(defun office-reader-word-navigation-pages ()
  "List the pages."
  (interactive)
  (office-reader-word-pane--navigation-tab 'pages))

(defun office-reader-word-navigation-results ()
  "List the matches of the last search."
  (interactive)
  (office-reader-word-pane--navigation-tab 'results))

;;;; Tracked changes

(defvar-keymap office-reader-word-changes-mode-map
  :doc "Keys of the reviewing pane."
  :parent office-reader-word-pane-mode-map
  "RET" #'office-reader-word-changes-goto
  "a" #'office-reader-word-changes-accept
  "r" #'office-reader-word-changes-reject)

(define-derived-mode office-reader-word-changes-mode office-reader-word-pane-mode "Word-Changes"
  "Tracked changes of a Word document: RET goes to one, a accepts it, r rejects it.")

(defun office-reader-word-pane--changes-rows (_pane)
  "Format, entries and data of the reviewing pane, run in the document buffer."
  (let* ((changes (office-reader-word--call office-reader--doc "review.changes"))
         (index -1)
         (rows (mapcar (lambda (c) (cons (cl-incf index) c)) changes)))
    (list [("Change" 9 t) ("Author" 14 t) ("Text" 0 nil)]
          (mapcar (lambda (r)
                    (let ((c (cdr r)))
                      (list (car r)
                            (vector (plist-get c :kind) (plist-get c :author)
                                    (office-reader-word-pane--comment-line (plist-get c :text))))))
                  rows)
          rows)))

(defun office-reader-word-pane--select-change (change)
  "Select the text of CHANGE in the document."
  (office-reader-word-pane--in-source
   (lambda ()
     (office-reader-word-goto-range
      (office-reader-word--pos-vector (plist-get change :start))
      (office-reader-word--pos-vector (plist-get change :end))))))

(defun office-reader-word-changes-goto ()
  "Select the tracked change at point in the document."
  (interactive)
  (office-reader-word-pane--select-change (office-reader-word-pane--row))
  (office-reader-word-pane--focus-source))

(defun office-reader-word-changes-accept ()
  "Accept the tracked change at point."
  (interactive)
  (office-reader-word-pane--select-change (office-reader-word-pane--row))
  (office-reader-word-pane--run "review.accept")
  (office-reader-word-pane-refresh t))

(defun office-reader-word-changes-reject ()
  "Reject the tracked change at point."
  (interactive)
  (office-reader-word-pane--select-change (office-reader-word-pane--row))
  (office-reader-word-pane--run "review.reject")
  (office-reader-word-pane-refresh t))

;;;; Properties of the selection

(defvar-keymap office-reader-word-properties-mode-map
  :doc "Keys of the properties pane."
  :parent office-reader-word-pane-mode-map
  "RET" #'office-reader-word-properties-edit
  "e" #'office-reader-word-properties-edit)

(define-derived-mode office-reader-word-properties-mode office-reader-word-pane-mode "Word-Properties"
  "Properties of the selection of a Word document: RET changes the one at point.")

(defun office-reader-word-pane--value-string (value)
  "VALUE as the pane shows it."
  (cond ((eq value t) "yes")
        ((null value) "no")
        ((floatp value) (format "%g" value))
        ((listp value) (mapconcat #'office-reader-word-pane--value-string value " "))
        (t (format "%s" value))))

(defun office-reader-word-pane--prompt (prompt current &optional number choices)
  "Ask PROMPT with CURRENT as the default; a number when NUMBER, else from CHOICES."
  (cond (choices (completing-read prompt choices nil t nil nil current))
        (number (read-number prompt (and (numberp current) current)))
        (t (read-string prompt (and current (format "%s" current))))))

(defun office-reader-word-pane--field (section id label value command key &optional number choices toggle)
  "A property row: SECTION and ID name it, LABEL and VALUE show it.
Changing it runs COMMAND with its parameter KEY; NUMBER and CHOICES shape the
prompt, and TOGGLE makes it flip a boolean."
  (list section id label value
        (lambda ()
          (office-reader-word-pane--run
           command
           (list key (if toggle (not value)
                       (office-reader-word-pane--prompt (format "%s: " label) value number choices)))))))

(defun office-reader-word-pane--character-fields (state)
  "Property rows of the character formatting STATE."
  (let ((sec "Character"))
    (list (office-reader-word-pane--field sec "char.font" "Font" (plist-get state :font)
                                          "format.font" :name)
          (office-reader-word-pane--field sec "char.size" "Size" (plist-get state :size)
                                          "format.size" :size t)
          (office-reader-word-pane--field sec "char.bold" "Bold" (plist-get state :bold)
                                          "format.bold" :value nil nil t)
          (office-reader-word-pane--field sec "char.italic" "Italic" (plist-get state :italic)
                                          "format.italic" :value nil nil t)
          (office-reader-word-pane--field sec "char.underline" "Underline"
                                          (and (plist-get state :underline) t)
                                          "format.underline" :value nil nil t)
          (office-reader-word-pane--field sec "char.strike" "Strikethrough" (plist-get state :strike)
                                          "format.strikethrough" :value nil nil t)
          (office-reader-word-pane--field sec "char.color" "Color" (plist-get state :color)
                                          "format.color" :color)
          (office-reader-word-pane--field sec "char.style" "Style" (plist-get state :styleName)
                                          "format.charStyle" :style))))

(defun office-reader-word-pane--paragraph-fields (resolved)
  "Property rows of the resolved paragraph properties RESOLVED."
  (let ((sec "Paragraph")
        (spacing (plist-get resolved :lineSpacing)))
    (list (office-reader-word-pane--field sec "para.style" "Style" (plist-get resolved :style)
                                          "para.style" :style)
          (office-reader-word-pane--field sec "para.align" "Alignment" (plist-get resolved :align)
                                          "para.align" :value nil
                                          '("left" "center" "right" "justify" "distribute"))
          (office-reader-word-pane--field sec "para.left" "Indent left" (plist-get resolved :indentLeft)
                                          "para.indents" :left t)
          (office-reader-word-pane--field sec "para.right" "Indent right" (plist-get resolved :indentRight)
                                          "para.indents" :right t)
          (office-reader-word-pane--field sec "para.first" "First line" (plist-get resolved :indentFirst)
                                          "para.indents" :firstLine t)
          (office-reader-word-pane--field sec "para.before" "Space before" (plist-get resolved :spaceBefore)
                                          "para.spacing" :before t)
          (office-reader-word-pane--field sec "para.after" "Space after" (plist-get resolved :spaceAfter)
                                          "para.spacing" :after t)
          (office-reader-word-pane--field sec "para.line" "Line spacing" (plist-get spacing :value)
                                          "para.lineSpacing" :value t)
          (office-reader-word-pane--field sec "para.keepNext" "Keep with next" (plist-get resolved :keepNext)
                                          "para.keepNext" :value nil nil t)
          (office-reader-word-pane--field sec "para.keepLines" "Keep lines together"
                                          (plist-get resolved :keepLines)
                                          "para.keepLines" :value nil nil t)
          (office-reader-word-pane--field sec "para.break" "Page break before"
                                          (plist-get resolved :pageBreakBefore)
                                          "para.pageBreakBefore" :value nil nil t))))

(defun office-reader-word-pane--section-fields (section)
  "Property rows of the page setup SECTION."
  (let ((sec "Section"))
    (list (list sec "sec.size" "Page size"
                (format "%g x %g pt" (plist-get section :pageW) (plist-get section :pageH))
                (lambda ()
                  (office-reader-word-pane--run
                   "layout.size" (list :name (completing-read "Size: " '("Letter" "Legal" "A4" "A3" "A5" "B5")
                                                              nil t)))))
          (office-reader-word-pane--field sec "sec.orient" "Orientation"
                                          (if (plist-get section :landscape) "landscape" "portrait")
                                          "layout.orientation" :value nil '("portrait" "landscape"))
          (office-reader-word-pane--field sec "sec.top" "Margin top" (plist-get section :marginTop)
                                          "layout.margins" :top t)
          (office-reader-word-pane--field sec "sec.bottom" "Margin bottom" (plist-get section :marginBottom)
                                          "layout.margins" :bottom t)
          (office-reader-word-pane--field sec "sec.left" "Margin left" (plist-get section :marginLeft)
                                          "layout.margins" :left t)
          (office-reader-word-pane--field sec "sec.right" "Margin right" (plist-get section :marginRight)
                                          "layout.margins" :right t)
          (office-reader-word-pane--field sec "sec.columns" "Columns"
                                          (plist-get (plist-get section :columns) :count)
                                          "layout.columns" :count t))))

(defun office-reader-word-pane--table-fields (props)
  "Property rows of the table settings PROPS at the caret."
  (let ((sec "Table"))
    (list (office-reader-word-pane--field sec "table.align" "Alignment" (plist-get props :align)
                                          "table.properties" :align nil '("left" "center" "right"))
          (office-reader-word-pane--field sec "table.width" "Width" (plist-get props :width)
                                          "table.properties" :width t)
          (office-reader-word-pane--field sec "table.rowHeight" "Row height" (plist-get props :rowHeight)
                                          "table.properties" :rowHeight t)
          (office-reader-word-pane--field sec "table.header" "Header row" (plist-get props :headerRow)
                                          "table.properties" :headerRow nil nil t)
          (office-reader-word-pane--field sec "table.valign" "Cell alignment" (plist-get props :valign)
                                          "table.properties" :valign nil '("top" "center" "bottom")))))

(defun office-reader-word-pane--object-fields (object)
  "Property rows of the selected OBJECT (the plist of `office-reader-word-dyn-selected-object')."
  (let ((sec (capitalize (plist-get object :kind))))
    (list (list sec "obj.kind" "Kind" (plist-get object :kind) nil)
          (list sec "obj.size" "Size" (format "%g x %g pt" (plist-get object :w) (plist-get object :h))
                (lambda ()
                  (office-reader-word-pane--run
                   (if (equal (plist-get object :kind) "picture") "picture.size" "shape.size")
                   (list :width (read-number "Width (pt): " (plist-get object :w))
                         :height (read-number "Height (pt): " (plist-get object :h))))))
          (list sec "obj.position" "Position"
                (format "page %d, %g, %g" (1+ (plist-get object :page)) (plist-get object :x)
                        (plist-get object :y))
                (lambda ()
                  (office-reader-word-pane--run
                   "arrange.bounds"
                   (list :x (read-number "X (pt): " (plist-get object :x))
                         :y (read-number "Y (pt): " (plist-get object :y))))))
          (list sec "obj.wrap" "Wrapping" (if (plist-get object :floating) "floating" "inline")
                (lambda ()
                  (office-reader-word-pane--run
                   "arrange.wrap"
                   (list :wrap (completing-read "Wrapping: "
                                                '("inline" "square" "tight" "through" "topAndBottom"
                                                  "behindText" "inFrontOfText")
                                                nil t)))))
          (list sec "obj.alt" "Alt text" ""
                (lambda ()
                  (office-reader-word-pane--run "object.altText"
                                                (list :text (read-string "Alt text: "))))))))

(defun office-reader-word-pane--document-fields (info)
  "Property rows of the document properties INFO."
  (let ((sec "Document"))
    (cl-loop for (key label) in '((:title "Title") (:author "Author") (:subject "Subject")
                                  (:keywords "Keywords"))
             collect (let ((key key) (label label))
                       (list sec (format "doc.%s" label) label (plist-get info key)
                             (lambda ()
                               (office-reader-word-pane--run
                                "file.properties"
                                (list key (read-string (format "%s: " label) (plist-get info key))))))))))

(defun office-reader-word-pane--properties-rows (_pane)
  "Format, entries and data of the properties pane, run in the document buffer."
  (let* ((doc office-reader--doc)
         (focus (cdr (office-reader-word-dyn-selection doc)))
         (object (office-reader-word-dyn-selected-object doc))
         (table (and (>= (length (aref focus 1)) 4)
                     (ignore-errors (office-reader-word--call doc "table.properties"))))
         (fields (append
                  (and object (office-reader-word-pane--object-fields object))
                  (office-reader-word-pane--character-fields
                   (office-reader-word--call doc "format.state"))
                  (office-reader-word-pane--paragraph-fields
                   (plist-get (office-reader-word--paragraph doc focus) :resolved))
                  (and table (office-reader-word-pane--table-fields table))
                  (office-reader-word-pane--section-fields
                   (office-reader-word--call doc "layout.section"))
                  (office-reader-word-pane--document-fields
                   (office-reader-word--call doc "file.properties"))))
         (last nil)
         (entries nil))
    (dolist (field fields)
      (pcase-let ((`(,section ,id ,label ,value ,_editor) field))
        (unless (equal section last)
          (setq last section)
          (push (list (concat "section:" section)
                      (vector (propertize section 'face 'bold) ""))
                entries))
        (push (list id (vector (concat "  " label) (office-reader-word-pane--value-string value)))
              entries)))
    (list [("Property" 22 nil) ("Value" 0 nil)]
          (nreverse entries)
          (mapcar (lambda (f) (cons (nth 1 f) (nth 4 f))) fields))))

(defun office-reader-word-properties-edit ()
  "Change the property at point through the engine."
  (interactive)
  (let ((editor (office-reader-word-pane--row)))
    (unless (functionp editor)
      (user-error "This property cannot be changed here"))
    (office-reader-word-pane--in-source
     (lambda () (office-reader--require-editing)))
    (funcall editor)
    (office-reader-word-pane-refresh t)))

;;;; Commands

(defun office-reader-word-comments-pane ()
  "Toggle the comments pane of this document."
  (interactive)
  (office-reader-word-pane-toggle 'comments))

(defun office-reader-word-issues-pane ()
  "Toggle the spelling and grammar pane of this document."
  (interactive)
  (office-reader-word-pane-toggle 'issues))

(defun office-reader-word-styles-pane ()
  "Toggle the styles pane of this document."
  (interactive)
  (office-reader-word-pane-toggle 'styles))

(defun office-reader-word-navigation-pane ()
  "Toggle the navigation pane of this document."
  (interactive)
  (office-reader-word-pane-toggle 'navigation))

(defun office-reader-word-changes-pane ()
  "Toggle the reviewing pane of this document."
  (interactive)
  (office-reader-word-pane-toggle 'changes))

(defun office-reader-word-properties-pane ()
  "Toggle the properties pane of this document."
  (interactive)
  (office-reader-word-pane-toggle 'properties))

(provide 'office-reader-word-panes)
;;; office-reader-word-panes.el ends here
