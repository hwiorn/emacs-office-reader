;;; office-reader-dired-actions.el --- Dired commands on marked documents -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The commands of `office-reader-dired-mode' that work on the marked files
;; (the file at point when none is marked): convert, export pages as images,
;; print, merge and extract PDFs, Org export and template merge of Org files,
;; extract text, search across documents, list sidecars, open.  Each one is
;; also a function taking the files, so Lisp can call it without dired.
;; They reach the formats only through the registries (`office-reader-formats',
;; `office-reader-save-formats', the backend generics), so a format that
;; registers itself is covered.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'dired)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-formats)
(require 'office-reader-jobs)
(require 'office-reader-preview)
(require 'office-reader-dired-nav)

(declare-function office-reader-print "office-reader-print")
(declare-function office-reader-print-in-background "office-reader-print")
(declare-function office-reader-org-export-to-file-async "office-reader-org-export")
(declare-function office-reader-org-template-generate-async "office-reader-org-template")
(declare-function office-reader-org-export-to-file "office-reader-org-export")
(declare-function office-reader-org-template-generate "office-reader-org-template")
(declare-function office-reader-pdf-dyn-open "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-page-count "office-reader-pdf-dyn")
(declare-function office-reader-annotation-sidecar-candidates "office-reader-annotate")
(declare-function office-reader-formats-pdf-extract "office-reader-formats")
(defvar office-reader-org-export-formats)

(defcustom office-reader-dired-export-width 1600
  "Longer side, in pixels, of the page images the export writes.
See `office-reader-dired-export-images'."
  :type 'integer
  :group 'office-reader-dired)

