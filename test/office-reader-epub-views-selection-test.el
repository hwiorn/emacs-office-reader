;;; office-reader-epub-views-selection-test.el --- EPUB selection actions  -*- lexical-binding: t; -*-

;; Copy, copy with citation, search for and print the selected text.
;; Helpers come from office-reader-epub-test.el,
;; office-reader-epub-viewing-test.el and
;; office-reader-epub-views-location-test.el.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)
(require 'office-reader-epub-viewing-test)
(require 'office-reader-epub-views-location-test)

(ert-deftest orepv-copy-puts-the-plain-selected-text-on-the-kill-ring ()
  (orep-test--require-module)
  (orepv--with-long-book
    (let ((kill-ring nil))
      (orepp--select "Paragraph 3 of chapter 1" "Paragraph 3 of chapter 1")
      (office-reader-epub-copy)
      (should (equal "Paragraph 3 of chapter 1" (car kill-ring)))
      (should-not (get-text-property 0 'office-reader-epub-node (car kill-ring)))
      (should-not (use-region-p)))))

(ert-deftest orepv-copy-with-citation-names-author-book-chapter-and-location ()
  (orep-test--require-module)
  (orepv--with-long-book
    (office-reader-epub-goto 1)
    (let ((kill-ring nil))
      (orepp--select "Paragraph 3 of chapter 2" "Paragraph 3 of chapter 2")
      (office-reader-epub-copy-citation)
      (should (string-match "\\`“Paragraph 3 of chapter 2”\n— Ada Writer, Long Book, Second chapter, location \\([0-9]+\\)\\'"
                              (car kill-ring)))
      (should (> (string-to-number (match-string 1 (car kill-ring))) 1)))))

(ert-deftest orepv-selection-actions-need-a-selection ()
  (orep-test--require-module)
  (orepv--with-long-book
    (deactivate-mark)
    (dolist (command '(office-reader-epub-copy office-reader-epub-copy-citation
                       office-reader-epub-search-selection))
      (should-error (funcall command) :type 'user-error))))

(ert-deftest orepv-search-selection-searches-the-whole-book ()
  (orep-test--require-module)
  (orepv--with-long-book
    (orepp--select "Paragraph 4 of chapter" "Paragraph 4 of chapter")
    (office-reader-epub-search-selection)
    (should (= 3 (length (plist-get office-reader-epub--search :results))))))

(ert-deftest orepv-print-selection-sends-only-the-selected-text-in-the-copies-asked ()
  (orep-test--require-module)
  (orepv--with-long-book
    (let (sent switches)
      (cl-letf (((symbol-function 'lpr-region)
                 (lambda (start end) (setq sent (buffer-substring-no-properties start end)
                                           switches lpr-switches))))
        (orepp--select "Paragraph 4 of chapter 1" "Paragraph 4 of chapter 1")
        (let ((lpr-command "lp") (lpr-switches nil))
          (office-reader-epub-print-selection 3)))
      (should (equal "Paragraph 4 of chapter 1\n" sent))
      (should (equal '("-n" "3") switches)))))

(provide 'office-reader-epub-views-selection-test)
;;; office-reader-epub-views-selection-test.el ends here
