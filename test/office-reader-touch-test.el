;;; office-reader-touch-test.el --- Touch and mouse-only tests  -*- lexical-binding: t; -*-

;; Every flow here is started by a mouse or touch event.  A tap is looked up
;; the way Emacs does it: the text under the finger carries a keymap (the
;; header line, the mode line) or the buffer's keymaps bind the event; the
;; command found there runs with a real event list as `last-input-event'.
;; Text typed into a prompt stands for the on-screen keyboard.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'seq)
(require 'office-reader-touch)
(require 'office-reader-command-map)
(require 'office-reader-dialog)
(dolist (feature '(office-reader-hwp office-reader-word office-reader-pdf office-reader-epub
                   office-reader-grid office-reader-deck office-reader-comic))
  (require feature))

(defconst ort-test--formats office-reader-command-map-formats)

(defmacro ort-test--with-touch (&rest body)
  "Run BODY with touch mode on, and off again afterwards."
  (declare (indent 0))
  `(let ((office-reader-touch-mode nil)
         (office-reader-commands-strip-filter nil))
     (unwind-protect (progn (office-reader-touch-mode 1) ,@body)
       (office-reader-touch-mode -1))))

(defmacro ort-test--displayed (&rest body)
  "Run BODY with the current buffer shown in the selected window, as a click needs."
  (declare (indent 0))
  `(save-window-excursion
     (set-window-buffer (selected-window) (current-buffer))
     ,@body))

(defmacro ort-test--in-format (format &rest body)
  "Run BODY in a temporary buffer that is a read-only FORMAT document."
  (declare (indent 1))
  `(with-temp-buffer
     (setq-local office-reader-format ,format)
     (setq-local buffer-read-only t)
     (setq-local header-line-format '(:eval (office-reader-commands-tool-strip)))
     (save-window-excursion
       (set-window-buffer (selected-window) (current-buffer))
       ,@body)))

;;;; Events

(defun ort-test--posn (area object text-pos)
  "A mouse position in AREA of the selected window as Emacs delivers it."
  (list (selected-window) area (cons 40 12) 0 object text-pos (cons 3 0) nil
        (cons 0 0) (cons 8 16)))

(defun ort-test--click-event (string pos)
  "A `mouse-1' event on STRING at POS in the header line."
  (list 'mouse-1 (ort-test--posn 'header-line (cons string pos) pos)))

(defun ort-test--run (command event)
  "Run COMMAND the way the command loop runs it for EVENT."
  (let ((last-input-event event)
        (last-command-event event))
    (call-interactively command nil (vector event))))

