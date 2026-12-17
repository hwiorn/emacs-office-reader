;;; office-reader-djvu-test.el --- DjVu viewer tests  -*- lexical-binding: t; -*-

;; Every test opens a real fixture with `find-file' (test/fixtures/djvu/,
;; origins in SOURCES.md) and presses keys through the buffer's keymap.
;; in-flanders-fields-1921.djvu has 28 pages of 500 dpi and an OCR text layer
;; (page 7, index 6, is the title page "IN FLANDERS FIELDS"); the outline
;; fixture has four outline entries.  Tests skip when the djvu module is not
;; built unless OFFICE_READER_REQUIRE_MODULES lists `djvu'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-preview)
(require 'office-reader-verify-util)

(defconst ord--book "djvu/in-flanders-fields-1921.djvu")
(defconst ord--outline "djvu/ghostscript-example-outline.djvu")

(defmacro ord--with (fixture &rest body)
  "Visit a copy of FIXTURE and run BODY there; FILE names the copy."
  (declare (indent 1))
  `(progn
     (orv-require 'djvu)
     (let ((file (orv-copy 'djvu ,fixture)))
       (orv-with-save-place
         (orv-visiting file ,@body)))))

(defun ord--png-size (data)
  "Size (WIDTH . HEIGHT) in the header of the PNG DATA."
  (cons (+ (ash (aref data 16) 24) (ash (aref data 17) 16) (ash (aref data 18) 8) (aref data 19))
        (+ (ash (aref data 20) 24) (ash (aref data 21) 16) (ash (aref data 22) 8) (aref data 23))))

;;;; Opening

(ert-deftest ord-extensions-open-in-djvu-mode-whatever-their-case ()
  (dolist (name '("a.djvu" "a.DJVU" "a.djv" "a.DjV"))
    (should (eq 'office-reader-djvu-mode (assoc-default name auto-mode-alist #'string-match-p)))))

(ert-deftest ord-registers-the-format ()
  (should (eq 'office-reader-djvu-mode (plist-get (alist-get 'djvu office-reader-formats) :mode)))
  (should (eq 'djvu (office-reader-preview-format-of "x.DJVU"))))

(ert-deftest ord-opens-the-book-read-only-at-page-one ()
  (ord--with ord--book
    (should (derived-mode-p 'office-reader-djvu-mode))
    (should (eq office-reader-format 'djvu))
    (should (= 28 (office-reader-page-count)))
    (should (= 0 (office-reader-current-page)))
    (should buffer-read-only)))

(ert-deftest ord-backend-reports-page-size-and-renders-png ()
  (ord--with ord--book
    (should (equal '(1747 . 2620) (office-reader-backend-page-size 'djvu office-reader--doc 6)))
    (let ((image (office-reader-backend-render-page 'djvu office-reader--doc 6 0.25 0 nil)))
      (should (eq 'png (car image)))
      (should (orv-png-p (cdr image)))
      (should (equal '(437 . 655) (ord--png-size (cdr image)))))))

(ert-deftest ord-rotation-and-invert-reach-the-renderer ()
  (ord--with ord--book
    (let ((plain (cdr (office-reader-backend-render-page 'djvu office-reader--doc 6 0.1 0 nil)))
          (turned (cdr (office-reader-backend-render-page 'djvu office-reader--doc 6 0.1 90 nil)))
          (dark (cdr (office-reader-backend-render-page 'djvu office-reader--doc 6 0.1 0 t))))
      (should (equal (cons (cdr (ord--png-size plain)) (car (ord--png-size plain))) (ord--png-size turned)))
      (should (> (orv-png-mean-luminance plain) 0.5))
      (should (< (orv-png-mean-luminance dark) 0.5)))))

;;;; Reading commands

(ert-deftest ord-paging-keys ()
  (ord--with ord--book
    (orv-keys "n") (should (= 1 (office-reader-current-page)))
    (orv-keys "n") (should (= 2 (office-reader-current-page)))
    (orv-keys "p") (should (= 1 (office-reader-current-page)))
    (orv-keys ">") (should (= 27 (office-reader-current-page)))
    (orv-keys "n") (should (= 27 (office-reader-current-page)))
    (orv-keys "<") (should (= 0 (office-reader-current-page)))))

(ert-deftest ord-goto-page-takes-a-one-based-number-and-refuses-the-rest ()
  (ord--with ord--book
    (office-reader-djvu-goto-page 7)
    (should (= 6 (office-reader-current-page)))
    (should-error (office-reader-djvu-goto-page 29) :type 'user-error)
    (should-error (office-reader-djvu-goto-page 0) :type 'user-error)))

(ert-deftest ord-fit-width-follows-the-window-on-every-page ()
  (ord--with ord--book
    (setq-local office-reader-min-scale 0.01)
    (orv-keys "w")
    (let ((first (office-reader-current-scale)))
      (should (< first 1.0))
      ;; page 1 is 2493 pixels wide, page 2 is 2034: the same window width needs a larger scale
      (orv-keys "n")
      (should (< (abs (- (office-reader-current-scale) (* first (/ 2493.0 2034)))) 0.001)))))

(ert-deftest ord-zoom-and-rotate-keys ()
  (ord--with ord--book
    (orv-keys "0")
    (should (= 1.0 (office-reader-current-scale)))
    (orv-keys "+")
    (should (> (office-reader-current-scale) 1.0))
    (orv-keys "-") (orv-keys "-")
    (should (< (office-reader-current-scale) 1.0))
    (orv-keys "r") (should (= 90 (office-reader-current-rotation)))
    (orv-keys "l") (should (= 0 (office-reader-current-rotation)))))

(ert-deftest ord-page-image-is-shown ()
  (ord--with ord--book
    (office-reader--redisplay)
    (should (cl-some (lambda (ov) (overlay-get ov 'display)) (overlays-in (point-min) (point-max))))))

;;;; Text layer

(ert-deftest ord-text-of-the-title-page ()
  (ord--with ord--book
    (let ((text (office-reader-djvu-dyn-page-text office-reader--doc 6)))
      (should (string-match-p "FLANDERS FIELDS" text))
      (should-not (string-match-p "[[:cntrl:]&&[^\n]]" text)))))

(ert-deftest ord-copy-page-text-puts-the-page-on-the-kill-ring ()
  (ord--with ord--book
    (office-reader-djvu-goto-page 7)
    (let ((kill-ring nil))
      (office-reader-copy-page-text)
      (should (string-match-p "FLANDERS FIELDS" (car kill-ring))))))

(ert-deftest ord-toggle-text-view-shows-the-text ()
  (ord--with ord--book
    (office-reader-djvu-goto-page 7)
    (orv-keys "t")
    (should (eq 'text office-reader--view-mode))
    (should (string-match-p "FLANDERS FIELDS" (buffer-string)))
    (orv-keys "t")
    (should (eq 'image office-reader--view-mode))))

(ert-deftest ord-backend-text-covers-the-document ()
  (ord--with ord--book
    (let ((text (office-reader-backend-text 'djvu office-reader--doc)))
      (should (string-match-p "FLANDERS FIELDS" text))
      (should (> (length text) 2000)))))

(ert-deftest ord-search-highlights-the-matches-and-goes-to-the-first-page-holding-one ()
  (ord--with ord--book
    (office-reader-djvu-isearch-forward "flanders")
    (should (= 6 (office-reader-current-page)))
    (should office-reader--highlight-rects)
    (let ((rect (car office-reader--highlight-rects)))
      (should (= 6 (plist-get rect :page)))
      (should (> (plist-get (plist-get rect :bounds) :width) 0)))
    (office-reader-search-next)
    (should (> (length office-reader-search--hits) 1))))

(ert-deftest ord-search-keys-and-failure ()
  (ord--with ord--book
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "FLANDERS")))
      (orv-keys "C-s"))
    (should (= 6 (office-reader-current-page)))
    (should-error (office-reader-djvu-isearch-forward "qqqzzzxx") :type 'user-error)
    (should-error (office-reader-djvu-isearch-forward "") :type 'user-error)))

(ert-deftest ord-occur-lists-matches-with-context ()
  (ord--with ord--book
    (let ((buf (office-reader-occur "flanders")))
      (unwind-protect
          (with-current-buffer buf (should (string-match-p "p\\.7 .*FLANDERS" (buffer-string))))
        (kill-buffer buf)))))

(ert-deftest ord-selecting-words-copies-their-text ()
  (ord--with ord--book
    (office-reader-djvu-goto-page 7)
    (let* ((words (office-reader-djvu--words 6))
           (first (aref words 0))
           (last (aref words 2))
           (kill-ring nil))
      (should (equal '("IN" "FLANDERS" "FIELDS") (mapcar (lambda (i) (plist-get (aref words i) :text)) '(0 1 2))))
      (office-reader-djvu--select-between 6 (plist-get first :x0) (plist-get first :y0)
                                          (plist-get last :x1) (plist-get last :y1))
      (should office-reader--selection-rects)
      (office-reader-djvu-copy)
      (should (equal "IN\nFLANDERS FIELDS" (car kill-ring)))
      (should (string-prefix-p (car kill-ring) (office-reader-djvu-dyn-page-text office-reader--doc 6))))))

;;;; Outline, info, thumbnails

(ert-deftest ord-outline-of-the-outline-fixture ()
  (ord--with ord--outline
    (should (equal '((1 "Title page" 0) (1 "First part" 1) (2 "Second page" 1) (2 "Third page" 2))
                   (office-reader-backend-outline 'djvu office-reader--doc)))))

(ert-deftest ord-outline-command-lists-the-entries ()
  (ord--with ord--outline
    (let ((buf (office-reader-outline)))
      (unwind-protect
          (with-current-buffer buf (should (string-match-p "Second page" (buffer-string))))
        (kill-buffer buf)))))

(ert-deftest ord-book-without-an-outline-says-so ()
  (ord--with ord--book
    (should-not (office-reader-backend-outline 'djvu office-reader--doc))))

(ert-deftest ord-info-describes-the-pages ()
  (ord--with ord--book
    (let ((info (office-reader-backend-info 'djvu office-reader--doc)))
      (should (string-match-p "Pages: +28" info))
      (should (string-match-p "500 dpi" info)))))

(ert-deftest ord-thumbnails-panel-lists-every-page ()
  (ord--with ord--book
    (let ((buf (office-reader-djvu-thumbnails)))
      (unwind-protect
          (with-current-buffer buf
            (let ((pages nil) (pos (point-min)))
              (while pos
                (when-let* ((p (get-text-property pos 'office-reader-page))) (push p pages))
                (setq pos (next-single-property-change pos 'office-reader-page)))
              (should (equal (number-sequence 0 27) (sort (delete-dups pages) #'<)))))
        (kill-buffer buf)))))

;;;; View only, bookmarks, export

(ert-deftest ord-cannot-be-edited-or-saved-as-djvu ()
  (ord--with ord--book
    (should-not (office-reader-backend-editable-p 'djvu office-reader--doc))
    (orv-keys "C-x C-q")
    (should buffer-read-only)
    (should-not (office-reader-save-formats-for 'djvu 'save))
    (should-error (office-reader-backend-save 'djvu office-reader--doc file nil) :type 'user-error)))

(ert-deftest ord-bookmark-returns-to-the-page ()
  (ord--with ord--book
    (office-reader-djvu-goto-page 9)
    (let ((record (office-reader-bookmark-make-record)))
      (office-reader-djvu-goto-page 1)
      (office-reader-bookmark-jump (cons "x" record))
      (should (= 8 (office-reader-current-page))))))

(ert-deftest ord-export-writes-numbered-pngs-of-the-chosen-pages ()
  (ord--with ord--book
    (let* ((dir (make-temp-file "ord" t))
           (base (expand-file-name "page.png" dir))
           (files (progn (office-reader-export 'djvu-png base '(:pages "7,9" :dpi 50))
                         (directory-files dir t "\\.png\\'"))))
      (should (equal (list (expand-file-name "page-7.png" dir) (expand-file-name "page-9.png" dir)) files))
      (dolist (f files)
        (let ((data (with-temp-buffer (set-buffer-multibyte nil) (insert-file-contents-literally f) (buffer-string))))
          (should (orv-png-p data))
          ;; rendered at 50 dpi from 500 dpi: a tenth of the page's pixels
          (let ((size (office-reader-backend-page-size
                       'djvu office-reader--doc (if (string-match-p "page-7" f) 6 8))))
            (should (equal (cons (round (/ (car size) 10.0)) (round (/ (cdr size) 10.0)))
                           (ord--png-size data)))))))))

(ert-deftest ord-export-text-writes-the-text-layer ()
  (ord--with ord--book
    (let* ((dir (make-temp-file "ord" t))
           (file (expand-file-name "book.txt" dir)))
      (office-reader-export 'djvu-text file '(:pages "7"))
      (should (string-match-p "FLANDERS FIELDS" (with-temp-buffer (insert-file-contents file) (buffer-string)))))))

(ert-deftest ord-export-formats-are-registered-for-djvu-only ()
  (should (equal '(djvu-png djvu-text djvu-org)
                 (mapcar #'office-reader-save-format-id (office-reader-save-formats-for 'djvu 'export)))))

;;;; Previews

(ert-deftest ord-preview-api-renders-a-page-of-the-file-without-a-buffer ()
  (orv-require 'djvu)
  (let* ((file (orv-copy 'djvu ord--book))
         (opened (office-reader-preview-open file)))
    (should (eq 'djvu (car opened)))
    (should (= 28 (office-reader-preview-page-count opened)))
    (let ((image (office-reader-preview-render file 6 200 opened)))
      (should (eq 'png (car image)))
      (should (equal '(133 . 200) (ord--png-size (cdr image)))))))

;;;; Failure

(ert-deftest ord-garbage-file-gives-an-error-not-a-crash ()
  (orv-require 'djvu)
  (let ((file (make-temp-file "ord" nil ".djvu" "not a djvu file")))
    (let ((err (should-error (office-reader-backend-open 'djvu file nil) :type 'rust-error)))
      (should (string-match-p "not a DjVu file" (error-message-string err))))
    (orv-visiting file (should-not office-reader--doc))))

(provide 'office-reader-djvu-test)
;;; office-reader-djvu-test.el ends here
