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

(defvar-local office-reader-deck-pane--keep-line t
  "Non-nil when refilling the pane keeps point on the line it was on.")

(defun office-reader-deck-pane--refill (buffer)
  "Refill the pane BUFFER, keeping the line point is on."
  (with-current-buffer buffer
    (let ((line (line-number-at-pos)) (column (current-column)))
      (funcall office-reader-deck-pane--fill)
      (when office-reader-deck-pane--keep-line
        (goto-char (point-min))
        (forward-line (1- line))
        (move-to-column column)))))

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

(defun office-reader-deck-pane-open (kind title mode fill &optional same-window)
  "Show the pane KIND called TITLE beside the deck, in MODE, filled by FILL.
FILL runs in the pane buffer.  With SAME-WINDOW the pane replaces the
deck's window instead of opening beside it.  Returns the pane's buffer;
point goes there."
  (office-reader-deck--doc)
  (let* ((deck (current-buffer))
         (buf (or (let ((b (alist-get kind office-reader-deck--side-panes)))
                    (and (office-reader-deck-pane--live-p b) b))
                  (get-buffer-create (format "*Deck %s: %s*" title (buffer-name deck))))))
    (with-current-buffer buf
      (unless (derived-mode-p mode)
        (funcall mode))
      (setq office-reader-deck-pane--deck deck
            office-reader-deck-pane--fill fill))
    (setf (alist-get kind office-reader-deck--side-panes) buf)
    (if same-window
        (pop-to-buffer-same-window buf)
      (select-window
       (display-buffer-in-side-window
        buf `((side . right) (slot . 0) (window-width . ,office-reader-deck-pane-width)))))
    (with-current-buffer buf
      (funcall fill))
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
  (let* ((raw (office-reader-deck--exec
               id (append (list :slide (office-reader-deck--current))
                          (and office-reader-deck--comment-index
                               (list :index office-reader-deck--comment-index)))))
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

;;;; Animations (animation.get)

(defconst office-reader-deck-animations--starts '("onClick" "withPrevious" "afterPrevious")
  "Start modes of an animation, in the order the pane cycles through them.")

(defun office-reader-deck-animations--shape-names ()
  "Alist of shape id to name on the current slide."
  (mapcar (lambda (s) (cons (plist-get s :id) (plist-get s :name))) (office-reader-deck--slide-shapes)))

(defun office-reader-deck-animations--fill ()
  "Fill the animations pane with the current slide's animations in play order."
  (let* ((rows (office-reader-deck-pane--in-deck
                 (let ((names (office-reader-deck-animations--shape-names)))
                   (cl-loop for a in (office-reader-deck--exec "animation.get")
                            for i from 0
                            collect (list (list :index i :shape (plist-get a :shape))
                                          (vector (number-to-string (1+ i))
                                                  (format "%s %s" (or (plist-get a :effect) "")
                                                          (or (plist-get a :option) ""))
                                                  (or (plist-get a :class) "")
                                                  (or (cdr (assq (plist-get a :shape) names)) "?")
                                                  (or (plist-get a :start) "")
                                                  (number-to-string (or (plist-get a :durationMs) 0))
                                                  (number-to-string (or (plist-get a :delayMs) 0)))))))))
    (office-reader-deck-pane--fill-list
     [("#" 3 nil) ("Effect" 16 nil) ("Class" 9 nil) ("Shape" 20 nil)
      ("Start" 14 nil) ("ms" 6 nil) ("Delay" 6 nil)]
     rows)))

(defun office-reader-deck-animations--index ()
  "Animation index of the line at point."
  (plist-get (office-reader-deck-pane--entry-at-point) :index))

(defun office-reader-deck-animations-select ()
  "Select the shape the animation at point belongs to."
  (interactive)
  (let ((shape (plist-get (office-reader-deck-pane--entry-at-point) :shape)))
    (office-reader-deck-pane--run "selection.select" (list :ids (vector shape)))))

(defun office-reader-deck-animations--move (delta)
  "Move the animation at point DELTA places in the play order."
  (let ((index (office-reader-deck-animations--index)))
    (office-reader-deck-pane--run "animation.move" (list :index index :to (max 0 (+ index delta))))
    (forward-line delta)))

(defun office-reader-deck-animations-earlier ()
  "Play the animation at point one place earlier."
  (interactive)
  (office-reader-deck-animations--move -1))

(defun office-reader-deck-animations-later ()
  "Play the animation at point one place later."
  (interactive)
  (office-reader-deck-animations--move 1))

(defun office-reader-deck-animations-cycle-start ()
  "Change how the animation at point starts: on click, with previous, after previous."
  (interactive)
  (let* ((index (office-reader-deck-animations--index))
         (current (aref (tabulated-list-get-entry) 4))
         (next (or (cadr (member current office-reader-deck-animations--starts))
                   (car office-reader-deck-animations--starts))))
    (office-reader-deck-pane--run "animation.timing" (list :index index :start next))))

(defun office-reader-deck-animations-set-duration (ms)
  "Set the duration of the animation at point to MS milliseconds."
  (interactive (list (read-number "Duration (ms): "
                                  (string-to-number (aref (tabulated-list-get-entry) 5)))))
  (office-reader-deck-pane--run "animation.timing"
                                (list :index (office-reader-deck-animations--index) :duration ms)))

(defun office-reader-deck-animations-set-delay (ms)
  "Set the delay of the animation at point to MS milliseconds."
  (interactive (list (read-number "Delay (ms): "
                                  (string-to-number (aref (tabulated-list-get-entry) 6)))))
  (office-reader-deck-pane--run "animation.timing"
                                (list :index (office-reader-deck-animations--index) :delay ms)))

(defun office-reader-deck-animations-remove ()
  "Remove the animation at point."
  (interactive)
  (office-reader-deck-pane--run "animation.remove" (list :index (office-reader-deck-animations--index))))

(defun office-reader-deck-animations-add ()
  "Add an animation, chosen from the gallery, to the selected shapes."
  (interactive)
  (let* ((gallery (office-reader-deck-pane--in-deck (office-reader-deck--exec "animation.list")))
         (choices (mapcar (lambda (g) (cons (format "%s (%s)" (plist-get g :label) (plist-get g :class)) g))
                          gallery))
         (pick (cdr (assoc (completing-read "Animation: " choices nil t) choices))))
    (office-reader-deck-pane--run "animation.add" (list :effect (plist-get pick :id)
                                                        :class (plist-get pick :class)))))

(defvar-keymap office-reader-deck-animations-mode-map
  :doc "Keys of the animation pane."
  :parent office-reader-deck-pane-mode-map
  "RET" #'office-reader-deck-animations-select
  "u" #'office-reader-deck-animations-earlier
  "d" #'office-reader-deck-animations-later
  "s" #'office-reader-deck-animations-cycle-start
  "t" #'office-reader-deck-animations-set-duration
  "l" #'office-reader-deck-animations-set-delay
  "x" #'office-reader-deck-animations-remove
  "a" #'office-reader-deck-animations-add)

(define-derived-mode office-reader-deck-animations-mode office-reader-deck-list-pane-mode "Deck-Animations"
  "Pane listing the animations of the current slide in play order.")

(defun office-reader-deck-animations-pane ()
  "Open the animation pane beside the slide."
  (interactive)
  (office-reader-deck-pane-open 'animations "Animations" #'office-reader-deck-animations-mode
                                #'office-reader-deck-animations--fill))

;;;; Selection pane

(defun office-reader-deck-selection--fill ()
  "Fill the selection pane with the slide's shapes, front to back."
  (let ((rows (office-reader-deck-pane--in-deck
                (let ((selected (office-reader-deck--selected-ids)))
                  (cl-loop for s in (reverse (office-reader-deck--slide-shapes))
                           for id = (plist-get s :id)
                           for detail = (plist-get (office-reader-deck--exec "shape.inspect" (list :id id))
                                                   :shape)
                           collect (list (list :id id :hidden (plist-get detail :hidden)
                                               :locked (plist-get detail :locked))
                                         (vector (if (memq id selected) "●" "")
                                                 (or (plist-get s :name) "")
                                                 (or (plist-get s :kind) "")
                                                 (if (plist-get detail :hidden) "hidden" "shown")
                                                 (if (plist-get detail :locked) "locked" ""))))))))
    (office-reader-deck-pane--fill-list
     [("" 2 nil) ("Name" 24 nil) ("Kind" 12 nil) ("Visible" 8 nil) ("Lock" 6 nil)]
     rows)))

(defun office-reader-deck-selection--id ()
  "Shape id of the line at point."
  (plist-get (office-reader-deck-pane--entry-at-point) :id))

(defun office-reader-deck-selection-select ()
  "Select the shape at point on the slide."
  (interactive)
  (office-reader-deck-pane--run "selection.select" (list :ids (vector (office-reader-deck-selection--id)))))

(defun office-reader-deck-selection-toggle-visible ()
  "Show the shape at point if hidden, hide it otherwise."
  (interactive)
  (let ((entry (office-reader-deck-pane--entry-at-point)))
    (office-reader-deck-pane--run "shape.visible"
                                  (list :ids (vector (plist-get entry :id))
                                        :visible (if (plist-get entry :hidden) t :false)))))

(defun office-reader-deck-selection-toggle-lock ()
  "Lock the shape at point, or unlock it."
  (interactive)
  (office-reader-deck-pane--run "shape.lock" (list :ids (vector (office-reader-deck-selection--id)))))

(defun office-reader-deck-selection-rename (name)
  "Rename the shape at point to NAME."
  (interactive (list (read-string "Name: " (aref (tabulated-list-get-entry) 1))))
  (office-reader-deck-pane--run "shape.rename" (list :id (office-reader-deck-selection--id) :name name)))

(defun office-reader-deck-selection-forward ()
  "Bring the shape at point one step forward."
  (interactive)
  (office-reader-deck-pane--run "arrange.bringForward" (list :ids (vector (office-reader-deck-selection--id))))
  (forward-line -1))

(defun office-reader-deck-selection-backward ()
  "Send the shape at point one step backward."
  (interactive)
  (office-reader-deck-pane--run "arrange.sendBackward" (list :ids (vector (office-reader-deck-selection--id))))
  (forward-line 1))

(defun office-reader-deck-selection-show-all ()
  "Show every shape on the slide."
  (interactive)
  (office-reader-deck-pane--run "selection.showAll"))

(defun office-reader-deck-selection-hide-all ()
  "Hide every shape on the slide."
  (interactive)
  (office-reader-deck-pane--run "selection.hideAll"))

(defvar-keymap office-reader-deck-selection-mode-map
  :doc "Keys of the selection pane."
  :parent office-reader-deck-pane-mode-map
  "RET" #'office-reader-deck-selection-select
  "v" #'office-reader-deck-selection-toggle-visible
  "L" #'office-reader-deck-selection-toggle-lock
  "r" #'office-reader-deck-selection-rename
  "u" #'office-reader-deck-selection-forward
  "d" #'office-reader-deck-selection-backward
  "S" #'office-reader-deck-selection-show-all
  "H" #'office-reader-deck-selection-hide-all)

(define-derived-mode office-reader-deck-selection-mode office-reader-deck-list-pane-mode "Deck-Selection"
  "Pane listing the shapes of the current slide, front to back.")

(defun office-reader-deck-selection-pane ()
  "Open the selection pane beside the slide."
  (interactive)
  (office-reader-deck-pane-open 'selection "Selection" #'office-reader-deck-selection-mode
                                #'office-reader-deck-selection--fill))

;;;; Properties

(require 'wid-edit)

(defvar-local office-reader-deck-properties--fields nil
  "In the properties pane: list of (NAME WIDGET ORIGINAL APPLY) for the fields shown.")

(defun office-reader-deck-properties--field (name label value apply)
  "Add the field NAME labelled LABEL with VALUE; APPLY gets the new text when it changed."
  (widget-insert (format "%-12s " label))
  (let ((widget (widget-create 'editable-field :size 18 :format "%v\n" (or value ""))))
    (push (list name widget (or value "") apply) office-reader-deck-properties--fields)))

(defun office-reader-deck-properties--exec (id &optional params)
  "Engine command ID with PARAMS run in the deck of this pane; the parsed result."
  (office-reader-deck-pane--in-deck (office-reader-deck--exec id params)))

(defun office-reader-deck-properties--shapes ()
  "Shapes of the deck's current slide."
  (office-reader-deck-pane--in-deck (office-reader-deck--slide-shapes)))

(defun office-reader-deck-properties--number (text what)
  "TEXT as a number, or a user error naming WHAT."
  (let ((n (and (string-match-p "\\`-?[0-9]+\\(\\.[0-9]*\\)?\\'" (string-trim text))
                (string-to-number text))))
    (or n (user-error "%s must be a number, not \"%s\"" what text))))

