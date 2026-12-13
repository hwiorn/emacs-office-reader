;;; office-reader-image-dired-ui-source-test.el --- Tests for the display buffer's source file -*- lexical-binding: t; -*-

;;; Commentary:

;; image-dired shows a document through a cached PNG.  These tests prove that
;; every file action of the display buffer reaches the original document in
;; its own folder and that the cache folder is never touched.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'dired)
(require 'image-dired)
(require 'image-dired-dired)
(require 'office-reader)
(require 'office-reader-image)
(require 'office-reader-image-dired)
(require 'office-reader-verify-util)
(require 'office-reader-image-dired-test)

(defun ordiu--reset-display-buffer (&rest _)
  "Return the display buffer to `fundamental-mode' before image-dired shows a file.
Batch Emacs 31 keeps the key map and syntax table of `image-dired-image-mode'
as the current ones when the mode runs a second time in a buffer, and signals
\"Cyclic keymap inheritance\"; a graphical session does not."
  (with-current-buffer (get-buffer-create image-dired-display-image-buffer)
    (fundamental-mode)))

(defmacro ordiu-with-thumbs (spec &rest body)
  "Run BODY in the thumbnail buffer of a temporary folder.
SPEC is (DIR FILES...): DIR is bound to the folder, FILES (fixture
paths relative to the fixtures folder) are copied into it and marked.
`display-images-p' is stubbed so batch Emacs builds the thumbnail buffer."
  (declare (indent 1))
  `(ordi-with-storage
     (cl-letf (((symbol-function 'display-images-p) #'always)
               ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg jpeg)))))
       (cl-progv '(image-types) (list (append '(png svg jpeg) (bound-and-true-p image-types)))
         (advice-add 'image-dired-display-image :before #'ordiu--reset-display-buffer)
         (save-window-excursion
           (let* ((,(car spec) (make-temp-file "ordiu" t))
                  (files (mapcar (lambda (rel)
                                   (let ((dest (expand-file-name (file-name-nondirectory rel) ,(car spec))))
                                     (copy-file (expand-file-name rel orv-fixtures) dest)
                                     dest))
                                 ',(cdr spec)))
                  (dired-buffer (dired ,(car spec))))
             (unwind-protect
                 (progn
                   (with-current-buffer dired-buffer
                     (dolist (f files) (dired-goto-file f) (dired-mark 1))
                     (image-dired-display-thumbs nil nil t))
                   (delete-other-windows)
                   (switch-to-buffer image-dired-thumbnail-buffer)
                   (goto-char (point-min))
                   ,@body)
               (advice-remove 'image-dired-display-image #'ordiu--reset-display-buffer)
               (dolist (name (list image-dired-thumbnail-buffer image-dired-display-image-buffer))
                 (when-let* ((b (get-buffer name))) (kill-buffer b)))
               (kill-buffer dired-buffer)
               (delete-directory ,(car spec) t))))))))

(defun ordiu--thumbs ()
  "Alist of (NAME . POSITION) of the thumbnails of the current buffer, in order."
  (let (found (pos (point-min)))
    (while (setq pos (text-property-not-all pos (point-max) 'original-file-name nil))
      (let ((name (file-name-nondirectory (get-text-property pos 'original-file-name))))
        (push (cons name pos) found)
        (setq pos (or (next-single-property-change pos 'original-file-name) (point-max)))))
    (nreverse found)))

(defun ordiu--goto (name)
  "Put point on the thumbnail of the file called NAME."
  (goto-char (or (cdr (assoc name (ordiu--thumbs))) (error "No thumbnail of %s" name)))
  (should (equal (file-name-nondirectory (image-dired-original-file-name)) name)))

(defun ordiu--show (name)
  "Display NAME through image-dired's own command; return the display buffer."
  (ordiu--goto name)
  (image-dired-display-this)
  (get-buffer image-dired-display-image-buffer))

(defun ordiu--cache-files ()
  "Files under `image-dired-dir', sorted."
  (sort (directory-files-recursively image-dired-dir "") #'string<))

(ert-deftest ordiu-the-display-buffer-knows-its-document ()
  (orv-require 'pdf)
  (ordiu-with-thumbs (dir "pdf/four-pages.pdf")
    (let ((buffer (ordiu--show "four-pages.pdf")))
      (with-current-buffer buffer
        (should (equal office-reader-image-dired--source
                       (expand-file-name "four-pages.pdf" dir)))
        (should (= office-reader-image-dired--page 0))
        (should (equal (office-reader-image--file) office-reader-image-dired--source))
        (should-not buffer-file-name)))
    (let ((image (expand-file-name "photo/sample.jpg" orv-fixtures)))
      (image-dired-display-image image)
      (with-current-buffer image-dired-display-image-buffer
        (should (equal office-reader-image-dired--source image))
        (should-not office-reader-image-dired--pages)))))

(ert-deftest ordiu-copy-copies-the-document-not-the-cache-page ()
  (orv-require 'pdf)
  (ordiu-with-thumbs (dir "pdf/four-pages.pdf")
    (let ((buffer (ordiu--show "four-pages.pdf"))
          (target (make-temp-file "ordiu-to" t))
          (cache (ordiu--cache-files)))
      (unwind-protect
          (with-current-buffer buffer
            (let ((copy (office-reader-image-copy target)))
              (should (equal copy (expand-file-name "four-pages.pdf" target)))
              (should (equal (with-temp-buffer (set-buffer-multibyte nil)
                                               (insert-file-contents-literally copy)
                                               (buffer-string))
                             (with-temp-buffer (set-buffer-multibyte nil)
                                               (insert-file-contents-literally
                                                (expand-file-name "four-pages.pdf" dir))
                                               (buffer-string))))
              (should (equal (ordiu--cache-files) cache))))
        (delete-directory target t)))))

(ert-deftest ordiu-move-and-delete-act-on-the-document ()
  (orv-require 'pdf)
  (ordiu-with-thumbs (dir "pdf/four-pages.pdf" "pdf/multipage4.pdf")
    (let ((target (make-temp-file "ordiu-to" t))
          (cache (ordiu--cache-files)))
      (unwind-protect
          (progn
            (with-current-buffer (ordiu--show "four-pages.pdf")
              (office-reader-image-move target))
            (should (file-exists-p (expand-file-name "four-pages.pdf" target)))
            (should-not (file-exists-p (expand-file-name "four-pages.pdf" dir)))
            (should (cl-subsetp cache (ordiu--cache-files) :test #'equal))
            (with-current-buffer (ordiu--show "multipage4.pdf")
              (let ((delete-by-moving-to-trash nil))
                (should (equal (office-reader-image-delete t)
                               (expand-file-name "multipage4.pdf" dir)))))
            (should-not (file-exists-p (expand-file-name "multipage4.pdf" dir)))
            (should (cl-subsetp cache (ordiu--cache-files) :test #'equal)))
        (delete-directory target t)))))

(ert-deftest ordiu-info-reads-the-document ()
  (orv-require 'pdf)
  (ordiu-with-thumbs (dir "pdf/four-pages.pdf")
    (with-current-buffer (ordiu--show "four-pages.pdf")
      (let ((info (office-reader-image-metadata)))
        (should (equal (alist-get 'name info) "four-pages.pdf"))
        (should (= (alist-get 'size info)
                   (file-attribute-size (file-attributes (expand-file-name "four-pages.pdf" dir)))))
        (should (= (alist-get 'pages info) 4))))))

(ert-deftest ordiu-next-and-previous-follow-the-thumbnail-order ()
  (orv-require 'pdf)
  (ordiu-with-thumbs (dir "pdf/four-pages.pdf" "pdf/multipage4.pdf" "word/sample.docx")
    (let ((order (mapcar #'car (ordiu--thumbs))))
      (should (= (length order) 3))
      (let ((buffer (ordiu--show (car order))))
        (with-current-buffer buffer
          (office-reader-image-next)
          (should (equal (file-name-nondirectory office-reader-image-dired--source) (nth 1 order)))
          (office-reader-image-next)
          (should (equal (file-name-nondirectory office-reader-image-dired--source) (nth 2 order)))
          (office-reader-image-previous)
          (should (equal (file-name-nondirectory office-reader-image-dired--source) (nth 1 order)))
          (should-not (string-prefix-p image-dired-dir office-reader-image-dired--source)))))))

(ert-deftest ordiu-dired-jump-goes-to-the-document-folder ()
  (orv-require 'pdf)
  (ordiu-with-thumbs (dir "pdf/four-pages.pdf")
    (with-current-buffer (ordiu--show "four-pages.pdf")
      (let (jumped)
        (cl-letf (((symbol-function 'dired-jump)
                   (lambda (&optional _other file) (setq jumped file))))
          (office-reader-image-dired-jump))
        (should (equal jumped (expand-file-name "four-pages.pdf" dir)))))))

(ert-deftest ordiu-open-visits-the-document ()
  (orv-require 'pdf)
  (ordiu-with-thumbs (dir "pdf/four-pages.pdf")
    (with-current-buffer (ordiu--show "four-pages.pdf")
      (let (opened)
        (cl-letf (((symbol-function 'find-file) (lambda (f) (setq opened f))))
          (office-reader-image-dired-open-source))
        (should (equal opened (expand-file-name "four-pages.pdf" dir)))
        (should (eq (key-binding "o") #'office-reader-image-dired-open-source))))))

(ert-deftest ordiu-the-image-commands-are-on-the-prefix-key-in-the-display-buffer ()
  (orv-require 'pdf)
  (ordiu-with-thumbs (dir "pdf/four-pages.pdf")
    (with-current-buffer (ordiu--show "four-pages.pdf")
      (should (eq (key-binding (kbd "C-c C-i c")) #'office-reader-image-copy))
      (should (eq (key-binding (kbd "C-c C-i d")) #'office-reader-image-delete))
      (should (eq (key-binding (kbd "C-c C-i i")) #'office-reader-image-info))
      (office-reader-image-mode 1)
      (should office-reader-image-mode)
      (should (equal (office-reader-image--file) (expand-file-name "four-pages.pdf" dir))))))

(provide 'office-reader-image-dired-ui-source-test)
;;; office-reader-image-dired-ui-source-test.el ends here
