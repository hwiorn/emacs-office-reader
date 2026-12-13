;;; office-reader-preview-test.el --- Tests for the preview API -*- lexical-binding: t; -*-

;;; Commentary:

;; Documents are read through the real modules of each format; a test for a
;; format whose module is not built is skipped (`orv-require').  Batch Emacs
;; cannot display images, so `ordp-with-images' stubs the display check and the
;; image types the way `orv-visiting' does; image specs are checked as data.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-preview)
(require 'office-reader-verify-util)

(defvar dirvish-preview-dispatchers)
(defvar embark-file-map)
(defvar embark-target-finders)
(defvar embark-keymap-alist)

(defconst ordp-formats '(pdf word grid hwp deck epub) "Formats with a shared fixture.")

(defmacro ordp-each-format (var &rest body)
  "Run BODY with VAR bound to each format whose module is built."
  (declare (indent 1))
  `(let ((ran nil))
     (dolist (,var ordp-formats)
       (when (office-reader-module-path ,var)
         (orv-require ,var)
         (setq ran t)
         ,@body))
     (unless ran (ert-skip "no module built"))))

(defmacro ordp-with-images (&rest body)
  "Run BODY as if the frame displayed png, svg and jpeg images."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'display-images-p) #'always)
             ((symbol-function 'image-type-available-p)
              (lambda (type) (memq type '(png svg jpeg)))))
     (cl-progv '(image-types) (list (append '(png svg jpeg) (bound-and-true-p image-types)))
       (office-reader-preview-clear-cache)
       ,@body)))

(defmacro ordp-without-images (&rest body)
  "Run BODY as if the frame were a terminal."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'display-images-p) #'ignore))
     (office-reader-preview-clear-cache)
     ,@body))

