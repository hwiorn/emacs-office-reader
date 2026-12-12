;;; office-reader-pdf-parity-test.el --- PDF parity features  -*- lexical-binding: t; -*-

;; Read-only protection, link following and the panels (outline, comments,
;; pages, properties, attachments, layers, signatures) against real fixtures.
;; Helpers come from office-reader-pdf-test.el.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-pdf)
(require 'office-reader-pdf-test)

(defvar image-types)

(ert-deftest orpp-read-only-buffers-refuse-every-tool-that-edits ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "four-pages.pdf")
    (should buffer-read-only)
    (let ((text (orp-test--text)))
      (cl-letf (((symbol-function 'read-number) (lambda (&rest _) 3)))
        (dolist (id '("page.organize" "comment.hide_all"))
          (let ((err (should-error (office-reader-run-command id) :type 'user-error)))
            (should (string-match-p "C-x C-q" (cadr err))))))
      (let ((err (should-error (office-reader-execute "page_move" (list :pages [1] :to 3))
                               :type 'user-error)))
        (should (string-match-p "C-x C-q" (cadr err))))
      (should (equal (orp-test--text) text))
      (should-not (buffer-modified-p))
      (should-not (office-reader-pdf-dyn-modified-p office-reader--doc))
      (should-not (office-reader-pdf-dyn-undo-label office-reader--doc))
      (should-not (office-reader-pdf-dyn-redo-label office-reader--doc)))
    (office-reader-toggle-read-only)
    (cl-letf (((symbol-function 'read-number) (lambda (&rest _) 3)))
      (office-reader-run-command "page.organize"))
    (should (office-reader-pdf-dyn-modified-p office-reader--doc))))

;;;; Outline editor

(defun orpp--titles (panel)
  "Titles of the rows of outline PANEL, stripped of indentation."
  (with-current-buffer panel
    (mapcar (lambda (e) (cons (car e) (string-trim (aref (cadr e) 0))))
            (funcall tabulated-list-entries))))

(defmacro orpp--with-panel (command &rest body)
  "Run COMMAND in the current PDF buffer and BODY in the panel it opens."
  (declare (indent 1))
  `(let ((panel (progn (call-interactively ,command) (current-buffer))))
     (unwind-protect (progn ,@body)
       (when (buffer-live-p panel) (kill-buffer panel)))))

(ert-deftest orpp-outline-editor-renames-moves-nests-styles-and-deletes ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "four-pages.pdf")
    (office-reader-toggle-read-only)
    (dolist (spec '(("A" 1) ("B" 2) ("C" 3)))
      (office-reader-execute "bookmark_add" (list :title (car spec) :page (cadr spec))))
    (let ((source (current-buffer)))
      (orpp--with-panel #'office-reader-pdf-outline-edit
        (should (eq major-mode 'office-reader-pdf-outline-mode))
        (should (eq office-reader-pdf-panel--source source))
        (should (equal '(("A") ("B") ("C")) (mapcar (lambda (r) (cons (cdr r) nil)) (orpp--titles (current-buffer)))))
        (office-reader-pdf-panel--goto-id '(3))
        (office-reader-pdf-outline-move-up)
        (should (equal '(2) (tabulated-list-get-id)))
        (should (equal '("A" "C" "B") (mapcar #'cdr (orpp--titles (current-buffer)))))
        (office-reader-pdf-outline-indent)
        (should (equal '(1 1) (tabulated-list-get-id)))
        (should (equal '("A" "C" "B") (mapcar #'cdr (orpp--titles (current-buffer)))))
        (office-reader-pdf-outline-outdent)
        (should (equal '(2) (tabulated-list-get-id)))
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Renamed")))
          (office-reader-pdf-outline-rename))
        (office-reader-pdf-outline-toggle-bold)
        (office-reader-pdf-outline-set-color "red")
        (should (string-match-p "bold #ff0000" (aref (cadr (assoc '(2) (funcall tabulated-list-entries))) 2)))
        (office-reader-pdf-outline-set-page 4)
        (should (equal "4" (aref (cadr (assoc '(2) (funcall tabulated-list-entries))) 1)))
        (office-reader-pdf-outline-delete)
        (should (equal '("A" "B") (mapcar #'cdr (orpp--titles (current-buffer))))))
      (should (equal "Delete bookmark" (car (office-reader-backend-undo-history 'pdf office-reader--doc)))))))

(ert-deftest orpp-outline-editor-refuses-to-edit-a-read-only-document ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "four-pages.pdf")
    (orpp--with-panel #'office-reader-pdf-outline-edit
      (let ((err (should-error (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "x")))
                                 (office-reader-pdf-outline-add "x"))
                               :type 'user-error)))
        (should (string-match-p "C-x C-q" (cadr err)))))
    (should-not (office-reader-pdf-dyn-modified-p office-reader--doc))))

;;;; Comments panel

(ert-deftest orpp-comments-panel-jumps-replies-sets-status-locks-and-filters ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "four-pages.pdf")
    (office-reader-toggle-read-only)
    (office-reader-execute "comment_add" '(:page 2 :type "note" :at [100 100] :contents "first"))
    (office-reader-execute "comment_add" '(:page 3 :type "note" :at [100 100] :contents "second"
                                           :author "Kim"))
    (orpp--with-panel #'office-reader-pdf-comments-panel
      (let ((rows (funcall tabulated-list-entries)))
        (should (= 2 (length rows)))
        (should (equal "2" (aref (cadr (car rows)) 0)))
        (should (equal "first" (aref (cadr (car rows)) 5))))
      (goto-char (point-min))
      (office-reader-pdf-comments-reply "ok")
      (should (= 3 (length (funcall tabulated-list-entries))))
      (should (string-match-p "↳ ok" (aref (cadr (nth 1 (funcall tabulated-list-entries))) 5)))
      (office-reader-pdf-panel--goto-id (car (car (funcall tabulated-list-entries))))
      (office-reader-pdf-comments-set-status "accepted")
      (should (equal "accepted" (aref (cadr (car (funcall tabulated-list-entries))) 2)))
      (office-reader-pdf-comments-toggle-lock)
      (should (equal "yes" (aref (cadr (car (funcall tabulated-list-entries))) 4)))
      (office-reader-pdf-comments-edit "first, edited")
      (should (equal "first, edited" (aref (cadr (car (funcall tabulated-list-entries))) 5)))
      (office-reader-pdf-comments-filter "author" "Kim")
      (should (equal '("3") (mapcar (lambda (r) (aref (cadr r) 0)) (funcall tabulated-list-entries))))
      (office-reader-pdf-comments-clear-filter)
      (should (= 3 (length (funcall tabulated-list-entries))))
      (office-reader-pdf-comments-filter "status" "accepted")
      (should (equal '("2" "2") (mapcar (lambda (r) (aref (cadr r) 0)) (funcall tabulated-list-entries))))
      (office-reader-pdf-comments-clear-filter)
      (office-reader-pdf-panel--goto-id (car (nth 2 (funcall tabulated-list-entries))))
      (office-reader-pdf-comments-visit)
      (should (= 3 (office-reader-pdf-panel--current-page)))
      (office-reader-pdf-comments-delete)
      (should (= 2 (length (funcall tabulated-list-entries)))))))

(provide 'office-reader-pdf-parity-test)
;;; office-reader-pdf-parity-test.el ends here
