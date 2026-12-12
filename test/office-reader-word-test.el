;;; office-reader-word-test.el --- Word (DOCX) mode tests  -*- lexical-binding: t; -*-

;; Drives `office-reader-word-mode' through `find-file' with the module built
;; by `make module-word': read-only image view, text view, outline, search
;; highlights, caret placement by mouse, typing on the page with Office undo
;; steps, layout caret motion, engine commands, changed-page re-rendering, the
;; context menu, saving and reopening, and read-only .doc files.  Module-backed
;; tests skip when the module is not built, unless OFFICE_READER_REQUIRE_MODULES
;; lists "word" (CI).

(require 'ert)
(require 'cl-lib)
(require 'office-reader-word)

(defvar image-types)

(defconst orw-test--fixtures
  (expand-file-name "fixtures/word/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orw-test--require-module ()
  "Load the word module, or skip unless OFFICE_READER_REQUIRE_MODULES lists word."
  (let ((ready (or (featurep 'office-reader-word-dyn) (office-reader-module-path 'word))))
    (if (member "word" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                     "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-word-dyn is not built")))
    (office-reader-require-module 'word)))

(defun orw-test--copy (name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "orw-test" t)))
    (copy-file (expand-file-name name orw-test--fixtures) (expand-file-name name dir))
    (expand-file-name name dir)))

(defmacro orw-test--visiting (file &rest body)
  "Visit FILE with `find-file' as on a graphic display, run BODY, kill the buffer.
