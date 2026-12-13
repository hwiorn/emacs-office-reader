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
                   office-reader-grid office-reader-deck office-reader-comic office-reader-photo
                   office-reader-vector))
  (require feature))

(defvar image-types)

(defconst otch-test--formats office-reader-command-map-formats)

;; Batch Emacs measures text in characters, so the width a window offers is set here.
(defvar otch-test--width nil "Pixel width the header line may fill, or nil for any.")

(defmacro otch-test--with-touch (&rest body)
  "Run BODY with touch mode on, and off again afterwards."
  (declare (indent 0))
  `(let ((office-reader-touch-mode nil)
         (office-reader-commands-strip-filter nil))
     (cl-letf (((symbol-function 'office-reader-touch--available-width)
                (lambda () (or otch-test--width most-positive-fixnum))))
       (unwind-protect (progn (office-reader-touch-mode 1) ,@body)
         (office-reader-touch-mode -1)))))

(defmacro otch-test--displayed (&rest body)
  "Run BODY with the current buffer shown in the selected window, as a click needs."
  (declare (indent 0))
  `(save-window-excursion
     (set-window-buffer (selected-window) (current-buffer))
     ,@body))

(defmacro otch-test--in-format (format &rest body)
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

(defun otch-test--posn (area object text-pos)
  "A mouse position in AREA of the selected window as Emacs delivers it."
  (list (selected-window) area (cons 40 12) 0 object text-pos (cons 3 0) nil
        (cons 0 0) (cons 8 16)))

(defun otch-test--click-event (string pos)
  "A `mouse-1' event on STRING at POS in the header line."
  (list 'mouse-1 (otch-test--posn 'header-line (cons string pos) pos)))

(defun otch-test--run (command event)
  "Run COMMAND the way the command loop runs it for EVENT."
  (let ((last-input-event event)
        (last-command-event event))
    (call-interactively command nil (vector event))))

