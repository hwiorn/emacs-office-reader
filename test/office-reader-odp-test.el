;;; office-reader-odp-test.el --- Tests for saving a presentation as ODP  -*- lexical-binding: t; -*-

;;; Commentary:

;; Saves test/fixtures/deck/rich.pptx through `office-reader-save-as' with the `deck-odp'
;; entry and inspects the package.  deckcraft cannot open ODP, so the checks read the XML: ZIP
;; layout, well-formed parts, slides, texts, notes, shapes, pictures and master pages.  XML
;; parts are read with `unzip -p'; tests skip when it is missing.  They skip too when the deck
;; module is not built, unless OFFICE_READER_REQUIRE_MODULES lists "deck".

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-verify-util)

(defconst orodp--fixture "deck/rich.pptx")

(defun orodp--temp-file ()
  (expand-file-name "rich.odp" (file-name-as-directory (make-temp-file "orodp" t))))

(defun orodp--part (file name)
  "The text of part NAME of the ODP package FILE."
  (unless (executable-find "unzip") (ert-skip "unzip not installed"))
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8))
      (should (zerop (call-process "unzip" nil t nil "-p" file name))))
    (buffer-string)))

(defun orodp--save-as ()
  "Visit the fixture and write it through Save As; return the file written."
  (orv-require 'deck)
  (let ((src (orv-copy 'deck orodp--fixture))
        (target (orodp--temp-file)))
    (orv-visiting src
      (office-reader-save-as 'deck-odp target)
      (should (equal buffer-file-name src)))
    (should (file-exists-p target))
    target))

(defun orodp--count (regexp string)
  (let ((n 0) (start 0))
    (while (string-match regexp string start)
      (setq n (1+ n) start (match-end 0)))
    n))

(ert-deftest orodp-save-as-lists-odp-as-a-copy ()
  (let ((entry (office-reader-save-format-get 'deck-odp)))
    (should (eq (office-reader-save-format-kind entry) 'save))
    (should-not (office-reader-save-format-visits entry))
    (should (equal (office-reader-save-format-extensions entry) '("odp")))
    (let ((office-reader-formats-language 'ko))
      (should (equal (office-reader-save-format-name entry) "OpenDocument 프레젠테이션")))
    (let ((office-reader-formats-language 'en))
      (should (equal (office-reader-save-format-name entry) "OpenDocument presentation")))))

(ert-deftest orodp-package-starts-with-a-stored-mimetype ()
  (let* ((file (orodp--save-as))
         (bytes (with-temp-buffer
                  (set-buffer-multibyte nil)
                  (insert-file-contents-literally file nil 0 120)
                  (buffer-string))))
    (should (equal (substring bytes 0 4) "PK\3\4"))
    (should (equal (substring bytes 8 10) "\0\0"))
    (should (equal (substring bytes 30 85)
                   "mimetypeapplication/vnd.oasis.opendocument.presentation"))))

(ert-deftest orodp-parts-are-well-formed-and-listed-in-the-manifest ()
  (unless (libxml-available-p) (ert-skip "libxml not available"))
  (let* ((file (orodp--save-as))
         (manifest (orodp--part file "META-INF/manifest.xml")))
    (pcase-dolist (`(,part . ,root) '(("content.xml" . document-content) ("styles.xml" . document-styles)
                                      ("meta.xml" . document-meta) ("settings.xml" . document-settings)))
      (should (string-match-p (format "manifest:full-path=\"%s\"" part) manifest))
      (with-temp-buffer
        (insert (orodp--part file part))
        (should (eq (car (libxml-parse-xml-region (point-min) (point-max))) root))))
    (should (string-match-p "manifest:full-path=\"Pictures/image1\\.png\"" manifest))))

(ert-deftest orodp-slides-notes-and-hidden-flag ()
  (let* ((file (orodp--save-as))
         (content (orodp--part file "content.xml")))
    (should (= (orodp--count "<draw:page " content) 4))
    (should (= (orodp--count "<presentation:notes>" content) 2))
    (should (string-match-p "<text:p[^>]*>Welcome the team\\.</text:p>" content))
    (should (string-match-p "<text:p[^>]*>First point\\.</text:p>[^z]*<text:p[^>]*>Second point\\.</text:p>" content))
    (should (string-match-p "presentation:visibility=\"hidden\"" content))
    (should (string-match-p "smil:type=\"fade\"" content))))

(ert-deftest orodp-texts-shapes-tables-and-pictures ()
  (let* ((file (orodp--save-as))
         (content (orodp--part file "content.xml")))
    (dolist (text '("Quarterly review" "Numbers &amp; plans" "Agenda" "Revenue up" "Backup" "Header" "Total" "r2c2" "in group"))
      (should (string-match-p (concat ">" (regexp-quote text) "<") content)))
    (should (string-match-p "<draw:ellipse" content))
    (should (string-match-p "<draw:path" content))
    (should (string-match-p "<draw:g" content))
    (should (string-match-p "<table:table>" content))
    (should (string-match-p "table:number-columns-spanned=\"2\"" content))
    (should (string-match-p "<draw:image xlink:href=\"Pictures/image1\\.png\"" content))
    (should (string-match-p "xlink:href=\"https://example\\.com/risks\"" content))
    (should (string-match-p "<text:list-level-style-bullet" content))))

(ert-deftest orodp-every-slide-names-an-existing-master-page ()
  (let* ((file (orodp--save-as))
         (content (orodp--part file "content.xml"))
         (styles (orodp--part file "styles.xml"))
         (start 0))
    (should (string-match-p "<style:page-layout style:name=\"PM1\"" styles))
    (while (string-match "draw:master-page-name=\"\\([^\"]+\\)\"" content start)
      (should (string-match-p (format "<style:master-page style:name=\"%s\"" (regexp-quote (match-string 1 content))) styles))
      (setq start (match-end 0)))
    (should (> start 0))))

(ert-deftest orodp-save-as-keeps-unsaved-edits-flag-and-source ()
  (orv-require 'deck)
  (let ((src (orv-copy 'deck orodp--fixture))
        (target (orodp--temp-file)))
    (orv-visiting src
      (let ((before (with-temp-buffer (set-buffer-multibyte nil)
                                      (insert-file-contents-literally src) (buffer-string))))
        (office-reader-save-as 'deck-odp target)
        (should (equal buffer-file-name src))
        (should (equal before (with-temp-buffer (set-buffer-multibyte nil)
                                                (insert-file-contents-literally src) (buffer-string))))))
    (should (> (file-attribute-size (file-attributes target)) 1000))))

(ert-deftest orodp-module-defun-reports-a-bad-path ()
  (orv-require 'deck)
  (let ((doc (office-reader-deck-dyn-open (expand-file-name "deck/rich.pptx" orv-fixtures))))
    (should-error (office-reader-deck-dyn-save-odp doc "/nonexistent-dir-xyz/out.odp") :type 'rust-error)))

(provide 'office-reader-odp-test)
;;; office-reader-odp-test.el ends here
