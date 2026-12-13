;;; office-reader-image-dired-test.el --- Tests for image-dired thumbnails of documents -*- lexical-binding: t; -*-

;;; Commentary:

;; Thumbnails go to a temporary `image-dired-dir'.  Documents are the shared
;; fixtures read through the real modules; a test for a module that is not
;; built is skipped.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'dired)
(require 'image-dired)
(require 'image-dired-dired)
(require 'office-reader)
(require 'office-reader-image-dired)
(require 'office-reader-verify-util)

(defmacro ordi-with-storage (&rest body)
  "Run BODY with image-dired storing thumbnails in a fresh folder."
  (declare (indent 0))
  `(let* ((image-dired-dir (file-name-as-directory (make-temp-file "ordi-thumbs" t)))
          (image-dired-thumbnail-storage 'image-dired)
          (image-dired-thumb-naming 'sha1-filename)
          (office-reader-image-dired-failures nil))
     (office-reader-image-dired-mode 1)
     ,@body))

(defun ordi--bytes (file n)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file nil 0 n)
    (buffer-string)))

(ert-deftest ordi-the-regexp-covers-documents-for-image-dired-only ()
  (ordi-with-storage
    (let ((re (image-dired--file-name-regexp)))
      (dolist (name '("a.pdf" "a.DOCX" "a.hwpx" "a.xlsx" "a.pptx" "a.epub" "a.png" "a.jpg"))
        (should (string-match-p re name)))
      (should-not (string-match-p re "a.txt")))
    (should-not (string-match-p (image-file-name-regexp) "a.pdf"))
    (should-not (string-match-p (image-file-name-regexp) "a.docx"))))

(ert-deftest ordi-a-format-registered-later-is-thumbnailed ()
  (ordi-with-storage
    (let ((office-reader-formats (cons '(zzz :regexp "\\.zzz\\'") office-reader-formats)))
      (should (string-match-p (image-dired--file-name-regexp) "x.zzz")))))

(ert-deftest ordi-thumbnails-of-documents-are-named-png ()
  (ordi-with-storage
    (should (string-suffix-p ".png" (image-dired-thumb-name "/x/a.pdf")))
    (should (string-suffix-p ".jpg" (image-dired-thumb-name "/x/a.png")))
    (let ((image-dired-thumbnail-storage 'per-directory))
      (should (string-suffix-p ".thumb.png" (image-dired-thumb-name "/x/a.docx"))))
    (let ((image-dired-thumbnail-storage 'standard))
      (should (string-suffix-p ".png" (image-dired-thumb-name "/x/a.docx"))))))

(ert-deftest ordi-the-first-page-becomes-a-png-thumbnail ()
  (dolist (format '(pdf word hwp deck))
    (when (office-reader-module-path format)
      (orv-require format)
      (ordi-with-storage
        (let* ((file (orv-copy format))
               (thumb (image-dired--get-create-thumbnail-file file)))
          (should (file-exists-p thumb))
          (should (string-prefix-p image-dired-dir thumb))
          (should (orv-png-p (ordi--bytes thumb 16)))
          (let ((size (office-reader--png-size (ordi--bytes thumb 100000))))
            (should (<= (max (car size) (cdr size)) (1+ (image-dired--thumb-size))))
            (should (>= (max (car size) (cdr size)) (/ (image-dired--thumb-size) 2)))))))))

(ert-deftest ordi-spreadsheets-and-books-get-an-svg-thumbnail ()
  (dolist (format '(grid epub))
    (when (office-reader-module-path format)
      (orv-require format)
      (ordi-with-storage
        (let ((thumb (image-dired--get-create-thumbnail-file (orv-copy format))))
          (should (string-match-p "\\`<svg" (ordi--bytes thumb 100))))))))

(ert-deftest ordi-the-thumbnail-is-reused-until-the-document-changes ()
  (orv-require 'pdf)
  (ordi-with-storage
    (let* ((file (orv-copy 'pdf))
           (renders 0))
      (cl-letf* ((render (symbol-function 'office-reader-preview-render))
                 ((symbol-function 'office-reader-preview-render)
                  (lambda (&rest args) (cl-incf renders) (apply render args))))
        (let ((thumb (image-dired--get-create-thumbnail-file file)))
          (should (= renders 1))
          (should (equal (image-dired--get-create-thumbnail-file file) thumb))
          (should (= renders 1))
          (should (time-equal-p (file-attribute-modification-time (file-attributes thumb))
                                (file-attribute-modification-time (file-attributes file))))
          (set-file-times file (time-add (current-time) 3600))
          (image-dired--get-create-thumbnail-file file)
          (should (= renders 2))
          (set-file-times file (time-subtract (current-time) 86400))
          (image-dired--get-create-thumbnail-file file)
          (should (= renders 3)))))))

(ert-deftest ordi-create-thumb-and-create-thumbs-render-documents-too ()
  (orv-require 'pdf)
  (ordi-with-storage
    (let* ((file (orv-copy 'pdf))
           (thumb (image-dired-thumb-name file)))
      (image-dired-create-thumb file thumb)
      (should (orv-png-p (ordi--bytes thumb 16)))
      (delete-file thumb)
      (save-window-excursion
        (let ((buffer (dired (file-name-directory file))))
          (unwind-protect
              (with-current-buffer buffer
                (dired-goto-file file)
                (dired-mark 1)
                (image-dired-create-thumbs)
                (should (orv-png-p (ordi--bytes thumb 16))))
            (kill-buffer buffer)))))))

(ert-deftest ordi-an-unreadable-document-gets-a-tile-with-the-reason ()
  (ordi-with-storage
    (let ((file (expand-file-name "x.pdf" (make-temp-file "ordi" t))))
      (with-temp-file file (insert "%PDF-1.4"))
      (cl-letf (((symbol-function 'office-reader-preview-open)
                 (lambda (_) (user-error "pdf module not built"))))
        (let* ((thumb (image-dired--get-create-thumbnail-file file))
               (svg (with-temp-buffer (insert-file-contents thumb) (buffer-string))))
          (should (string-match-p "\\`<svg" svg))
          (should (string-match-p ">PDF<" svg))
          (should (string-match-p "x.pdf" svg))
          (should (string-match-p "module not built"
                                  (alist-get file office-reader-image-dired-failures nil nil #'equal))))))))

(ert-deftest ordi-plain-images-still-use-the-stock-path ()
  (ordi-with-storage
    (let (called)
      (cl-letf (((symbol-function 'image-dired-create-thumb)
                 (lambda (f th) (setq called (list f th)))))
        ;; advice wraps the original function object, so re-add it to the stub
        (advice-add 'image-dired-create-thumb :around #'office-reader-image-dired--around-create-thumb)
        (unwind-protect
            (progn
              (image-dired-create-thumb "/x/p.png" "/y/t.jpg")
              (should (equal called '("/x/p.png" "/y/t.jpg"))))
          (advice-remove 'image-dired-create-thumb #'office-reader-image-dired--around-create-thumb))))))

(ert-deftest ordi-display-shows-the-page-image-not-the-raw-bytes ()
  (orv-require 'pdf)
  (ordi-with-storage
    (let* ((file (orv-copy 'pdf))
           (shown (office-reader-image-dired--around-display (lambda (f &rest _) f) file)))
      (should-not (equal shown file))
      (should (orv-png-p (ordi--bytes shown 16)))
      (should (equal (office-reader-image-dired--around-display (lambda (f &rest _) f) "/x/p.png")
                     "/x/p.png")))))

(ert-deftest ordi-display-thumbs-lists-marked-documents ()
  (orv-require 'pdf)
  (ordi-with-storage
    (cl-letf (((symbol-function 'display-images-p) #'always)
              ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg jpeg)))))
      (cl-progv '(image-types) (list (append '(png svg jpeg) (bound-and-true-p image-types)))
        (save-window-excursion
          (let* ((file (orv-copy 'pdf))
                 (buffer (dired (file-name-directory file))))
            (unwind-protect
                (with-current-buffer buffer
                  (dired-goto-file file)
                  (dired-mark 1)
                  (image-dired-display-thumbs nil nil t)
                  (with-current-buffer image-dired-thumbnail-buffer
                    (should (derived-mode-p 'image-dired-thumbnail-mode))
                    (should (equal (image-dired-original-file-name) (expand-file-name file)))
                    (should (eq (car (get-text-property (point-min) 'display)) 'image))))
              (kill-buffer buffer)
              (when-let* ((b (get-buffer image-dired-thumbnail-buffer))) (kill-buffer b)))))))))

(ert-deftest ordi-open-document-opens-the-original ()
  (orv-require 'pdf)
  (ordi-with-storage
    (let* ((file (orv-copy 'pdf))
           opened)
      (with-temp-buffer
        (image-dired-thumbnail-mode)
        (let ((inhibit-read-only t))
          (insert (propertize " " 'original-file-name file 'image-dired-thumbnail t)))
        (goto-char (point-min))
        (cl-letf (((symbol-function 'find-file) (lambda (f) (setq opened f))))
          (office-reader-image-dired-open-document)))
      (should (equal opened file))
      (should (eq (lookup-key image-dired-thumbnail-mode-map "o")
                  #'office-reader-image-dired-open-document)))))

(ert-deftest ordi-turning-the-mode-off-restores-image-dired ()
  (ordi-with-storage
    (office-reader-image-dired-mode -1)
    (unwind-protect
        (progn
          (should-not (string-match-p (image-dired--file-name-regexp) "a.docx"))
          (should-not (advice-member-p #'office-reader-image-dired--around-create-thumb
                                       'image-dired-create-thumb))
          (should-not (lookup-key image-dired-thumbnail-mode-map "o")))
      (office-reader-image-dired-mode 1))))

(provide 'office-reader-image-dired-test)
;;; office-reader-image-dired-test.el ends here
