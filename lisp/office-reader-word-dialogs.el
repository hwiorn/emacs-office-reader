;;; office-reader-word-dialogs.el --- Word dialogs that are not a command's own form  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; wordcraft asks the host to open dialogs (`{"open": NAME}') for commands such
;; as Print, Font, Paragraph and Paste Special, which take no parameters
;; themselves.  Here each is a form or prompt that runs the commands that do
;; the work.  A dialog not listed here opens the form of its command's own
;; schema, or is an error when that has no fields.

;;; Code:

(require 'cl-lib)
(require 'office-reader-core)
(require 'office-reader-params)
(require 'office-reader-dialog)
(require 'office-reader-results)

(defconst office-reader-word-dialogs--font-schema
  (office-reader-params-parse
   "{name?: string, eastAsia?: string, size?: pt, bold?: bool, italic?: bool, underline?: bool}")
  "The fields of the Font form.")

(defconst office-reader-word-dialogs--paragraph-schema
  (office-reader-params-parse
   (concat "{align?: left|center|right|justify, before?: pt, after?: pt, left?: pt, right?: pt,"
           " firstLine?: pt, lineSpacing?: number}"))
  "The fields of the Paragraph form.")

(defun office-reader-word-dialogs--run-all (steps)
  "Run the engine commands of STEPS, a list of (ID . PARAMS), skipping empty ones."
  (pcase-dolist (`(,id . ,params) steps)
    (when params (office-reader-execute id params))))

(defun office-reader-word-dialogs--picked (form keys)
  "The entries of the plist FORM whose keys are in KEYS, or nil."
  (cl-loop for key in keys
           when (plist-member form key) append (list key (plist-get form key))))

(defun office-reader-word-dialogs--font-steps (form)
  "The commands the Font FORM runs."
  (append
   (list (cons "format.font" (office-reader-word-dialogs--picked form '(:name :eastAsia))))
   (when (plist-member form :size)
     (list (cons "format.size" (list :size (plist-get form :size)))))
   (cl-loop for (key . id) in '((:bold . "format.bold") (:italic . "format.italic")
                               (:underline . "format.underline"))
            when (plist-member form key)
            collect (cons id (list :value (plist-get form key))))))

(defun office-reader-word-dialogs--paragraph-steps (form)
  "The commands the Paragraph FORM runs."
  (list (cons "para.align" (and (plist-get form :align) (list :value (plist-get form :align))))
        (cons "para.spacing" (office-reader-word-dialogs--picked form '(:before :after)))
        (cons "para.indents" (office-reader-word-dialogs--picked form '(:left :right :firstLine)))
        (cons "para.lineSpacing" (and (plist-get form :lineSpacing)
                                      (list :value (plist-get form :lineSpacing))))))

(defun office-reader-word-dialogs--form (title schema steps)
  "Open a form named TITLE for SCHEMA whose OK runs the commands STEPS gives for it."
  (office-reader-dialog-open
   title schema :source (current-buffer)
   :on-ok (lambda (form) (office-reader-word-dialogs--run-all (funcall steps form)))))

(defun office-reader-word-dialogs--font (&rest _)
  "Open the Font form."
  (office-reader-word-dialogs--form "Font" office-reader-word-dialogs--font-schema
                                    #'office-reader-word-dialogs--font-steps))

(defun office-reader-word-dialogs--paragraph (&rest _)
  "Open the Paragraph form."
  (office-reader-word-dialogs--form "Paragraph" office-reader-word-dialogs--paragraph-schema
                                    #'office-reader-word-dialogs--paragraph-steps))

(defun office-reader-word-dialogs--print (&rest _)
  "Print the document to a PDF file and offer to open it."
  (let ((file (expand-file-name
               (read-file-name "Print to PDF file: " nil nil nil
                               (and buffer-file-name
                                    (concat (file-name-base buffer-file-name) ".pdf"))))))
    (office-reader-execute "file.printPdf" (list :path file))
    (message "Wrote %s" file)
    (when (y-or-n-p (format "Open %s? " (file-name-nondirectory file)))
      (find-file file))))

(defun office-reader-word-dialogs--paste-special (&rest _)
  "Ask how to paste the clipboard and paste it."
  (office-reader-execute
   "edit.pasteSpecial"
   (list :as (completing-read "Paste as: " '("formatted" "text" "html" "rtf" "picture") nil t))))

(defun office-reader-word-dialogs--add-font (&rest _)
  "Add a font file to the document's fonts."
  (office-reader-execute "font.add"
                         (list :path (expand-file-name (read-file-name "Font file: ")))))

(dolist (entry '(("font" . office-reader-word-dialogs--font)
                 ("paragraph" . office-reader-word-dialogs--paragraph)
                 ("print" . office-reader-word-dialogs--print)
                 ("pasteSpecial" . office-reader-word-dialogs--paste-special)
                 ("loadSystemFonts" . office-reader-word-dialogs--add-font)))
  (setf (alist-get (car entry) office-reader-dialog-kinds nil nil #'equal) (cdr entry)))

(provide 'office-reader-word-dialogs)
;;; office-reader-word-dialogs.el ends here
