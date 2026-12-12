;;; office-reader-props.el --- Properties pane of the HWP, PDF and EPUB workspaces  -*- lexical-binding: t; -*-

;; A right side window that lists the properties of the object at the caret
;; or selection and edits them through engine commands.  Word, the grid and
;; the deck have their own panes; this one serves the formats whose values
;; come from different engines.  A format registers a field function and a
;; cheap signature function (`office-reader-props-register'); the pane
;; rebuilds only when the signature changes, a short idle time after the
;; selection moves.
;;
;; A field is a list (SECTION ID LABEL VALUE EDITOR): EDITOR is a function of
;; no arguments run in the document buffer, which applies the change through
;; an engine command (so it is one undo step), or nil for a read-only value.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'office-reader-core)

(defgroup office-reader-props nil
  "Properties pane of the HWP, PDF and EPUB workspaces."
  :group 'office-reader)

(defcustom office-reader-props-side 'right
  "Side of the frame that holds the properties pane."
  :type '(choice (const right) (const left)) :group 'office-reader-props)

(defcustom office-reader-props-width 46
  "Width of the properties pane in columns."
  :type 'natnum :group 'office-reader-props)

(defcustom office-reader-props-delay 0.2
  "Idle seconds after a command before the pane follows the selection."
  :type 'number :group 'office-reader-props)

(defvar office-reader-props--formats nil
  "Alist of FORMAT to the plist (:fields FN :signature FN).")

(defvar-local office-reader-props--source nil "Document buffer of a pane.")
(defvar-local office-reader-props--format nil "Format symbol of a pane.")
(defvar-local office-reader-props--signature :none "Signature the pane last showed.")
(defvar-local office-reader-props--editors nil "Alist of row id to editor function.")
(defvar-local office-reader-props--pane nil "Pane buffer of a document buffer.")
(defvar-local office-reader-props--timer nil "Idle timer that refreshes the pane.")

(defun office-reader-props-register (format fields signature)
  "Register FIELDS and SIGNATURE, functions run in a FORMAT document buffer.
FIELDS returns the list of fields; SIGNATURE returns a value that changes
whenever the selection or the document does."
  (setf (alist-get format office-reader-props--formats)
        (list :fields fields :signature signature)))

(defun office-reader-props--hook (format key)
  "Function KEY registered for FORMAT."
  (or (plist-get (alist-get format office-reader-props--formats) key)
      (error "No properties pane is registered for %s" format)))

;;;; Value text and prompts

(defun office-reader-props-value-string (value)
  "Text of field VALUE."
  (cond ((eq value t) "yes")
        ((null value) "")
        ((eq value :no) "no")
        ((floatp value) (format "%g" value))
        ((listp value) (mapconcat #'office-reader-props-value-string value ", "))
        (t (format "%s" value))))

(defun office-reader-props-field (section id label value &optional editor)
  "A field of SECTION named ID, shown as LABEL with VALUE; EDITOR changes it."
  (list section id label value editor))

(defun office-reader-props-prompt (label current &optional kind choices)
  "Ask for the new value of LABEL, showing CURRENT.
KIND is `number', `choice' (from CHOICES) or nil for text."
  (let ((shown (office-reader-props-value-string current)))
    (pcase kind
      ('number (read-number (format "%s: " label) (if (numberp current) current 0)))
      ('choice (completing-read (format "%s (%s): " label shown) choices nil t))
      (_ (read-string (format "%s: " label) shown)))))

;;;; The pane

(defvar-keymap office-reader-props-mode-map
  :doc "Keymap of the properties pane."
  :parent tabulated-list-mode-map
  "RET" #'office-reader-props-edit
  "e" #'office-reader-props-edit
  "g" #'office-reader-props-refresh
  "q" #'quit-window)

(define-derived-mode office-reader-props-mode tabulated-list-mode "Properties"
  "Properties of the object at the caret of an office document."
  (setq tabulated-list-padding 1
        tabulated-list-format [("Property" 24 nil) ("Value" 0 nil)])
  (tabulated-list-init-header))

(defun office-reader-props--entries (fields)
  "Tabulated entries of FIELDS, with a header row per section."
  (let (entries section)
    (dolist (field fields)
      (unless (equal section (car field))
        (setq section (car field))
        (push (list (concat "section:" section)
                    (vector (propertize section 'face 'bold) ""))
              entries))
      (push (list (nth 1 field)
                  (vector (concat "  " (nth 2 field))
                          (office-reader-props-value-string (nth 3 field))))
            entries))
    (nreverse entries)))

(defun office-reader-props-refresh (&optional force)
  "Rebuild the pane when the selection or document changed, or when FORCE."
  (interactive "P")
  (let ((pane (current-buffer)))
    (with-current-buffer (or (and (derived-mode-p 'office-reader-props-mode)
                                  office-reader-props--source)
                             (current-buffer))
      (when (and office-reader--doc (buffer-live-p pane)
                 (not (eq pane (current-buffer))))
        (let ((signature (funcall (office-reader-props--hook office-reader-format :signature))))
          (when (or force (not (equal signature (buffer-local-value 'office-reader-props--signature pane))))
            (let* ((fields (funcall (office-reader-props--hook office-reader-format :fields)))
                   (editors (cl-loop for f in fields
                                     when (nth 4 f) collect (cons (nth 1 f) (nth 4 f))))
                   (entries (office-reader-props--entries fields)))
              (with-current-buffer pane
                (let ((line (line-number-at-pos)))
                  (setq office-reader-props--signature signature
                        office-reader-props--editors editors
                        tabulated-list-entries entries)
                  (tabulated-list-print t)
                  (goto-char (point-min))
                  (forward-line (1- line)))))))))))

(defun office-reader-props--run-timer (source)
  "Refresh the live pane of SOURCE."
  (when (buffer-live-p source)
    (with-current-buffer source
      (setq office-reader-props--timer nil)
      (if (buffer-live-p office-reader-props--pane)
          (with-current-buffer office-reader-props--pane
            (condition-case err
                (office-reader-props-refresh)
              (error (setq tabulated-list-entries
                           (list (list "error" (vector "Error" (error-message-string err))))
                           office-reader-props--signature :none)
                     (tabulated-list-print t))))
        (remove-hook 'post-command-hook #'office-reader-props--schedule t)))))

(defun office-reader-props--schedule ()
  "Schedule a refresh of the properties pane after the selection moved."
  (when (and (buffer-live-p office-reader-props--pane)
             (not (timerp office-reader-props--timer)))
    (setq office-reader-props--timer
          (run-with-idle-timer office-reader-props-delay nil
                               #'office-reader-props--run-timer (current-buffer)))))

(defun office-reader-props--showing-p ()
  "Window showing the pane of the current document buffer, or nil."
  (and (buffer-live-p office-reader-props--pane)
       (get-buffer-window office-reader-props--pane t)))

(defun office-reader-props-open ()
  "Show the properties pane of the current document and return it."
  (office-reader--require-doc)
  (let* ((source (current-buffer))
         (format office-reader-format)
         (pane (if (buffer-live-p office-reader-props--pane)
                   office-reader-props--pane
                 (generate-new-buffer (format "*Properties: %s*" (buffer-name source))))))
    (office-reader-props--hook format :fields)
    (with-current-buffer pane
      (unless (derived-mode-p 'office-reader-props-mode)
        (office-reader-props-mode))
      (setq office-reader-props--source source
            office-reader-props--format format))
    (setq office-reader-props--pane pane)
    (add-hook 'post-command-hook #'office-reader-props--schedule nil t)
    (add-hook 'kill-buffer-hook #'office-reader-props--close nil t)
    (with-current-buffer pane
      (office-reader-props-refresh t))
    (display-buffer-in-side-window
     pane `((side . ,office-reader-props-side) (slot . 1)
            (window-width . ,office-reader-props-width)
            (preserve-size . (t . nil))))
    pane))

(defun office-reader-props--close ()
  "Kill the pane of the buffer being killed."
  (when (buffer-live-p office-reader-props--pane)
    (when-let* ((window (get-buffer-window office-reader-props--pane t)))
      (delete-window window))
    (kill-buffer office-reader-props--pane)))

(defun office-reader-props-toggle ()
  "Show the properties pane of the current document, or hide it when shown."
  (if-let* ((window (office-reader-props--showing-p)))
      (progn (delete-window window)
             (kill-buffer office-reader-props--pane)
             (setq office-reader-props--pane nil))
    (office-reader-props-open)))

(defun office-reader-props-edit ()
  "Change the property on the current row through its engine command."
  (interactive)
  (let* ((id (tabulated-list-get-id))
         (editor (cdr (assoc id office-reader-props--editors))))
    (unless (functionp editor)
      (user-error "This property cannot be changed here"))
    (with-current-buffer office-reader-props--source
      (office-reader--require-editing)
      (funcall editor))
    (office-reader-props-refresh t)))

(provide 'office-reader-props)
;;; office-reader-props.el ends here
