;;; office-reader-epub-parity-test.el --- EPUB parity features  -*- lexical-binding: t; -*-

;; Undo of structural edits, per-book view settings, progress, margins,
;; two-page spread, reader highlights and notes.  Helpers come from
;; office-reader-epub-test.el.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)

(ert-deftest orepp-structural-edits-undo-and-redo-one-step-each ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub2.epub")
      (office-reader-toggle-read-only)
      (let ((pages (office-reader-page-count))
            (title (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))
        (office-reader-epub-edit-metadata "title" '("Undo me"))
        (office-reader-epub-goto 2)
        (orep-test--goto-text "Section 1.1")
        (office-reader-epub-split-chapter)
        (should (= (1+ pages) (office-reader-page-count)))
        (office-reader-epub-undo)
        (should (= pages (office-reader-page-count)))
        (should (equal '("Undo me")
                       (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))
        (office-reader-epub-redo)
        (should (= (1+ pages) (office-reader-page-count)))
        (should (string-match-p "\\`Section 1.1" (buffer-substring (point-min) (point-max))))
        (office-reader-epub-undo)
        (office-reader-epub-undo)
        (should (equal title (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))
        (should-error (office-reader-epub-undo) :type 'user-error)
        (office-reader-epub-redo)
        (should (equal '("Undo me")
                       (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))))))

(ert-deftest orepp-structural-edits-are-listed-in-the-undo-history ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub2.epub")
      (office-reader-toggle-read-only)
      (office-reader-epub-edit-metadata "title" '("Listed"))
      (let (offered)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt choices &rest _) (setq offered (mapcar #'car choices))
                     (car (car (last choices))))))
          (office-reader-epub-undo-history))
        (should (cl-some (lambda (c) (string-match-p "Edit metadata" c)) offered))
        (should-not (equal '("Listed")
                           (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))))))

(provide 'office-reader-epub-parity-test)
;;; office-reader-epub-parity-test.el ends here
