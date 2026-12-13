;;; office-reader-dired-actions-test.el --- Tests for the marked-file commands -*- lexical-binding: t; -*-

;;; Commentary:

;; Commands run over copies of the shared fixtures with the real modules.
;; Nothing is printed: `lpr-command' is a script that keeps a copy of the file
;; it was given.  Tests of a format whose module is not built are skipped.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'dired)
(require 'office-reader)
(require 'office-reader-dired)
(require 'office-reader-dired-actions)
(require 'office-reader-verify-util)

(defun orda--folder (&rest formats)
  "Make a folder with copies of the fixtures of FORMATS; return its name."
  (let ((dir (make-temp-file "orda" t)))
    (dolist (format formats)
      (let ((fixture (cadr (assq format orv-formats))))
        (copy-file (expand-file-name fixture orv-fixtures)
                   (expand-file-name (file-name-nondirectory fixture) dir))))
    dir))

(defun orda--file (dir name) (expand-file-name name dir))

(defun orda--bytes (file n)
  "First N bytes of FILE."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file nil 0 n)
    (buffer-string)))

(ert-deftest orda-convert-writes-the-target-beside-the-source ()
  (dolist (spec '((word "sample.docx" "word-pdf" "sample.pdf")
                  (deck "sample.pptx" "deck-pdf" "sample.pdf")
                  (hwp "multipage3.hwpx" "hwp-pdf" "multipage3.pdf")))
    (cl-destructuring-bind (format name id out) spec
      (when (office-reader-module-path format)
        (orv-require format)
        (let* ((dir (orda--folder format))
               (files (office-reader-dired-convert (list (orda--file dir name)) (intern id) nil nil)))
          (ignore files)
          (should (equal (orda--bytes (orda--file dir out) 5) "%PDF-"))
          (should-not (find-buffer-visiting (orda--file dir name))))))))

(ert-deftest orda-convert-takes-the-target-per-format ()
  (orv-require 'word)
  (orv-require 'pdf)
  (let* ((dir (orda--folder 'word 'pdf))
         (files (list (orda--file dir "sample.docx") (orda--file dir "multipage4.pdf")))
         (written (office-reader-dired-convert files '((word . word-text) (pdf . pdf-text)))))
    (should (= (length written) 2))
    (should (string-match-p "Report Title" (with-temp-buffer (insert-file-contents (orda--file dir "sample.txt")) (buffer-string))))
    (should (string-match-p "Hello world" (with-temp-buffer (insert-file-contents (orda--file dir "multipage4.txt")) (buffer-string))))))

(ert-deftest orda-convert-skips-a-file-without-a-target-for-its-format ()
  (orv-require 'word)
  (orv-require 'pdf)
  (let* ((dir (orda--folder 'word 'pdf))
         (written (office-reader-dired-convert (list (orda--file dir "sample.docx")
                                                     (orda--file dir "multipage4.pdf"))
                                               'word-text)))
    (should (equal (mapcar #'file-name-nondirectory written) '("sample.txt")))))

(ert-deftest orda-convert-keeps-an-existing-output-unless-overwriting ()
  (orv-require 'word)
  (let* ((dir (orda--folder 'word))
         (out (orda--file dir "sample.txt"))
         (src (orda--file dir "sample.docx")))
    (with-temp-file out (insert "keep me"))
    (should-not (office-reader-dired-convert (list src) 'word-text))
    (should (equal (with-temp-buffer (insert-file-contents out) (buffer-string)) "keep me"))
    (should (office-reader-dired-convert (list src) 'word-text nil t))
    (should (string-match-p "Report Title" (with-temp-buffer (insert-file-contents out) (buffer-string))))))

(ert-deftest orda-convert-never-overwrites-its-source ()
  (orv-require 'word)
  (let* ((dir (orda--folder 'word))
         (src (orda--file dir "sample.docx"))
         (before (orda--bytes src 4000)))
    (should (equal (mapcar #'file-name-nondirectory (office-reader-dired-convert (list src) 'word-docx))
                   '("sample-copy.docx")))
    (should (equal (orda--bytes src 4000) before))))

(ert-deftest orda-convert-reverts-the-dired-buffer-of-the-folder ()
  (orv-require 'word)
  (let* ((dir (orda--folder 'word))
         (buffer (dired dir)))
    (unwind-protect
        (progn
          (office-reader-dired-convert (list (orda--file dir "sample.docx")) 'word-text)
          (with-current-buffer buffer
            (should (save-excursion (goto-char (point-min)) (search-forward "sample.txt" nil t)))))
      (kill-buffer buffer))))

(ert-deftest orda-export-images-writes-a-png-per-page ()
  (orv-require 'pdf)
  (let* ((dir (orda--folder 'pdf))
         (folders (office-reader-dired-export-images (list (orda--file dir "multipage4.pdf")) 300)))
    (should (equal (file-name-nondirectory (directory-file-name (car folders))) "multipage4-pages"))
    (let ((pages (directory-files (car folders) nil "\\`page-")))
      (should (equal pages '("page-001.png" "page-002.png" "page-003.png" "page-004.png")))
      (dolist (page pages)
        (should (orv-png-p (orda--bytes (expand-file-name page (car folders)) 16)))))))

