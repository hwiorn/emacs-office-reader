;;; office-reader-dialog.el --- Parameter forms (widget.el)  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A dialog is a widget.el form in a side window, generated from the
;; parameter schema of `office-reader-params': one labelled field per
;; parameter, OK and Cancel buttons, and, when the caller can apply and
;; undo the command, a live preview: every change applies the command with
;; the current values (taking the previous preview back first), Cancel
;; takes the last one back, OK commits the final values.
;;
;; Commands that engines treat as dialogs and commands with several
;; parameters share this one form; `office-reader-dialog-open' is the
;; entry point.  Fields hold their values as the engines take them:
;; `office-reader-dialog-params' returns the plist `office-reader-params'
;; builds.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'widget)
(require 'wid-edit)
(require 'office-reader-params)

(defgroup office-reader-dialog nil "Parameter forms of Office Reader."
  :group 'office-reader :prefix "office-reader-dialog-")

(defcustom office-reader-dialog-preview-delay 0.3
  "Seconds a form waits after a change before it previews the command."
  :type 'number :group 'office-reader-dialog)

(defcustom office-reader-dialog-window-parameters
  '((side . right) (slot . 0) (window-width . 52))
  "Alist `display-buffer-in-side-window' uses to show a form."
  :type 'sexp :group 'office-reader-dialog)

(defvar-local office-reader-dialog--schema nil "Schema the form was built from.")
(defvar-local office-reader-dialog--widgets nil "Alist of (FIELD . WIDGET).")
(defvar-local office-reader-dialog--on-ok nil "Function called with the params on OK.")
(defvar-local office-reader-dialog--preview nil "Plist (:apply FN :undo FN) or nil.")
(defvar-local office-reader-dialog--previewed nil "Non-nil while a preview is applied.")
(defvar-local office-reader-dialog--timer nil "Idle timer of the pending preview.")
(defvar-local office-reader-dialog--source nil "Buffer the form acts on.")
(defvar-local office-reader-dialog--message-marker nil "Where errors are shown.")

(defvar-keymap office-reader-dialog-mode-map
  :doc "Keys of Office Reader parameter forms."
  :parent widget-keymap
  "C-c C-c" #'office-reader-dialog-ok
  "C-c C-k" #'office-reader-dialog-cancel)

(define-derived-mode office-reader-dialog-mode nil "Office-Dialog"
  "Major mode of Office Reader parameter forms.
\\[office-reader-dialog-ok] applies, \\[office-reader-dialog-cancel] cancels,
\\[widget-forward] moves between fields."
  (setq-local truncate-lines nil))

;;;; Values

(defun office-reader-dialog--initial-text (field default)
  "The text FIELD shows for the value DEFAULT."
  (cond ((null default) "")
        ((eq default :null) "")
        ((eq default :false) "false")
        ((eq default t) "true")
        ((stringp default) default)
        ((numberp default) (number-to-string default))
        (t (json-serialize default))))

(defun office-reader-dialog--widget-text (field widget)
  "The text WIDGET of FIELD holds (a trimmed string)."
  (let ((value (widget-value widget)))
    (string-trim (cond ((eq (plist-get field :type) 'bool)
                        (cond ((stringp value) value) (value "true") (t "false")))
                       ((stringp value) value)
                       (t (format "%s" value))))))

(defun office-reader-dialog--field-value (field widget)
  "The engine value of FIELD in WIDGET, or `:unset' when it is empty and optional."
  (let ((text (office-reader-dialog--widget-text field widget)))
    (cond ((and (string-empty-p text) (not (plist-get field :nullable)))
           (if (plist-get field :required)
               (user-error "%s is required" (plist-get field :name))
             :unset))
          ((and (string-empty-p text) (not (plist-get field :required))) :unset)
          (t (office-reader-params-coerce field text)))))

(defun office-reader-dialog-params (&optional buffer)
  "The parameter plist the form in BUFFER currently holds.
Signals a `user-error' when a required field is empty or a value is invalid."
  (with-current-buffer (or buffer (current-buffer))
    (let (params)
      (dolist (entry office-reader-dialog--widgets)
        (let* ((field (car entry))
               (value (office-reader-dialog--field-value field (cdr entry))))
          (unless (eq value :unset)
            (setq params (plist-put params (office-reader-params-key (plist-get field :name))
                                    value)))))
      (dolist (group (plist-get office-reader-dialog--schema :one-of))
        (unless (cl-some (lambda (name) (plist-member params (office-reader-params-key name)))
                         group)
          (user-error "Give one of: %s" (string-join group ", "))))
      params)))

;;;; Building

(defun office-reader-dialog--show-message (text)
  "Show TEXT on the error line of the current form."
  (when office-reader-dialog--message-marker
    (save-excursion
      (let ((inhibit-read-only t))
        (goto-char office-reader-dialog--message-marker)
        (delete-region (point) (line-end-position))
        (insert (propertize (or text "") 'face 'error))))))

(defun office-reader-dialog--changed (&rest _)
  "A field changed: schedule the preview."
  (when (and office-reader-dialog--preview (not (timerp office-reader-dialog--timer)))
    (let ((buffer (current-buffer)))
      (setq office-reader-dialog--timer
            (run-with-timer office-reader-dialog-preview-delay nil
                            (lambda ()
                              (when (buffer-live-p buffer)
                                (with-current-buffer buffer
                                  (setq office-reader-dialog--timer nil)
                                  (office-reader-dialog-preview)))))))))

(defun office-reader-dialog--take-back-preview ()
  "Undo the applied preview, if there is one."
  (when office-reader-dialog--previewed
    (setq office-reader-dialog--previewed nil)
    (let ((undo (plist-get office-reader-dialog--preview :undo)))
      (with-current-buffer office-reader-dialog--source (funcall undo)))))

(defun office-reader-dialog-preview ()
  "Apply the command with the current values, taking the previous preview back."
  (interactive)
  (when office-reader-dialog--preview
    (when (timerp office-reader-dialog--timer)
      (cancel-timer office-reader-dialog--timer)
      (setq office-reader-dialog--timer nil))
    (condition-case err
        (let ((params (office-reader-dialog-params)))
          (office-reader-dialog--take-back-preview)
          (let ((apply-fn (plist-get office-reader-dialog--preview :apply)))
            (with-current-buffer office-reader-dialog--source (funcall apply-fn params)))
          (setq office-reader-dialog--previewed t)
          (office-reader-dialog--show-message nil))
      ((user-error error)
       (office-reader-dialog--show-message (error-message-string err))))))

;;;; Touch

(defvar office-reader-touch-mode)

(defun office-reader-dialog--touch-p ()
  "Non-nil while touch mode asks for forms a finger can operate."
  (bound-and-true-p office-reader-touch-mode))

(defun office-reader-dialog--push-button (label notify)
  "Insert a push button LABEL that calls NOTIFY; large in touch mode."
  (apply #'widget-create 'push-button :notify notify
         (append (and (office-reader-dialog--touch-p)
                      '(:button-face office-reader-touch-button :format "%[ %t %]"))
                 (list label))))

(defun office-reader-dialog--step (widget delta)
  "Add DELTA to the number WIDGET holds, as typing it would."
  (let* ((text (string-trim (widget-value widget)))
         (value (+ (if (string-empty-p text) 0 (string-to-number text)) delta)))
    (widget-value-set widget (number-to-string
                              (if (and (floatp value) (= value (fround value))) (round value) value)))
    (office-reader-dialog--changed)))

(defun office-reader-dialog--insert-steppers (widget)
  "Insert the buttons that lower and raise the number in WIDGET."
  (widget-insert " ")
  (office-reader-dialog--push-button
   "−" (lambda (&rest _) (office-reader-dialog--step widget -1)))
  (widget-insert " ")
  (office-reader-dialog--push-button
   "＋" (lambda (&rest _) (office-reader-dialog--step widget 1))))

(defun office-reader-dialog--create-field (field default)
  "Insert the labelled widget for FIELD seeded with DEFAULT; return the widget."
  (let* ((name (plist-get field :name))
         (type (plist-get field :type))
         (required (plist-get field :required))
         (text (let ((text (office-reader-dialog--initial-text field default)))
                 (if (and (string-empty-p text) required (eq type 'enum))
                     (car (plist-get field :choices))
                   text)))
         (notify #'office-reader-dialog--changed))
    (widget-insert (format "%-20s" (concat name (if required " *" ""))))
    (prog1
        (cond
         ((and (eq type 'bool) required)
          (widget-create 'checkbox :notify notify (equal text "true")))
         ((memq type '(bool enum))
          (let ((choices (if (eq type 'bool) '("true" "false") (plist-get field :choices)))
                (items (lambda (choices)
                         (append (unless required '((item :tag "(unset)" :value "")))
                                 (mapcar (lambda (c) `(item :tag ,c :value ,c)) choices)))))
            (if (office-reader-dialog--touch-p)
                (progn
                  (widget-insert "\n")
                  (apply #'widget-create 'radio-button-choice :value text :notify notify
                         :button-face 'office-reader-touch-button
                         (funcall items choices)))
              (apply #'widget-create 'menu-choice :tag "" :value text :notify notify
                     :format "%[%t%] %v"
                     (funcall items choices)))))
         (t (let ((widget (widget-create 'editable-field :size 28 :notify notify text)))
              (when (and (memq type '(number int)) (office-reader-dialog--touch-p))
                (office-reader-dialog--insert-steppers widget))
              widget)))
      (widget-insert (pcase type
                       ('array "  (comma separated)")
                       ('json "  (JSON)")
                       ((or 'number 'int) "  (number)")
                       (_ ""))
                     "\n"))))

(defun office-reader-dialog--build (title schema defaults)
  "Insert the form for SCHEMA titled TITLE in the current buffer."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (remove-overlays)
    (widget-insert (propertize title 'face 'bold) "\n\n")
    (setq office-reader-dialog--message-marker (point-marker))
    (widget-insert "\n")
    (setq office-reader-dialog--widgets
          (mapcar (lambda (field)
                    (cons field (office-reader-dialog--create-field
                                 field (plist-get defaults
                                                  (office-reader-params-key
                                                   (plist-get field :name))))))
                  (plist-get schema :fields)))
    (when-let* ((note (plist-get schema :note)))
      (widget-insert "\n" (propertize (truncate-string-to-width note 300 nil nil "…")
                                      'face 'shadow)
                     "\n"))
    (dolist (group (plist-get schema :one-of))
      (widget-insert (propertize (format "Give one of: %s\n" (string-join group ", "))
                                 'face 'shadow)))
    (widget-insert "\n")
    (office-reader-dialog--push-button "OK" (lambda (&rest _) (office-reader-dialog-ok)))
    (widget-insert " ")
    (office-reader-dialog--push-button "Cancel" (lambda (&rest _) (office-reader-dialog-cancel)))
    (widget-insert "\n")
    (use-local-map office-reader-dialog-mode-map)
    (widget-setup)
    (goto-char (point-min))
    (ignore-errors (widget-forward 1))))

;;;; Entry points

(cl-defun office-reader-dialog-open (title schema &key defaults on-ok preview source)
  "Open a form titled TITLE for SCHEMA and return its buffer.
DEFAULTS is a plist seeding the fields; ON-OK is called with the parameter
plist in SOURCE (default the current buffer) when OK is chosen.  PREVIEW is a
plist (:apply FUNCTION :undo FUNCTION): FUNCTION :apply takes the params and
runs the command, :undo takes one run back; both run in SOURCE."
  (let ((buffer (get-buffer-create (format "*Office Reader: %s*" title)))
        (source (or source (current-buffer))))
    (with-current-buffer buffer
      (office-reader-dialog-mode)
      (setq office-reader-dialog--schema schema
            office-reader-dialog--on-ok on-ok
            office-reader-dialog--preview preview
            office-reader-dialog--previewed nil
            office-reader-dialog--source source)
      (office-reader-dialog--build title schema defaults))
    (save-current-buffer
      (select-window (display-buffer-in-side-window
                      buffer (append '((window-parameters (no-delete-other-windows . t)))
                                     office-reader-dialog-window-parameters))))
    buffer))

(defun office-reader-dialog--close ()
  "Kill the form and give the window back to the document."
  (let ((buffer (current-buffer)) (source office-reader-dialog--source))
    (when (timerp office-reader-dialog--timer)
      (cancel-timer office-reader-dialog--timer))
    (when-let* ((window (get-buffer-window buffer t)))
      (ignore-errors (delete-window window)))
    (kill-buffer buffer)
    (when-let* ((window (and (buffer-live-p source) (get-buffer-window source t))))
      (select-window window))))

(defun office-reader-dialog-ok (&optional buffer)
  "Apply the form in BUFFER (default the current one) and close it.
A missing or invalid value stays on the form's error line."
  (interactive)
  (with-current-buffer (or buffer (current-buffer))
    (let ((params (condition-case err
                      (office-reader-dialog-params)
                    (user-error (office-reader-dialog--show-message (cadr err))
                                (user-error "%s" (cadr err)))))
          (on-ok office-reader-dialog--on-ok)
          (source office-reader-dialog--source))
      (office-reader-dialog--take-back-preview)
      (office-reader-dialog--close)
      (when (buffer-live-p source)
        (with-current-buffer source (funcall on-ok params))))))

(defun office-reader-dialog-cancel (&optional buffer)
  "Close the form in BUFFER (default the current one), taking any preview back."
  (interactive)
  (with-current-buffer (or buffer (current-buffer))
    (office-reader-dialog--take-back-preview)
    (office-reader-dialog--close)))

(defun office-reader-dialog-set (buffer name value)
  "Put VALUE, as text, into the field NAME of the form in BUFFER.
This is what typing into the field does, including the preview it triggers."
  (with-current-buffer buffer
    (let ((entry (cl-find name office-reader-dialog--widgets
                          :key (lambda (e) (plist-get (car e) :name)) :test #'equal)))
      (unless entry (user-error "No field %s in this form" name))
      (let ((field (car entry)) (widget (cdr entry)))
        (widget-value-set
         widget (if (and (eq (plist-get field :type) 'bool) (plist-get field :required))
                    (equal value "true")
                  value))
        (office-reader-dialog--changed)))))

(provide 'office-reader-dialog)
;;; office-reader-dialog.el ends here
