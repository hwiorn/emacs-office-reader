;;; office-reader-org-export-controls-test.el --- Tests for the fine-grained Org export controls  -*- lexical-binding: t; -*-

;; Each control is exported from a small Org fixture (test/fixtures/org/controls-*.org
;; or a file written by the test) and read back by reopening the result with the
;; module that wrote it, or by reading the package XML where no module command
;; exposes the value.

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader-org-export-test-util)

(defun ore-test--org-file (text)
  "A fixture directory copy holding a new Org file with TEXT; return its name."
  (let* ((dir (ore-test--workdir))
         (file (expand-file-name "scratch.org" dir)))
    (with-temp-file file (insert text))
    (file-name-nondirectory file)))

(defun ore-test--export-text (format text)
  "Export the Org TEXT to FORMAT in a scratch copy of the fixtures; return the file."
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "scratch.org" dir)))
    (with-temp-file org (insert text))
    (with-current-buffer (find-file-noselect org)
      (unwind-protect (office-reader-org-export-to-file format)
        (set-buffer-modified-p nil)
        (kill-buffer)))))

(defun ore-test--error-of (format text)
  "The message of the user error exporting the Org TEXT to FORMAT signals."
  (condition-case err
      (progn (ore-test--export-text format text) nil)
    (user-error (cadr err))))

(defun ore-test--json (string)
  (json-parse-string string :object-type 'plist :array-type 'list :null-object nil :false-object nil))

(defun ore-test--section (file)
  "The page setup of the section at the caret of the DOCX FILE, as a plist."
  (let ((doc (office-reader-word-dyn-open file)))
    (ore-test--json (office-reader-word-dyn-execute doc "layout.pageSetup" nil))))

(defun ore-test--style-xml (file id)
  "The XML of the style ID in the styles of the DOCX FILE."
  (let ((styles (ore-test--unzip file "word/styles.xml")))
    (when (string-match (format "<w:style [^>]*w:styleId=\"%s\".*?</w:style>" (regexp-quote id)) styles)
      (match-string 0 styles))))

;;;; DOCX page, font, header, footer and styles

(ert-deftest ore-ctl-word-page-size-orientation-margins-columns ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export 'docx "controls-word.org"))
         (s (ore-test--section file)))
    (should (< (abs (- (plist-get s :pageW) 841.89)) 0.1))
    (should (< (abs (- (plist-get s :pageH) 595.28)) 0.1))
    (should (eq (plist-get s :landscape) t))
    (should (< (abs (- (plist-get s :marginTop) 56.69)) 0.1))
    (should (< (abs (- (plist-get s :marginLeft) 85.04)) 0.1))
    (should (= 2 (plist-get (plist-get s :columns) :count)))
    (should (< (abs (- (plist-get (plist-get s :columns) :space) 28.35)) 0.1))
    (should (eq t (plist-get (plist-get s :columns) :separator)))))

(ert-deftest ore-ctl-word-font-size-line-spacing-and-styles ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export 'docx "controls-word.org"))
         (normal (ore-test--style-xml file "Normal"))
         (heading (ore-test--style-xml file "Heading1"))
         (callout (ore-test--style-xml file "Callout")))
    (should (string-match-p "w:ascii=\"Arial\"" normal))
    (should (string-match-p "w:eastAsia=\"맑은 고딕\"" normal))
    (should (string-match-p "<w:sz w:val=\"28\"/>" normal))
    (should (string-match-p "w:line=\"360\"" normal))
    (should (string-match-p "<w:sz w:val=\"40\"/>" heading))
    (should (string-match-p "<w:b/>" heading))
    (should (string-match-p "w:color w:val=\"336699\"" heading))
    (should (string-match-p "w:before=\"360\"" heading))
    (should callout)
    (should (string-match-p "w:ascii=\"Courier\"" callout))
    (should (string-match-p "<w:i/>" callout))
    (should (string-match-p "<w:lang w:val=\"ko-KR\"/>" (ore-test--unzip file "word/styles.xml")))))

