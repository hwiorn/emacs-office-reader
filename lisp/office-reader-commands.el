;;; office-reader-commands.el --- Keymaps, menus and actions from the command map  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Builds every way of reaching a command from `command-map/FORMAT.eld'
;; (see command-map/CONVENTIONS.md): the view and edit keymaps, the menu-bar
;; menu, the header-line tool strip, right-click context menus, the
;; command palette, a transient "ribbon" (when transient is installed),
;; Embark targets and actions (when embark is loaded) and Evil bindings
;; (when evil is loaded).
;;
;; Command resolution:
;; - `ui.REST' rows run `office-reader-FORMAT-REST', `office-reader-REST' or
;;   `office-reader-REST-command', whichever is a command first.  A `ui' id
;;   without one runs a command that signals a `user-error' naming the id.
;; - Engine ids run `office-reader-FORMAT/ID', which calls the command in
;;   `office-reader-engine-overrides' for the id when there is one (saving,
;;   zoom, search ...), else the backend's `execute'.  Parameters come from
;;   `office-reader-engine-params'.  Engine errors become `user-error's that
;;   name the id.

;;; Code:

(require 'cl-lib)
(require 'easymenu)
(require 'office-reader-command-map)
(require 'office-reader-core)

(declare-function transient-setup "transient")
(declare-function evil-define-key* "evil-core")
(defvar embark-target-finders)
(defvar embark-keymap-alist)

(defcustom office-reader-label-language 'ko
  "Language of menu, tool strip and palette labels: `ko' or `en'."
  :type '(choice (const ko) (const en)) :group 'office-reader)

(defvar office-reader-commands--tables (make-hash-table)
  "Built command tables by format.")

(defun office-reader-commands--set-layer-option (symbol value)
  "Set key-layer option SYMBOL to VALUE and drop the cached key tables.
Buffers opened afterwards get tables built with the new layers."
  (set-default symbol value)
  (clrhash office-reader-commands--tables))

(defcustom office-reader-cua-keys nil
  "Bind the Windows Office Ctrl keys (`:cua' layer) when non-nil.
Office cut and copy on C-x and C-c act only while there is a selection,
as in `cua-mode', so the C-x and C-c prefixes keep working.  Takes effect
for buffers opened afterwards; set it with `setopt' or Customize."
  :type 'boolean :group 'office-reader
  :set #'office-reader-commands--set-layer-option)

(defcustom office-reader-hancom-keys nil
  "Bind Hancom Office keys (`:hancom' layer, HWP only) when non-nil.
Takes effect for buffers opened afterwards; set it with `setopt' or
Customize."
  :type 'boolean :group 'office-reader
  :set #'office-reader-commands--set-layer-option)

(defcustom office-reader-tool-strip t
  "Show the clickable tool strip in the header line."
  :type 'boolean :group 'office-reader)

(defvar office-reader-engine-overrides nil
  "Alist of FORMAT to an alist (ENGINE-ID . COMMAND) run instead of the engine.")

(defvar office-reader-engine-params nil
  "Alist of FORMAT to an alist (ENGINE-ID . FUNCTION) returning the params plist.")

;;;; Rows and labels

(defun office-reader-commands--engine-index (format)
  "Hash table of FORMAT's engine catalog commands by id."
  (let ((index (make-hash-table :test #'equal)))
    (dolist (cmd (office-reader-command-map--engine-commands
                  (office-reader-command-map--read-engine format)))
      (puthash (alist-get 'id cmd) cmd index))
    index))

(defun office-reader-commands-label (row &optional engine-cmd)
  "Display label of ROW in `office-reader-label-language'."
  (or (and (eq office-reader-label-language 'en)
           (or (plist-get row :en) (alist-get 'label engine-cmd)))
      (plist-get row :ko)
      (plist-get row :id)))

(defun office-reader-commands--row-mode (row engine-cmd)
  "`view', `edit' or `both': where ROW is offered."
  (pcase (office-reader-command-map--keymaps row engine-cmd)
    ('(view) 'view)
    ('(edit) 'edit)
    (_ 'both)))

(defun office-reader-commands--offered-p (mode)
  "Non-nil when a row of MODE applies to the current buffer state."
  (pcase mode
    ('view buffer-read-only)
    ('edit (not buffer-read-only))
    (_ t)))

;;;; Command resolution

(defun office-reader-commands-ui-command (format id)
  "Command implementing ui id ID for FORMAT, or nil."
  (let ((rest (substring id 3)))
    (cl-find-if #'commandp
                (list (intern (format "office-reader-%s-%s" format rest))
                      (intern (format "office-reader-%s" rest))
                      (intern (format "office-reader-%s-command" rest))))))

(defun office-reader-run-engine-command (format id)
  "Run engine command ID of FORMAT in the current buffer."
  (let ((override (alist-get id (alist-get format office-reader-engine-overrides)
                             nil nil #'equal))
        (table (gethash format office-reader-commands--tables)))
    (cond
     (override (call-interactively override))
     (t
      (when (and (eq (gethash id (plist-get table :modes)) 'edit) buffer-read-only)
        (user-error "%s: read-only document; press C-x C-q to edit" id))
      (let ((params-fn (alist-get id (alist-get format office-reader-engine-params)
                                  nil nil #'equal)))
        (office-reader-execute id (and params-fn (funcall params-fn))))))))

(defun office-reader-commands--define (format row engine-cmd)
  "Return the command symbol for ROW of FORMAT, defining it when generated."
  (let ((id (plist-get row :id))
        (label (office-reader-commands-label row engine-cmd)))
    (if (string-prefix-p "ui." id)
        (or (office-reader-commands-ui-command format id)
            (let ((sym (intern (format "office-reader-%s/%s" format id))))
              (defalias sym
                (lambda ()
                  (interactive)
                  (user-error "office-reader: %s (%s) is not implemented for %s"
                              id label format))
                (format "Unimplemented command %s (%s)." id label))
              sym))
      (let ((sym (intern (format "office-reader-%s/%s" format id))))
        (defalias sym
          (lambda ()
            (interactive)
            (office-reader-run-engine-command format id))
          (format "%s (%s): engine command `%s' of the %s format."
                  label (or (plist-get row :en) (alist-get 'label engine-cmd) "") id format))
        sym))))

;;;; Menus

(defun office-reader-commands--menu-insert (tree path item)
  "Insert ITEM under PATH in menu TREE (alist of name to subtree/items)."
  (if (null path)
      (append tree (list item))
    (let* ((name (car path))
           (cell (assoc name tree)))
      (if cell
          (progn (setcdr cell (office-reader-commands--menu-insert (cdr cell) (cdr path) item))
                 tree)
        (append tree (list (cons name (office-reader-commands--menu-insert
                                       nil (cdr path) item))))))))

(defun office-reader-commands--menu-spec (tree)
  "Easy-menu items from menu TREE."
  (mapcar (lambda (node)
            (if (vectorp node)
                node
              (cons (car node) (office-reader-commands--menu-spec (cdr node)))))
          tree))

(defun office-reader-commands--menu-item (entry)
  "Easy-menu item for table ENTRY."
  (vector (plist-get entry :label) (plist-get entry :command)
          :active `(office-reader-commands--offered-p ',(plist-get entry :mode))))

;;;; Building

(defvar-local office-reader-selection-function nil
  "Function returning non-nil when the buffer has a selection, or nil.
When nil, a selection exists if the backend reported selection rectangles.")

(defun office-reader-commands--selection-p ()
  "Non-nil when the current buffer has a document selection."
  (if office-reader-selection-function
      (funcall office-reader-selection-function)
    (bound-and-true-p office-reader--selection-rects)))

(defconst office-reader-commands--prefix-keys '("C-x" "C-c")
  "Emacs prefix keys that Office layers may claim only while a selection exists.")

(defun office-reader-commands--bind (map key command)
  "Bind KEY to COMMAND in MAP.
Binding a prefix key of `office-reader-commands--prefix-keys' (Office cut
and copy under CUA) takes effect only while there is a selection, as in
`cua-mode'; otherwise the key stays the Emacs prefix."
  (if (member key office-reader-commands--prefix-keys)
      (let ((prefix (keymap-lookup map key)))
        (keymap-set map key
                    `(menu-item "" ,command
                                :filter ,(lambda (cmd)
                                           (if (office-reader-commands--selection-p)
                                               cmd
                                             prefix)))))
    (keymap-set map key command)))

(defun office-reader-commands-build (format)
  "Build FORMAT's command table: keymaps, menu and surfaces."
  (let* ((engine (office-reader-commands--engine-index format))
         (view (make-sparse-keymap))
         (edit (make-sparse-keymap))
         (late nil)
         (modes (make-hash-table :test #'equal))
         (entries nil)
         (menu-tree nil)
         (evil nil))
    (set-keymap-parent view office-reader-view-base-map)
    (set-keymap-parent edit office-reader-edit-base-map)
    (dolist (row (office-reader-command-map-rows format))
      (unless (plist-get row :hidden)
        (let* ((id (plist-get row :id))
               (engine-cmd (gethash id engine))
               (command (office-reader-commands--define format row engine-cmd))
               (mode (office-reader-commands--row-mode row engine-cmd))
               (maps (mapcar (lambda (k) (if (eq k 'view) view edit))
                             (office-reader-command-map--keymaps row engine-cmd)))
               (menu (or (plist-get row :menu) (append (alist-get 'menu engine-cmd) nil)))
               (entry (list :id id :label (office-reader-commands-label row engine-cmd)
                            :command command :mode mode :menu menu
                            :context (plist-get row :context)
                            :embark (plist-get row :embark)
                            :strip (plist-get row :strip))))
          (puthash id mode modes)
          (push entry entries)
          (when menu
            (setq menu-tree (office-reader-commands--menu-insert
                             menu-tree menu (office-reader-commands--menu-item entry))))
          (pcase-dolist (`(,layer ,key ,_id ,prop) (office-reader-command-map--row-bindings row))
            (pcase layer
              ('main (dolist (map maps) (office-reader-commands--bind map key command)))
              ('cua (when office-reader-cua-keys
                      (dolist (map maps) (push (list map key command) late))))
              ('hancom (when office-reader-hancom-keys
                         (dolist (map maps) (push (list map key command) late))))
              ('show nil)
              (_ (push (list (intern (substring (symbol-name prop) 1)) key command
                             (if (eq prop :motion) view edit))
                       evil)))))))
    (pcase-dolist (`(,map ,key ,command) (nreverse late))
      (office-reader-commands--bind map key command))
    (let ((menu-map (easy-menu-create-menu
                     (format "%s" (upcase (symbol-name format)))
                     (office-reader-commands--menu-spec menu-tree))))
      (dolist (map (list view edit))
        (keymap-set map "<menu-bar> <office-reader>"
                    (cons (upcase (symbol-name format)) menu-map))
        (keymap-set map "<down-mouse-3>" #'office-reader-context-menu)
        (keymap-set map "<mouse-3>" #'ignore)))
    (let ((table (list :format format :view view :edit edit :modes modes
                       :entries (nreverse entries) :evil (nreverse evil))))
      (puthash format table office-reader-commands--tables)
      (office-reader-commands--evil-bind table)
      table)))

(defun office-reader-commands-table (format)
  "FORMAT's command table, built on first use."
  (or (gethash format office-reader-commands--tables)
      (office-reader-commands-build format)))

(defun office-reader-commands-entries (format)
  "Command entries (plists) of FORMAT."
  (plist-get (office-reader-commands-table format) :entries))

(defun office-reader-commands-command-for (format id)
  "Command that runs command map ID of FORMAT."
  (plist-get (cl-find id (office-reader-commands-entries format)
                      :key (lambda (e) (plist-get e :id)) :test #'equal)
             :command))

(defun office-reader-run-command (id)
  "Run command map ID of the current buffer's format."
  (let ((command (office-reader-commands-command-for office-reader-format id)))
    (unless command
      (user-error "office-reader: no command %s for %s" id office-reader-format))
    (call-interactively command)))

;;;; Tool strip

(defun office-reader-commands-tool-strip ()
  "Header-line tool strip of the current buffer."
  (when (and office-reader-tool-strip office-reader-format)
    (mapconcat
     (lambda (entry)
       (let ((map (make-sparse-keymap)))
         (keymap-set map "<header-line> <mouse-1>" (plist-get entry :command))
         (propertize (concat " " (plist-get entry :label) " ")
                     'mouse-face 'mode-line-highlight
                     'help-echo (plist-get entry :id)
                     'keymap map)))
     (cl-remove-if-not (lambda (entry)
                         (and (plist-get entry :strip)
                              (office-reader-commands--offered-p (plist-get entry :mode))))
                       (office-reader-commands-entries office-reader-format))
     "|")))

;;;; Context menu

(defvar-local office-reader-context-target-function nil
  "Function returning the buffer's context target, or nil for the paged default.")

(defun office-reader-commands-context-target ()
  "Context target under the caret: `page', `selection', `table-cell' or `text'.
A format that sets `office-reader-context-target-function' answers with
its own targets from command-map/targets.eld."
  (cond (office-reader-context-target-function
         (funcall office-reader-context-target-function))
        ((or buffer-read-only (null office-reader--edit-state)) 'page)
        ((not (plist-get office-reader--edit-state :collapsed)) 'selection)
        ((plist-get (plist-get office-reader--edit-state :caret) :cellBounds) 'table-cell)
        (t 'text)))

(defun office-reader-commands-context-entries (format target)
  "Entries of FORMAT offered on right-click of TARGET in this buffer state."
  (cl-remove-if-not (lambda (entry)
                      (and (memq target (plist-get entry :context))
                           (office-reader-commands--offered-p (plist-get entry :mode))))
                    (office-reader-commands-entries format)))

(defun office-reader-commands-context-keymap (format target)
  "Context menu keymap of FORMAT for TARGET."
  (easy-menu-create-menu
   (symbol-name target)
   (mapcar #'office-reader-commands--menu-item
           (office-reader-commands-context-entries format target))))

(defun office-reader-context-menu (&optional event)
  "Pop up the context menu for the object at EVENT (or at the caret)."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (when (and event (office-reader-editing-p) (plist-get office-reader--edit-state :collapsed))
    (office-reader--hit event nil))
  (let* ((target (office-reader-commands-context-target))
         (map (office-reader-commands-context-keymap office-reader-format target)))
    (popup-menu map event)))

(defun office-reader-commands--context-menu-function (menu _click)
  "`context-menu-functions' entry adding office-reader commands to MENU."
  (when office-reader-format
    (dolist (entry (office-reader-commands-context-entries
                    office-reader-format (office-reader-commands-context-target)))
      (define-key-after menu (vector (intern (plist-get entry :id)))
        (list 'menu-item (plist-get entry :label) (plist-get entry :command)))))
  menu)

;;;; Palette and ribbon

(defun office-reader-command-palette ()
  "Run any command of the current format, chosen with completion."
  (interactive)
  (unless office-reader-format
    (user-error "Not an office-reader buffer"))
  (let* ((candidates
          (mapcar (lambda (entry)
                    (cons (format "%s  [%s]%s" (plist-get entry :label) (plist-get entry :id)
                                  (if (office-reader-commands--offered-p (plist-get entry :mode))
                                      "" "  (other mode)"))
                          (plist-get entry :command)))
                  (office-reader-commands-entries office-reader-format)))
         (choice (completing-read "Command: " candidates nil t)))
    (call-interactively (cdr (assoc choice candidates)))))

(defconst office-reader-commands--key-pool
  (append (mapcar #'string (number-sequence ?a ?z))
          (mapcar #'string (number-sequence ?A ?Z))
          (mapcar #'string (number-sequence ?0 ?9)))
  "Single-key suffixes for generated menus.")

(defun office-reader-commands--keys (n)
  "N distinct key strings for generated menus."
  (let ((pool office-reader-commands--key-pool))
    (cl-loop for i below n
             collect (if (< i (length pool))
                         (nth i pool)
                       (concat (nth (/ i (length pool)) pool)
                               (nth (% i (length pool)) pool))))))

(defun office-reader-commands-transient (format)
  "Define and return FORMAT's ribbon transient prefix."
  (require 'transient)
  (let* ((entries (cl-remove-if-not (lambda (e) (plist-get e :menu))
                                    (office-reader-commands-entries format)))
         (tabs (cl-remove-duplicates (mapcar (lambda (e) (car (plist-get e :menu))) entries)
                                     :test #'equal :from-end t))
         (top (intern (format "office-reader-%s-ribbon" format)))
         (tab-suffixes nil))
    (cl-loop for tab in tabs
             for tab-key in (office-reader-commands--keys (length tabs))
             do (let* ((sym (intern (format "office-reader-%s-ribbon/%s" format tab)))
                       (items (cl-remove-if-not (lambda (e) (equal (car (plist-get e :menu)) tab))
                                                entries))
                       (keys (office-reader-commands--keys (length items)))
                       (groups (seq-group-by (lambda (pair) (or (cadr (plist-get (car pair) :menu)) tab))
                                             (cl-mapcar #'cons items keys))))
                  (eval `(transient-define-prefix ,sym () ,(format "%s ribbon tab %s." format tab)
                           ,@(mapcar (lambda (group)
                                       (apply #'vector (car group)
                                              (mapcar (lambda (pair)
                                                        (list (cdr pair) (plist-get (car pair) :label)
                                                              (plist-get (car pair) :command)))
                                                      (cdr group))))
                                     groups))
                        t)
                  (push (list tab-key tab sym) tab-suffixes)))
    (eval `(transient-define-prefix ,top () ,(format "%s ribbon." format)
             [,(format "%s" (upcase (symbol-name format))) ,@(nreverse tab-suffixes)])
          t)
    top))

(defun office-reader-ribbon ()
  "Open the ribbon menu (transient), or the command palette without transient."
  (interactive)
  (if (require 'transient nil t)
      (call-interactively (office-reader-commands-transient office-reader-format))
    (message "office-reader: transient is not installed; using the command palette")
    (office-reader-command-palette)))

(defalias 'office-reader-ribbon-view-key #'office-reader-ribbon)

;;;; Embark

(defun office-reader-commands--embark-types (entry)
  "Embark target types ENTRY is offered on."
  (or (plist-get entry :embark)
      (mapcar (lambda (target) (intern (format "office-%s" target)))
              (plist-get entry :context))))

(defun office-reader-commands-embark-keymap (format type)
  "Keymap of Embark actions for TYPE in FORMAT."
  (let* ((entries (cl-remove-if-not (lambda (e) (memq type (office-reader-commands--embark-types e)))
                                    (office-reader-commands-entries format)))
         (map (make-sparse-keymap)))
    (cl-loop for entry in entries
             for key in (office-reader-commands--keys (length entries))
             do (keymap-set map key (plist-get entry :command)))
    map))

(defun office-reader-commands-embark-target ()
  "Embark target finder for office-reader buffers."
  (when (and (derived-mode-p 'office-reader-mode) office-reader--doc)
    (let* ((type (pcase (office-reader-commands-context-target)
                   ('page 'office-page)
                   ('selection 'office-text-range)
                   ('table-cell 'office-table-cell)
                   ('text 'office-text-range)
                   (target (intern (format "office-%s" target)))))
           (sym (intern (format "office-reader-embark-%s-map" type))))
      (set sym (office-reader-commands-embark-keymap office-reader-format type))
      (setf (alist-get type embark-keymap-alist) (list sym))
      (list type (format "page %d" (1+ (office-reader-current-page)))))))

(with-eval-after-load 'embark
  (add-to-list 'embark-target-finders #'office-reader-commands-embark-target))

;;;; Evil

(defun office-reader-commands--evil-bind (table)
  "Bind TABLE's Evil keys when Evil is loaded."
  (when (featurep 'evil)
    (pcase-dolist (`(,state ,key ,command ,map) (plist-get table :evil))
      (evil-define-key* state map (kbd key) command))))

(with-eval-after-load 'evil
  (maphash (lambda (_format table) (office-reader-commands--evil-bind table))
           office-reader-commands--tables))

;;;; Buffer setup

(defun office-reader-commands-setup-buffer (format)
  "Install FORMAT's surfaces in the current buffer; return (VIEW-MAP . EDIT-MAP)."
  (let ((table (office-reader-commands-table format)))
    (setq-local header-line-format '(:eval (office-reader-commands-tool-strip)))
    (add-hook 'context-menu-functions #'office-reader-commands--context-menu-function nil t)
    (cons (plist-get table :view) (plist-get table :edit))))

(provide 'office-reader-commands)
;;; office-reader-commands.el ends here
