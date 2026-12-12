;;; office-reader-grid-dialogs.el --- Grid dialogs and result handlers  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The dialogs gridcraft asks the host to open (`UiRequest::Dialog') that
;; need more than the form of the command's own parameter schema: Format
;; Cells (a style patch), Sort (a key list), the file dialogs and the sheet
;; chooser.  Every other grid dialog opens the form of its command's schema.
;; Also the cell the engine asks to edit and the jump from a spelling issue
;; to its cell.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-params)
(require 'office-reader-results)
(require 'office-reader-grid-render)

(declare-function office-reader-grid-formula-catalog "office-reader-grid-formula")
(declare-function office-reader-grid-formula--entry "office-reader-grid-formula")
(declare-function office-reader-grid-active-ref "office-reader-grid")
(declare-function office-reader-grid--begin-edit "office-reader-grid")
(declare-function office-reader-grid-cell-input "office-reader-grid")
(declare-function office-reader-grid-editing-p "office-reader-grid")
(declare-function office-reader-grid-formula-buffer "office-reader-grid")

;;;; Format Cells

(defconst office-reader-grid-dialogs--format-cells-schema
  (office-reader-params-parse
   (concat "{numFmt?: string, fontName?: string, size?: pt, bold?: bool, italic?: bool,"
           " strike?: bool, underline?: None|Single|Double, fontColor?: string,"
           " fill?: string, h?: General|Left|Center|Right|Fill|Justify|CenterAcross|Distributed,"
           " v?: Top|Center|Bottom|Justify|Distributed, wrap?: bool, shrink?: bool}"
           " (colors as RRGGBB)"))
  "The fields of the Format Cells form.")

(defun office-reader-grid-dialogs--color (hex)
  "The engine colour for the RRGGBB string HEX."
  (unless (string-match-p (rx bos (? ?#) (= 6 xdigit) eos) hex)
    (user-error "A colour is six hex digits, such as 1A73E8: %s" hex))
  (list :Rgb (string-to-number (string-trim-left hex "#") 16)))

(defun office-reader-grid-dialogs--style-patch (form)
  "The `home.formatCells' params for the Format Cells FORM plist."
  (let ((parts nil))
    (pcase-dolist (`(,key ,part ,name)
                   '((:fontName :font :name) (:size :font :size) (:bold :font :bold)
                     (:italic :font :italic) (:strike :font :strike)
                     (:underline :font :underline) (:h :align :h) (:v :align :v)
                     (:wrap :align :wrap) (:shrink :align :shrink)))
      (when (plist-member form key)
        (setf (plist-get (alist-get part parts) name) (plist-get form key))))
    (when (plist-get form :fontColor)
      (setf (plist-get (alist-get :font parts) :color)
            (office-reader-grid-dialogs--color (plist-get form :fontColor))))
    (let ((style (cl-loop for (part . values) in (nreverse parts)
                          append (list part values))))
      (when (plist-get form :fill)
        (setq style (plist-put style :fill
                               (list :pattern "Solid"
                                     :fg (office-reader-grid-dialogs--color
                                          (plist-get form :fill))))))
      (when (plist-get form :numFmt)
        (setq style (plist-put style :num_fmt (plist-get form :numFmt))))
      (list :style style))))

(defun office-reader-grid-dialogs--current-style ()
  "The form defaults for the active cell's style."
  (let* ((style (plist-get (office-reader-backend-execute
                            'grid office-reader--doc "cell.get"
                            (list :cell (office-reader-grid-active-ref)))
                           :style))
         (font (plist-get style :font))
         (align (plist-get style :align)))
    (list :numFmt (plist-get style :num_fmt)
          :fontName (plist-get font :name) :size (plist-get font :size)
          :bold (and (not (eq (plist-get font :bold) :false)) (plist-get font :bold))
          :italic (and (not (eq (plist-get font :italic) :false)) (plist-get font :italic))
          :strike (and (not (eq (plist-get font :strike) :false)) (plist-get font :strike))
          :underline (plist-get font :underline)
          :h (plist-get align :h) :v (plist-get align :v)
          :wrap (and (not (eq (plist-get align :wrap) :false)) (plist-get align :wrap))
          :shrink (and (not (eq (plist-get align :shrink) :false)) (plist-get align :shrink)))))

(defun office-reader-grid-dialogs--format-cells (format id params _request _result)
  "Open the Format Cells form for the selected cells."
  (office-reader-results-open-form
   format id params "Format Cells" office-reader-grid-dialogs--format-cells-schema
   (office-reader-grid-dialogs--current-style)
   #'office-reader-grid-dialogs--style-patch))

;;;; Sort

(defconst office-reader-grid-dialogs--sort-schema
  (office-reader-params-parse "{column: string, order?: asc|desc, header?: bool}")
  "The fields of the Sort form: one sort level.")

(defun office-reader-grid-dialogs--sort-params (form)
  "The `data.sort' params for the Sort FORM plist."
  (append (list :keys (vector (list :column (plist-get form :column)
                                    :order (or (plist-get form :order) "asc"))))
          (and (plist-member form :header) (list :header (plist-get form :header)))))

(defun office-reader-grid-dialogs--sort (format id params request _result)
  "Open the Sort form for the range REQUEST names."
  (let ((range (plist-get (plist-get request :params) :range))
        (header (plist-get (plist-get request :params) :header)))
    (office-reader-results-open-form
     format id (append params (and range (list :range range)))
     (format "Sort %s" (or range "")) office-reader-grid-dialogs--sort-schema
     (list :header header :order "asc")
     #'office-reader-grid-dialogs--sort-params)))

;;;; Files, sheets and options

(defun office-reader-grid-dialogs--open (_format id params _request _result)
  "Ask for the file the command ID needs and run it with that path."
  (office-reader-execute id (append params (list :path (expand-file-name
                                                         (read-file-name "File: "))))))

(defun office-reader-grid-dialogs--save-as (_format _id _params _request _result)
  "Save the workbook under a new name."
  (call-interactively #'office-reader-write-file))

(defun office-reader-grid-dialogs--save-changes (_format _id _params request _result)
  "Offer to save the workbook, as the engine asks before closing it."
  (when (y-or-n-p (format "Save changes to %s? "
                          (or (plist-get (plist-get request :params) :title) (buffer-name))))
    (office-reader-save)))

(defun office-reader-grid-dialogs--insert-picture (_format id params request _result)
  "Ask for the picture file and run command ID with its path."
  (office-reader-execute
   id (append params
              (list :path (expand-file-name (read-file-name "Picture: ")))
              (and (plist-get (plist-get request :params) :placement)
                   (list :placement (plist-get (plist-get request :params) :placement))))))

(defun office-reader-grid-dialogs--unhide-sheet (_format id params request _result)
  "Ask which hidden sheet to show and run command ID for it."
  (let ((sheets (append (plist-get (plist-get request :params) :sheets) nil)))
    (unless sheets (user-error "No hidden sheets"))
    (office-reader-execute
     id (append params (list :sheet (completing-read "Unhide sheet: " sheets nil t))))))

(defun office-reader-grid-dialogs--insert-function (_format _id _params _request _result)
  "Choose a function by name, category or signature and start a formula with it."
  (let* ((catalog (office-reader-grid-formula-catalog))
         (table (lambda (string pred action)
                  (if (eq action 'metadata)
                      `(metadata
                        (annotation-function
                         . ,(lambda (name)
                              (when-let* ((f (office-reader-grid-formula--entry name)))
                                (format "  %s — %s" (plist-get f :signature)
                                        (plist-get f :category)))))
                        (category . office-reader-grid-function))
                    (complete-with-action action
                                          (mapcar (lambda (f) (plist-get f :name)) catalog)
                                          string pred))))
         (name (completing-read "Insert function: " table nil t)))
    (office-reader-grid-dialogs--insert-name (concat name "("))))

(defun office-reader-grid-dialogs--options (_format _id _params _request result)
  "Show the workbook options RESULT."
  (office-reader-results-describe "Options" result))

(setf (alist-get "formatCells" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--format-cells
      (alist-get "sort" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--sort
      (alist-get "open" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--open
      (alist-get "saveAs" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--save-as
      (alist-get "saveChanges" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--save-changes
      (alist-get "insertPicture" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--insert-picture
      (alist-get "unhideSheet" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--unhide-sheet
      (alist-get "insertFunction" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--insert-function
      (alist-get "options" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-grid-dialogs--options)

;;;; Cell edit and issue jump

(defun office-reader-grid-dialogs--edit-cell (text)
  "Start editing the active cell with TEXT."
  (office-reader-grid--begin-edit
   (or text (office-reader-grid-cell-input (office-reader-grid-active-ref)))
   'edit))

(defun office-reader-grid-dialogs--insert-name (name)
  "Put NAME into the cell being edited, or start a formula with it."
  (if (office-reader-grid-editing-p)
      (with-current-buffer (office-reader-grid-formula-buffer) (insert name))
    (office-reader-grid--begin-edit (concat "=" name) 'edit)))

(defun office-reader-grid-dialogs--jump (issue)
  "Select the cell of the spelling ISSUE."
  (office-reader-execute "selection.set" (list :range (plist-get issue :cell))))

(setf (alist-get 'grid office-reader-results-issue-jumpers) #'office-reader-grid-dialogs--jump)
(setq office-reader-results-edit-cell-function #'office-reader-grid-dialogs--edit-cell
      office-reader-results-insert-name-function #'office-reader-grid-dialogs--insert-name)

(provide 'office-reader-grid-dialogs)
;;; office-reader-grid-dialogs.el ends here
