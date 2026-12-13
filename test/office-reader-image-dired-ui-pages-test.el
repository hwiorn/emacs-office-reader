;;; office-reader-image-dired-ui-pages-test.el --- Tests for turning pages in the image-dired display buffer -*- lexical-binding: t; -*-

;;; Commentary:

;; Keys are driven through the buffer's active key maps.  The shown page is
;; proved by the bytes in the display buffer: each page of the four-page PDF
;; is a different PNG.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-image-dired-ui-util)

(defmacro ordip-with-document (&rest body)
  "Run BODY in the display buffer showing the four-page PDF, page 1."
  (declare (indent 0))
  `(progn
     (orv-require 'pdf)
     (ordiu-with-thumbs (dir "pdf/four-pages.pdf")
       (let ((display-buffer (ordiu--show "four-pages.pdf")))
         (with-current-buffer display-buffer
           (should (= office-reader-image-dired--pages 4))
           ,@body)))))

(ert-deftest ordip-the-keys-do-not-take-those-of-image-dired ()
  (ordip-with-document
    (dolist (key '("n" "SPC"))
      (should (eq (key-binding (kbd key)) #'image-dired-display-next)))
    (dolist (key '("p" "DEL"))
      (should (eq (key-binding (kbd key)) #'image-dired-display-previous)))
    (should (eq (key-binding (kbd "S")) #'image-dired-slideshow-start))
    (dolist (key '("]" "C-<next>"))
      (should (eq (key-binding (kbd key)) #'office-reader-image-dired-view-next-page)))
    (dolist (key '("[" "C-<prior>"))
      (should (eq (key-binding (kbd key)) #'office-reader-image-dired-view-previous-page)))
    (should (eq (key-binding (kbd "M-<")) #'office-reader-image-dired-view-first-page))
    (should (eq (key-binding (kbd "M->")) #'office-reader-image-dired-view-last-page))
    (should (eq (key-binding (kbd "g")) #'office-reader-image-dired-view-goto-page))))

(ert-deftest ordip-keys-turn-pages-and-each-page-is-a-different-image ()
  (ordip-with-document
    (let ((seen (list (ordip--shown))))
      (should (= (ordip--page) 0))
      (ordip--key "]")
      (should (= (ordip--page) 1))
      (push (ordip--shown) seen)
      (ordip--key "C-<next>")
      (should (= (ordip--page) 2))
      (push (ordip--shown) seen)
      (ordip--key "M->")
      (should (= (ordip--page) 3))
      (push (ordip--shown) seen)
      (should (= (length (delete-dups (copy-sequence seen))) 4))
      (ordip--key "[")
      (should (= (ordip--page) 2))
      (should (equal (ordip--shown) (nth 1 seen)))
      (ordip--key "C-<prior>")
      (should (= (ordip--page) 1))
      (ordip--key "M-<")
      (should (= (ordip--page) 0))
      (should (equal (ordip--shown) (car (last seen)))))))

(ert-deftest ordip-g-goes-to-a-page-and-bad-pages-are-refused ()
  (ordip-with-document
    (cl-letf (((symbol-function 'read-number) (lambda (&rest _) 3)))
      (ordip--key "g"))
    (should (= (ordip--page) 2))
    (should-error (office-reader-image-dired-view-goto-page 5) :type 'user-error)
    (should-error (office-reader-image-dired-view-goto-page 0) :type 'user-error)
    (should (= (ordip--page) 2))
    (ordip--key "M->")
    (should-error (ordip--key "]") :type 'user-error)
    (ordip--key "M-<")
    (should-error (ordip--key "[") :type 'user-error)))

(defun ordip--eval-construct (construct)
  "Text of the mode line CONSTRUCT, a single (:eval FORM), as `format-mode-line' would show it.
Batch Emacs has no window to format a mode line in, so the form is evaluated here."
  (should (eq (car construct) :eval))
  (eval (cadr construct) t))