(ert-deftest orda-export-images-of-a-spreadsheet-is-an-svg-per-sheet ()
  (orv-require 'grid)
  (let* ((dir (orda--folder 'grid))
         (folders (office-reader-dired-export-images (list (orda--file dir "multisheet.xlsx")))))
    (should (equal (directory-files (car folders) nil "\\`page-")
                   '("page-001.svg" "page-002.svg" "page-003.svg")))))

(defun orda--stub-printer (dir)
  "Write a print command into DIR that keeps the file it is given as job.pdf."
  (let ((script (expand-file-name "lpstub" dir)))
    (with-temp-file script
      (insert "#!/bin/sh\necho \"$@\" > \"" dir "/args\"\nfor last; do :; done\n"
              "if [ -f \"$last\" ]; then cp \"$last\" \"" dir "/job$$.pdf\"; fi\n"))
    (set-file-modes script #o755)
    script))

(ert-deftest orda-print-sends-every-marked-document ()
  (orv-require 'pdf)
  (orv-require 'word)
  (let* ((dir (orda--folder 'pdf 'word))
         (spool (make-temp-file "orda-spool" t))
         (lpr-command (orda--stub-printer spool))
         (lpr-switches nil) (printer-name nil))
    (office-reader-dired-print (list (orda--file dir "multipage4.pdf") (orda--file dir "sample.docx")) 2)
    (should (= (length (directory-files spool nil "\\`job.*\\.pdf\\'")) 2))
    (should (string-match-p "-n 2\\|-# 2" (with-temp-buffer
                                            (insert-file-contents (expand-file-name "args" spool))
                                            (buffer-string))))
    (dolist (job (directory-files spool t "\\`.*job.*\\.pdf\\'"))
      (should (equal (orda--bytes job 5) "%PDF-")))))

(ert-deftest orda-merge-pdfs-joins-the-pages-in-order ()
  (orv-require 'pdf)
  (let* ((dir (orda--folder 'pdf))
         (second (orda--file dir "b.pdf")))
    (copy-file (orda--file dir "multipage4.pdf") second)
    (let ((out (orda--file dir "merged.pdf")))
      (office-reader-dired-merge-pdfs (list (orda--file dir "multipage4.pdf") second) out)
      (should (= (office-reader-pdf-dyn-page-count (office-reader-pdf-dyn-open out)) 8))
      (should (= (office-reader-pdf-dyn-page-count
                  (office-reader-pdf-dyn-open (orda--file dir "multipage4.pdf")))
                 4)))
    (should-error (office-reader-dired-merge-pdfs (list second) (orda--file dir "x.pdf"))
                  :type 'user-error)))

(ert-deftest orda-extract-pages-writes-the-pages-asked-for ()
  (orv-require 'pdf)
  (let* ((dir (orda--folder 'pdf))
         (out (orda--file dir "part.pdf")))
    (office-reader-dired-extract-pages (orda--file dir "multipage4.pdf") "2-3" out)
    (should (= (office-reader-pdf-dyn-page-count (office-reader-pdf-dyn-open out)) 2))
    (should-error (office-reader-dired-extract-pages (orda--file dir "multipage4.pdf") "9" out)
                  :type 'user-error)))

(ert-deftest orda-org-export-writes-the-document-of-each-org-file ()
  (orv-require 'word)
  (let* ((dir (make-temp-file "orda" t)))
    (dolist (name '("a.org" "b.org"))
      (with-temp-file (orda--file dir name) (insert "#+TITLE: " name "\n* Heading\nBody text.\n")))
    (let ((files (office-reader-dired-org-export (list (orda--file dir "a.org") (orda--file dir "b.org"))
                                                 'docx)))
      (should (equal (mapcar #'file-name-nondirectory files) '("a.docx" "b.docx")))
      (dolist (f files) (should (equal (orda--bytes f 2) "PK"))))
    (should-not (find-buffer-visiting (orda--file dir "a.org")))))

(ert-deftest orda-template-merge-generates-from-the-template-keywords ()
  (orv-require 'word)
  (require 'office-reader-org-template-util)
  (let ((dir (make-temp-file "orda" t)))
    (ort-test--make-docx (orda--file dir "tpl.docx") "Dear {{name}}")
    (with-temp-file (orda--file dir "t.org")
      (insert "#+TEMPLATE: tpl.docx\n#+TEMPLATE_OUTPUT: o.docx\n#+VAR: name Ada\n"))
    (let ((files (office-reader-dired-template-merge (list (orda--file dir "t.org")))))
      (should (equal (mapcar #'file-name-nondirectory files) '("o.docx")))
      (should (string-match-p "Dear Ada" (ort-test--word-text (car files)))))))

(ert-deftest orda-extract-text-goes-to-one-buffer-or-beside-each-file ()
  (orv-require 'pdf)
  (orv-require 'grid)
  (let* ((dir (orda--folder 'pdf 'grid))
         (files (list (orda--file dir "multipage4.pdf") (orda--file dir "multisheet.xlsx")))
         (buffer (office-reader-dired-extract-text files)))
    (with-current-buffer buffer
      (should (string-match-p "==== multipage4.pdf ====" (buffer-string)))
      (should (string-match-p "Hello world" (buffer-string)))
      (should (string-match-p "item2\t2\t2\t4" (buffer-string))))
    (let ((out (office-reader-dired-extract-text files t)))
      (should (equal (mapcar #'file-name-nondirectory out) '("multipage4.txt" "multisheet.txt")))
      (should (string-match-p "Hello world" (with-temp-buffer (insert-file-contents (car out)) (buffer-string)))))))

(ert-deftest orda-search-lists-matches-with-their-page ()
  (orv-require 'pdf)
  (orv-require 'word)
  (let* ((dir (orda--folder 'pdf 'word))
         (buffer (office-reader-dired-search
                  (list (orda--file dir "multipage4.pdf") (orda--file dir "sample.docx")) "Hello")))
    (with-current-buffer buffer
      (should (derived-mode-p 'office-reader-dired-search-mode))
      (goto-char (point-min))
      (should (re-search-forward "multipage4.pdf:[0-9]+:" nil t))
      (should (get-text-property (match-beginning 0) 'office-reader-dired-file))
      (should (integerp (get-text-property (match-beginning 0) 'office-reader-dired-page))))
    (should-error (office-reader-dired-search nil "") :type 'user-error)))

(ert-deftest orda-search-falls-back-to-the-text-of-formats-without-search ()
  (orv-require 'epub)
  (orv-require 'grid)
  (let* ((dir (orda--folder 'epub 'grid))
         (buffer (office-reader-dired-search
                  (list (orda--file dir "epub3-ko.epub") (orda--file dir "multisheet.xlsx")) "Probe Book")))
    (with-current-buffer buffer
      (should (save-excursion (goto-char (point-min)) (re-search-forward "epub3-ko.epub:1:.*Probe Book" nil t))))
    (with-current-buffer (office-reader-dired-search (list (orda--file dir "multisheet.xlsx")) "item3")
      (should (save-excursion (goto-char (point-min)) (re-search-forward "multisheet.xlsx:[0-9]+:.*item3" nil t))))))

(ert-deftest orda-search-jumps-to-the-page-of-the-match ()
  (orv-require 'pdf)
  (let* ((dir (orda--folder 'pdf))
         (buffer (office-reader-dired-search (list (orda--file dir "multipage4.pdf")) "Hello")))
    (orv-visiting (orda--file dir "multipage4.pdf")
      (let ((doc (current-buffer)))
        (with-current-buffer buffer
          (goto-char (point-min))
          (re-search-forward "multipage4.pdf:" nil t)
          (cl-letf (((symbol-function 'find-file) (lambda (f) (set-buffer (find-buffer-visiting f)))))
            (office-reader-dired-search-visit)))
        (should (eq (current-buffer) doc))))))

(ert-deftest orda-sidecars-are-listed-with-their-documents ()
  (orv-require 'pdf)
  (let* ((dir (orda--folder 'pdf))
         (doc (orda--file dir "multipage4.pdf")))
    (with-temp-file (concat doc ".annotations.org") (insert "* x"))
    (let ((buffer (office-reader-dired-open-with-sidecars (list doc))))
      (unwind-protect
          (with-current-buffer buffer
            (should (string-match-p "multipage4.pdf\n  multipage4.pdf.annotations.org" (buffer-string)))
            (goto-char (point-min))
            (search-forward "annotations.org")
            (should (equal (get-text-property (1- (point)) 'office-reader-dired-file)
                           (concat doc ".annotations.org"))))
        (when-let* ((b (find-buffer-visiting doc))) (kill-buffer b))))))

(ert-deftest orda-open-external-runs-the-system-program ()
  (let (call)
    (cl-letf (((symbol-function 'start-process) (lambda (&rest args) (setq call args))))
      (office-reader-dired-open '("/x/a.docx") t))
    (should (equal (cddr call) (list office-reader-dired-external-program "/x/a.docx")))))

(ert-deftest orda-marked-commands-need-a-matching-marked-file ()
  (let ((dir (make-temp-file "orda" t)))
    (with-temp-file (orda--file dir "n.txt") (insert "x"))
    (let ((buffer (dired dir)))
      (unwind-protect
          (with-current-buffer buffer
            (goto-char (point-min))
            (dired-goto-file (orda--file dir "n.txt"))
            (should-error (office-reader-dired--marked) :type 'user-error))
        (kill-buffer buffer)))))

(provide 'office-reader-dired-actions-test)
;;; office-reader-dired-actions-test.el ends here
