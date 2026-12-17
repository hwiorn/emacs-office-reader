;;; office-reader-to-org-test.el --- Tests for Weavon-backed document-to-Org conversion -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `office-reader-to-org.el' backed by `office-reader-weavon-dyn'
;; (https://github.com/weavon/weavon), covering direct HTML/Markdown string
;; conversion, registry integration, and real fixtures across all 7 document
;; formats (Word, HWP, PDF, EPUB, Deck, Grid, DjVu) plus `office-reader-api-export'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-to-org)
(require 'office-reader-api)
(require 'office-reader-verify-util)

(defun orto--temp-org ()
  "Return a fresh temporary `.org' file path."
  (expand-file-name "out.org" (make-temp-file "orto-" t)))

(defun orto--read (file)
  "Read FILE as UTF-8 text."
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(defun orto--require-weavon ()
  "Ensure the Weavon dynamic module is loaded, or skip the test.
Signals an error instead of skipping when `weavon' is listed in
`OFFICE_READER_REQUIRE_MODULES'."
  (if (or (featurep 'office-reader-weavon-dyn) (office-reader-module-path 'weavon))
      (office-reader-require-module 'weavon)
    (let ((req (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t)))
      (if (member "weavon" req)
          (ert-fail "office-reader-weavon-dyn is required by OFFICE_READER_REQUIRE_MODULES but not built")
        (ert-skip "office-reader-weavon-dyn not built")))))

;;;; Direct Weavon string/HTML/Markdown conversion tests

(ert-deftest orto-weavon-version ()
  (orto--require-weavon)
  (let ((ver (office-reader-weavon-dyn-version)))
    (should (stringp ver))
    (should (not (string-empty-p ver)))))

(ert-deftest orto-html-headings-and-inline ()
  (orto--require-weavon)
  (let ((org (office-reader-to-org-html
              "<h1>Title</h1><h2>Sub</h2><p>Hello <strong>bold</strong>, <em>italic</em>, <code>code</code>, <del>gone</del>, <a href=\"https://example.com\">link</a>.</p>")))
    (should (string-match-p "^\\* Title" org))
    (should (string-match-p "^\\*\\* Sub" org))
    (should (string-match-p "\\*bold\\*" org))
    (should (string-match-p "/italic/" org))
    (should (string-match-p "[=~]code[=~]" org))
    (should (string-match-p "\\+gone\\+" org))
    (should (string-match-p "\\[\\[https://example\\.com\\]\\[link\\]\\]" org))))

(ert-deftest orto-html-standalone-header ()
  (orto--require-weavon)
  (let ((org (office-reader-to-org-html
              "<html><head><title>Spec Doc</title><meta name=\"author\" content=\"Ada\"></head><body><h1>Intro</h1><p>Body</p></body></html>"
              t)))
    (let ((case-fold-search t))
      (should (string-match-p "^#\\+title: Spec Doc" org)))
    (should (string-match-p "^\\* Intro" org))))

(ert-deftest orto-html-lists-nested ()
  (orto--require-weavon)
  (let ((org (office-reader-to-org-html
              "<ul><li>One<ul><li>Nested</li></ul></li><li>Two</li></ul><ol><li>First</li><li>Second</li></ol>")))
    (should (string-match-p "- One" org))
    (should (string-match-p "  - Nested" org))
    (should (string-match-p "- Two" org))
    (should (string-match-p "1\\. First" org))
    (should (string-match-p "2\\. Second" org))))

(ert-deftest orto-html-tables-and-blocks ()
  (orto--require-weavon)
  (let ((org (office-reader-to-org-html
              "<table><thead><tr><th>Name</th><th>Val</th></tr></thead><tbody><tr><td>A</td><td>1</td></tr></tbody></table><blockquote><p>Quoted</p></blockquote><pre><code class=\"language-python\">print(1)</code></pre>")))
    (should (string-match-p "| Name" org))
    (should (string-match-p "| A" org))
    (let ((case-fold-search t))
      (should (string-match-p "#\\+begin_quote" org))
      (should (string-match-p "#\\+begin_src python" org)))
    (should (string-match-p "print(1)" org))))

(ert-deftest orto-markdown-with-footnotes-and-math ()
  (orto--require-weavon)
  (let ((org (office-reader-to-org-string
              "# Notes\n\nEquation $E = mc^2$ and note[^1].\n\n[^1]: Footnote text.\n"
              "markdown" nil)))
    (should (string-match-p "^\\* Notes" org))
    (should (string-match-p "E = mc\\^2" org))
    (should (string-match-p "\\[fn:1\\]" org))
    (should (string-match-p "Footnote text\\." org))))

;;;; Registry tests

(ert-deftest orto-all-seven-org-formats-registered ()
  (dolist (id '(word-org hwp-org pdf-org epub-org deck-org grid-org djvu-org))
    (let ((entry (office-reader-save-format-get id)))
      (should entry)
      (should (equal (office-reader-save-format-extensions entry) '("org")))
      (should (eq (office-reader-save-format-kind entry) 'export)))))

;;;; Fixture conversion tests (7 document formats via Weavon)

(ert-deftest orto-convert-word-fixture ()
  (orto--require-weavon)
  (orv-require 'word)
  (let* ((src (orv-copy 'word))
         (out (orto--temp-org)))
    (orv-visiting src
      (let ((files (office-reader-formats-save 'word-org out)))
        (should (equal files (list out)))
        (let ((text (orto--read out))
              (case-fold-search t))
          (should (string-match-p "^#\\+title:" text))
          (should (> (length (string-trim text)) 20)))))))

(ert-deftest orto-convert-hwp-fixture ()
  (orto--require-weavon)
  (orv-require 'hwp)
  (let* ((src (orv-copy 'hwp "hwp/multipage3.hwpx"))
         (out (orto--temp-org)))
    (orv-visiting src
      (let ((files (office-reader-formats-save 'hwp-org out)))
        (should (equal files (list out)))
        (let ((text (orto--read out))
              (case-fold-search t))
          (should (string-match-p "^#\\+title:" text))
          (should (> (length (string-trim text)) 20)))))))

(ert-deftest orto-convert-grid-fixture ()
  (orto--require-weavon)
  (orv-require 'grid)
  (let* ((src (orv-copy 'grid "grid/multisheet.xlsx"))
         (out (orto--temp-org)))
    (orv-visiting src
      (let ((files (office-reader-formats-save 'grid-org out)))
        (should (equal files (list out)))
        (let ((text (orto--read out))
              (case-fold-search t))
          (should (string-match-p "^#\\+title:" text))
          (should (string-match-p "^|" text)))))))

(ert-deftest orto-convert-deck-fixture ()
  (orto--require-weavon)
  (orv-require 'deck)
  (let* ((src (orv-copy 'deck "deck/sample.pptx"))
         (out (orto--temp-org)))
    (orv-visiting src
      (let ((files (office-reader-formats-save 'deck-org out)))
        (should (equal files (list out)))
        (let ((text (orto--read out))
              (case-fold-search t))
          (should (string-match-p "^#\\+title:" text))
          (should (> (length (string-trim text)) 20)))))))

(ert-deftest orto-convert-epub-fixture ()
  (orto--require-weavon)
  (orv-require 'epub)
  (let* ((src (orv-copy 'epub "epub/epub3-ko.epub"))
         (out (orto--temp-org)))
    (orv-visiting src
      (let ((files (office-reader-formats-save 'epub-org out)))
        (should (equal files (list out)))
        (let ((text (orto--read out))
              (case-fold-search t))
          (should (string-match-p "^#\\+title:" text))
          (should (> (length (string-trim text)) 20)))))))

(ert-deftest orto-convert-pdf-fixture-and-pages-option ()
  (orto--require-weavon)
  (orv-require 'pdf)
  (let* ((src (orv-copy 'pdf "pdf/multipage4.pdf"))
         (out-all (orto--temp-org))
         (out-p1 (orto--temp-org)))
    (orv-visiting src
      (should (equal (office-reader-formats-save 'pdf-org out-all) (list out-all)))
      (should (equal (office-reader-formats-save 'pdf-org out-p1 '(:pages "1")) (list out-p1)))
      (let ((all-text (orto--read out-all))
            (p1-text (orto--read out-p1))
            (case-fold-search t))
        (should (string-match-p "^#\\+title:" all-text))
        (should (string-match-p "^#\\+title:" p1-text))
        (should (> (length all-text) (length p1-text)))))))

(ert-deftest orto-convert-djvu-fixture ()
  (orto--require-weavon)
  (orv-require 'djvu)
  (let* ((src (orv-copy 'djvu "djvu/in-flanders-fields-1921.djvu"))
         (out (orto--temp-org)))
    (orv-visiting src
      (let ((files (office-reader-formats-save 'djvu-org out '(:pages "1"))))
        (should (equal files (list out)))
        (let ((text (orto--read out))
              (case-fold-search t))
          (should (string-match-p "^#\\+title:" text))
          (should (string-match-p "^\\* Page 1" text)))))))

(ert-deftest orto-api-export-autodetects-org-extension ()
  (orto--require-weavon)
  (orv-require 'word)
  (let* ((src (orv-copy 'word))
         (out (orto--temp-org))
         (h (plist-get (office-reader-api-open src) :handle)))
    (unwind-protect
        (let ((res (office-reader-api-export h out)))
          (should (equal (plist-get res :format) "word-org"))
          (should (file-exists-p out))
          (let ((case-fold-search t))
            (should (string-match-p "^#\\+title:" (orto--read out)))))
      (office-reader-api-close h :discard t))))

;;;; Weavon Importer tests

(ert-deftest orto-weavon-lists-readers-and-writers ()
  (orto--require-weavon)
  (let ((info (office-reader-api-weavon-formats)))
    (should (stringp (plist-get info :version)))
    (should (> (length (plist-get info :readers)) 40))
    (should (> (length (plist-get info :writers)) 60))
    (should (seq-contains-p (plist-get info :readers) "markdown"))
    (should (seq-contains-p (plist-get info :readers) "rst"))
    (should (seq-contains-p (plist-get info :writers) "org"))
    (should (seq-contains-p (plist-get info :writers) "typst"))))

(ert-deftest orto-import-markdown-to-org-and-docx ()
  (orto--require-weavon)
  (let* ((dir (make-temp-file "orto-imp-" t))
         (md (expand-file-name "note.md" dir))
         (org-out (expand-file-name "note.org" dir))
         (docx-out (expand-file-name "note.docx" dir)))
    (with-temp-file md
      (insert "---\ntitle: Imported Note\n---\n\n# Section One\n\nHello **world** and `code`.\n"))
    (let ((r1 (office-reader-api-import md :to "org" :output org-out)))
      (should (equal (plist-get r1 :output) org-out))
      (should (file-exists-p org-out))
      (let ((txt (orto--read org-out)) (case-fold-search t))
        (should (string-match-p "#\\+title: Imported Note" txt))
        (should (string-match-p "\\* Section One" txt))
        (should (string-match-p "\\*world\\*" txt))))
    (let ((r2 (office-reader-api-import md :to "docx" :output docx-out)))
      (should (equal (plist-get r2 :output) docx-out))
      (should (file-exists-p docx-out))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally docx-out nil 0 4)
        (should (equal (buffer-string) "PK\3\4"))))))

;;;; Weavon Org Exporter target tests

(ert-deftest orto-org-export-weavon-targets ()
  (orto--require-weavon)
  (require 'office-reader-org-export)
  (let* ((dir (make-temp-file "orto-exp-" t))
         (src (expand-file-name "doc.org" dir)))
    (with-temp-file src
      (insert "#+TITLE: Export Demo\n#+AUTHOR: Ada\n\n* Intro\nHello *bold* and ~code~.\n\n| A | B |\n|---+---|\n| 1 | 2 |\n"))
    (dolist (spec '((gfm . "md") (commonmark . "md") (llm-markdown . "md")
                    (rst . "rst") (typst . "typ") (asciidoc . "adoc")
                    (djot . "dj") (docbook5 . "xml") (jats . "xml")
                    (mediawiki . "wiki") (jira . "jira") (ipynb . "ipynb")
                    (revealjs . "html") (beamer . "tex") (man . "1")
                    (texinfo . "texi") (pandoc-json . "json")))
      (let* ((fmt (car spec))
             (ext (cdr spec))
             (out (expand-file-name (format "out-%s.%s" fmt ext) dir))
             (res (office-reader-api-org-export src fmt :output out)))
        (should (equal (plist-get res :format) (symbol-name fmt)))
        (should (file-exists-p out))
        (should (> (file-attribute-size (file-attributes out)) 10))))))

(ert-deftest orto-weavon-module-discovery-and-emacs-autoloads ()
  (should (memq 'weavon (office-reader-all-module-names)))
  (let ((cands (office-reader--module-candidates 'weavon)))
    (should (cl-some (lambda (p) (string-suffix-p "office-reader-weavon-dyn.so" p)) cands)))
  (orto--require-weavon)
  (with-temp-buffer
    (insert "# Buffer Title\n\nHello **Emacs**.\n")
    (let ((out-buf (office-reader-weavon-convert-buffer "markdown" "org" nil)))
      (unwind-protect
          (with-current-buffer out-buf
            (should (string-match-p "^\\* Buffer Title" (buffer-string)))
            (should (string-match-p "\\*Emacs\\*" (buffer-string))))
        (kill-buffer out-buf)))))

(provide 'office-reader-to-org-test)
;;; office-reader-to-org-test.el ends here
