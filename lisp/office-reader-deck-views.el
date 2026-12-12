;;; office-reader-deck-views.el --- Slide sorter, outline and master views  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Other ways to look at, and edit, a presentation than the one slide:
;;
;; - the slide sorter: every slide as a thumbnail in a grid, with sections,
;;   hidden-slide marks, moving slides earlier or later and hiding them;
;; - the outline: titles and body text as an editable outline, applied back
;;   to the slides with \\<office-reader-deck-outline-mode-map>\\[office-reader-deck-outline-apply];
;; - the master views: a pane listing the slide masters and their layouts;
;;   choosing one draws it in place of the slide (`view.slideMaster') so it can
;;   be edited with the same pointer and keys, and closing it returns to the slides.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-deck-panes)

(defvar office-reader-deck--source)
(defvar office-reader-deck--thumbs)
(declare-function office-reader-deck--exec "office-reader-deck")
(declare-function office-reader-deck--doc "office-reader-deck")
(declare-function office-reader-deck--title "office-reader-deck")
(declare-function office-reader-deck--slide-shapes "office-reader-deck")
(declare-function office-reader-deck--thumbnail "office-reader-deck")
(declare-function office-reader-deck--hidden-slides "office-reader-deck")
(declare-function office-reader-deck--require-editing "office-reader-deck")
(declare-function office-reader-deck--move-slide "office-reader-deck")
(declare-function office-reader-deck--redisplay "office-reader-deck")
(declare-function office-reader-deck--sync "office-reader-deck")
(declare-function office-reader-deck-goto "office-reader-deck")
(declare-function office-reader-deck--view-target "office-reader-deck")
(declare-function office-reader-deck--master-view-p "office-reader-deck")
(declare-function office-reader-deck-dyn-sections "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-masters "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-set-selection "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-count "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-goto-slide "office-reader-deck-dyn")
(defvar office-reader-engine-overrides)

(defcustom office-reader-deck-sorter-width 200
  "Width in pixels of a slide in the slide sorter."
  :type 'integer)

;;;; Slide sorter

(defvar-local office-reader-deck-sorter--order nil
  "Slide indices in the order the sorter draws them.")
(defvar-local office-reader-deck-sorter--columns 1 "Slides per row in the sorter.")
(defvar-local office-reader-deck-sorter--cursor 0 "Slide index the sorter's cursor is on.")

(defun office-reader-deck-sorter--groups (deck)
  "Groups (NAME . INDICES) of DECK's slides in display order; NAME is nil for the unsectioned."
  (with-current-buffer deck
    (let* ((count office-reader--page-count)
           (sections (append (office-reader-deck-dyn-sections office-reader--doc) nil))
           (listed nil)
           (groups (mapcar (lambda (section)
                             (let ((indices (append (plist-get section :slides) nil)))
                               (setq listed (append listed indices))
                               (cons (plist-get section :name) indices)))
                           sections))
           (rest (cl-remove-if (lambda (i) (memq i listed)) (number-sequence 0 (1- count)))))
      (append groups (and rest (list (cons nil rest)))))))

(defun office-reader-deck-sorter--cell (deck index width hidden)
  "Image and caption strings for slide INDEX of DECK drawn WIDTH pixels wide.
HIDDEN is the list of hidden slide indices."
  (let* ((png (with-current-buffer deck (office-reader-deck--thumbnail index)))
         (scale (/ (float width) (car (office-reader--png-size png))))
         (props (list 'office-reader-deck-slide index 'mouse-face 'highlight
                      'help-echo "mouse-1: select; double-click or RET: open; M-left/M-right: move"))
         (hide (memq index hidden)))
    (cons (apply #'propertize " " 'display (list 'image :type 'png :data png :scale scale
                                                  :ascent 'center)
                 props)
          (apply #'propertize
                 (truncate-string-to-width
                  (format "%s%d %s" (if hide "⊘ " "") (1+ index)
                          (with-current-buffer deck
                            (office-reader-deck--title office-reader--doc index)))
                  (max 8 (/ width (frame-char-width))) nil nil "…")
                 'face (if hide 'shadow 'default) props))))

(defun office-reader-deck-sorter--fill ()
  "Draw the slides of the deck in the sorter buffer."
  (let* ((deck office-reader-deck-pane--deck)
         (inhibit-read-only t)
         (win (or (get-buffer-window (current-buffer) t) (selected-window)))
         (width office-reader-deck-sorter-width)
         (gap 12)
         (columns (max 1 (/ (+ (window-body-width win t) gap) (+ width gap))))
         (hidden (with-current-buffer deck (office-reader-deck--hidden-slides)))
         (order nil))
    (erase-buffer)
    (setq office-reader-deck-sorter--columns columns)
    (dolist (group (office-reader-deck-sorter--groups deck))
      (when (car group)
        (insert (propertize (format "▾ %s\n" (car group)) 'face 'bold)))
      (let ((rest (cdr group)))
        (while rest
          (let ((row (cl-subseq rest 0 (min columns (length rest)))))
            (setq rest (nthcdr (length row) rest))
            (let ((cells (mapcar (lambda (i)
                                   (push i order)
                                   (office-reader-deck-sorter--cell deck i width hidden))
                                 row))
                  (col 0))
              (dolist (cell cells)
                (insert (propertize " " 'display `(space :align-to (,(* col (+ width gap))))) (car cell))
                (setq col (1+ col)))
              (insert "\n")
              (setq col 0)
              (dolist (cell cells)
                (insert (propertize " " 'display `(space :align-to (,(* col (+ width gap))))) (cdr cell))
                (setq col (1+ col)))
              (insert "\n\n"))))))
    (setq office-reader-deck-sorter--order (nreverse order))
    (office-reader-deck-sorter--place
     (with-current-buffer deck office-reader--current-page))))