(defun ort-test--string-button (string help prefix-key)
  "Command the text of STRING with `help-echo' HELP runs on a click, or nil.
PREFIX-KEY is the mouse area key, `header-line' or `mode-line'."
  (let ((pos (cl-loop for i below (length string)
                      when (equal (get-text-property i 'help-echo string) help) return i)))
    (when pos
      (let* ((map (or (get-text-property pos 'keymap string)
                      (get-text-property pos 'local-map string)))
             (command (and map (lookup-key map (vector prefix-key 'mouse-1)))))
        (and (commandp command) (cons command pos))))))

(defun ort-test--header ()
  "The header line of the current buffer, text properties kept.
`format-mode-line' returns nothing in batch Emacs, so the `:eval' form every
format's header line is gets evaluated here."
  (should (eq (car-safe header-line-format) :eval))
  (or (eval (cadr header-line-format) t) ""))

(defun ort-test--tap (help)
  "Tap the header-line button with `help-echo' HELP; return the command it ran."
  (let* ((header (ort-test--header))
         (found (ort-test--string-button header help 'header-line)))
    (unless found (error "No header-line button %s in %S" help (substring-no-properties header)))
    (ort-test--run (car found) (ort-test--click-event header (cdr found)))
    (car found)))

(defun ort-test--button-ids ()
  "The `help-echo' of every header-line button of the current buffer."
  (let ((header (ort-test--header)) ids)
    (dotimes (i (length header))
      (when-let* ((help (get-text-property i 'help-echo header)))
        (cl-pushnew help ids :test #'equal)))
    (nreverse ids)))

;;;; Roles and reachability

(defconst ort-test--required-roles
  '((hwp prev next zoom-in zoom-out search edit undo redo save save-as print close)
    (word prev next zoom-in zoom-out search edit undo redo save save-as print close)
    (pdf prev next zoom-in zoom-out search edit undo redo save save-as print close)
    (epub prev next search edit undo redo save save-as print close toc bookmarks highlight)
    (grid prev next zoom-in zoom-out search edit undo redo save save-as print close edit-cell)
    (deck prev next zoom-in zoom-out edit undo redo save save-as print close show)
    (comic prev next zoom-in zoom-out edit undo redo save save-as close thumbnails))
  "Roles each format must offer a touch control for.")

(ert-deftest ort-every-format-fills-the-roles-a-touch-user-needs ()
  (dolist (spec ort-test--required-roles)
    (dolist (role (cdr spec))
      (should (office-reader-touch-role-entry (car spec) role)))))

(ert-deftest ort-every-role-id-names-a-row-of-some-format ()
  (let ((ids (cl-loop for format in ort-test--formats
                      append (mapcar (lambda (e) (plist-get e :id))
                                     (office-reader-commands-entries format)))))
    (dolist (role office-reader-touch--role-ids)
      (dolist (id (cdr role))
        (should (member id ids))))))

(defun ort-test--unreachable (format)
  "Ids of FORMAT's visible rows no menu, context menu, strip or touch control reaches."
  (office-reader-command-map-mouse-unreachable
   (office-reader-command-map-rows format)
   (office-reader-command-map--read-engine format)
   (lambda (id) (office-reader-touch-mouse-covered-p format id))))

(ert-deftest ort-every-command-map-row-is-reachable-by-mouse-or-touch ()
  (should (equal nil
                 (cl-loop for format in ort-test--formats
                          for ids = (ort-test--unreachable format)
                          when ids collect (cons format ids)))))

(ert-deftest ort-pointer-gestures-only-excuse-rows-that-exist ()
  (let ((rows (cl-loop for format in ort-test--formats
                       append (mapcar (lambda (r) (plist-get r :id))
                                      (office-reader-command-map-rows format)))))
    (dolist (pair office-reader-touch--pointer-ids)
      (should (cl-some (lambda (id) (string-match-p (car pair) id)) rows)))))

(ert-deftest ort-a-menu-less-row-without-a-touch-answer-is-found ()
  (let ((rows (append '((:id "ui.keys-only-test" :ko "키" :mode both :keys (:emacs "C-c C-q")))
                      (office-reader-command-map-rows 'pdf))))
    (should (equal '("ui.keys-only-test")
                   (office-reader-command-map-mouse-unreachable
                    rows (office-reader-command-map--read-engine 'pdf)
                    (lambda (id) (office-reader-touch-mouse-covered-p 'pdf id)))))))

;;;; Mode

(ert-deftest ort-touch-mode-is-a-global-opt-in-minor-mode ()
  (should-not (default-value 'office-reader-touch-mode))
  (should (eq (get 'office-reader-touch-mode 'custom-group) nil))
  (should (memq 'office-reader-touch-mode (mapcar #'car (get 'office-reader 'custom-group))))
  (should-not office-reader-commands-strip-filter)
  (ort-test--with-touch
    (should office-reader-touch-mode)
    (should (eq office-reader-commands-strip-filter #'office-reader-touch--strip-filter)))
  (should-not office-reader-commands-strip-filter))

(ert-deftest ort-touch-mode-widens-the-tap-zones-and-restores-them ()
  (defvar office-reader-gesture-zone-width)
  (let ((office-reader-gesture-zone-width 0.33)
        (office-reader-touch--saved-zone-width nil))
    (ort-test--with-touch
      (should (= office-reader-gesture-zone-width 0.4)))
    (should (= office-reader-gesture-zone-width 0.33))))

(ert-deftest ort-touch-mode-is-never-switched-on-by-the-offer-unless-asked ()
  (let ((office-reader-touch--suggested nil)
        (office-reader-touch--touch-seen t)
        (office-reader-touch-suggest t)
        (office-reader-touch-mode nil)
        (answers '(later enable never))
        saved)
    (cl-letf (((symbol-function 'display-popup-menus-p) #'always)
              ((symbol-function 'x-popup-dialog) (lambda (&rest _) (pop answers)))
              ((symbol-function 'office-reader-touch--document-window-p) #'always)
              ((symbol-function 'customize-save-variable)
               (lambda (var value) (push (cons var value) saved))))
      (unwind-protect
          (progn
            (office-reader-touch--maybe-offer)
            (should-not office-reader-touch-mode)
            (should office-reader-touch--suggested)
            (office-reader-touch--maybe-offer)
            (should-not office-reader-touch-mode)
            (should (equal answers '(enable never)))
            (setq office-reader-touch--suggested nil)
            (office-reader-touch--maybe-offer)
            (should office-reader-touch-mode)
            (office-reader-touch-mode -1)
            (setq office-reader-touch--suggested nil)
            (office-reader-touch--maybe-offer)
            (should (equal saved '((office-reader-touch-suggest))))
            (should-not office-reader-touch-mode))
        (office-reader-touch-mode -1)))))

(ert-deftest ort-no-offer-without-a-touch-event-or-in-other-buffers ()
  (let ((office-reader-touch--suggested nil)
        (office-reader-touch--touch-seen nil)
        offered)
    (cl-letf (((symbol-function 'office-reader-touch--offer) (lambda () (setq offered t)))
              ((symbol-function 'office-reader-touch--document-window-p) #'always))
      (office-reader-touch--maybe-offer)
      (should-not offered)
      (setq office-reader-touch--touch-seen t)
      (cl-letf (((symbol-function 'office-reader-touch--document-window-p) #'ignore))
        (office-reader-touch--maybe-offer)
        (should-not offered))
      (office-reader-touch--maybe-offer)
      (should offered))))

(ert-deftest ort-the-first-touch-event-is-noticed-by-a-variable-watcher ()
  (let ((office-reader-touch--touch-seen nil)
        (touch-screen-events-received nil))
    (setq touch-screen-events-received t)
    (should office-reader-touch--touch-seen)))

;;;; Header line controls

(ert-deftest ort-the-header-line-gets-large-controls-in-front-of-the-strip ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (let* ((header (ort-test--header))
             (ids (ort-test--button-ids)))
        (should (equal (seq-take ids 4) '("touch:menu" "touch:palette" "touch:prev" "touch:next")))
        (should (member "touch:zoom-in" ids))
        (should (member "ui.toggle-read-only" ids))
        (should (< (cl-position "touch:next" ids :test #'equal)
                   (cl-position "ui.toggle-read-only" ids :test #'equal)))
        (should (cl-some (lambda (i) (eq (car (ensure-list (get-text-property i 'face header)))
                                         'office-reader-touch-button))
                         (number-sequence 0 (1- (length header)))))))))

(ert-deftest ort-the-tool-strip-shows-in-touch-mode-even-when-it-is-switched-off ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (setq-local office-reader-tool-strip nil)
      (should (member "touch:next" (ort-test--button-ids)))
      (should-not (member "ui.toggle-read-only" (ort-test--button-ids))))))

(ert-deftest ort-without-touch-mode-the-header-line-is-the-plain-strip ()
  (ort-test--in-format 'pdf
    (should-not (cl-some (lambda (id) (string-prefix-p "touch:" id)) (ort-test--button-ids)))))

(ert-deftest ort-every-control-runs-the-command-of-its-role ()
  (ort-test--with-touch
    (dolist (format ort-test--formats)
      (ort-test--in-format format
        (let ((header (ort-test--header)))
          (pcase-dolist (`(,role ,_) office-reader-touch--controls)
            (let ((found (ort-test--string-button header (format "touch:%s" role) 'header-line))
                  (entry (and (not (memq role '(menu palette context)))
                              (office-reader-touch-role-entry format role))))
              (cond (entry (should found)
                           (should (eq (car found)
                                       (if (eq role 'edit-cell)
                                           #'office-reader-touch-edit-cell
                                         (plist-get entry :command)))))
                    ((memq role '(menu palette context)) (should found))
                    (t (should-not found))))))))))

(ert-deftest ort-the-edit-control-says-what-a-tap-does ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (should (string-match-p "Edit" (substring-no-properties (ort-test--header))))
      (setq buffer-read-only nil)
      (should (string-match-p "Read" (substring-no-properties (ort-test--header)))))))

(ert-deftest ort-the-menu-button-pops-up-every-ribbon-tab-of-the-format ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (use-local-map (plist-get (office-reader-commands-table 'pdf) :view))
      (let (shown)
        (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
          (should (eq (ort-test--tap "touch:menu") #'office-reader-touch-menu)))
        (should (keymapp shown))
        (should (string-match-p "office-reader-tab-" (format "%S" shown)))))))

(ert-deftest ort-the-context-button-opens-the-context-menu-mouse-3-opens ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (use-local-map (plist-get (office-reader-commands-table 'pdf) :view))
      (let (called)
        (cl-letf (((symbol-function 'office-reader-context-menu) (lambda (&optional e) (setq called (list e))))
                  ((symbol-function 'key-binding)
                   (lambda (key &rest _) (and (equal key [down-mouse-3]) 'office-reader-context-menu))))
          (ort-test--tap "touch:context"))
        (should (equal called '(nil)))))))

(ert-deftest ort-the-palette-button-runs-the-command-palette-with-clickable-completions ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (let ((prompted
             (catch 'prompted
               (cl-letf (((symbol-function 'completing-read)
                          (lambda (prompt table &rest _) (throw 'prompted (cons prompt table)))))
                 (ort-test--tap "touch:palette")))))
        (should (equal (car prompted) "Command: "))
        (should (> (length (cdr prompted)) 100))))))

;;;; Pickers on the mode line

(defun ort-test--mode-line-sample ()
  "A mode-line position like the core's: page, clickable zoom, state."
  (concat " P3/9"
          (propertize " 100%" 'local-map office-reader--zoom-click-map)
          "[IMG][RO]"))

(ert-deftest ort-the-page-and-zoom-fields-of-the-mode-line-open-pickers ()
  (let* ((text (office-reader-touch--decorate-mode-line (ort-test--mode-line-sample)))
         (page (ort-test--string-button text "mouse-1: pick a page" 'mode-line))
         (zoom (ort-test--string-button text "mouse-1: pick a zoom" 'mode-line)))
    (should (eq (car page) #'office-reader-touch-page-menu))
    (should (eq (car zoom) #'office-reader-touch-zoom-menu))
    (should (equal (substring-no-properties text 0 5) " P3/9"))
    (should (= (cdr page) 0))
    (should (> (cdr zoom) (cdr page)))))

(ert-deftest ort-grid-statistics-keep-their-own-click ()
  (let* ((stats (propertize " Sum: 3" 'local-map
                            (let ((map (make-sparse-keymap)))
                              (define-key map [mode-line mouse-1] #'office-reader-grid-status-aggregates)
                              map)))
         (text (office-reader-touch--decorate-mode-line (concat " Sheet1!A1 " stats))))
    (should (eq (lookup-key (get-text-property (- (length text) 2) 'local-map text) [mode-line mouse-1])
                #'office-reader-grid-status-aggregates))
    (should (eq (lookup-key (get-text-property 1 'local-map text) [mode-line mouse-1])
                #'office-reader-touch-page-menu))))

(ert-deftest ort-mode-line-pickers-follow-the-mode ()
  (should-not (advice-member-p #'office-reader-touch--decorate-mode-line 'office-reader--mode-line))
  (ort-test--with-touch
    (dolist (function office-reader-touch--mode-line-functions)
      (should (advice-member-p #'office-reader-touch--decorate-mode-line function))))
  (should-not (advice-member-p #'office-reader-touch--decorate-mode-line 'office-reader--mode-line)))

(defun ort-test--picker (command event format)
  "Items of the menu COMMAND pops up for FORMAT: an alist of label and command."
  (let (shown)
    (ort-test--in-format format
      (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
        (ort-test--run command event)))
    (let (items)
      (map-keymap (lambda (_k b) (when (consp b) (push (cons (cadr b) (caddr b)) items)))
                  shown)
      (nreverse items))))

(ert-deftest ort-the-page-picker-offers-first-previous-next-last-and-go-to ()
  (dolist (format '(pdf word hwp deck))
    (let ((items (ort-test--picker #'office-reader-touch-page-menu
                                   (list 'mouse-1 (ort-test--posn 'mode-line nil 0)) format)))
      (should (>= (length items) 4))
      (dolist (role '(prev next goto))
        (should (rassq (plist-get (office-reader-touch-role-entry format role) :command) items))))))

(ert-deftest ort-the-zoom-picker-offers-steps-fit-and-a-percentage ()
  (let ((items (ort-test--picker #'office-reader-touch-zoom-menu
                                 (list 'mouse-1 (ort-test--posn 'mode-line nil 0)) 'pdf)))
    (should (rassq #'office-reader-zoom-set items))
    (dolist (role '(zoom-in zoom-out fit))
      (should (rassq (plist-get (office-reader-touch-role-entry 'pdf role) :command) items))))
  (should (rassq #'office-reader-deck-zoom-set
                 (ort-test--picker #'office-reader-touch-zoom-menu
                                   (list 'mouse-1 (ort-test--posn 'mode-line nil 0)) 'deck)))
  (should (rassq #'office-reader-grid-zoom-set
                 (ort-test--picker #'office-reader-touch-zoom-menu
                                   (list 'mouse-1 (ort-test--posn 'mode-line nil 0)) 'grid))))

;;;; Long press

(defun ort-test--hold (posn)
  "A `touchscreen-hold' event at POSN."
  (list 'touchscreen-hold posn))

(ert-deftest ort-a-long-press-is-bound-to-the-hold-command-in-documents-only ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (should (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold)))
    (with-temp-buffer
      (should-not (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold))))
  (ort-test--in-format 'pdf
    (should-not (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold))))

(ert-deftest ort-a-long-press-runs-what-mouse-3-runs-with-a-mouse-3-event ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (let* ((posn (ort-test--posn nil nil 1))
             (hold (ort-test--hold posn))
             seen)
        (use-local-map (let ((map (make-sparse-keymap)))
                         (define-key map [down-mouse-3]
                                     (lambda (event) (interactive "e") (push (list event last-input-event) seen)))
                         map))
        (ort-test--run (key-binding [touchscreen-hold]) hold)
        (should (equal seen `(((down-mouse-3 ,posn) (down-mouse-3 ,posn)))))))))

(ert-deftest ort-a-long-press-on-the-format-binding-opens-its-context-menu ()
  (dolist (format '(pdf word grid epub deck hwp))
    (ort-test--with-touch
      (ort-test--in-format format
        (use-local-map (plist-get (office-reader-commands-table format) :view))
        (let ((command (key-binding [down-mouse-3])))
          (should (commandp command))
          (should (string-match-p "context-menu" (symbol-name command))))))))

(ert-deftest ort-a-long-press-selects-the-word-then-extends-the-selection ()
  (ort-test--with-touch
    (ort-test--in-format 'pdf
      (let* ((posn (ort-test--posn nil nil 1))
             (hold (ort-test--hold posn))
             (selected nil) calls)
        (use-local-map (let ((map (make-sparse-keymap)))
                         (define-key map [double-mouse-1] #'office-reader-pdf-mouse-select-word)
                         (define-key map [S-down-mouse-1] #'office-reader-pdf-mouse-extend-selection)
                         (define-key map [down-mouse-3] #'ignore)
                         map))
        (cl-letf (((symbol-function 'office-reader-pdf-mouse-select-word)
                   (lambda (e) (interactive "e") (push (list 'word (car e)) calls) (setq selected t)))
                  ((symbol-function 'office-reader-pdf-mouse-extend-selection)
                   (lambda (e) (interactive "e") (push (list 'extend (car e)) calls)))
                  ((symbol-function 'office-reader-commands--selection-p) (lambda () selected)))
          (ort-test--run #'office-reader-touch-hold hold)
          (ort-test--run #'office-reader-touch-hold hold))
        (should (equal (nreverse calls) '((word double-mouse-1) (extend S-down-mouse-1))))))))

(ert-deftest ort-a-long-press-in-a-slide-show-opens-the-show-controls ()
  (ort-test--with-touch
    (let (shown)
      (with-temp-buffer
        (office-reader-deck-show-mode)
        (ort-test--displayed
          (should (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold))
          (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
            (ort-test--run #'office-reader-touch-hold (ort-test--hold (ort-test--posn nil nil 1))))))
      (let ((text (format "%S" shown)))
        (dolist (id '("ui.show-end" "ui.show-next" "ui.show-prev"))
          (should (string-match-p (regexp-quote
                                   (plist-get (office-reader-touch--find-entry 'deck (list id)) :label))
                                  text)))))))

(ert-deftest ort-a-long-press-in-dired-opens-the-context-menu-of-the-file ()
  (require 'dired)
  (require 'office-reader-dired)
  (let ((dir (make-temp-file "ort" t)))
    (unwind-protect
        (progn
          (write-region "" nil (expand-file-name "a.pdf" dir))
          (ort-test--with-touch
            (with-current-buffer (dired-noselect dir)
              (unwind-protect
                  (ort-test--displayed
                    (office-reader-dired-mode 1)
                    (should (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold))
                    (goto-char (point-min))
                    (re-search-forward "a\\.pdf")
                    (let ((posn (ort-test--posn nil nil (line-beginning-position)))
                          opened)
                      (cl-letf (((symbol-function 'context-menu-open)
                                 (lambda () (interactive) (setq opened (list (point) last-input-event)))))
                        (ort-test--run #'office-reader-touch-hold (ort-test--hold posn)))
                      (should (equal (car opened) (line-beginning-position)))
                      (should (eq (car (cadr opened)) 'mouse-3))))
                (kill-buffer)))))
      (delete-directory dir t))))

;;;; Prompts

(ert-deftest ort-prompts-of-a-document-show-the-keyboard-and-clickable-completions ()
  (ort-test--with-touch
    (let (keyboard completions)
      (cl-letf (((symbol-function 'frame-toggle-on-screen-keyboard)
                 (lambda (_frame hide) (push (list 'keyboard hide) keyboard)))
                ((symbol-function 'minibuffer-completion-help)
                 (lambda (&rest _) (setq completions t)))
                ((symbol-function 'office-reader-touch--document-window-p) #'always))
        (let ((minibuffer-completion-table '("PDF" "DOCX")))
          (office-reader-touch--minibuffer-setup))
        (should (equal keyboard '((keyboard nil))))
        (should completions)
        (setq completions nil keyboard nil)
        (let ((minibuffer-completion-table nil))
          (office-reader-touch--minibuffer-setup))
        (should keyboard)
        (should-not completions)))))

(ert-deftest ort-other-prompts-are-left-alone ()
  (ort-test--with-touch
    (let (touched)
      (cl-letf (((symbol-function 'frame-toggle-on-screen-keyboard) (lambda (&rest _) (setq touched t)))
                ((symbol-function 'office-reader-touch--document-window-p) #'ignore))
        (office-reader-touch--minibuffer-setup)
        (should-not touched)))))

(ert-deftest ort-the-prompt-hook-is-on-the-minibuffer-only-in-touch-mode ()
  (should-not (memq #'office-reader-touch--minibuffer-setup minibuffer-setup-hook))
  (ort-test--with-touch
    (should (memq #'office-reader-touch--minibuffer-setup minibuffer-setup-hook)))
  (should-not (memq #'office-reader-touch--minibuffer-setup minibuffer-setup-hook)))

;;;; Spreadsheet formula bar

(ert-deftest ort-the-formula-bar-gets-ok-and-cancel-buttons ()
  (ort-test--with-touch
    (with-temp-buffer
      (office-reader-grid-formula-mode)
      (let ((ids (ort-test--button-ids)))
        (should (equal ids (mapcar (lambda (pair) (concat "touch:" (cdr pair)))
                                  office-reader-touch--formula-ids)))
        (let (ran)
          (cl-letf (((symbol-function 'office-reader-grid-cell-commit) (lambda () (interactive) (push 'ok ran)))
                    ((symbol-function 'office-reader-grid-cell-cancel) (lambda () (interactive) (push 'cancel ran))))
            (ort-test--tap "touch:ui.cell-commit")
            (ort-test--tap "touch:ui.cell-cancel"))
          (should (equal ran '(cancel ok)))))))
  (with-temp-buffer
    (office-reader-grid-formula-mode)
    (should-not header-line-format)))

(ert-deftest ort-the-cell-editor-button-shows-the-keyboard ()
  (ort-test--with-touch
    (ort-test--in-format 'grid
      (setq buffer-read-only nil)
      (let (keyboard ran)
        (cl-letf (((symbol-function 'frame-toggle-on-screen-keyboard)
                   (lambda (&rest _) (setq keyboard t)))
                  ((symbol-function 'office-reader-grid-cell-edit-start) (lambda () (interactive) (setq ran t))))
          (office-reader-touch-edit-cell))
        (should ran)
        (should keyboard)))))

;;;; Parameter forms

(defconst ort-test--schema
  (office-reader-params-parse "{size?: pt, align?: left|center|right, bold: bool}"))

(defun ort-test--form-text (form)
  (with-current-buffer form (buffer-substring-no-properties (point-min) (point-max))))

(defun ort-test--press (form label)
  "Tap the button of FORM labelled LABEL."
  (with-current-buffer form
    (goto-char (point-min))
    (search-forward label)
    (widget-button-press (1- (point)))))

(ert-deftest ort-forms-have-larger-buttons-steppers-and-radio-choices-in-touch-mode ()
  (let ((source (generate-new-buffer " *src*")))
    (unwind-protect
        (with-current-buffer source
          (ort-test--with-touch
            (let ((form (office-reader-dialog-open "Font" ort-test--schema :on-ok #'ignore)))
              (unwind-protect
                  (let ((text (ort-test--form-text form)))
                    (should (string-match-p "−" text))
                    (should (string-match-p "＋" text))
                    (should (string-match-p "(\\*)\\|( )" text))
                    (should (string-match-p " OK " text))
                    (should (string-match-p " Cancel " text))
                    (with-current-buffer form
                      (goto-char (point-min))
                      (search-forward "OK")
                      (should (eq (widget-get (widget-at (- (point) 2)) :button-face)
                                  'office-reader-touch-button))))
                (kill-buffer form)))))
      (kill-buffer source))))

(ert-deftest ort-forms-stay-plain-without-touch-mode ()
  (let ((source (generate-new-buffer " *src*")))
    (unwind-protect
        (with-current-buffer source
          (let ((form (office-reader-dialog-open "Font" ort-test--schema :on-ok #'ignore)))
            (unwind-protect
                (let ((text (ort-test--form-text form)))
                  (should-not (string-match-p "＋" text))
                  (should-not (string-match-p " OK " text)))
              (kill-buffer form))))
      (kill-buffer source))))

(ert-deftest ort-a-form-is-filled-in-by-taps-alone ()
  (let ((source (generate-new-buffer " *src*")) received)
    (unwind-protect
        (with-current-buffer source
          (ort-test--with-touch
            (let ((form (office-reader-dialog-open "Font" ort-test--schema
                                                   :defaults '(:size 10)
                                                   :on-ok (lambda (p) (setq received p)))))
              (ort-test--press form "＋")
              (ort-test--press form "＋")
              (ort-test--press form "−")
              (with-current-buffer form
                (goto-char (point-min))
                (search-forward "center")
                (search-backward "(")
                (widget-button-press (1+ (point)))
                (goto-char (point-min))
                (search-forward "bold")
                (re-search-forward "\\[")
                (widget-button-press (point)))
              (ort-test--press form " OK ")
              (should (equal received '(:size 11 :align "center" :bold t)))
              (should-not (buffer-live-p form)))))
      (kill-buffer source))))

(ert-deftest ort-cancel-closes-a-form-by-tap ()
  (let ((source (generate-new-buffer " *src*")) received)
    (unwind-protect
        (with-current-buffer source
          (ort-test--with-touch
            (let ((form (office-reader-dialog-open "Font" ort-test--schema
                                                   :on-ok (lambda (p) (setq received p)))))
              (ort-test--press form " Cancel ")
              (should-not (buffer-live-p form))
              (should-not received))))
      (kill-buffer source))))

(provide 'office-reader-touch-test)
;;; office-reader-touch-test.el ends here