(defun ordp-bytes (type data)
  "True when DATA are the bytes of an image of TYPE."
  (pcase type
    ('png (orv-png-p data))
    ('svg (string-match-p "<svg" data))
    ('jpeg (string-prefix-p "\xff\xd8" data))))

(ert-deftest ordp-format-of-uses-the-registry ()
  (should (eq (office-reader-preview-format-of "/x/a.PDF") 'pdf))
  (should (eq (office-reader-preview-format-of "/x/a.docx") 'word))
  (should (eq (office-reader-preview-format-of "/x/a.xlsx") 'grid))
  (should (eq (office-reader-preview-format-of "/x/a.hwpx") 'hwp))
  (should (eq (office-reader-preview-format-of "/x/a.pptx") 'deck))
  (should (eq (office-reader-preview-format-of "/x/a.epub") 'epub))
  (should-not (office-reader-preview-format-of "/x/a.png"))
  (should-not (office-reader-preview-format-of "/x/a.txt")))

(ert-deftest ordp-a-format-registered-later-is-found ()
  (let ((office-reader-formats (cons '(zzz :regexp "\\.zzz\\'" :library "office-reader-zzz")
                                     office-reader-formats)))
    (should (eq (office-reader-preview-format-of "/x/a.zzz") 'zzz))))

(ert-deftest ordp-render-gives-an-image-bounded-by-the-size ()
  (ordp-each-format format
    (pcase-let* ((file (orv-copy format))
                 (`(,type . ,data) (office-reader-preview-render file 0 200)))
      (should (memq type '(png svg jpeg)))
      (should (ordp-bytes type data))
      (should-not (multibyte-string-p data))
      (when (eq type 'png)
        (let ((size (office-reader--png-size data)))
          (should (<= (max (car size) (cdr size)) 201))
          (should (>= (max (car size) (cdr size)) 150)))))))

(ert-deftest ordp-the-first-page-of-a-paged-format-is-a-png ()
  (dolist (format '(pdf word hwp deck))
    (when (office-reader-module-path format)
      (orv-require format)
      (should (eq (car (office-reader-preview-render (orv-copy format) 0 160)) 'png)))))

(ert-deftest ordp-render-rejects-a-page-out-of-range ()
  (orv-require 'pdf)
  (should-error (office-reader-preview-render (orv-copy 'pdf) 99 100) :type 'user-error))

(ert-deftest ordp-a-registered-format-is-rendered-by-its-own-function ()
  (let ((office-reader-formats (cons '(zzz :regexp "\\.zzz\\'" :library nil) office-reader-formats))
        (office-reader-preview-formats nil)
        (file (expand-file-name "a.zzz" (make-temp-file "ordp" t))))
    (with-temp-file file (insert "x"))
    (office-reader-preview-register
     'zzz :render (lambda (_opened _file page max-px) (cons 'svg (format "<svg>%d %S</svg>" page max-px)))
     :pages (lambda (_) 3) :text (lambda (_opened _file page) (format "page %d" page)))
    (cl-letf (((symbol-function 'office-reader-preview-open) (lambda (_) '(zzz . doc))))
      (should (equal (office-reader-preview-render file 2 50) '(svg . "<svg>2 50</svg>")))
      (should (equal (office-reader-preview-text file 1) "page 1"))
      (should-error (office-reader-preview-render file 3) :type 'user-error))))

(ert-deftest ordp-info-reports-format-size-and-pages ()
  (ordp-each-format format
    (let* ((file (orv-copy format))
           (info (office-reader-preview-info-alist file)))
      (should (eq (alist-get 'format info) format))
      (should (= (alist-get 'size info) (file-attribute-size (file-attributes file))))
      (should (>= (alist-get 'pages info) 1)))))

(ert-deftest ordp-summary-is-one-line-with-pages ()
  (orv-require 'pdf)
  (let ((summary (office-reader-preview-summary (orv-copy 'pdf))))
    (should-not (string-match-p "\n" summary))
    (should (string-match-p "multipage4.pdf" summary))
    (should (string-match-p "4 pages" summary))))

(ert-deftest ordp-summary-of-an-unreadable-document-names-the-reason ()
  (let ((file (expand-file-name "x.pdf" (make-temp-file "ordp" t))))
    (with-temp-file file (insert "%PDF-1.4"))
    (cl-letf (((symbol-function 'office-reader-preview-open)
               (lambda (_) (user-error "pdf module not built"))))
      (let ((summary (office-reader-preview-summary file)))
        (should (string-match-p "x.pdf" summary))
        (should (string-match-p "module not built" summary))))))

;;;; office-reader-preview-file

(ert-deftest ordp-preview-file-gives-an-image-spec ()
  (orv-require 'pdf)
  (ordp-with-images
    (let ((spec (office-reader-preview-file (orv-copy 'pdf) 1 300 400)))
      (should (eq (car spec) 'image))
      (should (eq (plist-get (cdr spec) :type) 'png))
      (should (orv-png-p (plist-get (cdr spec) :data)))
      (should (= (plist-get (cdr spec) :max-width) 300))
      (should (= (plist-get (cdr spec) :max-height) 400)))))

(ert-deftest ordp-preview-file-pages-differ ()
  (orv-require 'pdf)
  (ordp-with-images
    (let* ((file (orv-copy 'pdf))
           (one (office-reader-preview-file file 0))
           (two (office-reader-preview-file file 1)))
      (should-not (equal (plist-get (cdr one) :data) (plist-get (cdr two) :data))))))

(ert-deftest ordp-preview-file-falls-back-to-text-on-a-terminal ()
  (orv-require 'pdf)
  (ordp-without-images
    (let ((text (office-reader-preview-file (orv-copy 'pdf))))
      (should (stringp text))
      (should (string-match-p "4 pages" text)))))

(ert-deftest ordp-preview-file-text-of-every-format ()
  (ordp-each-format format
    (ordp-without-images
      (let ((text (office-reader-preview-file (orv-copy format))))
        (should (stringp text))
        (should (string-match-p "page" text))))))

(ert-deftest ordp-preview-file-is-cached-by-mtime ()
  (orv-require 'pdf)
  (ordp-with-images
    (let* ((file (orv-copy 'pdf))
           (opens 0))
      (cl-letf* ((open (symbol-function 'office-reader-preview-open))
                 ((symbol-function 'office-reader-preview-open)
                  (lambda (f) (cl-incf opens) (funcall open f))))
        (let ((first (office-reader-preview-file file 0 200)))
          (should (= opens 1))
          (should (eq (office-reader-preview-file file 0 200) first))
          (should (= opens 1))
          (office-reader-preview-file file 0 300)
          (should (= opens 2))
          (set-file-times file (time-add (current-time) 100))
          (office-reader-preview-file file 0 200)
          (should (= opens 3)))))))

(ert-deftest ordp-preview-cache-drops-the-oldest ()
  (orv-require 'pdf)
  (ordp-with-images
    (let ((office-reader-preview-cache-size 2)
          (file (orv-copy 'pdf)))
      (dolist (w '(100 110 120)) (office-reader-preview-file file 0 w))
      (should (= (hash-table-count office-reader-preview--cache) 2)))))

(ert-deftest ordp-preview-file-of-a-plain-image-is-a-file-spec ()
  (let* ((dir (make-temp-file "ordp" t))
         (file (expand-file-name "p.png" dir)))
    (let ((coding-system-for-write 'binary))
      (with-temp-file file
        (set-buffer-multibyte nil)
        (insert (cdr (progn (orv-require 'pdf) (office-reader-preview-render (orv-copy 'pdf) 0 64))))))
    (ordp-with-images
      (let ((spec (office-reader-preview-file file 0 100)))
        (should (eq (car spec) 'image))
        (should (equal (plist-get (cdr spec) :file) file))))))

(ert-deftest ordp-preview-file-reports-an-unreadable-document-as-text ()
  (let ((file (expand-file-name "bad.pdf" (make-temp-file "ordp" t))))
    (with-temp-file file (insert "not a pdf"))
    (ordp-with-images
      (should (stringp (office-reader-preview-file file))))))

(ert-deftest ordp-preview-file-rejects-other-files-as-text ()
  (let ((file (expand-file-name "n.txt" (make-temp-file "ordp" t))))
    (with-temp-file file (insert "hello"))
    (should (string-match-p "not previewable" (office-reader-preview-file file)))))

;;;; office-reader-preview-buffer

(ert-deftest ordp-preview-buffer-shows-the-page-and-pages-turn ()
  (orv-require 'pdf)
  (ordp-with-images
    (let* ((file (orv-copy 'pdf))
           (buffer (office-reader-preview-buffer file)))
      (with-current-buffer buffer
        (should (derived-mode-p 'office-reader-preview-mode))
        (should (eq (car (get-text-property (point-min) 'display)) 'image))
        (should (string-match-p "page 1 / 4" header-line-format))
        (office-reader-preview-next-page)
        (should (string-match-p "page 2 / 4" header-line-format))
        (office-reader-preview-previous-page)
        (should (string-match-p "page 1 / 4" header-line-format))
        (should-error (office-reader-preview-previous-page) :type 'user-error)
        (office-reader-preview-next-page 3)
        (should-error (office-reader-preview-next-page) :type 'user-error))
      (should (eq buffer (office-reader-preview-buffer file 2))))))

(ert-deftest ordp-preview-buffer-text-on-a-terminal ()
  (orv-require 'pdf)
  (ordp-without-images
    (with-current-buffer (office-reader-preview-buffer (orv-copy 'pdf) 1)
      (should (string-match-p "page 2 / 4" header-line-format))
      (should (> (buffer-size) 10))
      (should-not (get-text-property (point-min) 'display)))))

(ert-deftest ordp-preview-display-uses-the-given-action ()
  (orv-require 'pdf)
  (ordp-without-images
    (save-window-excursion
      (delete-other-windows)
      (let ((window (office-reader-preview-display (orv-copy 'pdf) 0 '(display-buffer-pop-up-window))))
        (should (windowp window))
        (should (equal (buffer-name (window-buffer window)) office-reader-preview-buffer-name))))))

;;;; Integrations

(ert-deftest ordp-consult-state-previews-and-closes ()
  (orv-require 'pdf)
  (ordp-without-images
    (save-window-excursion
      (delete-other-windows)
      (let ((state (office-reader-preview-consult-state))
            (file (orv-copy 'pdf))
            (text (expand-file-name "t.txt" (make-temp-file "ordp" t))))
        (with-temp-file text (insert "x"))
        (funcall state 'preview file)
        (should (get-buffer-window office-reader-preview-buffer-name))
        (funcall state 'preview text)
        (should-not (get-buffer-window office-reader-preview-buffer-name))
        (funcall state 'preview file)
        (funcall state 'exit nil)
        (should-not (get-buffer-window office-reader-preview-buffer-name))))))

(ert-deftest ordp-dirvish-dispatcher-returns-a-buffer-only-for-previewable-files ()
  (orv-require 'pdf)
  (ordp-without-images
    (let ((result (office-reader-preview-dirvish-dispatcher (orv-copy 'pdf) "pdf" nil nil))
          (text (expand-file-name "t.txt" (make-temp-file "ordp" t))))
      (should (eq (car result) 'buffer))
      (should (buffer-live-p (cdr result)))
      (should-not (office-reader-preview-dirvish-dispatcher text "txt" nil nil)))))

(defvar ordp--defined nil "Names the stub `dirvish-define-preview' was given.")

(ert-deftest ordp-dirvish-install-registers-the-dispatcher ()
  (let ((dirvish-preview-dispatchers '(image video))
        (ordp--defined nil))
    (cl-letf (((symbol-function 'dirvish-define-preview)
               (cons 'macro (lambda (name &rest _) `(push ',name ordp--defined)))))
      (office-reader-preview--install-dirvish)
      (should (equal ordp--defined '(office-reader)))
      (should (memq 'office-reader dirvish-preview-dispatchers)))))

(ert-deftest ordp-dirvish-install-does-nothing-without-the-macro ()
  (let ((dirvish-preview-dispatchers '(image)))
    (cl-letf (((symbol-function 'dirvish-define-preview) nil))
      (office-reader-preview--install-dirvish)
      (should (equal dirvish-preview-dispatchers '(image))))))

(defvar embark-file-map)

(ert-deftest ordp-embark-binds-the-preview-action-on-the-file-map ()
  (let ((embark-file-map (make-sparse-keymap))
        (embark-target-finders nil)
        (embark-keymap-alist nil)
        (features features))
    (provide 'embark)
    (should (eq (lookup-key embark-file-map "P") #'office-reader-preview-embark-file))))

(provide 'office-reader-preview-test)
;;; office-reader-preview-test.el ends here
