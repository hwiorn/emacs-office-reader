;;; office-reader-print-test.el --- Tests for printing -*- lexical-binding: t; -*-

;;; Commentary:

;; Nothing is printed: `lpr-command' is a script that records its arguments
;; and keeps a copy of the file it was given.  The kept PDF is opened with the
;; PDF module to count its pages.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-print)
(require 'office-reader-verify-util)

(defvar orpt--dir nil "Folder of the stub printer's output.")

(defun orpt--make-stub (dir)
  "Write the stub print command into DIR and return its path."
  (let ((script (expand-file-name "lpstub" dir)))
    (with-temp-file script
      (insert "#!/bin/sh\n"
              "echo \"$@\" > \"" dir "/args\"\n"
              "for last; do :; done\n"
              "if [ -f \"$last\" ]; then cp \"$last\" \"" dir "/job.pdf\"; else cat > \"" dir "/job.txt\"; fi\n"))
    (set-file-modes script #o755)
    script))

(defmacro orpt--with-printer (&rest body)
  "Run BODY with `lpr-command' a recording stub and `orpt--dir' its folder."
  (declare (indent 0))
  `(let* ((orpt--dir (file-name-as-directory (make-temp-file "orpt" t)))
          (lpr-command (orpt--make-stub orpt--dir))
          (lpr-switches nil)
          (printer-name nil))
     ,@body))

(defun orpt--args ()
  "The arguments the stub printer received."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "args" orpt--dir))
    (split-string (string-trim (buffer-string)) " " t)))

(defun orpt--job-pages ()
  "Pages of the PDF the stub printer received."
  (orv-require 'pdf)
  (office-reader-pdf-dyn-page-count
   (office-reader-pdf-dyn-open (expand-file-name "job.pdf" orpt--dir))))

(ert-deftest orpt-command-line-uses-the-lpr-settings ()
  (let ((lpr-command "lpr") (lpr-switches '("-o" "sides=two-sided-long-edge"))
        (printer-name "Office") (lpr-printer-switch "-P"))
    (should (equal (office-reader-print--command-line "/x.pdf" 1)
                   '("lpr" "-o" "sides=two-sided-long-edge" "-P" "Office" "/x.pdf")))
    (should (equal (office-reader-print--command-line "/x.pdf" 3)
                   '("lpr" "-o" "sides=two-sided-long-edge" "-P" "Office" "-#" "3" "/x.pdf"))))
  (let ((lpr-command "/usr/bin/lp") (lpr-switches nil) (printer-name nil))
    (should (equal (office-reader-print--command-line "/x.pdf" 2) '("/usr/bin/lp" "-n" "2" "/x.pdf"))))
  (let ((lpr-command "")) (should-error (office-reader-print--command-line "/x.pdf" 1) :type 'user-error))
  (let ((lpr-command "lpr") (lpr-switches "-l") (printer-name ""))
    (should (equal (office-reader-print--command-line "/x.pdf" 1) '("lpr" "-l" "/x.pdf")))))

(ert-deftest orpt-send-reports-failure-and-missing-command ()
  (orpt--with-printer
    (let ((lpr-command "/nonexistent/lp-command"))
      (should-error (office-reader-print-send "/x.pdf") :type 'user-error))
    (let ((script (expand-file-name "bad" orpt--dir)))
      (with-temp-file script (insert "#!/bin/sh\necho 'no printer' >&2\nexit 3\n"))
      (set-file-modes script #o755)
      (let* ((lpr-command script)
             (err (should-error (office-reader-print-send "/x.pdf") :type 'user-error)))
        (should (string-match-p "status 3" (cadr err)))
        (should (string-match-p "no printer" (cadr err)))))))

(ert-deftest orpt-pdf-prints-a-page-range ()
  (orv-require 'pdf)
  (orpt--with-printer
    (orv-visiting (orv-copy 'pdf "pdf/multipage4.pdf")
      (office-reader-print "2-3" 2 nil)
      (should (= (orpt--job-pages) 2))
      (should (equal (butlast (orpt--args)) '("-#" "2")))
      (office-reader-print "" 1 nil)
      (should (= (orpt--job-pages) 4))
      (should-error (office-reader-print "9" 1 nil) :type 'user-error))))

(ert-deftest orpt-every-pdf-format-prints ()
  ;; The job's pages are counted with the PDF module.
  (orv-require 'pdf)
  (dolist (spec '((hwp "hwp/multipage3.hwpx" "2" 1) (word "word/sample.docx" "1-2" 2)
                  (grid "grid/multisheet.xlsx" "" 1) (deck "deck/sample.pptx" "1-3" 3)))
    (pcase-let ((`(,format ,fixture ,range ,want) spec))
      (orv-require format)
      (orpt--with-printer
        (orv-visiting (orv-copy format fixture)
          (office-reader-print range 1 nil)
          (should (= (orpt--job-pages) want)))))))

