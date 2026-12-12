;;; office-reader-epub-test.el --- EPUB mode tests  -*- lexical-binding: t; -*-

;; Drives `office-reader-epub-mode' through `find-file' on test/fixtures/epub:
;; Korean chapter text, TOC and link navigation, paginated/continuous
;; views, CFI positions saved and restored across visits, bookmarks, the
;; source buffer with live preview, preview edits written to the source
;; with undo/redo, metadata, split/merge, validation, read-aloud and save.
;; Module tests skip when `office-reader-epub-dyn' is not built, unless
;; OFFICE_READER_REQUIRE_MODULES lists "epub" (CI).

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)

(defconst orep-test--fixtures
  (expand-file-name "fixtures/epub/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orep-test--require-module ()
  "Load the EPUB module, or skip unless OFFICE_READER_REQUIRE_MODULES lists epub."
  (let ((ready (or (featurep 'office-reader-epub-dyn) (office-reader-module-path 'epub))))
    (if (member "epub" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                     "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-epub-dyn is not built")))
    (office-reader-require-module 'epub)))

(defun orep-test--copy (name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "orep-test" t)))
    (copy-file (expand-file-name name orep-test--fixtures) (expand-file-name name dir))
    (expand-file-name name dir)))

(defmacro orep-test--visiting (file &rest body)
  "Visit FILE, run BODY in its buffer, then kill it and its helper buffers."
  (declare (indent 1))
  `(let* ((large-file-warning-threshold nil) ; never wait at the large-file prompt
          (buf (find-file-noselect ,file)))
     (unwind-protect
         (with-current-buffer buf
           (switch-to-buffer buf)
           ,@body)
       (when (buffer-live-p buf)
         (with-current-buffer buf (set-buffer-modified-p nil))
         (kill-buffer buf)))))

(defmacro orep-test--with-places (&rest body)
  "Run BODY with a fresh places file."
  (declare (indent 0))
  `(let ((office-reader-epub-places-file (make-temp-file "orep-places" nil ".eld")))
     (unwind-protect (progn ,@body)
       (delete-file office-reader-epub-places-file))))

(defun orep-test--goto-text (text)
  "Move point to the start of TEXT in the buffer."
  (goto-char (point-min))
  (should (search-forward text nil t))
  (goto-char (match-beginning 0)))

;;;; Undo keys and history

(ert-deftest orep-redo-is-command-shift-z-and-undo-is-command-z ()
  "The generated edit keymap binds the keys a Mac user types: s-z undoes, s-Z redoes."
  (let ((edit (plist-get (office-reader-commands-table 'epub) :edit)))
    (should (eq (keymap-lookup edit "s-z") #'office-reader-epub-undo))
    (should (eq (keymap-lookup edit "s-Z") #'office-reader-epub-redo))
    (should-not (keymap-lookup edit "S-s-z"))))

(ert-deftest orep-edit-base-map-inherits-the-undo-package-remaps ()
  "Undo commands of undo-fu, undo-tree, evil and vundo run the EPUB ones."
  (pcase-dolist (`(,command . ,target)
                 '((undo-fu-only-undo . office-reader-epub-undo)
                   (undo-fu-only-redo . office-reader-epub-redo)
                   (undo-tree-undo . office-reader-epub-undo)
                   (undo-tree-redo . office-reader-epub-redo)
                   (evil-undo . office-reader-epub-undo)
                   (evil-redo . office-reader-epub-redo)
                   (vundo . office-reader-epub-undo-history)))
    (should (eq (lookup-key office-reader-epub-edit-base-map (vector 'remap command)) target))))

(ert-deftest orep-undo-history-lists-the-edits-and-undoes-back-to-the-chosen-one ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orep-test--copy "epub3-ko.epub")))
      (orep-test--visiting file
        (office-reader-epub-goto 3)
        (office-reader-toggle-read-only)
        (orep-test--goto-text "안녕하세요")
        (insert "가")
        (undo-boundary)
        (orep-test--goto-text "이것은")
        (delete-char 3)
        (let ((src (office-reader-epub--edit-source)))
          (with-current-buffer src (undo-boundary))
          (let (offered)
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_prompt choices &rest _)
                         (setq offered (mapcar #'car choices))
                         (car (car (last choices))))))
              (office-reader-epub-undo-history))
            (should (= (length offered) 2))
            (should (string-match-p "Delete" (car offered)))
            (should (string-match-p "Insert" (cadr offered))))
          (should-not (string-match-p "반갑" (buffer-string)))
          (with-current-buffer src
            (should (string-match-p "<p>안녕하세요\\. 이것은 한국어" (buffer-string)))))))))