(defun office-reader-deck-properties--geometry (id)
  "Fields for position, size and rotation of shape ID, from its engine box."
  (let* ((detail (plist-get (office-reader-deck-properties--exec "shape.inspect" (list :id id)) :shape))
         (xfrm (plist-get detail :xfrm)))
    (dolist (spec '((:x "X (pt)") (:y "Y (pt)") (:w "Width (pt)") (:h "Height (pt)")))
      (let ((key (car spec)) (label (cadr spec)))
        (office-reader-deck-properties--field
         key label (format "%g" (or (plist-get xfrm key) 0))
         (lambda (text)
           (office-reader-deck-pane--run
            "shape.sizePosition"
            (list key (office-reader-deck-properties--number text label) :ids (vector id)))))))
    (office-reader-deck-properties--field
     :rot "Rotation" (format "%g" (or (plist-get xfrm :rot) 0.0))
     (lambda (text)
       (office-reader-deck-pane--run
        "shape.sizePosition"
        (list :rot (office-reader-deck-properties--number text "Rotation") :ids (vector id)))))
    detail))

(defun office-reader-deck-properties--shape-fields (ids)
  "Fields for the selected shapes IDS (a list)."
  (let* ((id (car ids))
         (ids-vector (vconcat ids))
         (summary (cl-find id (office-reader-deck-properties--shapes) :key (lambda (s) (plist-get s :id))))
         detail)
    (widget-insert (propertize (if (cdr ids) (format "%d shapes selected\n" (length ids))
                                 (format "%s (%s)\n" (plist-get summary :name) (plist-get summary :kind)))
                               'face 'bold))
    (office-reader-deck-properties--geometry id)
    (office-reader-deck-properties--field
     :name "Name" (plist-get summary :name)
     (lambda (text) (office-reader-deck-pane--run "shape.rename" (list :id id :name text))))
    (setq detail (plist-get (office-reader-deck-properties--exec "shape.inspect" (list :id id)) :shape))
    (office-reader-deck-properties--field
     :fill "Fill" (let ((fill (plist-get summary :fill))) (if (equal fill "gradient") "" fill))
     (lambda (text)
       (office-reader-deck-pane--run
        "shape.fill" (if (member text '("none" ""))
                         (list :none t :ids ids-vector)
                       (list :color text :ids ids-vector)))))
    (office-reader-deck-properties--field
     :line-color "Line colour"
     (if (equal (plist-get (plist-get (plist-get detail :line) :fill) :kind) "none") "none" "")
     (lambda (text)
       (office-reader-deck-pane--run
        "shape.line" (if (member text '("none" ""))
                         (list :none t :ids ids-vector)
                       (list :color text :ids ids-vector)))))
    (office-reader-deck-properties--field
     :line-width "Line width"
     (let ((w (plist-get (plist-get detail :line) :width))) (and w (format "%g" w)))
     (lambda (text)
       (office-reader-deck-pane--run
        "shape.line" (list :width (office-reader-deck-properties--number text "Line width")
                           :ids ids-vector))))
    (when (and (null (cdr ids)) (plist-get summary :text))
      (office-reader-deck-properties--field
       :text "Text" (replace-regexp-in-string "\n" " / " (plist-get summary :text))
       (lambda (text)
         (office-reader-deck-pane--run
          "text.set" (list :id id :text (replace-regexp-in-string " / " "\n" text))))))))

(defun office-reader-deck-properties--slide-fields ()
  "Fields for the current slide: layout, background and transition."
  (let* ((slide (office-reader-deck-properties--exec "slide.inspect"))
         (document (office-reader-deck-properties--exec "document.inspect")))
    (widget-insert (propertize (format "Slide %d\n" (1+ (plist-get slide :index))) 'face 'bold))
    (office-reader-deck-properties--field
     :layout "Layout" (plist-get slide :layout)
     (lambda (text)
       (let ((names (mapcar (lambda (l) (plist-get l :name)) (plist-get document :layouts))))
         (unless (member text names)
           (user-error "Layout must be one of: %s" (string-join names ", ")))
         (office-reader-deck-pane--run "slide.layout" (list :layout text)))))
    (office-reader-deck-properties--field
     :background "Background" (plist-get slide :background)
     (lambda (text) (office-reader-deck-pane--run "design.background" (list :color text))))
    (let ((transition (plist-get slide :transition)))
      (office-reader-deck-properties--field
       :transition "Transition" (plist-get transition :kind)
       (lambda (text) (office-reader-deck-pane--run "transition.set" (list :kind text))))
      (office-reader-deck-properties--field
       :duration "Duration (ms)" (and (plist-get transition :durationMs)
                                      (format "%d" (plist-get transition :durationMs)))
       (lambda (text)
         (office-reader-deck-pane--run
          "transition.timing"
          (list :duration (round (office-reader-deck-properties--number text "Duration")))))))))

(defun office-reader-deck-properties-apply ()
  "Apply the fields that were edited to the selected shapes or the slide.
The new values are read before the first command runs, since each command
refills the pane."
  (interactive)
  (let ((edits (cl-loop for field in (reverse office-reader-deck-properties--fields)
                        for text = (string-trim (widget-value (nth 1 field)))
                        unless (equal text (string-trim (nth 2 field)))
                        collect (cons (nth 3 field) text))))
    (set-buffer-modified-p nil)
    (dolist (edit edits)
      (funcall (car edit) (cdr edit)))
    (office-reader-deck-pane-refresh)))

(defun office-reader-deck-properties--fill ()
  "Fill the properties pane for the selected shape(s), or the slide when none is selected."
  (unless (buffer-modified-p)
    (let ((inhibit-read-only t)
          (position (point))
          (ids (office-reader-deck-pane--in-deck (office-reader-deck--selected-ids))))
      (let ((inhibit-modification-hooks t))   ; widget.el objects to deleting several fields at once
        (erase-buffer))
      (remove-overlays)
      (setq office-reader-deck-properties--fields nil
            widget-field-list nil
            widget-field-new nil)
      (if ids
          (office-reader-deck-properties--shape-fields ids)
        (office-reader-deck-properties--slide-fields))
      (widget-insert "\n")
      (widget-create 'push-button :notify (lambda (&rest _) (office-reader-deck-properties-apply))
                     "Apply")
      (widget-insert (propertize "   C-c C-c applies; RET or TAB moves between fields\n" 'face 'shadow))
      (widget-setup)
      (set-buffer-modified-p nil)
      (goto-char (min position (point-max))))))

(defvar-keymap office-reader-deck-properties-mode-map
  :doc "Keys of the properties pane."
  :parent widget-keymap
  "C-c C-c" #'office-reader-deck-properties-apply
  "C-c C-q" #'office-reader-deck-pane-close)

(define-derived-mode office-reader-deck-properties-mode fundamental-mode "Deck-Properties"
  "Pane with the properties of the selected shape, or of the slide when nothing is selected.
Edit the fields and press \\<office-reader-deck-properties-mode-map>\\[office-reader-deck-properties-apply] to apply them as one engine
command each, so every change is one undo step."
  (setq-local office-reader-deck-pane--keep-line nil))

(defun office-reader-deck-properties-pane ()
  "Open the properties pane beside the slide."
  (interactive)
  (office-reader-deck-pane-open 'properties "Properties" #'office-reader-deck-properties-mode
                                #'office-reader-deck-properties--fill))

(defun office-reader-deck-panes--override (id command)
  "Run COMMAND for the deck engine command ID."
  (setf (alist-get id (alist-get 'deck office-reader-engine-overrides) nil nil #'equal) command))

(dolist (entry '(("comment.add" . office-reader-deck-comment-add)
                 ("comment.reply" . office-reader-deck-comment-reply)
                 ("comment.delete" . office-reader-deck-comment-delete)
                 ("comment.resolve" . office-reader-deck-comment-resolve)
                 ("comment.list" . office-reader-deck-comments-pane)
                 ("animation.get" . office-reader-deck-animations-pane)
                 ("comment.next" . office-reader-deck-comment-next)
                 ("comment.prev" . office-reader-deck-comment-prev)))
  (office-reader-deck-panes--override (car entry) (cdr entry)))

(provide 'office-reader-deck-panes)
;;; office-reader-deck-panes.el ends here
