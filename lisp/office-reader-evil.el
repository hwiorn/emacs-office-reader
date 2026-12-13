;;; office-reader-evil.el --- Evil integration  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Evil is an optional dependency.  When it is loaded:
;; - view mode starts in motion state and edit mode in normal state;
;;   `office-reader-toggle-read-only' switches between them;
;; - starting to edit a grid cell switches to insert state, ending the edit
;;   goes back to normal state;
;; - visual state is an engine selection: entering it starts one, moving
;;   extends it, leaving it collapses it;
;; - `d', `c' and `y' followed by a motion key (`dw', `c$', `yj' ...) select
;;   from the caret over that motion in the engine and cut, cut and insert,
;;   or copy the selection.  The motions are the command map's normal-state
;;   keys for h j k l w b e 0 $ { } gg G.  Formats whose motions are not
;;   ranges (the deck moves shapes with them) get no operators.

;;; Code:

(require 'cl-lib)
(require 'office-reader-core)

(declare-function evil-set-initial-state "evil-core")
(declare-function evil-motion-state "evil-states")
(declare-function evil-normal-state "evil-states")
(declare-function evil-insert-state "evil-states")
(declare-function evil-define-key* "evil-core")
(declare-function office-reader-run-command "office-reader-commands")
(defvar evil-state)
(defvar evil-visual-state-entry-hook)
(defvar evil-visual-state-exit-hook)

(defconst office-reader-evil--motion-keys
  '("h" "j" "k" "l" "w" "b" "e" "0" "$" "{" "}" "g g" "G")
  "Normal-state keys that are range motions.")

(defconst office-reader-evil--operators
  '(("d" . delete) ("c" . change) ("y" . yank))
  "Operator keys and what they do with the selection.")

(defconst office-reader-evil--no-operator-formats '(deck epub pdf photo)
  "Formats whose motion keys do not move a text or cell range.")

;;;; State

(defun office-reader-evil-sync-state ()
  "Motion state while the document is read-only, normal state while editing."
  (when (and (bound-and-true-p evil-local-mode) (derived-mode-p 'office-reader-mode))
    (if buffer-read-only (evil-motion-state) (evil-normal-state))))

(defun office-reader-evil--insert-state ()
  "Switch the current buffer to insert state, if it is in an Evil state."
  (when (bound-and-true-p evil-local-mode) (evil-insert-state)))

(defun office-reader-evil--normal-state ()
  "Switch the current buffer back to normal state while it edits."
  (when (and (bound-and-true-p evil-local-mode) (not buffer-read-only)) (evil-normal-state)))

;;;; Selection

(defun office-reader-evil--start-selection ()
  "Start an engine selection at the caret or active cell."
  (if (eq office-reader-format 'grid)
      (unless (bound-and-true-p office-reader-grid--mark-active)
        (office-reader-run-command "ui.select-range-start"))
    (office-reader-set-mark)))

(defun office-reader-evil--end-selection ()
  "Collapse the engine selection."
  (if (eq office-reader-format 'grid)
      (when (bound-and-true-p office-reader-grid--mark-active)
        (office-reader-run-command "ui.select-range-start"))
    (office-reader-cancel-selection)))

(defun office-reader-evil--visual-entry ()
  "Entering visual state in an editing document starts an engine selection."
  (when (and (derived-mode-p 'office-reader-mode) office-reader--doc (not buffer-read-only))
    (office-reader-evil--start-selection)))

(defun office-reader-evil--visual-exit ()
  "Leaving visual state collapses the engine selection."
  (when (and (derived-mode-p 'office-reader-mode) office-reader--doc (not buffer-read-only))
    (office-reader-evil--end-selection)))

;;;; Operators

(defun office-reader-evil--apply (operator)
  "Do OPERATOR to the engine selection."
  (pcase operator
    ('yank (office-reader-run-command "edit.copy") (office-reader-evil--end-selection))
    ('delete (office-reader-run-command "edit.cut"))
    ('change (office-reader-run-command "edit.cut") (office-reader-evil--insert-state))))

(defun office-reader-evil-operate (operator motion)
  "Select from the caret over the command MOTION, then do OPERATOR to it."
  (office-reader--require-editing)
  (office-reader-evil--start-selection)
  (condition-case err
      (call-interactively motion)
    (error (office-reader-evil--end-selection) (signal (car err) (cdr err))))
  (office-reader-evil--apply operator))

(defun office-reader-evil--motion-commands (table)
  "Alist of (KEY . COMMAND) for the range motions in the Evil TABLE."
  (cl-loop for (state key command _map) in (plist-get table :evil)
           when (and (eq state 'normal) (member key office-reader-evil--motion-keys))
           collect (cons key command)))

(defun office-reader-evil-bind (table)
  "Bind visual-state motions and operator+motion keys for the command TABLE."
  (let ((map (plist-get table :edit))
        (motions (office-reader-evil--motion-commands table)))
    (pcase-dolist (`(,key . ,command) motions)
      (evil-define-key* 'visual map (kbd key) command))
    (unless (memq (plist-get table :format) office-reader-evil--no-operator-formats)
      (pcase-dolist (`(,op-key . ,operator) office-reader-evil--operators)
        (pcase-dolist (`(,key . ,command) motions)
          (let ((command command) (operator operator))
            (evil-define-key* 'normal map (kbd (concat op-key " " key))
                              (lambda () (interactive)
                                (office-reader-evil-operate operator command)))))))))

;;;; Wiring

(with-eval-after-load 'evil
  (evil-set-initial-state 'office-reader-mode 'motion)
  (add-hook 'evil-visual-state-entry-hook #'office-reader-evil--visual-entry)
  (add-hook 'evil-visual-state-exit-hook #'office-reader-evil--visual-exit)
  (add-hook 'office-reader-read-only-hook #'office-reader-evil-sync-state)
  (with-eval-after-load 'office-reader-grid
    (advice-add 'office-reader-grid--begin-edit :after
                (lambda (&rest _) (office-reader-evil--insert-state))
                '((name . office-reader-evil-cell-edit-begin)))
    (advice-add 'office-reader-grid--end-edit :after
                (lambda (&rest _) (office-reader-evil--normal-state))
                '((name . office-reader-evil-cell-edit-end)))))

(provide 'office-reader-evil)
;;; office-reader-evil.el ends here
