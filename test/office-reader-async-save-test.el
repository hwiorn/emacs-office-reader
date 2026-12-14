;;; office-reader-async-save-test.el --- Saving without freezing Emacs  -*- lexical-binding: t; -*-

;;; Commentary:

;; A save of a large workbook runs as a background job: `save-buffer' returns
;; at once, timers keep running, and the file appears when the worker ends.
;; The tests drive real documents through `find-file' and `save-buffer' with
;; `noninteractive' bound to nil around the save (batch Emacs saves
;; synchronously by design).  Module tests skip when a module is not built
;; unless OFFICE_READER_REQUIRE_MODULES lists it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-grid)
(require 'office-reader-word)
(require 'office-reader-deck)
(require 'office-reader-jobs)
(require 'office-reader-print)
(require 'office-reader-grid-import)
(require 'office-reader-org-export)
(require 'office-reader-org-template)
(require 'office-reader-org-template-util)
(require 'office-reader-dired-actions)
(require 'office-reader-api)

(defvar image-types)

(defconst oras--fixtures
  (expand-file-name "fixtures/" (file-name-directory (or load-file-name buffer-file-name))))

(defconst oras--rows 120000 "Rows of the large workbook.")

(defun oras--require-module (format)
  "Load FORMAT's module, or skip unless OFFICE_READER_REQUIRE_MODULES lists it."
  (let ((ready (or (featurep (intern (format "office-reader-%s-dyn" format)))
                   (office-reader-module-path format))))
    (if (member (symbol-name format)
                (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip (format "office-reader-%s-dyn is not built" format))))
    (office-reader-require-module format)))

(defvar oras--large nil "Path of the shared large workbook, built on first use.")

(defun oras--large-workbook ()
  "A fresh copy of a workbook with `oras--rows' rows, in its own folder."
  (unless (and oras--large (file-exists-p oras--large))
    (let ((csv (make-temp-file "oras-large" nil ".csv"))
          (xlsx (make-temp-file "oras-large" nil ".xlsx")))
      (with-temp-file csv
        (dotimes (i oras--rows)
          (insert (format "%d,%s,%d,name %d\n" i (md5 (number-to-string i)) (* i 3) i))))
      (office-reader-grid-dyn-save (office-reader-grid-dyn-open csv) xlsx "xlsx")
      (delete-file csv)
      (setq oras--large xlsx)))
  (let* ((dir (make-temp-file "oras" t))
         (copy (expand-file-name "large.xlsx" dir)))
    (copy-file oras--large copy)
    copy))

(defmacro oras--visiting (file &rest body)
  "Visit FILE in edit mode, run BODY there, then discard the buffer and its jobs."
  (declare (indent 1))
  `(let* ((large-file-warning-threshold nil)
          (office-reader-jobs-notify nil)
          (buf (find-file ,file)))
     (unwind-protect
         (with-current-buffer buf
           (office-reader-toggle-read-only 1)
           ,@body)
       (when (buffer-live-p buf)
         (with-current-buffer buf
           (dolist (job (office-reader-jobs-buffer-jobs))
             (ignore-errors (office-reader-jobs-cancel job)))
           (dolist (job (office-reader-jobs-buffer-jobs))
             (office-reader-jobs-wait job 30))
           (set-buffer-modified-p nil))
         (kill-buffer buf)))))

(defmacro oras--without-display (&rest body)
  "Run BODY as on a graphic display: batch Emacs shows no images, the engine still draws."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
             ((symbol-function 'image-type-available-p)
              (lambda (type) (memq type '(png svg))))
             ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
     (let ((image-types (append '(png svg) (bound-and-true-p image-types))))
       ,@body)))

(defun oras--edit (cell text)
  "Type TEXT into CELL of the grid buffer through the engine."
  (office-reader-execute "cell.set" (list :cell cell :input text)))

(defun oras--cell (file cell)
  "The input of CELL of the first sheet of the workbook FILE, read fresh from disk."
  (let ((doc (office-reader-grid-dyn-open file)))
    (plist-get (json-parse-string (office-reader-grid-dyn-cell-get doc cell nil)
                                  :object-type 'plist :null-object nil)
               :input)))

(defun oras--save-in-session ()
  "`save-buffer' as an interactive session does it, and the seconds it took."
  (let ((started (float-time)))
    (let ((noninteractive nil))
      (save-buffer))
    (- (float-time) started)))

(defun oras--temp-files (file)
  "Temporary files left beside FILE by a write."
  (directory-files (file-name-directory file) nil "\\.tmp\\'\\|office-reader-safety"))

(defun oras--save-job ()
  "The unfinished job of the current buffer."
  (car (office-reader-jobs-buffer-jobs)))

