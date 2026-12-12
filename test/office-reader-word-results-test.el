;;; office-reader-word-results-test.el --- What Word commands answer  -*- lexical-binding: t; -*-

;; Table of contents, mail merge preview, compare, word count in the mode line
;; and render options (dark page, paper colour, read mode page colour).

(require 'ert)
(require 'cl-lib)
(require 'office-reader-word-test)
(require 'office-reader-word-panes-test)

(defvar image-types)

(defun orwr-test--messages (thunk)
  "The messages THUNK printed, as a list of strings."
  (let ((messages nil))
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (when fmt (push (apply #'format fmt args) messages)))))
      (funcall thunk))
    (nreverse messages)))

(ert-deftest orwr-table-of-contents-says-how-many-headings ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (let ((messages (orwr-test--messages (lambda () (office-reader-execute "references.toc" '())))))
      (should (cl-some (lambda (m) (string-match-p "Table of contents: 5 headings" m)) messages)))
    (should (string-prefix-p "Contents" (orw-test--text)))))

(ert-deftest orwr-mail-merge-preview-shows-the-record-in-the-mode-line ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (office-reader-execute "mailings.start" '(:kind "letters"))
    (office-reader-execute "mailings.recipients" '(:csv "name,city\nAnn,Seoul\nBo,Busan"))
    (let ((messages (orwr-test--messages
                     (lambda ()
                       (office-reader-execute "mailings.preview")
                       (office-reader-execute "mailings.next")))))
      (should (cl-some (lambda (m) (string-match-p "Mail merge preview: record 2/2" m)) messages)))
    (should (string-match-p "words.* record 2/2"
                            (office-reader-backend-status 'word office-reader--doc)))
    (should (string-match-p "2 records, every field is known"
                            (car (orwr-test--messages
                                  (lambda () (office-reader-execute "mailings.checkErrors"))))))))

(ert-deftest orwr-finish-and-merge-saves-the-merged-document ()
  (orw-test--require-module)
  (let* ((file (orw-test--copy "sample.docx"))
         (target (expand-file-name "merged.docx" (file-name-directory file))))
    (orw-test--visiting file
      (office-reader-toggle-read-only)
      (office-reader-execute "mailings.start" '(:kind "letters"))
      (office-reader-execute "mailings.recipients" '(:csv "name\nAnn\nBo"))
      (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) target))
                ((symbol-function 'y-or-n-p) #'ignore))
        (let ((messages (orwr-test--messages #'office-reader-word-mailings-finish)))
          (should (cl-some (lambda (m) (string-match-p "Merged 2 records into .*merged.docx" m)) messages))))
      (should (file-exists-p target)))))

(ert-deftest orwr-compare-reports-the-changes-and-opens-the-reviewing-pane ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (let ((messages (orwr-test--messages
                     (lambda ()
                       (office-reader-execute "review.compare"
                                              '(:text "Report Title changed\nSubtitle or date"))))))
      (should (cl-some (lambda (m) (string-match-p "Compared: [0-9]+ changes" m)) messages)))
    (let ((pane (office-reader-word-pane--find 'changes)))
      (should (and pane (get-buffer-window pane)))
      (should (> (length (orwp-test--ids pane)) 5)))))

(ert-deftest orwr-mode-line-shows-the-word-count ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader--refresh-status (current-buffer))
    (should (string-match-p "\\`[0-9]+ words en-US" office-reader--status))
    (should (string-match-p "P1/[0-9]+ .*[0-9]+ words en-US" (office-reader--mode-line)))))

(ert-deftest orwr-paper-colour-and-read-mode-recolour-the-page ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (office-reader-toggle-read-only)
    (let ((white (office-reader-backend-render-page 'word office-reader--doc 0 0.5 0 nil)))
      (office-reader-execute "view.paperColor" '(:value "green"))
      (let ((green (office-reader-backend-render-page 'word office-reader--doc 0 0.5 0 nil)))
        (should-not (equal (cdr white) (cdr green)))
        (should (equal (cdr (office-reader--render-data 0 0.5 0 nil 1.0)) (cdr green))))
      (office-reader-execute "view.paperColor" '(:value "document"))
      (should (equal (cdr (office-reader-backend-render-page 'word office-reader--doc 0 0.5 0 nil))
                     (cdr white)))
      (let ((dark (office-reader-backend-render-page 'word office-reader--doc 0 0.5 0 t)))
        (should-not (equal (cdr dark) (cdr white)))))))

(ert-deftest orwr-read-mode-page-colour-redraws-the-cached-page ()
  (orw-test--require-module)
  (orw-test--visiting (orw-test--copy "sample.docx")
    (let ((before (cdr (office-reader--render-data 0 0.5 0 nil 1.0))))
      (office-reader-execute "view.readMode")
      (office-reader-execute "view.readPageColor" '(:value "sepia"))
      (should-not (equal (cdr (office-reader--render-data 0 0.5 0 nil 1.0)) before)))))

(provide 'office-reader-word-results-test)
;;; office-reader-word-results-test.el ends here