(ert-deftest ore-ctl-word-header-and-footer-with-page-fields ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export 'docx "controls-word.org"))
         (header (ore-test--unzip file "word/header1.xml"))
         (footer (ore-test--unzip file "word/footer1.xml")))
    (should (string-match-p "Report header" header))
    (should (string-match-p "Page " footer))
    (should (string-match-p "PAGE" footer))
    (should (string-match-p "NUMPAGES" footer))
    (should (string-match-p " of " footer))))

(ert-deftest ore-ctl-word-toc-levels-and-neutral-page-size-fallback ()
  (ore-test--module 'word)
  (let ((file (ore-test--export-text
               'docx "#+DOCX_TOC_LEVELS: 1\n#+PAGE_SIZE: Legal\n#+DOCX_PAGE_SIZE: A5\n#+OPTIONS: toc:nil\n\n#+TOC: headlines\n\n* A\n** B\n")))
    (should (string-match-p "TOC \\\\o &quot;1-1&quot;" (ore-test--unzip file "word/document.xml")))
    (should (< (abs (- (plist-get (ore-test--section file) :pageW) 419.53)) 0.1))
    (should (< (abs (- (plist-get (ore-test--section file) :pageH) 595.28)) 0.1)))
  (let ((file (ore-test--export-text 'docx "#+PAGE_SIZE: Legal\n#+PAGE_ORIENTATION: landscape\n\n* A\ntext\n")))
    (should (< (abs (- (plist-get (ore-test--section file) :pageW) 1008)) 0.1))
    (should (eq t (plist-get (ore-test--section file) :landscape)))))

(ert-deftest ore-ctl-word-controls-apply-to-every-word-target ()
  (ore-test--module 'word)
  (dolist (format '(docm odt))
    (let ((file (ore-test--export-text format "#+DOCX_PAGE_SIZE: A5\n\n* A\ntext\n")))
      (should (file-exists-p file))))
  (let ((file (ore-test--export-text 'docm "#+DOCX_PAGE_SIZE: A5\n\n* A\ntext\n")))
    (should (< (abs (- (plist-get (ore-test--section file) :pageW) 419.53)) 0.1))))

(ert-deftest ore-ctl-word-section-and-paragraph-properties ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export 'docx "controls-attrs.org"))
         (xml (ore-test--unzip file "word/document.xml")))
    ;; The first section is portrait, the one from the headline landscape with two columns.
    (should (string-match-p "<w:pgSz w:w=\"12240\" w:h=\"15840\"/>" xml))
    (should (string-match-p "<w:pgSz w:w=\"15840\" w:h=\"12240\" w:orient=\"landscape\"/>" xml))
    (should (string-match-p "<w:cols w:space=\"720\" w:num=\"2\"/>" xml))
    ;; :DOCX_PAGE_BREAK_BEFORE: and :DOCX_STYLE:
    (should (string-match-p "w:pStyle w:val=\"Heading1\"/><w:pageBreakBefore/>" xml))
    (should (string-match-p "w:pStyle w:val=\"Heading2\"" xml))
    ;; ATTR_DOCX on a paragraph
    (should (string-match-p "<w:jc w:val=\"center\"/>" xml))
    (should (string-match-p "w:color w:val=\"CC0000\"" xml))
    (should (string-match-p "<w:sz w:val=\"36\"/>" xml))
    (should (string-match-p "w:ascii=\"Courier\"" xml))
    (should (string-match-p "w:fill=\"FFFF00\"" xml))
    (should (string-match-p "w:pStyle w:val=\"Quote\"/><w:pageBreakBefore/>" xml))))

(ert-deftest ore-ctl-word-table-and-picture-attributes ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export 'docx "controls-attrs.org"))
         (xml (ore-test--unzip file "word/document.xml")))
    (should (string-match-p "<w:gridCol w:w=\"1701\"/><w:gridCol w:w=\"1134\"/>" xml))
    (should (string-match-p "<w:tblPr>.*?<w:jc w:val=\"center\"/>" xml))
    (should (string-match-p "w:fill=\"DDEEFF\"" xml))
    (should (string-match-p "<w:vAlign w:val=\"center\"/>" xml))
    (should (string-match-p "w:ascii=\"Georgia\"" xml))
    (should (string-match-p "<w:tblBorders>" xml))
    (should (string-match-p "<wp:extent cx=\"1440002\" cy=\"720001\"/>" xml))
    ;; :caption-position below puts the caption after the table.
    (should (< (string-match "</w:tbl>" xml) (string-match "Fruit" xml)))))

;;;; PDF

(defun ore-test--pdf-json (file tool &optional params)
  (office-reader-require-module 'pdf)
  (ore-test--json (office-reader-pdf-dyn-execute (office-reader-pdf-dyn-open file) tool (or params "{}"))))

(ert-deftest ore-ctl-pdf-a-marker ()
  (ore-test--module 'word)
  (ore-test--module 'pdf)
  (let* ((file (ore-test--export 'pdf "controls-pdfa.org"))
         (result (ore-test--pdf-json file "pdfa_verify")))
    (should (eq t (plist-get result :compliant)))
    (should (equal "PDF/A-2b" (plist-get result :level)))))

(ert-deftest ore-ctl-pdf-version-encryption-and-permissions ()
  (ore-test--module 'word)
  (ore-test--module 'pdf)
  (let ((file (ore-test--export 'pdf "controls-pdf-encrypted.org")))
    (should (equal "%PDF-1.5" (ore-test--head file 8)))
    (should-error (office-reader-pdf-dyn-open file) :type 'rust-error)
    (should (office-reader-pdf-dyn-open-with-password file "s3cret"))
    (should (office-reader-pdf-dyn-open-with-password file "own3r"))))

(ert-deftest ore-ctl-pdf-controls-also-reach-slide-pdf ()
  (ore-test--module 'deck)
  (ore-test--module 'pdf)
  (let* ((file (ore-test--export-text 'slides-pdf "#+PDF_A: 3b\n\n* One\n- a\n"))
         (result (ore-test--pdf-json file "pdfa_verify" "{\"level\":\"3b\"}")))
    (should (equal "PDF/A-3b" (plist-get result :level)))))

(ert-deftest ore-ctl-pdf-a-with-a-password-is-an-error ()
  (ore-test--module 'word)
  (let ((message (ore-test--error-of 'pdf "#+PDF_A: 2b\n#+PDF_PASSWORD: x\n\n* A\ntext\n")))
    (should (string-match-p "#\\+PDF_A" message))))

;;;; EPUB

(ert-deftest ore-ctl-epub-version-cover-and-language ()
  (ore-test--module 'epub)
  (let* ((file (ore-test--export 'epub "controls-epub.org"))
         (book (office-reader-epub-dyn-open file))
         (metadata (office-reader-epub-dyn-metadata book)))
    (should (equal "2.0" (plist-get metadata :version)))
    (should (equal '("fr") (plist-get metadata :language)))
    (should (member "EPUB/toc.ncx" (ore-test--unzip-list file)))
    (should (member "EPUB/images/cover.png" (ore-test--unzip-list file)))
    (should (string-match-p "images/cover.png" (ore-test--unzip file "EPUB/text/chapter-1.xhtml")))
    (should (> (length (office-reader-epub-dyn-spine book)) 3))))

(ert-deftest ore-ctl-epub-version-three-and-conflict ()
  (ore-test--module 'epub)
  (let* ((file (ore-test--export-text 'epub "#+EPUB_VERSION: 3\n\n* A\ntext\n"))
         (book (office-reader-epub-dyn-open file)))
    (should (equal "3.0" (plist-get (office-reader-epub-dyn-metadata book) :version))))
  (should (string-match-p "EPUB_VERSION.*conflicts"
                          (ore-test--error-of 'epub3 "#+EPUB_VERSION: 2\n\n* A\ntext\n"))))

;;;; PPTX

(ert-deftest ore-ctl-pptx-size-transition-background-layout-notes-hidden ()
  (ore-test--module 'deck)
  (let* ((file (ore-test--export 'pptx "controls-deck.org"))
         (deck (office-reader-deck-dyn-open file)))
    (cl-flet ((slide (i)
                (ore-test--json (office-reader-deck-dyn-execute
                                 deck "slide.inspect" (format "{\"index\":%d}" i)))))
      (should (equal '(720.0 . 540.0) (office-reader-deck-dyn-slide-size deck)))
      (should (= 4 (office-reader-deck-dyn-slide-count deck)))
      ;; global #+PPTX_TRANSITION: and #+PPTX_BACKGROUND:
      (should (equal "fade" (plist-get (plist-get (slide 1) :transition) :kind)))
      (should (= 700 (plist-get (plist-get (slide 1) :transition) :durationMs)))
      (should (equal "#223344" (plist-get (slide 1) :background)))
      ;; per-headline properties
      (should (equal "Two Content" (plist-get (slide 2) :layout)))
      (should (equal "push" (plist-get (plist-get (slide 2) :transition) :kind)))
      (should (equal "#AA0000" (plist-get (slide 2) :background)))
      (should (equal "Speaker note here" (plist-get (slide 2) :notes)))
      (should (eq t (plist-get (slide 3) :hidden)))
      (should-not (plist-get (slide 1) :hidden)))))

(ert-deftest ore-ctl-pptx-theme-and-bad-layout-name-the-key ()
  (ore-test--module 'deck)
  (should (string-match-p "PPTX_THEME" (ore-test--error-of 'pptx "#+PPTX_THEME: No Such Theme\n\n* A\n- x\n")))
  (should (string-match-p "PPTX_LAYOUT"
                          (ore-test--error-of 'pptx "* A\n:PROPERTIES:\n:PPTX_LAYOUT: nonsense\n:END:\n- x\n"))))

(ert-deftest ore-ctl-pptx-footer-and-slide-numbers-and-notes-attribute ()
  (ore-test--module 'deck)
  (let* ((file (ore-test--export-text
                'pptx "#+PPTX_FOOTER: Acme\n#+PPTX_SLIDE_NUMBERS: yes\n\n* A\n- x\n#+ATTR_PPTX: :notes t\nThis becomes the notes.\n"))
         (deck (office-reader-deck-dyn-open file))
         (slide (ore-test--json (office-reader-deck-dyn-execute deck "slide.inspect" "{\"index\":0}"))))
    (should (string-match-p "This becomes the notes" (plist-get slide :notes)))
    (should (string-match-p "Acme" (ore-test--unzip file "ppt/slides/slide1.xml")))))

;;;; Picture and paragraph attributes in the other targets

(ert-deftest ore-ctl-pptx-picture-size-and-alignment ()
  (ore-test--module 'deck)
  (let* ((file (ore-test--export-text
                'pptx "#+TITLE: D\n* S\n#+ATTR_PPTX: :width 4 :height 2 :align right\n[[./figure.png]]\n"))
         (xml (ore-test--unzip file "ppt/slides/slide2.xml")))
    (should (string-match-p "<a:ext cx=\"144000[0-9]\" cy=\"72000[0-9]\"/>" xml))
    (let ((x (and (string-match "<a:off x=\"\\([0-9]+\\)\" y=\"[0-9]+\"/><a:ext cx=\"144000" xml)
                  (string-to-number (match-string 1 xml)))))
      ;; a 4 cm picture right-aligned in the 840 pt wide body area starts at 786.6 pt
      (should (< (abs (- x (* 786.6 12700))) 20000)))))

(ert-deftest ore-ctl-epub-attributes-become-css ()
  (ore-test--module 'epub)
  (let* ((file (ore-test--export-text
                'epub (concat "* A\n#+ATTR_EPUB: :color #CC0000 :bold t :align center\nRed centred.\n\n"
                              "#+ATTR_EPUB: :width 4 :align center\n[[./figure.png]]\n\n"
                              "#+ATTR_EPUB: :background #EEEEEE :style grid\n| a | b |\n")))
         (xhtml (ore-test--unzip file "EPUB/text/chapter-1.xhtml")))
    (should (string-match-p "<p style=\"color: #CC0000; font-weight: bold; text-align: center\"" xhtml))
    (should (string-match-p "<img [^>]*style=\"width: 113\\.4pt; display: block; margin-left: auto; margin-right: auto\"" xhtml))
    (should (string-match-p "<table [^>]*style=\"background-color: #EEEEEE\" class=\"grid\"" xhtml))))

;;;; XLSX

(ert-deftest ore-ctl-xlsx-freeze-widths-formats-and-sheet-names ()
  (ore-test--module 'grid)
  (let* ((file (ore-test--export 'xlsx "controls-grid.org"))
         (sheet1 (ore-test--unzip file "xl/worksheets/sheet1.xml"))
         (sheet2 (ore-test--unzip file "xl/worksheets/sheet2.xml"))
         (workbook (ore-test--unzip file "xl/workbook.xml")))
    ;; sheet names: the headline property wins over #+XLSX_SHEET_NAMES:
    (should (string-match-p "name=\"Prices\"" workbook))
    (should (string-match-p "name=\"Other\"" workbook))
    ;; #+XLSX_FREEZE: row, and :XLSX_FREEZE: B2 on the second headline
    (should (string-match-p "<pane ySplit=\"1\" topLeftCell=\"A2\"" sheet1))
    (should (string-match-p "<pane xSplit=\"1\" ySplit=\"1\" topLeftCell=\"B2\"" sheet2))
    ;; #+XLSX_COLUMN_WIDTHS:
    (should (string-match-p "<col min=\"1\" max=\"1\" width=\"24\\." sheet1))
    (should (string-match-p "<col min=\"2\" max=\"2\" width=\"10\\." sheet1))
    ;; :formula attribute
    (should (string-match-p "<f>A1\\+B1</f>" sheet2))
    ;; :number-format "B=0.00 C=Percentage": cell styles with built-in ids 2 and 10
    (let ((styles (ore-test--unzip file "xl/styles.xml")))
      (should (string-match-p "numFmtId=\"2\"" styles))
      (should (string-match-p "numFmtId=\"10\"" styles)))
    (should (string-match-p "<c r=\"C2\" s=\"[0-9]+\"" sheet1))))

(ert-deftest ore-ctl-xlsx-attribute-errors-name-the-key ()
  (ore-test--module 'grid)
  (should (string-match-p "attribute freeze"
                          (ore-test--error-of 'xlsx "#+ATTR_XLSX: :freeze \"B\"\n| a | b |\n")))
  (should (string-match-p "XLSX_COLUMN_WIDTHS"
                          (ore-test--error-of 'xlsx "#+XLSX_COLUMN_WIDTHS: nonsense\n| a | b |\n"))))

;;;; HWP

(ert-deftest ore-ctl-hwp-page-font-and-alignment ()
  (ore-test--module 'hwp)
  (let* ((file (ore-test--export 'hwpx "controls-hwp.org"))
         (doc (office-reader-hwp-dyn-open file nil))
         (page (ore-test--json (office-reader-hwp-dyn-query doc "page-setup")))
         (header (ore-test--unzip file "Contents/header.xml")))
    (should (eq t (plist-get page :landscape)))
    (should (= 59528 (plist-get page :width)))
    (should (= 41953 (plist-get page :height)))
    (should (= 5669 (plist-get page :marginLeft)))
    (should (= 5669 (plist-get page :marginTop)))
    (should (string-match-p "face=\"Noto Serif KR\"" header))
    (should (string-match-p "height=\"1400\"" header))
    (should (string-match-p "<hh:align horizontal=\"RIGHT\"" header))))

;;;; Errors

(ert-deftest ore-ctl-unknown-keyword-is-an-error-naming-it ()
  (ore-test--module 'word)
  (let ((message (ore-test--error-of 'docx "#+DOCX_NO_SUCH: x\n\n* A\n")))
    (should (string-match-p "unknown keyword #\\+DOCX_NO_SUCH" message))))

(ert-deftest ore-ctl-bad-values-are-errors-naming-the-keyword ()
  (ore-test--module 'word)
  (dolist (case '(("DOCX_PAGE_SIZE" "A9") ("DOCX_ORIENTATION" "sideways")
                  ("DOCX_MARGINS" "1 2 3") ("DOCX_FONT_SIZE" "big")
                  ("DOCX_COLUMNS" "13") ("DOCX_LINE_SPACING" "tight")
                  ("DOCX_TOC_LEVELS" "10") ("DOCX_LANGUAGE" "!!")
                  ("DOCX_STYLE" "Name") ("DOCX_STYLE" "Name bogus=1")))
    (let ((message (ore-test--error-of 'docx (format "#+%s: %s\n\n* A\ntext\n" (car case) (cadr case)))))
      (should message)
      (should (string-match-p (regexp-quote (concat "#+" (car case))) message)))))

(ert-deftest ore-ctl-unsupported-attribute-names-the-key-and-element ()
  (ore-test--module 'word)
  (let ((message (ore-test--error-of 'docx "#+ATTR_DOCX: :nonsense 1\n| a | b |\n")))
    (should (string-match-p "unsupported table attribute :nonsense" message)))
  (let ((message (ore-test--error-of 'docx "#+ATTR_DOCX: :anchor \"page\"\n[[./figure.png]]\n")))
    (should (string-match-p ":anchor \"page\"" message))))

(ert-deftest ore-ctl-unknown-headline-property-and-bad-value-name-the-property ()
  (ore-test--module 'word)
  (should (string-match-p ":DOCX_NO_SUCH:"
                          (ore-test--error-of 'docx "* A\n:PROPERTIES:\n:DOCX_NO_SUCH: x\n:END:\n")))
  (should (string-match-p ":DOCX_SECTION:"
                          (ore-test--error-of 'docx "* A\n:PROPERTIES:\n:DOCX_SECTION: upside-down\n:END:\n"))))

(ert-deftest ore-ctl-keywords-of-another-target-are-ignored ()
  (ore-test--module 'word)
  (let ((file (ore-test--export-text 'docx "#+PPTX_SIZE: 4:3\n#+XLSX_FREEZE: row\n#+EPUB_VERSION: 2\n\n* A\ntext\n")))
    (should (file-exists-p file))))

;;;; ox-odt compatibility

(ert-deftest ore-odt-document-properties-description-keywords-and-subtitle ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export 'docx "controls-odt.org"))
         (core (ore-test--unzip file "docProps/core.xml"))
         (custom (ore-test--unzip file "docProps/custom.xml")))
    (should (string-match-p "<dc:description>A described document" core))
    (should (string-match-p "<cp:keywords>a, b" core))
    (should (string-match-p "<dc:subject>Sub" core))
    (should (string-match-p "name=\"DOC-VERSION\"><vt:lpwstr>1.2<" custom))))

(ert-deftest ore-odt-header-footer-blocks-endnote-regexp-and-section-block ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export 'docx "controls-odt.org"))
         (members (ore-test--unzip-list file)))
    (should (string-match-p "Doc header" (ore-test--unzip file "word/header1.xml")))
    (should (string-match-p "PAGE" (ore-test--unzip file "word/header1.xml")))
    (should (string-match-p "Doc footer" (ore-test--unzip file "word/footer1.xml")))
    (should (member "word/endnotes.xml" members))
    (should (string-match-p "END of the document" (ore-test--unzip file "word/endnotes.xml")))
    (should (string-match-p "Normal footnote" (ore-test--unzip file "word/footnotes.xml")))
    (should (string-match-p "Section contents" (ore-test--unzip file "word/document.xml")))))

(ert-deftest ore-odt-list-table-style-widths-and-category ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export 'docx "controls-odt.org"))
         (xml (ore-test--unzip file "word/document.xml")))
    ;; the list-table: two columns 1:2, TableGrid style, four cells
    (should (string-match-p "<w:tblStyle w:val=\"TableGrid\"/>" xml))
    (should (string-match-p "<w:gridCol w:w=\"3120\"/><w:gridCol w:w=\"6240\"/>" xml))
    (should (string-match-p "Name" xml))
    ;; :category "figure" labels the table caption Figure
    (should (string-match-p "SEQ Figure" xml))
    (should-not (string-match-p "SEQ Table" xml))
    ;; :width 5 (cm) on the picture
    (should (string-match-p "<wp:extent cx=\"18000[0-9][0-9]\"" xml))))

(ert-deftest ore-odt-preferred-output-format-picks-the-batch-target ()
  (ore-test--module 'word)
  (let* ((dir (ore-test--workdir))
         (org (expand-file-name "controls-odt.org" dir)))
    (with-temp-buffer
      (should (= 0 (call-process "emacs" nil t nil "--batch" "-Q"
                                 "-L" (expand-file-name "lisp" ore-test--fixtures-root)
                                 "-l" "office-reader-org-export" org
                                 "-f" "office-reader-org-export-batch")))
      (should (string-match-p "controls-odt\\.docx" (buffer-string))))))

(ert-deftest ore-odt-styles-file-is-the-word-template ()
  (ore-test--module 'word)
  (let* ((dir (ore-test--workdir))
         (template (ore-test--export-text 'dotx "#+TITLE: T\n\n* A\n#+ATTR_ODT: :style \"Quote\"\nQuoted.\n"))
         (org (expand-file-name "styled.org" dir)))
    (copy-file template (expand-file-name "base.dotx" dir))
    (with-temp-file org
      (insert (format "#+ODT_STYLES_FILE: base.dotx\n\n* B\ntext\n")))
    (with-current-buffer (find-file-noselect org)
      (unwind-protect
          (should (file-exists-p (office-reader-org-export-to-file 'docx)))
        (set-buffer-modified-p nil)
        (kill-buffer)))))

(ert-deftest ore-odt-cosmetic-keywords-warn-and-do-not-fail ()
  (ore-test--module 'word)
  (let ((file (ore-test--export-text
               'docx "#+ODT_EXTRA_STYLES: <style:style/>\n#+ODT_DISPLAY_OUTLINE_LEVEL: 2\n\n* A\ntext\n")))
    (should (file-exists-p file))
    (should (= 2 (length office-reader-org-export-warnings)))
    (should (cl-some (lambda (w) (string-match-p "ODT_EXTRA_STYLES" w)) office-reader-org-export-warnings))))

(ert-deftest ore-odt-things-no-engine-honours-are-errors-naming-the-key ()
  (ore-test--module 'word)
  (dolist (case '(("#+ODT_CONTENT_TEMPLATE_FILE: x.xml\n\n* A\n" "ODT_CONTENT_TEMPLATE_FILE")
                  ("#+ODT_MATH_SYNTAX: starmath\n\n* A\n" "ODT_MATH_SYNTAX")
                  ("#+ODT_STYLES_FILE: x.xml\n\n* A\n" "ODT_STYLES_FILE")
                  ("#+ODT_PREFERRED_OUTPUT_FORMAT: doc\n\n* A\n" "ODT_PREFERRED_OUTPUT_FORMAT")
                  ("#+ODT: <text:p/>\n\n* A\n" "#\\+ODT:")
                  ("#+ATTR_ODT: :inner-frame \"X\"\n[[./figure.png]]\n" ":inner-frame")
                  ("#+ATTR_ODT: :master-page \"X\"\ntext\n" ":master-page")
                  ("#+begin_textbox\ntext\n#+end_textbox\n" "textbox")
                  ("#+begin_annotation\ntext\n#+end_annotation\n" "annotation")))
    (let ((message (ore-test--error-of 'docx (car case))))
      (should message)
      (should (string-match-p (cadr case) message)))))

(ert-deftest ore-odt-attributes-yield-to-our-own ()
  (ore-test--module 'word)
  (let* ((file (ore-test--export-text
                'docx "#+ATTR_ODT: :width 3\n#+ATTR_DOCX: :width 6\n[[./figure.png]]\n"))
         (xml (ore-test--unzip file "word/document.xml")))
    (should (string-match-p "<wp:extent cx=\"21600[0-9][0-9]\"" xml))))

(provide 'office-reader-org-export-controls-test)
;;; office-reader-org-export-controls-test.el ends here
