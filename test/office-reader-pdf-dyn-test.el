;;; office-reader-pdf-dyn-test.el --- Tests for the PDF dynamic module  -*- lexical-binding: t; -*-

;; Loads the module built by
;;   cargo build --release --manifest-path rust/pdf-dyn/Cargo.toml
;; and drives open, page count, render, text, selection geometry, search, a highlight with
;; undo and redo, page rotation, a Korean text edit, save to a temporary file and reopen, on
;; the Korean fixtures in test/fixtures/pdf.

(require 'ert)
(require 'json)
(require 'cl-lib)

(defconst orpd-test--root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name)))))

(defconst orpd-test--module
  (expand-file-name
   (concat "rust/pdf-dyn/target/release/liboffice_reader_pdf_dyn"
           (if (eq system-type 'darwin) ".dylib" ".so"))
   orpd-test--root))

(defun orpd-test--fixture (name)
  (expand-file-name (concat "test/fixtures/pdf/" name) orpd-test--root))

(defun orpd-test--load ()
  "Load the PDF module, or skip when it has not been built."
  (unless (featurep 'office-reader-pdf-dyn)
    (unless (file-exists-p orpd-test--module)
      (ert-skip (format "module not built: %s" orpd-test--module)))
    (module-load orpd-test--module)))

(defun orpd-test--json (string)
  (json-parse-string string :object-type 'alist :array-type 'list :null-object nil))

(defun orpd-test--exec (doc tool params)
  "Run engine TOOL on DOC with PARAMS (an alist) and parse the JSON result."
  (orpd-test--json
   (office-reader-pdf-dyn-execute doc tool (json-encode params))))

(defun orpd-test--png-width (png)
  "Pixel width from the IHDR chunk of PNG."
  (cl-loop for k from 16 below 20
           for v = (aref png k) then (+ (* v 256) (aref png k))
           finally return v))

(defun orpd-test--png-height (png)
  "Pixel height from the IHDR chunk of PNG."
  (cl-loop for k from 20 below 24
           for v = (aref png k) then (+ (* v 256) (aref png k))
           finally return v))

(defun orpd-test--line (doc needle)
  "The (NUMBER . TEXT) of the first text line of page 1 of DOC containing NEEDLE."
  (cl-loop for l in (alist-get 'lines (orpd-test--exec doc "text_lines" '((page . 1))))
           for text = (alist-get 'text l)
           when (string-search needle text)
           return (cons (alist-get 'line l) text)))

(defun orpd-test--copy (name)
  "A copy of fixture NAME in a fresh temporary directory."
  (let* ((dir (make-temp-file "orpd-test" t))
         (path (expand-file-name name dir)))
    (copy-file (orpd-test--fixture name) path)
    path))

(ert-deftest orpd-open-render-text ()
  (orpd-test--load)
  (let* ((doc (office-reader-pdf-dyn-open (orpd-test--fixture "korean-cupsfilter.pdf")))
         (size (office-reader-pdf-dyn-page-size doc 0))
         (png (office-reader-pdf-dyn-render-page doc 0 500)))
    (should (= (office-reader-pdf-dyn-page-count doc) 1))
    (should (> (car size) 500))
    (should (> (cdr size) 700))
    (should-not (multibyte-string-p png))
    (should (string-prefix-p "\211PNG\r\n\032\n" png))
    (should (<= 499 (orpd-test--png-width png) 501))
    (should (string-search "서울특별시" (office-reader-pdf-dyn-text doc 0)))
    (should-not (office-reader-pdf-dyn-modified-p doc))
    (should-error (office-reader-pdf-dyn-render-page doc 3 500))))

(ert-deftest orpd-selection-and-search ()
  (orpd-test--load)
  (let* ((doc (office-reader-pdf-dyn-open (orpd-test--fixture "korean-chrome.pdf")))
         (matches (orpd-test--json (office-reader-pdf-dyn-find doc "안녕하세요")))
         (rect (car (alist-get 'rects (car matches))))
         (x (/ (+ (nth 0 rect) (nth 2 rect)) 2.0))
         (y (/ (+ (nth 1 rect) (nth 3 rect)) 2.0))
         (word (orpd-test--json (office-reader-pdf-dyn-word-at doc 0 x y)))
         (sel (orpd-test--json (office-reader-pdf-dyn-line-rects
                                doc 0 (alist-get 'start word) (alist-get 'end word)))))
    (should (= (alist-get 'page (car matches)) 0))
    (should (string-search "안녕하세요" (alist-get 'text word)))
    (should (equal (alist-get 'text sel) (alist-get 'text word)))
    (should (= (length (alist-get 'rects sel)) 1))
    (should (integerp (office-reader-pdf-dyn-glyph-at doc 0 x y)))
    (should (> (length (orpd-test--json (office-reader-pdf-dyn-glyph-rects doc 0))) 10))
    (should (listp (orpd-test--json (office-reader-pdf-dyn-outline doc))))
    (should (= (alist-get 'pages (orpd-test--json (office-reader-pdf-dyn-info doc))) 1))
    (should (cl-some (lambda (c) (equal (alist-get 'id c) "edit.undo"))
                     (alist-get 'commands (orpd-test--json (office-reader-pdf-dyn-commands doc)))))
    (should-error (office-reader-pdf-dyn-execute doc "no_such_tool" "{}"))))

(ert-deftest orpd-edit-undo-redo-save-reopen ()
  (orpd-test--load)
  (let* ((path (orpd-test--copy "korean-cupsfilter.pdf"))
         (saved (expand-file-name "saved.pdf" (file-name-directory path)))
         (doc (office-reader-pdf-dyn-open path))
         (size (office-reader-pdf-dyn-page-size doc 0)))
    ;; Highlight, undo, redo.
    (orpd-test--exec doc "comment_add" '((page . 1) (type . "highlight") (find . "Hello")))
    (should (office-reader-pdf-dyn-modified-p doc))
    (should (stringp (office-reader-pdf-dyn-undo-label doc)))
    (office-reader-pdf-dyn-undo doc)
    (should-not (office-reader-pdf-dyn-modified-p doc))
    (should (= (length (alist-get 'comments (orpd-test--exec doc "comment_list" nil))) 0))
    (office-reader-pdf-dyn-redo doc)
    (let* ((comment (car (alist-get 'comments (orpd-test--exec doc "comment_list" nil))))
           (r (alist-get 'rect comment))
           (hit (orpd-test--json
                 (office-reader-pdf-dyn-hit-test doc 0 (/ (+ (nth 0 r) (nth 2 r)) 2.0)
                                                 (/ (+ (nth 1 r) (nth 3 r)) 2.0)))))
      (should comment)
      (should (= (length (alist-get 'annotations hit)) 1)))
    ;; Rotate the page.
    (orpd-test--exec doc "page_rotate" '((degrees . 90)))
    (should (equal (office-reader-pdf-dyn-page-size doc 0) (cons (cdr size) (car size))))
    ;; Edit existing Korean text.
    (let ((line (orpd-test--line doc "서울특별시")))
      (should line)
      (orpd-test--exec doc "text_edit"
                       `((page . 1) (line . ,(car line))
                         (text . ,(string-replace "서울특별시" "부산광역시" (cdr line))))))
    (should (orpd-test--line doc "부산광역시"))
    ;; Save to a temporary file and reopen.
    (should (office-reader-pdf-dyn-save doc saved nil))
    (should-not (office-reader-pdf-dyn-modified-p doc))
    (let ((again (office-reader-pdf-dyn-open saved)))
      (should (equal (office-reader-pdf-dyn-page-size again 0) (cons (cdr size) (car size))))
      (should (string-search "부산광역시" (office-reader-pdf-dyn-text again 0)))
      (should (= (length (alist-get 'comments (orpd-test--exec again "comment_list" nil))) 1)))
    (delete-directory (file-name-directory path) t)))

(ert-deftest orpd-form-xobject-page-prepare ()
  (orpd-test--load)
  (let ((doc (office-reader-pdf-dyn-open (orpd-test--fixture "korean-hwp-form.pdf"))))
    (should-not (orpd-test--line doc "안녕하세요"))
    (should (= (office-reader-pdf-dyn-prepare-page doc 0) 1))
    (should (orpd-test--line doc "안녕하세요"))))

(ert-deftest orpd-script-font-choice ()
  (orpd-test--load)
  (let ((fonts (orpd-test--json (office-reader-pdf-dyn-script-fonts))))
    (dolist (script '(korean japanese chinese-simplified chinese-traditional
                      arabic hebrew thai devanagari))
      (should (assq 'sans (alist-get script fonts))))
    (should-error (office-reader-pdf-dyn-set-script-font "korean" "/nonexistent/font.ttf" nil nil))
    (should-error (office-reader-pdf-dyn-set-script-font
                   "korean" (orpd-test--fixture "korean-chrome.pdf") nil "sans"))
    (should-error (office-reader-pdf-dyn-set-script-font "klingon" "/x.ttf" nil nil))))

(ert-deftest orpd-render-view-rotates-and-inverts ()
  (orpd-test--load)
  (let* ((doc (office-reader-pdf-dyn-open (orpd-test--fixture "korean-cupsfilter.pdf")))
         (plain (office-reader-pdf-dyn-render-page doc 0 300))
         (turned (office-reader-pdf-dyn-render-page-view doc 0 300 90 nil))
         (dark (office-reader-pdf-dyn-render-page-view doc 0 300 0 t)))
    (should (equal plain (office-reader-pdf-dyn-render-page-view doc 0 300 0 nil)))
    (should (string-prefix-p "\211PNG" turned))
    (should (= (orpd-test--png-width turned) (orpd-test--png-height plain)))
    (should (= (orpd-test--png-width dark) (orpd-test--png-width plain)))
    (should-not (equal dark plain))
    (should (cl-some (lambda (tool) (equal (alist-get 'name tool) "page_rotate"))
                     (orpd-test--json (office-reader-pdf-dyn-tools))))))

(provide 'office-reader-pdf-dyn-test)
;;; office-reader-pdf-dyn-test.el ends here
