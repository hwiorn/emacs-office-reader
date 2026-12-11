;;; office-reader-epub-dyn-test.el --- Tests for the EPUB dynamic module  -*- lexical-binding: t; -*-

;; Loads the module built by
;;   cargo build --release --manifest-path rust/epub-dyn/Cargo.toml
;; and drives open, metadata, spine, TOC, rendition, annotated chapters and
;; CFI, chapter/metadata/resource edits, split/merge, validation, save and
;; reopen on the fixtures in test/fixtures/epub.

(require 'ert)
(require 'cl-lib)

(defconst oret-test--root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name)))))

(defconst oret-test--module
  (expand-file-name
   (concat "rust/epub-dyn/target/release/liboffice_reader_epub_dyn"
           (if (eq system-type 'darwin) ".dylib" ".so"))
   oret-test--root))

(defun oret-test--fixture (name)
  "Absolute path of EPUB fixture NAME."
  (expand-file-name (concat "test/fixtures/epub/" name) oret-test--root))

(defun oret-test--load ()
  "Load the EPUB module, or skip when it has not been built."
  (unless (featurep 'office-reader-epub-dyn)
    (unless (file-exists-p oret-test--module)
      (ert-skip (format "module not built: %s" oret-test--module)))
    (module-load oret-test--module)))

(defmacro oret-test--with-copy (var fixture &rest body)
  "Bind VAR to a temporary copy of FIXTURE while running BODY."
  (declare (indent 2))
  (let ((dir (make-symbol "dir")))
    `(let* ((,dir (make-temp-file "oret-" t))
            (,var (expand-file-name ,fixture ,dir)))
       (unwind-protect
           (progn (copy-file (oret-test--fixture ,fixture) ,var) ,@body)
         (delete-directory ,dir t)))))

(defun oret-test--toc-find (toc label)
  "TOC entry with LABEL anywhere in TOC."
  (cl-loop for entry in toc
           thereis (if (equal (plist-get entry :label) label)
                       entry
                     (oret-test--toc-find (plist-get entry :children) label))))

(ert-deftest oret-test-read-package ()
  "Metadata, spine, TOC and rendition of EPUB 2, EPUB 3 and fixed layout."
  (oret-test--load)
  (let* ((doc (office-reader-epub-dyn-open (oret-test--fixture "epub3-ko.epub")))
         (md (office-reader-epub-dyn-metadata doc))
         (spine (office-reader-epub-dyn-spine doc))
         (ko (oret-test--toc-find (office-reader-epub-dyn-toc doc) "제2장 한국어")))
    (should (equal (plist-get md :title) '("프로브 책 Probe Book")))
    (should (equal (plist-get md :version) "3.0"))
    (should (= (length spine) 4))
    (should (equal (plist-get (nth 3 spine) :href) "EPUB/text/ch002.xhtml"))
    (should (eq (plist-get (nth 3 spine) :linear) t))
    (should (equal (plist-get ko :fragment) "ch2"))
    (should (= (plist-get ko :spine) 3))
    (should (eq (plist-get (office-reader-epub-dyn-rendition doc) :layout) 'reflowable))
    (should-not (office-reader-epub-dyn-modified-p doc)))
  (let ((doc (office-reader-epub-dyn-open (oret-test--fixture "epub2.epub"))))
    (should (equal (plist-get (office-reader-epub-dyn-metadata doc) :version) "2.0"))
    (should (= (plist-get (oret-test--toc-find (office-reader-epub-dyn-toc doc) "Section 1.1") :spine) 2)))
  (let* ((doc (office-reader-epub-dyn-open (oret-test--fixture "fixed-layout.epub")))
         (png (office-reader-epub-dyn-resource doc "img/p1.png" "OPS/p1.xhtml")))
    (should (eq (plist-get (office-reader-epub-dyn-rendition doc) :layout) 'pre-paginated))
    (should (eq (plist-get (office-reader-epub-dyn-rendition doc) :spread) 'none))
    (should-not (multibyte-string-p png))
    (should (string-prefix-p "\211PNG" png))))

(ert-deftest oret-test-cfi-round-trip ()
  "Every character of the Korean chapter maps to a CFI and back."
  (oret-test--load)
  (let* ((doc (office-reader-epub-dyn-open (oret-test--fixture "epub3-ko.epub")))
         (annotated (office-reader-epub-dyn-chapter-annotated doc 3))
         (nodes (cdr annotated))
         (start 0))
    (should (string-match-p "<span data-cfi-node=\"1\">안녕하세요" (car annotated)))
    (dolist (node nodes)
      (pcase-let ((`(,path ,chunk-offset ,text) node))
        (dotimes (i (1+ (length text)))
          (let ((cfi (office-reader-epub-dyn-cfi-make doc 3 path (+ chunk-offset i))))
            (should (equal (office-reader-epub-dyn-cfi-resolve doc cfi)
                           (cons 3 (+ start i))))))
        (setq start (+ start (length text)))))
    (should (equal (office-reader-epub-dyn-cfi-make doc 3 "/4/2[ch2]/4/1" 3)
                   "epubcfi(/6/8!/4/2[ch2]/4/1:3)"))
    (should-error (office-reader-epub-dyn-cfi-resolve doc "not a cfi") :type 'rust-error)))

(ert-deftest oret-test-edit-save-reopen ()
  "Chapter, metadata and resource edits survive save and reopen."
  (oret-test--load)
  (oret-test--with-copy path "epub3-ko.epub"
    (let* ((doc (office-reader-epub-dyn-open path))
           (xhtml (office-reader-epub-dyn-chapter-xhtml doc 3))
           (png (unibyte-string #x89 ?P ?N ?G #x0d #x0a #x1a #x0a #xff #x00)))
      (should-error (office-reader-epub-dyn-set-chapter doc 3 "<p>open") :type 'rust-error)
      (should-not (office-reader-epub-dyn-modified-p doc))
      (office-reader-epub-dyn-set-chapter
       doc 3 (replace-regexp-in-string "더 많은 텍스트." "편집한 문장." xhtml t t))
      (office-reader-epub-dyn-set-metadata
       doc '(:title "새 제목" :creator ("김작가" "Second") :date nil))
      (should (equal (office-reader-epub-dyn-add-resource doc "EPUB/media/new.png" "image/png" png nil)
                     "new.png"))
      (office-reader-epub-dyn-add-resource doc "EPUB/styles/extra.css" "text/css" "p { color: 빨강 }" nil)
      (office-reader-epub-dyn-rename-resource doc "EPUB/media/file0.png" "EPUB/images/pic.png")
      (should (string-match-p "src=\"../images/pic.png\"" (office-reader-epub-dyn-chapter-xhtml doc 2)))
      (should-not (cl-find 'error (office-reader-epub-dyn-validate doc)
                           :key (lambda (f) (plist-get f :severity))))
      (should (office-reader-epub-dyn-modified-p doc))
      (office-reader-epub-dyn-save doc path)
      (should-not (office-reader-epub-dyn-modified-p doc))
      (let* ((again (office-reader-epub-dyn-open path))
             (md (office-reader-epub-dyn-metadata again)))
        (should (string-match-p "편집한 문장" (office-reader-epub-dyn-chapter-xhtml again 3)))
        (should (equal (plist-get md :title) '("새 제목")))
        (should (equal (plist-get md :creator) '("김작가" "Second")))
        (should-not (plist-member md :date))
        (should (equal (office-reader-epub-dyn-resource again "EPUB/media/new.png" nil) png))
        (should (equal (decode-coding-string
                        (office-reader-epub-dyn-resource again "EPUB/styles/extra.css" nil) 'utf-8)
                       "p { color: 빨강 }"))
        (office-reader-epub-dyn-remove-resource again "EPUB/images/pic.png")
        (let ((broken (cl-find 'error (office-reader-epub-dyn-validate again)
                               :key (lambda (f) (plist-get f :severity)))))
          (should (equal (plist-get broken :file) "EPUB/text/ch001.xhtml"))
          (should (= (plist-get broken :line) 18)))))))

(ert-deftest oret-test-split-merge ()
  "Split updates spine and TOC; merge restores them; both persist."
  (oret-test--load)
  (oret-test--with-copy path "epub2.epub"
    (let* ((doc (office-reader-epub-dyn-open path))
           (xhtml (office-reader-epub-dyn-chapter-xhtml doc 2))
           (at (with-temp-buffer
                 (insert xhtml)
                 (goto-char (point-min))
                 (search-forward "<div id=\"s11\"")
                 (1- (position-bytes (match-beginning 0))))))
      (should (= (office-reader-epub-dyn-split-chapter doc 2 at) 3))
      (should (= (length (office-reader-epub-dyn-spine doc)) 5))
      (office-reader-epub-dyn-save doc path)
      (let* ((split (office-reader-epub-dyn-open path))
             (s11 (oret-test--toc-find (office-reader-epub-dyn-toc split) "Section 1.1")))
        (should (equal (plist-get s11 :href) "EPUB/text/ch001-1.xhtml"))
        (should (= (plist-get s11 :spine) 3))
        (office-reader-epub-dyn-merge-chapters split 2)
        (office-reader-epub-dyn-save split path))
      (let* ((merged (office-reader-epub-dyn-open path))
             (s11 (oret-test--toc-find (office-reader-epub-dyn-toc merged) "Section 1.1")))
        (should (= (length (office-reader-epub-dyn-spine merged)) 4))
        (should (equal (plist-get s11 :href) "EPUB/text/ch001.xhtml"))
        (should (string-match-p "Intro text\\.\\(.\\|\n\\)*Section 1\\.1"
                                (office-reader-epub-dyn-chapter-xhtml merged 2)))))))

(provide 'office-reader-epub-dyn-test)
;;; office-reader-epub-dyn-test.el ends here
