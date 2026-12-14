;;; office-reader-print.el --- Print documents through Emacs' lpr settings -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-print' prints the document of any format.  The engine makes
;; the PDF (the same page layout the view shows, with unsaved edits), a page
;; range keeps only the pages asked for, and the PDF goes to the printer with
;; the settings Emacs already has: `lpr-command' (lp or lpr), `lpr-switches'
;; and `printer-name'.  Copies use the command's own switch (-n for lp, -#
;; for lpr).  An EPUB has no page layout, so its text is printed with
;; `lpr-region' as it is.
;;
;; `office-reader-print-preview' makes the same PDF and opens it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'lpr)
(require 'office-reader-core)
(require 'office-reader-formats)
(require 'office-reader-commands)

(declare-function office-reader-pdf-dyn-open "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-page-count "office-reader-pdf-dyn")

(defgroup office-reader-print nil
  "Printing office documents."
  :group 'office-reader
  :prefix "office-reader-print-")

(defconst office-reader-print--entries
  '((hwp . hwp-pdf) (word . word-pdf) (grid . grid-pdf) (deck . deck-pdf) (pdf . pdf-copy) (photo . photo-pdf) (vector . vector-pdf))
  "Registry entry that makes the print PDF of each format.")

(defun office-reader-print--copies-switches (copies)
  "Switches asking `lpr-command' for COPIES copies."
  (when (> copies 1)
    (list (if (equal (file-name-nondirectory lpr-command) "lp") "-n" "-#")
          (number-to-string copies))))

(defun office-reader-print--printer-switches ()
  "Switches naming `printer-name', or nil for the default printer."
  (when (and (stringp printer-name) (not (string-empty-p printer-name)))
    (list lpr-printer-switch printer-name)))

(defun office-reader-print--command-line (file copies)
  "The program and arguments that print FILE in COPIES copies, as a list."
  (when (or (null lpr-command) (string-empty-p lpr-command))
    (user-error "No print command: set `lpr-command' (lp or lpr)"))
  (append (list lpr-command)
          (if (listp lpr-switches) lpr-switches (list lpr-switches))
          (office-reader-print--printer-switches)
          (office-reader-print--copies-switches copies)
          (list file)))

(defun office-reader-print-send (file &optional copies)
  "Send the PDF FILE to the printer `lpr-command' and `printer-name' name.
COPIES defaults to one.  Signal a `user-error' with the command's output when
it fails."
  (let* ((line (office-reader-print--command-line file (or copies 1)))
         (out (generate-new-buffer " *office-reader-print*"))
         status)
    (unwind-protect
        (progn
          (setq status (condition-case err
                           (apply #'call-process (car line) nil out nil (cdr line))
                         (file-missing
                          (user-error "Print command %s not found: set `lpr-command'"
                                      (car line)))
                         (error (user-error "Print command %s failed: %s" (car line)
                                            (error-message-string err)))))
          (unless (eql status 0)
            (user-error "%s failed (status %s): %s" (car line) status
                        (string-trim (with-current-buffer out (buffer-string))))))
      (kill-buffer out))))

(defun office-reader-print-pdf (file &optional pages options)
  "Write the document to FILE as a PDF made for printing, and return FILE.
PAGES is a range such as \"1-3,5\" (blank for all); OPTIONS are the options of
the format's PDF writer in `office-reader-save-formats' (the sheets of a
workbook, the layout of a presentation).  An EPUB has no PDF."
  (office-reader--require-doc)
  (let ((entry (alist-get office-reader-format office-reader-print--entries)))
    (unless entry
      (user-error "%s documents have no PDF to print; use the text print"
                  office-reader-format))
    (if (string-blank-p (or pages ""))
        (office-reader-save-format-write (office-reader-save-format-get entry) file options)
      (let ((whole (make-temp-file "office-reader-print-whole-" nil ".pdf")))
        (unwind-protect
            (progn
              (office-reader-save-format-write (office-reader-save-format-get entry) whole options)
              (office-reader-formats-call-with-pdf
               whole
               (lambda (doc)
                 (office-reader-formats-pdf-extract
                  whole file
                  (office-reader-formats-parse-pages pages (office-reader-pdf-dyn-page-count doc))))))
          (delete-file whole))))
    file))