(defcustom office-reader-dired-external-program
  (pcase system-type
    ('darwin "open")
    ('windows-nt "explorer")
    (_ "xdg-open"))
  "Program `office-reader-dired-open' runs to open files outside Emacs."
  :type 'string
  :group 'office-reader-dired)

;;;; Helpers

(defun office-reader-dired--documents (files)
  "The files of FILES that are documents of `office-reader-formats'."
  (cl-remove-if-not #'office-reader-preview-format-of files))

(defun office-reader-dired--marked (&optional predicate)
  "Marked files of the dired buffer, filtered by PREDICATE; signal when none match."
  (let ((files (cl-remove-if-not (or predicate #'office-reader-preview-format-of)
                                 (dired-get-marked-files))))
    (or files (user-error "No matching file is marked"))))

(defun office-reader-dired--in-document (file function)
  "Call FUNCTION in the buffer visiting FILE; kill the buffer when this opened it."
  (let* ((existing (find-buffer-visiting file))
         (buffer (or existing (find-file-noselect file))))
    (unwind-protect
        (with-current-buffer buffer
          (unless (derived-mode-p 'office-reader-mode)
            (user-error "%s did not open as an office-reader document" (file-name-nondirectory file)))
          (funcall function))
      (unless existing
        (when (buffer-live-p buffer)
          (with-current-buffer buffer (set-buffer-modified-p nil))
          (kill-buffer buffer))))))

(defun office-reader-dired--report (what files)
  "Say that WHAT wrote FILES and refresh the dired buffers of their folders."
  (dolist (dir (delete-dups (mapcar (lambda (f) (file-name-directory (expand-file-name f))) files)))
    (office-reader-dired-refresh-directory dir))
  (message "%s: %d file%s" what (length files) (if (= (length files) 1) "" "s"))
  files)

;;;; Background

(defun office-reader-dired--background-p (interactive)
  "Non-nil when a command run INTERACTIVE-ly should work in the background."
  (and interactive office-reader-async-save (not noninteractive) (not office-reader-synchronous)))

(defun office-reader-dired--gather (parts what)
  "A function to call with the files of each of PARTS background parts.
After the last part it reports WHAT and the files of all of them."
  (let ((pending parts) (all nil))
    (lambda (files)
      (setq all (append all files))
      (when (zerop (cl-decf pending))
        (office-reader-dired--report what all)))))

(defun office-reader-dired--child (label form callback errback)
  "Run FORM in a child Emacs as the job LABEL; CALLBACK gets its value."
  (office-reader-jobs-run
   label (lambda (job) (office-reader-jobs-run-emacs job form))
   :callback callback :errback (lambda (_message _job) (funcall errback))))

(defun office-reader-dired--child-form (&rest body)
  "A form for a child Emacs that loads this library and evaluates BODY."
  `(progn (require 'office-reader-dired-actions) ,@body))

(defun office-reader-dired--org-background (files what start)
  "Start START on each Org file of FILES in its buffer and report WHAT at the end.
START is called in the buffer with a callback of the files written and an
errback; the buffer is killed afterwards when this opened it."
  (when files
    (let ((gather (office-reader-dired--gather (length files) what)))
      (dolist (file files)
        (let* ((existing (find-buffer-visiting file))
               (buffer (or existing (find-file-noselect file))))
          (cl-flet ((done (files)
                      (unless existing (when (buffer-live-p buffer) (kill-buffer buffer)))
                      (funcall gather files)))
            (with-current-buffer buffer
              (funcall start (lambda (written) (done written)) (lambda (_message) (done nil))))))))))

;;;; Convert

(defun office-reader-dired--targets (format)
  "Registry entries a document of FORMAT can be converted to."
  (office-reader-save-formats-for format))

(defun office-reader-dired--read-targets (files)
  "Ask for the target of each format among FILES; return an alist FORMAT -> id."
  (cl-loop for format in (delete-dups (mapcar #'office-reader-preview-engine-of files))
           for entries = (office-reader-dired--targets format)
           collect (let* ((choices (mapcar (lambda (e) (cons (format "%s (%s)" (office-reader-save-format-name e)
                                                                   (office-reader-save-format-id e))
                                                           e))
                                           entries))
                          (name (completing-read (format "Convert %s files to: " format) choices nil t)))
                     (cons format (office-reader-save-format-id (cdr (assoc name choices)))))))

(defun office-reader-dired--output-name (file entry)
  "Where converting FILE through ENTRY writes: beside it, never over it."
  (let* ((ext (car (office-reader-save-format-extensions entry)))
         (base (file-name-sans-extension file))
         (out (concat base "." ext)))
    (if (file-equal-p out file) (concat base "-copy." ext) out)))

;;;###autoload
(defun office-reader-dired-convert (files targets &optional options overwrite)
  "Convert the documents FILES through the save-format registry.
TARGETS is a registry id, or an alist FORMAT -> id (a file whose format has
no entry is skipped).  OPTIONS are the writer options.  An existing output
is kept unless OVERWRITE; interactively it is asked.  Return the files written.
Run as a command, the conversion happens in the background (a child Emacs reads
the files from disk; a document open in a buffer is written from that buffer)
and the value is nil."
  (interactive (let ((files (office-reader-dired--marked)))
                 (list files (office-reader-dired--read-targets files) nil nil)))
  (let ((tasks (office-reader-dired--convert-tasks files targets overwrite (called-interactively-p 'any))))
    (if (and (office-reader-dired--background-p (called-interactively-p 'any))
             (office-reader-jobs-printable-p options))
        (progn (office-reader-dired--convert-background tasks options) nil)
      (let (written)
        (pcase-dolist (`(,file ,id ,out) tasks)
          (setq written
                (append written
                        (office-reader-dired--in-document
                         file (lambda () (office-reader-formats-save id out options))))))
        (office-reader-dired--report "Converted" written)))))

(defun office-reader-dired--convert-tasks (files targets overwrite ask)
  "The (FILE ID OUT) conversions to run; ASK before replacing an output."
  (let (tasks)
    (dolist (file files)
      (let* ((format (office-reader-preview-engine-of file))
             (id (if (listp targets) (alist-get format targets) targets))
             (entry (and id (office-reader-save-format-get id))))
        (when (and entry (eq (office-reader-save-format-format entry) format))
          (let ((out (office-reader-dired--output-name file entry)))
            (when (or (not (file-exists-p out)) overwrite
                      (and ask (y-or-n-p (format "Overwrite %s? " (file-name-nondirectory out)))))
              (push (list file id out) tasks))))))
    (nreverse tasks)))

(defun office-reader-dired--convert-background (tasks options)
  "Convert TASKS (see `office-reader-dired--convert-tasks') without blocking Emacs.
Documents open in a buffer are written from it, the rest by one child Emacs."
  (let* ((open (cl-remove-if-not (lambda (task) (find-buffer-visiting (car task))) tasks))
         (loose (cl-set-difference tasks open :test #'eq))
         (parts (+ (length open) (if loose 1 0))))
    (when (> parts 0)
      (let ((gather (office-reader-dired--gather parts "Converted")))
        (pcase-dolist (`(,file ,id ,out) open)
          (with-current-buffer (find-buffer-visiting file)
            (office-reader-formats-save-async id out options gather
                                              (lambda (_message) (funcall gather nil)))))
        (when loose
          (office-reader-dired--child
           (format "Convert %d file%s" (length loose) (if (cdr loose) "s" ""))
           (office-reader-dired--child-form
            `(let (written)
               (pcase-dolist (`(,file ,id ,out) ',loose)
                 (setq written
                       (append written
                               (office-reader-dired--in-document
                                file (lambda () (office-reader-formats-save id out ',options))))))
               written))
           gather (lambda () (funcall gather nil))))))))

;;;; Page images

;;;###autoload
(defun office-reader-dired-export-images (files &optional width)
  "Write every page of the documents FILES as a PNG into a folder beside each.
The folder is NAME-pages with page-001.png ...; WIDTH is the longer side in
pixels (`office-reader-dired-export-width').  Return the folders."
  (interactive (list (office-reader-dired--marked)
                     (and current-prefix-arg (read-number "Longer side in pixels: "
                                                          office-reader-dired-export-width))))
  (if (office-reader-dired--background-p (called-interactively-p 'any))
      (progn
        (office-reader-dired--child
         (format "Page images of %d file%s" (length files) (if (cdr files) "s" ""))
         (office-reader-dired--child-form `(office-reader-dired-export-images ',files ,width))
         (lambda (folders) (office-reader-dired--report "Page images in" folders))
         #'ignore)
        nil)
    (office-reader-dired--export-images-now files width)))

(defun office-reader-dired--export-images-now (files width)
  "Write the page images of FILES at WIDTH and wait; return the folders."
  (let (folders)
    (dolist (file files)
      (let* ((opened (office-reader-preview-open file))
             (folder (concat (file-name-sans-extension file) "-pages/"))
             (count (office-reader-preview-page-count opened)))
        (make-directory folder t)
        (dotimes (page count)
          (pcase-let ((`(,type . ,data)
                       (office-reader-preview-render file page (or width office-reader-dired-export-width)
                                                     opened)))
            (let ((coding-system-for-write 'binary))
              (with-temp-file (expand-file-name
                               (format "page-%03d.%s" (1+ page) (if (eq type 'jpeg) "jpg" type))
                               folder)
                (set-buffer-multibyte nil)
                (insert data)))))
        (push folder folders)))
    (office-reader-dired--report "Page images in" (nreverse folders))))

;;;; Print

;;;###autoload
(defun office-reader-dired-print (files &optional copies)
  "Print the documents FILES in COPIES copies with `office-reader-print'."
  (interactive (list (office-reader-dired--marked)
                     (read-number "Copies: " 1)))
  (require 'office-reader-print)
  (if (office-reader-dired--background-p (called-interactively-p 'any))
      (let* ((open (cl-remove-if-not #'find-buffer-visiting files))
             (loose (cl-set-difference files open :test #'equal)))
        (dolist (file open)
          (with-current-buffer (find-buffer-visiting file)
            (office-reader-print-in-background nil copies)))
        (when loose
          (office-reader-dired--child
           (format "Print %d document%s" (length loose) (if (cdr loose) "s" ""))
           (office-reader-dired--child-form `(office-reader-dired-print ',loose ,copies))
           (lambda (printed) (message "Printed %d document%s" (length printed)
                                      (if (= (length printed) 1) "" "s")))
           #'ignore))
        nil)
    (dolist (file files)
      (office-reader-dired--in-document file (lambda () (office-reader-print nil copies))))
    (message "Printed %d document%s" (length files) (if (= (length files) 1) "" "s"))
    files))

;;;; PDF merge and extract

(defun office-reader-dired--pdf-p (file)
  "Non-nil when FILE is a PDF."
  (eq (office-reader-preview-format-of file) 'pdf))

;;;###autoload
(defun office-reader-dired-merge-pdfs (files output)
  "Merge the PDFs FILES, in this order, into the new PDF OUTPUT."
  (interactive (let ((files (office-reader-dired--marked #'office-reader-dired--pdf-p)))
                 (list files (read-file-name "Merged PDF: " (file-name-directory (car files))
                                             nil nil "merged.pdf"))))
  (when (< (length files) 2)
    (user-error "Merging needs at least two PDFs"))
  (require 'office-reader-pdf)
  (office-reader-require-module 'pdf)
  (let* ((output (expand-file-name output))
         (doc (office-reader-pdf-dyn-open (car files))))
    (dolist (file (cdr files))
      (office-reader-formats--pdf-tool doc "page_insert_file" :path (expand-file-name file)
                                       :at (office-reader-pdf-dyn-page-count doc)))
    (office-reader-formats--pdf-tool doc "doc_save" :path output)
    (office-reader-dired--report "Merged" (list output))))

;;;###autoload
(defun office-reader-dired-extract-pages (file spec output)
  "Write the pages SPEC (\"1-3,5\") of the PDF FILE to the new PDF OUTPUT."
  (interactive (let ((file (or (dired-get-filename nil t) (user-error "No file at point"))))
                 (unless (office-reader-dired--pdf-p file) (user-error "%s is not a PDF" file))
                 (list file (read-string "Pages (e.g. 1-3,5): ")
                       (read-file-name "Extract to: " (file-name-directory file) nil nil
                                       (concat (file-name-base file) "-extract.pdf")))))
  (unless (office-reader-dired--pdf-p file) (user-error "%s is not a PDF" file))
  (require 'office-reader-pdf)
  (office-reader-require-module 'pdf)
  (let* ((total (office-reader-pdf-dyn-page-count (office-reader-pdf-dyn-open file)))
         (pages (office-reader-formats-parse-pages spec total)))
    (office-reader-dired--report
     "Extracted" (office-reader-formats-pdf-extract file (expand-file-name output) pages))))

;;;; Org files

(defun office-reader-dired--org-p (file)
  "Non-nil when FILE is an Org file."
  (string-match-p "\\.org\\'" file))

(defun office-reader-dired--org-formats ()
  "Names of the Org export formats."
  (require 'office-reader-org-export)
  (mapcar (lambda (f) (symbol-name (car f))) office-reader-org-export-formats))

;;;###autoload
(defun office-reader-dired-org-export (files format)
  "Export the Org FILES to FORMAT (a symbol of `office-reader-org-export-formats')."
  (interactive (let ((files (office-reader-dired--marked #'office-reader-dired--org-p)))
                 (list files (intern (completing-read "Export to: "
                                                      (office-reader-dired--org-formats) nil t)))))
  (require 'office-reader-org-export)
  (if (office-reader-dired--background-p (called-interactively-p 'any))
      (progn
        (office-reader-dired--org-background
         files "Exported"
         (lambda (callback errback)
           (office-reader-org-export-to-file-async
            format nil nil nil (lambda (file) (funcall callback (list file))) errback)))
        nil)
    (let (written)
      (dolist (file files)
        (let* ((existing (find-buffer-visiting file))
               (buffer (or existing (find-file-noselect file))))
          (unwind-protect
              (with-current-buffer buffer
                (push (office-reader-org-export-to-file format) written))
            (unless existing (kill-buffer buffer)))))
      (office-reader-dired--report "Exported" (nreverse written)))))

;;;###autoload
(defun office-reader-dired-template-merge (files)
  "Generate the documents the #+TEMPLATE: keywords of the Org FILES name."
  (interactive (list (office-reader-dired--marked #'office-reader-dired--org-p)))
  (require 'office-reader-org-template)
  (if (office-reader-dired--background-p (called-interactively-p 'any))
      (progn
        (office-reader-dired--org-background
         files "Generated"
         (lambda (callback errback)
           (office-reader-org-template-generate-async nil nil nil callback errback)))
        nil)
    (let (written)
      (dolist (file files)
        (let* ((existing (find-buffer-visiting file))
               (buffer (or existing (find-file-noselect file))))
          (unwind-protect
              (with-current-buffer buffer
                (setq written (append written (office-reader-org-template-generate))))
            (unless existing (kill-buffer buffer)))))
      (office-reader-dired--report "Generated" written))))

;;;; Text

(defun office-reader-dired--unique-text-file (file used)
  "Pick a non-clobbering .txt path for FILE, avoiding paths in USED or on disk."
  (let* ((base (file-name-sans-extension file))
         (ext (file-name-extension file))
         (first (concat base ".txt"))
         (candidate (if (or (member first used) (file-exists-p first))
                        (if ext (format "%s.%s.txt" base ext) (format "%s-1.txt" base))
                      first))
         (n 1))
    (while (or (member candidate used) (file-exists-p candidate))
      (setq candidate (format "%s-%d.txt" (file-name-sans-extension candidate) n)
            n (1+ n)))
    candidate))

;;;###autoload
(defun office-reader-dired-extract-text (files &optional to-files)
  "Put the text of the documents FILES in one buffer, or, with TO-FILES (a
prefix argument), in a .txt file beside each.  Return the buffer or the files."
  (interactive (list (office-reader-dired--marked) current-prefix-arg))
  (let ((texts (mapcar (lambda (file)
                         (cons file (office-reader-preview-document-text
                                     (office-reader-preview-open file) file)))
                       files)))
    (if to-files
        (let (written)
          (office-reader-dired--report
           "Text written to"
           (mapcar (lambda (entry)
                     (let ((out (office-reader-dired--unique-text-file (car entry) written)))
                       (push out written)
                       (let ((coding-system-for-write 'utf-8-unix))
                         (with-temp-file out (insert (cdr entry))))
                       out))
                   texts)))
      (with-current-buffer (get-buffer-create "*Office Reader Text*")
        (let ((inhibit-read-only t))
          (erase-buffer)
          (dolist (entry texts)
            (insert (format "==== %s ====\n%s\n\n" (file-name-nondirectory (car entry)) (cdr entry))))
          (goto-char (point-min))
          (special-mode))
        (unless noninteractive (pop-to-buffer (current-buffer)))
        (current-buffer)))))

;;;; Search

(defvar-local office-reader-dired-search--query nil "Query of the search buffer.")

(defun office-reader-dired-search-visit ()
  "Open the document of the match at point at its page."
  (interactive)
  (let ((file (get-text-property (point) 'office-reader-dired-file))
        (page (get-text-property (point) 'office-reader-dired-page)))
    (unless file (user-error "No match here"))
    (find-file file)
    (when page
      (cond
       ((and (eq office-reader-format 'grid)
             (fboundp 'office-reader-grid-dyn-sheets)
             (fboundp 'office-reader-grid--select-sheet))
        (let ((sheets (office-reader-grid-dyn-sheets office-reader--doc)))
          (when (and (>= page 0) (< page (length sheets)))
            (office-reader-grid--select-sheet (aref (aref sheets page) 0)))))
       ((derived-mode-p 'office-reader-mode)
        (office-reader-goto-page (1+ page)))))))

(defvar-keymap office-reader-dired-search-mode-map
  "RET" #'office-reader-dired-search-visit
  "<mouse-1>" #'office-reader-dired-search-visit
  "n" #'next-line
  "p" #'previous-line)

(define-derived-mode office-reader-dired-search-mode special-mode "Office-Search"
  "Matches of a text search across documents."
  (setq-local truncate-lines t))

(defun office-reader-dired-search--hits (file query case-sensitive limit)
  "Matches (PAGE TEXT CONTEXT) of QUERY in the document FILE."
  (let ((opened (office-reader-preview-open file)))
    (condition-case nil
        (office-reader-backend-search (car opened) (cdr opened) query case-sensitive limit)
      (user-error
       (let ((case-fold-search (not case-sensitive))
             hits)
         (cl-loop for page from 0 below (office-reader-preview-page-count opened)
                  for text = (if (eq (car opened) 'epub)
                                 (and (= page 0) (office-reader-preview-document-text opened file))
                               (funcall (or (plist-get (alist-get (car opened) office-reader-preview-formats)
                                                       :text)
                                            #'ignore)
                                        opened file page))
                  while (< (length hits) limit)
                  do (cl-loop for line in (split-string (or text "") "\n" t)
                              while (< (length hits) limit)
                              when (string-match-p (regexp-quote query) line)
                              do (push (list page line line) hits)))
         (nreverse hits))))))

;;;###autoload
(defun office-reader-dired-search (files query &optional case-sensitive)
  "List the matches of QUERY in the documents FILES in a results buffer.
RET on a match opens the document at its page.  Return the buffer."
  (interactive (list (office-reader-dired--marked)
                     (read-string "Search marked documents: ")
                     current-prefix-arg))
  (when (string-empty-p query) (user-error "Empty search query"))
  (let ((buffer (get-buffer-create "*Office Reader Search*"))
        (total 0))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (office-reader-dired-search-mode)
        (setq office-reader-dired-search--query query)
        (erase-buffer)
        (insert (format "Matches for \"%s\"\n\n" query))
        (dolist (file files)
          (condition-case err
              (dolist (hit (office-reader-dired-search--hits file query case-sensitive
                                                              office-reader-search-limit))
                (cl-incf total)
                (let ((start (point)))
                  (insert (format "%s:%d: %s\n" (file-name-nondirectory file) (1+ (car hit))
                                  (replace-regexp-in-string "[\r\n]+" " " (or (nth 2 hit) (nth 1 hit) ""))))
                  (add-text-properties start (point)
                                       (list 'office-reader-dired-file file
                                             'office-reader-dired-page (car hit)
                                             'mouse-face 'highlight))))
            (error (insert (format "%s: %s\n" (file-name-nondirectory file) (error-message-string err))))))
        (goto-char (point-min))
        (insert (format "%d match%s\n" total (if (= total 1) "" "es")))
        (goto-char (point-min))
        (forward-line 3)))
    (unless noninteractive (pop-to-buffer buffer))
    buffer))

;;;; Sidecars and opening

(defvar-local office-reader-dired-sidecars--files nil "Document -> sidecars listed in the buffer.")

(defun office-reader-dired-sidecars-visit ()
  "Open the file on the line at point."
  (interactive)
  (if-let* ((file (get-text-property (point) 'office-reader-dired-file)))
      (find-file file)
    (user-error "No file here")))

(defvar-keymap office-reader-dired-sidecars-mode-map
  "RET" #'office-reader-dired-sidecars-visit
  "<mouse-1>" #'office-reader-dired-sidecars-visit)

(define-derived-mode office-reader-dired-sidecars-mode special-mode "Office-Sidecars"
  "Documents and the annotation sidecars that belong to them.")

(defun office-reader-dired-sidecars-of (file)
  "Annotation sidecar files of the document FILE that exist."
  (require 'office-reader-annotate)
  (cl-remove-if-not #'file-readable-p (office-reader-annotation-sidecar-candidates file)))

;;;###autoload
(defun office-reader-dired-open-with-sidecars (files)
  "Open the documents FILES and list their annotation sidecars.
Return the list buffer."
  (interactive (list (office-reader-dired--marked)))
  (let ((buffer (get-buffer-create "*Office Reader Sidecars*")))
    (dolist (file files) (find-file-noselect file))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (office-reader-dired-sidecars-mode)
        (erase-buffer)
        (setq office-reader-dired-sidecars--files
              (mapcar (lambda (f) (cons f (office-reader-dired-sidecars-of f))) files))
        (dolist (entry office-reader-dired-sidecars--files)
          (insert (propertize (file-name-nondirectory (car entry))
                              'office-reader-dired-file (car entry) 'mouse-face 'highlight)
                  (if (cdr entry) "\n" "  (no sidecar)\n"))
          (dolist (sidecar (cdr entry))
            (insert "  " (propertize (file-name-nondirectory sidecar)
                                     'office-reader-dired-file sidecar 'mouse-face 'highlight)
                    "\n")))
        (goto-char (point-min))))
    (unless noninteractive
      (find-file (car files))
      (pop-to-buffer buffer))
    buffer))

;;;###autoload
(defun office-reader-dired-open (files &optional external)
  "Open FILES in office-reader (or Emacs); with EXTERNAL, in the system's program."
  (interactive (list (dired-get-marked-files) current-prefix-arg))
  (if external
      (dolist (file files)
        (start-process "office-reader-open" nil office-reader-dired-external-program file))
    (dolist (file files) (find-file-noselect file))
    (find-file (car files)))
  files)

(provide 'office-reader-dired-actions)
;;; office-reader-dired-actions.el ends here