(ert-deftest orpt-prints-unsaved-edits ()
  (orv-require 'word)
  (orv-require 'pdf)
  (orpt--with-printer
    (orv-visiting (orv-copy 'word)
      (office-reader-word-dyn-insert-text office-reader--doc "ZEBRAMARKER ")
      (office-reader-print "1" 1 nil)
      (should (string-match-p
               "ZEBRAMARKER"
               (office-reader-pdf-dyn-text
                (office-reader-pdf-dyn-open (expand-file-name "job.pdf" orpt--dir)) 0))))))

(ert-deftest orpt-grid-options-reach-the-pdf ()
  (orv-require 'grid)
  (orpt--with-printer
    (orv-visiting (orv-copy 'grid "grid/multisheet.xlsx")
      (office-reader-print "" 1 '(:sheets all))
      (should (= (orpt--job-pages) 3)))))

(ert-deftest orpt-epub-prints-its-text ()
  (orv-require 'epub)
  (orpt--with-printer
    (orv-visiting (orv-copy 'epub)
      ;; Without `lpr-add-switches' (on by default on GNU/Linux) only the copies go.
      (let ((lpr-add-switches nil)) (office-reader-print "" 2 nil))
      (should (> (file-attribute-size (file-attributes (expand-file-name "job.txt" orpt--dir))) 20))
      (should (equal (orpt--args) '("-#" "2")))
      (should-error (office-reader-print "1-2" 1 nil) :type 'user-error))))

(ert-deftest orpt-preview-opens-the-pdf ()
  (orv-require 'pdf)
  (orv-require 'word)
  (orv-visiting (orv-copy 'word)
    (let ((preview (office-reader-print-preview "1-2")))
      (unwind-protect
          (progn (should (bufferp preview))
                 (with-current-buffer preview
                   (should (eq office-reader-format 'pdf))
                   (should (= (office-reader-page-count) 2))
                   (should (string-match-p "-preview-" buffer-file-name))))
        (when (buffer-live-p preview)
          (let ((file (buffer-file-name preview)))
            (kill-buffer preview)
            (delete-file file)))))))

(ert-deftest orpt-catalog-print-rows-run-it ()
  (dolist (spec '((hwp office-reader-hwp "file:print") (word office-reader-word "file.print")
                  (grid office-reader-grid "file.print") (pdf office-reader-pdf "print.dialog")))
    (pcase-let ((`(,format ,feature ,id) spec))
      (require feature)
      (should (eq (alist-get id (alist-get format office-reader-engine-overrides) nil nil #'equal)
                  'office-reader-print))))
  (require 'office-reader-grid)
  (should (eq (alist-get "file.printPreview" (alist-get 'grid office-reader-engine-overrides)
                         nil nil #'equal)
              'office-reader-print-preview)))

(provide 'office-reader-print-test)
;;; office-reader-print-test.el ends here
