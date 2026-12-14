;;; office-reader-image-dired-ui-util.el --- Helpers of the image-dired display and thumbnail tests -*- lexical-binding: t; -*-

;;; Commentary:

;; Shared by test/office-reader-image-dired-ui-*-test.el.  It is not a test
;; file, so `make test-elisp' does not load it twice.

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
               ((symbol-function 'image-flush) #'ignore)
               ((symbol-function 'image-size) (lambda (&rest _) '(600 . 800)))
               ((symbol-function 'image-multi-frame-p) #'ignore)
               ((symbol-function 'image-metadata) #'ignore)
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

(defun ordip--key (keys)
  "Run the command the display buffer binds to KEYS (a `kbd' string)."
  (let ((command (key-binding (kbd keys))))
    (should (commandp command))
    (call-interactively command)))

(defun ordip--shown ()
  "The bytes of the image in the display buffer."
  (with-current-buffer image-dired-display-image-buffer
    (md5 (buffer-substring-no-properties (point-min) (point-max)))))

(defun ordip--page ()
  "The 0-based page the display buffer says it shows."
  (buffer-local-value 'office-reader-image-dired--page (get-buffer image-dired-display-image-buffer)))

(provide 'office-reader-image-dired-ui-util)
;;; office-reader-image-dired-ui-util.el ends here
