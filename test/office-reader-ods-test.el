;;; office-reader-ods-test.el --- Tests for saving a workbook as ODS  -*- lexical-binding: t; -*-

;;; Commentary:

;; Saves test/fixtures/grid/rich.xlsx through `office-reader-save-as' with the `grid-ods'
;; entry and inspects the package: ZIP layout, well-formed XML, the structure of
;; content.xml, and the values and sheets the grid module reads back.  XML parts are read with
;; `unzip -p'; tests skip when it is missing.  They skip too when the grid module is not
;; built, unless OFFICE_READER_REQUIRE_MODULES lists "grid".

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-verify-util)

(defconst orods--fixture "grid/rich.xlsx")

(defun orods--temp-file ()
  (expand-file-name "rich.ods" (file-name-as-directory (make-temp-file "orods" t))))

(defun orods--part (file name)
  "The text of part NAME of the ODS package FILE."
  (unless (executable-find "unzip") (ert-skip "unzip not installed"))
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8))
      (should (zerop (call-process "unzip" nil t nil "-p" file name))))
    (buffer-string)))

(defun orods--save-as ()
  "Visit the fixture and write it through Save As; return the file written."
  (orv-require 'grid)
  (let ((src (orv-copy 'grid orods--fixture))
        (target (orods--temp-file)))
    (orv-visiting src
      (office-reader-save-as 'grid-ods target)
      (should (equal buffer-file-name src)))
    (should (file-exists-p target))
    target))

(ert-deftest orods-save-as-lists-ods-as-a-copy ()
  (let ((entry (office-reader-save-format-get 'grid-ods)))
    (should (eq (office-reader-save-format-kind entry) 'save))
    (should-not (office-reader-save-format-visits entry))
    (should (equal (office-reader-save-format-extensions entry) '("ods")))
    (let ((office-reader-formats-language 'ko))
      (should (equal (office-reader-save-format-name entry) "OpenDocument 스프레드시트")))
    (let ((office-reader-formats-language 'en))
      (should (equal (office-reader-save-format-name entry) "OpenDocument spreadsheet")))))

(ert-deftest orods-package-starts-with-a-stored-mimetype ()
  (let* ((file (orods--save-as))
         (bytes (with-temp-buffer
                  (set-buffer-multibyte nil)
                  (insert-file-contents-literally file nil 0 120)
                  (buffer-string))))
    (should (equal (substring bytes 0 4) "PK\3\4"))
    (should (equal (substring bytes 8 10) "\0\0"))
    (should (equal (substring bytes 30 84)
                   "mimetypeapplication/vnd.oasis.opendocument.spreadsheet"))))

(ert-deftest orods-parts-are-well-formed-and-listed-in-the-manifest ()
  (unless (libxml-available-p) (ert-skip "libxml not available"))
  (let* ((file (orods--save-as))
         (manifest (orods--part file "META-INF/manifest.xml")))
    (pcase-dolist (`(,part . ,root) '(("content.xml" . document-content) ("styles.xml" . document-styles)
                                      ("meta.xml" . document-meta) ("settings.xml" . document-settings)))
      (should (string-match-p (format "manifest:full-path=\"%s\"" part) manifest))
      (with-temp-buffer
        (insert (orods--part file part))
        (should (eq (car (libxml-parse-xml-region (point-min) (point-max))) root))))))

(ert-deftest orods-content-has-sheets-formulas-merges-and-names ()
  (let* ((file (orods--save-as))
         (content (orods--part file "content.xml")))
    (dolist (name '("Summary" "Q&amp;A Data" "Hidden"))
      (should (string-match-p (format "<table:table table:name=\"%s\"" name) content)))
    (should (string-match-p "table:formula=\"of:=\\[\\.B4\\]\\*\\[\\.C4\\]\"" content))
    (should (string-match-p "table:formula=\"of:=\\[\\$'Q&amp;A Data'\\.B2\\]\\+TaxRate\"" content))
    (should (string-match-p "table:number-columns-spanned=\"3\" table:number-rows-spanned=\"2\"" content))
    (should (string-match-p "<table:named-range table:name=\"Totals\"" content))
    (should (string-match-p "office:value-type=\"date\" office:date-value=\"2024-03-15\"" content))
    (should (string-match-p "<office:annotation" content))
    (should (string-match-p "xlink:href=\"https://example.com/page\"" content))
    (should (string-match-p "<draw:image xlink:href=\"Pictures/image1.png\"" content))
    (should (string-match-p "<draw:object xlink:href=\"\\./Object 1\"" content))))

(ert-deftest orods-grid-module-reads-the-saved-values-back ()
  (let* ((file (orods--save-as))
         (doc (office-reader-grid-dyn-open file))
         (sheets (office-reader-grid-dyn-sheets doc)))
    (should (equal (mapcar (lambda (s) (aref s 0)) sheets) '("Summary" "Q&A Data" "Hidden")))
    (let* ((vp (office-reader-grid-dyn-viewport doc 0 0 0 10 5))
           (cell (lambda (r c) (aref (aref (aref vp 4) r) c))))
      (should (equal (aref (funcall cell 0 0) 0) "Title"))
      (should (equal (aref (funcall cell 4 0) 0) "294"))
      (should (equal (aref (funcall cell 4 1) 0) "49")))))

(ert-deftest orods-save-as-writes-unsaved-edits-and-keeps-the-flag ()
  (orv-require 'grid)
  (let ((src (orv-copy 'grid orods--fixture))
        (target (orods--temp-file)))
    (orv-visiting src
      (office-reader-grid-dyn-execute office-reader--doc "cell.set" "{\"cell\":\"B4\",\"input\":\"100\"}")
      (should (office-reader-grid-dyn-modified-p office-reader--doc))
      (office-reader-save-as 'grid-ods target)
      (should (office-reader-grid-dyn-modified-p office-reader--doc))
      (should (equal buffer-file-name src)))
    (should (string-match-p "table:formula=\"of:=\\[\\.B4\\]\\*\\[\\.C4\\]\" office:value-type=\"float\" office:value=\"700\""
                            (orods--part target "content.xml")))))

(ert-deftest orods-module-defun-signals-a-clear-error-for-a-bad-path ()
  (orv-require 'grid)
  (let ((doc (office-reader-grid-dyn-open (expand-file-name "grid/rich.xlsx" orv-fixtures))))
    (should-error (office-reader-grid-dyn-save-ods doc "/nonexistent-dir-xyz/out.ods") :type 'rust-error)))

(provide 'office-reader-ods-test)
;;; office-reader-ods-test.el ends here
