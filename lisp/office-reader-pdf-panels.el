;;; office-reader-pdf-panels.el --- List panels of the PDF reader  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Panels over the engine's tools, each a list buffer beside the document:
;; the outline (bookmark) editor, the comments panel, the page organizer
;; (a grid of page thumbnails), document properties, attachments, layers,
;; signatures and page templates.  A panel reads through the document's
;; engine session and edits through `office-reader-execute' in the document
;; buffer, so every change is one engine undo step and a read-only document
;; refuses it with the usual "press C-x C-q to edit" error.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'office-reader-core)
(require 'office-reader-pdf)

(defvar-local office-reader-pdf-panel--source nil
  "Document buffer a panel shows and edits.")

(defvar-local office-reader-pdf-panel--redraw nil
  "Function that redraws the panel after the document changed.")

(defvar-keymap office-reader-pdf-panel-mode-map
  :doc "Keys shared by the PDF list panels."
  :parent tabulated-list-mode-map
  "q" #'quit-window)

(define-derived-mode office-reader-pdf-panel-mode tabulated-list-mode "PDF-Panel"
  "Base of the PDF list panels."
  (setq tabulated-list-padding 1))

(defun office-reader-pdf-panel--source ()
  "The document buffer of this panel."
  (if (buffer-live-p office-reader-pdf-panel--source)
      office-reader-pdf-panel--source
    (user-error "The document of this panel was closed")))

(defmacro office-reader-pdf-panel--in-source (&rest body)
  "Run BODY in the document buffer of the current panel."
  (declare (indent 0))
  `(with-current-buffer (office-reader-pdf-panel--source) ,@body))

(defun office-reader-pdf-panel--read (tool &optional params)
  "Result of the read-only engine TOOL with PARAMS on the panel's document."
  (office-reader-pdf-panel--in-source
    (office-reader-pdf--call office-reader--doc tool params)))

(defun office-reader-pdf-panel--redraw ()
  "Redraw the panel from the document."
  (when office-reader-pdf-panel--redraw
    (funcall office-reader-pdf-panel--redraw)))

(defun office-reader-pdf-panel--run (tool params)
  "Run engine TOOL with PARAMS in the document buffer, then redraw this panel."
  (office-reader-pdf-panel--in-source (office-reader-execute tool params))
  (office-reader-pdf-panel--redraw))

(defun office-reader-pdf-panel--show-page (page)
  "Show 1-based PAGE of the panel's document in its window."
  (let* ((source (office-reader-pdf-panel--source))
         (window (or (get-buffer-window source) (display-buffer source))))
    (with-selected-window window
      (office-reader-goto-page page))))

(defun office-reader-pdf-panel--open (name mode format entries)
  "Show panel NAME of the current PDF buffer in MODE with columns FORMAT.
ENTRIES is a function giving the `tabulated-list-entries'; it runs in the panel."
  (office-reader--require-doc)
  (let ((source (current-buffer))
        (buffer (get-buffer-create (format "*%s of %s*" name (buffer-name)))))
    (with-current-buffer buffer
      (funcall mode)
      (setq office-reader-pdf-panel--source source
            tabulated-list-format format
            tabulated-list-entries entries
            office-reader-pdf-panel--redraw (lambda () (tabulated-list-print t)))
      (tabulated-list-init-header)
      (tabulated-list-print))
    (pop-to-buffer buffer)
    buffer))

(defun office-reader-pdf-panel--goto-id (id)
  "Move point to the row with ID, when there is one."
  (goto-char (point-min))
  (while (and (not (eobp)) (not (equal (tabulated-list-get-id) id)))
    (forward-line 1))
  (when (eobp) (goto-char (point-min))))

(defun office-reader-pdf-panel--current-page ()
  "1-based page the panel's document shows."
  (office-reader-pdf-panel--in-source (1+ (office-reader-current-page))))

;;;; Outline

(defun office-reader-pdf-outline--bookmarks ()
  "Every bookmark of the panel's document in outline order, with its `:level'."
  (let ((offset 0) (all nil))
    (while offset
      (let ((result (office-reader-pdf-panel--read "bookmark_list" (list :offset offset))))
        (cl-labels ((walk (nodes level)
                      (dolist (node nodes)
                        (push (cons :level (cons level node)) all)
                        (walk (plist-get node :children) (1+ level)))))
          (walk (plist-get result :bookmarks) 1))
        (setq offset (plist-get result :next))))
    (nreverse all)))

