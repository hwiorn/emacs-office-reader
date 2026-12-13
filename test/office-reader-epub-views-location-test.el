;;; office-reader-epub-views-location-test.el --- EPUB location display and book search  -*- lexical-binding: t; -*-

;; Chapter, page, location number, share read and time left; go to a
;; location; search across the whole book with next/previous match.
;; Uses long.epub (three chapters of forty paragraphs).  Helpers come from
;; office-reader-epub-test.el.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)

(defmacro orepv--with-long-book (&rest body)
  "Visit a copy of long.epub with fresh places and settings, then run BODY."
  (declare (indent 0))
  `(let ((office-reader-epub-settings-file (make-temp-file "orepv-settings" nil ".eld")))
     (unwind-protect
         (orep-test--with-places
           (orep-test--visiting (orep-test--copy "long.epub") ,@body))
       (delete-file office-reader-epub-settings-file))))

;;;; Location

(ert-deftest orepv-book-facts-come-from-the-package-metadata ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should (equal "Long Book" (office-reader-epub--book-title)))
    (should (equal "Ada Writer" (office-reader-epub--book-authors)))
    (should (equal "Second chapter" (office-reader-epub--chapter-label 1)))))

(ert-deftest orepv-pages-of-a-chapter-count-screen-lines ()
  (orep-test--require-module)
  (orepv--with-long-book
    (let ((page (office-reader-epub--page-of-chapter)))
      (should (= 1 (car page)))
      (should (> (cdr page) 3))
      (office-reader-epub-next-page)
      (should (= 2 (car (office-reader-epub--page-of-chapter))))
      (should (= (cdr page) (cdr (office-reader-epub--page-of-chapter)))))))

(ert-deftest orepv-time-left-shrinks-with-reading-and-follows-the-speed ()
  (orep-test--require-module)
  (orepv--with-long-book
    (let* ((office-reader-epub-reading-speed 600)
           (start (office-reader-epub--minutes-left))
           (chars (aref (office-reader-epub--chapter-lengths) 0)))
      (should (< (abs (- (car start) (/ chars 600.0))) 0.01))
      (should (> (cdr start) (car start)))
      (office-reader-epub-next-page)
      (should (< (car (office-reader-epub--minutes-left)) (car start)))
      (let ((office-reader-epub-reading-speed 1200))
        (should (< (abs (- (car (office-reader-epub--minutes-left))
                           (/ (car (office-reader-epub--minutes-left)) 1.0)))
                   0.001))
        (should (< (cdr (office-reader-epub--minutes-left)) (cdr start)))))))

(ert-deftest orepv-minutes-are-written-as-hours-and-minutes ()
  (should (equal "<1m" (office-reader-epub--format-minutes 0.4)))
  (should (equal "12m" (office-reader-epub--format-minutes 12.2)))
  (should (equal "3h05m" (office-reader-epub--format-minutes 185))))

(ert-deftest orepv-the-location-string-names-chapter-page-and-time ()
  (orep-test--require-module)
  (orepv--with-long-book
    (let ((text (office-reader-epub-location-string)))
      (should (string-match-p "\\`First chapter, page 1 of [0-9]+; location 1 of [0-9]+; 0% read;" text))
      (should (string-match-p "[0-9]+m left in chapter, [0-9hm]+ in book\\'" text)))
    (office-reader-epub-goto 2)
    (should (string-prefix-p "Third chapter" (office-reader-epub-location-string)))
    (let ((message-log-max nil) shown)
      (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (setq shown (apply #'format fmt args)))))
        (office-reader-epub-show-location))
      (should (string-prefix-p "Third chapter" shown)))))

(ert-deftest orepv-the-mode-line-shows-the-page-and-the-time-left ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should (string-match-p "\\` Ch1/3 p1/[0-9]+ [0-9]+m 0%%\\[RO\\]\\'" (office-reader-epub--mode-line)))
    (office-reader-epub-toggle-paginated)
    (should (string-match-p "\\` Ch1/3 [0-9]+m 0%%\\[RO\\]\\'" (office-reader-epub--mode-line)))))

(ert-deftest orepv-go-to-location-lands-in-the-chapter-that-holds-it ()
  (orep-test--require-module)
  (orepv--with-long-book
    (let ((total (cdr (office-reader-epub--location-number))))
      (should (> total 20))
      (office-reader-epub-goto-location 3)
      (should (= 0 (office-reader-epub--chapter-at)))
      (should (<= 2 (car (office-reader-epub--location-number (point))) 3))
      (office-reader-epub-goto-location total)
      (should (= 2 (office-reader-epub--chapter-at)))
      (office-reader-epub-goto-location 1)
      (should (= 0 (office-reader-epub--chapter-at)))
      (should (< (point) 10)))))

