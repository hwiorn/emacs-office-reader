;;; office-reader-azw4.el --- Kindle Print Replica books (AZW4)  -*- lexical-binding: t; -*-

;; An AZW4 file is a PDF inside a Kindle (Palm database) container.  The PDF mode shows it:
;; the PDF is extracted to a temporary file, opened, and the file removed again.  The book is
;; read-only; Save As PDF writes the extracted PDF.  A DRM-protected book is refused by name
;; (the module never removes DRM).

;;; Code:

(require 'cl-lib)
(require 'office-reader-core)
(require 'office-reader-pdf)

(declare-function office-reader-pdf-dyn-azw4-extract "office-reader-pdf-dyn")

(defvar-local office-reader-azw4--source nil
  "The AZW4 file this buffer shows, whatever the buffer visits after a Save As.")

(defun office-reader-azw4-file-p (file)
  "Non-nil when FILE names an AZW4 book."
  (let ((case-fold-search t))
    (string-match-p "\\.azw4\\'" file)))

(defun office-reader-azw4--extract (file target)
  "Write the PDF inside the AZW4 book FILE to TARGET."
  (office-reader-require-module 'pdf)
  (condition-case err
      (office-reader-pdf-dyn-azw4-extract (expand-file-name file) (expand-file-name target))
    (rust-error (user-error "%s" (cadr err)))))

(cl-defmethod office-reader-backend-open :around ((format (eql pdf)) file password)
  (if (not (office-reader-azw4-file-p file))
      (cl-call-next-method)
    (let ((pdf (make-temp-file "office-reader-azw4-" nil ".pdf")))
      ;; The buffer that visits the book shows it; a preview opens it without a buffer.
      (when (and buffer-file-name (file-equal-p buffer-file-name file))
        (setq office-reader-azw4--source (file-truename file)))
      (unwind-protect
          (progn (office-reader-azw4--extract file pdf)
                 (cl-call-next-method format pdf password))
        (delete-file pdf)))))

(defun office-reader-azw4--buffer-p ()
  "Non-nil in a buffer showing an AZW4 book."
  (and office-reader-azw4--source t))

(cl-defmethod office-reader-backend-editable-p :around ((_ (eql pdf)) _doc)
  (and (not (office-reader-azw4--buffer-p)) (cl-call-next-method)))

(cl-defmethod office-reader-backend-uneditable-reason ((_ (eql pdf)) _doc)
  (when (office-reader-azw4--buffer-p)
    "AZW4 books are read-only; Save As PDF (C-x C-w, a name ending in .pdf), then open the PDF to edit it"))

(cl-defmethod office-reader-backend-save :around ((_ (eql pdf)) _doc file _save-format)
  (cond ((not (office-reader-azw4--buffer-p)) (cl-call-next-method))
        ((string-match-p "\\.[pP][dD][fF]\\'" file)
         (office-reader-azw4--extract office-reader-azw4--source file))
        (t (user-error "AZW4 books are read-only; use Save As PDF to keep the PDF (a file ending in .pdf)"))))

;;;###autoload
(define-derived-mode office-reader-azw4-mode office-reader-pdf-mode "AZW4"
  "Major mode for Kindle Print Replica books: the PDF inside, read-only.
Everything of `office-reader-pdf-mode' that reads works; Save As PDF writes the PDF out.")

(provide 'office-reader-azw4)
;;; office-reader-azw4.el ends here
