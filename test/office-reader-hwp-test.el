;;; office-reader-hwp-test.el --- HWP mode and module tests  -*- lexical-binding: t; -*-

;; Loads the built module (`make module-hwp' puts it in lisp/) and drives
;; the module directly and `office-reader-hwp-mode' through `find-file':
;; open, render, text, read-only toggle, Korean typing, undo/redo, table
;; edits, command dispatch, saving and reopening.  The tests skip when the
;; module is not built, unless OFFICE_READER_REQUIRE_MODULES lists "hwp" (CI).

(require 'ert)
(require 'cl-lib)
(require 'office-reader-hwp)

(defconst orh-test--fixtures
  (expand-file-name "fixtures/hwp/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orh-test--require-module ()
  "Load the HWP module, or skip unless OFFICE_READER_REQUIRE_MODULES lists hwp."
  (let ((ready (or (featurep 'office-reader-hwp-dyn) (office-reader-module-path 'hwp))))
    (if (member "hwp" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                    "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-hwp-dyn is not built")))
    (office-reader-require-module 'hwp)))

(defun orh-test--copy (name &optional new-name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "orh-test" t)))
    (copy-file (expand-file-name name orh-test--fixtures)
               (expand-file-name (or new-name name) dir))
    (expand-file-name (or new-name name) dir)))

(defmacro orh-test--visiting (file &rest body)
  "Visit FILE with `find-file' in a selected window, run BODY, kill the buffer."
  (declare (indent 1))
  `(let* ((large-file-warning-threshold nil) ; never wait at the large-file prompt
          (buf (find-file ,file)))
     (unwind-protect
         (with-current-buffer buf ,@body)
       (with-current-buffer buf (set-buffer-modified-p nil))
       (kill-buffer buf))))

(defun orh-test--text ()
  "Plain text of the current buffer's document."
  (office-reader-backend-text 'hwp office-reader--doc))

(ert-deftest orh-module-opens-renders-and-extracts-text ()
  (orh-test--require-module)
  (let ((doc (office-reader-hwp-dyn-open (expand-file-name "sample.hwpx" orh-test--fixtures) nil)))
    (should (> (office-reader-hwp-dyn-page-count doc) 0))
    (let ((page (office-reader-hwp-dyn-render-page doc 0 1.0 0 nil)))
      (should (eq (car page) 'png))
      (should-not (multibyte-string-p (cdr page)))
      (should (string-prefix-p "\211PNG\r\n\032\n" (cdr page)))
      (should (> (car (office-reader--png-size (cdr page))) 500)))
    (should (string-match-p "대한민국" (office-reader-hwp-dyn-text doc)))
    (should (cl-some (lambda (e) (string-match-p "제1장" (nth 1 e)))
                     (office-reader-hwp-dyn-outline doc)))
    (should (equal (car (car (office-reader-hwp-dyn-search doc "대한민국" nil 10))) 0))
    (should (member "format:bold" (office-reader-hwp-dyn-supported-commands)))))

(ert-deftest orh-module-errors-are-rust-errors ()
  (orh-test--require-module)
  (should-error (office-reader-hwp-dyn-open "/nonexistent/x.hwp" nil) :type 'rust-error)
  (let ((doc (office-reader-hwp-dyn-open (expand-file-name "sample.hwpx" orh-test--fixtures) nil)))
    (should-error (office-reader-hwp-dyn-render-page doc 99 1.0 0 nil) :type 'rust-error)
    (let ((err (should-error (office-reader-hwp-dyn-execute doc "view:toggle-grid" nil)
                             :type 'rust-error)))
      (should (string-match-p "view:toggle-grid" (error-message-string err))))))

(ert-deftest orh-find-file-opens-read-only-and-c-x-c-q-toggles-edit ()
  (orh-test--require-module)
  (orh-test--visiting (orh-test--copy "sample.hwpx")
    (should (eq major-mode 'office-reader-hwp-mode))
    (should buffer-read-only)
    (should (> (office-reader-page-count) 0))
    (should (string-match-p "\\[RO\\]" (office-reader--mode-line)))
    (should (eq (current-local-map) office-reader--view-map))
    (should (eq (key-binding (kbd "C-x C-q")) #'office-reader-toggle-read-only))
    (should (string-match-p "대한민국" (buffer-string)))
    (execute-kbd-macro (kbd "C-x C-q"))
    (should-not buffer-read-only)
    (should (string-match-p "\\[EDIT\\]" (office-reader--mode-line)))
    (should (eq (current-local-map) office-reader--edit-map))
    (should-not (eq (key-binding (kbd "SPC")) #'office-reader-page-next))
    (should (eq (key-binding (kbd "C-/")) 'office-reader-hwp/edit:undo))
    (execute-kbd-macro (kbd "C-x C-q"))
    (should buffer-read-only)
    (should (eq (current-local-map) office-reader--view-map))))

(ert-deftest orh-typing-korean-undo-redo-and-modified-flag ()
  (orh-test--require-module)
  (orh-test--visiting (orh-test--copy "blank2010.hwp")
    (office-reader-toggle-read-only)
    (should-not (buffer-modified-p))
    (office-reader-insert-text "한글")
    (let ((last-command-event ?a))
      (office-reader-self-insert 1))
    (should (string-match-p "한글a" (orh-test--text)))
    (should (buffer-modified-p))
    (should (equal (office-reader-backend-undo-history 'hwp office-reader--doc)
                   '("Typing '한글a'")))
    (execute-kbd-macro (kbd "C-/"))
    (should-not (string-match-p "한글" (orh-test--text)))
    (should-not (buffer-modified-p))
    (office-reader-redo)
    (should (string-match-p "한글a" (orh-test--text)))
    (should (buffer-modified-p))
    (should (eq (key-binding (kbd "C-x u")) #'office-reader-undo))
    (execute-kbd-macro (kbd "C-x u"))
    (should-not (string-match-p "한글" (orh-test--text)))))

(ert-deftest orh-edit-commands-need-edit-mode ()
  (orh-test--require-module)
  (orh-test--visiting (orh-test--copy "blank2010.hwp")
    (should-error (office-reader-insert-text "x") :type 'user-error)
    (let ((err (should-error (office-reader-run-command "format:bold") :type 'user-error)))
      (should (string-match-p "C-x C-q" (cadr err))))))

(ert-deftest orh-command-dispatch-engine-and-ui-ids ()
  (orh-test--require-module)
  (orh-test--visiting (orh-test--copy "blank2010.hwp")
    (office-reader-run-command "ui.toggle-read-only")
    (should-not buffer-read-only)
    (office-reader-insert-text "굵게 할 글")
    (office-reader-run-command "ui.select-line-start")
    (should-not (plist-get office-reader--edit-state :collapsed))
    (office-reader-run-command "format:bold")
    (should (equal (car (office-reader-backend-undo-history 'hwp office-reader--doc)) "Bold"))
    (office-reader-run-command "ui.cancel-selection")
    (should (plist-get office-reader--edit-state :collapsed))
    (let ((err (should-error (office-reader-run-command "view:toggle-grid") :type 'user-error)))
      (should (string-match-p "view:toggle-grid" (cadr err))))
    (office-reader-run-command "ui.toggle-read-only")
    (should buffer-read-only)
    (office-reader-run-command "ui.page-last")
    (should (= (office-reader-current-page) (1- (office-reader-page-count))))))

(ert-deftest orh-table-row-insert-is-undoable ()
  (orh-test--require-module)
  (orh-test--visiting (orh-test--copy "blank2010.hwp")
    (office-reader-toggle-read-only)
    (office-reader-insert-text "표")
    (office-reader-newline)
    (office-reader-execute "table:create" '(:rows 2 :columns 2))
    (should (plist-get (plist-get office-reader--edit-state :caret) :cellBounds))
    (office-reader-run-command "table:insert-row-below")
    (should (equal (plist-get (plist-get office-reader--edit-state :result) :rowCount) 3))
    (should (equal (car (office-reader-backend-undo-history 'hwp office-reader--doc))
                   "Insert Row Below"))
    (office-reader-undo)
    (should (equal (car (office-reader-backend-undo-history 'hwp office-reader--doc))
                   "Insert Table"))
    (office-reader-redo)
    (should (equal (car (office-reader-backend-undo-history 'hwp office-reader--doc))
                   "Insert Row Below"))))

(ert-deftest orh-save-buffer-writes-through-the-engine ()
  (orh-test--require-module)
  (let ((file (orh-test--copy "sample.hwpx"))
        (make-backup-files nil))
    (orh-test--visiting file
      (office-reader-toggle-read-only)
      (office-reader-insert-text "저장확인")
      (should (buffer-modified-p))
      (execute-kbd-macro (kbd "C-x C-s"))
      (should-not (buffer-modified-p))
      (should (verify-visited-file-modtime)))
    (orh-test--visiting file
      (should (string-match-p "저장확인" (orh-test--text))))))

(ert-deftest orh-save-as-hwpx-and-reopen ()
  (orh-test--require-module)
  (let* ((file (orh-test--copy "blank2010.hwp"))
         (target (expand-file-name "converted.hwpx" (file-name-directory file))))
    (orh-test--visiting file
      (office-reader-toggle-read-only)
      (office-reader-insert-text "변환된 문서")
      (office-reader-write-file target)
      (should (equal buffer-file-name target))
      (should-not (buffer-modified-p))
      (should (eq major-mode 'office-reader-hwp-mode)))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally target)
      (should (string-prefix-p "PK" (buffer-string))))
    (orh-test--visiting target
      (should (string-match-p "변환된 문서" (orh-test--text)))
      (should buffer-read-only))))

;; Saving keeps the file's permissions (a private 0600 document stays private).
(ert-deftest orh-save-keeps-file-permissions ()
  (orh-test--require-module)
  (let ((file (orh-test--copy "sample.hwpx"))
        (make-backup-files nil))
    (set-file-modes file #o600)
    (orh-test--visiting file
      (office-reader-save))
    (should (= (file-modes file) #o600))))

;; A mount that refuses chmod must not turn a successful save into a failure.
(ert-deftest orh-save-survives-a-refused-chmod ()
  (orh-test--require-module)
  (let ((file (orh-test--copy "sample.hwpx"))
        (make-backup-files nil))
    (orh-test--visiting file
      (office-reader-toggle-read-only)
      (office-reader-insert-text "권한")
      (cl-letf (((symbol-function 'set-file-modes)
                 (lambda (&rest _) (signal 'file-error '("Doing chmod" "Operation not permitted")))))
        (save-buffer))
      (should-not (buffer-modified-p)))
    (orh-test--visiting file
      (should (string-match-p "권한" (orh-test--text))))))

;; In a folder that does not allow new files the save says so plainly.
(ert-deftest orh-save-in-a-read-only-folder-names-the-folder ()
  (orh-test--require-module)
  (let* ((file (orh-test--copy "sample.hwpx"))
         (dir (file-name-directory file))
         (make-backup-files nil))
    (orh-test--visiting file
      (office-reader-toggle-read-only)
      (office-reader-insert-text "x")
      (set-file-modes dir #o555)
      (unwind-protect
          (let ((err (should-error (save-buffer) :type 'user-error)))
            (should (string-match-p (regexp-quote (abbreviate-file-name dir)) (cadr err))))
        (set-file-modes dir #o755)))))

;;; office-reader-hwp-test.el ends here