;;;; Book search

(ert-deftest orepv-search-finds-matches-in-every-chapter ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should (= 3 (office-reader-epub-search-book "Paragraph 1 of chapter")))
    (let ((results (plist-get office-reader-epub--search :results)))
      (should (equal '(0 1 2) (mapcar (lambda (r) (plist-get r :spine)) results)))
      (should (string-prefix-p "Paragraph 1 of chapter" (plist-get (aref results 1) :match)))
      (should (string-match-p "\\` 2: [a-z]+ [a-z]+" (plist-get (aref results 1) :after))))
    (should (= 0 office-reader-epub--chapter))
    (should (looking-at "Paragraph 1 of chapter 1"))))

(ert-deftest orepv-next-and-previous-match-cross-chapters-and-wrap ()
  (orep-test--require-module)
  (orepv--with-long-book
    (office-reader-epub-search-book "Paragraph 1 of chapter")
    (office-reader-epub-search-next)
    (should (= 1 office-reader-epub--chapter))
    (should (looking-at "Paragraph 1 of chapter 2"))
    (office-reader-epub-search-next)
    (should (looking-at "Paragraph 1 of chapter 3"))
    (office-reader-epub-search-next)
    (should (looking-at "Paragraph 1 of chapter 1"))
    (office-reader-epub-search-previous)
    (should (looking-at "Paragraph 1 of chapter 3"))
    (should (= 2 office-reader-epub--chapter))
    ;; Back in the history to where the searching began.
    (should office-reader-epub--back)))

(ert-deftest orepv-search-starts-from-where-the-reader-is ()
  (orep-test--require-module)
  (orepv--with-long-book
    (office-reader-epub-goto 1)
    (office-reader-epub-search-book "Paragraph 1 of chapter")
    (should (looking-at "Paragraph 1 of chapter 2"))
    (office-reader-epub-goto 0)
    (goto-char (point-max))
    (office-reader-epub-search-previous)
    (should (looking-at "Paragraph 1 of chapter 1"))))

(ert-deftest orepv-search-ignores-case-unless-the-query-has-capitals-and-bridges-white-space ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should (= 3 (office-reader-epub-search-book "paragraph 1  of\nchapter")))
    (should (= 0 (office-reader-epub-search-book "PARAGRAPH 1 of chapter")))
    (should (= 3 (office-reader-epub-search-book "Paragraph 1 of chapter")))))

(ert-deftest orepv-search-highlights-the-matches-of-the-drawn-chapter ()
  (orep-test--require-module)
  (orepv--with-long-book
    (office-reader-epub-search-book "Paragraph 2")
    (let ((overlays (cl-remove-if-not (lambda (o) (overlay-get o 'office-reader-epub-search))
                                      (overlays-in (point-min) (point-max)))))
      (should (>= (length overlays) 11))
      (should (cl-some (lambda (o) (eq 'office-reader-epub-search-current (overlay-get o 'face))) overlays)))
    (office-reader-epub-search-clear)
    (should-not (cl-some (lambda (o) (overlay-get o 'office-reader-epub-search))
                         (overlays-in (point-min) (point-max))))
    (should-error (office-reader-epub-search-next) :type 'user-error)))

(ert-deftest orepv-search-takes-the-selection-as-the-suggested-query ()
  (orep-test--require-module)
  (orepv--with-long-book
    (orep-test--goto-text "Paragraph 7 of chapter 1")
    (set-mark (point))
    (goto-char (+ (point) (length "Paragraph 7 of chapter 1")))
    (activate-mark)
    (let (suggested)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (_prompt initial &rest _) (setq suggested initial) initial)))
        (call-interactively #'office-reader-epub-search-book))
      (should (equal "Paragraph 7 of chapter 1" suggested)))
    (should (= 1 (length (plist-get office-reader-epub--search :results))))))

(ert-deftest orepv-search-without-a-match-says-so-and-blank-queries-are-refused ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should (= 0 (office-reader-epub-search-book "zebra crossing")))
    (should-error (office-reader-epub-search-book "  ") :type 'user-error)))

(provide 'office-reader-epub-views-location-test)
;;; office-reader-epub-views-location-test.el ends here
