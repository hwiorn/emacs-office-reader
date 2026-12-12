;;; office-reader-org-export-test.el --- Tests for the Org export backend  -*- lexical-binding: t; -*-

;; Exports test/fixtures/org/sample.org to every format through the package's
;; own engines, reopens the result with the same modules and asserts its
;; structure.  Tests of a format skip when that module is not built, unless
;; OFFICE_READER_REQUIRE_MODULES lists it.

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'org)
(require 'office-reader)
(require 'office-reader-org-export)

(defconst ore-test--fixtures
  (expand-file-name "fixtures/org/" (file-name-directory (or load-file-name buffer-file-name))))

(defconst ore-test--fixtures-root
  (expand-file-name "../../../" ore-test--fixtures)
  "The root of the checkout.")

(defun ore-test--module (format)
  "Load FORMAT's module, or skip unless OFFICE_READER_REQUIRE_MODULES lists it."
  (let ((ready (or (featurep (office-reader-module-feature format))
                   (office-reader-module-path format))))
    (if (member (symbol-name format)
                (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip (format "office-reader-%s-dyn is not built" format))))
    (office-reader-require-module format)))

(defun ore-test--workdir ()
  "A fresh directory holding a copy of the fixtures; return its name."
  (let ((dir (make-temp-file "ore-test" t)))
    (copy-directory ore-test--fixtures dir nil t t)
    (file-name-as-directory dir)))

(defun ore-test--export (format &optional name)
  "Export the sample (or fixture NAME) to FORMAT in a scratch copy; return the file."
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name (or name "sample.org") dir)))
    (with-current-buffer (find-file-noselect org)
      (unwind-protect
          (office-reader-org-export-to-file format)
        (set-buffer-modified-p nil)
        (kill-buffer)))))

