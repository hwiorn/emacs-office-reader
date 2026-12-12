;;; office-reader-epub-upstream-test.el --- rbook and EPUB specification cases  -*- lexical-binding: t; -*-

;; The scenarios of rbook 0.7.13's own tests (tests/epub*, src/util/uri.rs) and of the EPUB
;; CFI specification, run through this package: `office-reader-epub-mode' on the rbook
;; fixtures, the backend methods, the link and path resolution, metadata edits written by
;; `save-buffer'.  The inventory with every upstream case and its disposition is
;; docs/plans/2026-12-12-upstream-test-port.md; the fixtures' origin is
;; test/fixtures/epub/SOURCES.md.  Module tests skip when `office-reader-epub-dyn' is not
;; built, unless OFFICE_READER_REQUIRE_MODULES lists "epub".

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)

(defconst orepu-test--fixtures
  (expand-file-name "fixtures/epub/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orepu-test--require-module ()
  "Load the EPUB module, or skip unless OFFICE_READER_REQUIRE_MODULES lists epub."
  (let ((ready (or (featurep 'office-reader-epub-dyn) (office-reader-module-path 'epub))))
    (if (member "epub" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                     "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-epub-dyn is not built")))
    (office-reader-require-module 'epub)))

(defun orepu-test--copy (name &optional data)
  "Copy fixture NAME, or write DATA as NAME, into a fresh temporary directory."
  (let* ((dir (make-temp-file "orepu-test" t))
         (file (expand-file-name name dir)))
    (if data
        (with-temp-file file
          (set-buffer-multibyte nil)
          (insert data))
      (copy-file (expand-file-name name orepu-test--fixtures) file))
    file))

(defmacro orepu-test--visiting (file &rest body)
  "Visit FILE, run BODY in its buffer, then kill it."
  (declare (indent 1))
  `(let* ((large-file-warning-threshold nil)
          (office-reader-epub-places-file (make-temp-file "orepu-places" nil ".eld"))
          (buf (find-file-noselect ,file)))
     (unwind-protect
         (with-current-buffer buf
           (switch-to-buffer buf)
           ,@body)
       (when (buffer-live-p buf)
         (with-current-buffer buf (set-buffer-modified-p nil))
         (kill-buffer buf))
       (delete-file office-reader-epub-places-file))))

(defun orepu-test--zip-entry (file entry)
  "The bytes of ENTRY of the zip FILE, as unzip prints them."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (should (zerop (call-process "unzip" nil t nil "-p" file entry)))
    (buffer-string)))

;;;; Link and path resolution (rbook src/util/uri.rs, tests/epub.rs)

