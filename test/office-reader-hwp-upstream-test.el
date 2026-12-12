;;; office-reader-hwp-upstream-test.el --- HWP tests ported from rhwp  -*- lexical-binding: t; -*-

;; Scenarios from the rhwp engine's own tests (see
;; docs/plans/2026-12-12-upstream-test-port-word-hwp.md), run through the Emacs
;; commands and the module: opening HWP 3.0, HML, HWPX and password documents,
;; damaged files, text and search in tables and text boxes, saving and reopening.
;; Fixtures: test/fixtures/hwp/upstream (origins in test/fixtures/hwp/SOURCES.md).
;; The tests skip unless the module is built, unless OFFICE_READER_REQUIRE_MODULES
;; lists "hwp".

(require 'ert)
(require 'cl-lib)
(require 'office-reader-hwp)
(require 'office-reader-hwp-util)

(defconst orhu-test--dir
  (expand-file-name "fixtures/hwp/upstream/"
                    (file-name-directory (or load-file-name buffer-file-name))))

(defun orhu-test--copy (name &optional new-name)
  "Copy upstream fixture NAME into a fresh directory, as NEW-NAME; return the copy."
  (let ((dir (make-temp-file "orhu-test" t)))
    (copy-file (expand-file-name name orhu-test--dir)
               (expand-file-name (or new-name name) dir))
    (expand-file-name (or new-name name) dir)))

(defun orhu-test--write (name content)
  "Write CONTENT (a unibyte or multibyte string) to NAME in a fresh directory."
  (let ((file (expand-file-name name (make-temp-file "orhu-test" t))))
    (let ((coding-system-for-write 'utf-8-unix))
      (with-temp-file file (insert content)))
    file))

(defun orhu-test--open (name &optional password)
  "Open upstream fixture NAME with the module."
  (office-reader-hwp-dyn-open (expand-file-name name orhu-test--dir) password))

(defun orhu-test--error-text (thunk)
  "The message of the `rust-error' THUNK signals."
  (error-message-string (should-error (funcall thunk) :type 'rust-error)))

;;;; HWP 3.0

(ert-deftest orhu-hwp3-documents-open-render-and-have-a-page-size ()
  (orh-test--require-module)
  (dolist (name '("hwp3-ellipse-empty-textbox.hwp" "hwp3-pagedef-1915.hwp"
                  "hwp3-empty-cell.hwp" "issue1892_hwp3_tab_roundtrip.hwp"))
    (let ((doc (orhu-test--open name)))
      (should (>= (office-reader-hwp-dyn-page-count doc) 1))
      (let ((page (office-reader-hwp-dyn-render-page doc 0 0.5 0 nil)))
        (should (eq (car page) 'png))
        (should (string-prefix-p "\211PNG\r\n\032\n" (cdr page)))))))

(ert-deftest orhu-hwp3-document-opens-in-the-viewer-and-saves-as-hwp-5 ()
  (orh-test--require-module)
  (let ((file (orhu-test--copy "issue1892_hwp3_tab_roundtrip.hwp")) text)
    (orh-test--visiting file
      (setq text (orh-test--text))
      (should (string-match-p "[^ \n]" text))
      (office-reader-toggle-read-only)
      (office-reader-insert-text "추가")
      (save-buffer)
      (should-not (buffer-modified-p)))
    (orh-test--visiting file
      (should (string-match-p "추가" (orh-test--text)))
      (should (string-match-p "[^ \n]" (replace-regexp-in-string "추가" "" (orh-test--text)))))))

;;;; Password documents

(ert-deftest orhu-password-documents-signal-until-the-password-is-given ()
  (orh-test--require-module)
  (dolist (name '("HWP3-password-123456.hwp" "HWP5-password-123456.hwpx"))
    (should-error (orhu-test--open name) :type 'office-reader-password-required)
    (should-error (orhu-test--open name "wrong-password") :type '(office-reader-password-required rust-error))
    (let ((doc (orhu-test--open name "123456")))
      (should (= (office-reader-hwp-dyn-page-count doc) 24))
      (should (string-match-p "안내문" (office-reader-hwp-dyn-text doc))))))

(ert-deftest orhu-the-viewer-asks-for-the-password-and-opens-the-document ()
  (orh-test--require-module)
  (let ((asked 0))
    (cl-letf (((symbol-function 'read-passwd)
               (lambda (&rest _) (cl-incf asked) "123456")))
      (let ((noninteractive nil))
        (orh-test--visiting (orhu-test--copy "HWP3-password-123456.hwp")
          (should (eq major-mode 'office-reader-hwp-mode))
          (should (= (office-reader-page-count) 24))
          (should (string-match-p "안내문" (orh-test--text))))))
    (should (= asked 1))))

(defun orhu-test--visit-capturing-messages (file)
  "Visit FILE and return (BUFFER . MESSAGES), the messages shown while it opened.
A failing mode function does not abort `find-file'; Emacs reports it with a message."
  (let ((messages nil))
    (cl-letf* ((original (symbol-function 'message))
               ((symbol-function 'message)
                (lambda (format-string &rest args)
                  (when format-string (push (apply #'format format-string args) messages))
                  (apply original format-string args))))
      (let ((large-file-warning-threshold nil))
        (cons (find-file-noselect file) (nreverse messages))))))

(ert-deftest orhu-the-viewer-gives-up-after-three-wrong-passwords ()
  (orh-test--require-module)
  (let ((asked 0))
    (cl-letf (((symbol-function 'read-passwd)
               (lambda (&rest _) (cl-incf asked) "wrong")))
      (let* ((noninteractive nil)
             (opened (orhu-test--visit-capturing-messages (orhu-test--copy "HWP5-password-123456.hwpx"))))
        (unwind-protect
            (progn
              (should (<= 3 asked 4))
              (should-not (buffer-local-value 'office-reader--doc (car opened)))
              (should (cl-some (lambda (m) (string-match-p "File mode specification error.*password" m))
                               (cdr opened))))
          (kill-buffer (car opened)))))))

;;;; HML, damaged and unknown files

(defconst orhu-test--hml
  "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"no\"?>
<HWPML Style=\"embed\" SubVersion=\"9.0.1.0\" Version=\"2.9\">
  <HEAD SecCnt=\"1\" />
  <BODY><SECTION Id=\"0\"><P ParaShape=\"0\" Style=\"0\"><TEXT CharShape=\"0\"><CHAR>안녕 HML 123</CHAR></TEXT></P></SECTION></BODY>
  <TAIL />
</HWPML>")

(ert-deftest orhu-hml-opens-by-content-in-each-encoding ()
  (orh-test--require-module)
  (dolist (coding '(utf-8-with-signature-unix utf-16le-with-signature utf-16be-with-signature))
    (let ((file (expand-file-name "doc.hml" (make-temp-file "orhu-test" t))))
      (let ((coding-system-for-write coding)) (write-region orhu-test--hml nil file))
      (let ((doc (office-reader-hwp-dyn-open file nil)))
        (should (string-match-p "안녕 HML 123" (office-reader-hwp-dyn-text doc)))))))

(ert-deftest orhu-hml-opens-with-find-file-and-saving-it-is-refused ()
  "HML opens in the HWP mode; rhwp cannot write HML, so a save names the formats
it can write and leaves the file as it was."
  (orh-test--require-module)
  (let* ((file (expand-file-name "doc.hml" (make-temp-file "orhu-test" t)))
         (large-file-warning-threshold nil))
    (let ((coding-system-for-write 'utf-8-unix)) (write-region orhu-test--hml nil file))
    (let ((before (with-temp-buffer (insert-file-contents-literally file) (buffer-string)))
          (buf (find-file-noselect file)))
      (unwind-protect
          (with-current-buffer buf
            (should (eq major-mode 'office-reader-hwp-mode))
            (should (string-match-p "안녕 HML 123" (office-reader-backend-text 'hwp office-reader--doc)))
            (office-reader-toggle-read-only)
            (set-buffer-modified-p t)
            (let ((err (should-error (save-buffer) :type 'user-error)))
              (should (string-match-p "HWP\\|HWPX" (cadr err))))
            (should (equal before (with-temp-buffer (insert-file-contents-literally file)
                                                    (buffer-string)))))
        (with-current-buffer buf (set-buffer-modified-p nil))
        (kill-buffer buf)))))

(ert-deftest orhu-hml-with-a-table-and-a-text-box-is-searchable ()
  (orh-test--require-module)
  (let* ((table "<HWPML Version=\"2.91\"><HEAD/><BODY><SECTION>
  <P><TEXT><CHAR>본문전용단어 공통단어</CHAR></TEXT></P>
  <P><TEXT><TABLE RowCount=\"1\" ColCount=\"1\">
    <SHAPEOBJECT><SIZE Width=\"4000\" Height=\"1200\"/></SHAPEOBJECT>
    <ROW><CELL ColAddr=\"0\" RowAddr=\"0\" Width=\"4000\" Height=\"1200\"><PARALIST>
      <P><TEXT><CHAR>셀전용단어 공통단어</CHAR></TEXT></P>
    </PARALIST></CELL></ROW>
  </TABLE></TEXT></P>
</SECTION></BODY><TAIL/></HWPML>")
         (doc (office-reader-hwp-dyn-open (orhu-test--write "table.hml" table) nil)))
    (should (= (length (office-reader-hwp-dyn-search doc "본문전용단어" t 10)) 1))
    (should (= (length (office-reader-hwp-dyn-search doc "셀전용단어" t 10)) 1))
    (should (= (length (office-reader-hwp-dyn-search doc "공통단어" t 10)) 2))
    (should-not (office-reader-hwp-dyn-search doc "없는단어" t 10))))

(ert-deftest orhu-hml-with-dangerous-entities-is-refused ()
  (orh-test--require-module)
  (dolist (doctype '("<!DOCTYPE HWPML [<!ENTITY a \"AAAAAAAAAA\"><!ENTITY b \"&a;&a;\">]>"
                     "<!DOCTYPE HWPML [<!ENTITY b SYSTEM \"file:///etc/passwd\">]>"))
    (let ((xml (concat "<?xml version=\"1.0\"?>\n" doctype
                       "\n<HWPML Style=\"embed\" SubVersion=\"9.0.1.0\" Version=\"2.9\">"
                       "<HEAD SecCnt=\"1\"/><BODY><SECTION Id=\"0\">&b;</SECTION></BODY><TAIL/></HWPML>")))
      (should-error (office-reader-hwp-dyn-open (orhu-test--write "evil.hml" xml) nil)
                    :type 'rust-error))))

(ert-deftest orhu-equation-document-reads-the-same-in-hml-hwp-and-hwpx ()
  (orh-test--require-module)
  (let ((hwp (office-reader-hwp-dyn-text (orhu-test--open "exambank_math_equations_min.hwp"))))
    (should (string-match-p "[^ \n]" hwp))
    (should (equal hwp (office-reader-hwp-dyn-text
                        (orhu-test--open "exambank_math_equations_min.hwpx"))))
    (should (equal hwp (office-reader-hwp-dyn-text
                        (orhu-test--open "exambank_math_equations_min.hml"))))))

(ert-deftest orhu-damaged-and-unknown-files-are-refused-with-a-message ()
  (orh-test--require-module)
  (dolist (case `(("tiny.hwp" . "x")
                  ("garbage.hwp" . ,(make-string 4096 ?z))
                  ("note.hwp" . "just some text, not a document")
                  ("drm.hwp" . ,(concat "\0\0\0\0\0\0\0\0DRMONE" (make-string 100 0)))))
    (let ((message (orhu-test--error-text
                    (lambda () (office-reader-hwp-dyn-open (orhu-test--write (car case) (cdr case)) nil)))))
      (should (> (length message) 10)))))

(ert-deftest orhu-a-damaged-file-is-reported-and-no-document-is-shown ()
  (orh-test--require-module)
  (let ((opened (orhu-test--visit-capturing-messages
                 (orhu-test--write "broken.hwp" (make-string 2048 ?q)))))
    (unwind-protect
        (progn
          (should-not (buffer-local-value 'office-reader--doc (car opened)))
          (should (cl-some (lambda (m) (string-match-p "File mode specification error.*rust-error" m))
                           (cdr opened))))
      (kill-buffer (car opened)))))

(ert-deftest orhu-truncated-documents-do-not-crash-the-module ()
  (orh-test--require-module)
  (dolist (name '("blank2010.hwp" "sample.hwpx"))
    (let ((bytes (with-temp-buffer
                   (set-buffer-multibyte nil)
                   (insert-file-contents-literally (expand-file-name name orh-test--fixtures))
                   (buffer-string))))
      (dolist (keep (list (/ (length bytes) 2) (- (length bytes) 40)))
        (let ((file (expand-file-name name (make-temp-file "orhu-test" t))))
          (let ((coding-system-for-write 'no-conversion))
            (write-region (substring bytes 0 keep) nil file))
          (condition-case err
              (let ((doc (office-reader-hwp-dyn-open file nil)))
                (office-reader-hwp-dyn-page-count doc)
                (office-reader-hwp-dyn-text doc))
            (rust-error nil)
            (error (ert-fail (format "%s cut to %d: %S" name keep err)))))))))

;;;; Documents with structure

(ert-deftest orhu-structured-documents-open-render-and-search ()
  (orh-test--require-module)
  (dolist (name '("footnote-tbox-01.hwp" "footnote-tbox-01.hwpx" "endnote-01.hwp" "form-02.hwp"
                  "calc-cell.hwp" "hwpers_test4_complex_table.hwp" "basic-table-01.hwpx"
                  "tbox-v-flow-01.hwpx" "header-footer-paper-frame.hwpx"
                  "issue1893_clickhere_field_roundtrip.hwpx" "field-multipara-clickhere.hwpx"
                  "ref_text.hwpx" "ref_table.hwpx" "ref_mixed.hwpx"))
    (let ((doc (orhu-test--open name)))
      (should (>= (office-reader-hwp-dyn-page-count doc) 1))
      (should (eq (car (office-reader-hwp-dyn-render-page doc 0 0.5 0 nil)) 'png))
      (let ((word (car (split-string (office-reader-hwp-dyn-text doc) "[ \t\n]+" t))))
        (when word
          (should (office-reader-hwp-dyn-search doc word nil 5)))))))

(ert-deftest orhu-hwpx-document-with-a-click-here-field-saves-and-reopens ()
  (orh-test--require-module)
  (let ((file (orhu-test--copy "issue1893_clickhere_field_roundtrip.hwpx")) before)
    (orh-test--visiting file
      (setq before (orh-test--text))
      (office-reader-toggle-read-only)
      (office-reader-insert-text "끝")
      (save-buffer))
    (orh-test--visiting file
      (should (string-match-p "끝" (orh-test--text)))
      (should (string-match-p (regexp-quote (string-trim before)) (orh-test--text))))))

;;;; Editing and saving

(defun orhu-test--html ()
  "The document HTML of the visited document."
  (office-reader-backend-document-html 'hwp office-reader--doc))

(defun orhu-test--count (regexp string)
  "Number of matches of REGEXP in STRING."
  (let ((count 0) (start 0))
    (while (string-match regexp string start)
      (setq count (1+ count) start (match-end 0)))
    count))

(ert-deftest orhu-table-cells-take-text-rows-and-merges-and-survive-a-save-as-hwp-and-hwpx ()
  (orh-test--require-module)
  (dolist (extension '("hwp" "hwpx"))
    (let ((file (orhu-test--copy "../blank2010.hwp" (concat "table." extension)))
          (make-backup-files nil))
      (orh-test--visiting file
        (office-reader-toggle-read-only)
        (office-reader-insert-text "표 앞")
        (office-reader-edit-command "end")
        (office-reader-edit-command "splitParagraph")
        (office-reader-execute "table:create" '(:rows 3 :columns 3))
        (office-reader-insert-text "가나다")
        (office-reader-edit-command "deleteBackward")
        (office-reader-execute "table:insert-row-below")
        (should (= (orhu-test--count "<td" (orhu-test--html)) 12))
        (office-reader-edit-command "selectAll")
        (office-reader-edit-command "moveRight" :extendSelection t)
        (office-reader-edit-command "moveDown" :extendSelection t)
        (office-reader-execute "table:cell-merge")
        (should (string-match-p "colspan=\"2\"" (orhu-test--html)))
        (save-buffer))
      (orh-test--visiting file
        (let ((html (orhu-test--html)))
          (should (string-match-p "가나" html))
          (should-not (string-match-p "가나다" html))
          (should (string-match-p "colspan=\"2\"" html))
          (should (string-match-p "rowspan=\"2\"" html)))))))

(ert-deftest orhu-memo-and-bookmark-survive-a-save-and-reopen ()
  (orh-test--require-module)
  (let ((file (orhu-test--copy "../blank2010.hwp" "memo.hwpx"))
        (make-backup-files nil))
    (orh-test--visiting file
      (office-reader-toggle-read-only)
      (office-reader-insert-text "메모 대상")
      (office-reader-execute "insert:bookmark" '(:name "책갈피1"))
      (office-reader-edit-command "home" :extendSelection t)
      (office-reader-execute "insert:comment" '(:text "메모 내용" :author "작성자"))
      (save-buffer))
    (orh-test--visiting file
      (should (string-match-p "메모 내용"
                              (format "%S" (plist-get (office-reader-execute "view:memo-list") :result))))
      (should (string-match-p "책갈피1"
                              (format "%S" (plist-get (office-reader-execute "insert:bookmark-list")
                                                      :result)))))))

(provide 'office-reader-hwp-upstream-test)
;;; office-reader-hwp-upstream-test.el ends here
