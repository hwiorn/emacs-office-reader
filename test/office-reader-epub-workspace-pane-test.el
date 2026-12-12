;;; office-reader-epub-workspace-pane-test.el --- Tests of the EPUB properties pane  -*- lexical-binding: t; -*-
;; Named to sort after office-reader-epub-test.el, whose helpers it requires.

;; Open a book, move point in the preview and the chapter source, and check
;; that the pane shows the metadata, chapter and element values, that a
;; change reaches the book, and that undo restores it.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-props)
(require 'office-reader-epub-test)

(defun orepp--pane ()
  "Open the properties pane of the current book and return its buffer."
  (let ((pane (office-reader-props-open)))
    (should (get-buffer-window pane t))
    pane))

(defun orepp--row (pane id)
  "Value text of row ID of PANE, or nil."
  (with-current-buffer pane
    (when-let* ((entry (assoc id tabulated-list-entries)))
      (aref (cadr entry) 1))))

(defun orepp--edit (pane id &rest answers)
  "Edit row ID of PANE, answering prompts with ANSWERS in order."
  (with-current-buffer pane
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal (tabulated-list-get-id) id)))
      (forward-line 1))
    (should (equal (tabulated-list-get-id) id))
    (cl-letf (((symbol-function 'read-number) (lambda (&rest _) (pop answers)))
              ((symbol-function 'read-string) (lambda (&rest _) (pop answers)))
              ((symbol-function 'completing-read-multiple) (lambda (&rest _) (pop answers)))
              ((symbol-function 'completing-read) (lambda (&rest _) (pop answers))))
      (office-reader-props-edit))))

(defun orepp--metadata (key)
  "Values of metadata element KEY of the current book."
  (plist-get (office-reader-epub-dyn-metadata office-reader--doc) (intern (concat ":" key))))

(ert-deftest orepp-document-section-edits-metadata-and-undo-restores-it ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-toggle-read-only)
      (let* ((pane (orepp--pane))
             (title (car (orepp--metadata "title"))))
        (should (equal title (orepp--row pane "doc-title")))
        (should (equal (mapconcat #'identity (orepp--metadata "creator") "; ")
                       (orepp--row pane "doc-creator")))
        (should (equal "3.0" (orepp--row pane "doc-version")))
        (orepp--edit pane "doc-title" "새 제목")
        (should (equal '("새 제목") (orepp--metadata "title")))
        (should (equal "새 제목" (orepp--row pane "doc-title")))
        (orepp--edit pane "doc-creator" "김작가; Second Author")
        (should (equal '("김작가" "Second Author") (orepp--metadata "creator")))
        (orepp--edit pane "doc-language" "ko-KR")
        (should (equal '("ko-KR") (orepp--metadata "language")))
        (office-reader-epub-undo)
        (should (equal '("ko") (orepp--metadata "language")))
        (dotimes (_ 2) (office-reader-epub-undo))
        (should (equal title (car (orepp--metadata "title"))))
        (with-current-buffer pane (office-reader-props-refresh t))
        (should (equal title (orepp--row pane "doc-title")))))))

(ert-deftest orepp-document-section-sets-and-clears-the-cover ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-toggle-read-only)
      (let ((pane (orepp--pane)))
        (should (equal "none" (orepp--row pane "doc-cover")))
        (should (member "EPUB/media/file0.png" (office-reader-epub-dyn-images office-reader--doc)))
        (orepp--edit pane "doc-cover" "EPUB/media/file0.png")
        (should (equal "EPUB/media/file0.png" (orepp--row pane "doc-cover")))
        (should (equal "EPUB/media/file0.png" (office-reader-epub-dyn-cover office-reader--doc)))
        (office-reader-epub-undo)
        (should-not (office-reader-epub-dyn-cover office-reader--doc))))))

(ert-deftest orepp-chapter-section-follows-the-chapter-and-edits-title-and-spine ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-toggle-read-only)
      (office-reader-epub-goto 3)
      (let* ((pane (orepp--pane))
             (spine (aref office-reader-epub--spine 3)))
        (should (equal "4" (orepp--row pane "chapter-number")))
        (should (equal (plist-get spine :href) (orepp--row pane "chapter-file")))
        (should (equal "yes" (orepp--row pane "chapter-linear")))
        (office-reader-epub-goto 2)
        (with-current-buffer pane (office-reader-props-refresh))
        (should (equal "3" (orepp--row pane "chapter-number")))
        (office-reader-epub-goto 3)
        (with-current-buffer pane (office-reader-props-refresh))
        (orepp--edit pane "chapter-linear")
        (should (equal "no" (orepp--row pane "chapter-linear")))
        (should-not (plist-get (aref office-reader-epub--spine 3) :linear))
        (orepp--edit pane "chapter-properties" '("page-spread-left"))
        (should (equal '("page-spread-left") (plist-get (aref office-reader-epub--spine 3) :properties)))
        (office-reader-epub-undo)
        (should-not (plist-get (aref office-reader-epub--spine 3) :properties))
        (office-reader-epub-undo)
        (should (plist-get (aref office-reader-epub--spine 3) :linear))))))

(ert-deftest orepp-chapter-title-edits-the-source-and-undo-restores-it ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-toggle-read-only)
      (office-reader-epub-goto 3)
      (let* ((pane (orepp--pane))
             (before (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3))
             (old (orepp--row pane "chapter-title")))
        (should (string-match-p (regexp-quote (format "<title>%s</title>" old)) before))
        (orepp--edit pane "chapter-title" "바뀐 & 제목")
        (should (string-match-p "<title>바뀐 &amp; 제목</title>"
                                (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3)))
        (should (equal "바뀐 & 제목" (orepp--row pane "chapter-title")))
        (office-reader-epub-undo)
        (should (equal before (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3)))))))

(ert-deftest orepp-element-section-follows-point-in-the-source-and-edits-the-tag ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-toggle-read-only)
      (office-reader-epub-goto 3)
      (let* ((book (current-buffer))
             (src (office-reader-epub-open-chapter-source))
             (before (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3)))
        (with-current-buffer src
          (goto-char (point-min))
          (search-forward "<p>안녕")
          (backward-char 1)
          (office-reader-epub-props--follow-source))
        (with-current-buffer book
          (let ((pane (orepp--pane)))
            (should (equal "p" (orepp--row pane "element-tag")))
            (orepp--edit pane "element-class" "intro")
            (orepp--edit pane "element-lang" "ko")
            (orepp--edit pane "element-style" "color: red")
            (let ((xhtml (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3)))
              (should (string-match-p "<p [^>]*class=\"intro\"" xhtml))
              (should (string-match-p "<p [^>]*xml:lang=\"ko\"" xhtml))
              (should (string-match-p "<p [^>]*style=\"color: red\"" xhtml)))
            (with-current-buffer pane (office-reader-props-refresh t))
            (should (equal "intro" (orepp--row pane "element-class")))
            (orepp--edit pane "element-class" "")
            (should-not (string-match-p "class=\"intro\""
                                        (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3)))
            (dotimes (_ 4) (office-reader-epub-undo))
            (should (equal before (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3)))))))))

(ert-deftest orepp-element-section-follows-point-in-the-preview ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-epub-goto 3)
      (let ((pane (orepp--pane)))
        (orep-test--goto-text "안녕하세요")
        (with-current-buffer pane (office-reader-props-refresh))
        (should (equal "p" (orepp--row pane "element-tag")))
        (orep-test--goto-text "더 많은")
        (with-current-buffer pane (office-reader-props-refresh))
        (should (orepp--row pane "element-tag"))))))

(ert-deftest orepp-pane-follows-point-when-emacs-is-idle ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-epub-goto 2)
      (let ((pane (orepp--pane)))
        (should (equal "3" (orepp--row pane "chapter-number")))
        (office-reader-epub-goto 3)
        (office-reader-props--schedule)
        (should (timerp office-reader-props--timer))
        (office-reader-props--run-timer (current-buffer))
        (should (equal "4" (orepp--row pane "chapter-number")))))))