(ert-deftest orepu-resolve-folds-dot-segments-and-stays-inside-the-archive ()
  (dolist (case '(("c3.xhtml" "OPS/content/x.xhtml" "/c3.xhtml")
                  ("OPS/content/toc/toc.xhtml" "OPS/content/toc/x.xhtml" "toc.xhtml")
                  ("OPS/content/toc/toc.xhtml" "OPS/content/toc/x.xhtml" "./toc.xhtml")
                  ("OPS/content/toc/toc.xhtml" "OPS/content/toc/x.xhtml" "./././././////./toc.xhtml")
                  ("OPS/content/c1.xhtml" "OPS/content/toc/x.xhtml" "../c1.xhtml")
                  ("OPS/c1.xhtml" "OPS/content/toc/x.xhtml" "../../c1.xhtml")
                  ("c1.xhtml" "OPS/content/toc/x.xhtml" "../../../c1.xhtml")
                  ("c1.xhtml" "OPS/content/toc/x.xhtml" "../../../../c1.xhtml")
                  ("OPS/a/toc.ncx" "OPS/a/b/c/d/e/x.xhtml" "../../../../toc.ncx")))
    (pcase-let ((`(,expected ,base ,ref) case))
      (should (equal expected (car (office-reader-epub--resolve base ref)))))))

(ert-deftest orepu-resolve-ignores-the-query-and-keeps-the-fragment ()
  (should (equal '("OPS/c1.xhtml" . "part-1")
                 (office-reader-epub--resolve "OPS/content/x.xhtml" "../c1.xhtml?q=1#part-1")))
  (should (equal '("OPS/c1.xhtml")
                 (office-reader-epub--resolve "OPS/content/x.xhtml" "../c1.xhtml?q=1")))
  (should (equal '("OPS/c2.xhtml" . "start")
                 (office-reader-epub--resolve "OPS/x.xhtml" "c2.xhtml?abc=xyz#start")))
  (should (equal '("OPS/x.xhtml" . "here") (office-reader-epub--resolve "OPS/x.xhtml" "#here"))))

(ert-deftest orepu-resolve-decodes-escaped-names-and-never-leaves-the-archive ()
  (should (equal "file name with spaces.css"
                 (car (office-reader-epub--resolve "EPUB/c1.xhtml" "../file%20name%20with%20spaces.css"))))
  (should (equal "etc/passwd"
                 (car (office-reader-epub--resolve "EPUB/c1.xhtml" "../../../../../../etc/passwd"))))
  (should (equal "한/글.xhtml"
                 (car (office-reader-epub--resolve "x.xhtml" "%ED%95%9C/%EA%B8%80.xhtml"))))
  (should (equal '("a/한/글 a.xhtml" . "앵커")
                 (office-reader-epub--resolve "a/x.xhtml" "한/글 a.xhtml#앵커"))))

(ert-deftest orepu-only-a-scheme-makes-a-link-external ()
  (dolist (external '("https://ab.c" "mailto:a@b.c" "a:link" "x.y.z+a+b+c-1-2-3:123"))
    (should-not (office-reader-epub--resolve "OPS/x.xhtml" external)))
  (dolist (local '("1https://ab.c" ":abc" "not a scheme:..." "dir/a:b.xhtml"))
    (should (office-reader-epub--resolve "OPS/x.xhtml" local)))
  (should-not (office-reader-epub--resolve "OPS/x.xhtml" "")))

;;;; The rbook example book (tests/epub/{toc,spine,metadata}.rs)

(ert-deftest orepu-example-book-lists-the-spine-and-the-nested-toc ()
  (orepu-test--require-module)
  (orepu-test--visiting (orepu-test--copy "rbook-example.epub")
    (should (eq major-mode 'office-reader-epub-mode))
    (should buffer-read-only)
    (should (= 5 (office-reader-page-count)))
    (should (equal '((1 "The Cover" 0) (1 "rbook Chapter 1" 2)
                     (2 "rbook Chapter 1a" 3) (1 "rbook Chapter 2" 4))
                   (office-reader-backend-outline 'epub office-reader--doc)))))

(ert-deftest orepu-example-toc-entry-with-a-query-opens-its-chapter-at-the-fragment ()
  (orepu-test--require-module)
  (orepu-test--visiting (orepu-test--copy "rbook-example.epub")
    (office-reader-epub-goto-toc-entry "rbook Chapter 1")
    (should (= 2 office-reader-epub--chapter))
    (should (looking-at "rbook c1"))
    (office-reader-epub-goto-toc-entry "rbook Chapter 1a")
    (should (= 3 office-reader-epub--chapter))
    (should (looking-at "rbook c1.2"))))

(ert-deftest orepu-example-links-resolve-to-chapter-and-fragment ()
  (orepu-test--require-module)
  (orepu-test--visiting (orepu-test--copy "rbook-example.epub")
    (office-reader-epub-goto 2)
    (dolist (case '(("To top" "EPUB/c1.xhtml" . "start")
                    ("Next section" "EPUB/c1a.xhtml")
                    ("Next chapter" "EPUB/c2.xhtml" . "start")
                    ("Table of Contents" "toc.xhtml")))
      (goto-char (point-min))
      (should (search-forward (car case) nil t))
      (goto-char (match-beginning 0))
      (should (equal (cdr case) (let ((link (office-reader-epub--link-at)))
                                  (if (cdr link) (cons (car link) (cdr link)) (list (car link)))))))
    (goto-char (point-min))
    (search-forward "Next chapter")
    (goto-char (match-beginning 0))
    (office-reader-epub-follow-link)
    (should (= 4 office-reader-epub--chapter))))

(ert-deftest orepu-example-metadata-keeps-repeated-elements-in-order ()
  (orepu-test--require-module)
  (orepu-test--visiting (orepu-test--copy "rbook-example.epub")
    (let ((metadata (office-reader-epub-dyn-metadata office-reader--doc)))
      (should (equal '("This is not the main title" "A subtitle" "Example EPUB")
                     (plist-get metadata :title)))
      (should (equal '("John Doe") (plist-get metadata :creator)))
      (should (= 3 (length (plist-get metadata :subject)))))))

(ert-deftest orepu-epub2-package-without-a-spine-opens-with-no-pages ()
  (orepu-test--require-module)
  (orepu-test--visiting (orepu-test--copy "rbook-epub2.epub")
    (should (eq major-mode 'office-reader-epub-mode))
    (should (= 0 (office-reader-page-count)))
    (should (equal "" (buffer-string)))
    (should (equal '("John Doe") (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :creator)))))

(ert-deftest orepu-spine-entry-without-a-manifest-item-does-not-stop-the-others ()
  (orepu-test--require-module)
  (orepu-test--visiting (orepu-test--copy "rbook-relaxed.epub")
    (should (= 4 (office-reader-page-count)))
    (should (= 1 office-reader-epub--chapter))
    (should (string-match-p "Chapter" (buffer-string)))
    (office-reader-epub-goto 0)
    (should (string-match-p "\\[cover is not in the book's manifest\\]" (buffer-string)))
    (should (equal "EPUB" mode-name))
    (should (equal '("")
                   (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :format)))))

;;;; Files that are not usable books

(ert-deftest orepu-files-that-are-not-books-signal-an-error-that-says-why ()
  (orepu-test--require-module)
  (let ((good (with-temp-buffer
                (set-buffer-multibyte nil)
                (insert-file-contents-literally (expand-file-name "rbook-example.epub" orepu-test--fixtures))
                (buffer-string))))
    (dolist (case `(("empty.epub" . "")
                    ("text.epub" . "plain text, not an EPUB")
                    ("cut.epub" . ,(substring good 0 (/ (length good) 2)))))
      (let ((file (orepu-test--copy (car case) (cdr case))))
        (let ((err (should-error (office-reader-backend-open 'epub file nil))))
          (should (string-match-p "." (error-message-string err))))))))

;;;; Metadata edit and raw-copy save (tests/epub/write.rs)

(ert-deftest orepu-metadata-edit-saves-and-rewrites-only-the-package-document ()
  (orepu-test--require-module)
  (skip-unless (executable-find "unzip"))
  (let ((file (orepu-test--copy "rbook-example.epub"))
        (original (expand-file-name "rbook-example.epub" orepu-test--fixtures)))
    (orepu-test--visiting file
      (office-reader-toggle-read-only)
      (office-reader-epub-edit-metadata "creator" '("Jane Roe"))
      (save-buffer))
    (orepu-test--visiting file
      (should (equal '("Jane Roe") (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :creator)))
      (should (equal '("This is not the main title" "A subtitle" "Example EPUB")
                     (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title))))
    (dolist (entry '("EPUB/c1.xhtml" "EPUB/c2.xhtml" "toc.ncx" "toc.xhtml" "META-INF/container.xml"))
      (should (equal (orepu-test--zip-entry original entry) (orepu-test--zip-entry file entry))))
    (should-not (equal (orepu-test--zip-entry original "EPUB/example.opf")
                       (orepu-test--zip-entry file "EPUB/example.opf")))))

;;;; CFI positions (EPUB CFI specification, rbook reader cursor)

(ert-deftest orepu-cfi-of-every-chapter-start-resolves-back-to-the-same-chapter ()
  (orepu-test--require-module)
  (orepu-test--visiting (orepu-test--copy "rbook-example.epub")
    (dolist (index '(0 1 2 3 4))
      (office-reader-epub-goto index)
      (let ((cfi (office-reader-epub-cfi-at)))
        (should (string-prefix-p "epubcfi(/6/" cfi))
        (office-reader-epub-goto (if (= index 0) 1 0))
        (goto-char (office-reader-epub--cfi-position cfi))
        (should (= index office-reader-epub--chapter))))))

(ert-deftest orepu-cfi-specification-example-names-the-spine-item-by-its-step ()
  (orepu-test--require-module)
  (orepu-test--visiting (orepu-test--copy "rbook-example.epub")
    (pcase-let ((`(,index . ,_) (office-reader-epub-dyn-cfi-resolve office-reader--doc "epubcfi(/6/6!/4/2/1:0)")))
      (should (= 2 index)))
    (should-error (office-reader-epub-dyn-cfi-resolve office-reader--doc "epubcfi(/6/40!/4/2/1:0)"))
    (should-error (office-reader-epub-dyn-cfi-resolve office-reader--doc "not a cfi"))))

(provide 'office-reader-epub-upstream-test)
;;; office-reader-epub-upstream-test.el ends here
