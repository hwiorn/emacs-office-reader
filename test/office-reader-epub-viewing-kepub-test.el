;;; office-reader-epub-viewing-kepub-test.el --- KEPUB and DRM refusal tests  -*- lexical-binding: t; -*-
;; Named to sort after office-reader-epub-test.el, whose helpers it requires.

;; A KEPUB is an EPUB whose sentences are wrapped in `koboSpan' elements; the
;; fixture is epub2.epub with those spans added, so every reading result must
;; equal the plain book's.  DRM-protected books are refused by name; the
;; fixtures are epub2.epub plus a synthetic marker file, built here.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)

(defconst orek-test--plain "epub2.epub")
(defconst orek-test--kepub "kepub.kepub.epub")

(defun orek-test--copy-as (name target)
  "Copy fixture NAME to a fresh temporary directory as TARGET; return the copy."
  (let ((dir (make-temp-file "orek-test" t)))
    (copy-file (expand-file-name name orep-test--fixtures) (expand-file-name target dir))
    (expand-file-name target dir)))

(defun orek-test--chapter-text (file index)
  "Text shown for spine item INDEX of the book FILE."
  (orep-test--visiting file
    (office-reader-epub-goto index)
    (buffer-substring-no-properties (point-min) (point-max))))

;;;; Registration

(ert-deftest orek-kepub-files-open-in-epub-mode ()
  (dolist (name '("book.kepub" "BOOK.KEPUB" "Book.KePub" "book.kepub.epub" "book.epub" "BOOK.EPUB"))
    (should (eq (assoc-default name auto-mode-alist #'string-match-p) 'office-reader-epub-mode)))
  (dolist (name '("book.kepubx" "book.kepub.zip" "kepub"))
    (should-not (eq (assoc-default name auto-mode-alist #'string-match-p) 'office-reader-epub-mode)))
  (let ((regexp (plist-get (alist-get 'epub office-reader-formats) :regexp)))
    (should (string-match-p regexp "book.kepub"))
    (should (string-match-p regexp "book.kepub.epub"))))

(ert-deftest orek-a-bare-kepub-file-opens-as-a-book ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orek-test--copy-as orek-test--kepub "book.kepub")
      (should (eq major-mode 'office-reader-epub-mode))
      (should (= 4 (office-reader-page-count))))))

;;;; Reading

(ert-deftest orek-spans-do-not-change-what-is-shown ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((plain (orep-test--copy orek-test--plain))
          (kepub (orek-test--copy-as orek-test--kepub "book.kepub.epub")))
      (dotimes (i 4)
        (should (equal (orek-test--chapter-text kepub i) (orek-test--chapter-text plain i))))
      (should (string-match-p "안녕하세요\\. 이것은 한국어 장입니다\\." (orek-test--chapter-text kepub 3))))))

(ert-deftest orek-text-of-a-kepub-joins-the-sentences-of-a-paragraph ()
  "Search and text export see a paragraph's sentences as one line, as in the plain book."
  (orep-test--require-module)
  (let* ((plain (orep-test--copy orek-test--plain))
         (kepub (orek-test--copy-as orek-test--kepub "book.kepub.epub"))
         (text (lambda (file)
                 (let ((doc (office-reader-backend-open 'epub file nil)))
                   (office-reader-backend-text 'epub doc)))))
    (should (equal (funcall text kepub) (funcall text plain)))
    (should (string-match-p "안녕하세요\\. 이것은 한국어 장입니다\\." (funcall text kepub)))))

(ert-deftest orek-position-is-saved-and-restored-through-a-span ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orek-test--copy-as orek-test--kepub "book.kepub.epub")) cfi)
      (orep-test--visiting file
        (office-reader-epub-goto 3)
        (orep-test--goto-text "한국어 장입니다")
        (setq cfi (office-reader-epub-cfi-at))
        (should (string-match-p "\\[kobo\\.2\\.2\\]" cfi)))
      (orep-test--visiting file
        (should (= 3 office-reader-epub--chapter))
        (should (looking-at "한국어 장입니다"))
        (office-reader-epub-goto 0)
        (office-reader-epub--goto-location (list :cfi cfi))
        (should (= 3 office-reader-epub--chapter))
        (should (looking-at "한국어 장입니다"))))))

(ert-deftest orek-a-selection-across-sentences-is-one-range-and-redraws ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orek-test--copy-as orek-test--kepub "book.kepub.epub")
      (office-reader-epub-goto 3)
      (orep-test--goto-text "안녕하세요")
      (let* ((beg (point))
             (end (progn (orep-test--goto-text "이것은 한국어") (+ (point) (length "이것은 한국어"))))
             (anchor (office-reader-epub--selection-anchor beg end))
             (cfi (plist-get (plist-get anchor :location) :cfi)))
        (should (equal "안녕하세요. 이것은 한국어" (plist-get anchor :quote)))
        (should (string-match-p "kobo\\.2\\.1.*kobo\\.2\\.2" cfi))
        (should (equal (cons beg end) (office-reader-epub--range-positions cfi)))))))

(ert-deftest orek-footnote-text-ignores-the-spans ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orek-test--copy-as orek-test--kepub "book.kepub.epub")
      (should (equal "제2장 한국어 안녕하세요. 이것은 한국어 장입니다. 소절 2.1 더 많은 텍스트."
                     (office-reader-epub-footnote-text '("EPUB/text/ch002.xhtml" . "ch2")))))))

(ert-deftest orek-unwrapping-spans-keeps-text-without-inserting-gaps ()
  (let* ((dom (with-temp-buffer
                (insert "<div><p><span class=\"koboSpan\" id=\"kobo.1.1\">你好。</span><span class=\"koboSpan\" id=\"kobo.1.2\">再见。</span> <b>x</b></p></div>")
                (libxml-parse-html-region (point-min) (point-max))))
         (plain (office-reader-epub--unwrap-kobo-spans dom)))
    (should (equal '("你好。再见。 " "x") (dom-strings plain)))
    (should (dom-by-tag plain 'b))
    (should-not (dom-by-class plain "koboSpan"))
    (should (dom-by-class dom "koboSpan"))))

(ert-deftest orek-book-search-runs-across-sentence-spans ()
  "A phrase over two sentences is found with the same context and offset as in the plain book."
  (orep-test--require-module)
  (orep-test--with-places
    (let ((search (lambda (file query)
                    (orep-test--visiting file
                      (mapcar (lambda (r) (list (plist-get r :spine) (plist-get r :offset)
                                                (plist-get r :before) (plist-get r :match)
                                                (plist-get r :after)))
                              (append (office-reader-epub--search-book query) nil))))))
      (dolist (query '("하세요. 이것은" "장입니다" "text"))
        (let ((found (funcall search (orek-test--copy-as orek-test--kepub "book.kepub.epub") query)))
          (should found)
          (should (equal found (funcall search (orep-test--copy orek-test--plain) query))))))))

;;;; Editing keeps the spans

(ert-deftest orek-saving-an-edited-kepub-keeps-the-spans-of-untouched-chapters ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orek-test--copy-as orek-test--kepub "book.kepub.epub")))
      (orep-test--visiting file
        (office-reader-epub-goto 3)
        (office-reader-toggle-read-only)
        (orep-test--goto-text "더 많은")
        (insert "아주 ")
        (save-buffer))
      (let ((untouched (with-temp-buffer
                         (call-process "unzip" nil t nil "-p" file "EPUB/text/ch001.xhtml")
                         (buffer-string)))
            (edited (with-temp-buffer
                      (call-process "unzip" nil t nil "-p" file "EPUB/text/ch002.xhtml")
                      (buffer-string))))
        (should (string-match-p "<span class=\"koboSpan\" id=\"kobo\\.2\\.1\">Intro text\\.</span>" untouched))
        (should (string-match-p "아주 더 많은 텍스트" edited))
        (should (string-match-p "<span class=\"koboSpan\" id=\"kobo\\.2\\.2\">" edited))))))

;;;; DRM refusal

(defun orek-test--with-marker (name body)
  "Copy of the plain fixture with the entry NAME holding BODY; return its path."
  (unless (executable-find "zip") (ert-skip "zip is not installed"))
  (let* ((dir (make-temp-file "orek-drm" t))
         (file (expand-file-name "locked.epub" dir))
         (entry (expand-file-name name dir)))
    (copy-file (expand-file-name orek-test--plain orep-test--fixtures) file)
    (make-directory (file-name-directory entry) t)
    (with-temp-file entry (insert body))
    (let ((default-directory dir))
      (should (zerop (call-process "zip" nil nil nil "-q" "-X" file name))))
    file))

(defconst orek-test--aes
  (concat "<encryption xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\""
          " xmlns:enc=\"http://www.w3.org/2001/04/xmlenc#\"><enc:EncryptedData>"
          "<enc:EncryptionMethod Algorithm=\"%s\"/><enc:CipherData>"
          "<enc:CipherReference URI=\"EPUB/text/ch001.xhtml\"/></enc:CipherData>"
          "</enc:EncryptedData></encryption>"))

(ert-deftest orek-drm-markers-are-refused-by-scheme-name ()
  (orep-test--require-module)
  (pcase-dolist (`(,marker ,body ,scheme)
                 `(("META-INF/rights.xml" "<adept:rights xmlns:adept=\"http://ns.adobe.com/adept\"/>" "Adobe ADEPT")
                   ("META-INF/rights.xml" "<rights><kdrm/></rights>" "Kobo")
                   ("META-INF/sinf.xml" "<sinf/>" "Apple FairPlay")
                   ("META-INF/license.lcpl" "{}" "Readium LCP")
                   ("META-INF/encryption.xml"
                    ,(format orek-test--aes "http://www.w3.org/2001/04/xmlenc#aes128-cbc")
                    "encrypted resources")))
    (let* ((file (orek-test--with-marker marker body))
           (err (should-error (office-reader-backend-open 'epub file nil) :type 'user-error)))
      (should (string-match-p
               (format "\\`DRM-protected (%s[,)][^;]*; office-reader does not remove DRM\\'"
                       (regexp-quote scheme))
               (cadr err)))
      (should (string-match-p (regexp-quote scheme)
                              (office-reader-epub-dyn-drm-refusal file))))))