(defun office-reader-deck-sorter--pos (index)
  "Position of slide INDEX's thumbnail in the sorter, or nil."
  (text-property-any (point-min) (point-max) 'office-reader-deck-slide index))

(defun office-reader-deck-sorter--place (index)
  "Put the sorter's cursor on slide INDEX and highlight it."
  (setq office-reader-deck-sorter--cursor index)
  (remove-overlays (point-min) (point-max) 'office-reader-deck-cursor t)
  (when-let* ((pos (office-reader-deck-sorter--pos index)))
    (goto-char pos)
    (dolist (at (list pos (save-excursion
                            (goto-char pos)
                            (forward-line 1)
                            (text-property-any (point) (point-max) 'office-reader-deck-slide index))))
      (when at
        (let ((ov (make-overlay at (1+ at))))
          (overlay-put ov 'office-reader-deck-cursor t)
          (overlay-put ov 'face 'region))))))

(defun office-reader-deck-sorter--step (delta)
  "Move the cursor DELTA places along the slides in sorter order."
  (let* ((order office-reader-deck-sorter--order)
         (at (or (cl-position office-reader-deck-sorter--cursor order) 0))
         (to (max 0 (min (1- (length order)) (+ at delta)))))
    (office-reader-deck-sorter--place (nth to order))))

(defun office-reader-deck-sorter-right () "Cursor to the next slide." (interactive)
       (office-reader-deck-sorter--step 1))
(defun office-reader-deck-sorter-left () "Cursor to the previous slide." (interactive)
       (office-reader-deck-sorter--step -1))
(defun office-reader-deck-sorter-down () "Cursor one row down." (interactive)
       (office-reader-deck-sorter--step office-reader-deck-sorter--columns))
(defun office-reader-deck-sorter-up () "Cursor one row up." (interactive)
       (office-reader-deck-sorter--step (- office-reader-deck-sorter--columns)))

(defun office-reader-deck-sorter--slide-at (event)
  "Slide index of the thumbnail clicked in mouse EVENT."
  (or (get-text-property (posn-point (event-start event)) 'office-reader-deck-slide)
      (user-error "Not on a slide")))

(defun office-reader-deck-sorter-click (event)
  "Put the cursor on the slide clicked in EVENT."
  (interactive "e")
  (office-reader-deck-sorter--place (office-reader-deck-sorter--slide-at event)))

(defun office-reader-deck-sorter-double-click (event)
  "Open the slide double-clicked in EVENT in the slide view."
  (interactive "e")
  (office-reader-deck-sorter--place (office-reader-deck-sorter--slide-at event))
  (office-reader-deck-sorter-open))

(defun office-reader-deck-sorter-open ()
  "Return to the slide view at the slide the cursor is on."
  (interactive)
  (let ((deck office-reader-deck-pane--deck)
        (index office-reader-deck-sorter--cursor))
    (office-reader-deck-pane-close)
    (pop-to-buffer-same-window deck)
    (office-reader-deck-goto index)))

(defun office-reader-deck-sorter-quit ()
  "Return to the slide view where it was."
  (interactive)
  (let ((deck office-reader-deck-pane--deck))
    (office-reader-deck-pane-close)
    (pop-to-buffer-same-window deck)))

(defun office-reader-deck-sorter--move (delta)
  "Move the slide under the cursor DELTA places earlier (negative) or later."
  (let* ((deck office-reader-deck-pane--deck)
         (from office-reader-deck-sorter--cursor)
         (to (max 0 (min (1- (with-current-buffer deck office-reader--page-count)) (+ from delta)))))
    (with-current-buffer deck
      (office-reader-deck--move-slide deck from to))
    (office-reader-deck-pane-refresh)
    (office-reader-deck-sorter--place to)))

(defun office-reader-deck-sorter-move-earlier ()
  "Move the slide under the cursor one place earlier."
  (interactive)
  (office-reader-deck-sorter--move -1))

(defun office-reader-deck-sorter-move-later ()
  "Move the slide under the cursor one place later."
  (interactive)
  (office-reader-deck-sorter--move 1))

(defun office-reader-deck-sorter-toggle-hidden ()
  "Hide the slide under the cursor from the show, or show it again."
  (interactive)
  (let ((index office-reader-deck-sorter--cursor))
    (office-reader-deck-pane--in-deck
      (office-reader-deck--require-editing)
      (office-reader-execute "slide.hide" (list :index index
                                                :hidden (if (memq index (office-reader-deck--hidden-slides))
                                                            :false t))))
    (office-reader-deck-pane-refresh)
    (office-reader-deck-sorter--place index)))

(defvar-keymap office-reader-deck-sorter-mode-map
  :doc "Keys of the slide sorter."
  "<right>" #'office-reader-deck-sorter-right
  "<left>" #'office-reader-deck-sorter-left
  "<down>" #'office-reader-deck-sorter-down
  "<up>" #'office-reader-deck-sorter-up
  "C-f" #'office-reader-deck-sorter-right
  "C-b" #'office-reader-deck-sorter-left
  "C-n" #'office-reader-deck-sorter-down
  "C-p" #'office-reader-deck-sorter-up
  "RET" #'office-reader-deck-sorter-open
  "M-<left>" #'office-reader-deck-sorter-move-earlier
  "M-<right>" #'office-reader-deck-sorter-move-later
  "h" #'office-reader-deck-sorter-toggle-hidden
  "<mouse-1>" #'office-reader-deck-sorter-click
  "<double-mouse-1>" #'office-reader-deck-sorter-double-click
  "q" #'office-reader-deck-sorter-quit
  "g" #'office-reader-deck-pane-refresh)

(define-derived-mode office-reader-deck-sorter-mode special-mode "Sorter"
  "Slide sorter: every slide of a presentation as a thumbnail."
  (setq-local cursor-type nil
              truncate-lines t
              office-reader-deck-pane--keep-line nil))

(defun office-reader-deck-sorter-view ()
  "Show the slide sorter in this window; \\`q' returns to the slide."
  (interactive)
  (office-reader-deck-pane-open 'sorter "Sorter" #'office-reader-deck-sorter-mode
                                #'office-reader-deck-sorter--fill t))

;;;; Outline

(defvar-local office-reader-deck-outline--slides nil
  "The outline as filled: alist of slide index to (TITLE . BODY-LINES-WITH-STARS).")

(defun office-reader-deck-outline--placeholder (shapes kinds)
  "First of SHAPES whose placeholder type is among KINDS."
  (cl-find-if (lambda (s) (member (plist-get s :placeholder) kinds)) shapes))

(defun office-reader-deck-outline--body-lines (shape-id)
  "The paragraphs of shape SHAPE-ID as outline lines: deeper levels get more stars."
  (let ((paragraphs (plist-get (plist-get (plist-get (office-reader-deck--exec
                                                      "shape.inspect" (list :id shape-id))
                                                     :shape)
                                          :text)
                               :paragraphs)))
    (mapcar (lambda (p)
              (format "%s %s" (make-string (+ 2 (or (plist-get p :level) 0)) ?*)
                      (mapconcat (lambda (r) (or (plist-get r :text) "")) (plist-get p :runs) "")))
            paragraphs)))

(defun office-reader-deck-outline--read-deck ()
  "The deck as a list of plists (:index :title-id :body-id :title :body).
`shape.inspect' reads the engine's current slide, so each slide is made
current in turn, and the original one again at the end."
  (let ((doc (office-reader-deck--doc))
        (original (office-reader-deck--current)))
    (unwind-protect
        (cl-loop for index below office-reader--page-count
                 for shapes = (progn (office-reader-deck-dyn-goto-slide doc index)
                                     (office-reader-deck--slide-shapes index))
                 for title = (office-reader-deck-outline--placeholder shapes '("title" "ctrTitle"))
                 for body = (office-reader-deck-outline--placeholder shapes '("body" "obj" "subTitle"))
                 collect (list :index index
                               :title-id (plist-get title :id) :title (or (plist-get title :text) "")
                               :body-id (plist-get body :id)
                               :body (and body (office-reader-deck-outline--body-lines
                                                (plist-get body :id)))))
      (office-reader-deck-dyn-goto-slide doc original))))

(defun office-reader-deck-outline--fill ()
  "Fill the outline buffer from the deck, unless it holds unapplied edits."
  (unless (buffer-modified-p)
    (let ((inhibit-read-only t)
          (slides (office-reader-deck-pane--in-deck (office-reader-deck-outline--read-deck))))
      (erase-buffer)
      (dolist (s slides)
        (insert (propertize (format "* %s\n" (replace-regexp-in-string "\n" " " (plist-get s :title)))
                            'office-reader-deck-slide (plist-get s :index))
                (mapconcat #'identity (plist-get s :body) "\n")
                (if (plist-get s :body) "\n" "")))
      (set-buffer-modified-p nil)
      (goto-char (point-min)))))

(defun office-reader-deck-outline--parse ()
  "The outline buffer as a list of (INDEX TITLE BODY-LINES); INDEX is nil for a new slide.
BODY-LINES are the text of each line below the heading, without stars."
  (save-excursion
    (goto-char (point-min))
    (let ((slides nil))
      (while (not (eobp))
        (let ((line (buffer-substring-no-properties (line-beginning-position) (line-end-position))))
          (cond
           ((string-match "\\`\\* \\(.*\\)\\'" line)
            (push (list (get-text-property (line-beginning-position) 'office-reader-deck-slide)
                        (match-string 1 line) nil)
                  slides))
           ((and slides (string-match "\\`\\*\\{2,\\} \\(.*\\)\\'" line))
            (setf (nth 2 (car slides)) (append (nth 2 (car slides)) (list (match-string 1 line)))))
           ((and slides (not (string-blank-p line)))
            (setf (nth 2 (car slides)) (append (nth 2 (car slides)) (list (string-trim line)))))))
        (forward-line 1))
      (nreverse slides))))

(defun office-reader-deck-outline--stripped (lines)
  "LINES of an outline body without their leading stars."
  (mapcar (lambda (l) (replace-regexp-in-string "\\`\\*+ " "" l)) lines))

(defun office-reader-deck-outline-apply ()
  "Apply the outline to the slides: changed titles and bodies, new and removed slides."
  (interactive)
  (let* ((parsed (office-reader-deck-outline--parse))
         (deck office-reader-deck-pane--deck))
    (with-current-buffer deck
      (office-reader-deck--require-editing)
      (let* ((before (office-reader-deck-outline--read-deck))
             (kept (delq nil (mapcar #'car parsed))))
        ;; Removed slides, last first so earlier indices stay valid.
        (dolist (s (reverse before))
          (unless (memq (plist-get s :index) kept)
            (office-reader-execute "slide.delete" (list :index (plist-get s :index)))))
        (let ((position 0))
          (dolist (entry parsed)
            (pcase-let ((`(,index ,title ,body) entry))
              (if (null index)
                  (office-reader-execute
                   "slide.new" (append (list :at position :title title)
                                       (and body (list :body (string-join body "\n")))))
                (let ((old (cl-find index before :key (lambda (s) (plist-get s :index)))))
                  (office-reader-deck-goto position)
                  (unless (equal title (plist-get old :title))
                    (when-let* ((id (plist-get old :title-id)))
                      (office-reader-execute "text.set" (list :id id :text title))))
                  (unless (equal body (plist-get old :body))
                    (when-let* ((id (plist-get old :body-id)))
                      (office-reader-execute
                       "text.set" (list :id id :text (string-join
                                                      (office-reader-deck-outline--stripped body)
                                                      "\n"))))))))
            (setq position (1+ position))))))
    (set-buffer-modified-p nil)
    (office-reader-deck-pane-refresh)
    (message "Outline applied")))

(defun office-reader-deck-outline-revert ()
  "Discard the outline's edits and read it from the slides again."
  (interactive)
  (set-buffer-modified-p nil)
  (office-reader-deck-pane-refresh))

(defvar-keymap office-reader-deck-outline-mode-map
  :doc "Keys of the outline view."
  "C-c C-c" #'office-reader-deck-outline-apply
  "C-c C-k" #'office-reader-deck-outline-revert
  "C-c C-q" #'office-reader-deck-pane-close)

(define-derived-mode office-reader-deck-outline-mode text-mode "Deck-Outline"
  "Editable outline of a presentation: `* ' is a slide title, `** ' and deeper its body text.
\\<office-reader-deck-outline-mode-map>\\[office-reader-deck-outline-apply] applies the edits to the slides,
\\[office-reader-deck-outline-revert] reads them from the slides again."
  (setq-local outline-regexp "\\*+ ")
  (outline-minor-mode 1))

(defun office-reader-deck-outline-view ()
  "Show the editable outline of the presentation beside the slide."
  (interactive)
  (office-reader-deck-pane-open 'outline "Outline" #'office-reader-deck-outline-mode
                                #'office-reader-deck-outline--fill))

;;;; Master and layout views

(defun office-reader-deck-masters--entries ()
  "List entries for every master and layout: (ID [KIND NAME])."
  (cl-loop for master in (append (office-reader-deck-dyn-masters office-reader--doc) nil)
           for m from 0
           append (cons (list (list :master m)
                              (vector "Master" (or (plist-get master :name) "")))
                        (cl-loop for name in (append (plist-get master :layouts) nil)
                                 for l from 0
                                 collect (list (list :master m :layout l)
                                               (vector "Layout" name))))))

(defun office-reader-deck-masters--fill ()
  "Fill the masters pane."
  (let ((entries (office-reader-deck-pane--in-deck (office-reader-deck-masters--entries))))
    (office-reader-deck-pane--fill-list [("Kind" 8 nil) ("Name" 0 nil)] entries)))

(defun office-reader-deck-masters-visit ()
  "Edit the master or layout at point in place of the slide."
  (interactive)
  (let ((target (office-reader-deck-pane--entry-at-point)))
    (office-reader-deck-pane--run "view.slideMaster" target)))

(defun office-reader-deck-masters-close ()
  "Close the master view and return to the slides."
  (interactive)
  (office-reader-deck-pane--run "view.closeMaster"))

(defun office-reader-deck-masters-insert-layout (name)
  "Insert a layout called NAME into the master of the layout at point."
  (interactive "sNew layout name: ")
  (office-reader-deck-masters-visit)
  (office-reader-deck-pane--run "master.insertLayout" (list :name name)))

(defun office-reader-deck-masters-rename (name)
  "Rename the layout at point to NAME."
  (interactive "sLayout name: ")
  (let ((target (office-reader-deck-pane--entry-at-point)))
    (unless (plist-get target :layout)
      (user-error "Not a layout"))
    (office-reader-deck-pane--run "master.renameLayout" (append (list :name name) target))))

(defun office-reader-deck-masters-delete ()
  "Delete the layout at point."
  (interactive)
  (let ((target (office-reader-deck-pane--entry-at-point)))
    (unless (plist-get target :layout)
      (user-error "Not a layout"))
    (when (yes-or-no-p "Delete this layout? ")
      (office-reader-deck-pane--run "master.deleteLayout" target))))

(defvar-keymap office-reader-deck-masters-mode-map
  :doc "Keys of the masters pane."
  :parent office-reader-deck-pane-mode-map
  "RET" #'office-reader-deck-masters-visit
  "c" #'office-reader-deck-masters-close
  "+" #'office-reader-deck-masters-insert-layout
  "R" #'office-reader-deck-masters-rename
  "D" #'office-reader-deck-masters-delete)

(define-derived-mode office-reader-deck-masters-mode office-reader-deck-list-pane-mode "Deck-Masters"
  "Pane listing the slide masters and layouts of a presentation.")

(defun office-reader-deck-masters-pane ()
  "Open the pane of slide masters and layouts; RET draws one in place of the slide."
  (interactive)
  (office-reader-deck-pane-open 'masters "Masters" #'office-reader-deck-masters-mode
                                #'office-reader-deck-masters--fill))

(dolist (entry '(("view.slideMaster" . office-reader-deck-masters-pane)))
  (office-reader-deck-panes--override (car entry) (cdr entry)))

(provide 'office-reader-deck-views)
;;; office-reader-deck-views.el ends here