(ert-deftest orep-undo-history-without-edits-says-so ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-toggle-read-only)
      (should-error (office-reader-epub-undo-history) :type 'user-error))))

;;;; Errors are reported

(ert-deftest orep-image-that-cannot-be-loaded-says-why ()
  (orep-test--require-module)
  (orep-test--visiting (orep-test--copy "epub3-ko.epub")
    (let (messages)
      (cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
                ((symbol-function 'office-reader-epub-dyn-resource)
                 (lambda (&rest _) (signal 'rust-error '("resource is damaged"))))
                ((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
        (with-temp-buffer
          (office-reader-epub--insert-image "../media/file0.png" "cover" "EPUB/text/ch001.xhtml")
          (should (equal (buffer-string) "[cover]"))))
      (should (cl-some (lambda (m) (and (string-match-p "EPUB/media/file0\\.png" m)
                                        (string-match-p "resource is damaged" m)))
                       messages)))))

(ert-deftest orep-saved-position-that-cannot-be-restored-says-why ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orep-test--copy "epub3-ko.epub")) messages)
      (orep-test--visiting file
        (office-reader-epub-save-position))
      (cl-letf (((symbol-function 'office-reader-epub--goto-location)
                 (lambda (&rest _) (signal 'rust-error '("no such place"))))
                ((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
        (orep-test--visiting file
          (should (office-reader-epub--saved-location))))
      (should (cl-some (lambda (m) (and (string-match-p "saved position" m)
                                        (string-match-p "no such place" m)))
                       messages)))))

;;;; Without the module

(ert-deftest orep-every-ui-id-is-a-real-command ()
  (let ((ids (cl-loop for row in (office-reader-command-map-rows 'epub)
                      for id = (plist-get row :id)
                      when (and (string-prefix-p "ui." id) (not (plist-get row :hidden)))
                      collect id)))
    (should (> (length ids) 45))
    (should-not (cl-remove-if (lambda (id) (office-reader-commands-ui-command 'epub id)) ids))
    (dolist (id ids)
      (should-not (string-match-p "/ui\\." (symbol-name (office-reader-commands-command-for 'epub id)))))
    (should (eq (office-reader-commands-command-for 'epub "ui.bookmark-jump")
                #'office-reader-epub-bookmark-jump))
    (should (eq (office-reader-commands-command-for 'epub "ui.undo") #'office-reader-epub-undo))))

(ert-deftest orep-text-map-collapses-space-and-entities ()
  (should (equal (office-reader-epub--text-map "  a \n b ") '("a b" . [2 3 6 7])))
  (should (equal (office-reader-epub--text-map "x&amp;y" t) '("x&y" . [0 1 6 7])))
  (should (equal (office-reader-epub--resolve "EPUB/text/ch001.xhtml" "../media/a.png#x")
                 '("EPUB/media/a.png" . "x")))
  (should-not (office-reader-epub--resolve "EPUB/a.xhtml" "https://example.org/"))
  (should (equal (office-reader-epub--piece-spans
                  "<p><span data-cfi-node=\"0\">ab</span> <b><span data-cfi-node=\"1\">c</span></b></p>")
                 '((3 . 5) (9 . 10)))))

;;;; With the module

(ert-deftest orep-opens-read-only-and-navigates-toc ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (should (eq major-mode 'office-reader-epub-mode))
      (should buffer-read-only)
      (should-not office-reader-epub--continuous)
      (should (= 4 (office-reader-page-count)))
      (should (= 0 office-reader-epub--chapter))
      (office-reader-epub-goto-toc-entry "제2장 한국어")
      (should (= 3 office-reader-epub--chapter))
      (should (string-match-p "안녕하세요. 이것은 한국어 장입니다." (buffer-string)))
      (should-not (string-match-p "Intro text" (buffer-string)))
      (should (looking-at "제2장 한국어"))
      (should (eql 0 (get-text-property (point) 'office-reader-epub-node)))
      (office-reader-epub-goto-toc-entry "소절 2.1")
      (should (looking-at "소절 2.1"))
      (office-reader-epub-history-back)
      (should (looking-at "제2장 한국어"))
      (office-reader-epub-history-forward)
      (should (looking-at "소절 2.1"))
      (office-reader-epub-previous-chapter)
      (should (string-match-p "Intro text" (buffer-string)))
      (with-current-buffer (office-reader-epub-toc)
        (should (eq major-mode 'office-reader-epub-toc-mode))
        (orep-test--goto-text "  소절 2.1")
        (office-reader-epub-toc-visit))
      (should (looking-at "소절 2.1"))
      (should (equal "epubcfi(/6/8!/4/2[ch2]/6[s21]/2/1:0)" (office-reader-epub-cfi-at)))
      (should-error (insert "x") :type 'buffer-read-only))))

(ert-deftest orep-links-follow-into-the-book ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-epub-goto 1)
      (orep-test--goto-text "제2장 한국어")
      (should (equal '("EPUB/text/ch002.xhtml" . "ch2") (office-reader-epub--link-at)))
      (should (eq 'link (office-reader-epub-context-target)))
      (office-reader-epub-follow-link)
      (should (= 3 office-reader-epub--chapter))
      (should (looking-at "제2장 한국어"))
      (office-reader-epub-history-back)
      (should (= 1 office-reader-epub--chapter))
      (orep-test--goto-text "제2장 한국어")
      (should (equal "제2장 한국어 안녕하세요. 이것은 한국어 장입니다. 소절 2.1 더 많은 텍스트."
                     (office-reader-epub-footnote-text '("EPUB/text/ch002.xhtml" . "ch2")))))))

(ert-deftest orep-continuous-mode-keeps-position ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (office-reader-epub-goto 3)
      (orep-test--goto-text "이것은")
      (office-reader-epub-toggle-paginated)
      (should office-reader-epub--continuous)
      (should (string-match-p "Intro text\\.\\(.\\|\n\\)*더 많은 텍스트" (buffer-string)))
      (should (looking-at "이것은"))
      (office-reader-epub-toggle-paginated)
      (should-not office-reader-epub--continuous)
      (should (looking-at "이것은"))
      (office-reader-epub-next-page)
      (should (= 3 (office-reader-epub--chapter-at)))
      (goto-char (point-min))
      (set-window-start nil (point-min))
      (office-reader-epub-previous-page)
      (should (= 2 office-reader-epub--chapter))
      (should (string-match-p "Intro text" (buffer-string))))))

(ert-deftest orep-position-saved-and-restored-by-cfi ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orep-test--copy "epub3-ko.epub"))
          cfi)
      (orep-test--visiting file
        (office-reader-epub-goto 3)
        (orep-test--goto-text "한국어 장입니다")
        (setq cfi (office-reader-epub-cfi-at))
        (should (equal "epubcfi(/6/8!/4/2[ch2]/4/1:11)" cfi)))
      (should (string-match-p (regexp-quote cfi)
                              (with-temp-buffer
                                (insert-file-contents office-reader-epub-places-file)
                                (buffer-string))))
      (orep-test--visiting file
        (should (= 3 office-reader-epub--chapter))
        (should (looking-at "한국어 장입니다"))
        (goto-char (point-min))
        (office-reader-epub-restore-position)
        (should (looking-at "한국어 장입니다"))
        (let ((record (office-reader-epub-bookmark-make-record)))
          (should (equal cfi (alist-get 'cfi (cdr record))))
          (office-reader-epub-goto 0)
          (office-reader-epub-bookmark-handler record)
          (should (looking-at "한국어 장입니다")))))))

(ert-deftest orep-source-edit-updates-preview-and-preview-edit-writes-source ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orep-test--copy "epub3-ko.epub"))
          png)
      (orep-test--visiting file
        (setq png (office-reader-epub-dyn-resource office-reader--doc "EPUB/media/file0.png" nil))
        (office-reader-epub-goto 3)
        (orep-test--goto-text "더 많은")
        (let ((book (current-buffer))
              (src (office-reader-epub-open-chapter-source)))
          (with-current-buffer src
            (should office-reader-epub-source-mode)
            (should (derived-mode-p 'nxml-mode))
            (should (looking-at "더 많은 텍스트.</p>"))
            (goto-char (point-min))
            (search-forward "더 많은 텍스트.")
            (replace-match "바뀐 문장.")
            (should (timerp office-reader-epub--source-timer))
            (office-reader-epub--source-timer-fire src)
            (should-not (timerp office-reader-epub--source-timer)))
          (with-current-buffer book
            (should (string-match-p "바뀐 문장\\." (buffer-string)))
            (should (buffer-modified-p))
            (orep-test--goto-text "바뀐")
            (let ((offset (office-reader-epub--source-offset (point))))
              (with-current-buffer src
                (goto-char (1+ offset))
                (should (looking-at "바뀐 문장")))))
          (with-current-buffer src
            (goto-char (point-min))
            (search-forward "<p>안녕")
            (backward-char 2)
            (let ((pos (office-reader-epub-source-to-preview)))
              (should (eq book (window-buffer (selected-window))))
              (with-current-buffer book
                (should (= pos (point)))
                (should (looking-at "안녕하세요")))))
          ;; Malformed source keeps the last good preview.
          (with-current-buffer src
            (goto-char (point-max))
            (insert "<p>")
            (should-not (office-reader-epub-source-apply))
            (should office-reader-epub--source-error)
            (delete-char -3)
            (should (office-reader-epub-source-apply)))
          ;; Edit in the preview.
          (office-reader-toggle-read-only)
          (should-not buffer-read-only)
          (orep-test--goto-text "안녕하세요")
          (insert "반갑습니다 & ")
          (with-current-buffer src
            (should (string-match-p "<p>반갑습니다 &amp; 안녕하세요\\." (buffer-string))))
          (should (string-match-p "반갑습니다 &amp; 안녕하세요"
                                  (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3)))
          (orep-test--goto-text "소절")
          (backward-char 1)
          (should-error (insert "z") :type 'text-read-only)
          (orep-test--goto-text "이것은")
          (delete-char 4)
          (with-current-buffer src
            (should (string-match-p "안녕하세요\\. 한국어 장입니다" (buffer-string))))
          (office-reader-epub-undo)
          (should (string-match-p "안녕하세요\\. 이것은 한국어" (buffer-string)))
          (with-current-buffer src
            (should (string-match-p "안녕하세요\\. 이것은 한국어" (buffer-string))))
          (office-reader-epub-redo)
          (should (string-match-p "안녕하세요\\. 한국어 장입니다" (buffer-string)))
          (office-reader-epub-undo)
          (save-buffer)
          (should-not (buffer-modified-p))
          (with-current-buffer src (should-not (buffer-modified-p)))))
      (orep-test--visiting file
        (let ((xhtml (office-reader-epub-dyn-chapter-xhtml office-reader--doc 3)))
          (should (string-match-p "<p>반갑습니다 &amp; 안녕하세요\\. 이것은 한국어 장입니다\\.</p>" xhtml))
          (should (string-match-p "바뀐 문장\\." xhtml)))
        (should (equal png (office-reader-epub-dyn-resource office-reader--doc "EPUB/media/file0.png" nil)))
        (should (string-match-p "Intro text\\."
                                (office-reader-epub-dyn-chapter-xhtml office-reader--doc 2)))))))

(ert-deftest orep-metadata-split-merge-and-validate ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orep-test--copy "epub2.epub")))
      (orep-test--visiting file
        (should-error (office-reader-epub-split-chapter) :type 'user-error)
        (office-reader-toggle-read-only)
        (office-reader-epub-edit-metadata "title" '("분할 시험"))
        (office-reader-epub-goto 2)
        (orep-test--goto-text "Section 1.1")
        (should (= 3 (office-reader-epub-split-chapter)))
        (should (= 5 (office-reader-page-count)))
        (should (= 3 office-reader-epub--chapter))
        (should (string-match-p "\\`Section 1.1" (buffer-substring (point-min) (point-max))))
        (should (equal 3 (nth 2 (cl-find "Section 1.1" (office-reader-epub--toc-flat)
                                         :key #'cadr :test #'equal))))
        (save-buffer))
      (orep-test--visiting file
        (should (= 5 (office-reader-page-count)))
        (should (equal '("분할 시험") (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))
        (office-reader-toggle-read-only)
        (office-reader-epub-goto 2)
        (should (= 2 (office-reader-epub-merge-chapter)))
        (should (= 4 (office-reader-page-count)))
        (should (string-match-p "Intro text\\.\\(.\\|\n\\)*Section 1\\.1" (buffer-string)))
        (should-not (cl-find 'error (office-reader-epub-validate) :key (lambda (f) (plist-get f :severity))))
        (save-buffer))
      (orep-test--visiting file
        (should (= 4 (office-reader-page-count)))
        (should (equal 2 (nth 2 (cl-find "Section 1.1" (office-reader-epub--toc-flat)
                                         :key #'cadr :test #'equal))))))))

(ert-deftest orep-validation-findings-visit-the-source ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (let ((book (current-buffer)))
        (office-reader-toggle-read-only)
        (office-reader-epub-remove-resource "EPUB/media/file0.png")
        (let ((findings (office-reader-epub-validate)))
          (should (cl-find 'error findings :key (lambda (f) (plist-get f :severity)))))
        (with-current-buffer office-reader-epub--findings
          (should (eq major-mode 'office-reader-epub-findings-mode))
          (should (string-match-p "EPUB/text/ch001.xhtml:18:" (buffer-string))))
        (let ((src (office-reader-epub-next-finding)))
          (with-current-buffer src
            (should office-reader-epub-source-mode)
            (should (= 18 (line-number-at-pos)))))
        (should (buffer-live-p book))))))

(ert-deftest orep-resources-add-rename ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orep-test--copy "epub3-ko.epub"))
          (css (make-temp-file "orep" nil ".css" "p { color: 빨강 }")))
      (unwind-protect
          (progn
            (orep-test--visiting file
              (office-reader-toggle-read-only)
              (office-reader-epub-add-resource css "EPUB/styles/extra.css")
              (office-reader-epub-rename-resource "EPUB/media/file0.png" "EPUB/images/pic.png")
              (should (string-match-p "\\.\\./images/pic\\.png"
                                      (office-reader-epub-dyn-chapter-xhtml office-reader--doc 2)))
              (save-buffer))
            (orep-test--visiting file
              (should (equal "p { color: 빨강 }"
                             (decode-coding-string
                              (office-reader-epub-dyn-resource office-reader--doc "EPUB/styles/extra.css" nil)
                              'utf-8)))))
        (delete-file css)))))

(ert-deftest orep-read-aloud-speaks-sentences-in-order ()
  (orep-test--require-module)
  (orep-test--with-places
    (let* ((log (make-temp-file "orep-say"))
           (script (make-temp-file "orep-say" nil ".sh"
                                   (format "#!/bin/sh\nprintf '%%s\\n' \"$1\" >> %s\n"
                                           (shell-quote-argument log)))))
      (set-file-modes script #o755)
      (unwind-protect
          (orep-test--visiting (orep-test--copy "epub3-ko.epub")
            (let ((office-reader-epub-speech-program script))
              (office-reader-epub-goto 3)
              (office-reader-epub-read-aloud-start)
              (let ((ov (plist-get office-reader-epub--reading :overlay)))
                (should (equal "제2장 한국어" (buffer-substring (overlay-start ov) (overlay-end ov)))))
              (with-timeout (10 (ert-fail "read-aloud did not finish"))
                (while office-reader-epub--reading
                  (accept-process-output nil 0.05))))
            (should (equal '("제2장 한국어" "안녕하세요." "이것은 한국어 장입니다." "소절 2.1" "더 많은 텍스트.")
                           (with-temp-buffer
                             (insert-file-contents log)
                             (split-string (buffer-string) "\n" t))))
            (let ((office-reader-epub-speech-program nil)
                  (exec-path nil))
              (should-error (office-reader-epub-read-aloud-start) :type 'user-error)))
        (delete-file log)
        (delete-file script)))))

(ert-deftest orep-fixed-layout-is-read-only-pages ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "fixed-layout.epub")
      (should office-reader-epub--fixed)
      (should (string-match-p "page 1" (buffer-string)))
      (office-reader-epub-next-page)
      (should (= 1 office-reader-epub--chapter))
      (office-reader-toggle-read-only)
      (should buffer-read-only))))

(provide 'office-reader-epub-test)
;;; office-reader-epub-test.el ends here
