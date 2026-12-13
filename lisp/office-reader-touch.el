;;; office-reader-touch.el --- Touch and mouse-only operation  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-touch-mode' makes every office-reader workflow
;; completable with a finger or a mouse and no keyboard.  It is a global
;; minor mode that is never switched on by itself: when Emacs receives its
;; first touch event (or runs on Android) the next document buffer offers
;; it once.
;;
;; While it is on:
;; - the header line carries large controls in front of the format's tool
;;   strip: menu bar, command palette, previous/next page, zoom, fit,
;;   rotate, view mode, panels, search, highlight, edit/read, undo/redo,
;;   save, save as, print, close and the context menu.  The tool strip is
;;   shown even when `office-reader-tool-strip' is nil, and its buttons are
;;   as large as the controls;
;; - a long press (`touchscreen-hold') opens the format's context menu, the
;;   one mouse-3 opens, after selecting the word under the finger (or
;;   extending an existing selection to it); in a slide show it opens the
;;   show controls, in Dired the context menu of the file;
;; - the page and zoom fields of the mode line open pickers;
;; - the minibuffer shows the on-screen keyboard and lists its completions,
;;   which a tap chooses;
;; - while a spreadsheet cell is edited the tab line leads with OK, move and
;;   Cancel buttons;
;; - the tap zones of `office-reader-gesture-mode' are as wide as
;;   `office-reader-touch-zone-width';
;; - parameter forms show larger buttons, "-" and "+" next to numbers and
;;   radio buttons for choices (office-reader-dialog.el).
;;
;; The controls find their commands by role in the format's command map, so a
;; format shows exactly the controls it has rows for.  Rows that only a
;; keyboard reaches, such as caret motion, are covered by pointer gestures;
;; `office-reader-touch-mouse-covered-p' says which, and the command map
;; tests hold every row to it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'seq)
(require 'office-reader-commands)

(defvar office-reader-gesture-zone-width)
(defvar office-reader-gesture--held)
(defvar office-reader-dired-mode)
(defvar office-reader-touch-mode)
(defvar touch-screen-events-received)
(defvar minibuffer-completion-table)

(declare-function frame-toggle-on-screen-keyboard "frame")
(declare-function office-reader-deck-zoom-set "office-reader-deck")
(declare-function office-reader-grid-zoom-set "office-reader-grid")
(declare-function office-reader-grid-editing-p "office-reader-grid")
(declare-function office-reader-photo-zoom-set "office-reader-photo")
(declare-function office-reader-vector-zoom-set "office-reader-vector")

(defcustom office-reader-touch-zone-width 0.4
  "Fraction of the window width of each tap zone while touch mode is on."
  :type 'number :group 'office-reader)

(defcustom office-reader-touch-suggest t
  "Offer touch mode once when the display receives touch events."
  :type 'boolean :group 'office-reader)

(defface office-reader-touch-button
  '((t :height 1.4 :box (:line-width 4 :style released-button)))
  "Face of the touch controls and of the tool strip in touch mode."
  :group 'office-reader)

;;;; Roles

(defconst office-reader-touch--role-ids
  '((prev "ui.previous-page" "ui.page-previous" "ui.page-prev" "slide.previous" "ui.page-up")
    (next "ui.next-page" "ui.page-next" "slide.next" "ui.page-down")
    (first "ui.first-page" "ui.page-first" "slide.first" "ui.beginning-of-book" "ui.cell-first")
    (last "ui.last-page" "ui.page-last" "slide.last" "ui.end-of-book" "ui.cell-last")
    (copy-page "ui.copy-page-text")
    (goto "ui.goto-page" "ui.page-goto" "ui.goto-slide" "ui.goto-percent")
    (zoom-in "ui.zoom-in" "ui.zoom-in-quick" "view:zoom-in" "ui.font-size-increase")
    (zoom-out "ui.zoom-out" "ui.zoom-out-quick" "view:zoom-out" "ui.font-size-decrease")
    (zoom-reset "ui.zoom-reset" "view:zoom-100" "view.zoom100" "ui.font-size-reset")
    (fit-height "ui.fit-height" "ui.fit-page" "ui.zoom-fit-page" "view:zoom-fit-page")
    (fit "ui.fit-width" "ui.zoom-fit-width" "view:zoom-fit-width" "ui.fit-cycle" "ui.zoom-fit")
    (rotate "ui.rotate-cw" "ui.rotate-right" "view.rotate.cw")
    (view "ui.toggle-text-view" "ui.toggle-paginated" "ui.double-page")
    (thumbnails "ui.thumbnails" "ui.page-thumbnails")
    (toc "ui.toc-sidebar")
    (bookmarks "ui.bookmarks-sidebar" "ui.bookmark-list")
    (search "edit.find" "edit:find" "ui.search-book" "text.find" "ui.isearch-forward")
    (search-next "ui.search-next" "ui.find-next" "edit.findNext")
    (search-previous "ui.search-previous" "ui.find-previous" "edit.findPrevious")
    (highlight "ui.annotate-highlight" "comment.highlight" "format.highlight")
    (edit "ui.toggle-read-only")
    (edit-cell "ui.cell-edit-start")
    (commit "ui.cell-commit")
    (commit-down "ui.cell-commit-down")
    (commit-up "ui.cell-commit-up")
    (commit-right "ui.cell-commit-right")
    (commit-left "ui.cell-commit-left")
    (newline "ui.cell-newline")
    (cancel "ui.cell-cancel")
    (undo "edit.undo" "edit:undo" "ui.undo")
    (redo "edit.redo" "edit:redo" "ui.redo")
    (save "file.save" "file:save" "ui.save" "document.save")
    (save-as "file.saveAs" "file:save-as" "file.save_as" "ui.save-as")
    (print "file.print" "file:print" "print.dialog" "ui.print")
    (close "ui.quit" "ui.quit-window" "file.close")
    (show "show.fromStart")
    (open "document.open"))
  "Roles of the touch controls and the ids that can fill each, first match first.
The command maps name the same action differently per format.")

(defconst office-reader-touch--controls
  '((menu "☰" "Menu bar") (palette "⌘" "Command palette") (prev "◀") (next "▶")
    (zoom-out "−") (zoom-in "＋") (search "Find") (edit "Edit") (edit-cell "Cell")
    (undo "↶") (redo "↷") (save "Save") (close "✕") (fit "Fit") (rotate "⟳") (view "View")
    (thumbnails "▦") (toc "TOC") (bookmarks "★") (highlight "Mark") (show "▶Show")
    (search-previous "‹Find") (search-next "Find›") (save-as "Save as") (print "Print")
    (open "Open") (context "⋯" "Context menu"))
  "Touch controls in the order they are given room: (ROLE LABEL [MENU-LABEL]).
Menu, palette and context are not command map rows; the others show when
the format has a row for the role.  What does not fit the window goes behind
the \"More\" control; MENU-LABEL names a control there (else its row's label).")

(defconst office-reader-touch--editing-controls
  '((commit "✓ OK" "Enter the entry") (commit-down "↓" "Enter and move down")
    (commit-right "→" "Enter and move right") (commit-up "↑" "Enter and move up")
    (commit-left "←" "Enter and move left") (newline "↵" "Line break in the cell")
    (cancel "✕ Cancel" "Cancel the entry"))
  "Controls that come first while a spreadsheet cell is being edited.
The formula bar is a single line with no room for buttons, so they sit in the
tab line with the other controls.")

(defconst office-reader-touch--page-menu-roles '(first prev next last goto copy-page)
  "Roles of the menu a tap on the page field of the mode line opens.")

(defconst office-reader-touch--zoom-menu-roles '(zoom-out zoom-in fit fit-height zoom-reset)
  "Roles of the menu a tap on the zoom field of the mode line opens.")

(defconst office-reader-touch--show-ids
  '("ui.show-next" "ui.show-prev" "ui.show-first" "ui.show-last" "ui.show-goto"
    "ui.show-all-slides" "ui.show-black" "ui.show-white" "ui.show-pen" "ui.show-highlighter"
    "ui.show-laser" "ui.show-eraser" "ui.show-erase-all" "ui.show-end")
  "Deck command map ids of the menu a long press opens in a slide show.")

(defun office-reader-touch--find-entry (format ids)
  "First command entry of FORMAT whose id is in IDS, in the order of IDS."
  (let ((entries (office-reader-commands-entries format)))
    (seq-some (lambda (id)
                (cl-find id entries :key (lambda (e) (plist-get e :id)) :test #'equal))
              ids)))

(defun office-reader-touch-role-entry (format role)
  "Command entry that fills ROLE for FORMAT, or nil."
  (office-reader-touch--find-entry format (cdr (assq role office-reader-touch--role-ids))))

(defun office-reader-touch-role-ids (format)
  "Ids of the command rows of FORMAT the touch controls and pickers use."
  (delq nil (mapcar (lambda (role)
                      (plist-get (office-reader-touch-role-entry format (car role)) :id))
                    office-reader-touch--role-ids)))

;;;; Mouse reachability

(defconst office-reader-touch--pointer-ids
  '(("\\`ui\\.\\(caret\\|select\\)-" . "tap or drag to place the caret, long press to select")
    ("\\`ui\\.zoom-\\(in\\|out\\)-quick\\'" . "pinch, or Ctrl and the wheel")
    ("\\`ui\\.\\(set-mark\\|cancel-selection\\)\\'" . "long press selects, a tap clears")
    ("\\`ui\\.\\(newline\\|line-break\\|delete-\\(backward\\|forward\\)\\)\\'"
     . "typed on the on-screen keyboard")
    ("\\`ui\\.\\(scroll-\\|cell-\\(up\\|down\\|left\\|right\\|edge\\|row\\|first\\|last\\)\\)"
     . "swipe to scroll, tap a cell")
    ("\\`ui\\.\\(extend-\\|select-range-start\\|screen-\\)" . "drag to extend, swipe to scroll")
    ("\\`selection\\.\\(row\\|column\\|nextCorner\\)\\'" . "tap the row or column header")
    ("\\`ui\\.\\(cell-\\(replace\\|clear-and-edit\\)\\|\\(repeat-or-cycle\\|insert-\\|formula-above\\|value-above\\)\\)"
     . "tap the formula bar and type on the on-screen keyboard")
    ("\\`ui\\.\\(column-\\|row-\\)\\(widen\\|narrow\\|taller\\|shorter\\)\\'" . "drag the header border")
    ("\\`range\\.fill\\'" . "drag the fill handle")
    ("\\`sheet\\.\\(next\\|previous\\)\\'" . "tap a sheet tab")
    ("\\`ui\\.\\(nudge-\\|next-pane\\|select-\\(next\\|prev\\)-shape\\|next-placeholder\\)"
     . "tap or drag the shape")
    ("\\`\\(edit\\.deselect\\|text\\.exit\\|\\(format\\|animation\\)\\.painterApply\\)\\'"
     . "tap outside the object"))
  "Rows only a keyboard reaches on a menu, paired with the pointer gesture that does the job.
