;;; office-reader-pdf-upstream-test.el --- pdfcraft scenarios through the PDF adapter  -*- lexical-binding: t; -*-

;; The scenarios of the pdfcraft test suite (crates/automation/tests/it, crates/cos/tests,
;; the sign test data) run through the Emacs side of the package: `office-reader-backend-*'
;; methods, `office-reader-run-command' and the visited `office-reader-pdf-mode' buffer.  The
;; documents are written here, the way the upstream tests write them.  The inventory with
;; every upstream case and its disposition is docs/plans/2026-12-12-upstream-test-port.md.
;; Module tests skip when `office-reader-pdf-dyn' is not built, unless
;; OFFICE_READER_REQUIRE_MODULES lists "pdf".

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader-pdf)

(defvar image-types)

(defconst orpu-test--fixtures
  (expand-file-name "fixtures/pdf/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orpu-test--require-module ()
  "Load the PDF module, or skip unless OFFICE_READER_REQUIRE_MODULES lists pdf."
  (let ((ready (or (featurep 'office-reader-pdf-dyn) (office-reader-module-path 'pdf))))
    (if (member "pdf" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                    "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-pdf-dyn is not built")))
    (office-reader-require-module 'pdf)))

(defun orpu-test--pdf (objects)
  "The bytes of a classic-xref PDF whose object N is the Nth of OBJECTS (strings)."
  (let ((out "%PDF-1.7\n") offsets (n 0))
    (dolist (object objects)
      (setq n (1+ n))
      (push (length out) offsets)
      (setq out (concat out (format "%d 0 obj\n%s\nendobj\n" n object))))
    (let ((xref (length out)))
      (setq out (concat out (format "xref\n0 %d\n0000000000 65535 f \n" (1+ n))))
      (dolist (offset (nreverse offsets))
        (setq out (concat out (format "%010d 00000 n \n" offset))))
      (concat out (format "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" (1+ n) xref)))))

(defun orpu-test--stream (body)
  (format "<< /Length %d >>\nstream\n%s\nendstream" (string-bytes body) body))

(defun orpu-test--pages (n)
  "A PDF of N 200x300 pages reading \"Page 1\", \"Page 2\", ..."
  (orpu-test--pdf
   (append
    (list "<< /Type /Catalog /Pages 2 0 R >>"
          (format "<< /Type /Pages /Kids [%s] /Count %d /MediaBox [0 0 200 300] >>"
                  (mapconcat (lambda (i) (format "%d 0 R" (+ 4 (* 2 i)))) (number-sequence 0 (1- n)) " ")
                  n)
          "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    (cl-loop for i below n
             append (list (format "<< /Type /Page /Parent 2 0 R /Contents %d 0 R /Resources << /Font << /F1 3 0 R >> >> >>"
                                  (+ 5 (* 2 i)))
                          (orpu-test--stream (format "BT /F1 24 Tf 20 150 Td (Page %d) Tj ET" (1+ i))))))))

(defun orpu-test--file (name data)
  "Write DATA to NAME in a fresh temporary directory and return the path."
  (let ((file (expand-file-name name (make-temp-file "orpu-test" t))))
    (with-temp-file file
      (set-buffer-multibyte nil)
      (insert data))
    file))

(defun orpu-test--copy (name)
  (let ((file (expand-file-name name (make-temp-file "orpu-test" t))))
    (copy-file (expand-file-name name orpu-test--fixtures) file)
    file))

(defmacro orpu-test--visiting (file &rest body)
  "Visit FILE as on a graphic display, run BODY in the book buffer, kill it."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
             ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg))))
             ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
     (let* ((image-types (append '(png svg) (bound-and-true-p image-types)))
            (large-file-warning-threshold nil)
            (buf (find-file ,file)))
       (dolist (name '(office-reader-page office-reader-scale office-reader-rotation))
         (set-window-parameter (selected-window) name nil))
       (unwind-protect
           (with-current-buffer buf
             (run-hook-with-args 'window-buffer-change-functions (selected-window))
             ,@body)
         (when (buffer-live-p buf)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))))))

(defun orpu-test--call (doc tool &optional params)
  (office-reader-pdf--call doc tool params))

(defun orpu-test--texts (doc)
  "The text of every page of DOC, in order."
  (cl-loop for page below (office-reader-pdf-dyn-page-count doc)
           collect (string-trim (office-reader-pdf-dyn-text doc page))))

(defun orpu-test--hits (doc query)
  (office-reader-backend-search 'pdf doc query nil 100))

;;;; Search (find_text.rs, accented_lines.rs)

(ert-deftest orpu-search-finds-a-ligature-and-a-word-divided-at-a-line-end ()
  (orpu-test--require-module)
  (let* ((body (concat "BT /F2 14 Tf 90 700 Td (of\\200ce) Tj ET\n"
                       "BT /F1 14 Tf 90 650 Td (exam-) Tj 0 -16 Td (ple) Tj ET\n"))
         (file (orpu-test--file
                "find.pdf"
                (orpu-test--pdf
                 (list "<< /Type /Catalog /Pages 2 0 R >>"
                       "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R /F2 6 0 R >> >> >>"
                       (orpu-test--stream body)
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding /Differences [128 /fi] >> >>"))))
         (doc (office-reader-backend-open 'pdf file nil)))
    (should (= 1 (length (orpu-test--hits doc "office"))))
    (let ((hit (car (orpu-test--hits doc "example"))))
      (should hit)
      (should (= 2 (length (nth 3 hit))))
      (should (string-match-p "exam-\nple" (nth 1 hit))))
    (dolist (query '("exam-ple" "Exam- ple" "exam-"))
      (should (= 1 (length (orpu-test--hits doc query)))))
    (should-not (orpu-test--hits doc "examples"))))

(ert-deftest orpu-search-agrees-with-the-text-of-every-script-fixture ()
  (orpu-test--require-module)
  (dolist (name '("script-ar.pdf" "script-ar-cups.pdf" "script-de.pdf" "script-el.pdf" "script-he.pdf"
                  "script-hi.pdf" "script-ja.pdf" "script-ja-cups.pdf" "script-ru.pdf" "script-th.pdf"
                  "script-th-cups.pdf" "script-vi.pdf" "script-zhs.pdf" "script-zht.pdf"
                  "korean-chrome.pdf" "korean-cupsfilter.pdf"))
    (let* ((doc (office-reader-backend-open 'pdf (orpu-test--copy name) nil))
           (words (split-string (office-reader-pdf-dyn-text doc 0)))
           (word (cl-find-if (lambda (w) (>= (length w) 3)) words)))
      (should word)
      (should (orpu-test--hits doc word)))))

;;;; Opening: protected, broken and unusual files (cos/tests/encryption.rs, protecting_through_tools)

(defun orpu-test--protected (&optional pages)
  "A file of PAGES pages (default 3) protected with open password \"open\", owner \"boss\"."
  (let* ((source (orpu-test--file "a.pdf" (orpu-test--pages (or pages 3))))
         (doc (office-reader-backend-open 'pdf source nil))
         (locked (expand-file-name "locked.pdf" (file-name-directory source))))
    (orpu-test--call doc "doc_protect" '(:open_password "open" :permissions_password "boss"
                                         :printing "low" :changes "comment-fill-sign"))
    (office-reader-backend-save 'pdf doc locked nil)
    locked))

(ert-deftest orpu-protected-file-asks-for-a-password-and-shows-text-with-the-right-one ()
  (orpu-test--require-module)
  (let ((locked (orpu-test--protected)))
    (should-error (office-reader-backend-open 'pdf locked nil) :type 'office-reader-password-required)
    (dolist (wrong '("" "Open" "open " "bossy"))
      (should-error (office-reader-backend-open 'pdf locked wrong) :type 'office-reader-password-required))
    (let ((doc (office-reader-backend-open 'pdf locked "open")))
      (should (= 3 (office-reader-backend-page-count 'pdf doc)))
      (should (equal '("Page 1" "Page 2" "Page 3") (orpu-test--texts doc)))
      (should (string-match-p "Page 2" (office-reader-backend-text 'pdf doc)))
      (should (= 3 (length (orpu-test--hits doc "Page")))))))

(ert-deftest orpu-protected-file-opens-in-the-mode-and-the-owner-password-lifts-the-limits ()
  (orpu-test--require-module)
  (let ((locked (orpu-test--protected)))
    (unwind-protect
        (progn
          (setq-default office-reader--password "open")
          (orpu-test--visiting locked
            (should (eq major-mode 'office-reader-pdf-mode))
            (should (= 3 (office-reader-page-count)))
            (let ((security (plist-get (orpu-test--call office-reader--doc "doc_info") :security)))
              (should (plist-member security :copy))
              (should-not (plist-get security :copy))
              (should (plist-member security :extract_pages))
              (should-not (plist-get security :extract_pages)))
            (should-error (orpu-test--call office-reader--doc "text_extract") :type 'rust-error)
            (should (string-match-p "don't allow copying"
                                    (cadr (should-error (orpu-test--call office-reader--doc "text_extract")))))
            (should (orpu-test--hits office-reader--doc "Page"))
            (cl-letf (((symbol-function 'read-passwd) (lambda (&rest _) "boss")))
              (office-reader-run-command "protect.unlock"))
            (should (plist-get (plist-get (orpu-test--call office-reader--doc "doc_info") :security)
                               :opened_as_owner))
            (should (string-match-p "Page" (plist-get (car (plist-get (orpu-test--call office-reader--doc "text_extract") :pages))
                                                      :text)))))
      (setq-default office-reader--password nil))))

(ert-deftest orpu-protecting-with-no-password-is-refused ()
  (orpu-test--require-module)
  (let ((doc (office-reader-backend-open 'pdf (orpu-test--file "a.pdf" (orpu-test--pages 1)) nil)))
    (should-error (orpu-test--call doc "doc_protect"))
    (should-not (office-reader-backend-modified-p 'pdf doc))))

(ert-deftest orpu-files-that-are-not-pdfs-signal-an-error ()
  (orpu-test--require-module)
  (dolist (data '("" "hello, not a pdf" "%PDF-1.7\n"))
    (let ((err (should-error (office-reader-backend-open 'pdf (orpu-test--file "x.pdf" data) nil))))
      (should-not (eq (car err) 'office-reader-password-required))))
  (should-error (office-reader-backend-open 'pdf "/nonexistent/absent.pdf" nil)))

(ert-deftest orpu-file-with-a-damaged-xref-is-repaired-and-saved-whole ()
  (orpu-test--require-module)
  (let* ((good (orpu-test--pages 2))
         (at (string-match "startxref\n" good))
         (broken (concat (substring good 0 (+ at 10)) "9" (substring good (+ at 11))))
         (doc (office-reader-backend-open 'pdf (orpu-test--file "b.pdf" broken) nil))
         (out (expand-file-name "fixed.pdf" (make-temp-file "orpu-test" t))))
    (should (equal '("Page 1" "Page 2") (orpu-test--texts doc)))
    (orpu-test--call doc "page_rotate" '(:pages [1] :degrees 90))
    (office-reader-backend-save 'pdf doc out nil)
    (should (equal '("Page 1" "Page 2")
                   (orpu-test--texts (office-reader-backend-open 'pdf out nil))))))

(ert-deftest orpu-document-of-thousands-of-pages-opens-and-answers-for-the-last ()
  (orpu-test--require-module)
  (let ((doc (office-reader-backend-open 'pdf (orpu-test--file "huge.pdf" (orpu-test--pages 2000)) nil)))
    (should (= 2000 (office-reader-backend-page-count 'pdf doc)))
    (should (string-match-p "Page 2000" (office-reader-pdf-dyn-text doc 1999)))
    (should-error (office-reader-pdf-dyn-text doc 2000))
    (should (= 1 (length (orpu-test--hits doc "Page 2000"))))))

;;;; Save, history and page operations (document_actions.rs, page_actions.rs)

(ert-deftest orpu-incremental-save-keeps-the-original-bytes ()
  (orpu-test--require-module)
  (let* ((file (orpu-test--file "a.pdf" (orpu-test--pages 2)))
         (original (with-temp-buffer (set-buffer-multibyte nil) (insert-file-contents-literally file) (buffer-string)))
         (doc (office-reader-backend-open 'pdf file nil)))
    (orpu-test--call doc "comment_add" '(:page 1 :type "note" :at [20 20] :contents "kept"))
    (office-reader-pdf-dyn-save doc file t)
    (let ((saved (with-temp-buffer (set-buffer-multibyte nil) (insert-file-contents-literally file) (buffer-string))))
      (should (string-prefix-p original saved))
      (should (> (length saved) (length original))))
    (should (= 1 (plist-get (orpu-test--call (office-reader-backend-open 'pdf file nil) "comment_list") :count)))))

(ert-deftest orpu-undo-redo-walk-one-edit-at-a-time-and-a-new-edit-clears-redo ()
  (orpu-test--require-module)
  (let ((doc (office-reader-backend-open 'pdf (orpu-test--file "a.pdf" (orpu-test--pages 3)) nil)))
    (should-not (office-reader-backend-modified-p 'pdf doc))
    (orpu-test--call doc "page_reverse")
    (orpu-test--call doc "page_delete" '(:pages [1]))
    (should (equal '("Page 2" "Page 1") (orpu-test--texts doc)))
    (office-reader-pdf-dyn-undo doc)
    (should (equal '("Page 3" "Page 2" "Page 1") (orpu-test--texts doc)))
    (office-reader-pdf-dyn-undo doc)
    (should (equal '("Page 1" "Page 2" "Page 3") (orpu-test--texts doc)))
    (should-not (office-reader-backend-modified-p 'pdf doc))
    (should (office-reader-pdf-dyn-redo-label doc))
    (office-reader-pdf-dyn-redo doc)
    (orpu-test--call doc "page_rotate" '(:pages [1] :degrees 90))
    (should-not (office-reader-pdf-dyn-redo-label doc))))

(ert-deftest orpu-page-reverse-duplicate-and-crop-validate-their-arguments ()
  (orpu-test--require-module)
  (let ((doc (office-reader-backend-open 'pdf (orpu-test--file "a.pdf" (orpu-test--pages 3)) nil)))
    (orpu-test--call doc "page_reverse" '(:pages [1 2]))
    (should (equal '("Page 2" "Page 1" "Page 3") (orpu-test--texts doc)))
    (should-error (orpu-test--call doc "page_reverse" '(:pages [4])))
    (should-error (orpu-test--call doc "page_reverse" '(:pages [2])))
    (orpu-test--call doc "page_duplicate" '(:pages [2] :at 1))
    (should (equal '("Page 1" "Page 2" "Page 1" "Page 3") (orpu-test--texts doc)))
    (should-error (orpu-test--call doc "page_duplicate" '(:pages [2] :at 0)))
    (orpu-test--call doc "page_set_box" '(:pages [1] :margins [10 20 30 40]))
    (should (equal '(160.0 . 240.0) (office-reader-backend-page-size 'pdf doc 0)))
    (should-error (orpu-test--call doc "page_set_box" '(:pages [1] :margins [150 0 150 0])))))

;;;; Bookmarks (automation.rs bookmarks_through_tools)

(ert-deftest orpu-bookmarks-built-moved-and-renamed-reach-the-outline-after-reopen ()
  (orpu-test--require-module)
  (let* ((file (orpu-test--file "a.pdf" (orpu-test--pages 3)))
         (doc (office-reader-backend-open 'pdf file nil)))
    (should-not (plist-get (orpu-test--call doc "bookmark_list") :bookmarks))
    (orpu-test--call doc "bookmark_add" '(:title "Intro" :page 1))
    (orpu-test--call doc "bookmark_add" '(:title "Body" :page 2))
    (orpu-test--call doc "bookmark_add" '(:title "Detail" :page 3 :parent [2]))
    (orpu-test--call doc "bookmark_move" '(:path [1] :parent [2] :position 1))
    (orpu-test--call doc "bookmark_rename" '(:path [1 2] :title "Details"))
    (should-error (orpu-test--call doc "bookmark_delete" '(:path [9])))
    (office-reader-backend-save 'pdf doc file nil)
    (should (equal '((1 "Body" 1) (2 "Intro" 0) (2 "Details" 2))
                   (office-reader-backend-outline 'pdf (office-reader-backend-open 'pdf file nil))))))

;;;; Redaction (redact_text_after_q.rs, automation.rs redacting_through_tools)

(defun orpu-test--memo (lines)
  (orpu-test--pdf
   (list "<< /Type /Catalog /Pages 2 0 R >>"
         "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
         "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>"
         (orpu-test--stream
          (cl-loop for line in lines for i from 0
                   concat (format "BT /F1 12 Tf 20 %d Td (%s) Tj ET\n" (- 250 (* 20 i)) line)))
         "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")))

(ert-deftest orpu-redaction-removes-the-text-from-the-view-and-from-the-saved-file ()
  (orpu-test--require-module)
  (let* ((file (orpu-test--file "memo.pdf" (orpu-test--memo '("Call 555-123-4567 today" "SSN 123-45-6789 is private" "Public line"))))
         (doc (office-reader-backend-open 'pdf file nil))
         (out (expand-file-name "redacted.pdf" (file-name-directory file))))
    (should (= 1 (plist-get (orpu-test--call doc "redact_mark" '(:find "555-123-4567")) :marked)))
    (orpu-test--call doc "redact_mark" '(:find "123-45-6789" :overlay "SSN"))
    (should (string-match-p "4567" (office-reader-backend-text 'pdf doc)))
    (should (= 2 (plist-get (orpu-test--call doc "redact_apply") :applied)))
    (let ((text (office-reader-backend-text 'pdf doc)))
      (should-not (string-match-p "555\\|6789" text))
      (should (string-match-p "Call.*today\\|Public line" text)))
    (office-reader-pdf-dyn-save doc out nil)
    (let ((again (office-reader-backend-open 'pdf out nil)))
      (should-not (string-match-p "6789" (office-reader-backend-text 'pdf again)))
      (should (string-match-p "Public line" (office-reader-backend-text 'pdf again))))
    (should-not (string-match-p "4567" (with-temp-buffer
                                         (set-buffer-multibyte nil)
                                         (insert-file-contents-literally out)
                                         (buffer-string))))
    (should-error (orpu-test--call doc "redact_apply"))
    (should-error (orpu-test--call doc "redact_mark" '(:find "nowhere to be found")))))

(ert-deftest orpu-redaction-reports-the-bookmark-and-comment-that-still-hold-the-word ()
  (orpu-test--require-module)
  (let ((doc (office-reader-backend-open
              'pdf (orpu-test--file "memo.pdf" (orpu-test--memo '("Codename Bluefin report" "Public line"))) nil)))
    (orpu-test--call doc "bookmark_add" '(:title "Bluefin plans" :page 1))
    (orpu-test--call doc "comment_add" '(:page 1 :type "note" :at [300 100] :contents "Ask about bluefin"))
    (orpu-test--call doc "redact_mark" '(:find "Bluefin"))
    (let* ((applied (orpu-test--call doc "redact_apply"))
           (holding (plist-get applied :still_holding)))
      (should (= 1 (plist-get holding :bookmarks)))
      (should (= 1 (plist-get holding :comments)))
      (should (string-match-p "1 bookmark title and 1 comment" (car (plist-get applied :warnings)))))
    (should-not (string-match-p "Bluefin" (office-reader-backend-text 'pdf doc)))))

;;;; Forms (form_bulk.rs, button_caption.rs, list_selection.rs)

(defun orpu-test--form ()
  (orpu-test--pdf
   (list "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [6 0 R 7 0 R] /DA (/Helv 12 Tf 0 g) /DR << /Font << /Helv 5 0 R >> >> >> >>"
         "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
         "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> /Annots [6 0 R 7 0 R] >>"
         (orpu-test--stream "BT /F1 12 Tf 20 100 Td (form) Tj ET")
         "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
         "<< /Type /Annot /Subtype /Widget /FT /Tx /T (narrow) /Rect [10 250 150 268] /F 4 /DA (/Helv 12 Tf 0 g) >>"
         "<< /Type /Annot /Subtype /Widget /FT /Tx /T (wide) /Rect [10 200 310 218] /F 4 /DA (/Helv 12 Tf 0 g) >>")))

(defun orpu-test--field (doc name)
  (cl-find name (plist-get (orpu-test--call doc "form_fields") :fields)
           :key (lambda (f) (plist-get f :name)) :test #'equal))

(ert-deftest orpu-filled-form-fields-survive-save-and-a-value-that-does-not-fit-warns ()
  (orpu-test--require-module)
  (let* ((file (orpu-test--file "f.pdf" (orpu-test--form)))
         (doc (office-reader-backend-open 'pdf file nil))
         (long "Doe, Jane (represented by John Doe)"))
    (let ((result (orpu-test--call doc "form_fill" (list :values (list :narrow long :wide "Ada")))))
      (should (= 1 (length (plist-get result :warnings))))
      (should (string-prefix-p "form field \"narrow\" (page 1): the value does not fit"
                               (car (plist-get result :warnings)))))
    (should-not (plist-member (orpu-test--call doc "form_fill" '(:values (:narrow "Ada"))) :warnings))
    (orpu-test--call doc "form_fill" (list :values (list :narrow long)))
    (office-reader-backend-save 'pdf doc file nil)
    (let ((again (office-reader-backend-open 'pdf file nil)))
      (should (equal long (plist-get (orpu-test--field again "narrow") :value)))
      (should (equal "Ada" (plist-get (orpu-test--field again "wide") :value)))
      (should-error (orpu-test--call again "form_fill" '(:values (:nothing "x")))))))

;;;; Comments (annotations round trip)

(ert-deftest orpu-comments-with-replies-survive-save-and-reopen-and-delete-with-their-thread ()
  (orpu-test--require-module)
  (let* ((file (orpu-test--file "a.pdf" (orpu-test--pages 2)))
         (doc (office-reader-backend-open 'pdf file nil))
         (id (plist-get (plist-get (orpu-test--call doc "comment_add" '(:page 1 :type "note" :at [20 20] :contents "first")) :comment) :id)))
    (orpu-test--call doc "comment_reply" (list :id id :text "answer"))
    (let ((reply (plist-get (car (plist-get (car (plist-get (orpu-test--call doc "comment_list") :comments)) :replies)) :id)))
      (orpu-test--call doc "comment_reply" (list :id reply :text "answer to the answer")))
    (orpu-test--call doc "comment_edit" (list :id id :contents "first, edited"))
    (should (= 1 (plist-get (orpu-test--call doc "comment_list") :count)))
    (office-reader-backend-save 'pdf doc file nil)
    (let* ((again (office-reader-backend-open 'pdf file nil))
           (listing (format "%S" (orpu-test--call again "comment_list"))))
      (dolist (text '("first, edited" "answer" "answer to the answer"))
        (should (string-match-p (regexp-quote text) listing)))
      (orpu-test--call again "comment_delete" (list :id id))
      (should (= 0 (plist-get (orpu-test--call again "comment_list") :count)))
      (should-not (string-match-p "answer" (format "%S" (orpu-test--call again "comment_list")))))))

;;;; Signatures (sign test data)

(ert-deftest orpu-signature-made-by-another-program-is-listed ()
  (orpu-test--require-module)
  (dolist (name '("openssl-signed.pdf" "x509-rsa-sha1.pdf"))
    (let* ((doc (office-reader-backend-open 'pdf (orpu-test--copy name) nil))
           (listing (orpu-test--call doc "sign_list")))
      (should (= 1 (plist-get listing :count)))
      (should (stringp (plist-get (car (plist-get listing :signatures)) :status)))))
  (should-not (equal "invalid"
                     (plist-get (car (plist-get (orpu-test--call (office-reader-backend-open 'pdf (orpu-test--copy "openssl-signed.pdf") nil)
                                                                "sign_list")
                                               :signatures))
                               :status))))

;;;; Tools that refuse

(ert-deftest orpu-hostile-arguments-fail-and-leave-the-document-unchanged ()
  (orpu-test--require-module)
  (let ((doc (office-reader-backend-open 'pdf (orpu-test--file "a.pdf" (orpu-test--pages 2)) nil)))
    (dolist (case '(("page_delete" (:pages [0]))
                    ("page_delete" (:pages [99]))
                    ("page_rotate" (:pages [1] :degrees 45))
                    ("comment_add" (:page 9 :type "note" :at [1 1] :contents "x"))
                    ("comment_add" (:page 1 :type "no such type" :at [1 1] :contents "x"))
                    ("no_such_tool" nil)))
      (should-error (orpu-test--call doc (car case) (cadr case))))
    (should-not (office-reader-backend-modified-p 'pdf doc))
    (should (equal '("Page 1" "Page 2") (orpu-test--texts doc)))))

(ert-deftest orpu-read-only-buffer-refuses-an-editing-tool-and-keeps-the-document ()
  (orpu-test--require-module)
  (let ((doc (office-reader-backend-open 'pdf (orpu-test--file "a.pdf" (orpu-test--pages 2)) nil))
        (office-reader-pdf--view-only t))
    (should-error (orpu-test--call doc "page_reverse"))
    (should-not (office-reader-backend-modified-p 'pdf doc))
    (should (equal '("Page 1" "Page 2") (orpu-test--texts doc)))))

(provide 'office-reader-pdf-upstream-test)
;;; office-reader-pdf-upstream-test.el ends here