(defun ore-test--unzip (file member)
  "Contents of archive MEMBER of FILE, or skip when unzip is missing."
  (unless (executable-find "unzip") (ert-skip "unzip is missing"))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (call-process "unzip" nil t nil "-p" file member)
    (decode-coding-string (buffer-string) 'utf-8)))

(defun ore-test--unzip-list (file)
  "Member names of the archive FILE."
  (unless (executable-find "unzip") (ert-skip "unzip is missing"))
  (with-temp-buffer
    (call-process "unzip" nil t nil "-Z1" file)
    (split-string (buffer-string) "\n" t)))

(defun ore-test--count (regexp string)
  (let ((n 0) (start 0))
    (while (string-match regexp string start)
      (setq n (1+ n) start (match-end 0)))
    n))

(defun ore-test--lines (text)
  (split-string text "\n"))

;;;; DOCX and PDF

(defun ore-test--docx ()
  (ore-test--module 'word)
  (ore-test--export 'docx))

(ert-deftest ore-docx-headings-and-text ()
  (let* ((file (ore-test--docx))
         (doc (office-reader-word-dyn-open file))
         (text (office-reader-word-dyn-text doc))
         (outline (mapcar (lambda (e) (cons (nth 0 e) (nth 1 e)))
                          (office-reader-word-dyn-outline doc))))
    (should (string-suffix-p ".docx" file))
    (should (member '(1 . "소개 Introduction") outline))
    (should (member '(2 . "목록 Lists") outline))
    (should (member '(1 . "표와 그림 Tables and Figures") outline))
    (should (member '(2 . "수식 Math") outline))
    (should (string-match-p "굵게, 기울임, 밑줄, 취소선, 코드, verbatim 서식과" text))
    (should (string-match-p "오피스 내보내기 Export Sample" text))
    (should (string-match-p "def hello(name):" text))
    (should (string-match-p "인용문입니다" text))))

(ert-deftest ore-word-engine-formats-write-opendocument-and-rtf ()
  "ODT, OTT, FODT and RTF go through the Word engine and reopen with the same outline."
  (ore-test--module 'word)
  (dolist (spec '((odt "PK" "mimetypeapplication/vnd.oasis.opendocument.text")
                  (ott "PK" "mimetypeapplication/vnd.oasis.opendocument.text-template")
                  (fodt "<?xml" "office:document")
                  (rtf "{\\rtf1" nil)))
    (pcase-let* ((`(,format ,magic ,marker) spec)
                 (file (ore-test--export format))
                 (bytes (with-temp-buffer
                          (set-buffer-multibyte nil)
                          (insert-file-contents-literally file)
                          (buffer-string)))
                 (doc (office-reader-word-dyn-open file))
                 (outline (mapcar (lambda (e) (cons (nth 0 e) (nth 1 e)))
                                  (office-reader-word-dyn-outline doc))))
      (should (string-suffix-p (format ".%s" format) file))
      (should (string-prefix-p magic bytes))
      (when marker (should (string-search marker bytes)))
      (should (member '(1 . "소개 Introduction") outline))
      (should (string-match-p "인용문입니다" (office-reader-word-dyn-text doc))))))

(ert-deftest ore-docx-lists-tables-and-math ()
  (let* ((doc (office-reader-word-dyn-open (ore-test--docx)))
         (lines (ore-test--lines (office-reader-word-dyn-text doc))))
    (should (member "사과 apple" lines))
    (should (member "중첩 항목 nested" lines))
    (should (member "첫째 first" lines))
    (should (cl-some (lambda (l) (string-prefix-p "용어" l)) lines))
    (should (member "이름\t수량\t가격\t합계" lines))
    (should (member "사과\t3\t1.5\t4.5" lines))
    (should (cl-some (lambda (l) (string-match-p "\\`Table 1" l)) lines))
    (should (cl-some (lambda (l) (string-match-p "\\`Figure 1" l)) lines))))

(ert-deftest ore-docx-real-footnotes-toc-equations-and-image ()
  (let* ((file (ore-test--docx))
         (document (ore-test--unzip file "word/document.xml"))
         (footnotes (ore-test--unzip file "word/footnotes.xml")))
    (should (= 2 (ore-test--count "<w:footnoteReference " document)))
    (should (string-match-p "첫 번째 각주 본문입니다" footnotes))
    (should (string-match-p "이름 있는 각주 본문입니다" footnotes))
    (should (string-match-p "TOC " document))
    (should (= 2 (ore-test--count "<m:oMath>" document)))
    (should (string-match-p "<w:pageBreakBefore/>" document))
    (should (string-match-p "SEQ Table" document))
    (let* ((first-table (progn (string-match "<w:tblGrid>\\(.*?\\)</w:tblGrid>" document)
                               (match-string 1 document)))
           (widths (mapcar #'string-to-number
                           (let (found (start 0))
                             (while (string-match "w:w=\"\\([0-9]+\\)\"" first-table start)
                               (push (match-string 1 first-table) found)
                               (setq start (match-end 0)))
                             (nreverse found)))))
      (should (= 4 (length widths)))
      (should (< (* 2.5 (nth 1 widths)) (nth 0 widths) (* 3.5 (nth 1 widths)))))
    (should (string-match-p "SEQ Figure" document))
    (should (cl-some (lambda (m) (string-prefix-p "word/media/" m)) (ore-test--unzip-list file)))
    (should (string-match-p "https://example.org/office" (ore-test--unzip file "word/_rels/document.xml.rels")))
    (should (string-match-p "홍길동" (ore-test--unzip file "docProps/core.xml")))))

(ert-deftest ore-docx-page-break-at-the-end-still-breaks ()
  (ore-test--module 'word)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "tail.org" dir)))
    (with-temp-file org (insert "* H\ntext\n\n#+PAGEBREAK:\n"))
    (let ((file (with-current-buffer (find-file-noselect org)
                  (unwind-protect (office-reader-org-export-to-file 'docx)
                    (set-buffer-modified-p nil) (kill-buffer)))))
      (should (string-match-p "<w:br w:type=\"page\"/>\\|<w:pageBreakBefore/>"
                              (ore-test--unzip file "word/document.xml"))))))

(ert-deftest ore-docx-missing-image-is-an-error-naming-the-file ()
  (ore-test--module 'word)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "missing.org" dir)))
    (with-temp-file org (insert "* H\n[[file:nope.png]]\n"))
    (with-current-buffer (find-file-noselect org)
      (unwind-protect
          (let ((err (should-error (office-reader-org-export-to-file 'docx))))
            (should (string-match-p "nope\\.png" (error-message-string err))))
        (set-buffer-modified-p nil)
        (kill-buffer)))))

(ert-deftest ore-pdf-has-the-text-and-pages ()
  (ore-test--module 'word)
  (ore-test--module 'pdf)
  (let* ((file (ore-test--export 'pdf))
         (doc (office-reader-pdf-dyn-open file))
         (text (mapconcat (lambda (i) (office-reader-pdf-dyn-text doc i))
                          (number-sequence 0 (1- (office-reader-pdf-dyn-page-count doc)))
                          "\n")))
    (should (>= (office-reader-pdf-dyn-page-count doc) 2))
    (should (string-match-p "Introduction" text))
    (should (string-match-p (regexp-quote "𝑎2+𝑏2=𝑐2") (replace-regexp-in-string "[ \n]" "" text)))))

(ert-deftest ore-docx-template-styles-replace-the-importers-formatting ()
  (ore-test--module 'word)
  (let* ((dir (ore-test--workdir))
         (html (expand-file-name "tpl.html" dir))
         (template (expand-file-name "tpl.docx" dir))
         (org (expand-file-name "templated.org" dir)))
    (with-temp-file html (insert "<html><body><h1>x</h1></body></html>"))
    (let ((doc (office-reader-word-dyn-open html)))
      (office-reader-word-dyn-execute
       doc "styles.modify" (json-serialize '(:style "Heading1" :chr (:color "FF0000" :size 40))))
      (office-reader-word-dyn-save doc template))
    (with-temp-file org
      (insert "#+DOCX_TEMPLATE: tpl.docx\n* Head\nPlain *bold* and ~mono~ text.\n"))
    (let* ((file (with-current-buffer (find-file-noselect org)
                   (unwind-protect (office-reader-org-export-to-file 'docx)
                     (set-buffer-modified-p nil) (kill-buffer))))
           (styles (ore-test--unzip file "word/styles.xml"))
           (document (ore-test--unzip file "word/document.xml")))
      (should (string-match-p "w:styleId=\"Heading1\".*?w:color w:val=\"FF0000\"" styles))
      (should-not (string-match-p "Times New Roman" document))
      (should (string-match-p "<w:b/>[^\n]*bold" document))
      (should (string-match-p "Courier New[^\n]*mono" document)))))

;;;; PPTX

(defun ore-test--slide-texts (doc)
  (cl-loop for i below (office-reader-deck-dyn-slide-count doc)
           collect (office-reader-deck-dyn-slide-text doc i)))

(defun ore-test--slide-shapes (doc index)
  "Shapes of slide INDEX as a list of plists."
  (office-reader-deck-dyn-goto-slide doc index)
  (let ((json (office-reader-deck-dyn-execute doc "slide.inspect"
                                              (json-serialize (list :index index)))))
    (append (plist-get (json-parse-string json :object-type 'plist :array-type 'list) :shapes) nil)))

(ert-deftest ore-pptx-slides-follow-level-one-headings ()
  (ore-test--module 'deck)
  (let* ((file (ore-test--export 'pptx))
         (doc (office-reader-deck-dyn-open file))
         (texts (ore-test--slide-texts doc)))
    (should (= 5 (office-reader-deck-dyn-slide-count doc)))
    (should (string-prefix-p "오피스 내보내기 Export Sample\n홍길동" (nth 0 texts)))
    (should (string-prefix-p "소개 Introduction\n" (nth 1 texts)))
    (should (string-prefix-p "표와 그림 Tables and Figures" (nth 2 texts)))
    (should (string-prefix-p "코드와 인용 Code and Quotes" (nth 3 texts)))
    (should (string-prefix-p "Footnote section" (nth 4 texts)))
    ;; deeper headings and lists are bullets of the slide
    (should (string-match-p "목록 Lists" (nth 1 texts)))
    (should (string-match-p "중첩 항목 nested" (nth 1 texts)))
    (should (string-match-p "굵게, 기울임" (nth 1 texts)))
    (should (string-match-p "def hello" (nth 3 texts)))))

(ert-deftest ore-pptx-notes-tables-and-pictures ()
  (ore-test--module 'deck)
  (let* ((doc (office-reader-deck-dyn-open (ore-test--export 'pptx)))
         (shapes (ore-test--slide-shapes doc 2))
         (kinds (mapcar (lambda (s) (plist-get s :kind)) shapes)))
    (should (string-match-p "발표자 노트" (office-reader-deck-dyn-notes doc 1)))
    (should (= 2 (cl-count "table" kinds :test #'equal)))
    (should (member "picture" kinds))
    (let ((cells (apply #'append
                        (plist-get (plist-get (cl-find "table" shapes :key (lambda (s) (plist-get s :kind))
                                                       :test #'equal)
                                              :table)
                                   :cells))))
      (should (member "사과" cells))
      (should (member "12.5" cells)))))

(ert-deftest ore-pptx-slide-level-two-makes-level-one-section-slides ()
  (ore-test--module 'deck)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "levels.org" dir)))
    (with-temp-file org
      (insert "#+PPTX_SLIDE_LEVEL: 2\n* Part\n** Slide A\n- one\n*** Deep\ntext\n** Slide B\n"))
    (let* ((file (with-current-buffer (find-file-noselect org)
                   (unwind-protect (office-reader-org-export-to-file 'pptx)
                     (set-buffer-modified-p nil) (kill-buffer))))
           (texts (ore-test--slide-texts (office-reader-deck-dyn-open file))))
      (should (equal (mapcar (lambda (s) (car (split-string s "\n"))) texts)
                     '("Part" "Slide A" "Slide B")))
      (should (string-match-p "Deep" (nth 1 texts)))
      (should (string-match-p "text" (nth 1 texts))))))

;;;; XLSX

(defun ore-test--cell (doc cell &optional sheet)
  "Engine answer for CELL of SHEET in DOC as a plist."
  (json-parse-string (office-reader-grid-dyn-cell-get doc cell sheet)
                     :object-type 'plist :array-type 'list))

(ert-deftest ore-xlsx-one-sheet-per-table-named-by-name-or-caption ()
  (ore-test--module 'grid)
  (let* ((doc (office-reader-grid-dyn-open (ore-test--export 'xlsx)))
         (sheets (mapcar (lambda (sheet) (aref sheet 0)) (office-reader-grid-dyn-sheets doc))))
    (should (equal sheets '("fruit" "분기 매출 Quarterly sales")))))

(ert-deftest ore-xlsx-cells-numbers-and-translated-formulas ()
  (ore-test--module 'grid)
  (let* ((doc (office-reader-grid-dyn-open (ore-test--export 'xlsx)))
         (cell (lambda (ref) (ore-test--cell doc ref 0))))
    (should (equal (plist-get (funcall cell "A1") :value) "이름"))
    (should (equal (plist-get (funcall cell "A3") :value) "배"))
    (should (= (plist-get (funcall cell "B2") :value) 3))
    (should (= (plist-get (funcall cell "C2") :value) 1.5))
    (should (equal (plist-get (funcall cell "D2") :formula) "=B2*C2"))
    (should (= (plist-get (funcall cell "D3") :value) 8))
    (should (equal (plist-get (funcall cell "D4") :formula) "=SUM(D2:D3)"))
    (should (= (plist-get (funcall cell "D4") :value) 12.5))))

(ert-deftest ore-xlsx-attr-chart-makes-a-chart-and-header-is-bold ()
  (ore-test--module 'grid)
  (let ((doc (office-reader-grid-dyn-open (ore-test--export 'xlsx))))
    (should (= 0 (length (office-reader-grid-dyn-charts doc 0))))
    (should (= 1 (length (office-reader-grid-dyn-charts doc 1))))
    (should (plist-get (plist-get (plist-get (ore-test--cell doc "A1" 1) :style) :font) :bold))))

(ert-deftest ore-xlsx-without-tables-is-an-error ()
  (ore-test--module 'grid)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "notables.org" dir)))
    (with-temp-file org (insert "* Only text\n"))
    (with-current-buffer (find-file-noselect org)
      (unwind-protect
          (should (string-match-p "no table"
                                  (error-message-string
                                   (should-error (office-reader-org-export-to-file 'xlsx)))))
        (set-buffer-modified-p nil)
        (kill-buffer)))))

;;;; EPUB

(ert-deftest ore-epub-chapters-metadata-and-navigation ()
  (ore-test--module 'epub)
  (let* ((doc (office-reader-epub-dyn-open (ore-test--export 'epub)))
         (metadata (office-reader-epub-dyn-metadata doc))
         (toc (office-reader-epub-dyn-toc doc)))
    (should (= 5 (length (office-reader-epub-dyn-spine doc))))
    (should (equal (plist-get metadata :title) '("오피스 내보내기 Export Sample")))
    (should (equal (plist-get metadata :creator) '("홍길동")))
    (should (equal (plist-get metadata :language) '("ko")))
    (should (equal (mapcar (lambda (n) (plist-get n :label)) toc)
                   '("오피스 내보내기 Export Sample" "소개 Introduction" "표와 그림 Tables and Figures"
                     "코드와 인용 Code and Quotes" "Footnote section")))
    (let ((intro (nth 1 toc)))
      (should (equal (mapcar (lambda (n) (plist-get n :label)) (plist-get intro :children))
                     '("목록 Lists")))
      (should (= 1 (plist-get intro :spine))))))

(ert-deftest ore-epub-validates-and-keeps-footnotes-tables-and-pictures ()
  (ore-test--module 'epub)
  (let* ((doc (office-reader-epub-dyn-open (ore-test--export 'epub)))
         (errors (cl-remove-if-not (lambda (f) (eq (plist-get f :severity) 'error))
                                   (office-reader-epub-dyn-validate doc)))
         (intro (office-reader-epub-dyn-chapter-xhtml doc 1))
         (figures (office-reader-epub-dyn-chapter-xhtml doc 2)))
    (should (null errors))
    (should (string-match-p "<a [^>]*href=\"#fn\\.1\"" intro))
    (should (string-match-p "첫 번째 각주 본문입니다" intro))
    (should (string-match-p "이름 있는 각주 본문입니다" intro))
    (should (string-match-p "<caption>[^<]*과일 가격표" figures))
    (should (string-match-p "<td[^>]*>사과</td>" figures))
    (should (string-match-p "<figcaption>[^<]*파란 그림" figures))
    (should (string-match-p "<img src=\"../images/figure.png\"" figures))
    (should (string-prefix-p "\211PNG" (office-reader-epub-dyn-resource doc "../images/figure.png"
                                                                         "EPUB/text/chapter-3.xhtml")))))

;;;; HWPX and HWP

(defun ore-test--hwp-doc (format)
  (ore-test--module 'hwp)
  (office-reader-hwp-dyn-open (ore-test--export format) nil))

(ert-deftest ore-hwpx-headings-paragraphs-lists-and-tables ()
  (let* ((doc (ore-test--hwp-doc 'hwpx))
         (text (office-reader-hwp-dyn-text doc))
         (lines (ore-test--lines text))
         (outline (mapcar (lambda (e) (cons (nth 0 e) (nth 1 e))) (office-reader-hwp-dyn-outline doc))))
    (should (member '(1 . "소개 Introduction") outline))
    (should (member '(2 . "목록 Lists") outline))
    (should (member '(1 . "표와 그림 Tables and Figures") outline))
    (should (member '(2 . "수식 Math") outline))
    (should (member "오피스 내보내기 Export Sample" lines))
    (should (string-match-p "굵게, 기울임, 밑줄, 취소선, 코드, verbatim 서식과 외부 링크를 포함합니다" text))
    (should (member "• 사과 apple" lines))
    (should (member "  • 중첩 항목 nested" lines))
    (should (member "1. 첫째 first" lines))
    (should (cl-some (lambda (l) (string-prefix-p "용어: 설명입니다" l)) lines))
    (should (cl-some (lambda (l) (string-match-p "\\`표 1: 과일 가격표" l)) lines))
    (dolist (cell '("이름" "수량" "사과" "4.5" "12.5" "Q3" "120"))
      (should (member cell lines)))
    (should (member "def hello(name):" lines))
    (should (member "그림 1: 파란 그림 Blue figure" lines))))

(ert-deftest ore-hwpx-footnotes-links-pictures-and-emphasis ()
  (ore-test--module 'hwp)
  (let* ((file (ore-test--export 'hwpx))
         (section (ore-test--unzip file "Contents/section0.xml"))
         (header (ore-test--unzip file "Contents/header.xml")))
    (should (= 2 (ore-test--count "<hp:footNote " section)))
    (should (string-match-p "첫 번째 각주 본문입니다" section))
    (should (string-match-p "이름 있는 각주 본문입니다" section))
    (should (string-match-p "https\\\\?://example\\.org/office" section))
    (should (string-match-p "<hp:equation" section))
    (should (string-match-p "<hp:pic " section))
    (should (cl-some (lambda (m) (string-prefix-p "BinData/" m)) (ore-test--unzip-list file)))
    (cl-flet ((char-properties (text)
                (should (string-match (format "charPrIDRef=\"\\([0-9]+\\)\"[^>]*><hp:t>%s</hp:t>" text)
                                      section))
                (let ((id (match-string 1 section)))
                  (should (string-match (format "<hh:charPr id=\"%s\".*?</hh:charPr>" id) header))
                  (match-string 0 header))))
      (let ((bold (char-properties "굵게")) (italic (char-properties "기울임")))
        (should (string-match-p "<hh:bold" bold))
        (should-not (string-match-p "<hh:italic" bold))
        (should (string-match-p "<hh:italic" italic))
        (should-not (string-match-p "<hh:bold" italic))))))

(ert-deftest ore-hwp-binary-format-saves-and-reopens ()
  (let* ((doc (ore-test--hwp-doc 'hwp))
         (text (office-reader-hwp-dyn-text doc)))
    (should (string-match-p "소개 Introduction" text))
    (should (string-match-p "사과" text))
    (should (equal (office-reader-hwp-dyn-source-format doc) 'hwp))))

(ert-deftest ore-remote-pictures-are-errors-in-every-path ()
  (ore-test--module 'word)
  (ore-test--module 'deck)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "remote.org" dir)))
    (with-temp-file org (insert "* H\n[[https://example.org/x.png]]\n"))
    (dolist (format '(docx pptx))
      (with-current-buffer (find-file-noselect org)
        (unwind-protect
            (should (string-match-p "https://example.org/x.png"
                                    (error-message-string
                                     (should-error (office-reader-org-export-to-file format)))))
          (set-buffer-modified-p nil)
          (kill-buffer))))))

(ert-deftest ore-unsupported-attributes-are-errors-naming-the-key ()
  (ore-test--module 'word)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "attr.org" dir)))
    (with-temp-file org (insert "* H\n#+ATTR_DOCX: :anchor page\n[[file:figure.png]]\n"))
    (with-current-buffer (find-file-noselect org)
      (unwind-protect
          (should (string-match-p ":anchor"
                                  (error-message-string
                                   (should-error (office-reader-org-export-to-file 'docx)))))
        (set-buffer-modified-p nil)
        (kill-buffer)))))

(ert-deftest ore-docx-table-style-attribute-applies-the-style ()
  (ore-test--module 'word)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "style.org" dir)))
    (with-temp-file org (insert "#+ATTR_DOCX: :style GridTable4AccentBlue\n| a | b |\n| 1 | 2 |\n"))
    (let ((file (with-current-buffer (find-file-noselect org)
                  (unwind-protect (office-reader-org-export-to-file 'docx)
                    (set-buffer-modified-p nil) (kill-buffer)))))
      (should (string-match-p "<w:tblStyle w:val=\"GridTable4AccentBlue\"" (ore-test--unzip file "word/document.xml"))))))

;;;; Dispatcher, batch and tools

(ert-deftest ore-menu-registers-office-under-o-with-every-format ()
  (let* ((backend (org-export-get-backend 'office))
         (entry (org-export-backend-menu backend))
         (keys (mapcar #'car (nth 2 entry))))
    (should (eq (car entry) ?O))
    (should (equal (sort (copy-sequence keys) #'<)
                   (sort (string-to-list "dDpPoOtTfFrRsSxXeEhHwW") #'<)))
    (dolist (item (nth 2 entry))
      (should (functionp (nth 2 item))))))

(ert-deftest ore-menu-entry-exports-to-file ()
  (ore-test--module 'grid)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "sample.org" dir))
         (entry (cl-find ?x (nth 2 (org-export-backend-menu (org-export-get-backend 'office)))
                         :key #'car)))
    (with-current-buffer (find-file-noselect org)
      (unwind-protect (funcall (nth 2 entry) nil nil nil nil)
        (set-buffer-modified-p nil) (kill-buffer)))
    (should (file-exists-p (expand-file-name "sample.xlsx" dir)))))

(defun ore-test--batch (dir &rest args)
  "Run office-reader-org-export-batch in a fresh Emacs on sample.org of DIR with ARGS."
  (with-temp-buffer
    (let ((status (apply #'call-process
                         (expand-file-name invocation-name invocation-directory) nil t nil
                         "--batch" "-Q" "-L" (expand-file-name "lisp" ore-test--fixtures-root)
                         "-l" "office-reader-org-export"
                         (expand-file-name "sample.org" dir)
                         "-f" "office-reader-org-export-batch" args)))
      (cons status (buffer-string)))))

(ert-deftest ore-batch-exports-the-formats-named-on-the-command-line ()
  (ore-test--module 'grid)
  (ore-test--module 'epub)
  (let* ((dir (ore-test--workdir))
         (result (ore-test--batch dir "xlsx" "epub")))
    (should (= 0 (car result)))
    (should (file-exists-p (expand-file-name "sample.xlsx" dir)))
    (should (file-exists-p (expand-file-name "sample.epub" dir)))
    (should-not (file-exists-p (expand-file-name "sample.docx" dir)))))

(ert-deftest ore-batch-takes-the-format-from-export-format-keyword ()
  (ore-test--module 'grid)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "sample.org" dir)))
    (with-temp-file org (insert "#+EXPORT_FORMAT: xlsx\n| a | 1 |\n"))
    (should (= 0 (car (ore-test--batch dir))))
    (should (file-exists-p (expand-file-name "sample.xlsx" dir)))))

(ert-deftest ore-batch-without-a-format-fails-and-says-which-are-known ()
  (let* ((dir (ore-test--workdir))
         (result (ore-test--batch dir)))
    (should-not (= 0 (car result)))
    (should (string-match-p "no format" (cdr result)))
    (should (string-match-p "docx" (cdr result)))))

(ert-deftest ore-update-recalculates-tables-before-export-without-touching-the-source ()
  (ore-test--module 'grid)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "calc.org" dir)))
    (with-temp-file org
      (insert "| 2 | 3 |  |\n#+TBLFM: $3=$1*$2\n"))
    (let* ((file (with-current-buffer (find-file-noselect org)
                   (unwind-protect (office-reader-org-export-to-file 'xlsx)
                     (set-buffer-modified-p nil) (kill-buffer))))
           (doc (office-reader-grid-dyn-open file)))
      (should (equal (plist-get (ore-test--cell doc "C1" 0) :formula) "=A1*B1"))
      (should (= 6 (plist-get (ore-test--cell doc "C1" 0) :value)))
      (should (equal (with-temp-buffer (insert-file-contents org) (buffer-string))
                     "| 2 | 3 |  |\n#+TBLFM: $3=$1*$2\n")))))

(defun ore-test--tool (&rest args)
  "Run tools/org2office with ARGS; return (STATUS . OUTPUT)."
  (with-temp-buffer
    (let ((status (apply #'call-process
                         (expand-file-name "tools/org2office" ore-test--fixtures-root)
                         nil t nil args)))
      (cons status (buffer-string)))))

(ert-deftest ore-tool-rebuilds-only-stale-outputs ()
  (ore-test--module 'grid)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "sample.org" dir))
         (out (expand-file-name "sample.xlsx" dir)))
    (should (= 0 (car (ore-test--tool "xlsx" org))))
    (should (file-exists-p out))
    (set-file-times out (time-subtract (current-time) 3600))
    (set-file-times org (time-subtract (current-time) 7200))
    (let ((before (file-attribute-modification-time (file-attributes out))))
      (let ((result (ore-test--tool "xlsx" org)))
        (should (= 0 (car result)))
        (should (string-match-p "up to date" (cdr result))))
      (should (equal before (file-attribute-modification-time (file-attributes out))))
      (set-file-times org (current-time))
      (should (= 0 (car (ore-test--tool "xlsx" org))))
      (should (time-less-p before (file-attribute-modification-time (file-attributes out)))))))

(ert-deftest ore-tool-recurses-and-reads-export-format-keywords ()
  (ore-test--module 'grid)
  (let* ((dir (ore-test--workdir))
         (sub (expand-file-name "sub/" dir)))
    (make-directory sub)
    (with-temp-file (expand-file-name "nested.org" sub)
      (insert "#+EXPORT_FORMAT: xlsx\n| a | 1 |\n"))
    (should (= 0 (car (ore-test--tool "-r" dir))))
    (should (file-exists-p (expand-file-name "nested.xlsx" sub)))))

(ert-deftest ore-makefile-rules-build-office-files-from-org ()
  (ore-test--module 'grid)
  (unless (executable-find "make") (ert-skip "make is missing"))
  (let* ((dir (ore-test--workdir)))
    (with-temp-buffer
      (should (= 0 (call-process "make" nil t nil "-C" dir "-f"
                                 (expand-file-name "tools/org2office.mk" ore-test--fixtures-root)
                                 "sample.xlsx")))
      (should (file-exists-p (expand-file-name "sample.xlsx" dir)))
      (erase-buffer)
      (call-process "make" nil t nil "-C" dir "-f"
                    (expand-file-name "tools/org2office.mk" ore-test--fixtures-root) "sample.xlsx")
      (should (string-match-p "up to date" (buffer-string))))))

(provide 'office-reader-org-export-test)
;;; office-reader-org-export-test.el ends here
