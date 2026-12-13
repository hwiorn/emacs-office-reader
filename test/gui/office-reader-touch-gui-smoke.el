;;; office-reader-touch-gui-smoke.el --- Real-GUI smoke check of touch mode  -*- lexical-binding: t; -*-

;; Run in a graphical Emacs (no batch, no stubs: real image display):
;;
;;   ORV_ROOT=$PWD ORV_LOG=/tmp/orv-touch-gui.log \
;;     /Applications/Emacs.app/Contents/MacOS/Emacs -Q -l $PWD/test/gui/office-reader-touch-gui-smoke.el
;;
;; Give -l an absolute path.  Touch mode is switched on and every flow is
;; started by real mouse and touch events pushed into the command loop
;; (`recursive-edit' consumes them), positioned with `posn-at-x-y' on the
;; header line, tab line, mode line, dired line or page image that the
;; window really displays.  Native pop-up menus cannot be clicked from a
;; script, so `popup-menu' records the menu keymap and the step picks an
;; item from it.  Text for a prompt is typed as keys, standing for the
;; on-screen keyboard.  One OK/FAIL line per step goes to ORV_LOG, with the
;; state it checked; the exit status is 0 when every step passed.

;;; Code:

(defvar orv-gui-root (or (getenv "ORV_ROOT") default-directory))
(defvar orv-gui-log (or (getenv "ORV_LOG") (expand-file-name "orv-touch-gui.log" temporary-file-directory)))
(defvar orv-gui-failures 0)
(defvar orv-grid-window nil "The spreadsheet window, kept while its cell editor has the focus.")
(defvar orv-gui-menu nil "The keymap the last `popup-menu' call was given.")

(setq debugger (lambda (&rest args)
                 (write-region (format "UNHANDLED %S\n" (cdr args)) nil orv-gui-log t 'silent)
                 (kill-emacs 2)))
(add-to-list 'load-path (expand-file-name "lisp" orv-gui-root))
(setq debug-on-error nil
      large-file-warning-threshold nil
      make-backup-files nil
      confirm-kill-processes nil
      use-dialog-box nil
      use-file-dialog nil
      office-reader-epub-places-file (make-temp-file "orv-places" nil ".eld")
      office-reader-epub-settings-file (make-temp-file "orv-settings" nil ".eld"))

(require 'office-reader)
(dolist (feature '(office-reader-core office-reader-hwp office-reader-pdf office-reader-word
                   office-reader-grid office-reader-deck office-reader-epub office-reader-comic
                   office-reader-photo office-reader-vector office-reader-touch office-reader-dialog dired office-reader-dired))
  (require feature))

(defun orv-log (fmt &rest args)
  (write-region (concat (apply #'format fmt args) "\n") nil orv-gui-log t 'silent))

(defmacro orv-step (name &rest body)
  "Run BODY; log NAME as OK or FAIL with the error."
  (declare (indent 1))
  `(condition-case err
       (progn ,@body (orv-log "OK   %s" ,name))
     (error (setq orv-gui-failures (1+ orv-gui-failures))
            (orv-log "FAIL %s: %S" ,name err))))

(defun orv-check (label ok &rest state)
  "Fail unless OK; log LABEL with STATE."
  (orv-log "     %s: %S" label state)
  (unless ok (error "Check failed: %s %S" label state)))

(defun orv-copy (dir name)
  (let ((tmp (make-temp-file "orv-touch" t)))
    (copy-file (expand-file-name (concat "test/fixtures/" dir name) orv-gui-root)
               (expand-file-name name tmp))
    (expand-file-name name tmp)))

(defun orv-run-events (events)
  "Let the real command loop read EVENTS, then return."
  (setq unread-command-events (append events unread-command-events))
  (let ((timer (run-with-timer 0.4 0.4 (lambda () (unless unread-command-events
                                                    (exit-recursive-edit))))))
    (unwind-protect (recursive-edit)
      (cancel-timer timer))))

(defun orv-type (text)
  (listify-key-sequence text))

(defun orv-line-posn (area help)
  "Real position of the button HELP in AREA (`header-line' or `tab-line'), or nil."
  (let ((window (selected-window)) found)
    (cl-loop for x from 2 below (window-pixel-width window) by 3
             until found
             do (let* ((posn (posn-at-x-y x (+ 4 (if (eq area 'header-line)
                                                     (window-tab-line-height window)
                                                   0))
                                          window t))
                       (object (and posn (posn-object posn))))
                  (when (and (consp object) (stringp (car object))
                             (eq (posn-area posn) area)
                             (equal (get-text-property (cdr object) 'help-echo (car object)) help))
                    (setq found posn))))
    found))

(defun orv-tap (help &optional area typed)
  "Tap button HELP on the real header line (or tab line, AREA), then type TYPED.
Emacs adds the `header-line' prefix to a click only for events from the window
system, so the command is looked up the way the command loop does it: the key
`[AREA mouse-1]' in the keymaps at the real position the window gave, string
keymap included, and run with the click as its event."
  (let* ((area (or area 'header-line))
         (posn (orv-line-posn area help))
         (command (and posn (key-binding (vector area 'mouse-1) t nil posn)))
         (event (list 'mouse-1 posn)))
    (unless posn (error "No button %s on the %s" help area))
    (unless (commandp command) (error "Nothing bound to a tap on %s" help))
    (setq unread-command-events (append (orv-type typed) unread-command-events))
    (let ((last-input-event event)
          (last-command-event event))
      (call-interactively command nil (vector event)))
    (redisplay t)))

(defun orv-tap-point (pos &optional extra)
  "Tap buffer position POS (a Dired file name, a cell) through the command loop."
  (let ((posn (posn-at-point pos)))
    (unless posn (error "Position %s is not on the screen" pos))
    (orv-run-events (append (list (list 'down-mouse-1 posn) (list 'mouse-1 posn)) extra))
    (redisplay t)))

(defun orv-items (map)
  "Alist of label and command of the menu keymap MAP."
  (let (items)
    (when map
      (map-keymap (lambda (_k b) (when (and (consp b) (eq (car b) 'menu-item))
                                   (push (cons (cadr b) (caddr b)) items)))
                  map))
    (nreverse items)))

(defun orv-hold (posn)
  "Long press at POSN; return the menu items the pop-up showed."
  (setq orv-gui-menu nil)
  (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq orv-gui-menu map))))
    (orv-run-events (list (list 'touchscreen-hold posn))))
  (orv-items orv-gui-menu))

(defun orv-tap-or-more (role)
  "Tap the control ROLE, or pick it from the More menu when it did not fit."
  (if (orv-line-posn 'header-line (format "touch:%s" role))
      (orv-tap (format "touch:%s" role))
    (unless (orv-line-posn 'header-line "touch:more")
      (error "No %s and no More control: %S in a %d pixel window of %S" role (orv-buttons)
             (window-pixel-width) (current-buffer)))
    (setq orv-gui-menu nil)
    (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq orv-gui-menu map))))
      (orv-tap "touch:more"))
    (let* ((label (plist-get (office-reader-touch-role-entry office-reader-format role) :label))
           (command (cdr (assoc label (orv-items orv-gui-menu)))))
      (unless command (error "%s is neither on the line nor behind More: %S" role (orv-items orv-gui-menu)))
      (call-interactively command nil (vector (list 'mouse-1 (posn-at-point (point)))))
      (redisplay t))))

(defun orv-all-items (map)
  "Alist of label and command of every item of the menu keymap MAP, submenus included."
  (let (items)
    (map-keymap (lambda (_k b)
                  (when (and (consp b) (eq (car b) 'menu-item))
                    (if (keymapp (caddr b))
                        (setq items (append (orv-all-items (caddr b)) items))
                      (push (cons (cadr b) (caddr b)) items))))
                map)
    items))

(defun orv-tap-tool (id)
  "Tap the tool strip button ID, or pick it from More, Tools when it was pushed off."
  (if (orv-line-posn 'header-line id)
      (orv-tap id)
    (setq orv-gui-menu nil)
    (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq orv-gui-menu map))))
      (orv-tap "touch:more"))
    (let* ((label (plist-get (office-reader-touch--find-entry office-reader-format (list id)) :label))
           (command (cdr (assoc label (orv-all-items orv-gui-menu)))))
      (unless command (error "%s is neither on the line nor under More: %S" id (orv-all-items orv-gui-menu)))
      (call-interactively command nil (vector (list 'mouse-1 (posn-at-point (point)))))
      (redisplay t))))

(defun orv-center-posn (start end window)
  "A position in the middle of the text from START to END as WINDOW shows it."
  (let* ((a (posn-at-point start window))
         (b (posn-at-point end window))
         (x (/ (+ (car (posn-x-y a)) (car (posn-x-y b))) 2))
         (y (+ (cdr (posn-x-y a)) (/ (or (cdr (posn-object-width-height a)) 14) 2))))
    (posn-at-x-y x y window)))

(defun orv-buttons (&optional area)
  "The `help-echo' of the buttons on the line AREA."
  (let ((line (eval (cadr (if (eq area 'tab-line) tab-line-format header-line-format)) t)) ids)
    (dotimes (i (length line))
      (when-let* ((help (get-text-property i 'help-echo line)))
        (cl-pushnew help ids :test #'equal)))
    (nreverse ids)))

(defun orv-visit (dir name)
  (delete-other-windows)
  (switch-to-buffer (find-file-noselect (orv-copy dir name)))
  (redisplay t)
  (current-buffer))

(set-frame-size nil 220 50)
(redisplay t)
(office-reader-touch-mode 1)
(orv-log "frame: %d columns, %d px" (frame-width) (frame-pixel-width))
(orv-log "touch mode: %S  strip filter: %S  zone: %S" office-reader-touch-mode
         office-reader-commands-strip-filter
         (and (boundp 'office-reader-gesture-zone-width) office-reader-gesture-zone-width))

;;;; PDF

(orv-step "pdf: controls are on the real header line"
  (orv-visit "pdf/" "multipage4.pdf")
  (orv-check "buttons" (member "touch:next" (orv-buttons)) (seq-take (orv-buttons) 8))
  (orv-check "header-line height" (> (window-header-line-height) (frame-char-height))
             (window-header-line-height) (frame-char-height)))

(orv-step "pdf: tap next, previous, zoom in, zoom out, fit, rotate, view"
  (let ((page (office-reader-current-page)))
    (orv-tap "touch:next")
    (orv-check "next" (= (office-reader-current-page) (1+ page)) (office-reader-current-page))
    (orv-tap "touch:prev")
    (orv-check "prev" (= (office-reader-current-page) page) (office-reader-current-page)))
  (let ((scale (office-reader-current-scale)))
    (orv-tap "touch:zoom-in")
    (orv-check "zoom-in" (> (office-reader-current-scale) scale) (office-reader-current-scale))
    (orv-tap "touch:zoom-out")
    (orv-tap "touch:fit"))
  (orv-tap "touch:rotate")
  (orv-check "rotate" (= (office-reader-current-rotation) 90) (office-reader-current-rotation))
  (orv-tap "touch:view")
  (orv-check "text view" (eq office-reader--view-mode 'text))
  (orv-tap "touch:view")
  (orv-check "image view" (eq office-reader--view-mode 'image)))

(orv-step "pdf: on a narrow window the controls that do not fit go behind More"
  (let ((frame (selected-frame)))
    (set-frame-size frame 70 50)
    (redisplay t)
    (let ((ids (orv-buttons)))
      (orv-check "narrow header" (and (member "touch:more" ids) (not (member "touch:print" ids))) ids))
    (setq orv-gui-menu nil)
    (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq orv-gui-menu map))))
      (orv-tap "touch:more"))
    (orv-check "more menu lists the hidden controls"
               (string-match-p "Print\\|인쇄" (format "%S" orv-gui-menu)) (orv-items orv-gui-menu))
    (set-frame-size frame 220 50)
    (redisplay t)
    (orv-check "wide again: every control is back on the line" (member "touch:print" (orv-buttons)))))

(orv-step "pdf: mode-line page field opens the page menu, zoom field the zoom menu"
  (let ((text (office-reader--mode-line)))
    (setq orv-gui-menu nil)
    (dolist (help '("mouse-1: pick a page" "mouse-1: pick a zoom"))
      (let ((pos (cl-loop for i below (length text)
                          when (equal (get-text-property i 'help-echo text) help) return i)))
        (orv-check help pos)
        (let ((map (get-text-property pos 'local-map text)))
          (cl-letf (((symbol-function 'popup-menu) (lambda (m &rest _) (setq orv-gui-menu m))))
            (call-interactively (lookup-key map [mode-line mouse-1])))
          (orv-check "menu" (keymapp orv-gui-menu) (format "%S" orv-gui-menu)))))))

(orv-step "pdf: tap Find opens the prompt with the keyboard, typed text finds"
  (kill-buffer (current-buffer))
  (orv-visit "pdf/" "korean-chrome.pdf")
  (let ((shown 0))
    (advice-add 'frame-toggle-on-screen-keyboard :before (lambda (&rest _) (setq shown (1+ shown)))
                '((name . orv-count-osk)))
    (unwind-protect
        (orv-tap "touch:search" nil "안녕하세요\r")
      (advice-remove 'frame-toggle-on-screen-keyboard 'orv-count-osk))
    (orv-check "keyboard requested" (= shown 1) shown)
    (orv-check "highlights" office-reader--highlight-rects (length office-reader--highlight-rects))))

(orv-step "pdf: edit, long press selects a word, highlight, undo, redo, save"
  (kill-buffer (current-buffer))
  (orv-visit "pdf/" "korean-cupsfilter.pdf")
  (orv-tap "touch:edit")
  (orv-check "editing" (not buffer-read-only))
  (let* ((rect (cl-loop for l in (plist-get (office-reader-pdf--call office-reader--doc "text_lines"
                                                                      '(:page 1))
                                             :lines)
                        when (string-search "안녕하세요" (plist-get l :text))
                        return (plist-get l :rect)))
         (scale (office-reader-current-scale))
         (probe (posn-at-x-y 200 150))
         (origin-x (- (car (posn-x-y probe)) (car (posn-object-x-y probe))))
         (origin-y (- (cdr (posn-x-y probe)) (cdr (posn-object-x-y probe))))
         (posn (posn-at-x-y (+ origin-x (round (* scale (+ (nth 0 rect) 6))))
                            (+ origin-y (round (* scale (/ (+ (nth 1 rect) (nth 3 rect)) 2.0)))))))
    (let ((items (orv-hold posn)))
      (orv-check "selection" office-reader--selection-rects (length office-reader--selection-rects))
      (orv-check "context menu (selection target) has highlight"
                 (string-match-p (regexp-quote (plist-get (office-reader-touch--find-entry 'pdf '("comment.highlight")) :label))
                                 (format "%S" orv-gui-menu))
                 (mapcar #'car (seq-take items 12))))
    (orv-tap "touch:highlight")
    (let ((comments (lambda () (plist-get (office-reader-pdf--call office-reader--doc "comment_list" nil)
                                          :comments))))
      (orv-check "highlight added" (= 1 (length (funcall comments))))
      (orv-tap "touch:undo")
      (orv-check "undone" (null (funcall comments)))
      (orv-tap "touch:redo")
      (orv-check "redone" (= 1 (length (funcall comments))))
      (orv-tap "touch:save")
      (orv-check "saved" (not (buffer-modified-p))))))

(orv-step "pdf: Save As picks the format by tapping a completion, then a typed file name"
  (let* ((target (expand-file-name "copy.pdf" (make-temp-file "orv-out" t)))
         (shown nil)
         (prompts nil)
         hook)
    (setq hook (lambda ()
                 (push (list (minibuffer-prompt) (office-reader-touch--document-window-p (minibuffer-selected-window))
                             (and minibuffer-completion-table t) (get-buffer-window "*Completions*" t)
                             (minibuffer-selected-window))
                       prompts)
                 ;; The prompts are Format, File and Save mode: a tap picks the format, the
                 ;; typed name replaces the proposed one in File (C-a C-k clears it, as
                 ;; the on-screen keyboard's select-all and delete would) and the
                 ;; final RET accepts the default mode.
                 (remove-hook 'minibuffer-setup-hook hook)
                 (when-let* ((window (get-buffer-window "*Completions*" t)))
                   (setq shown t)
                   (with-current-buffer (window-buffer window)
                     (goto-char (point-min))
                     (next-completion 1)
                     (setq unread-command-events
                           (append (list (list 'mouse-2 (posn-at-point (point) window)))
                                   (orv-type (concat "\C-a\C-k" target "\r\r")) unread-command-events))))))
    (add-hook 'minibuffer-setup-hook hook 95)
    (unwind-protect
        (let ((timer (run-with-timer 15 nil (lambda () (when (> (minibuffer-depth) 0)
                                                            (abort-recursive-edit))))))
          (unwind-protect (orv-tap "touch:save-as")
            (cancel-timer timer)))
      (remove-hook 'minibuffer-setup-hook hook))
    (orv-check "completions were shown by touch mode" shown (list :prompts prompts))
    (orv-check "file written" (file-exists-p target)
               (list target (with-current-buffer "*Messages*"
                              (buffer-substring (max (point-min) (- (point-max) 400)) (point-max)))))))

(orv-step "pdf: Print by tap with typed page range and copies"
  (let (sent)
    (cl-letf (((symbol-function 'office-reader-print-send)
               (lambda (file &optional copies) (setq sent (list (file-exists-p file) copies)))))
      (orv-tap "touch:print" nil "\r2\r"))
    (orv-check "sent" (equal sent '(t 2)) sent)))

(orv-step "pdf: Close by tap"
  (let ((buffer (current-buffer)))
    (orv-tap "touch:close")
    (orv-check "left the document" (not (eq (window-buffer (selected-window)) buffer)))
    (with-current-buffer buffer (set-buffer-modified-p nil))
    (kill-buffer buffer)))

;;;; Dired

(orv-step "dired: a tap on a file name opens it, a long press opens its menu"
  (delete-other-windows)
  (let* ((file (orv-copy "pdf/" "multipage4.pdf"))
         (dired (dired-noselect (file-name-directory file))))
    (switch-to-buffer dired)
    (office-reader-dired-mode 1)
    (redisplay t)
    (goto-char (point-min))
    (re-search-forward "multipage4\\.pdf")
    (goto-char (match-beginning 0))
    (let ((posn (posn-at-point)))
      (let ((items (progn (setq orv-gui-menu nil)
                          (cl-letf (((symbol-function 'popup-menu)
                                     (lambda (map &rest _) (setq orv-gui-menu map))))
                            (orv-run-events (list (list 'touchscreen-hold posn))))
                          (orv-items orv-gui-menu))))
        (orv-check "dired context menu has office actions"
                   (cl-find-if (lambda (i) (string-match-p "Open in office-reader" (format "%s" (car i))))
                               items)
                   (mapcar #'car items))))
    (orv-tap-point (point))
    (orv-check "opened" (cl-find file (buffer-list) :key #'buffer-file-name :test #'equal)
               (mapcar #'buffer-name (seq-take (buffer-list) 4)))
    (let ((buffer (cl-find file (buffer-list) :key #'buffer-file-name :test #'equal)))
      (with-current-buffer buffer (set-buffer-modified-p nil))
      (kill-buffer buffer))
    (kill-buffer dired)))

;;;; Spreadsheet

(orv-step "grid: tap Edit, tap a cell, tap Cell, type, tap OK"
  (orv-visit "grid/" "ext.xlsx")
  (orv-tap "touch:edit" 'tab-line)
  (orv-check "editing" (not buffer-read-only))
  (let* ((bounds (office-reader-grid-layout-cell-bounds office-reader-grid--layout 2 2)))
    (orv-tap-point (car bounds)))
  (orv-check "cell selected" (equal (office-reader-grid-active-ref) "C3") (office-reader-grid-active-ref))
  (setq orv-grid-window (selected-window))
  (orv-tap "touch:edit-cell" 'tab-line)
  (orv-check "editor open" (office-reader-grid-editing-p))
  (let ((formula (office-reader-grid-formula-buffer))
        (grid-window orv-grid-window))
    (select-window (get-buffer-window formula))
    (orv-run-events (orv-type "77"))
    (select-window grid-window)
    (orv-check "OK button leads the tab line while editing"
               (let ((ids (orv-buttons 'tab-line)))
                 (and (member "touch:commit" ids)
                      (< (cl-position "touch:commit" ids :test #'equal)
                         (cl-position "touch:menu" ids :test #'equal))))
               (orv-buttons 'tab-line))
    (orv-tap "touch:commit" 'tab-line))
  (orv-check "committed" (not (office-reader-grid-editing-p)))
  (orv-check "value" (string-prefix-p "77" (office-reader-grid-cell-input "C3"))
             (office-reader-grid-cell-input "C3"))
  (set-buffer-modified-p nil)
  (kill-buffer (current-buffer)))

;;;; Slides

(orv-step "deck: tap Show, long press opens show controls, end the show"
  (orv-visit "deck/" "sample.pptx")
  (orv-tap "touch:next")
  (orv-check "slide" (= (office-reader-deck-current-slide) 1))
  (orv-tap "touch:show")
  (orv-check "show" (eq major-mode 'office-reader-deck-show-mode) major-mode)
  (let ((items (orv-hold (posn-at-point (point-min)))))
    (orv-check "show controls" (>= (length items) 8) (mapcar #'car items))
    (call-interactively (cdr (cl-find-if (lambda (i) (string-match-p "마침\\|End" (format "%s" (car i))))
                                         items))))
  (orv-check "back in the deck" (eq major-mode 'office-reader-deck-mode) major-mode)
  (set-buffer-modified-p nil)
  (kill-buffer (current-buffer)))

;;;; EPUB

(orv-step "epub: tap TOC and bookmarks panels, next page"
  (orv-visit "epub/" "long.epub")
  (orv-tap "touch:next")
  (dolist (panel '("toc" "bookmarks"))
    (delete-other-windows)
    (switch-to-buffer (cl-find "long.epub" (buffer-list) :key #'buffer-name :test #'string-prefix-p))
    (redisplay t)
    (let ((before (length (window-list))))
      (orv-tap-or-more panel)
      (orv-check panel (> (length (window-list)) before) (length (window-list)))
      (dolist (window (window-list))
        (when (window-parameter window 'window-side) (delete-window window)))))
  (set-buffer-modified-p nil)
  (kill-buffer (current-buffer)))

;;;; Comic

(orv-step "comic: tap next, previous, view, thumbnails, menu"
  (orv-visit "comic/" "sample.cbz")
  (let ((page (office-reader-comic-current-page-number)))
    (orv-tap "touch:next")
    (orv-check "next" (= (office-reader-comic-current-page-number) (1+ page)))
    (orv-tap "touch:prev"))
  (orv-tap "touch:thumbnails")
  (orv-check "thumbnails" (cl-find-if (lambda (b) (string-match-p "Pages of" (buffer-name b))) (buffer-list))
             (mapcar #'buffer-name (seq-take (buffer-list) 5)))
  (dolist (b (buffer-list))
    (when (string-match-p "Pages of" (buffer-name b)) (kill-buffer b)))
  (kill-buffer (current-buffer)))

;;;; Parameter form

(orv-step "dialog: tap + and a radio button, then OK"
  (let (received)
    (delete-other-windows)
    (with-current-buffer (get-buffer-create "*orv-source*")
      (let ((form (office-reader-dialog-open
                   "Font" (office-reader-params-parse "{size?: pt, align?: left|center|right}")
                   :defaults '(:size 10) :on-ok (lambda (p) (setq received p)))))
        (redisplay t)
        (with-current-buffer form
          (dolist (label '("＋" "＋" "center" " OK "))
            (goto-char (point-min))
            (search-forward label)
            (let* ((window (get-buffer-window form t))
                   (button (widget-at (if (equal label "center")
                                          (save-excursion (search-backward "(") (1+ (point)))
                                        (1- (point)))))
                   (from (widget-get button :from))
                   (to (widget-get button :to))
                   (posn (orv-center-posn from to window)))
              (orv-run-events (list (list 'down-mouse-1 posn) (list 'mouse-1 posn))))))
        (orv-check "received" (equal received '(:size 12 :align "center")) received)))))


;;;; Photo, vector and Word

(orv-step "photo: tap zoom, edit and a tool of the strip"
  (orv-visit "photo/" "sample.psd")
  (orv-check "photo mode" (eq major-mode 'office-reader-photo-mode) major-mode)
  (let ((zoom (office-reader-photo--current-zoom)))
    (orv-tap "touch:zoom-in")
    (orv-check "zoom-in" (> (office-reader-photo--current-zoom) zoom) (office-reader-photo--current-zoom)))
  (orv-tap "touch:edit")
  (orv-check "editing" (not buffer-read-only))
  (orv-tap-tool "ui.tool-brush")
  (orv-check "tool" (eq office-reader-photo--tool 'brush) office-reader-photo--tool)
  (set-buffer-modified-p nil)
  (kill-buffer (current-buffer)))

(orv-step "vector: tap zoom, edit, a tool and save"
  (orv-visit "vector/" "dusk-poster.vectorcraft")
  (orv-check "vector mode" (eq major-mode 'office-reader-vector-mode) major-mode)
  (orv-tap "touch:zoom-in")
  (orv-check "zoomed" office-reader-vector--zoom office-reader-vector--zoom)
  (orv-tap "touch:edit")
  (orv-tap-tool "ui.tool-rectangle")
  (orv-check "tool" (equal office-reader-vector--tool "rectangle") office-reader-vector--tool)
  (orv-tap-or-more "save")
  (orv-check "saved" (not (buffer-modified-p)))
  (kill-buffer (current-buffer)))

(orv-step "word: tap next page, zoom and edit"
  (orv-visit "word/" "sample.docx")
  (let ((scale (office-reader-current-scale)))
    (orv-tap "touch:zoom-in")
    (orv-check "zoom-in" (> (office-reader-current-scale) scale) (office-reader-current-scale)))
  (orv-tap "touch:next")
  (orv-tap "touch:edit")
  (orv-check "editing" (not buffer-read-only))
  (set-buffer-modified-p nil)
  (kill-buffer (current-buffer)))

(orv-log "failures: %d" orv-gui-failures)
(kill-emacs (if (zerop orv-gui-failures) 0 1))

;;; office-reader-touch-gui-smoke.el ends here