(ert-deftest ordip-the-header-and-mode-line-say-the-page ()
  (ordip-with-document
    (let ((lighter (car (alist-get 'office-reader-image-dired-view-mode minor-mode-alist))))
      (should (string-match-p "four-pages\\.pdf +page 1/4" (ordip--eval-construct header-line-format)))
      (should (string-match-p "page 1/4" (ordip--eval-construct lighter)))
      (ordip--key "]")
      (should (string-match-p "four-pages\\.pdf +page 2/4" (ordip--eval-construct header-line-format)))
      (should (string-match-p "page 2/4" (ordip--eval-construct lighter))))))

(ert-deftest ordip-pages-are-rendered-once-per-size-and-document-version ()
  (ordip-with-document
    (let ((renders nil)
          (file office-reader-image-dired--source))
      (cl-letf* ((render (symbol-function 'office-reader-preview-render))
                 ((symbol-function 'office-reader-preview-render)
                  (lambda (f page size &rest more)
                    (push (list page size) renders)
                    (apply render f page size more))))
        (ordip--key "]")
        (ordip--key "[")
        (ordip--key "]")
        (should (equal renders '((1 900))))
        (let ((office-reader-image-dired-display-size 500))
          (ordip--key "[")
          (should (equal (car renders) '(0 500)))
          (ordip--key "]")
          (should (equal (car renders) '(1 500))))
        (should (= (length renders) 3))
        (set-file-times file (time-add (current-time) 3600))
        (ordip--key "[")
        (should (equal (car renders) '(0 900)))
        (should (= (length renders) 4))))))

(ert-deftest ordip-page-turning-never-touches-the-document ()
  (ordip-with-document
    (let* ((file office-reader-image-dired--source)
           (before (md5 (with-temp-buffer (set-buffer-multibyte nil)
                                          (insert-file-contents-literally file)
                                          (buffer-string)))))
      (ordip--key "]")
      (ordip--key "M->")
      (should (equal (md5 (with-temp-buffer (set-buffer-multibyte nil)
                                            (insert-file-contents-literally file)
                                            (buffer-string)))
                     before))
      (should (equal office-reader-image-dired--source file)))))

(ert-deftest ordip-scrolling-past-the-edge-turns-the-page ()
  (ordip-with-document
    (let ((vscroll 0))
      (cl-letf (((symbol-function 'image-scroll-up) (lambda (&rest _) (cl-incf vscroll)))
                ((symbol-function 'image-scroll-down) (lambda (&rest _) (cl-decf vscroll)))
                ((symbol-function 'window-vscroll) (lambda (&rest _) vscroll)))
        (ordip--key "<next>")
        (should (= (ordip--page) 0))
        (ordip--key "<prior>")
        (should (= (ordip--page) 0))
        (setq vscroll 5)
        (cl-letf (((symbol-function 'image-scroll-up) #'ignore)
                  ((symbol-function 'image-scroll-down) #'ignore))
          (ordip--key "<next>")
          (should (= (ordip--page) 1))
          (ordip--key "<prior>")
          (should (= (ordip--page) 0)))))))

(ert-deftest ordip-images-have-no-pages-and-keep-their-keys ()
  (ordi-with-storage
    (cl-letf (((symbol-function 'display-images-p) #'always)
              ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg jpeg)))))
      (cl-progv '(image-types) (list (append '(png svg jpeg) (bound-and-true-p image-types)))
        (advice-add 'image-dired-display-image :before #'ordiu--reset-display-buffer)
        (unwind-protect
            (progn
              (image-dired-display-image (expand-file-name "photo/sample.jpg" orv-fixtures))
              (with-current-buffer image-dired-display-image-buffer
                (should-not office-reader-image-dired--pages)
                (should-not (eq (key-binding (kbd "]")) #'office-reader-image-dired-view-next-page))
                (should-not (eq (key-binding (kbd "g")) #'office-reader-image-dired-view-goto-page))
                (should-not header-line-format)
                (should-error (office-reader-image-dired-view-next-page) :type 'user-error)))
          (advice-remove 'image-dired-display-image #'ordiu--reset-display-buffer)
          (when-let* ((b (get-buffer image-dired-display-image-buffer))) (kill-buffer b)))))))

(ert-deftest ordip-display-survives-image-dired-recreating-its-buffer ()
  "Emacs 30's `image-dired-display-image' kills and recreates the display buffer;
the buffer left showing the file must still know the file and its keys."
  (ordi-with-storage
    (cl-letf (((symbol-function 'display-images-p) #'always)
              ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg jpeg)))))
      (cl-progv '(image-types) (list (append '(png svg jpeg) (bound-and-true-p image-types)))
        (let ((recreate (lambda (&rest _)
                          (when-let* ((b (get-buffer image-dired-display-image-buffer)))
                            (kill-buffer b))
                          (get-buffer-create image-dired-display-image-buffer)))
              (file (expand-file-name "photo/sample.jpg" orv-fixtures)))
          (advice-add 'image-dired-display-image :before #'ordiu--reset-display-buffer)
          (advice-add 'image-dired-display-image :before recreate '((depth . 100)))
          (unwind-protect
              (progn
                (image-dired-display-image file)
                (with-current-buffer image-dired-display-image-buffer
                  (should (equal office-reader-image-dired--source file))
                  (should office-reader-image-dired-view-mode)))
            (advice-remove 'image-dired-display-image recreate)
            (advice-remove 'image-dired-display-image #'ordiu--reset-display-buffer)
            (when-let* ((b (get-buffer image-dired-display-image-buffer))) (kill-buffer b))))))))

(provide 'office-reader-image-dired-ui-pages-test)
;;; office-reader-image-dired-ui-pages-test.el ends here