(defun office-reader-print-send-async (file copies callback errback)
  "Send the PDF FILE to the printer without waiting for the print command.
CALLBACK is called when it succeeds, ERRBACK with the message when it fails."
  (let* ((line (office-reader-print--command-line file copies))
         (out (generate-new-buffer " *office-reader-print*")))
    (condition-case nil
        (make-process
         :name "office-reader-print" :buffer out :command line :noquery t
         :connection-type 'pipe
         :sentinel
         (lambda (process _event)
           (when (and (not (process-live-p process)) (buffer-live-p out))
             (let ((status (process-exit-status process))
                   (text (string-trim (with-current-buffer out (buffer-string)))))
               (kill-buffer out)
               (if (eql status 0)
                   (funcall callback)
                 (funcall errback (format "%s failed (status %s): %s" (car line) status text)))))))
      (file-missing
       (kill-buffer out)
       (user-error "Print command %s not found: set `lpr-command'" (car line))))))

(defun office-reader-print--pdf-async (file pages options callback errback)
  "Make the print PDF of the document in FILE in the background.
PAGES and OPTIONS are as for `office-reader-print-pdf'.  CALLBACK is called
when FILE is ready, ERRBACK with the message when it cannot be made.  A page
range is cut from the whole PDF once it is written."
  (office-reader--require-doc)
  (let ((id (or (alist-get office-reader-format office-reader-print--entries)
                (user-error "%s documents have no PDF to print; use the text print"
                            office-reader-format))))
    (if (string-blank-p (or pages ""))
        (office-reader-formats-save-async id file options (lambda (_files) (funcall callback)) errback)
      (let* ((whole (make-temp-file "office-reader-print-whole-" nil ".pdf"))
             (job (office-reader-formats-save-async
                   id whole options
                   (lambda (_files)
                     (unwind-protect
                         (condition-case err
                             (progn
                               (office-reader-formats-call-with-pdf
                                whole
                                (lambda (doc)
                                  (office-reader-formats-pdf-extract
                                   whole file
                                   (office-reader-formats-parse-pages
                                    pages (office-reader-pdf-dyn-page-count doc)))))
                               (funcall callback))
                           (error (funcall errback (error-message-string err))))
                       (when (file-exists-p whole) (delete-file whole))))
                   (lambda (message)
                     (when (file-exists-p whole) (delete-file whole))
                     (funcall errback message)))))
        (when (office-reader-job-p job)
          (let ((prev-cleanup (office-reader-job-cleanup-fn job)))
            (setf (office-reader-job-cleanup-fn job)
                  (lambda ()
                    (when prev-cleanup (funcall prev-cleanup))
                    (when (and (eq (office-reader-job-state job) 'cancelled)
                               (file-exists-p whole))
                      (ignore-errors (delete-file whole)))))))
        job))))

(defun office-reader-print--read-options ()
  "Ask for the options of the format's PDF writer when a prefix argument asks."
  (when current-prefix-arg
    (when-let* ((id (alist-get office-reader-format office-reader-print--entries)))
      (office-reader-formats--read-options (office-reader-save-format-get id)))))

(defun office-reader-print--target-name ()
  "Where the job goes, for the confirmation."
  (if (and (stringp printer-name) (not (string-empty-p printer-name)))
      printer-name
    "the default printer"))

(defun office-reader-print--text (copies)
  "Print the text of the open EPUB in COPIES copies with `lpr-region'."
  (let ((lpr-switches (append (if (listp lpr-switches) lpr-switches (list lpr-switches))
                              (office-reader-print--copies-switches copies))))
    (let ((text (office-reader-formats-epub-text)))
      (with-temp-buffer
        (insert text)
        (lpr-region (point-min) (point-max))))))