(defun office-reader-pdf-outline--style (node)
  "Style column text of bookmark NODE."
  (string-join
   (delq nil (list (and (plist-get node :bold) "bold")
                   (and (plist-get node :italic) "italic")
                   (when-let* ((c (plist-get node :color)))
                     (apply #'format "#%02x%02x%02x" (mapcar (lambda (v) (round (* 255 v))) c)))))
   " "))

(defun office-reader-pdf-outline--entries ()
  "Rows of the outline editor."
  (mapcar (lambda (node)
            (list (plist-get node :path)
                  (vector (concat (make-string (* 2 (1- (plist-get node :level))) ?\s)
                                  (plist-get node :title))
                          (number-to-string (plist-get node :page))
                          (office-reader-pdf-outline--style node))))
          (office-reader-pdf-outline--bookmarks)))

(defun office-reader-pdf-outline--path ()
  "Path (list of 1-based indexes) of the bookmark at point."
  (or (tabulated-list-get-id) (user-error "No bookmark here")))

(defun office-reader-pdf-outline--node (path)
  "The bookmark with PATH."
  (cl-find path (office-reader-pdf-outline--bookmarks)
           :key (lambda (n) (plist-get n :path)) :test #'equal))

(defun office-reader-pdf-outline--siblings (path)
  "How many bookmarks share the parent of PATH."
  (let ((parent (butlast path)))
    (cl-count-if (lambda (n)
                   (let ((p (plist-get n :path)))
                     (and (= (length p) (length path)) (equal (butlast p) parent))))
                 (office-reader-pdf-outline--bookmarks))))

(defun office-reader-pdf-outline--move (path parent position &optional new-path)
  "Move the bookmark at PATH under PARENT (list, nil: top level) at POSITION.
NEW-PATH is where point goes afterwards."
  (office-reader-pdf-panel--run
   "bookmark_move"
   (append (list :path (vconcat path) :parent (vconcat parent))
           (and position (list :position position))))
  (when new-path (office-reader-pdf-panel--goto-id new-path)))

(defun office-reader-pdf-outline-visit ()
  "Show the page of the bookmark at point."
  (interactive)
  (office-reader-pdf-panel--show-page (plist-get (office-reader-pdf-outline--node
                                                       (office-reader-pdf-outline--path))
                                                 :page)))

(defun office-reader-pdf-outline-rename ()
  "Rename the bookmark at point."
  (interactive)
  (let* ((path (office-reader-pdf-outline--path))
         (title (read-string "Bookmark title: "
                             (plist-get (office-reader-pdf-outline--node path) :title))))
    (office-reader-pdf-panel--run "bookmark_rename" (list :path (vconcat path) :title title))
    (office-reader-pdf-panel--goto-id path)))

(defun office-reader-pdf-outline-delete ()
  "Delete the bookmark at point with the bookmarks under it."
  (interactive)
  (let ((path (office-reader-pdf-outline--path)))
    (office-reader-pdf-panel--run "bookmark_delete" (list :path (vconcat path)))))

(defun office-reader-pdf-outline-move-up ()
  "Move the bookmark at point before the previous one of its level."
  (interactive)
  (let* ((path (office-reader-pdf-outline--path))
         (index (car (last path))))
    (when (= index 1) (user-error "Already the first of its level"))
    (office-reader-pdf-outline--move path (butlast path) (1- index)
                                     (append (butlast path) (list (1- index))))))

(defun office-reader-pdf-outline-move-down ()
  "Move the bookmark at point after the next one of its level."
  (interactive)
  (let* ((path (office-reader-pdf-outline--path))
         (index (car (last path))))
    (when (= index (office-reader-pdf-outline--siblings path))
      (user-error "Already the last of its level"))
    (office-reader-pdf-outline--move path (butlast path) (1+ index)
                                     (append (butlast path) (list (1+ index))))))

(defun office-reader-pdf-outline-indent ()
  "Make the bookmark at point a child of the one before it."
  (interactive)
  (let* ((path (office-reader-pdf-outline--path))
         (index (car (last path)))
         (parent (append (butlast path) (list (1- index)))))
    (when (= index 1) (user-error "No bookmark before this one to nest under"))
    (office-reader-pdf-outline--move
     path parent nil
     (append parent (list (1+ (length (plist-get (office-reader-pdf-outline--node parent)
                                                 :children))))))))

(defun office-reader-pdf-outline-outdent ()
  "Move the bookmark at point out of its parent, right after it."
  (interactive)
  (let* ((path (office-reader-pdf-outline--path))
         (parent (butlast path)))
    (unless parent (user-error "Already at the top level"))
    (let ((grandparent (butlast parent))
          (position (1+ (car (last parent)))))
      (office-reader-pdf-outline--move path grandparent position
                                       (append grandparent (list position))))))

(defun office-reader-pdf-outline-set-page (page)
  "Point the bookmark at point at 1-based PAGE."
  (interactive (list (read-number "Go to page: " (office-reader-pdf-panel--current-page))))
  (let ((path (office-reader-pdf-outline--path)))
    (office-reader-pdf-panel--run "bookmark_set_page" (list :path (vconcat path) :page page))
    (office-reader-pdf-panel--goto-id path)))

(defun office-reader-pdf-outline--style-step (path &rest style)
  "Apply STYLE (`bookmark_set_style' arguments) to the bookmark at PATH."
  (office-reader-pdf-panel--run "bookmark_set_style" (append (list :path (vconcat path)) style))
  (office-reader-pdf-panel--goto-id path))

(defun office-reader-pdf-outline-toggle-bold ()
  "Toggle bold on the bookmark at point."
  (interactive)
  (let ((path (office-reader-pdf-outline--path)))
    (office-reader-pdf-outline--style-step
     path :bold (if (plist-get (office-reader-pdf-outline--node path) :bold) :false t))))

(defun office-reader-pdf-outline-toggle-italic ()
  "Toggle italic on the bookmark at point."
  (interactive)
  (let ((path (office-reader-pdf-outline--path)))
    (office-reader-pdf-outline--style-step
     path :italic (if (plist-get (office-reader-pdf-outline--node path) :italic) :false t))))

(defun office-reader-pdf-outline-set-color (color)
  "Colour the title of the bookmark at point with COLOR (a colour name)."
  (interactive (list (read-color "Bookmark colour: ")))
  (let ((rgb (or (color-name-to-rgb color) (user-error "Unknown colour %s" color))))
    (office-reader-pdf-outline--style-step (office-reader-pdf-outline--path)
                                           :color (vconcat rgb))))

(defun office-reader-pdf-outline-add (title)
  "Add a bookmark named TITLE for the page shown, after the one at point."
  (interactive (list (read-string "Bookmark title: ")))
  (let* ((path (tabulated-list-get-id))
         (parent (butlast path))
         (position (and path (1+ (car (last path)))))
         (page (office-reader-pdf-panel--current-page)))
    (office-reader-pdf-panel--run
     "bookmark_add"
     (append (list :title title :page page :parent (vconcat parent))
             (and position (list :position position))))
    (office-reader-pdf-panel--goto-id (and path (append parent (list position))))))

(defvar-keymap office-reader-pdf-outline-mode-map
  :doc "Keys of the outline editor."
  :parent office-reader-pdf-panel-mode-map
  "RET" #'office-reader-pdf-outline-visit
  "r" #'office-reader-pdf-outline-rename
  "d" #'office-reader-pdf-outline-delete
  "a" #'office-reader-pdf-outline-add
  "p" #'office-reader-pdf-outline-set-page
  "b" #'office-reader-pdf-outline-toggle-bold
  "i" #'office-reader-pdf-outline-toggle-italic
  "c" #'office-reader-pdf-outline-set-color
  "M-p" #'office-reader-pdf-outline-move-up
  "M-n" #'office-reader-pdf-outline-move-down
  "M-<up>" #'office-reader-pdf-outline-move-up
  "M-<down>" #'office-reader-pdf-outline-move-down
  ">" #'office-reader-pdf-outline-indent
  "<" #'office-reader-pdf-outline-outdent)

(define-derived-mode office-reader-pdf-outline-mode office-reader-pdf-panel-mode "PDF-Outline"
  "Edit the bookmarks of a PDF: rename, delete, move, nest, set page, style.")

(defun office-reader-pdf-outline-edit ()
  "Edit the document's outline (bookmarks) in a list beside it."
  (interactive)
  (office-reader-pdf-panel--open
   "Outline" #'office-reader-pdf-outline-mode
   [("Title" 48 nil) ("Page" 6 nil) ("Style" 0 nil)]
   #'office-reader-pdf-outline--entries))

;;;; Comments

(defvar-local office-reader-pdf-comments--filter nil
  "Plist of `:author', `:status', `:type' and `:text' limits of the comments panel.")

(defvar-local office-reader-pdf-comments--records nil
  "Alist of comment id to its `comment_list' plist, for the rows shown.")

(defun office-reader-pdf-comments--status (comment)
  "Review status of COMMENT in lower case: \"none\" when it has none."
  (downcase (or (plist-get comment :status) "none")))

(defun office-reader-pdf-comments--matches (comment)
  "Non-nil when COMMENT passes the panel's filter."
  (pcase-let (((map (:author author) (:status status) (:type type) (:text text))
               office-reader-pdf-comments--filter))
    (and (or (null author) (equal author (plist-get comment :author)))
         (or (null status) (equal status (office-reader-pdf-comments--status comment)))
         (or (null type) (equal type (plist-get comment :type)))
         (or (null text)
             (string-match-p (regexp-quote text)
                             (concat (or (plist-get comment :contents) "")
                                     (mapconcat (lambda (r) (or (plist-get r :contents) ""))
                                                (plist-get comment :replies) " ")))))))

(defun office-reader-pdf-comments--row (comment reply)
  "Row for COMMENT; REPLY non-nil marks a reply of another comment."
  (list (plist-get comment :id)
        (vector (number-to-string (plist-get comment :page))
                (or (plist-get comment :author) "")
                (office-reader-pdf-comments--status comment)
                (plist-get comment :type)
                (if (plist-get comment :locked) "yes" "")
                (concat (if reply "  ↳ " "")
                        (replace-regexp-in-string "[\n\r]+" " " (or (plist-get comment :contents) ""))))))

(defun office-reader-pdf-comments--entries ()
  "Rows of the comments panel: each comment that passes the filter, then its replies."
  (let ((comments (plist-get (office-reader-pdf-panel--read "comment_list") :comments)))
    (setq office-reader-pdf-comments--records nil)
    (cl-loop for comment in comments
             when (office-reader-pdf-comments--matches comment)
             append (progn
                      (push (cons (plist-get comment :id) comment) office-reader-pdf-comments--records)
                      (cons (office-reader-pdf-comments--row comment nil)
                            (mapcar (lambda (reply)
                                      (push (cons (plist-get reply :id)
                                                  (plist-put (copy-sequence reply) :page
                                                             (plist-get comment :page)))
                                            office-reader-pdf-comments--records)
                                      (office-reader-pdf-comments--row
                                       (plist-put (copy-sequence reply) :page (plist-get comment :page))
                                       t))
                                    (plist-get comment :replies)))))))

(defun office-reader-pdf-comments--id ()
  "Id of the comment at point."
  (or (tabulated-list-get-id) (user-error "No comment here")))

(defun office-reader-pdf-comments--record ()
  "The `comment_list' plist of the comment at point."
  (cdr (assoc (office-reader-pdf-comments--id) office-reader-pdf-comments--records)))

(defun office-reader-pdf-comments-visit ()
  "Show the page of the comment at point."
  (interactive)
  (office-reader-pdf-panel--show-page (plist-get (office-reader-pdf-comments--record) :page)))

(defun office-reader-pdf-comments-reply (text)
  "Reply to the comment at point with TEXT."
  (interactive (list (read-string "Reply: ")))
  (office-reader-pdf-panel--run "comment_reply"
                                (list :id (office-reader-pdf-comments--id) :text text)))

(defun office-reader-pdf-comments-set-status (status)
  "Set the review STATUS of the comment at point."
  (interactive (list (completing-read "Status: "
                                      '("none" "accepted" "rejected" "cancelled" "completed") nil t)))
  (office-reader-pdf-panel--run "comment_set_status"
                                (list :id (office-reader-pdf-comments--id) :status status)))

(defun office-reader-pdf-comments-edit (text)
  "Replace the text of the comment at point with TEXT."
  (interactive (list (read-string "Comment: "
                                  (plist-get (office-reader-pdf-comments--record) :contents))))
  (office-reader-pdf-panel--run "comment_edit"
                                (list :id (office-reader-pdf-comments--id) :contents text)))

(defun office-reader-pdf-comments-toggle-lock ()
  "Lock the comment at point, or unlock it."
  (interactive)
  (office-reader-pdf-panel--run
   "comment_lock" (list :id (office-reader-pdf-comments--id)
                        :locked (if (plist-get (office-reader-pdf-comments--record) :locked)
                                    :false t))))

(defun office-reader-pdf-comments-delete ()
  "Delete the comment at point with its replies."
  (interactive)
  (office-reader-pdf-panel--run "comment_delete" (list :id (office-reader-pdf-comments--id))))

(defun office-reader-pdf-comments-filter (field value)
  "Show only the comments whose FIELD is VALUE.
FIELD is author, status, type or text (a substring of the text and replies);
an empty VALUE lifts that limit."
  (interactive
   (let ((field (completing-read "Filter by: " '("author" "status" "type" "text") nil t)))
     (list field (completing-read (format "%s (empty: all): " (capitalize field))
                                  (office-reader-pdf-comments--choices field)))))
  (setq office-reader-pdf-comments--filter
        (plist-put office-reader-pdf-comments--filter (intern (concat ":" field))
                   (and (not (string-empty-p value)) value)))
  (tabulated-list-print))

(defun office-reader-pdf-comments--choices (field)
  "Values FIELD takes in the document's comments."
  (pcase field
    ("status" '("none" "accepted" "rejected" "cancelled" "completed"))
    ("text" nil)
    (_ (delete-dups
        (delq nil (mapcar (lambda (c) (plist-get c (intern (concat ":" field))))
                          (plist-get (office-reader-pdf-panel--read "comment_list") :comments)))))))

(defun office-reader-pdf-comments-clear-filter ()
  "Show every comment again."
  (interactive)
  (setq office-reader-pdf-comments--filter nil)
  (tabulated-list-print))

(defvar-keymap office-reader-pdf-comments-mode-map
  :doc "Keys of the comments panel."
  :parent office-reader-pdf-panel-mode-map
  "RET" #'office-reader-pdf-comments-visit
  "r" #'office-reader-pdf-comments-reply
  "s" #'office-reader-pdf-comments-set-status
  "e" #'office-reader-pdf-comments-edit
  "l" #'office-reader-pdf-comments-toggle-lock
  "d" #'office-reader-pdf-comments-delete
  "f" #'office-reader-pdf-comments-filter
  "F" #'office-reader-pdf-comments-clear-filter)

(define-derived-mode office-reader-pdf-comments-mode office-reader-pdf-panel-mode "PDF-Comments"
  "List the comments of a PDF: jump, reply, status, edit, lock and filter.")

(defun office-reader-pdf-comments-panel ()
  "List the document's comments in a panel beside it."
  (interactive)
  (office-reader-pdf-panel--open
   "Comments" #'office-reader-pdf-comments-mode
   [("Page" 5 nil) ("Author" 14 t) ("Status" 10 t) ("Type" 11 t) ("Lock" 5 nil) ("Comment" 0 nil)]
   #'office-reader-pdf-comments--entries))

(provide 'office-reader-pdf-panels)
;;; office-reader-pdf-panels.el ends here
