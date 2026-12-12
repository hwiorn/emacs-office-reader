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

(provide 'office-reader-pdf-parity-test)
;;; office-reader-pdf-parity-test.el ends here
