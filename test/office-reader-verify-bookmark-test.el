;;; office-reader-verify-bookmark-test.el --- Emacs bookmarks in every format  -*- lexical-binding: t; -*-

;;; Commentary:

;; `bookmark-set' at a non-initial position, move away (and, separately, kill
;; and reopen the buffer), `bookmark-jump' must land on the exact position.
;; Also: record names, annotations, the bookmark list buffer, and a round trip
;; through the bookmark file.

;;; Code:

(require 'office-reader-verify-util)
(require 'bookmark)

(defun orv-bm--move-away (format)
  "Move FORMAT's current buffer away from the non-initial position."
  (pcase format
    ((or 'hwp 'pdf 'word) (office-reader-goto-page 1))
    ('deck (office-reader-deck-goto 0))
    ('grid (office-reader-grid-activate-sheet 0) (office-reader-grid--select-cell 0 0))
    ('epub (office-reader-epub-goto 0))))

(defun orv-bm--name (format)
  (format "orv-%s" format))

(dolist (format '(hwp pdf word deck grid epub))
  (let ((gap (eq format 'grid)))
    (eval
     `(progn
        (ert-deftest ,(intern (format "orv-bookmark/%s/should-jump-back-to-the-exact-position-in-the-same-buffer" format)) ()
          ,@(when gap '(:expected-result :failed))
          (orv-require ',format)
          (orv-with-bookmarks
            (orv-with-save-place
              (orv-visiting (orv-copy ',format)
                (orv-goto ',format)
                (let ((want (orv-where ',format)))
                  (bookmark-set ,(orv-bm--name format))
                  (orv-bm--move-away ',format)
                  (should-not (equal want (orv-where ',format)))
                  (bookmark-jump ,(orv-bm--name format))
                  (should (equal want (orv-where ',format))))))))
        (ert-deftest ,(intern (format "orv-bookmark/%s/should-jump-back-after-the-buffer-was-killed-and-reopened" format)) ()
          ,@(when gap '(:expected-result :failed))
          (orv-require ',format)
          (orv-with-bookmarks
            (orv-with-save-place
              (let ((file (orv-copy ',format)) want)
                (orv-visiting file
                  (orv-goto ',format)
                  (setq want (orv-where ',format))
                  (bookmark-set ,(orv-bm--name format)))
                ;; Reopen at a different position: save-place is irrelevant here.
                (setq save-place-alist nil)
                (orv-visiting file
                  (orv-bm--move-away ',format)
                  (should-not (equal want (orv-where ',format)))
                  (bookmark-jump ,(orv-bm--name format))
                  (should (equal want (orv-where ',format))))))))
        (ert-deftest ,(intern (format "orv-bookmark/%s/should-keep-the-bookmark-through-the-bookmark-file" format)) ()
          ,@(when gap '(:expected-result :failed))
          (orv-require ',format)
          (orv-with-bookmarks
            (orv-with-save-place
              (let ((file (orv-copy ',format)) want)
                (orv-visiting file
                  (orv-goto ',format)
                  (setq want (orv-where ',format))
                  (bookmark-set ,(orv-bm--name format)))
                (bookmark-write-file bookmark-default-file)
                (setq bookmark-alist nil save-place-alist nil)
                (bookmark-load bookmark-default-file t)
                (orv-visiting file
                  (orv-bm--move-away ',format)
                  (bookmark-jump ,(orv-bm--name format))
                  (should (equal want (orv-where ',format))))))))
        (ert-deftest ,(intern (format "orv-bookmark/%s/should-list-the-bookmark-and-jump-from-the-list-buffer" format)) ()
          ,@(when gap '(:expected-result :failed))
          (orv-require ',format)
          (orv-with-bookmarks
            (orv-with-save-place
              (let ((file (orv-copy ',format)) want)
                (orv-visiting file
                  (orv-goto ',format)
                  (setq want (orv-where ',format))
                  (bookmark-set ,(orv-bm--name format))
                  (orv-bm--move-away ',format)
                  (bookmark-bmenu-list)
                  (with-current-buffer "*Bookmark List*"
                    (goto-char (point-min))
                    (should (re-search-forward ,(orv-bm--name format) nil t))
                    (should (string-match-p (regexp-quote (file-name-nondirectory file))
                                            (buffer-string)))
                    (bookmark-bmenu-this-window))
                  (with-current-buffer (window-buffer (selected-window))
                    (should (equal want (orv-where ',format))))))))))
     t)))

(dolist (format '(hwp pdf word deck grid epub))
  (eval
   `(ert-deftest ,(intern (format "orv-bookmark/%s/should-offer-a-default-name-that-mentions-the-document" format)) ()
      (orv-require ',format)
      (orv-with-bookmarks
        (let ((file (orv-copy ',format)))
          (orv-visiting file
            (orv-goto ',format)
            (let* ((rec (bookmark-make-record))
                   (name (if (stringp (car rec)) (car rec) (bookmark-buffer-name))))
              (should (string-match-p (regexp-quote (file-name-base file)) name))
              (should (equal (file-truename file)
                             (file-truename (alist-get 'filename (if (stringp (car rec)) (cdr rec) rec)))))))))
      t)
   t))

(dolist (format '(hwp pdf word deck epub))
  (eval
   `(ert-deftest ,(intern (format "orv-bookmark/%s/should-keep-the-annotation-and-name-the-position" format)) ()
      (orv-require ',format)
      (orv-with-bookmarks
        (orv-with-save-place
          (orv-visiting (orv-copy ',format)
            (orv-goto ',format)
            (bookmark-set ,(orv-bm--name format))
            (bookmark-set-annotation ,(orv-bm--name format) "see here")
            (should (equal "see here" (bookmark-get-annotation ,(orv-bm--name format))))
            (let ((rec (bookmark-get-bookmark-record ,(orv-bm--name format))))
              (should (alist-get 'filename rec))
              (should (alist-get 'handler rec)))))))
   t))

(ert-deftest orv-bookmark/epub/should-set-list-and-delete-its-own-bookmarks ()
  (orv-require 'epub)
  (orv-with-bookmarks
    (orv-with-save-place
      (orv-visiting (orv-copy 'epub)
        (orv-goto 'epub)
        (should-not (office-reader-epub--file-bookmarks))
        (cl-letf (((symbol-function 'read-from-minibuffer) (lambda (&rest _) "chap")))
          (office-reader-epub-bookmark-add))
        (should (equal '("chap") (office-reader-epub--file-bookmarks)))
        (office-reader-epub-bookmark-list)
        (with-current-buffer "*Bookmark List*"
          (should (save-excursion (goto-char (point-min)) (re-search-forward "chap" nil t))))
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "chap")))
          (office-reader-epub-bookmark-delete "chap"))
        (should-not (office-reader-epub--file-bookmarks))))))

(provide 'office-reader-verify-bookmark-test)
;;; office-reader-verify-bookmark-test.el ends here
