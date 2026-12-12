;;; office-reader-deck-panes.el --- Side panes of the deck editor  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Panes beside the slide, each a buffer in a right-hand side window that
;; follows the deck: it is refilled whenever the deck's slide, selection or
;; contents change.  deckcraft's own editor has the same panes:
;;
;; - Comments: every comment of the deck, with reply, resolve and delete;
;;   also the target of the comment commands from the slide's markers.
;; - Animations (`animation.get'): the slide's animations in play order, with
;;   reorder, timing and removal.
;; - Selection (`selection.select'): the slide's objects, with show/hide,
;;   rename and select.
;; - Properties: position, size, fill, line and text of the selected shape, or
;;   the layout, background and transition of the slide when none is selected.
;;
;; Every edit goes through the engine command of the same name as in the
;; ribbon, so it is one undo step and the panes follow it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'office-reader-core)

(defvar office-reader-engine-overrides)
(defvar office-reader-deck--comment-index)
(defvar office-reader-deck--click-point)
(defvar office-reader-deck--px-per-pt)
(declare-function office-reader-deck--exec "office-reader-deck")
(declare-function office-reader-deck--doc "office-reader-deck")
(declare-function office-reader-deck--require-editing "office-reader-deck")
(declare-function office-reader-deck-goto "office-reader-deck")
(declare-function office-reader-deck--slide-shapes "office-reader-deck")
(declare-function office-reader-deck--selected-ids "office-reader-deck")
(declare-function office-reader-deck--current "office-reader-deck")
(declare-function office-reader-deck-dyn-set-selection "office-reader-deck-dyn")

(defcustom office-reader-deck-pane-width 0.32
  "Width of the side panes as a fraction of the frame."
  :type 'number)

;;;; Pane buffers

(defvar-local office-reader-deck--side-panes nil
  "In a deck buffer: alist of pane kind to its buffer.")
(defvar-local office-reader-deck-pane--deck nil "In a pane buffer: the deck it follows.")
(defvar-local office-reader-deck-pane--fill nil
  "In a pane buffer: function that fills it from the deck, called in the pane.")

(defun office-reader-deck-pane--live-p (buffer)
  "Non-nil when BUFFER is a live pane buffer."
  (and (bufferp buffer) (buffer-live-p buffer)))

(defmacro office-reader-deck-pane--in-deck (&rest body)
  "Run BODY in the deck a pane buffer follows."
  (declare (indent 0))
  `(progn
     (unless (buffer-live-p office-reader-deck-pane--deck)
       (user-error "The presentation of this pane is closed"))
     (with-current-buffer office-reader-deck-pane--deck ,@body)))

(defun office-reader-deck-pane--refill (buffer)
  "Refill the pane BUFFER, keeping the line point is on."
  (with-current-buffer buffer
    (let ((line (line-number-at-pos)) (column (current-column)))
      (funcall office-reader-deck-pane--fill)
      (goto-char (point-min))
      (forward-line (1- line))
      (move-to-column column))))

(defun office-reader-deck-panes-refresh ()
  "Refill the side panes of the current deck."
  (setq office-reader-deck--side-panes
        (cl-remove-if-not (lambda (pane) (office-reader-deck-pane--live-p (cdr pane)))
                          office-reader-deck--side-panes))
  (dolist (pane office-reader-deck--side-panes)
    (office-reader-deck-pane--refill (cdr pane))))

(defun office-reader-deck-panes-kill ()
  "Kill the side panes of the current deck."
  (dolist (pane office-reader-deck--side-panes)
    (when (office-reader-deck-pane--live-p (cdr pane))
      (kill-buffer (cdr pane))))
  (setq office-reader-deck--side-panes nil))

(defun office-reader-deck-pane-open (kind title mode fill)
  "Show the pane KIND called TITLE beside the deck, in MODE, filled by FILL.
FILL runs in the pane buffer.  Returns the pane's buffer; point goes there."
  (office-reader-deck--doc)
  (let* ((deck (current-buffer))
         (buf (or (let ((b (alist-get kind office-reader-deck--side-panes)))
                    (and (office-reader-deck-pane--live-p b) b))
                  (get-buffer-create (format "*Deck %s: %s*" title (buffer-name deck))))))
    (with-current-buffer buf
      (unless (derived-mode-p mode)
        (funcall mode))
      (setq office-reader-deck-pane--deck deck
            office-reader-deck-pane--fill fill)
      (funcall fill))
    (setf (alist-get kind office-reader-deck--side-panes) buf)
    (select-window
     (display-buffer-in-side-window
      buf `((side . right) (slot . 0) (window-width . ,office-reader-deck-pane-width))))
    buf))