(defun office-reader-print--in-background (pdf pages copies options)
  "Make PDF in the background, then hand it to the printer; delete it afterwards."
  (let ((name (buffer-name))
        (job nil))
    (condition-case err
        (progn
          (setq job
                (office-reader-print--pdf-async
                 pdf pages options
                 (lambda ()
                   (condition-case err
                       (office-reader-print-send-async
                        pdf copies
                        (lambda ()
                          (when (file-exists-p pdf) (delete-file pdf))
                          (message "Sent %s to %s" name (office-reader-print--target-name)))
                        (lambda (message)
                          (when (file-exists-p pdf) (delete-file pdf))
                          (display-warning 'office-reader (format "Print failed: %s" message))))
                     (error (when (file-exists-p pdf) (delete-file pdf))
                            (signal (car err) (cdr err)))))
                 (lambda (_message) (when (file-exists-p pdf) (delete-file pdf)))))
          (when (office-reader-job-p job)
            (let ((prev-cleanup (office-reader-job-cleanup-fn job)))
              (setf (office-reader-job-cleanup-fn job)
                    (lambda ()
                      (when prev-cleanup (funcall prev-cleanup))
                      (when (and (eq (office-reader-job-state job) 'cancelled)
                                 (file-exists-p pdf))
                        (ignore-errors (delete-file pdf)))))))
          job)
      (error (when (file-exists-p pdf) (delete-file pdf))
             (signal (car err) (cdr err))))))

(defun office-reader-print-in-background (&optional pages copies options)
  "Print the document like `office-reader-print' without blocking Emacs.
The text of an EPUB goes to the printer at once."
  (office-reader--require-doc)
  (if (eq office-reader-format 'epub)
      (office-reader-print pages copies options)
    (office-reader-print--in-background
     (make-temp-file "office-reader-print-" nil ".pdf") pages (max 1 (truncate (or copies 1))) options)))

;;;###autoload
(defun office-reader-print (&optional pages copies options)
  "Print the document with the printer Emacs is set up for.
PAGES (a range like \"1-3,5\", blank for all) and COPIES are asked for
interactively, as is confirmation naming the printer.  With a prefix
argument also answer the options of the PDF (which sheets, which
presentation layout).  The printer comes from `printer-name', the program
from `lpr-command' and `lpr-switches'."
  (interactive
   (list (unless (eq office-reader-format 'epub)
           (read-string "Pages (e.g. 1-3,5; blank for all): "))
         (read-number "Copies: " 1)
         (office-reader-print--read-options)))
  (office-reader--require-doc)
  (let ((copies (max 1 (truncate (or copies 1)))))
    (if (eq office-reader-format 'epub)
        (progn
          (unless (string-blank-p (or pages ""))
            (user-error "A page range does not apply to the text of an EPUB"))
          (office-reader-print--text copies)
          (message "Sent the text of %s to %s" (buffer-name) (office-reader-print--target-name)))
      (let ((pdf (make-temp-file "office-reader-print-" nil ".pdf")))
        (if (called-interactively-p 'any)
            (office-reader-print--in-background pdf pages copies options)
          (unwind-protect
              (progn
                (office-reader-print-pdf pdf pages options)
                (office-reader-print-send pdf copies)
                (message "Sent %s to %s" (buffer-name) (office-reader-print--target-name)))
            (delete-file pdf)))))))

;;;###autoload
(defun office-reader-print-preview (&optional pages options)
  "Open the PDF that `office-reader-print' would send, to look at it first.
PAGES and OPTIONS as for `office-reader-print'.  The PDF is a temporary file."
  (interactive
   (list (unless (eq office-reader-format 'epub)
           (read-string "Pages (e.g. 1-3,5; blank for all): "))
         (office-reader-print--read-options)))
  (office-reader--require-doc)
  (let ((pdf (make-temp-file (format "%s-preview-"
                                     (if buffer-file-name
                                         (file-name-base buffer-file-name)
                                       "document"))
                             nil ".pdf")))
    (if (called-interactively-p 'any)
        (office-reader-print--pdf-async
         pdf pages options (lambda () (find-file pdf)) (lambda (_message) (delete-file pdf)))
      (office-reader-print-pdf pdf pages options)
      (find-file pdf))))

(defconst office-reader-print--command-ids
  '((hwp "file:print") (word "file.print") (grid "file.print") (pdf "print.dialog"))
  "Catalog ids of Print per format; each runs `office-reader-print'.")

(defconst office-reader-print--preview-ids
  '((grid "file.printPreview"))
  "Catalog ids of Print Preview per format.")

(defun office-reader-print--install (format)
  "Make FORMAT's Print rows run `office-reader-print'."
  (dolist (id (cdr (assq format office-reader-print--command-ids)))
    (setf (alist-get id (alist-get format office-reader-engine-overrides) nil nil #'equal)
          #'office-reader-print))
  (dolist (id (cdr (assq format office-reader-print--preview-ids)))
    (setf (alist-get id (alist-get format office-reader-engine-overrides) nil nil #'equal)
          #'office-reader-print-preview)))

(dolist (format '(hwp word grid pdf))
  (with-eval-after-load (intern (format "office-reader-%s" format))
    (office-reader-print--install format)))

(provide 'office-reader-print)
;;; office-reader-print.el ends here
