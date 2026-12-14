;;; office-reader-command-map.el --- Command map loading and validation  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The command map is the single source for key bindings, menus, the tool
;; strip, transient menus, context menus and Embark actions of every format.
;; See command-map/CONVENTIONS.md for the data layout.

;;; Code:

(require 'seq)
(require 'subr-x)
(require 'cl-lib)

(defconst office-reader-command-map-formats '(hwp word pdf epub grid deck comic photo vector djvu audio)
  "Formats that have a command map.")

(defconst office-reader-command-map-root
  (expand-file-name "../command-map/"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Directory holding the command map data files.")

(defconst office-reader-command-map--key-layers
  '((:emacs . main) (:mac . main) (:office . main) (:cua . cua) (:hancom . hancom)
    (:show . show) (:view . view-only))
  "Map from a row's `:keys' property to the keymap layer it binds in.
`show' is the slide-show keymap, active only while a deck is presented.
`view-only' keys bind in the view keymap only, so a row that also works
while editing can have one-letter keys for reading.")

(defconst office-reader-command-map--format-only-layers
  '((:hancom . hwp) (:show . deck))
  "Key layers that only one format may bind, mapped to that format.")

(defconst office-reader-command-map--evil-states
  '(:normal :visual :motion :insert :emacs :operator :replace)
  "Evil states a row's `:evil' property may bind in.")

(defconst office-reader-command-map--modes '(view edit both)
  "Valid values of a row's `:mode'.")

(defconst office-reader-command-map--surfaces
  '(:keys :evil :context :embark :strip :menu)
  "Row properties that offer a command to the user.")

;; Shifted letters on Cmd are `s-Z', never `S-s-z' (CONVENTIONS.md).
(defconst office-reader-command-map--shift-super-letter
  (rx (or bos space) (* (any "ACHM") ?-) "S-s-" (any "a-z") (or space eos))
  "Matches a key sequence that spells Shift+Cmd+letter as `S-s-LETTER'.")

(defconst office-reader-command-map--user-reserved-key
  (rx bos "C-c " (any "a-z" "A-Z") (or " " eos))
  "Keys in the user-reserved space: `C-c' then a plain letter, or a prefix of it.")

(defun office-reader-command-map--read-eld (file)
  "Read the single Lisp form stored in FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (read (current-buffer))))

(defun office-reader-command-map--read-engine (format)
  "Read the engine catalog snapshot of FORMAT as an alist.
Signal an error when a command's menu path is not an array."
  (let* ((file (expand-file-name (format "engines/%s.json" format)
                                 office-reader-command-map-root))
         (engine (with-temp-buffer
                   (insert-file-contents file)
                   (json-parse-buffer :object-type 'alist :array-type 'array
                                      :null-object nil :false-object nil))))
    (dolist (cmd (office-reader-command-map--engine-commands engine))
      (unless (vectorp (alist-get 'menu cmd))
        (error "%s: command %s has a non-array menu: %S"
               file (alist-get 'id cmd) (alist-get 'menu cmd))))
    engine))

(defun office-reader-command-map--engine-commands (engine)
  "Return the command alists of ENGINE as a list."
  (append (alist-get 'commands engine) nil))

(defun office-reader-command-map--row-bindings (row)
  "Return (LAYER KEY ID PROP) lists for every key bound by ROW.
PROP is the `:keys' layer property or the `:evil' state.  A layer's value
is a key string or a list of key strings.  An unknown layer property or
Evil state yields LAYER nil."
  (let ((id (plist-get row :id))
        (out nil))
    (cl-loop for (prop val) on (plist-get row :keys) by #'cddr
             do (dolist (key (ensure-list val))
                  (push (list (alist-get prop office-reader-command-map--key-layers)
                              key id prop)
                        out)))
    (cl-loop for (state val) on (plist-get row :evil) by #'cddr
             do (dolist (key (ensure-list val))
                  (push (list (and (memq state office-reader-command-map--evil-states)
                                   (intern (format "evil-%s" (substring (symbol-name state) 1))))
                              key id state)
                        out)))
    out))

(defun office-reader-command-map--keymaps (row engine-cmd)
  "Return the keymaps ROW binds in: `view', `edit' or both.
The view and edit keymaps are separate (edit does not inherit view), so a
key may mean different things in each.  A row without `:mode' counts in
the edit keymap only when ENGINE-CMD says the command mutates, else in
both."
  (pcase (plist-get row :mode)
    ('view '(view))
    ('edit '(edit))
    ('both '(view edit))
    (_ (if (eq (alist-get 'mutates engine-cmd) t) '(edit) '(view edit)))))

(defun office-reader-command-map--reachable-p (row engine-cmd)
  "Non-nil when ROW is offered on at least one surface.
ENGINE-CMD is the engine catalog entry for ROW, or nil for `ui.*' rows.
A key counts only when it binds in a known layer."
  (or (seq-some #'car (office-reader-command-map--row-bindings row))
      (plist-get row :context)
      (plist-get row :embark)
      (plist-get row :strip)
      (plist-get row :menu)
      (and engine-cmd (> (length (alist-get 'menu engine-cmd)) 0))))

(defun office-reader-command-map-mouse-unreachable (rows engine &optional covered-p)
  "Ids of the visible ROWS a pointer cannot reach.
A row is reachable by a menu-bar menu (its `:menu' or its engine menu), a
context menu (`:context') or the tool strip (`:strip').  COVERED-P, when
given, is called with the row's id and answers for other mouse and touch
controls.  ENGINE is the engine catalog alist."
  (let ((engine-by-id (make-hash-table :test #'equal)))
    (dolist (cmd (office-reader-command-map--engine-commands engine))
      (puthash (alist-get 'id cmd) cmd engine-by-id))
    (cl-loop for row in rows
             for id = (plist-get row :id)
             unless (or (plist-get row :hidden)
                        (plist-get row :menu)
                        (plist-get row :context)
                        (plist-get row :strip)
                        (> (length (alist-get 'menu (gethash id engine-by-id))) 0)
                        (and covered-p (funcall covered-p id)))
             collect id)))

(defun office-reader-command-map-problems (rows engine context-targets embark-targets
                                                &optional format)
  "Return the problems of command map ROWS.
ENGINE is the engine catalog alist; CONTEXT-TARGETS and EMBARK-TARGETS are
the lists of valid target symbols.  When FORMAT is non-nil, layers that
belong to another format are reported too.  Each problem is a list whose
car names the kind of problem."
  (let* ((engine-cmds (office-reader-command-map--engine-commands engine))
         (engine-by-id (make-hash-table :test #'equal))
         (seen (make-hash-table :test #'equal))
         (bindings (make-hash-table :test #'equal))
         (problems nil))
    (dolist (cmd engine-cmds)
      (puthash (alist-get 'id cmd) cmd engine-by-id))
    (dolist (row rows)
      (let* ((id (plist-get row :id))
             (engine-cmd (gethash id engine-by-id))
             (hidden (plist-get row :hidden)))
        (if (gethash id seen)
            (push (list 'duplicate-row id) problems)
          (puthash id t seen))
        (unless (or engine-cmd (string-prefix-p "ui." id))
          (push (list 'unknown-id id) problems))
        (if hidden
            (when (seq-some (lambda (prop) (plist-member row prop))
                            office-reader-command-map--surfaces)
              (push (list 'hidden-with-surface id) problems))
          (unless (plist-get row :ko)
            (push (list 'missing-ko id) problems))
          (let ((mode (plist-get row :mode)))
            (when (and mode (not (memq mode office-reader-command-map--modes)))
              (push (list 'bad-mode id mode) problems)))
          (dolist (target (plist-get row :context))
            (unless (memq target context-targets)
              (push (list 'unknown-context id target) problems)))
          (dolist (target (plist-get row :embark))
            (unless (memq target embark-targets)
              (push (list 'unknown-embark id target) problems)))
          (unless (office-reader-command-map--reachable-p row engine-cmd)
            (push (list 'unreachable id) problems))
          (when format
            (cl-loop for (prop _val) on (plist-get row :keys) by #'cddr
                     for owner = (alist-get prop office-reader-command-map--format-only-layers)
                     when (and owner (not (eq owner format)))
                     do (push (list 'layer-not-allowed id prop) problems)))
          (pcase-dolist (`(,layer ,key ,kid ,prop)
                         (office-reader-command-map--row-bindings row))
            (cond
             ((null layer) (push (list 'unknown-layer kid prop) problems))
             ((not (key-valid-p key)) (push (list 'bad-key kid key) problems))
             ((string-match-p office-reader-command-map--shift-super-letter key)
              (push (list 'shift-super-letter kid key) problems))
             (t (when (and (memq layer '(main view-only))
                           (string-match-p office-reader-command-map--user-reserved-key key))
                  (push (list 'reserved-key kid key) problems))
                (dolist (keymap (if (eq layer 'view-only) '(view)
                                  (office-reader-command-map--keymaps row engine-cmd)))
                  ;; A view-only key shares the main layer of the view keymap.
                  (cl-pushnew kid (gethash (list (if (eq layer 'view-only) 'main layer) key keymap)
                                           bindings)
                              :test #'equal))))))))
    (dolist (cmd engine-cmds)
      (unless (gethash (alist-get 'id cmd) seen)
        (push (list 'missing (alist-get 'id cmd)) problems)))
    (let ((clashes nil))
      (maphash (lambda (layer-key-keymap ids)
                 (when (cdr ids)
                   (cl-pushnew (list 'key-clash (nth 0 layer-key-keymap)
                                     (nth 1 layer-key-keymap)
                                     (sort (copy-sequence ids) #'string<))
                               clashes :test #'equal)))
               bindings)
      (setq problems (append clashes problems)))
    (nreverse problems)))

(defun office-reader-command-map-rows (format)
  "Return the command map rows of FORMAT."
  (office-reader-command-map--read-eld
   (expand-file-name (format "%s.eld" format) office-reader-command-map-root)))

(defun office-reader-command-map-targets (format)
  "Return (CONTEXT-TARGETS EMBARK-TARGETS) for FORMAT."
  (let* ((all (office-reader-command-map--read-eld
               (expand-file-name "targets.eld" office-reader-command-map-root)))
         (entry (alist-get format all)))
    (list (plist-get entry :context) (plist-get entry :embark))))

(defun office-reader-command-map-validate (format)
  "Return the problems of the real command map of FORMAT."
  (pcase-let ((`(,context ,embark) (office-reader-command-map-targets format)))
    (office-reader-command-map-problems
     (office-reader-command-map-rows format)
     (office-reader-command-map--read-engine format)
     context embark format)))

(provide 'office-reader-command-map)
;;; office-reader-command-map.el ends here