(defun office-reader-deck-pane-close ()
  "Close the pane buffer and its window."
  (interactive)
  (let ((deck office-reader-deck-pane--deck)
        (buf (current-buffer)))
    (when (buffer-live-p deck)
      (with-current-buffer deck
        (setq office-reader-deck--side-panes
              (cl-remove buf office-reader-deck--side-panes :key #'cdr))))
    (quit-window t)))

(defun office-reader-deck-pane--run (id &optional params)
  "Run engine command ID with PARAMS in the deck of this pane."
  (office-reader-deck-pane--in-deck
    (office-reader-execute id params)))

(defvar-keymap office-reader-deck-pane-mode-map
  :doc "Keys shared by the deck's list panes."
  "q" #'office-reader-deck-pane-close
  "g" #'office-reader-deck-pane-refresh)

(defun office-reader-deck-pane-refresh ()
  "Refill this pane from the deck."
  (interactive)
  (office-reader-deck-pane--refill (current-buffer)))

(define-derived-mode office-reader-deck-list-pane-mode tabulated-list-mode "Deck-Pane"
  "Base mode of the deck's list panes."
  (setq tabulated-list-padding 1))

(define-key office-reader-deck-list-pane-mode-map "q" #'office-reader-deck-pane-close)
(define-key office-reader-deck-list-pane-mode-map "g" #'office-reader-deck-pane-refresh)

(defun office-reader-deck-pane--entry-at-point ()
  "The tabulated-list id (a plist) of the line at point."
  (or (tabulated-list-get-id) (user-error "Nothing here")))

(defun office-reader-deck-pane--fill-list (format entries)
  "Show ENTRIES under the column FORMAT in the current pane buffer."
  (setq tabulated-list-format format
        tabulated-list-entries entries)
  (tabulated-list-init-header)
  (tabulated-list-print t))

;;;; Comments

(defun office-reader-deck-comments--all ()
  "Every comment of the deck as plists (:slide :index :comment), in deck order."
  (cl-loop for slide below office-reader--page-count
           append (cl-loop for comment in (office-reader-deck--exec "comment.list" (list :slide slide))
                           for index from 0
                           collect (list :slide slide :index index :comment comment))))

(defun office-reader-deck-comments--text (comment)
  "One-line text of COMMENT with its replies."
  (let ((replies (plist-get comment :replies)))
    (concat (replace-regexp-in-string "\n" " " (or (plist-get comment :text) ""))
            (mapconcat (lambda (r) (format "  > %s: %s" (or (plist-get r :author) "")
                                           (replace-regexp-in-string "\n" " " (or (plist-get r :text) ""))))
                       replies ""))))

(defun office-reader-deck-comments--fill ()
  "Fill the comments pane."
  (let ((entries (office-reader-deck-pane--in-deck (office-reader-deck-comments--all))))
    (office-reader-deck-pane--fill-list
     [("Slide" 5 nil) ("Author" 14 t) ("State" 9 nil) ("Comment" 0 nil)]
     (mapcar (lambda (e)
               (let ((c (plist-get e :comment)))
                 (list e (vector (number-to-string (1+ (plist-get e :slide)))
                                 (or (plist-get c :author) "")
                                 (if (plist-get c :resolved) "resolved" "open")
                                 (office-reader-deck-comments--text c)))))
             entries))))

(defun office-reader-deck-comments--show (entry)
  "Make the comment ENTRY the current one in its deck, on its slide."
  (office-reader-deck-pane--in-deck
    (office-reader-deck-goto (plist-get entry :slide))
    (setq office-reader-deck--comment-index (plist-get entry :index))))

(defun office-reader-deck-comments-visit ()
  "Show the comment at point on its slide."
  (interactive)
  (let ((entry (office-reader-deck-pane--entry-at-point)))
    (office-reader-deck-comments--show entry)
    (message "%s" (plist-get (plist-get entry :comment) :text))))

(defun office-reader-deck-comments-reply ()
  "Reply to the comment at point."
  (interactive)
  (let ((entry (office-reader-deck-pane--entry-at-point)))
    (office-reader-deck-comments--show entry)
    (office-reader-deck-pane--run "comment.reply"
                                  (list :index (plist-get entry :index)
                                        :text (read-string "Reply: ")))))

(defun office-reader-deck-comments-resolve ()
  "Resolve the comment thread at point, or reopen it when it is resolved."
  (interactive)
  (let ((entry (office-reader-deck-pane--entry-at-point)))
    (office-reader-deck-comments--show entry)
    (office-reader-deck-pane--run
     "comment.resolve"
     (list :index (plist-get entry :index)
           :resolved (if (plist-get (plist-get entry :comment) :resolved) :false t)))))

(defun office-reader-deck-comments-delete ()
  "Delete the comment at point."
  (interactive)
  (let ((entry (office-reader-deck-pane--entry-at-point)))
    (office-reader-deck-comments--show entry)
    (office-reader-deck-pane--run "comment.delete" (list :index (plist-get entry :index)))))

(defun office-reader-deck-comments-add ()
  "Add a comment to the current slide of the deck."
  (interactive)
  (office-reader-deck-pane--in-deck (call-interactively #'office-reader-deck-comment-add)))

(defvar-keymap office-reader-deck-comments-mode-map
  :doc "Keys of the comments pane."
  :parent office-reader-deck-pane-mode-map
  "RET" #'office-reader-deck-comments-visit
  "r" #'office-reader-deck-comments-reply
  "x" #'office-reader-deck-comments-resolve
  "d" #'office-reader-deck-comments-delete
  "a" #'office-reader-deck-comments-add)

(define-derived-mode office-reader-deck-comments-mode office-reader-deck-list-pane-mode "Deck-Comments"
  "Pane listing the comments of a presentation.")

(defun office-reader-deck-comments-pane ()
  "Open the comments pane beside the slide."
  (interactive)
  (office-reader-deck-pane-open 'comments "Comments" #'office-reader-deck-comments-mode
                                #'office-reader-deck-comments--fill))

;;;; Comment commands (the engine rows with a comment target)

(defun office-reader-deck-comment--choose (&optional index)
  "Index of the comment on the current slide to act on: INDEX, the one pointed at, or a choice."
  (or index office-reader-deck--comment-index
      (let* ((comments (office-reader-deck--exec "comment.list"
                                                 (list :slide (office-reader-deck--current))))
             (choices (cl-loop for c in comments for i from 0
                               collect (cons (format "%d. %s: %s" (1+ i) (plist-get c :author)
                                                     (plist-get c :text))
                                             i))))
        (unless choices
          (user-error "No comments on this slide"))
        (cdr (assoc (completing-read "Comment: " choices nil t) choices)))))

(defun office-reader-deck-comment-add (text)
  "Add a comment with TEXT to the current slide, at the last right-click or the corner."
  (interactive "sComment: ")
  (office-reader-deck--require-editing)
  (let ((point office-reader-deck--click-point))
    (office-reader-execute
     "comment.add"
     (append (list :text text)
             (and point (list :x (/ (car point) office-reader-deck--px-per-pt)
                              :y (/ (cdr point) office-reader-deck--px-per-pt)))))
    (setq office-reader-deck--click-point nil)))

(defun office-reader-deck-comment-reply (text)
  "Reply with TEXT to the comment pointed at on the slide."
  (interactive "sReply: ")
  (office-reader-deck--require-editing)
  (office-reader-execute "comment.reply"
                         (list :index (office-reader-deck-comment--choose) :text text)))

(defun office-reader-deck-comment-delete ()
  "Delete the comment pointed at on the slide."
  (interactive)
  (office-reader-deck--require-editing)
  (let ((index (office-reader-deck-comment--choose)))
    (setq office-reader-deck--comment-index nil)
    (office-reader-execute "comment.delete" (list :index index))))

(defun office-reader-deck-comment-resolve ()
  "Resolve the comment thread pointed at on the slide."
  (interactive)
  (office-reader-deck--require-editing)
  (office-reader-execute "comment.resolve" (list :index (office-reader-deck-comment--choose))))

(defun office-reader-deck-comment--step (id)
  "Run comment.next or comment.prev (ID), then show that comment."
  (let* ((raw (office-reader-deck--exec id (list :slide (office-reader-deck--current)
                                                 :index office-reader-deck--comment-index)))
         (slide (plist-get raw :slide)))
    (when slide
      (office-reader-deck-goto slide)
      (setq office-reader-deck--comment-index (plist-get raw :index))
      (message "%s" (plist-get raw :text)))))

(defun office-reader-deck-comment-next ()
  "Show the next comment of the deck."
  (interactive)
  (office-reader-deck-comment--step "comment.next"))

(defun office-reader-deck-comment-prev ()
  "Show the previous comment of the deck."
  (interactive)
  (office-reader-deck-comment--step "comment.prev"))

(defun office-reader-deck-panes--override (id command)
  "Run COMMAND for the deck engine command ID."
  (setf (alist-get id (alist-get 'deck office-reader-engine-overrides) nil nil #'equal) command))

(dolist (entry '(("comment.add" . office-reader-deck-comment-add)
                 ("comment.reply" . office-reader-deck-comment-reply)
                 ("comment.delete" . office-reader-deck-comment-delete)
                 ("comment.resolve" . office-reader-deck-comment-resolve)
                 ("comment.list" . office-reader-deck-comments-pane)
                 ("comment.next" . office-reader-deck-comment-next)
                 ("comment.prev" . office-reader-deck-comment-prev)))
  (office-reader-deck-panes--override (car entry) (cdr entry)))

(provide 'office-reader-deck-panes)
;;; office-reader-deck-panes.el ends here
