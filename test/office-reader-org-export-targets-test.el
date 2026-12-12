;;; office-reader-org-export-targets-test.el --- Tests for the Org export targets  -*- lexical-binding: t; -*-

;; Each target is exported from test/fixtures/org/sample.org and the file is
;; checked by its magic or content type and, where a module opens the format,
;; reopened with that module.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-org-export-test-util)

(defun ore-test--content-type (file pattern)
  "Non-nil when the [Content_Types].xml of the package FILE matches PATTERN."
  (string-match-p pattern (ore-test--unzip file "\\[Content_Types\\].xml")))

(defmacro ore-test--deftarget (id module doc &rest body)
  "Define a test for target ID: export the sample with MODULE's engine and run BODY.
FILE is the file the export returned and FILES all it wrote."
  (declare (indent 3))
  `(ert-deftest ,(intern (format "ore-target-%s" id)) ()
     ,doc
     (ore-test--module ',module)
     (let* ((file (ore-test--export ',id))
            (files office-reader-org-export-last-files))
       (ignore files)
       (should (file-exists-p file))
       ,@body)))

;;;; Word

(defun ore-test--word-text (file)
  (office-reader-word-dyn-text (office-reader-word-dyn-open file)))

(ore-test--deftarget docm word "A macro-enabled document that the word module reopens."
  (should (ore-test--content-type file "macroEnabled\\.main"))
  (should (string-match-p "Introduction" (ore-test--word-text file))))

(ore-test--deftarget dotx word "A document template."
  (should (ore-test--content-type file "wordprocessingml\\.template\\.main"))
  (should (string-match-p "Introduction" (ore-test--word-text file))))

(ore-test--deftarget dotm word "A macro-enabled template."
  (should (ore-test--content-type file "template\\.macroEnabledTemplate\\.main")))

(ore-test--deftarget odt word "An OpenDocument text with the body in content.xml."
  (should (equal "application/vnd.oasis.opendocument.text" (ore-test--unzip file "mimetype")))
  (should (string-match-p "Introduction" (ore-test--unzip file "content.xml"))))

(ore-test--deftarget ott word "An OpenDocument text template."
  (should (equal "application/vnd.oasis.opendocument.text-template" (ore-test--unzip file "mimetype"))))

(ore-test--deftarget fodt word "A flat OpenDocument text."
  (should (string-prefix-p "<?xml" (ore-test--head file 5)))
  (should (string-match-p "<office:document " (ore-test--head file 400))))

(ore-test--deftarget rtf word "Rich text."
  (should (equal "{\\rtf" (ore-test--head file 5))))

(ore-test--deftarget html word "The engine's HTML."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "<html" nil t))
    (should (search-forward "Introduction" nil t))))

(ore-test--deftarget md word "Markdown with the document text."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "Introduction" nil t))))

(ore-test--deftarget txt word "Plain text with the document text."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "Introduction" nil t))))

(ore-test--deftarget tex word "LaTeX."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "\\documentclass" nil t))
    (should (search-forward "Introduction" nil t))))

(ore-test--deftarget xml word "Flat OPC Word XML."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "<pkg:package" nil t))))

(ore-test--deftarget wordml2003 word "Word 2003 XML."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "<w:wordDocument" nil t))))

(ore-test--deftarget png word "One PNG per page, numbered."
  (should (> (length files) 1))
  (should (equal file (car files)))
  (cl-loop for f in files for n from 1
           do (should (string-suffix-p (format "-%d.png" n) f))
           do (should (equal "\211PNG" (ore-test--head f 4)))))

;;;; Deck

(ore-test--deftarget ppsx deck "A slide show."
  (should (ore-test--content-type file "slideshow\\.main")))

(ore-test--deftarget odp deck "An OpenDocument presentation from our own writer."
  (should (equal "PK" (ore-test--head file 2)))
  (let ((content (ore-test--unzip file "content.xml")))
    (should (string-search "mimetypeapplication/vnd.oasis.opendocument.presentation"
                           (ore-test--head file 120)))
    (should (string-search "<draw:page" content))
    (should (string-search "Introduction" content))))

(ore-test--deftarget potx deck "A presentation template."
  (should (ore-test--content-type file "presentationml\\.template\\.main")))

(ore-test--deftarget slides-pdf deck "Slides as a PDF."
  (should (equal "%PDF-" (ore-test--head file 5))))

(ore-test--deftarget notes-pdf deck "Notes pages as a PDF."
  (should (equal "%PDF-" (ore-test--head file 5))))

(ore-test--deftarget handouts-pdf deck "Handouts as a PDF."
  (should (equal "%PDF-" (ore-test--head file 5))))

(ore-test--deftarget slides-png deck "One PNG per slide."
  (should (> (length files) 1))
  (cl-loop for f in files do (should (equal "\211PNG" (ore-test--head f 4)))))

(ore-test--deftarget slides-jpg deck "One JPEG per slide."
  (should (> (length files) 1))
  (cl-loop for f in files
           do (should (string-suffix-p ".jpg" f))
           do (should (equal "\377\330\377" (ore-test--head f 3)))))

(ore-test--deftarget slides-gif deck "An animated GIF."
  (should (equal "GIF89a" (ore-test--head file 6))))

(ore-test--deftarget outline-md deck "The slide outline as Markdown."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "Introduction" nil t))))

(ore-test--deftarget outline-rtf deck "The slide outline as rich text."
  (should (equal "{\\rtf" (ore-test--head file 5))))

(ore-test--deftarget outline-txt deck "The slide outline as text."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "Introduction" nil t))))

;;;; Grid

(ore-test--deftarget xlsm grid "A macro-enabled workbook."
  (should (ore-test--content-type file "ms-excel\\.sheet\\.macroEnabled\\.main")))

(ore-test--deftarget ods grid "An OpenDocument spreadsheet that the grid module reopens."
  (should (string-search "mimetypeapplication/vnd.oasis.opendocument.spreadsheet"
                         (ore-test--head file 120)))
  (let ((doc (office-reader-grid-dyn-open file)))
    (should (> (length (office-reader-grid-dyn-sheets doc)) 0))))

(ore-test--deftarget xltx grid "A workbook template."
  (should (ore-test--content-type file "spreadsheetml\\.template\\.main")))

(ore-test--deftarget xltm grid "A macro-enabled workbook template."
  (should (ore-test--content-type file "template\\.macroEnabled\\.main")))

(ore-test--deftarget csv grid "One CSV per table, named after the table."
  (should (= 2 (length files)))
  (should (cl-some (lambda (f) (string-match-p "-fruit\\.csv\\'" f)) files))
  (with-temp-buffer
    (insert-file-contents (cl-find-if (lambda (f) (string-match-p "-fruit\\.csv\\'" f)) files))
    (should (search-forward "사과,3,1.5,4.5" nil t))))

(ore-test--deftarget tsv grid "One TSV per table."
  (should (= 2 (length files)))
  (with-temp-buffer
    (insert-file-contents (cl-find-if (lambda (f) (string-match-p "-fruit\\.tsv\\'" f)) files))
    (should (search-forward "사과\t3\t1.5\t4.5" nil t))))

(ore-test--deftarget xlsx-json grid "A gridcraft JSON workbook with a sheet per table."
  (with-temp-buffer
    (insert-file-contents file)
    (let ((sheets (plist-get (json-parse-buffer :object-type 'plist :array-type 'list) :sheets)))
      (should (equal '("fruit") (list (plist-get (car sheets) :name)))))))

(ore-test--deftarget xlsx-html grid "A workbook as HTML."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "<table" nil t))))

(ore-test--deftarget xlsx-pdf grid "A workbook as a PDF."
  (should (equal "%PDF-" (ore-test--head file 5))))

;;;; EPUB

(ore-test--deftarget epub3 epub "An EPUB 3 book with a navigation document."
  (let ((book (office-reader-epub-dyn-open file)))
    (should (equal "3.0" (plist-get (office-reader-epub-dyn-metadata book) :version)))
    (should (member "EPUB/nav.xhtml" (ore-test--unzip-list file)))))

(ore-test--deftarget epub2 epub "An EPUB 2 book with an NCX and no navigation document."
  (let ((book (office-reader-epub-dyn-open file))
        (members (ore-test--unzip-list file)))
    (should (equal "2.0" (plist-get (office-reader-epub-dyn-metadata book) :version)))
    (should (member "EPUB/toc.ncx" members))
    (should-not (member "EPUB/nav.xhtml" members))
    (should (string-match-p "XHTML 1.1" (ore-test--unzip file "EPUB/text/chapter-2.xhtml")))
    (should-not (string-match-p "epub:type" (ore-test--unzip file "EPUB/text/chapter-2.xhtml")))
    (should-not (cl-find-if (lambda (f) (eq (plist-get f :severity) 'error))
                            (office-reader-epub-dyn-validate book)))))

;;;; HWP

(ore-test--deftarget hwp-pdf hwp "An HWP document as a PDF."
  (should (equal "%PDF-" (ore-test--head file 5))))

(ore-test--deftarget hwp-html hwp "An HWP document as HTML."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "Introduction" nil t))))

(ore-test--deftarget hwp-txt hwp "An HWP document as UTF-8 text."
  (with-temp-buffer
    (insert-file-contents file)
    (should (search-forward "소개 Introduction" nil t))))

;;;; Target table

(ert-deftest ore-targets-table-is-consistent ()
  (dolist (target office-reader-org-export-targets)
    (should (assq (nth 2 target) office-reader-org-export-engines))
    (should (stringp (nth 1 target))))
  (should (= (length office-reader-org-export-targets)
             (length (delete-dups (mapcar #'car office-reader-org-export-targets)))))
  (dolist (old '(docx pdf pptx xlsx epub hwpx hwp))
    (should (assq old office-reader-org-export-formats))))

(ert-deftest ore-unknown-target-lists-the-known-ones ()
  (let ((err (should-error (office-reader-org-export-to-file 'sxw) :type 'user-error)))
    (should (string-match-p "unknown format sxw" (cadr err)))
    (should (string-match-p "slides-pdf" (cadr err)))))

(ert-deftest ore-dispatcher-offers-the-single-key-entries-and-more-formats ()
  (let ((keys (mapcar #'car office-reader-org-export--menu)))
    (dolist (key '(?d ?p ?s ?x ?e ?h ?w ?D ?P ?S ?X ?E ?H ?W ?m ?M))
      (should (memq key keys)))))

(provide 'office-reader-org-export-targets-test)
;;; office-reader-org-export-targets-test.el ends here
