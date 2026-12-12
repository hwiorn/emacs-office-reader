;;; office-reader-word-markup-test.el --- Word comment balloons and tooltips  -*- lexical-binding: t; -*-

;; Balloons for comments in the margin, tooltips over tracked changes and
;; hyperlinks: what the page decorations hold and what the page image shows.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-word-util)

(defvar image-types)

(ert-deftest orwm-comment-balloon-sits-in-the-margin-and-joins-its-text ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (orwp-test--select "Summarise" 0 9)
    (office-reader-execute "review.newComment" '(:text "check this wording please"))
    (office-reader-execute "review.reply" '(:id 0 :text "done"))
    (let* ((decos (office-reader--page-decorations 0))
           (balloon (cl-find-if (lambda (d) (plist-get d :label)) decos))
           (width (car (office-reader-word-dyn-page-size office-reader--doc 0)))
           (b (plist-get balloon :bounds)))
      (should balloon)
      (should (> (plist-get b :x) (- width 80)))
      (should (<= (+ (plist-get b :x) (plist-get b :width)) width))
      (should (string-match-p "check this" (plist-get balloon :label)))
      (should (string-match-p "WU" (plist-get balloon :label)))
      (should (string-match-p "\n  WordCraft User: done" (plist-get balloon :note)))
      (should (consp (plist-get balloon :leader)))
      (should (string-match-p "<text[^>]*>WU check this"
                              (office-reader-edit-svg '(png . "x") 700 900 1.0 0 nil nil nil nil decos))))))

(ert-deftest orwm-balloons-avoid-each-other ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (dolist (n '(0 1 2))
      (orwp-test--select "Summarise" n (1+ n))
      (office-reader-execute "review.newComment" (list :text (format "note %d" n))))
    (let* ((ys (mapcar (lambda (d) (plist-get (plist-get d :bounds) :y))
                       (cl-remove-if-not (lambda (d) (plist-get d :label))
                                         (office-reader--page-decorations 0)))))
      (should (= 3 (length ys)))
      (should (cl-every (lambda (a b) (>= (- b a) 13.0)) ys (cdr ys))))))

(ert-deftest orwm-change-and-link-tooltips ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (orwp-test--select "Summarise" 0 4)
    (office-reader-execute "insert.link" '(:url "https://example.org/x"))
    (office-reader-execute "review.trackChanges" '(:value t))
    (orwp-test--select "Background" 0 0)
    (execute-kbd-macro "NEWWORD ")
    (let* ((hovers (cl-remove-if-not (lambda (d) (plist-get d :hover))
                                     (office-reader--page-decorations 0)))
           (notes (mapcar (lambda (d) (plist-get d :note)) hovers)))
      (should (cl-some (lambda (n) (string-match-p "\\`https://example.org/x" n)) notes))
      ;; The engine dates each revision to the second, so typing that crosses a
      ;; second is two adjacent insertions; together they hold the typed text.
      (let ((inserted (cl-loop for n in notes
                               when (string-match "\\`Inserted by WordCraft User, [0-9-]+ [0-9:]+\n\\(.*\\)" n)
                               concat (match-string 1 n))))
        (should (string-search "NEWWORD" inserted)))
      (let ((map (office-reader--decoration-map hovers 1.0 1)))
        (should (= (length hovers) (length map)))))))

(ert-deftest orwm-decorations-follow-the-document ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (should-not (cl-find-if (lambda (d) (plist-get d :label)) (office-reader--page-decorations 0)))
    (orwp-test--select "Summarise" 0 4)
    (office-reader-execute "review.newComment" '(:text "late"))
    (should (cl-find-if (lambda (d) (plist-get d :label)) (office-reader--page-decorations 0)))
    (let ((office-reader-word-balloons nil))
      (setq office-reader-word-markup--cache nil)
      (should-not (cl-find-if (lambda (d) (plist-get d :label)) (office-reader--page-decorations 0))))))

;;; office-reader-word-markup-test.el ends here