(ert-deftest orek-font-obfuscation-is-not-drm ()
  (orep-test--require-module)
  (dolist (algorithm '("http://www.idpf.org/2008/embedding" "http://ns.adobe.com/pdf/enc#RC"))
    (let ((file (orek-test--with-marker "META-INF/encryption.xml" (format orek-test--aes algorithm))))
      (should-not (office-reader-epub-dyn-drm-refusal file))
      (should (office-reader-backend-open 'epub file nil)))))

(ert-deftest orek-visiting-a-protected-book-refuses-instead-of-showing-it ()
  (orep-test--require-module)
  (let* ((file (orek-test--with-marker "META-INF/sinf.xml" "<sinf/>"))
         (buf (find-file-noselect file)))
    (unwind-protect
        (with-current-buffer buf
          (should-error (office-reader-epub-mode) :type 'user-error)
          (should-not office-reader--doc))
      (kill-buffer buf))))

(ert-deftest orek-another-open-failure-is-not-called-a-drm-refusal ()
  (orep-test--require-module)
  (let ((file (make-temp-file "orek-bad" nil ".epub" "not a zip")))
    (let ((err (should-error (office-reader-backend-open 'epub file nil))))
      (should (eq (car err) 'rust-error))
      (should-not (string-match-p "DRM" (cadr err))))))

(provide 'office-reader-epub-viewing-kepub-test)
;;; office-reader-epub-viewing-kepub-test.el ends here
