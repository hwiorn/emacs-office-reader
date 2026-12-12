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

;;;; Page organizer

(defcustom office-reader-pdf-organizer-scale 0.25
  "Scale of the page thumbnails in the page organizer (1.0: 72 dpi)."
  :type 'number :group 'office-reader)

(defvar-local office-reader-pdf-organizer--marked nil
  "0-based pages marked in the page organizer.")

(defun office-reader-pdf-organizer--insert-cell (page images)
  "Insert the cell of 0-based PAGE: its thumbnail when IMAGES, then its number."
  (let* ((marked (memq page office-reader-pdf-organizer--marked))
         (start (point)))
    (if images
        (let ((data (office-reader-pdf-panel--in-source
                      (office-reader--render-data page office-reader-pdf-organizer-scale 0
                                                  office-reader--dark-p 1.0))))
          (insert (propertize " " 'display
                              (apply #'create-image (cdr data) (car data) t :margin 3
                                     (and marked '(:background "orange"))))))
      (insert (format "[%s]" (if marked "*" " "))))
    (insert (propertize (number-to-string (1+ page)) 'face (if marked 'bold 'shadow)) " ")
    (add-text-properties start (point)
                         (list 'office-reader-page page 'mouse-face 'highlight
                               'help-echo (format "Page %d" (1+ page))))))

(defun office-reader-pdf-organizer--page-at (&optional position)
  "0-based page of the cell at POSITION (default point)."
  (or (get-text-property (or position (point)) 'office-reader-page)
      (and (> (or position (point)) (point-min))
           (get-text-property (1- (or position (point))) 'office-reader-page))
      (user-error "No page here")))

(defun office-reader-pdf-organizer--goto-page (page)
  "Put point on the cell of 0-based PAGE."
  (goto-char (or (text-property-any (point-min) (point-max) 'office-reader-page page)
                 (point-min))))

(defun office-reader-pdf-organizer--draw ()
  "Draw the thumbnails of the document's pages."
  (let ((inhibit-read-only t)
        (here (get-text-property (point) 'office-reader-page))
        (images (office-reader--can-display-images-p))
        (count (office-reader-pdf-panel--in-source office-reader--page-count)))
    (setq office-reader-pdf-organizer--marked
          (cl-remove-if (lambda (p) (>= p count)) office-reader-pdf-organizer--marked))
    (erase-buffer)
    (dotimes (page count)
      (office-reader-pdf-organizer--insert-cell page images))
    (office-reader-pdf-organizer--goto-page (min (or here 0) (1- count)))))

(defun office-reader-pdf-organizer--targets ()
  "1-based pages the next command acts on: the marked ones, else the one at point."
  (vconcat (mapcar #'1+ (sort (copy-sequence (or office-reader-pdf-organizer--marked
                                                 (list (office-reader-pdf-organizer--page-at))))
                              #'<))))

(defun office-reader-pdf-organizer--change (tool params &optional page)
  "Run TOOL with PARAMS, clear the marks and put point on 0-based PAGE."
  (setq office-reader-pdf-organizer--marked nil)
  (office-reader-pdf-panel--run tool params)
  (when page (office-reader-pdf-organizer--goto-page page)))

(defun office-reader-pdf-organizer-visit ()
  "Show the page at point."
  (interactive)
  (office-reader-pdf-panel--show-page (1+ (office-reader-pdf-organizer--page-at))))

(defun office-reader-pdf-organizer-mark ()
  "Mark the page at point, or unmark it, and go to the next page."
  (interactive)
  (let ((page (office-reader-pdf-organizer--page-at)))
    (setq office-reader-pdf-organizer--marked
          (if (memq page office-reader-pdf-organizer--marked)
              (delq page office-reader-pdf-organizer--marked)
            (cons page office-reader-pdf-organizer--marked)))
    (office-reader-pdf-organizer--draw)
    (office-reader-pdf-organizer--goto-page (min (1+ page) (1- (office-reader-pdf-panel--in-source
                                                                  office-reader--page-count))))))

(defun office-reader-pdf-organizer-unmark-all ()
  "Unmark every page."
  (interactive)
  (setq office-reader-pdf-organizer--marked nil)
  (office-reader-pdf-organizer--draw))

(defun office-reader-pdf-organizer-next ()
  "Go to the next page cell."
  (interactive)
  (office-reader-pdf-organizer--goto-page
   (min (1+ (office-reader-pdf-organizer--page-at))
        (1- (office-reader-pdf-panel--in-source office-reader--page-count)))))

(defun office-reader-pdf-organizer-previous ()
  "Go to the previous page cell."
  (interactive)
  (office-reader-pdf-organizer--goto-page (max 0 (1- (office-reader-pdf-organizer--page-at)))))

(defun office-reader-pdf-organizer-delete ()
  "Delete the marked pages, or the page at point."
  (interactive)
  (let ((page (office-reader-pdf-organizer--page-at)))
    (office-reader-pdf-organizer--change "page_delete" (list :pages (office-reader-pdf-organizer--targets))
                                         page)))

(defun office-reader-pdf-organizer-rotate (degrees)
  "Rotate the marked pages, or the page at point, by DEGREES (90: clockwise)."
  (interactive "p")
  (let ((page (office-reader-pdf-organizer--page-at)))
    (office-reader-pdf-organizer--change
     "page_rotate" (list :pages (office-reader-pdf-organizer--targets)
                         :degrees (if (memq degrees '(90 -90 180)) degrees 90))
     page)))

(defun office-reader-pdf-organizer-rotate-back ()
  "Rotate the marked pages, or the page at point, a quarter turn counter-clockwise."
  (interactive)
  (office-reader-pdf-organizer-rotate -90))

(defun office-reader-pdf-organizer-extract (file)
  "Copy the marked pages, or the page at point, into the new PDF FILE."
  (interactive (list (expand-file-name (read-file-name "Extract pages to: " nil nil nil nil))))
  (office-reader-pdf-panel--in-source
    (office-reader--require-editing))
  (office-reader-pdf-panel--read "page_extract"
                                 (list :pages (office-reader-pdf-organizer--targets) :out file))
  (message "Extracted to %s" file))

(defun office-reader-pdf-organizer-insert-blank ()
  "Insert a blank page after the page at point."
  (interactive)
  (let ((page (1+ (office-reader-pdf-organizer--page-at))))
    (office-reader-pdf-organizer--change "page_insert_blank" (list :at (1+ page)) page)))

(defun office-reader-pdf-organizer-insert-file (file)
  "Insert the pages of the PDF FILE after the page at point."
  (interactive (list (expand-file-name (read-file-name "Insert pages from PDF: "))))
  (let ((page (1+ (office-reader-pdf-organizer--page-at))))
    (office-reader-pdf-organizer--change "page_insert_file" (list :path file :at (1+ page)) page)))

(defun office-reader-pdf-organizer--move-to (to)
  "Move the marked pages, or the page at point, so the first lands on 0-based TO."
  (let* ((count (office-reader-pdf-panel--in-source office-reader--page-count))
         (target (max 0 (min (1- count) to))))
    (office-reader-pdf-organizer--change
     "page_move" (list :pages (office-reader-pdf-organizer--targets) :to (1+ target)) target)))

(defun office-reader-pdf-organizer-move-left ()
  "Move the marked pages, or the page at point, one place earlier."
  (interactive)
  (office-reader-pdf-organizer--move-to
   (1- (1- (aref (office-reader-pdf-organizer--targets) 0)))))

(defun office-reader-pdf-organizer-move-right ()
  "Move the marked pages, or the page at point, one place later."
  (interactive)
  (office-reader-pdf-organizer--move-to (aref (office-reader-pdf-organizer--targets) 0)))

(defun office-reader-pdf-organizer-drag (event)
  "Move the page where the drag EVENT started to where it ended."
  (interactive "e")
  (let* ((start (posn-point (event-start event)))
         (end (posn-point (event-end event))))
    (unless (and (numberp start) (numberp end)) (user-error "Drag from one page to another"))
    (let ((from (office-reader-pdf-organizer--page-at start))
          (to (office-reader-pdf-organizer--page-at end)))
      (when (/= from to)
        (setq office-reader-pdf-organizer--marked (list from))
        (office-reader-pdf-organizer--move-to to)))))

(defun office-reader-pdf-organizer-click (event)
  "Put point on the page clicked in EVENT."
  (interactive "e")
  (mouse-set-point event))

(defvar-keymap office-reader-pdf-organizer-mode-map
  :doc "Keys of the page organizer."
  :parent special-mode-map
  "RET" #'office-reader-pdf-organizer-visit
  "<double-mouse-1>" #'office-reader-pdf-organizer-visit
  "<mouse-1>" #'office-reader-pdf-organizer-click
  "<drag-mouse-1>" #'office-reader-pdf-organizer-drag
  "m" #'office-reader-pdf-organizer-mark
  "SPC" #'office-reader-pdf-organizer-mark
  "U" #'office-reader-pdf-organizer-unmark-all
  "d" #'office-reader-pdf-organizer-delete
  "r" #'office-reader-pdf-organizer-rotate
  "R" #'office-reader-pdf-organizer-rotate-back
  "e" #'office-reader-pdf-organizer-extract
  "i" #'office-reader-pdf-organizer-insert-blank
  "I" #'office-reader-pdf-organizer-insert-file
  "M-<left>" #'office-reader-pdf-organizer-move-left
  "M-<right>" #'office-reader-pdf-organizer-move-right
  "n" #'office-reader-pdf-organizer-next
  "p" #'office-reader-pdf-organizer-previous
  "<right>" #'office-reader-pdf-organizer-next
  "<left>" #'office-reader-pdf-organizer-previous
  "g" #'office-reader-pdf-panel--redraw)

(define-derived-mode office-reader-pdf-organizer-mode special-mode "PDF-Pages"
  "Page thumbnails of a PDF: mark, move by keys or drag, delete, rotate, extract, insert."
  (setq truncate-lines nil
        header-line-format
        '(:eval (format " Page %s of %d%s"
                        (condition-case nil (1+ (office-reader-pdf-organizer--page-at)) (error "-"))
                        (office-reader-pdf-panel--in-source office-reader--page-count)
                        (if office-reader-pdf-organizer--marked
                            (format "   %d marked" (length office-reader-pdf-organizer--marked))
                          "")))))

(defun office-reader-pdf-page-organizer ()
  "Show the pages as a grid of thumbnails to mark, move, delete, rotate, extract and insert."
  (interactive)
  (office-reader--require-doc)
  (let ((source (current-buffer))
        (buffer (get-buffer-create (format "*Pages of %s*" (buffer-name))))
        (page (office-reader-current-page)))
    (with-current-buffer buffer
      (office-reader-pdf-organizer-mode)
      (setq office-reader-pdf-panel--source source
            office-reader-pdf-panel--redraw #'office-reader-pdf-organizer--draw)
      (office-reader-pdf-organizer--draw)
      (office-reader-pdf-organizer--goto-page page))
    (pop-to-buffer buffer)
    buffer))

(provide 'office-reader-pdf-panels)
;;; office-reader-pdf-panels.el ends here