Each element is (REGEXP . GESTURE); REGEXP matches a command map id.")

(defun office-reader-touch-pointer-gesture (id)
  "The pointer gesture that stands in for the keyboard-only command ID, or nil."
  (cdr (seq-find (lambda (pair) (string-match-p (car pair) id))
                 office-reader-touch--pointer-ids)))

(defun office-reader-touch-mouse-covered-p (format id)
  "Non-nil when the touch controls or a pointer gesture cover command ID of FORMAT."
  (or (member id (office-reader-touch-role-ids format))
      (member id '("ui.command-palette" "ui.ribbon" "ui.context-menu" "ui.ribbon-view-key"))
      (office-reader-touch-pointer-gesture id)))

;;;; Controls

(defun office-reader-touch--button (label help command &optional disabled)
  "LABEL as a header-line button with HELP that runs COMMAND on a tap.
DISABLED shades it."
  (let ((map (make-sparse-keymap)))
    (keymap-set map "<header-line> <mouse-1>" command)
    (propertize (concat " " label " ")
                'face (if disabled '(shadow office-reader-touch-button) 'office-reader-touch-button)
                'mouse-face 'mode-line-highlight
                'help-echo help
                'keymap map)))

(defun office-reader-touch--role-label (role label)
  "LABEL of ROLE for the buffer's state."
  (if (eq role 'edit) (if buffer-read-only "Edit" "Read") label))

(defun office-reader-touch--role-command (role)
  "Command a control of ROLE runs in the current buffer, or nil."
  (pcase role
    ('menu #'office-reader-touch-menu)
    ('palette #'office-reader-command-palette)
    ('context #'office-reader-touch-context-menu)
    ('edit-cell (and (office-reader-touch-role-entry office-reader-format role)
                     #'office-reader-touch-edit-cell))
    (_ (plist-get (office-reader-touch-role-entry office-reader-format role) :command))))

(defun office-reader-touch--role-disabled-p (role)
  "Non-nil when ROLE's row does not apply to the buffer's state."
  (when-let* ((entry (and (not (memq role '(menu palette context)))
                          (office-reader-touch-role-entry office-reader-format role))))
    (not (office-reader-commands-enabled-p office-reader-format (plist-get entry :id)))))

(defvar office-reader-touch--width-cache (make-hash-table :test #'equal)
  "Pixel widths of control labels by label and character height.")

(defun office-reader-touch--pixel-width (string)
  "Pixel width of the button text STRING in the touch face."
  (let ((key (cons string (frame-char-height))))
    (or (gethash key office-reader-touch--width-cache)
        (puthash key (string-pixel-width
                      (propertize (concat " " string " ") 'face 'office-reader-touch-button))
                 office-reader-touch--width-cache))))

(defun office-reader-touch--available-width ()
  "Pixel width of the window that shows the current buffer."
  (if-let* ((window (get-buffer-window (current-buffer) t)))
      (window-pixel-width window)
    most-positive-fixnum))

(defun office-reader-touch--editing-cell-p ()
  "Non-nil while a spreadsheet cell of the current buffer is being edited."
  (and (derived-mode-p 'office-reader-grid-mode)
       (office-reader-grid-editing-p)))

(defun office-reader-touch--roles ()
  "The controls of the current buffer: a list of (ROLE LABEL COMMAND MENU-LABEL)."
  (let (roles)
    (pcase-dolist (`(,role ,label ,menu-label)
                   (append (and (office-reader-touch--editing-cell-p)
                                office-reader-touch--editing-controls)
                           office-reader-touch--controls))
      (when-let* ((command (office-reader-touch--role-command role)))
        (push (list role (office-reader-touch--role-label role label) command menu-label) roles)))
    (nreverse roles)))

(defconst office-reader-touch--more-label "≫"
  "Label of the control that opens the controls that did not fit.")

(defun office-reader-touch--strip-entries ()
  "The entries of the format's tool strip that apply to the buffer's state."
  (cl-remove-if-not (lambda (entry)
                      (and (plist-get entry :strip)
                           (office-reader-commands--offered-p (plist-get entry :mode))))
                    (office-reader-commands-entries office-reader-format)))

(defun office-reader-touch--split-roles (roles)
  "Split ROLES into the ones that fit the window and the rest, as (SHOWN . HIDDEN).
The \"More\" control is left room whenever something does not fit, and
whenever the format has a tool strip, which the controls push out of sight."
  (let* ((width (office-reader-touch--available-width))
         (more (office-reader-touch--pixel-width office-reader-touch--more-label))
         (total (+ (apply #'+ (mapcar (lambda (r) (office-reader-touch--pixel-width (nth 1 r)))
                                      roles))
                   (if (office-reader-touch--strip-entries) more 0))))
    (if (<= total width)
        (cons roles nil)
      (let ((room (- width more)) shown)
        (while (and roles (<= (office-reader-touch--pixel-width (nth 1 (car roles))) room))
          (cl-decf room (office-reader-touch--pixel-width (nth 1 (car roles))))
          (push (pop roles) shown))
        (cons (nreverse shown) roles)))))

(defun office-reader-touch--control-line ()
  "The touch controls of the current buffer as header-line text."
  (pcase-let* ((`(,shown . ,hidden) (office-reader-touch--split-roles (office-reader-touch--roles)))
               (buttons (mapcar (lambda (r)
                                  (office-reader-touch--button
                                   (nth 1 r) (format "touch:%s" (car r)) (nth 2 r)
                                   (office-reader-touch--role-disabled-p (car r))))
                                shown)))
    (mapconcat #'identity
               (append buttons
                       (and (or hidden (office-reader-touch--strip-entries))
                            (list (office-reader-touch--button
                                   office-reader-touch--more-label "touch:more"
                                   #'office-reader-touch-more-menu))))
               " ")))

(defun office-reader-touch--strip-filter (strip)
  "The header line text for the tool STRIP: the touch controls, then the strip."
  (let ((strip (and strip (copy-sequence strip))))
    (when strip
      (add-face-text-property 0 (length strip) 'office-reader-touch-button t strip))
    (concat (office-reader-touch--control-line) (and strip " ") strip)))

;;;; Commands

(defun office-reader-touch--show-keyboard ()
  "Show the on-screen keyboard where the system has one."
  (when (fboundp 'frame-toggle-on-screen-keyboard)
    (frame-toggle-on-screen-keyboard (selected-frame) nil)))

(defun office-reader-touch--event-window (event)
  "The live window EVENT happened in, or nil."
  (when (and (consp event) (mouse-event-p event))
    (let ((window (posn-window (event-start event))))
      (and (window-live-p window) window))))

(defmacro office-reader-touch--in-event-window (event &rest body)
  "Run BODY with the window of EVENT selected, if it has one."
  (declare (indent 1))
  `(if-let* ((window (office-reader-touch--event-window ,event)))
       (with-selected-window window ,@body)
     ,@body))

(defun office-reader-touch--popup (title roles event)
  "Pop up a menu TITLE of the commands filling ROLES of the current format at EVENT."
  (let ((items (delq nil
                     (mapcar (lambda (role)
                               (when-let* ((entry (office-reader-touch-role-entry
                                                   office-reader-format role)))
                                 (vector (plist-get entry :label) (plist-get entry :command)
                                         :active (office-reader-commands-enabled-p
                                                  office-reader-format (plist-get entry :id)))))
                             roles))))
    (unless items
      (user-error "Nothing to pick for %s in %s" title office-reader-format))
    (popup-menu (easy-menu-create-menu title items) event)))

(defun office-reader-touch-menu (&optional event)
  "Pop up the menu bar (every tab of the format's ribbon) at EVENT."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader-touch--in-event-window event
    (popup-menu (mouse-menu-bar-map) event)))

(defun office-reader-touch-context-menu (&optional event)
  "Open the context menu of the format at the caret, the one mouse-3 opens."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader-touch--in-event-window event
    (funcall (or (key-binding [down-mouse-3]) #'office-reader-context-menu) nil)))

(defun office-reader-touch-page-menu (&optional event)
  "Pick a page: first, previous, next, last or a number (page field tap)."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader-touch--in-event-window event
    (office-reader-touch--popup "Page" office-reader-touch--page-menu-roles event)))

(defun office-reader-touch-zoom-menu (&optional event)
  "Pick a zoom: smaller, larger, fit or reset, or type a percentage."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader-touch--in-event-window event
    (let ((setter (pcase office-reader-format
                    ('deck #'office-reader-deck-zoom-set)
                    ('grid #'office-reader-grid-zoom-set)
                    ('photo #'office-reader-photo-zoom-set)
                    ('vector #'office-reader-vector-zoom-set)
                    (_ #'office-reader-zoom-set))))
      (popup-menu
       (easy-menu-create-menu
        "Zoom"
        (append (delq nil
                      (mapcar (lambda (role)
                                (when-let* ((entry (office-reader-touch-role-entry
                                                    office-reader-format role)))
                                  (vector (plist-get entry :label) (plist-get entry :command))))
                              office-reader-touch--zoom-menu-roles))
                (list (vector "Percentage…" setter))))
       event))))

(defun office-reader-touch-more-menu (&optional event)
  "Pop up the controls that did not fit in the header line, then the tools."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (office-reader-touch--in-event-window event
    (let ((hidden (cdr (office-reader-touch--split-roles (office-reader-touch--roles)))))
      (popup-menu
       (easy-menu-create-menu
        "More"
        (append
         (mapcar (lambda (r)
                   (let ((entry (office-reader-touch-role-entry office-reader-format (car r))))
                     (vector (or (nth 3 r) (plist-get entry :label) (nth 1 r)) (nth 2 r))))
                 hidden)
         (when-let* ((tools (office-reader-touch--strip-entries)))
           (list (cons "Tools"
                       (mapcar (lambda (entry)
                                 (vector (plist-get entry :label) (plist-get entry :command)))
                               tools))))))
       event))))

(defun office-reader-touch-edit-cell ()
  "Edit the active cell and show the on-screen keyboard."
  (interactive)
  (call-interactively (plist-get (office-reader-touch-role-entry office-reader-format 'edit-cell)
                                 :command))
  (office-reader-touch--show-keyboard))

;;;; Long press

(defun office-reader-touch--lookup (key posn)
  "Command KEY is bound to at POSN."
  (key-binding key t nil posn))

(defun office-reader-touch--run-as (type posn command)
  "Run COMMAND as if the mouse event TYPE had happened at POSN."
  (let* ((event (list type posn))
         (last-input-event event))
    (call-interactively command nil (vector event))))

(defun office-reader-touch--bound-command (key suffix posn)
  "The command KEY runs at POSN when its name ends in SUFFIX, else nil."
  (let ((command (office-reader-touch--lookup key posn)))
    (and (symbolp command) command (string-suffix-p suffix (symbol-name command))
         command)))

(defun office-reader-touch--select-at (posn)
  "Select the word at POSN, or extend the selection to it.
A view-only document of a format that selects only while editing is left
alone."
  (let ((extend (office-reader-touch--bound-command [S-down-mouse-1] "mouse-extend-selection" posn))
        (word (office-reader-touch--bound-command [double-mouse-1] "mouse-select-word" posn)))
    (condition-case nil
        (cond ((and extend (office-reader-commands--selection-p))
               (office-reader-touch--run-as 'S-down-mouse-1 posn extend))
              (word
               (office-reader-touch--run-as 'double-mouse-1 posn word)))
      (user-error nil))))

(defun office-reader-touch--show-menu (event)
  "Pop up the slide show controls at the long press EVENT."
  (let ((items (delq nil
                     (mapcar (lambda (id)
                               (when-let* ((entry (office-reader-touch--find-entry 'deck (list id))))
                                 (vector (plist-get entry :label) (plist-get entry :command))))
                             office-reader-touch--show-ids))))
    (popup-menu (easy-menu-create-menu "Slide show" items) (list 'down-mouse-3 (cadr event)))))

(defun office-reader-touch-hold (event)
  "Long press EVENT: select under the finger, then open the context menu."
  (interactive "e")
  (let* ((posn (cadr event))
         (window (posn-window posn)))
    (when (window-live-p window)
      (select-window window))
    (when (boundp 'office-reader-gesture--held)
      (setq office-reader-gesture--held t))
    (cond ((derived-mode-p 'office-reader-deck-show-mode)
           (office-reader-touch--show-menu event))
          ((bound-and-true-p office-reader-dired-mode)
           (when-let* ((point (posn-point posn)))
             (goto-char point))
           (office-reader-touch--run-as 'mouse-3 posn #'context-menu-open))
          (t
           (office-reader-touch--select-at posn)
           (when-let* ((command (office-reader-touch--lookup [down-mouse-3] posn)))
             (office-reader-touch--run-as 'down-mouse-3 posn command))))))

(defun office-reader-touch--hold-filter (_command)
  "`office-reader-touch-hold' in document, slide show and Dired buffers, else nil."
  (and (or office-reader-format
           (derived-mode-p 'office-reader-deck-show-mode)
           (bound-and-true-p office-reader-dired-mode))
       #'office-reader-touch-hold))

(defun office-reader-touch--long-press (event)
  "Stand-in for `office-reader-gesture-long-press' while touch mode is on.
The gesture layer reaches it from its keymaps and from the timer it arms for
formats with their own press handler; both then select under the finger."
  (interactive "e")
  (office-reader-touch-hold event))

(defvar office-reader-touch-mode-map
  (let ((map (make-sparse-keymap)))
    (keymap-set map "<touchscreen-hold>"
                '(menu-item "" office-reader-touch-hold
                            :filter office-reader-touch--hold-filter))
    map)
  "Keys of touch mode: the long press.")

;;;; Mode line

(defconst office-reader-touch--zoom-commands
  '(office-reader-zoom-set office-reader-deck-zoom-set office-reader-grid-zoom-set
    office-reader-vector-zoom-set office-reader-photo-fit-window)
  "Commands the zoom fields of the mode lines run on a click.")

(defconst office-reader-touch--mode-line-functions
  '(office-reader--mode-line office-reader-deck--mode-line office-reader-epub--mode-line
    office-reader-grid--mode-line office-reader-photo--mode-line office-reader-vector--mode-line)
  "Functions whose result is the mode-line position of a format.")

(defun office-reader-touch--tap-area (text start end command help)
  "Make TEXT between START and END run COMMAND on a mode-line click, with HELP."
  (let ((map (make-sparse-keymap)))
    (define-key map [mode-line mouse-1] command)
    (add-text-properties start end
                         (list 'local-map map 'mouse-face 'mode-line-highlight 'help-echo help)
                         text)))

(defun office-reader-touch--paged-p ()
  "Non-nil when the current format has pages to pick from."
  (seq-some (lambda (role) (office-reader-touch-role-entry office-reader-format role))
            office-reader-touch--page-menu-roles))

(defun office-reader-touch--decorate-mode-line (text)
  "TEXT with the zoom field opening the zoom menu and the rest the page menu."
  (if (not (stringp text))
      text
    (let ((text (copy-sequence text))
          (pos 0))
      (while (< pos (length text))
        (let* ((end (or (next-single-property-change pos 'local-map text) (length text)))
               (map (get-text-property pos 'local-map text))
               (binding (and map (lookup-key map [mode-line mouse-1]))))
          (cond ((null map)
                 (unless (or (string-blank-p (substring text pos end))
                             (not (office-reader-touch--paged-p)))
                   (office-reader-touch--tap-area text pos end #'office-reader-touch-page-menu
                                                  "mouse-1: pick a page")))
                ((memq binding office-reader-touch--zoom-commands)
                 (office-reader-touch--tap-area text pos end #'office-reader-touch-zoom-menu
                                                "mouse-1: pick a zoom")))
          (setq pos end)))
      text)))

;;;; Minibuffer

(defun office-reader-touch--document-window-p (window)
  "Non-nil when WINDOW shows a document or a Dired buffer of office documents."
  (and (window-live-p window)
       (with-current-buffer (window-buffer window)
         (or office-reader-format
             (bound-and-true-p office-reader-dired-mode)))))

(defun office-reader-touch--minibuffer-setup ()
  "Show the keyboard and the clickable completions for a document's prompt."
  (when (office-reader-touch--document-window-p (minibuffer-selected-window))
    (office-reader-touch--show-keyboard)
    (when minibuffer-completion-table
      (minibuffer-completion-help))))

;;;; Suggestion

(defvar office-reader-touch--suggested nil
  "Non-nil once touch mode has been offered in this session.")

(defvar office-reader-touch--touch-seen
  (or (eq system-type 'android) (bound-and-true-p touch-screen-events-received))
  "Non-nil once the display has received touch events or Emacs runs on Android.")

(defun office-reader-touch--note-touch (_symbol new operation _where)
  "Variable watcher of `touch-screen-events-received': remember the first touch."
  (when (and new (eq operation 'set))
    (setq office-reader-touch--touch-seen t)))

(defun office-reader-touch--offer ()
  "Ask whether to switch touch mode on; the answer is never forced."
  (setq office-reader-touch--suggested t)
  (let ((answer (if (display-popup-menus-p)
                    (x-popup-dialog
                     t '("Touch screen detected.  Make Office Reader touch friendly?"
                         ("Switch on touch mode" . enable)
                         ("Not now" . later)
                         ("Do not ask again" . never)))
                  (message "Touch screen detected: M-x office-reader-touch-mode makes Office Reader touch friendly")
                  'later)))
    (pcase answer
      ('enable (office-reader-touch-mode 1))
      ('never (customize-save-variable 'office-reader-touch-suggest nil)))))

(defun office-reader-touch--maybe-offer (&rest _)
  "Offer touch mode once, from a document or Dired buffer, after a touch event."
  (when (and office-reader-touch--touch-seen
             (not office-reader-touch--suggested)
             office-reader-touch-suggest
             (not office-reader-touch-mode)
             (office-reader-touch--document-window-p (selected-window)))
    (office-reader-touch--offer)))

(add-variable-watcher 'touch-screen-events-received #'office-reader-touch--note-touch)
(add-hook 'window-buffer-change-functions #'office-reader-touch--maybe-offer)

;;;; The mode

(defvar office-reader-touch--saved-zone-width nil
  "Value of `office-reader-gesture-zone-width' before touch mode widened it.")

(defun office-reader-touch--apply-zone-width ()
  "Widen the tap zones, remembering the width to restore."
  (when (boundp 'office-reader-gesture-zone-width)
    (unless office-reader-touch--saved-zone-width
      (setq office-reader-touch--saved-zone-width office-reader-gesture-zone-width))
    (setq office-reader-gesture-zone-width office-reader-touch-zone-width)))

(defun office-reader-touch--restore-zone-width ()
  "Give the tap zones their width from before touch mode."
  (when (and office-reader-touch--saved-zone-width (boundp 'office-reader-gesture-zone-width))
    (setq office-reader-gesture-zone-width office-reader-touch--saved-zone-width))
  (setq office-reader-touch--saved-zone-width nil))

;;;###autoload
(define-minor-mode office-reader-touch-mode
  "Operate Office Reader with a finger or a mouse, no keyboard needed.
Large header-line controls, a long press for the context menu, page and
zoom pickers on the mode line, the on-screen keyboard and tappable
completions in prompts, OK and Cancel while a spreadsheet cell is edited, and
wider tap zones.  See the Commentary of office-reader-touch.el."
  :global t
  :group 'office-reader
  :keymap office-reader-touch-mode-map
  (if office-reader-touch-mode
      (progn
        (setq office-reader-commands-strip-filter #'office-reader-touch--strip-filter)
        (dolist (function office-reader-touch--mode-line-functions)
          (advice-add function :filter-return #'office-reader-touch--decorate-mode-line))
        (add-hook 'minibuffer-setup-hook #'office-reader-touch--minibuffer-setup)
        (advice-add 'office-reader-gesture-long-press :override #'office-reader-touch--long-press)
        (office-reader-touch--apply-zone-width))
    (setq office-reader-commands-strip-filter nil)
    (advice-remove 'office-reader-gesture-long-press #'office-reader-touch--long-press)
    (dolist (function office-reader-touch--mode-line-functions)
      (advice-remove function #'office-reader-touch--decorate-mode-line))
    (remove-hook 'minibuffer-setup-hook #'office-reader-touch--minibuffer-setup)
    (office-reader-touch--restore-zone-width))
  (force-mode-line-update t))

(with-eval-after-load 'office-reader-gesture
  (when office-reader-touch-mode
    (office-reader-touch--apply-zone-width)))

(provide 'office-reader-touch)
;;; office-reader-touch.el ends here