Batch Emacs has no image display, so the image-capability checks answer yes;
the page images themselves come from the engine."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
             ((symbol-function 'image-type-available-p)
              (lambda (type) (memq type '(png svg))))
             ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
     (let* ((image-types (append '(png svg) (bound-and-true-p image-types)))
            ;; A size regression fails an assertion instead of waiting at the
            ;; "File is large, really open?" prompt forever.
            (large-file-warning-threshold nil)
            (buf (find-file ,file)))
       (unwind-protect
           (with-current-buffer buf
             ;; What redisplay runs when the buffer appears in the window.
             (run-hook-with-args 'window-buffer-change-functions (selected-window))
             ,@body)
         (with-current-buffer buf (set-buffer-modified-p nil))
         (kill-buffer buf)))))

(defun orw-test--display ()
  "The image shown for the selected window's page."
  (overlay-get (window-parameter (selected-window) 'office-reader-overlay) 'display))

(defun orw-test--text ()
  "Plain text of the current buffer's document."
  (office-reader-backend-text 'word office-reader--doc))

(defun orw-test--posn (x y)
  "A mouse position on the page image at page point X Y."
  (let ((scale (office-reader-current-scale)))
    (list (selected-window) 1 (cons 0 0) 0 nil 1 (cons 0 0)
          (orw-test--display)
          (cons (round (* x scale)) (round (* y scale)))
          (cons 100 100))))

(defun orw-test--click (x y)
  "Click the page at point X Y with the edit-mode mouse binding."
  (let ((posn (orw-test--posn x y)))
    (setq unread-command-events (list (list 'mouse-1 posn)))
    (let ((last-input-event (list 'down-mouse-1 posn)))
      (call-interactively (key-binding [down-mouse-1]) nil (vector last-input-event)))))

(defun orw-test--caret-at (prefix char)
  "Page point (PAGE X Y) inside the line of the paragraph starting with PREFIX at CHAR."
  (let* ((lines (split-string (office-reader-word-dyn-text office-reader--doc) "\n"))
         (pos (vector nil (vector (cl-position-if (lambda (l) (string-prefix-p prefix l)) lines))
                      char))
         (rect (office-reader-word-dyn-caret-rect office-reader--doc pos)))
    (list (nth 0 rect) (+ (nth 1 rect) 0.5) (+ (nth 2 rect) (/ (nth 4 rect) 2.0)))))

(defun orw-test--click-at (prefix char)
  "Show the page of paragraph PREFIX and click before its CHAR-th character."
  (pcase-let ((`(,page ,x ,y) (orw-test--caret-at prefix char)))
    (office-reader-goto-page (1+ page))
    (orw-test--click x y)))

(defun orw-test--renders ()
  "Start recording the pages the engine renders.
Return a function that stops recording and returns them in order."
  (let ((calls nil))
    (advice-add 'office-reader-word-dyn-render-page-view :before
                (lambda (_doc page &rest _) (push page calls))
                '((name . orw-test--count)))
    (lambda () (prog1 (reverse calls)
                 (advice-remove 'office-reader-word-dyn-render-page-view 'orw-test--count)))))

(ert-deftest orw-every-word-ui-id-resolves-to-a-defined-command ()
  (let* ((ids (cl-loop for row in (office-reader-command-map-rows 'word)
                       for id = (plist-get row :id)
                       when (and (string-prefix-p "ui." id) (not (plist-get row :hidden)))
                       collect id))
         (missing (cl-remove-if (lambda (id) (office-reader-commands-ui-command 'word id)) ids)))
    (should (> (length ids) 20))
    (should-not missing)))

(ert-deftest orw-docx-and-doc-files-open-in-the-word-mode ()
  (dolist (name '("a.docx" "B.DOCX" "c.doc"))
    (should (eq (assoc-default name auto-mode-alist #'string-match-p) 'office-reader-word-mode)))
  (should (eq (plist-get (alist-get 'word office-reader-formats) :mode) 'office-reader-word-mode)))

(ert-deftest orw-find-file-shows-the-page-image-text-view-and-outline ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (should (eq major-mode 'office-reader-word-mode))
    (should buffer-read-only)
    (should (>= (office-reader-page-count) 3))
    (let ((image (orw-test--display)))
      (should (eq (plist-get (cdr image) :type) 'png))
      (should (string-prefix-p "\211PNG\r\n\032\n" (plist-get (cdr image) :data))))
    (execute-kbd-macro (kbd "n"))
    (should (= (office-reader-current-page) 1))
    (execute-kbd-macro (kbd "p"))
    (should (= (office-reader-current-page) 0))
    (execute-kbd-macro (kbd "C-c C-t"))
    (should (eq office-reader--view-mode 'text))
    (should (string-match-p "한국어 문단입니다" (buffer-string)))
    (should (string-match-p "A1 cell" (buffer-string)))
    (execute-kbd-macro (kbd "C-c C-t"))
    (should (eq office-reader--view-mode 'image))
    (let ((buf (office-reader-outline)))
      (unwind-protect
          (should (string-match-p "\\*\\* First finding" (with-current-buffer buf (buffer-string))))
        (kill-buffer buf)))))

(ert-deftest orw-search-highlights-matches-in-view-mode ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "A1 cell")))
      (office-reader-run-command "edit.find"))
    (should (= 1 (length office-reader-search--hits)))
    (should (= (car (car office-reader-search--hits)) (office-reader-current-page)))
    (should (string-match-p "<g class=\"highlight\"><rect"
                            (plist-get (cdr (orw-test--display)) :data)))))

(ert-deftest orw-click-type-korean-undo-steps-and-changed-pages ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (execute-kbd-macro (kbd "C-x C-q"))
    (should-not buffer-read-only)
    (office-reader-goto-page 2)
    (orw-test--click-at "한국어" 0)
    (should (equal (car (office-reader-word-dyn-selection office-reader--doc))
                   (vector nil (vector 11) 0)))
    (let ((pages (orw-test--renders))
          ;; A slow machine must not split the steps by pausing between keys.
          (office-reader-word-typing-pause 600))
      (execute-kbd-macro "한글 ")
      (execute-kbd-macro "입력")
      (office-reader-goto-page 2)
      (office-reader-goto-page 1)
      ;; Only the edited page is drawn again; page 2 comes from the cache.
      (should-not (memq 1 (funcall pages))))
    (should (string-match-p "한글 입력한국어" (orw-test--text)))
    (should (buffer-modified-p))
    (should (equal (office-reader-backend-undo-history 'word office-reader--doc)
                   '("Typing" "Typing")))
    (should (string-match-p "class=\"caret\"" (plist-get (cdr (orw-test--display)) :data)))
    (execute-kbd-macro (kbd "C-/"))
    (should (string-match-p "한글 한국어" (orw-test--text)))
    (execute-kbd-macro (kbd "C-/"))
    (should-not (string-match-p "한글" (orw-test--text)))
    (should-not (buffer-modified-p))
    (execute-kbd-macro (kbd "C-?"))
    (should (string-match-p "한글 한국어" (orw-test--text)))))

(ert-deftest orw-a-typing-pause-starts-a-new-undo-step ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (orw-test--click-at "한국어" 0)
    (execute-kbd-macro "가")
    (let ((office-reader-word-typing-pause 0))
      (execute-kbd-macro "나"))
    (should (equal (office-reader-backend-undo-history 'word office-reader--doc)
                   '("Typing" "Typing")))
    (execute-kbd-macro (kbd "C-/"))
    (should (string-match-p "가한국어" (orw-test--text)))))

(ert-deftest orw-caret-motion-follows-the-engine-layout ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (orw-test--click-at "한국어" 3)
    (execute-kbd-macro (kbd "C-f"))
    (should (equal (cdr (office-reader-word-dyn-selection office-reader--doc))
                   (vector nil (vector 11) 4)))
    (execute-kbd-macro (kbd "C-a"))
    (should (equal (cdr (office-reader-word-dyn-selection office-reader--doc))
                   (vector nil (vector 11) 0)))
    (execute-kbd-macro (kbd "S-<right>"))
    (should-not (plist-get office-reader--edit-state :collapsed))
    (should office-reader--selection-rects)
    (execute-kbd-macro (kbd "C-n"))
    (should (plist-get office-reader--edit-state :collapsed))
    (should-not (equal (aref (cdr (office-reader-word-dyn-selection office-reader--doc)) 1)
                       (vector 11)))))

(ert-deftest orw-engine-commands-bold-kill-line-and-history ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (orw-test--click-at "한국어" 0)
    (execute-kbd-macro (kbd "M-@"))
    (should-not (plist-get office-reader--edit-state :collapsed))
    (office-reader-run-command "format.bold")
    (should (equal (car (office-reader-backend-undo-history 'word office-reader--doc)) "Bold"))
    (orw-test--click-at "한국어" 0)
    (execute-kbd-macro (kbd "C-k"))
    (should (string-prefix-p "한국어 문단입니다" (current-kill 0)))
    (should-not (string-match-p "한국어 문단입니다" (orw-test--text)))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt choices &rest _) (car (nth 1 choices)))))
      (office-reader-undo-history))
    (should (string-match-p "한국어 문단입니다" (orw-test--text)))
    (should-not (equal (car (office-reader-backend-undo-history 'word office-reader--doc)) "Bold"))))

(ert-deftest orw-context-menu-follows-the-object-under-the-mouse ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (office-reader-word-dyn-set-selection office-reader--doc [nil [3] 0] [nil [3] 0])
    (office-reader-execute "insert.link" '(:url "https://example.com/" :text "EX"))
    (pcase-let ((`(,page ,x ,y) (orw-test--caret-at "EXSummarise" 1)))
      (office-reader-goto-page (1+ page))
      (let ((ids (mapcar (lambda (e) (plist-get e :id))
                         (office-reader-word-context-entries
                          (office-reader-word-context-targets page x y)))))
        (should (member "ui.follow-link" ids))
        (should (member "edit.copy" ids)))
      (let (url)
        (cl-letf (((symbol-function 'browse-url) (lambda (u &rest _) (setq url u))))
          (office-reader-run-command "ui.follow-link"))
        (should (equal url "https://example.com/"))))
    (office-reader-execute "edit.find" '(:text "A1 cell"))
    (let* ((rect (car (office-reader-backend-selection-rects 'word office-reader--doc)))
           (b (plist-get rect :bounds))
           (targets (office-reader-word-context-targets (plist-get rect :page)
                                                        (+ (plist-get b :x) 2)
                                                        (+ (plist-get b :y) 2))))
      (should (memq 'table-cell targets))
      (let (shown)
        (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
          (office-reader-goto-page (1+ (plist-get rect :page)))
          (office-reader-word-context-menu
           (list 'down-mouse-3 (orw-test--posn (+ (plist-get b :x) 2) (+ (plist-get b :y) 2)))))
        (should (string-match-p "아래에 행 삽입" (format "%S" shown)))))))

(ert-deftest orw-header-edit-and-note-navigation ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (office-reader-run-command "ui.edit-header-footer")
    (should (aref (cdr (office-reader-word-dyn-selection office-reader--doc)) 0))
    (office-reader-insert-text "머리글")
    (office-reader-execute "insert.closeHeader")
    (should-not (aref (cdr (office-reader-word-dyn-selection office-reader--doc)) 0))
    (orw-test--click-at "Summarise" 4)
    (office-reader-execute "references.footnote" '(:text "각주"))
    (should (aref (cdr (office-reader-word-dyn-selection office-reader--doc)) 0))
    (office-reader-run-command "ui.go-to-note")
    (should-not (aref (cdr (office-reader-word-dyn-selection office-reader--doc)) 0))))

(ert-deftest orw-save-and-reopen-keeps-the-edit ()
  (orw-test--require-module)
  (let ((file (orw-test--copy "sample.docx"))
        (make-backup-files nil))
    (orw-test--visiting file
      (office-reader-toggle-read-only)
      (orw-test--click-at "Summarise" 0)
      (execute-kbd-macro "저장확인 ")
      (execute-kbd-macro (kbd "C-x C-s"))
      (should-not (buffer-modified-p))
      (should (verify-visited-file-modtime)))
    (orw-test--visiting file
      (should (string-match-p "저장확인 Summarise" (orw-test--text)))
      (should buffer-read-only))))

(ert-deftest orw-doc-files-open-read-only-and-save-as-docx ()
  (orw-test--require-module)
  (let* ((file (orw-test--copy "sample.doc"))
         (target (expand-file-name "converted.docx" (file-name-directory file))))
    (orw-test--visiting file
      (should (eq major-mode 'office-reader-word-mode))
      (should (string-match-p "Summarise" (orw-test--text)))
      (office-reader-toggle-read-only)
      (should buffer-read-only)
      (office-reader-write-file target)
      (should (equal buffer-file-name target)))
    (orw-test--visiting target
      (should (string-match-p "Summarise" (orw-test--text)))
      (office-reader-toggle-read-only)
      (should-not buffer-read-only))))

;; A save the engine refuses (DOC is import-only) must leave the original
;; file untouched even with rename-style backups: nothing is written over it.
(ert-deftest orw-failed-save-keeps-the-original-file ()
  (orw-test--require-module)
  (let* ((file (orw-test--copy "sample.doc"))
         (bytes (with-temp-buffer (set-buffer-multibyte nil)
                                  (insert-file-contents-literally file) (buffer-string)))
         (make-backup-files t)
         (backup-by-copying nil)
         ;; The default predicate skips files under the temp directory.
         (backup-enable-predicate #'always))
    (orw-test--visiting file
      (should-error (office-reader-save))
      (should (file-exists-p file))
      (should (equal bytes (with-temp-buffer (set-buffer-multibyte nil)
                                             (insert-file-contents-literally file)
                                             (buffer-string))))
      (should-not (directory-files (file-name-directory file) nil "\\`\\.office-reader-safety")))))

;; Saving through a symbolic link writes the link's target and keeps the link.
(ert-deftest orw-save-through-a-symlink-keeps-the-link ()
  (orw-test--require-module)
  (let* ((real (orw-test--copy "sample.docx"))
         (link (expand-file-name "link.docx" (make-temp-file "orw-link" t))))
    (make-symbolic-link real link)
    (let ((find-file-visit-truename nil))
      (orw-test--visiting link
        (office-reader-toggle-read-only)
        (office-reader-insert-text "링크저장")
        (save-buffer)))
    (should (file-symlink-p link))
    (orw-test--visiting real
      (should (string-match-p "링크저장" (office-reader-backend-text office-reader-format
                                                                  office-reader--doc))))))

;;; office-reader-word-test.el ends here

(ert-deftest orw-input-method-composes-on-the-page ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (orw-test--click-at "Summarise" 0)
    (let ((drawn nil)
          (placeholder (buffer-string)))
      (activate-input-method "korean-hangul")
      (unwind-protect
          (cl-letf* ((orig (symbol-function 'office-reader--set-preedit))
                     ((symbol-function 'office-reader--set-preedit)
                      (lambda (text &optional cursor)
                        (push text drawn)
                        (funcall orig text cursor))))
            (execute-kbd-macro "gks ")
            (should (member "한" drawn))
            (should (member "하" drawn))
            (should-not office-reader--preedit)
            (should (equal (buffer-string) placeholder))
            (should (string-match-p "한 Summarise" (orw-test--text))))
        (deactivate-input-method)))))

(ert-deftest orw-preedit-is-measured-by-the-engine ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (orw-test--click-at "Summarise" 0)
    (let ((narrow (office-reader-backend-preedit-layout 'word office-reader--doc "ii"))
          (wide (office-reader-backend-preedit-layout 'word office-reader--doc "WW")))
      (should (= 3 (length (plist-get narrow :advances))))
      (should (> (aref (plist-get wide :advances) 2)
                 (* 1.5 (aref (plist-get narrow :advances) 2))))
      (should (stringp (plist-get narrow :family)))
      (should-not (office-reader-backend-preedit-layout 'word office-reader--doc "")))
    (setq office-reader--preedit "한")
    (office-reader--display-image)
    (should (string-match-p "textLength=" (plist-get (cdr (orw-test--display)) :data)))))

(ert-deftest orw-quail-translation-types-its-events-after-composing ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (orw-test--click-at "Summarise" 0)
    (let ((drawn nil))
      (activate-input-method "latin-postfix")
      (unwind-protect
          (cl-letf* ((orig (symbol-function 'office-reader--set-preedit))
                     ((symbol-function 'office-reader--set-preedit)
                      (lambda (text &optional cursor)
                        (push text drawn)
                        (funcall orig text cursor))))
            (execute-kbd-macro "e' ")
            (should (member "e" drawn))
            (should (member "é" drawn))
            (should (string-match-p "é Summarise" (orw-test--text))))
        (deactivate-input-method)))))

(defun orw-test--edit-binding (key)
  "The command KEY runs in the Word edit keymap built with the Windows Office keys."
  (let* ((office-reader-cua-keys t)
         (table (office-reader-commands-build 'word)))
    (keymap-lookup (plist-get table :edit) key)))

(ert-deftest orw-office-keys-cover-the-engine-shortcuts ()
  (dolist (case '(("M-<f7>" . "review.spelling") ("<f7>" . "review.spelling")
                  ("M-s-l" . "review.spelling") ("s-h" . "edit.findReplace")
                  ("M-<backspace>" . "text.deleteWordBack")
                  ("M-<delete>" . "text.deleteWordForward")))
    (let ((cmd (orw-test--edit-binding (car case))))
      (should (commandp cmd))
      (should (string-match-p (regexp-quote (cdr case)) (format "%S" (symbol-function cmd)))))))

(ert-deftest orw-decorations-draw-labels-leaders-and-hover-only-regions ()
  (let ((svg (office-reader--decoration-svg
              '((:bounds (:x 100.0 :y 50.0 :width 60.0 :height 14.0) :color "#ffd54f"
                 :marker t :label "AB first words" :leader (20.0 . 60.0)
                 :note "AB: first words")
                (:bounds (:x 10.0 :y 10.0 :width 30.0 :height 8.0) :hover t :note "Inserted"))
              2.0)))
    (should (string-match-p ">AB first words</text>" svg))
    (should (string-match-p "<line [^>]*x1=\"200.0\"[^>]*y1=\"114.0\"[^>]*x2=\"40.0\"[^>]*y2=\"120.0\"" svg))
    (should (= 1 (with-temp-buffer (insert svg) (how-many "<rect" (point-min)))))
    (should-not (string-match-p "<circle" svg)))
  (let ((map (office-reader--decoration-map
              '((:bounds (:x 1.0 :y 1.0 :width 2.0 :height 2.0) :hover t :note "tip"))
              1.0 1)))
    (should (equal (nth 2 (car map)) '(help-echo "tip" pointer hand)))))
(ert-deftest orw-sidecar-annotations-highlight-the-selection-and-draw-on-the-page ()
  (orw-test--require-module)
  (let ((file (orw-test--copy "sample.docx"))
        (office-reader-annotation-directory (make-temp-file "orw-annot" t)))
    (orw-test--visiting file
      (office-reader-toggle-read-only)
      (orw-test--click-at "Summarise" 0)
      (office-reader-word-dyn-set-selection
       office-reader--doc (vector nil (vector 3) 0) (vector nil (vector 3) 9))
      (office-reader--apply-result (office-reader-word--state office-reader--doc))
      (office-reader-annotate-highlight "yellow")
      (let* ((records (office-reader-annotation-records))
             (record (car records)))
        (should (= 1 (length records)))
        (should (equal (plist-get record :quote) "Summarise"))
        (should (cl-find-if (lambda (d) (equal (plist-get d :id) (plist-get record :id)))
                            (office-reader--page-decorations 0)))))))

(provide 'office-reader-word-test)
