;;; office-reader-dired-nav-test.el --- Tests for document <-> dired round trips -*- lexical-binding: t; -*-

;;; Commentary:

;; Documents are visited for real (with images stubbed as `orv-visiting' does);
;; a test for a format whose module is not built is skipped.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'dired)
(require 'office-reader)
(require 'office-reader-dired-nav)
(require 'office-reader-verify-util)

(defun ordn--folder (&rest names)
  "Make a folder holding a copy of the PDF fixture under each of NAMES."
  (let ((dir (make-temp-file "ordn" t)))
    (dolist (name names)
      (copy-file (expand-file-name "pdf/multipage4.pdf" orv-fixtures) (expand-file-name name dir)))
    dir))

(defun ordn--names (files) (mapcar #'file-name-nondirectory files))

(ert-deftest ordn-files-are-in-natural-order-without-hidden-ones ()
  (let ((dir (ordn--folder "page10.pdf" "page2.pdf" "Page1.pdf" ".hidden.pdf")))
    (make-directory (expand-file-name "sub.pdf" dir))
    (should (equal (ordn--names (office-reader-dired-nav-files dir #'office-reader-preview-format-of))
                   '("Page1.pdf" "page2.pdf" "page10.pdf")))))

(ert-deftest ordn-neighbour-stops-at-the-ends-unless-wrapping ()
  (let* ((dir (ordn--folder "a.pdf" "b.pdf" "c.pdf"))
         (b (expand-file-name "b.pdf" dir)))
    (should (equal (file-name-nondirectory (office-reader-dired-nav-neighbour b 1 #'always)) "c.pdf"))
    (should (equal (file-name-nondirectory (office-reader-dired-nav-neighbour b -1 #'always)) "a.pdf"))
    (should-not (office-reader-dired-nav-neighbour (expand-file-name "c.pdf" dir) 1 #'always))
    (let ((office-reader-dired-nav-wrap t))
      (should (equal (file-name-nondirectory
                      (office-reader-dired-nav-neighbour (expand-file-name "c.pdf" dir) 1 #'always))
                     "a.pdf")))))

(ert-deftest ordn-next-and-previous-document-replace-the-buffer ()
  (orv-require 'pdf)
  (let* ((dir (ordn--folder "a.pdf" "b.pdf" "c.pdf")))
    (with-temp-file (expand-file-name "notes.txt" dir) (insert "x"))
    (orv-visiting (expand-file-name "a.pdf" dir)
      (should office-reader-dired-nav-mode)
      (should (eq (key-binding (kbd "C-M-<next>")) #'office-reader-dired-nav-next-file))
      (let ((first (current-buffer)))
        (office-reader-dired-nav-next-file)
        (should (equal (buffer-name) "b.pdf"))
        (should-not (buffer-live-p first)))
      (office-reader-dired-nav-next-file)
      (should (equal (buffer-name) "c.pdf"))
      (should-error (office-reader-dired-nav-next-file) :type 'user-error)
      (office-reader-dired-nav-previous-file 2)
      (should (equal (buffer-name) "a.pdf"))
      (should-error (office-reader-dired-nav-previous-file) :type 'user-error))))

(ert-deftest ordn-the-keys-leave-the-c-c-prefix-to-the-format-maps ()
  (should-not (lookup-key office-reader-dired-nav-mode-map (kbd "C-c")))
  (let (events)
    (map-keymap (lambda (event _) (push event events)) office-reader-dired-nav-mode-map)
    (should-not (memq 3 events))))

(ert-deftest ordn-the-mode-follows-the-option ()
  (orv-require 'pdf)
  (let ((dir (ordn--folder "a.pdf"))
        (office-reader-dired-nav nil))
    (orv-visiting (expand-file-name "a.pdf" dir)
      (should-not office-reader-dired-nav-mode))))

(ert-deftest ordn-dired-jump-lands-on-the-document ()
  (orv-require 'pdf)
  (let ((dir (ordn--folder "a.pdf" "b.pdf")))
    (orv-visiting (expand-file-name "b.pdf" dir)
      (let ((origin (selected-window)))
        (dired-jump)
        (unwind-protect
            (progn
              (should (derived-mode-p 'dired-mode))
              (should (file-equal-p (dired-get-filename) (expand-file-name "b.pdf" dir))))
          (kill-buffer (current-buffer))
          (select-window origin))))))

(ert-deftest ordn-refresh-reverts-the-dired-buffers-of-a-folder ()
  (let* ((dir (ordn--folder "a.pdf"))
         (buffer (dired dir)))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "new.pdf" dir) (insert "x"))
          (office-reader-dired-refresh-directory dir)
          (with-current-buffer buffer
            (should (save-excursion (goto-char (point-min)) (search-forward "new.pdf" nil t))))
          (let ((office-reader-dired-nav-refresh nil))
            (with-temp-file (expand-file-name "newer.pdf" dir) (insert "x"))
            (office-reader-dired-refresh-directory dir)
            (with-current-buffer buffer
              (should-not (save-excursion (goto-char (point-min)) (search-forward "newer.pdf" nil t))))))
      (kill-buffer buffer))))

(ert-deftest ordn-saving-a-converted-copy-refreshes-dired ()
  (orv-require 'pdf)
  (let* ((dir (ordn--folder "a.pdf"))
         (buffer (dired dir)))
    (unwind-protect
        (orv-visiting (expand-file-name "a.pdf" dir)
          (office-reader-formats-save 'pdf-text (expand-file-name "out.txt" dir))
          (with-current-buffer buffer
            (should (save-excursion (goto-char (point-min)) (search-forward "out.txt" nil t)))))
      (kill-buffer buffer))))

(provide 'office-reader-dired-nav-test)
;;; office-reader-dired-nav-test.el ends here