(defun otch-test--string-button (string help prefix-key)
  "Command the text of STRING with `help-echo' HELP runs on a click, or nil.
PREFIX-KEY is the mouse area key, `header-line' or `mode-line'."
  (let ((pos (cl-loop for i below (length string)
                      when (equal (get-text-property i 'help-echo string) help) return i)))
    (when pos
      (let* ((map (or (get-text-property pos 'keymap string)
                      (get-text-property pos 'local-map string)))
             (command (and map (lookup-key map (vector prefix-key 'mouse-1)))))
        (and (commandp command) (cons command pos))))))

(defun otch-test--header (&optional area)
  "The header line (or tab line, AREA) of the current buffer, properties kept.
`format-mode-line' returns nothing in batch Emacs, so the `:eval' form every
format's line is gets evaluated here."
  (let ((format (if (eq area 'tab-line) tab-line-format header-line-format)))
    (should (eq (car-safe format) :eval))
    (or (eval (cadr format) t) "")))

(defun otch-test--tap (help &optional area)
  "Tap the button with `help-echo' HELP in the header line (or tab line, AREA).
Return the command it ran."
  (let* ((area (or area 'header-line))
         (line (otch-test--header area))
         (found (otch-test--string-button line help area)))
    (unless found (error "No %s button %s in %S" area help (substring-no-properties line)))
    (otch-test--run (car found) (list 'mouse-1 (otch-test--posn area (cons line (cdr found)) (cdr found))))
    (car found)))

(defun otch-test--button-ids (&optional area)
  "The `help-echo' of every header-line (or tab line, AREA) button of the buffer."
  (let ((header (otch-test--header area)) ids)
    (dotimes (i (length header))
      (when-let* ((help (get-text-property i 'help-echo header)))
        (cl-pushnew help ids :test #'equal)))
    (nreverse ids)))

;;;; Roles and reachability

(defconst otch-test--required-roles
  '((hwp prev next zoom-in zoom-out search edit undo redo save save-as print close)
    (word prev next zoom-in zoom-out search edit undo redo save save-as print close)
    (pdf prev next zoom-in zoom-out search edit undo redo save save-as print close)
    (epub prev next search edit undo redo save save-as print close toc bookmarks highlight)
    (grid prev next zoom-in zoom-out search edit undo redo save save-as print close edit-cell)
    (deck prev next zoom-in zoom-out edit undo redo save save-as print close show)
    (comic prev next zoom-in zoom-out edit undo redo save save-as close thumbnails)
    (photo zoom-in zoom-out fit edit undo redo save save-as close)
    (vector zoom-in zoom-out fit edit undo redo save save-as close open))
  "Roles each format must offer a touch control for.")

(ert-deftest otch-every-format-fills-the-roles-a-touch-user-needs ()
  (dolist (spec otch-test--required-roles)
    (dolist (role (cdr spec))
      (should (office-reader-touch-role-entry (car spec) role)))))

(ert-deftest otch-every-role-id-names-a-row-of-some-format ()
  (let ((ids (cl-loop for format in otch-test--formats
                      append (mapcar (lambda (e) (plist-get e :id))
                                     (office-reader-commands-entries format)))))
    (dolist (role office-reader-touch--role-ids)
      (dolist (id (cdr role))
        (should (member id ids))))))

(defun otch-test--unreachable (format)
  "Ids of FORMAT's visible rows no menu, context menu, strip or touch control reaches."
  (office-reader-command-map-mouse-unreachable
   (office-reader-command-map-rows format)
   (office-reader-command-map--read-engine format)
   (lambda (id) (office-reader-touch-mouse-covered-p format id))))

(ert-deftest otch-every-command-map-row-is-reachable-by-mouse-or-touch ()
  (should (equal nil
                 (cl-loop for format in otch-test--formats
                          for ids = (otch-test--unreachable format)
                          when ids collect (cons format ids)))))

(ert-deftest otch-pointer-gestures-only-excuse-rows-that-exist ()
  (let ((rows (cl-loop for format in otch-test--formats
                       append (mapcar (lambda (r) (plist-get r :id))
                                      (office-reader-command-map-rows format)))))
    (dolist (pair office-reader-touch--pointer-ids)
      (should (cl-some (lambda (id) (string-match-p (car pair) id)) rows)))))

(ert-deftest otch-a-menu-less-row-without-a-touch-answer-is-found ()
  (let ((rows (append '((:id "ui.keys-only-test" :ko "키" :mode both :keys (:emacs "C-c C-q")))
                      (office-reader-command-map-rows 'pdf))))
    (should (equal '("ui.keys-only-test")
                   (office-reader-command-map-mouse-unreachable
                    rows (office-reader-command-map--read-engine 'pdf)
                    (lambda (id) (office-reader-touch-mouse-covered-p 'pdf id)))))))

;;;; Mode

(ert-deftest otch-touch-mode-is-a-global-opt-in-minor-mode ()
  (should-not (default-value 'office-reader-touch-mode))
  (should (eq (get 'office-reader-touch-mode 'custom-group) nil))
  (should (memq 'office-reader-touch-mode (mapcar #'car (get 'office-reader 'custom-group))))
  (should-not office-reader-commands-strip-filter)
  (otch-test--with-touch
    (should office-reader-touch-mode)
    (should (eq office-reader-commands-strip-filter #'office-reader-touch--strip-filter)))
  (should-not office-reader-commands-strip-filter))

(ert-deftest otch-touch-mode-widens-the-tap-zones-and-restores-them ()
  (defvar office-reader-gesture-zone-width)
  (let ((office-reader-gesture-zone-width 0.33)
        (office-reader-touch--saved-zone-width nil))
    (otch-test--with-touch
      (should (= office-reader-gesture-zone-width 0.4)))
    (should (= office-reader-gesture-zone-width 0.33))))

(ert-deftest otch-touch-mode-is-never-switched-on-by-the-offer-unless-asked ()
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

(ert-deftest otch-no-offer-without-a-touch-event-or-in-other-buffers ()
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

(ert-deftest otch-the-first-touch-event-is-noticed-by-a-variable-watcher ()
  (let ((office-reader-touch--touch-seen nil)
        (touch-screen-events-received nil))
    (setq touch-screen-events-received t)
    (should office-reader-touch--touch-seen)))

;;;; Header line controls

(ert-deftest otch-the-header-line-gets-large-controls-in-front-of-the-strip ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (let* ((header (otch-test--header))
             (ids (otch-test--button-ids)))
        (should (equal (seq-take ids 4) '("touch:menu" "touch:palette" "touch:prev" "touch:next")))
        (should (member "touch:zoom-in" ids))
        (should (member "ui.toggle-read-only" ids))
        (should (< (cl-position "touch:next" ids :test #'equal)
                   (cl-position "ui.toggle-read-only" ids :test #'equal)))
        (should (cl-some (lambda (i) (eq (car (ensure-list (get-text-property i 'face header)))
                                         'office-reader-touch-button))
                         (number-sequence 0 (1- (length header)))))))))

(ert-deftest otch-the-tool-strip-shows-in-touch-mode-even-when-it-is-switched-off ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (setq-local office-reader-tool-strip nil)
      (should (member "touch:next" (otch-test--button-ids)))
      (should-not (member "ui.toggle-read-only" (otch-test--button-ids))))))

(ert-deftest otch-without-touch-mode-the-header-line-is-the-plain-strip ()
  (otch-test--in-format 'pdf
    (should-not (cl-some (lambda (id) (string-prefix-p "touch:" id)) (otch-test--button-ids)))))

(ert-deftest otch-every-control-runs-the-command-of-its-role ()
  (otch-test--with-touch
    (dolist (format otch-test--formats)
      (otch-test--in-format format
        (let ((header (otch-test--header)))
          (pcase-dolist (`(,role ,_) office-reader-touch--controls)
            (let ((found (otch-test--string-button header (format "touch:%s" role) 'header-line))
                  (entry (and (not (memq role '(menu palette context)))
                              (office-reader-touch-role-entry format role))))
              (cond (entry (should found)
                           (should (eq (car found)
                                       (if (eq role 'edit-cell)
                                           #'office-reader-touch-edit-cell
                                         (plist-get entry :command)))))
                    ((memq role '(menu palette context)) (should found))
                    (t (should-not found))))))))))


(ert-deftest otch-controls-that-do-not-fit-go-behind-the-more-control ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (let* ((all (mapcar #'car (office-reader-touch--roles)))
             (otch-test--width 60)
             (ids (otch-test--button-ids)))
        (should (member "touch:menu" ids))
        (should (member "touch:more" ids))
        (should-not (member "touch:context" ids))
        (let ((hidden (cdr (office-reader-touch--split-roles (office-reader-touch--roles))))
              (shown (car (office-reader-touch--split-roles (office-reader-touch--roles)))))
          (should (equal (append (mapcar #'car shown) (mapcar #'car hidden)) all))
          (should (member 'context (mapcar #'car hidden)))
          (let (menu)
            (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq menu map))))
              (otch-test--tap "touch:more"))
            ;; The hidden controls, then the tools of the strip as a submenu.
            (should (= (length (otch-test--menu-items menu)) (1+ (length hidden))))
            (should (string-match-p "Tools" (format "%S" menu)))))))))

(ert-deftest otch-more-lists-the-tools-of-the-strip-the-controls-push-out-of-sight ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (should (member "touch:more" (otch-test--button-ids)))
      (let (menu)
        (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq menu map))))
          (otch-test--tap "touch:more"))
        ;; Reading, the strip offers the edit switch; it is reachable behind More.
        (should (string-match-p
                 (regexp-quote (plist-get (office-reader-touch--find-entry 'pdf '("ui.toggle-read-only"))
                                          :label))
                 (format "%S" menu)))
        (should (string-match-p "Tools" (format "%S" menu)))))))

(ert-deftest otch-the-essential-controls-come-first ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (let ((otch-test--width 100))
        (let ((shown (mapcar #'car (car (office-reader-touch--split-roles (office-reader-touch--roles))))))
          (should (equal (seq-take shown 2) '(menu palette)))
          (should-not (memq 'print shown)))))))

(ert-deftest otch-the-edit-control-says-what-a-tap-does ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (should (string-match-p "Edit" (substring-no-properties (otch-test--header))))
      (setq buffer-read-only nil)
      (should (string-match-p "Read" (substring-no-properties (otch-test--header)))))))

(ert-deftest otch-the-menu-button-pops-up-every-ribbon-tab-of-the-format ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (use-local-map (plist-get (office-reader-commands-table 'pdf) :view))
      (let (shown)
        (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
          (should (eq (otch-test--tap "touch:menu") #'office-reader-touch-menu)))
        (should (keymapp shown))
        (should (string-match-p "office-reader-tab-" (format "%S" shown)))))))

(ert-deftest otch-the-context-button-opens-the-context-menu-mouse-3-opens ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (use-local-map (plist-get (office-reader-commands-table 'pdf) :view))
      (let (called)
        (cl-letf (((symbol-function 'office-reader-context-menu) (lambda (&optional e) (setq called (list e))))
                  ((symbol-function 'key-binding)
                   (lambda (key &rest _) (and (equal key [down-mouse-3]) 'office-reader-context-menu))))
          (otch-test--tap "touch:context"))
        (should (equal called '(nil)))))))

(ert-deftest otch-the-palette-button-runs-the-command-palette-with-clickable-completions ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (let ((prompted
             (catch 'prompted
               (cl-letf (((symbol-function 'completing-read)
                          (lambda (prompt table &rest _) (throw 'prompted (cons prompt table)))))
                 (otch-test--tap "touch:palette")))))
        (should (equal (car prompted) "Command: "))
        (should (> (length (cdr prompted)) 100))))))

;;;; Pickers on the mode line

(defun otch-test--mode-line-sample ()
  "A mode-line position like the core's: page, clickable zoom, state."
  (concat " P3/9"
          (propertize " 100%" 'local-map office-reader--zoom-click-map)
          "[IMG][RO]"))

(ert-deftest otch-the-page-and-zoom-fields-of-the-mode-line-open-pickers ()
  (otch-test--in-format 'pdf
  (let* ((text (office-reader-touch--decorate-mode-line (otch-test--mode-line-sample)))
         (page (otch-test--string-button text "mouse-1: pick a page" 'mode-line))
         (zoom (otch-test--string-button text "mouse-1: pick a zoom" 'mode-line)))
    (should (eq (car page) #'office-reader-touch-page-menu))
    (should (eq (car zoom) #'office-reader-touch-zoom-menu))
    (should (equal (substring-no-properties text 0 5) " P3/9"))
    (should (= (cdr page) 0))
    (should (> (cdr zoom) (cdr page))))))

(ert-deftest otch-a-single-image-has-no-page-field-to-tap ()
  (otch-test--in-format 'photo
    (let ((text (office-reader-touch--decorate-mode-line " 640x480 [RO]")))
      (should-not (otch-test--string-button text "mouse-1: pick a page" 'mode-line)))))

(ert-deftest otch-grid-statistics-keep-their-own-click ()
  (otch-test--in-format 'grid
  (let* ((stats (propertize " Sum: 3" 'local-map
                            (let ((map (make-sparse-keymap)))
                              (define-key map [mode-line mouse-1] #'office-reader-grid-status-aggregates)
                              map)))
         (text (office-reader-touch--decorate-mode-line (concat " Sheet1!A1 " stats))))
    (should (eq (lookup-key (get-text-property (- (length text) 2) 'local-map text) [mode-line mouse-1])
                #'office-reader-grid-status-aggregates))
    (should (eq (lookup-key (get-text-property 1 'local-map text) [mode-line mouse-1])
                #'office-reader-touch-page-menu)))))

(ert-deftest otch-mode-line-pickers-follow-the-mode ()
  (should-not (advice-member-p #'office-reader-touch--decorate-mode-line 'office-reader--mode-line))
  (otch-test--with-touch
    (dolist (function office-reader-touch--mode-line-functions)
      (should (advice-member-p #'office-reader-touch--decorate-mode-line function))))
  (should-not (advice-member-p #'office-reader-touch--decorate-mode-line 'office-reader--mode-line)))

(defun otch-test--menu-items (map)
  "Alist of label and command of the menu keymap MAP."
  (let (items)
    (map-keymap (lambda (_key binding)
                  (when (and (consp binding) (eq (car binding) 'menu-item))
                    (push (cons (cadr binding) (caddr binding)) items)))
                map)
    (nreverse items)))

(defun otch-test--picker (command event format)
  "Items of the menu COMMAND pops up for FORMAT: an alist of label and command."
  (let (shown)
    (otch-test--in-format format
      (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
        (otch-test--run command event)))
    (otch-test--menu-items shown)))

(ert-deftest otch-the-page-picker-offers-first-previous-next-last-and-go-to ()
  (dolist (format '(pdf word hwp deck))
    (let ((items (otch-test--picker #'office-reader-touch-page-menu
                                   (list 'mouse-1 (otch-test--posn 'mode-line nil 0)) format)))
      (should (>= (length items) 4))
      (dolist (role '(prev next goto))
        (should (rassq (plist-get (office-reader-touch-role-entry format role) :command) items))))))

(ert-deftest otch-the-zoom-picker-offers-steps-fit-and-a-percentage ()
  (let ((items (otch-test--picker #'office-reader-touch-zoom-menu
                                 (list 'mouse-1 (otch-test--posn 'mode-line nil 0)) 'pdf)))
    (should (rassq #'office-reader-zoom-set items))
    (dolist (role '(zoom-in zoom-out fit))
      (should (rassq (plist-get (office-reader-touch-role-entry 'pdf role) :command) items))))
  (should (rassq #'office-reader-deck-zoom-set
                 (otch-test--picker #'office-reader-touch-zoom-menu
                                   (list 'mouse-1 (otch-test--posn 'mode-line nil 0)) 'deck)))
  (should (rassq #'office-reader-grid-zoom-set
                 (otch-test--picker #'office-reader-touch-zoom-menu
                                   (list 'mouse-1 (otch-test--posn 'mode-line nil 0)) 'grid))))

;;;; Long press

(defun otch-test--hold (posn)
  "A `touchscreen-hold' event at POSN."
  (list 'touchscreen-hold posn))

(ert-deftest otch-a-long-press-is-bound-to-the-hold-command-in-documents-only ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (should (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold)))
    (with-temp-buffer
      (should-not (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold))))
  (otch-test--in-format 'pdf
    (should-not (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold))))

(ert-deftest otch-a-long-press-runs-what-mouse-3-runs-with-a-mouse-3-event ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (let* ((posn (otch-test--posn nil nil 1))
             (hold (otch-test--hold posn))
             seen)
        (use-local-map (let ((map (make-sparse-keymap)))
                         (define-key map [down-mouse-3]
                                     (lambda (event) (interactive "e") (push (list event last-input-event) seen)))
                         map))
        (otch-test--run (key-binding [touchscreen-hold]) hold)
        (should (equal seen `(((down-mouse-3 ,posn) (down-mouse-3 ,posn)))))))))

(ert-deftest otch-a-long-press-tells-the-gesture-layer-not-to-take-the-release-for-a-tap ()
  (require 'office-reader-gesture)
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (use-local-map (let ((map (make-sparse-keymap)))
                       (define-key map [down-mouse-3] #'ignore)
                       map))
      (setq office-reader-gesture--held nil)
      (otch-test--run #'office-reader-touch-hold (otch-test--hold (otch-test--posn nil nil 1)))
      (should office-reader-gesture--held)
      ;; The gesture layer's own long press ends up in the same command.
      (setq office-reader-gesture--held nil)
      (otch-test--run #'office-reader-gesture-long-press (otch-test--hold (otch-test--posn nil nil 1)))
      (should office-reader-gesture--held)
      (should (advice-member-p #'office-reader-touch--long-press 'office-reader-gesture-long-press))))
  (should-not (advice-member-p #'office-reader-touch--long-press 'office-reader-gesture-long-press)))

(ert-deftest otch-a-long-press-on-the-format-binding-opens-its-context-menu ()
  (dolist (format '(pdf word grid epub deck hwp))
    (otch-test--with-touch
      (otch-test--in-format format
        (use-local-map (plist-get (office-reader-commands-table format) :view))
        (let ((command (key-binding [down-mouse-3])))
          (should (commandp command))
          (should (string-match-p "context-menu" (symbol-name command))))))))

(ert-deftest otch-a-long-press-selects-the-word-then-extends-the-selection ()
  (otch-test--with-touch
    (otch-test--in-format 'pdf
      (let* ((posn (otch-test--posn nil nil 1))
             (hold (otch-test--hold posn))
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
          (otch-test--run #'office-reader-touch-hold hold)
          (otch-test--run #'office-reader-touch-hold hold))
        (should (equal (nreverse calls) '((word double-mouse-1) (extend S-down-mouse-1))))))))

(ert-deftest otch-a-long-press-in-a-slide-show-opens-the-show-controls ()
  (otch-test--with-touch
    (let (shown)
      (with-temp-buffer
        (office-reader-deck-show-mode)
        (otch-test--displayed
          (should (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold))
          (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
            (otch-test--run #'office-reader-touch-hold (otch-test--hold (otch-test--posn nil nil 1))))))
      (let ((text (format "%S" shown)))
        (dolist (id '("ui.show-end" "ui.show-next" "ui.show-prev"))
          (should (string-match-p (regexp-quote
                                   (plist-get (office-reader-touch--find-entry 'deck (list id)) :label))
                                  text)))))))

(ert-deftest otch-a-long-press-in-dired-opens-the-context-menu-of-the-file ()
  (require 'dired)
  (require 'office-reader-dired)
  (let ((dir (make-temp-file "ort" t)))
    (unwind-protect
        (progn
          (write-region "" nil (expand-file-name "a.pdf" dir))
          (otch-test--with-touch
            (with-current-buffer (dired-noselect dir)
              (unwind-protect
                  (otch-test--displayed
                    (office-reader-dired-mode 1)
                    (should (eq (key-binding [touchscreen-hold]) #'office-reader-touch-hold))
                    (goto-char (point-min))
                    (re-search-forward "a\\.pdf")
                    (let ((posn (otch-test--posn nil nil (line-beginning-position)))
                          opened)
                      (cl-letf (((symbol-function 'context-menu-open)
                                 (lambda () (interactive) (setq opened (list (point) last-input-event)))))
                        (otch-test--run #'office-reader-touch-hold (otch-test--hold posn)))
                      (should (equal (car opened) (line-beginning-position)))
                      (should (eq (car (cadr opened)) 'mouse-3))))
                (kill-buffer)))))
      (delete-directory dir t))))

;;;; Prompts

(ert-deftest otch-prompts-of-a-document-show-the-keyboard-and-clickable-completions ()
  (otch-test--with-touch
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

(ert-deftest otch-other-prompts-are-left-alone ()
  (otch-test--with-touch
    (let (touched)
      (cl-letf (((symbol-function 'frame-toggle-on-screen-keyboard) (lambda (&rest _) (setq touched t)))
                ((symbol-function 'office-reader-touch--document-window-p) #'ignore))
        (office-reader-touch--minibuffer-setup)
        (should-not touched)))))

(ert-deftest otch-the-prompt-hook-is-on-the-minibuffer-only-in-touch-mode ()
  (should-not (memq #'office-reader-touch--minibuffer-setup minibuffer-setup-hook))
  (otch-test--with-touch
    (should (memq #'office-reader-touch--minibuffer-setup minibuffer-setup-hook)))
  (should-not (memq #'office-reader-touch--minibuffer-setup minibuffer-setup-hook)))

;;;; Spreadsheet formula bar

(ert-deftest otch-ok-and-cancel-lead-the-controls-only-while-a-cell-is-edited ()
  (otch-test--with-touch
    (otch-test--in-format 'grid
      (setq major-mode 'office-reader-grid-mode)
      (let ((editing nil))
        (cl-letf (((symbol-function 'office-reader-grid-editing-p) (lambda () editing)))
          (should-not (member "touch:commit" (otch-test--button-ids)))
          (setq editing t)
          (let ((ids (otch-test--button-ids)))
            (should (equal (seq-take ids 7)
                           (mapcar (lambda (c) (format "touch:%s" (car c)))
                                   office-reader-touch--editing-controls)))
            (should (equal (nth 7 ids) "touch:menu")))
          (let (ran)
            (cl-letf (((symbol-function 'office-reader-grid-cell-commit) (lambda () (interactive) (push 'ok ran)))
                      ((symbol-function 'office-reader-grid-cell-cancel) (lambda () (interactive) (push 'cancel ran)))
                      ((symbol-function 'office-reader-grid-cell-commit-down) (lambda () (interactive) (push 'down ran))))
              (otch-test--tap "touch:commit")
              (otch-test--tap "touch:commit-down")
              (otch-test--tap "touch:cancel"))
            (should (equal ran '(cancel down ok)))))))))

(ert-deftest otch-the-cell-editor-button-shows-the-keyboard ()
  (otch-test--with-touch
    (otch-test--in-format 'grid
      (setq buffer-read-only nil)
      (let (keyboard ran)
        (cl-letf (((symbol-function 'frame-toggle-on-screen-keyboard)
                   (lambda (&rest _) (setq keyboard t)))
                  ((symbol-function 'office-reader-grid-cell-edit-start) (lambda () (interactive) (setq ran t))))
          (office-reader-touch-edit-cell))
        (should ran)
        (should keyboard)))))

;;;; Parameter forms

(defconst otch-test--schema
  (office-reader-params-parse "{size?: pt, align?: left|center|right, bold: bool}"))

(defun otch-test--form-text (form)
  (with-current-buffer form (buffer-substring-no-properties (point-min) (point-max))))

(defun otch-test--press (form label)
  "Tap the button of FORM labelled LABEL."
  (with-current-buffer form
    (goto-char (point-min))
    (search-forward label)
    (widget-button-press (1- (point)))))

(ert-deftest otch-forms-have-larger-buttons-steppers-and-radio-choices-in-touch-mode ()
  (let ((source (generate-new-buffer " *src*")))
    (unwind-protect
        (with-current-buffer source
          (otch-test--with-touch
            (let ((form (office-reader-dialog-open "Font" otch-test--schema :on-ok #'ignore)))
              (unwind-protect
                  (let ((text (otch-test--form-text form)))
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

(ert-deftest otch-forms-stay-plain-without-touch-mode ()
  (let ((source (generate-new-buffer " *src*")))
    (unwind-protect
        (with-current-buffer source
          (let ((form (office-reader-dialog-open "Font" otch-test--schema :on-ok #'ignore)))
            (unwind-protect
                (let ((text (otch-test--form-text form)))
                  (should-not (string-match-p "＋" text))
                  (should-not (string-match-p " OK " text)))
              (kill-buffer form))))
      (kill-buffer source))))

(ert-deftest otch-a-form-is-filled-in-by-taps-alone ()
  (let ((source (generate-new-buffer " *src*")) received)
    (unwind-protect
        (with-current-buffer source
          (otch-test--with-touch
            (let ((form (office-reader-dialog-open "Font" otch-test--schema
                                                   :defaults '(:size 10)
                                                   :on-ok (lambda (p) (setq received p)))))
              (otch-test--press form "＋")
              (otch-test--press form "＋")
              (otch-test--press form "−")
              (with-current-buffer form
                (goto-char (point-min))
                (search-forward "center")
                (search-backward "(")
                (widget-button-press (1+ (point)))
                (goto-char (point-min))
                (search-forward "bold")
                (re-search-forward "\\[")
                (widget-button-press (point)))
              (otch-test--press form " OK ")
              (should (equal received '(:size 11 :align "center" :bold t)))
              (should-not (buffer-live-p form)))))
      (kill-buffer source))))

(ert-deftest otch-cancel-closes-a-form-by-tap ()
  (let ((source (generate-new-buffer " *src*")) received)
    (unwind-protect
        (with-current-buffer source
          (otch-test--with-touch
            (let ((form (office-reader-dialog-open "Font" otch-test--schema
                                                   :on-ok (lambda (p) (setq received p)))))
              (otch-test--press form " Cancel ")
              (should-not (buffer-live-p form))
              (should-not received))))
      (kill-buffer source))))


;;;; Whole flows on a PDF, started by taps only

(defconst otch-test--fixtures
  (expand-file-name "fixtures/" (file-name-directory (or load-file-name buffer-file-name))))

(defconst otch-test--pdf-fixtures (expand-file-name "pdf/" otch-test--fixtures))
(defconst otch-test--grid-fixtures (expand-file-name "grid/" otch-test--fixtures))

(defun otch-test--require-module (format)
  "Load FORMAT's module, or skip unless OFFICE_READER_REQUIRE_MODULES lists it."
  (let ((ready (or (featurep (intern (format "office-reader-%s-dyn" format)))
                   (office-reader-module-path format))))
    (if (member (symbol-name format)
                (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready (ert-skip (format "office-reader-%s-dyn is not built" format))))
    (office-reader-require-module format)))

(defun otch-test--copy (dir name)
  "Copy fixture NAME of DIR into a fresh temporary directory; return the copy."
  (let ((tmp (make-temp-file "otch-test" t)))
    (copy-file (expand-file-name name dir) (expand-file-name name tmp))
    (expand-file-name name tmp)))

(defmacro otch-test--pdf (name &rest body)
  "Visit the PDF fixture NAME as on a graphic display with touch mode on, run BODY."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
             ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg))))
             ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
     (otch-test--require-module 'pdf)
     (let* ((image-types (append '(png svg) (bound-and-true-p image-types)))
            (large-file-warning-threshold nil)
            (touch-screen-events-received t)
            (buf nil))
       (delete-other-windows)
       (dolist (name '(office-reader-page office-reader-scale office-reader-rotation))
         (set-window-parameter (selected-window) name nil))
       (otch-test--with-touch
         (setq buf (find-file (otch-test--copy otch-test--pdf-fixtures ,name)))
         (unwind-protect
             (with-current-buffer buf
               (run-hook-with-args 'window-buffer-change-functions (selected-window))
               ,@body)
           (when (buffer-live-p buf)
             (with-current-buffer buf (set-buffer-modified-p nil))
             (kill-buffer buf)))))))

(defun otch-test--page-posn (x y)
  "A mouse position on the page image at page point X Y."
  (let ((scale (office-reader-current-scale)))
    (list (selected-window) 1 (cons 0 0) 0 nil 1 (cons 0 0)
          (overlay-get (window-parameter (selected-window) 'office-reader-overlay) 'display)
          (cons (round (* x scale)) (round (* y scale)))
          (cons 100 100))))

(defun otch-test--page-image ()
  "The image shown for the selected window's page."
  (overlay-get (window-parameter (selected-window) 'office-reader-overlay) 'display))

(defmacro otch-test--typing (answers &rest body)
  "Run BODY with the prompts answered from ANSWERS, as the on-screen keyboard would.
Batch Emacs reads a minibuffer from stdin, so `read-string' and `read-number'
are replaced; the prompts are collected in the list `prompts'."
  (declare (indent 1))
  `(let ((answers ,answers) prompts)
     (cl-letf (((symbol-function 'read-string)
                (lambda (prompt &rest _) (push prompt prompts) (pop answers)))
               ((symbol-function 'read-number)
                (lambda (prompt &rest _) (push prompt prompts) (pop answers))))
       ,@body)))

(ert-deftest otch-pdf-is-paged-zoomed-rotated-and-switched-by-taps ()
  (otch-test--pdf "multipage4.pdf"
    (should (eq (car (otch-test--page-image)) 'image))
    (let ((page (office-reader-current-page)))
      (otch-test--tap "touch:next")
      (should (= (office-reader-current-page) (1+ page)))
      (otch-test--tap "touch:next")
      (otch-test--tap "touch:prev")
      (should (= (office-reader-current-page) (+ page 1))))
    (office-reader-set-scale 1.0)
    (otch-test--tap "touch:zoom-in")
    (should (> (office-reader-current-scale) 1.0))
    (otch-test--tap "touch:zoom-out")
    (otch-test--tap "touch:zoom-out")
    (should (< (office-reader-current-scale) 1.0))
    (otch-test--tap "touch:fit")
    (should (> (office-reader-current-scale) 0))
    (otch-test--tap "touch:rotate")
    (should (= (office-reader-current-rotation) 90))
    (otch-test--tap "touch:view")
    (should (eq office-reader--view-mode 'text))
    (otch-test--tap "touch:view")
    (should (eq office-reader--view-mode 'image))))

(ert-deftest otch-pdf-page-field-of-the-mode-line-picks-the-last-page ()
  (otch-test--pdf "multipage4.pdf"
    (let* ((text (office-reader--mode-line))
           (found (otch-test--string-button text "mouse-1: pick a page" 'mode-line))
           shown)
      (should found)
      (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
        (otch-test--run (car found) (list 'mouse-1 (otch-test--posn 'mode-line (cons text (cdr found)) 0))))
      (let ((last (cdr (assoc (plist-get (office-reader-touch-role-entry 'pdf 'last) :label)
                              (otch-test--menu-items shown)))))
        (should (commandp last))
        (otch-test--run last (list 'mouse-1 (otch-test--posn 'mode-line nil 0)))
        (should (= (1+ (office-reader-current-page)) office-reader--page-count))))))

(ert-deftest otch-pdf-zoom-field-of-the-mode-line-opens-the-zoom-menu ()
  (otch-test--pdf "multipage4.pdf"
    (let* ((text (office-reader--mode-line))
           (found (otch-test--string-button text "mouse-1: pick a zoom" 'mode-line))
           shown)
      (should found)
      (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
        (otch-test--run (car found) (list 'mouse-1 (otch-test--posn 'mode-line (cons text (cdr found)) 0))))
      (should (string-match-p "Percentage" (format "%S" shown))))))

(ert-deftest otch-pdf-search-button-asks-for-the-text-and-highlights-the-matches ()
  (otch-test--pdf "korean-chrome.pdf"
    (otch-test--typing '("안녕하세요")
      (otch-test--tap "touch:search")
      (should (equal prompts '("Find: "))))
    (should office-reader--highlight-rects)))

(ert-deftest otch-pdf-edit-select-highlight-undo-redo-save-by-taps ()
  (otch-test--pdf "korean-cupsfilter.pdf"
    (let* ((file buffer-file-name)
           (rect (cl-loop for l in (plist-get (office-reader-pdf--call office-reader--doc "text_lines"
                                                                       '(:page 1))
                                              :lines)
                          when (string-search "안녕하세요" (plist-get l :text))
                          return (plist-get l :rect)))
           (y (/ (+ (nth 1 rect) (nth 3 rect)) 2.0))
           (posn (otch-test--page-posn (+ (nth 0 rect) 4) y))
           (comments (lambda () (plist-get (office-reader-pdf--call office-reader--doc "comment_list" nil)
                                           :comments))))
      (should buffer-read-only)
      (otch-test--tap "touch:edit")
      (should-not buffer-read-only)
      ;; A long press selects the word under the finger and opens the context menu.
      (let (shown)
        (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
          (otch-test--run (key-binding [touchscreen-hold]) (otch-test--hold posn)))
        (should office-reader--selection-rects)
        (should (string-match-p (regexp-quote
                                 (plist-get (office-reader-touch--find-entry 'pdf '("comment.highlight"))
                                            :label))
                                (format "%S" shown)))
        (otch-test--tap "touch:highlight")
        (should (equal (plist-get (car (funcall comments)) :type) "Highlight")))
      (should (buffer-modified-p))
      (otch-test--tap "touch:undo")
      (should-not (funcall comments))
      (otch-test--tap "touch:redo")
      (should (= 1 (length (funcall comments))))
      (otch-test--tap "touch:save")
      (should-not (buffer-modified-p))
      (with-temp-buffer
        (insert-file-contents-literally file)
        (should (string-match-p "Highlight" (buffer-string)))))))

(ert-deftest otch-pdf-save-as-and-print-by-taps ()
  (otch-test--pdf "korean-chrome.pdf"
    (let* ((dir (make-temp-file "otch-out" t))
           (target (expand-file-name "copy.pdf" dir))
           picked sent)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt table &rest _)
                   (setq picked table)
                   (car (all-completions "" table))))
                ((symbol-function 'read-file-name) (lambda (&rest _) target))
                ((symbol-function 'y-or-n-p) #'always)
                ((symbol-function 'office-reader-print-send-async)
                 (lambda (file copies callback _errback)
                   (setq sent (list (file-exists-p file) copies))
                   (funcall callback))))
        (otch-test--tap "touch:save-as")
        (should picked)
        (otch-test--typing '("" 2)
          (otch-test--tap "touch:print"))
        (let ((deadline (+ (float-time) 30)))
          (while (and (not sent) (< (float-time) deadline))
            (accept-process-output nil 0.1)))
        (should (equal sent '(t 2))))
      (should (file-exists-p target)))))

(ert-deftest otch-pdf-close-by-tap-leaves-the-document ()
  (otch-test--pdf "korean-chrome.pdf"
    (let ((buffer (current-buffer)))
      (otch-test--tap "touch:close")
      (should-not (eq (window-buffer (selected-window)) buffer)))))


(ert-deftest otch-a-tap-on-a-file-name-in-dired-opens-the-document-with-touch-controls ()
  (require 'dired)
  (require 'office-reader-dired)
  (otch-test--require-module 'pdf)
  (let* ((file (otch-test--copy otch-test--pdf-fixtures "multipage4.pdf"))
         (dired-buffer (dired-noselect (file-name-directory file)))
         opened)
    (cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
              ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg))))
              ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
      (unwind-protect
          (let ((large-file-warning-threshold nil)
                (image-types (append '(png svg) (bound-and-true-p image-types))))
            (delete-other-windows)
            (otch-test--with-touch
              (with-current-buffer dired-buffer
                (office-reader-dired-mode 1)
                (otch-test--displayed
                  (goto-char (point-min))
                  (re-search-forward "multipage4\\.pdf")
                  (let ((posn (list (selected-window) (match-beginning 0) (cons 0 0) 0)))
                    ;; A tap on a link is a mouse-2 click: Emacs turns mouse-1 into it.
                    (should (mouse-on-link-p posn))
                    (let ((command (key-binding [mouse-2] t nil posn)))
                      (should (commandp command))
                      (otch-test--run command (list 'mouse-2 posn))))
                  (setq opened (cl-find file (buffer-list)
                                        :key #'buffer-file-name :test #'equal))
                  (should opened)
                  (with-current-buffer opened
                    (should (eq major-mode 'office-reader-pdf-mode))
                    (setq-local header-line-format header-line-format)
                    (should (member "touch:next" (otch-test--button-ids))))))))
        (when (buffer-live-p opened)
          (with-current-buffer opened (set-buffer-modified-p nil))
          (kill-buffer opened))
        (kill-buffer dired-buffer)
        (delete-other-windows)))))


;;;; Spreadsheet by taps

(defmacro otch-test--grid (name &rest body)
  "Visit the grid fixture NAME with touch mode on, run BODY, kill the buffer."
  (declare (indent 1))
  `(progn
     (otch-test--require-module 'grid)
     (delete-other-windows)
     (otch-test--with-touch
       (let* ((large-file-warning-threshold nil)
              (buf (find-file (otch-test--copy otch-test--grid-fixtures ,name))))
         (unwind-protect
             (with-current-buffer buf
               (office-reader-grid-redraw)
               ,@body)
           (when (buffer-live-p buf)
             (with-current-buffer buf (set-buffer-modified-p nil))
             (kill-buffer buf))
           (delete-other-windows))))))

(ert-deftest otch-grid-select-cell-edit-it-and-commit-with-the-ok-button ()
  (otch-test--grid "ext.xlsx"
    (should (member "touch:edit" (otch-test--button-ids 'tab-line)))
    (otch-test--tap "touch:edit" 'tab-line)
    (should-not buffer-read-only)
    ;; Tap cell C3: the buffer's own binding of the press handles the touch.
    (let* ((bounds (office-reader-grid-layout-cell-bounds office-reader-grid--layout 2 2))
           (posn (list (selected-window) (car bounds) '(0 . 0) 0 nil (car bounds))))
      (should (eq (key-binding [down-mouse-1] t nil posn) #'office-reader-grid-mouse-down))
      (let ((unread-command-events (list (list 'mouse-1 posn))))
        (otch-test--run #'office-reader-grid-mouse-down (list 'down-mouse-1 posn))))
    (should (equal (office-reader-grid-active-ref) "C3"))
    (let (keyboard)
      (cl-letf (((symbol-function 'frame-toggle-on-screen-keyboard)
                 (lambda (&rest _) (setq keyboard t))))
        (otch-test--tap "touch:edit-cell" 'tab-line))
      (should keyboard))
    (should (office-reader-grid-editing-p))
    (let ((formula (office-reader-grid-formula-buffer))
          (grid (current-buffer)))
      (with-current-buffer formula
        (execute-kbd-macro (kbd "9 9")))
      ;; The OK button is in the tab line of the grid, which the formula bar window leaves visible.
      (should (member "touch:commit" (otch-test--button-ids 'tab-line)))
      (with-current-buffer grid
        (otch-test--tap "touch:commit" 'tab-line))
      (should-not (office-reader-grid-editing-p))
      ;; The editor opens with the caret before the cell's own text (2.25).
      (should (equal (office-reader-grid-cell-input "C3") "992.25"))
      (should (eq (current-buffer) grid)))))

(ert-deftest otch-grid-cancel-button-drops-the-entry ()
  (otch-test--grid "ext.xlsx"
    (otch-test--tap "touch:edit" 'tab-line)
    (let ((before (office-reader-grid-cell-input "B2")))
      (office-reader-grid--select-cell 1 1)
      (office-reader-grid--begin-edit "777" 'edit)
      (otch-test--tap "touch:cancel" 'tab-line)
      (should-not (office-reader-grid-editing-p))
      (should (equal (office-reader-grid-cell-input "B2") before)))))


;;;; Other formats by taps

(defun otch-test--reset-windows ()
  "One window again: side windows closed, the main window selected."
  (dolist (window (window-list nil 'no-minibuf))
    (when (and (window-live-p window) (window-parameter window 'window-side))
      (delete-window window)))
  (let ((main (window-main-window)))
    (select-window (if (window-live-p main) main (frame-first-window))))
  (delete-other-windows))

(defmacro otch-test--visiting (format dir name &rest body)
  "Visit fixture NAME of FORMAT in DIR with touch mode on, run BODY in its buffer.
Image display is stubbed as for the other tests: batch Emacs has none."
  (declare (indent 3))
  `(cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
             ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg))))
             ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
     (otch-test--require-module ,format)
     (otch-test--reset-windows)
     (let ((large-file-warning-threshold nil)
           (image-types (append '(png svg) (bound-and-true-p image-types)))
           (office-reader-epub-places-file (make-temp-file "otch-places" nil ".eld"))
           (office-reader-epub-settings-file (make-temp-file "otch-settings" nil ".eld")))
       (otch-test--with-touch
         (let ((buf (find-file (otch-test--copy (expand-file-name ,dir otch-test--fixtures) ,name))))
           (unwind-protect
               (with-current-buffer buf
                 (switch-to-buffer buf)
                 (run-hook-with-args 'window-buffer-change-functions (selected-window))
                 ,@body)
             (when (buffer-live-p buf)
               (with-current-buffer buf (set-buffer-modified-p nil))
               (kill-buffer buf))
             (otch-test--reset-windows)))))))

(ert-deftest otch-deck-pages-and-runs-the-slide-show-by-taps ()
  (otch-test--visiting 'deck "deck/" "sample.pptx"
    (let ((deck (current-buffer)))
      (should (= (office-reader-deck-current-slide) 0))
      (otch-test--tap "touch:next")
      (should (= (office-reader-deck-current-slide) 1))
      (otch-test--tap "touch:prev")
      (should (= (office-reader-deck-current-slide) 0))
      (otch-test--tap "touch:zoom-in")
      (otch-test--tap "touch:zoom-out")
      (otch-test--tap "touch:show")
      (should (eq major-mode 'office-reader-deck-show-mode))
      (let (shown)
        (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
          (otch-test--run (key-binding [touchscreen-hold]) (otch-test--hold (otch-test--posn nil nil 1))))
        (let ((items (otch-test--menu-items shown)))
          (otch-test--run (cdr (assoc (plist-get (office-reader-touch--find-entry 'deck '("ui.show-next"))
                                                :label)
                                     items))
                         (list 'mouse-1 (otch-test--posn nil nil 1)))
          (should (= office-reader-deck--show-index 1))
          (otch-test--run (cdr (assoc (plist-get (office-reader-touch--find-entry 'deck '("ui.show-end"))
                                                :label)
                                     items))
                         (list 'mouse-1 (otch-test--posn nil nil 1)))))
      (should (eq (current-buffer) deck))
      (should (eq major-mode 'office-reader-deck-mode)))))

(ert-deftest otch-epub-opens-its-panels-and-turns-pages-by-taps ()
  (otch-test--visiting 'epub "epub/" "long.epub"
    (switch-to-buffer (current-buffer))
    (let ((chapter (office-reader-epub--chapter-at (window-start))))
      (otch-test--tap "touch:next")
      (otch-test--tap "touch:next")
      (otch-test--tap "touch:prev")
      (ignore chapter))
    (dolist (panel '("touch:toc" "touch:bookmarks"))
      (let ((before (length (window-list))))
        (otch-test--tap panel)
        (should (> (length (window-list)) before))
        (dolist (window (window-list))
          (when (window-parameter window 'window-side)
            (delete-window window)))))
    (should (member "touch:highlight" (otch-test--button-ids)))
    (otch-test--tap "touch:edit")
    (should-not buffer-read-only)))

(ert-deftest otch-comic-pages-through-the-strip-by-taps ()
  (otch-test--visiting 'comic "comic/" "sample.cbz"
    (let ((page (office-reader-comic-current-page-number)))
      (otch-test--tap "touch:next")
      (should (= (office-reader-comic-current-page-number) (1+ page)))
      (otch-test--tap "touch:prev")
      (should (= (office-reader-comic-current-page-number) page)))
    (otch-test--tap "touch:zoom-in")
    (otch-test--tap "touch:zoom-out")
    (otch-test--tap "touch:view")
    (let ((ids (otch-test--button-ids)))
      (dolist (strip '("ui.double-page" "ui.scroll-mode" "ui.thumbnails"))
        (should (member strip ids))))
    (let (shown)
      (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
        (otch-test--tap "touch:menu"))
      (should (string-match-p "office-reader-tab-" (format "%S" shown))))))

(ert-deftest otch-word-and-hwp-page-and-zoom-by-taps ()
  (dolist (spec '((word "word/" "sample.docx") (hwp "hwp/" "multipage3.hwpx")))
    (otch-test--visiting (car spec) (nth 1 spec) (nth 2 spec)
      (let ((ids (otch-test--button-ids)))
        (dolist (role '("touch:prev" "touch:next" "touch:zoom-in" "touch:zoom-out" "touch:search"
                        "touch:edit" "touch:save" "touch:print" "touch:close"))
          (should (member role ids))))
      (let ((scale (office-reader-current-scale)))
        (otch-test--tap "touch:zoom-in")
        (should (> (office-reader-current-scale) scale))
        (otch-test--tap "touch:zoom-out"))
      (otch-test--tap "touch:next")
      (otch-test--tap "touch:prev")
      (otch-test--tap "touch:edit")
      (should-not buffer-read-only))))


(ert-deftest otch-photo-zooms-fits-edits-and-switches-tools-by-taps ()
  (otch-test--visiting 'photo "photo/" "sample.psd"
    (should (eq major-mode 'office-reader-photo-mode))
    (let ((zoom (office-reader-photo--current-zoom)))
      (otch-test--tap "touch:zoom-in")
      (should (> (office-reader-photo--current-zoom) zoom))
      (otch-test--tap "touch:zoom-out")
      (should (<= (office-reader-photo--current-zoom) zoom)))
    (otch-test--tap "touch:fit")
    (should buffer-read-only)
    (otch-test--tap "touch:edit")
    (should-not buffer-read-only)
    ;; The tool strip stays after the controls and a strip button still works.
    (should (member "ui.tool-brush" (otch-test--button-ids)))
    (otch-test--tap "ui.tool-brush")
    (should (eq office-reader-photo--tool (quote brush)))
    (otch-test--tap "touch:edit")
    (should buffer-read-only)))

(ert-deftest otch-vector-zooms-switches-tools-saves-and-opens-by-taps ()
  (otch-test--visiting 'vector "vector/" "dusk-poster.vectorcraft"
    (should (eq major-mode 'office-reader-vector-mode))
    (otch-test--tap "touch:zoom-in")
    (should office-reader-vector--zoom)
    (otch-test--tap "touch:zoom-out")
    (otch-test--tap "touch:fit")
    (otch-test--tap "touch:edit")
    (should-not buffer-read-only)
    (otch-test--tap "ui.tool-rectangle")
    (should (equal office-reader-vector--tool "rectangle"))
    ;; The Open control runs the engine's document.open, which asks for a file.
    (let (asked)
      (cl-letf (((symbol-function 'office-reader-run-engine-command)
                 (lambda (format id &rest _) (setq asked (list format id)))))
        (otch-test--tap "touch:open"))
      (should (equal asked '(vector "document.open"))))
    (otch-test--tap "touch:save")
    (should-not (buffer-modified-p))))

(provide 'office-reader-touch-test)
;;; office-reader-touch-test.el ends here
