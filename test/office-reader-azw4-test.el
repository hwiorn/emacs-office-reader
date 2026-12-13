;;; office-reader-azw4-test.el --- Kindle Print Replica (AZW4) books  -*- lexical-binding: t; -*-

;; test/fixtures/azw4/four-pages.azw4 is a synthetic print replica (no free real one exists; see
;; its SOURCES.md) around test/fixtures/pdf/four-pages.pdf.  Tests skip when the PDF module is
;; not built unless OFFICE_READER_REQUIRE_MODULES lists `pdf'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-preview)
(require 'office-reader-verify-util)

(defun ora4--copy (&optional name)
  "A copy of the fixture book (named NAME) in a fresh directory."
  (let* ((dir (make-temp-file "ora4" t))
         (dest (expand-file-name (or name "four-pages.azw4") dir)))
    (copy-file (expand-file-name "azw4/four-pages.azw4" orv-fixtures) dest)
    dest))

(defun ora4--bytes (file)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (buffer-string)))

(defmacro ora4--with (&rest body)
  "Visit a copy of the fixture book; FILE names it."
  (declare (indent 0))
  `(progn
     (orv-require 'pdf)
     (let ((file (ora4--copy)))
       (orv-with-save-place
         (orv-visiting file ,@body)))))

(ert-deftest ora4-extension-opens-the-azw4-mode-and-is-registered ()
  (should (eq (assoc-default "x.azw4" auto-mode-alist #'string-match-p) 'office-reader-azw4-mode))
  (should (eq (assoc-default "X.AZW4" auto-mode-alist #'string-match-p) 'office-reader-azw4-mode))
  (should (eq (plist-get (alist-get 'azw4 office-reader-formats) :backend) 'pdf))
  (should (eq (office-reader-preview-format-of "/tmp/book.azw4") 'azw4)))

(ert-deftest ora4-opens-as-the-pdf-inside-with-all-pages ()
  (ora4--with
    (should (derived-mode-p 'office-reader-azw4-mode 'office-reader-pdf-mode))
    (should (= 4 (office-reader-page-count)))
    (should buffer-read-only)
    (should (string-match-p "page 1 of 4" (office-reader-backend-text 'pdf office-reader--doc)))
    (office-reader-goto-page 3)
    (should (= 2 (office-reader-current-page)))))

(ert-deftest ora4-the-temporary-pdf-is-removed ()
  (orv-require 'pdf)
  (let ((before (directory-files temporary-file-directory nil "\\`office-reader-azw4-")))
    (office-reader-backend-open 'pdf (ora4--copy) nil)
    (should (equal before (directory-files temporary-file-directory nil "\\`office-reader-azw4-")))))

(ert-deftest ora4-cannot-be-edited-or-saved-in-place ()
  (ora4--with
    (should-not (office-reader-backend-editable-p 'pdf office-reader--doc))
    (let ((shown nil) (before (ora4--bytes file)))
      (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (push (apply #'format fmt args) shown))))
        (office-reader-toggle-read-only))
      (should buffer-read-only)
      (should (cl-some (lambda (m) (string-match-p "AZW4 books are read-only.*Save As PDF" m)) shown))
      (let ((err (should-error (office-reader-save) :type 'user-error)))
        (should (string-match-p "Save As PDF" (cadr err))))
      (should (equal before (ora4--bytes file))))))

(ert-deftest ora4-save-as-pdf-writes-the-pdf-that-was-inside ()
  (ora4--with
    (let ((out (expand-file-name "copy.pdf" (file-name-directory file))))
      (office-reader-write-file out)
      (should (file-exists-p out))
      (should (equal (ora4--bytes out)
                     (ora4--bytes (expand-file-name "pdf/four-pages.pdf" orv-fixtures))))
      (should (equal (ora4--bytes file) (ora4--bytes (expand-file-name "azw4/four-pages.azw4" orv-fixtures)))))))

(ert-deftest ora4-save-as-another-extension-is-refused ()
  (ora4--with
    (let ((out (expand-file-name "copy.txt" (file-name-directory file))))
      (should-error (office-reader-write-file out) :type 'user-error)
      (should-not (file-exists-p out))
      (should (equal (file-truename file) (file-truename buffer-file-name))))))

(ert-deftest ora4-save-as-pdf-is-in-the-registry-for-the-pdf-engine ()
  (should (eq 'pdf (office-reader-preview-engine-of "/tmp/book.azw4")))
  (should (memq (office-reader-save-format-get 'pdf-save) (office-reader-save-formats-for 'pdf)))
  (should (office-reader-save-format-visits (office-reader-save-format-get 'pdf-save))))

(ert-deftest ora4-the-save-as-menu-entry-writes-the-pdf-unchanged ()
  "The registry entry the Save As prompt offers writes the extracted PDF byte for byte."
  (ora4--with
    (let ((out (expand-file-name "entry.pdf" (file-name-directory file))))
      (office-reader-formats-save 'pdf-save out)
      (should (equal (ora4--bytes out) (ora4--bytes (expand-file-name "pdf/four-pages.pdf" orv-fixtures)))))))

(ert-deftest ora4-dired-convert-writes-the-pdf-beside-the-book ()
  (orv-require 'pdf)
  (require 'office-reader-dired-actions)
  (let* ((file (ora4--copy))
         (written (office-reader-dired-convert (list file) 'pdf-save)))
    (should (equal (list (concat (file-name-sans-extension file) ".pdf")) written))
    (should (equal (ora4--bytes (car written))
                   (ora4--bytes (expand-file-name "pdf/four-pages.pdf" orv-fixtures))))))

(ert-deftest ora4-drm-protected-books-are-refused-by-name ()
  (orv-require 'pdf)
  (let* ((bytes (ora4--bytes (ora4--copy)))
         (file (expand-file-name "locked.azw4" (make-temp-file "ora4drm" t)))
         (coding-system-for-write 'binary)
         (offset (+ (ash (aref bytes 78) 24) (ash (aref bytes 79) 16) (ash (aref bytes 80) 8) (aref bytes 81))))
    (aset bytes (+ offset 13) 2)
    (with-temp-file file (set-buffer-multibyte nil) (insert bytes))
    (let ((err (should-error (office-reader-backend-open 'pdf file nil) :type 'user-error)))
      (should (equal "DRM-protected (Mobipocket encryption); office-reader does not remove DRM" (cadr err))))))

(ert-deftest ora4-a-file-that-is-not-a-print-replica-is-refused ()
  (orv-require 'pdf)
  (let ((file (expand-file-name "plain.azw4" (make-temp-file "ora4x" t))))
    (copy-file (expand-file-name "mobi/yellow-wallpaper-gutenberg.mobi" orv-fixtures) file)
    (let ((err (should-error (office-reader-backend-open 'pdf file nil) :type 'user-error)))
      (should (string-match-p "no embedded PDF" (cadr err))))))

(ert-deftest ora4-preview-renders-the-first-page ()
  (orv-require 'pdf)
  (let ((rendered (office-reader-preview-render (ora4--copy) 0 200)))
    (should (eq 'png (car rendered)))
    (should (string-prefix-p "\x89PNG" (cdr rendered)))))

(provide 'office-reader-azw4-test)
;;; office-reader-azw4-test.el ends here