(ert-deftest orepp-read-only-book-refuses-a-change ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (let ((pane (orepp--pane)))
        (let ((err (should-error (orepp--edit pane "doc-title" "x") :type 'user-error)))
          (should (string-match-p "C-x C-q" (cadr err))))))))

(ert-deftest orepp-mode-line-shows-the-language-and-sets-it ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-toggle-read-only)
      (let ((language (car (orepp--metadata "language"))))
        (should (equal language (substring-no-properties
                                 (office-reader-backend-status 'epub office-reader--doc))))
        (should (get-text-property 0 'local-map (office-reader-backend-status 'epub office-reader--doc)))
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "en-GB")))
          (office-reader-epub-set-language))
        (should (equal '("en-GB") (orepp--metadata "language")))
        (should (equal "en-GB" (substring-no-properties
                                (office-reader-backend-status 'epub office-reader--doc))))))))

(ert-deftest orepp-toggle-command-shows-and-hides-the-pane ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-epub-properties-pane)
      (let ((pane office-reader-props--pane))
        (should (buffer-live-p pane))
        (should (get-buffer-window pane t))
        (office-reader-epub-properties-pane)
        (should-not (buffer-live-p pane))))))

(provide 'office-reader-epub-workspace-pane-test)
;;; office-reader-epub-workspace-pane-test.el ends here