;;;; Grid

(ert-deftest oras-save-returns-at-once-and-emacs-keeps-running ()
  (oras--require-module 'grid)
  (let ((file (oras--large-workbook)) (ticks 0))
    (oras--visiting file
      (oras--edit "A1" "changed")
      (should (buffer-modified-p))
      (let* ((timer (run-with-timer 0 0.01 (lambda () (cl-incf ticks))))
             (elapsed (unwind-protect (oras--save-in-session) (ignore))))
        (unwind-protect
            (let ((job (oras--save-job)))
              (should job)
              (should (memq (office-reader-job-state job) '(running queued)))
              (should (< elapsed 0.25))
              ;; The buffer stays modified until the file is written.
              (should (buffer-modified-p))
              (let ((before ticks))
                (should (eq (office-reader-jobs-wait job 60) 'done))
                (should (> ticks before)))
              (should-not (buffer-modified-p))
              (should (verify-visited-file-modtime (current-buffer))))
          (cancel-timer timer))))
    (should (equal (oras--cell file "A1") "changed"))
    (should (equal (oras--cell file "A120000") "119999"))
    (should-not (oras--temp-files file))))

(ert-deftest oras-an-edit-made-while-saving-is-not-in-the-file-and-stays-modified ()
  (oras--require-module 'grid)
  (let ((file (oras--large-workbook)))
    (oras--visiting file
      (oras--edit "A1" "before")
      (oras--save-in-session)
      (let ((job (oras--save-job)))
        (oras--edit "A1" "after")
        (should (eq (office-reader-jobs-wait job 60) 'done)))
      (should (buffer-modified-p))
      (should (equal (oras--cell file "A1") "before"))
      ;; The next save writes the newer state.
      (oras--save-in-session)
      (office-reader-jobs-wait (oras--save-job) 60)
      (should-not (buffer-modified-p))
      (should (equal (oras--cell file "A1") "after")))))

(ert-deftest oras-cancelling-a-save-leaves-the-file-as-it-was ()
  (oras--require-module 'grid)
  (let* ((file (oras--large-workbook))
         (before (with-temp-buffer (set-buffer-multibyte nil)
                                   (insert-file-contents-literally file)
                                   (md5 (current-buffer)))))
    (oras--visiting file
      (oras--edit "A1" "never saved")
      (oras--save-in-session)
      (let ((job (oras--save-job)))
        (office-reader-jobs-cancel job)
        (should (memq (office-reader-jobs-wait job 60) '(cancelled done))))
      (let ((state (office-reader-job-state (car office-reader-jobs--all))))
        (if (eq state 'cancelled)
            (progn
              (should (buffer-modified-p))
              (should (equal before (with-temp-buffer (set-buffer-multibyte nil)
                                                      (insert-file-contents-literally file)
                                                      (md5 (current-buffer))))))
          ;; The worker was past its last check: the save completed whole.
          (should (equal (oras--cell file "A1") "never saved"))))
      (should-not (oras--temp-files file)))))

(ert-deftest oras-a-failed-write-reports-and-leaves-no-temporary-file ()
  (oras--require-module 'grid)
  (let* ((file (oras--large-workbook))
         (dir (file-name-directory file))
         (messages nil))
    (oras--visiting file
      (oras--edit "A1" "lost")
      (unwind-protect
          (progn
            (set-file-modes dir #o555)
            (cl-letf (((symbol-function 'message)
                       (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
              (oras--save-in-session)
              (let ((job (oras--save-job)))
                (should (eq (office-reader-jobs-wait job 60) 'failed))
                (should (string-match-p "cannot create a temporary file" (office-reader-job-error job)))))
            (should (cl-some (lambda (m) (string-match-p "Save large.xlsx failed" m)) messages))
            (should (buffer-modified-p)))
        (set-file-modes dir #o755))
      (should-not (oras--temp-files file))
      (should-not (equal (oras--cell file "A1") "lost")))))

(ert-deftest oras-two-quick-saves-of-one-file-queue ()
  (oras--require-module 'grid)
  (let ((file (oras--large-workbook)))
    (oras--visiting file
      (oras--edit "A1" "one")
      (oras--save-in-session)
      (oras--edit "A1" "two")
      (oras--save-in-session)
      (let ((jobs (reverse (office-reader-jobs-buffer-jobs))))
        (should (= (length jobs) 2))
        (should (equal (mapcar #'office-reader-job-state jobs) '(running queued)))
        (dolist (job jobs) (should (eq (office-reader-jobs-wait job 60) 'done))))
      (should-not (buffer-modified-p))
      (should (equal (oras--cell file "A1") "two")))))

(ert-deftest oras-killing-emacs-asks-while-a-save-runs ()
  (oras--require-module 'grid)
  (let ((file (oras--large-workbook)) (asked nil))
    (oras--visiting file
      (oras--edit "A1" "x")
      (oras--save-in-session)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (setq asked prompt) nil)))
        (should-not (run-hook-with-args-until-failure 'kill-emacs-query-functions)))
      (should (string-match-p "Save large.xlsx" asked))
      (office-reader-jobs-wait (oras--save-job) 60))))

(ert-deftest oras-batch-emacs-saves-synchronously ()
  (oras--require-module 'grid)
  (should noninteractive)
  (let ((file (oras--large-workbook)))
    (oras--visiting file
      (oras--edit "A1" "sync")
      (save-buffer)
      (should-not (office-reader-jobs-buffer-jobs))
      (should-not (buffer-modified-p)))
    (should (equal (oras--cell file "A1") "sync"))))

(ert-deftest oras-the-switches-make-a-save-synchronous ()
  (oras--require-module 'grid)
  (let ((file (oras--large-workbook)))
    (oras--visiting file
      (oras--edit "A1" "off")
      (let ((office-reader-async-save nil))
        (oras--save-in-session))
      (should-not (office-reader-jobs-buffer-jobs))
      (should-not (buffer-modified-p))
      (oras--edit "A1" "bound")
      (let ((office-reader-synchronous t))
        (oras--save-in-session))
      (should-not (office-reader-jobs-buffer-jobs))
      (should (equal (oras--cell file "A1") "bound")))))

(ert-deftest oras-a-save-keeps-the-file-permissions ()
  (oras--require-module 'grid)
  (let ((file (oras--large-workbook)))
    (set-file-modes file #o640)
    (oras--visiting file
      (oras--edit "A1" "perm")
      (oras--save-in-session)
      (office-reader-jobs-wait (oras--save-job) 60))
    (should (= (file-modes file) #o640))))

(ert-deftest oras-a-csv-saves-in-the-background-too ()
  (oras--require-module 'grid)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "table.csv" dir)))
    (with-temp-file file (insert "a,b\n1,2\n"))
    (oras--visiting file
      (oras--edit "A2" "9")
      (oras--save-in-session)
      (let ((job (oras--save-job)))
        (should job)
        (should (eq (office-reader-jobs-wait job 30) 'done)))
      (should-not (buffer-modified-p)))
    (should (string-match-p "^9,2$" (with-temp-buffer (insert-file-contents file) (buffer-string))))))

;;;; Word and deck

(ert-deftest oras-a-word-document-saves-in-the-background ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (office-reader-insert-text "ASYNCMARK ")
        (should (buffer-modified-p))
        (oras--save-in-session)
        (let ((job (oras--save-job)))
          (should job)
          (should (eq (office-reader-jobs-wait job 30) 'done)))
        (should-not (buffer-modified-p))))
    (should (string-match-p "ASYNCMARK"
                            (office-reader-word-dyn-text (office-reader-word-dyn-open file))))
    (should-not (oras--temp-files file))))

(ert-deftest oras-a-deck-saves-in-the-background ()
  (oras--require-module 'deck)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.pptx" dir)))
    (copy-file (expand-file-name "deck/sample.pptx" oras--fixtures) file)
    (let ((count (office-reader-deck-dyn-slide-count (office-reader-deck-dyn-open file))))
      (oras--without-display
        (oras--visiting file
          (office-reader-execute "slide.duplicate" (list :index 0))
          (should (buffer-modified-p))
          (oras--save-in-session)
          (let ((job (oras--save-job)))
            (should job)
            (should (eq (office-reader-jobs-wait job 30) 'done)))
          (should-not (buffer-modified-p))))
      (should (= (office-reader-deck-dyn-slide-count (office-reader-deck-dyn-open file))
                 (1+ count))))))

(ert-deftest oras-save-as-to-another-name-saves-in-the-background ()
  (oras--require-module 'grid)
  (let* ((file (oras--large-workbook))
         (other (expand-file-name "other.xlsx" (file-name-directory file))))
    (oras--visiting file
      (oras--edit "A1" "moved")
      (let ((noninteractive nil))
        (office-reader-write-file other))
      (let ((job (oras--save-job)))
        (should job)
        (should (eq (office-reader-jobs-wait job 60) 'done)))
      (should (equal buffer-file-name other))
      (should-not (buffer-modified-p)))
    (should (equal (oras--cell other "A1") "moved"))))

(ert-deftest oras-failed-save-as-keeps-the-original-visited-file ()
  (oras--require-module 'grid)
  (let* ((file (oras--large-workbook))
         (ro-dir (make-temp-file "oras-ro-" t))
         (other (expand-file-name "denied.xlsx" ro-dir)))
    (set-file-modes ro-dir #o500)
    (unwind-protect
        (oras--visiting file
          (oras--edit "A1" "moved")
          (let ((noninteractive nil))
            (office-reader-write-file other))
          (when-let* ((job (oras--save-job)))
            (should (eq (office-reader-jobs-wait job 60) 'failed)))
          (should (equal buffer-file-name file))
          (should (buffer-modified-p)))
      (set-file-modes ro-dir #o700)
      (delete-directory ro-dir t))))

(provide 'office-reader-async-save-test)
;;; office-reader-async-save-test.el ends here

;;;; Save As and export through the registry

(defun oras--snapshot-dirs ()
  "Scratch snapshot folders currently in the temporary directory."
  (directory-files temporary-file-directory nil "\\`office-reader-snapshot-"))

(defun oras--export (id file &optional options)
  "`office-reader-formats-save-async' as an interactive session runs it.
Return the job and the list of files its callback was given (a cons cell
whose cdr is filled in when the job succeeds)."
  (let* ((got (list nil))
         (noninteractive nil)
         (job (office-reader-formats-save-async id file options
                                                (lambda (files) (setcar got files)))))
    (cons job got)))

(defun oras--magic (file n)
  "The first N bytes of FILE."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file nil 0 n)
    (buffer-string)))

(ert-deftest oras-a-word-export-with-unsaved-edits-runs-in-a-child-emacs ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (pdf (expand-file-name "out.pdf" dir))
         (before (oras--snapshot-dirs)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (office-reader-insert-text "EXPORTMARK ")
        (let* ((started (float-time))
               (run (oras--export 'word-pdf pdf))
               (took (- (float-time) started))
               (job (car run)))
          (should job)
          (should (< took 1.0))
          (should-not (file-exists-p pdf))
          (should (eq (office-reader-jobs-wait job 60) 'done))
          (should (equal (cadr run) (list pdf)))
          (should (equal (oras--magic pdf 5) "%PDF-"))
          ;; An export leaves the buffer on its own file with its unsaved edit.
          (should (buffer-modified-p))
          (should (equal buffer-file-name file)))))
    (should (equal (oras--snapshot-dirs) before))))

(ert-deftest oras-an-export-of-an-unmodified-document-reads-the-file-directly ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (pdf (expand-file-name "out.pdf" dir))
         (before (oras--snapshot-dirs)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (let ((run (oras--export 'word-pdf pdf)))
          (should (car run))
          (should (eq (office-reader-jobs-wait (car run) 60) 'done))
          (should (equal (oras--magic pdf 5) "%PDF-"))
          (should (equal (oras--snapshot-dirs) before)))))))

(ert-deftest oras-a-cancelled-export-writes-nothing-and-removes-its-scratch-copy ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (pdf (expand-file-name "out.pdf" dir))
         (before (oras--snapshot-dirs)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (office-reader-insert-text "X")
        (let ((job (car (oras--export 'word-pdf pdf))))
          (should job)
          (office-reader-jobs-cancel job)
          (should (eq (office-reader-jobs-wait job 30) 'cancelled))
          (should-not (file-exists-p pdf)))))
    (should (equal (oras--snapshot-dirs) before))))

(ert-deftest oras-save-as-docx-is-a-background-save-that-rebinds-the-buffer ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (copy (expand-file-name "renamed.docx" dir)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (office-reader-insert-text "SAVEASMARK ")
        (let* ((run (oras--export 'word-docx copy))
               (job (car run)))
          (should job)
          (should (eq (office-reader-jobs-wait job 30) 'done))
          (should (equal (cadr run) (list copy)))
          (should (equal buffer-file-name copy))
          (should-not (buffer-modified-p)))))
    (should (string-match-p "SAVEASMARK"
                            (office-reader-word-dyn-text (office-reader-word-dyn-open copy))))))

(ert-deftest oras-a-grid-export-to-ods-runs-in-the-background ()
  (oras--require-module 'grid)
  (let* ((file (oras--large-workbook))
         (ods (expand-file-name "out.ods" (file-name-directory file))))
    (oras--visiting file
      (oras--edit "A1" "changed")
      (let* ((started (float-time))
             (run (oras--export 'grid-ods ods))
             (took (- (float-time) started)))
        (should (car run))
        (should (< took 1.5))
        (office-reader-jobs-wait (car run) 120)
        (should (equal (list (office-reader-job-state (car run)) (office-reader-job-error (car run)))
                       '(done nil)))
        (should (equal (oras--magic ods 2) "PK"))
        (should (buffer-modified-p))))))

(ert-deftest oras-an-export-from-lisp-or-batch-is-synchronous ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (pdf (expand-file-name "out.pdf" dir))
         (files nil))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (should-not (office-reader-formats-save-async 'word-pdf pdf nil (lambda (f) (setq files f))))
        (should (equal files (list pdf)))
        (should (equal (oras--magic pdf 5) "%PDF-"))))))

(ert-deftest oras-options-a-child-cannot-read-keep-the-export-synchronous ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (pdf (expand-file-name "out.pdf" dir))
         (noninteractive nil))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (should-not (office-reader-formats--async-plan
                     (office-reader-save-format-get 'word-pdf) pdf
                     (list :pages (current-buffer))))))))

;;;; Print

(defun oras--stub-printer (dir)
  "A print command in DIR that keeps the PDF it is given as job.pdf."
  (let ((script (expand-file-name "lpstub" dir)))
    (with-temp-file script
      (insert "#!/bin/sh\nfor last; do :; done\ncp \"$last\" \"" dir "/job.pdf\"\n"))
    (set-file-modes script #o755)
    script))

(ert-deftest oras-interactive-print-makes-the-pdf-and-prints-in-the-background ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (lpr-command (oras--stub-printer dir))
         (lpr-switches nil)
         (printer-name nil)
         (job-pdf (expand-file-name "job.pdf" dir))
         (noninteractive nil))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (office-reader-insert-text "PRINTMARK ")
        (let ((started (float-time)))
          (cl-letf (((symbol-function 'called-interactively-p) (lambda (&rest _) t)))
            (office-reader-print nil 1))
          (should (< (- (float-time) started) 1.0)))
        (let ((deadline (+ (float-time) 60)))
          (while (and (not (file-exists-p job-pdf)) (< (float-time) deadline))
            (accept-process-output nil 0.05)))
        (should (equal (oras--magic job-pdf 5) "%PDF-"))
        (should (buffer-modified-p))))))

;;;; Import wizard

(defun oras--csv (dir rows)
  "A CSV of ROWS lines in DIR."
  (let ((file (expand-file-name "in.csv" dir)))
    (with-temp-file file
      (insert "id,name,amount\n")
      (dotimes (i rows) (insert (format "%d,name %d,%d\n" i i (* i 3)))))
    file))

(defun oras--finish-interactively (wizard)
  "Press Finish in WIZARD as a user does."
  (with-current-buffer wizard
    (let ((noninteractive nil))
      (cl-letf (((symbol-function 'called-interactively-p) (lambda (&rest _) t)))
        (office-reader-grid-import-finish)))))

(ert-deftest oras-the-import-wizard-builds-a-workbook-in-a-child-emacs ()
  (oras--require-module 'grid)
  (let* ((dir (make-temp-file "oras" t))
         (src (oras--csv dir 3000))
         (xlsx (expand-file-name "out.xlsx" dir))
         (wizard (office-reader-grid-import-text src))
         (office-reader-jobs-notify nil)
         (opened nil))
    (with-current-buffer wizard (office-reader-grid-import-set :output xlsx))
    (cl-letf (((symbol-function 'find-file) (lambda (f) (setq opened f))))
      (let ((started (float-time)))
        (oras--finish-interactively wizard)
        (should (< (- (float-time) started) 1.0))
        (should (buffer-live-p wizard))
        (let ((job (car (office-reader-jobs-buffer-jobs wizard))))
          (should job)
          (should (eq (office-reader-jobs-wait job 120) 'done)))
        (should (equal opened xlsx))
        (should-not (buffer-live-p wizard))))
    (let ((doc (office-reader-grid-dyn-open xlsx)))
      (should (equal (aref (aref (aref (aref (office-reader-grid-dyn-viewport doc 0 3000 0 1 1) 4) 0) 0) 0)
                     "2999")))))

(ert-deftest oras-a-failed-import-keeps-the-wizard-and-leaves-no-files ()
  (oras--require-module 'grid)
  (let* ((dir (make-temp-file "oras" t))
         (src (expand-file-name "empty.csv" dir))
         (wizard (progn (write-region "" nil src) (office-reader-grid-import-text src)))
         (office-reader-jobs-notify nil)
         (before (directory-files temporary-file-directory nil "\\`office-reader-import-")))
    (with-current-buffer wizard
      (office-reader-grid-import-set :output (expand-file-name "out.xlsx" dir)))
    (oras--finish-interactively wizard)
    (let ((job (car (office-reader-jobs-buffer-jobs wizard))))
      (should job)
      (office-reader-jobs-wait job 60)
      (should (eq (office-reader-job-state job) 'failed))
      (should (string-match-p "no rows" (office-reader-job-error job))))
    (should (buffer-live-p wizard))
    (should-not (file-exists-p (expand-file-name "out.xlsx" dir)))
    (should (equal (directory-files temporary-file-directory nil "\\`office-reader-import-") before))
    (kill-buffer wizard)))

(ert-deftest oras-the-import-wizard-fills-a-sheet-from-a-child-emacs ()
  (oras--require-module 'grid)
  (let* ((dir (make-temp-file "oras" t))
         (src (oras--csv dir 500))
         (file (expand-file-name "target.xlsx" dir))
         (office-reader-jobs-notify nil))
    (copy-file (expand-file-name "grid/multisheet.xlsx" oras--fixtures) file)
    (oras--visiting file
      (let ((wizard (office-reader-grid-import-text src (current-buffer))))
        (with-current-buffer wizard (office-reader-grid-import-set :cell "D5"))
        (oras--finish-interactively wizard)
        (let ((job (car (office-reader-jobs-buffer-jobs wizard))))
          (should job)
          (should (eq (office-reader-jobs-wait job 120) 'done)))
        (should-not (buffer-live-p wizard))
        (should (buffer-modified-p))
        (let ((cells (aref (office-reader-grid-dyn-viewport office-reader--doc 0 4 3 2 2) 4)))
          (should (equal (aref (aref (aref cells 0) 0) 0) "id"))
          (should (equal (aref (aref (aref cells 1) 1) 0) "name 0")))))))

;;;; Org export

(defmacro oras--with-org (text &rest body)
  "Run BODY in an Org buffer holding TEXT that visits a file in a temporary folder."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "oras" t))
          (org (expand-file-name "note.org" dir))
          (office-reader-jobs-notify nil)
          (noninteractive nil))
     (with-temp-file org (insert ,text))
     (with-current-buffer (find-file-noselect org)
       (unwind-protect (progn ,@body)
         (set-buffer-modified-p nil)
         (kill-buffer)))))

(ert-deftest oras-an-org-export-runs-in-a-child-emacs-from-a-copy-of-the-buffer ()
  (oras--require-module 'word)
  (oras--with-org "#+TITLE: Async note\n\n* Heading\nBody ORGMARK text.\n"
    (let* ((out (expand-file-name "note.docx" default-directory))
           (got nil)
           (started (float-time))
           (job (office-reader-org-export-to-file-async 'docx nil nil nil
                                                         (lambda (file) (setq got file)))))
      (should job)
      (should (< (- (float-time) started) 1.0))
      ;; Editing the buffer meanwhile does not change the export.
      (insert "EDITEDLATER")
      (should (eq (office-reader-jobs-wait job 60) 'done))
      (should (equal got out))
      (should (equal office-reader-org-export-last-files (list out)))
      (let ((text (office-reader-word-dyn-text (office-reader-word-dyn-open out))))
        (should (string-match-p "ORGMARK" text))
        (should-not (string-match-p "EDITEDLATER" text))))))

(ert-deftest oras-an-org-export-error-reaches-the-errback ()
  (oras--require-module 'word)
  (oras--with-org "#+TITLE: x\n\n#+INCLUDE: \"missing-file.org\"\n"
    (let* ((message nil)
           (job (office-reader-org-export-to-file-async 'docx nil nil nil nil
                                                         (lambda (m) (setq message m)))))
      (should job)
      (office-reader-jobs-wait job 60)
      (should (eq (office-reader-job-state job) 'failed))
      (should (stringp message))
      (should-not (file-exists-p (expand-file-name "note.docx" default-directory))))))

(ert-deftest oras-an-org-export-from-batch-or-for-the-visible-part-is-synchronous ()
  (oras--require-module 'word)
  (oras--with-org "#+TITLE: x\n\nBody.\n"
    (let ((got nil))
      (should-not (office-reader-org-export-to-file-async 'docx nil t nil (lambda (f) (setq got f))))
      (should (equal got (expand-file-name "note.docx" default-directory)))
      (should (file-exists-p got)))))

(ert-deftest oras-a-child-emacs-inherits-customized-variables ()
  (let ((office-reader-org-export-text-width 321))
    (should (member '(setq office-reader-org-export-text-width '321)
                    (office-reader-jobs--variable-forms))))
  (let ((office-reader-org-export-text-width (default-value 'office-reader-org-export-text-width)))
    (should-not (assq 'office-reader-org-export-text-width
                      (mapcar (lambda (form) (list (cadr form)))
                              (office-reader-jobs--variable-forms))))))

;;;; Org template merge

(ert-deftest oras-a-template-merge-runs-in-a-child-emacs ()
  (oras--require-module 'word)
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Tags: {{#tags}}[{{.}}] {{/tags}}done")
    (let* ((file (ort-test--org "t.org" "#+TEMPLATE: tpl.docx\n#+NAME: tags\n- x\n- y\n"))
           (office-reader-jobs-notify nil)
           (noninteractive nil)
           (got nil))
      (with-current-buffer (find-file-noselect file)
        (unwind-protect
            (let* ((started (float-time))
                   (job (office-reader-org-template-generate-async
                         nil nil nil (lambda (files) (setq got files)))))
              (should job)
              (should (< (- (float-time) started) 1.0))
              (should (eq (office-reader-jobs-wait job 60) 'done))
              (should (= (length got) 1))
              (should (string-prefix-p "Tags: [x] [y] done"
                                       (office-reader-word-dyn-text
                                        (office-reader-word-dyn-open (car got))))))
          (kill-buffer))))))

(ert-deftest oras-a-template-merge-in-batch-is-synchronous ()
  (oras--require-module 'word)
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Hello")
    (let ((file (ort-test--org "t.org" "#+TEMPLATE: tpl.docx\n")) (got nil))
      (with-current-buffer (find-file-noselect file)
        (unwind-protect
            (progn
              (should-not (office-reader-org-template-generate-async
                           nil nil nil (lambda (files) (setq got files))))
              (should (= (length got) 1))
              (should (file-exists-p (car got))))
          (kill-buffer))))))

;;;; Dired actions

(defmacro oras--as-command (&rest body)
  "Run BODY as if the commands in it were called from a live session."
  (declare (indent 0))
  `(let ((noninteractive nil) (office-reader-jobs-notify nil))
     (cl-letf (((symbol-function 'called-interactively-p) (lambda (&rest _) t)))
       ,@body)))

(defun oras--wait-idle (&optional seconds)
  "Wait until no job runs, at most SECONDS."
  (let ((deadline (+ (float-time) (or seconds 90))))
    (while (and (office-reader-jobs--running) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (should-not (office-reader-jobs--running))))

(ert-deftest oras-dired-convert-works-in-the-background ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (docx (expand-file-name "sample.docx" dir))
         (pdf (expand-file-name "sample.pdf" dir)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) docx)
    (let ((started (float-time)))
      (should-not (oras--as-command (office-reader-dired-convert (list docx) 'word-pdf)))
      (should (< (- (float-time) started) 1.0)))
    (should (office-reader-jobs--running))
    (oras--wait-idle)
    (should (equal (oras--magic pdf 5) "%PDF-"))))

(ert-deftest oras-dired-convert-of-a-batch-call-stays-synchronous ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (docx (expand-file-name "sample.docx" dir)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) docx)
    (should (equal (office-reader-dired-convert (list docx) 'word-pdf)
                   (list (expand-file-name "sample.pdf" dir))))))

(ert-deftest oras-dired-export-images-works-in-the-background ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (docx (expand-file-name "sample.docx" dir)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) docx)
    (should-not (oras--as-command (office-reader-dired-export-images (list docx) 400)))
    (oras--wait-idle)
    (should (directory-files (expand-file-name "sample-pages" dir) nil "\\.png\\'"))))

(ert-deftest oras-dired-org-export-works-in-the-background ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (org (expand-file-name "note.org" dir)))
    (with-temp-file org (insert "#+TITLE: Dired\n\n* Head\nDIREDMARK body.\n"))
    (should-not (oras--as-command (office-reader-dired-org-export (list org) 'docx)))
    (oras--wait-idle)
    (should-not (find-buffer-visiting org))
    (should (string-match-p "DIREDMARK"
                            (office-reader-word-dyn-text
                             (office-reader-word-dyn-open (expand-file-name "note.docx" dir)))))))

(ert-deftest oras-dired-print-sends-the-pdf-from-a-child-emacs ()
  (oras--require-module 'word)
  (oras--require-module 'pdf)
  (let* ((dir (make-temp-file "oras" t))
         (docx (expand-file-name "sample.docx" dir))
         (lpr-command (oras--stub-printer dir))
         (lpr-switches nil)
         (printer-name nil)
         (job-pdf (expand-file-name "job.pdf" dir)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) docx)
    (should-not (oras--as-command (office-reader-dired-print (list docx) 1)))
    (oras--wait-idle)
    (should (equal (oras--magic job-pdf 5) "%PDF-"))))

;;;; The automation API

(ert-deftest oras-the-api-saves-synchronously-even-in-a-live-session ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (noninteractive nil))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (office-reader-insert-text "APIMARK ")
        (let ((result (office-reader-api--guard
                        (office-reader-save)
                        (list :dirty (buffer-modified-p)))))
          (should-not (plist-get result :dirty))
          (should-not (office-reader-jobs-buffer-jobs))
          (should (string-match-p "APIMARK"
                                  (office-reader-word-dyn-text (office-reader-word-dyn-open file)))))))))

(ert-deftest oras-revert-drains-in-flight-async-save-before-reloading ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (file (expand-file-name "sample.docx" dir))
         (drained nil))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) file)
    (oras--without-display
      (oras--visiting file
        (cl-letf (((symbol-function 'office-reader-jobs-drain-key)
                   (lambda (key &optional _timeout) (push key drained))))
          (should (office-reader--confirm-revert t))
          (should (equal drained (list (file-truename file)))))))))

(ert-deftest oras-save-during-in-flight-async-save-as-writes-to-new-target ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (orig (expand-file-name "orig.docx" dir))
         (target (expand-file-name "target.docx" dir))
         (noninteractive nil))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) orig)
    (oras--without-display
      (oras--visiting orig
        (office-reader-insert-text "FIRSTEDIT ")
        (office-reader-write-file target)
        ;; Immediately edit again and save while async Save As is still in flight.
        (office-reader-insert-text "SECONDEDIT ")
        (office-reader-save)
        (oras--wait-idle)
        (should (equal (file-truename target) (file-truename buffer-file-name)))
        (should-not office-reader--pending-save-as)
        (let ((orig-text (office-reader-word-dyn-text (office-reader-word-dyn-open orig)))
              (new-text (office-reader-word-dyn-text (office-reader-word-dyn-open target))))
          (should-not (string-match-p "FIRSTEDIT" orig-text))
          (should-not (string-match-p "SECONDEDIT" orig-text))
          (should (string-match-p "FIRSTEDIT" new-text))
          (should (string-match-p "SECONDEDIT" new-text)))))))

(ert-deftest oras-interactive-write-file-refuses-overwrite-when-declined ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (orig (expand-file-name "orig.docx" dir))
         (existing (expand-file-name "existing.docx" dir)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) orig)
    (with-temp-file existing (insert "SENTINEL-EXISTING"))
    (oras--without-display
      (oras--visiting orig
        (office-reader-insert-text "UNSAVED ")
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) nil)))
          (should-error (office-reader-write-file existing t) :type 'user-error))
        (should (equal (file-truename orig) (file-truename buffer-file-name)))
        (should (buffer-modified-p))
        (with-temp-buffer
          (insert-file-contents existing)
          (should (equal (buffer-string) "SENTINEL-EXISTING")))))))

(ert-deftest oras-sync-save-aborts-when-preceding-async-save-as-failed ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (orig (expand-file-name "orig.docx" dir))
         (target (expand-file-name "target.docx" dir)))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) orig)
    (oras--without-display
      (oras--visiting orig
        (office-reader-insert-text "UNCOMMITTED ")
        ;; Simulate an in-flight async Save As to TARGET that fails without switching buffer-file-name.
        (setq office-reader--pending-save-as target)
        (cl-letf (((symbol-function 'office-reader-jobs-drain-key)
                   (lambda (_key &optional _timeout)
                     (setq office-reader--pending-save-as nil))))
          (should-error (office-reader--write-contents-sync) :type 'user-error))
        (should-not (string-match-p "UNCOMMITTED"
                                    (office-reader-word-dyn-text (office-reader-word-dyn-open orig))))))))

(ert-deftest oras-sync-write-file-clears-pending-async-save-as ()
  (oras--require-module 'word)
  (let* ((dir (make-temp-file "oras" t))
         (orig (expand-file-name "orig.docx" dir))
         (stale-target (expand-file-name "stale.docx" dir))
         (sync-target (expand-file-name "sync.docx" dir))
         (drained nil))
    (copy-file (expand-file-name "word/sample.docx" oras--fixtures) orig)
    (oras--without-display
      (oras--visiting orig
        (setq office-reader--pending-save-as stale-target)
        (let ((office-reader-synchronous t))
          (cl-letf (((symbol-function 'office-reader-jobs-drain-key)
                     (lambda (key &optional _timeout) (push key drained))))
            (office-reader-write-file sync-target)))
        (should-not office-reader--pending-save-as)
        (should (member (file-truename stale-target) drained))
        (should (equal (file-truename sync-target) (file-truename buffer-file-name)))
        (should (file-exists-p sync-target))))))
