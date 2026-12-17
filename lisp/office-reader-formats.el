;;; office-reader-formats.el --- Save As and Export formats per engine -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The registry of every format an engine can write (docs/save-formats.md
;; lists the audit behind it) and the two commands that use it:
;;
;;   `office-reader-save-as'  document formats; some leave the buffer
;;                            visiting the new file, the rest write a copy
;;   `office-reader-export'   copies: PDF variants, images per page or slide,
;;                            text, HTML
;;
;; An entry is an `office-reader-save-format'.  Its writer runs in the
;; document's buffer as (WRITER FILE OPTIONS) and returns the list of files it
;; wrote.  FILE is the file to write; for an entry whose :output is `numbered'
;; it is a template: page N goes to BASE-N.EXT.  OPTIONS is a plist keyed by
;; the :key of each option.  Writers read the live engine document, so unsaved
;; edits are in every copy, and copies never change the buffer's file.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'office-reader-core)
(require 'office-reader-jobs)
(require 'office-reader-to-org)

(declare-function office-reader-require-module "office-reader")
(declare-function office-reader-hwp-dyn-execute "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-text "office-reader-hwp-dyn")
(declare-function office-reader-pdf-dyn-execute "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-open "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-open-with-password "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-save "office-reader-pdf-dyn")
(declare-function office-reader-pdf-dyn-page-count "office-reader-pdf-dyn")
(declare-function office-reader-word-dyn-execute "office-reader-word-dyn")
(declare-function office-reader-word-dyn-page-count "office-reader-word-dyn")
(declare-function office-reader-photo-dyn-save "office-reader-photo-dyn")
(declare-function office-reader-photo--sync "office-reader-photo")
(declare-function office-reader-audio-dyn-save "office-reader-audio-dyn")
(declare-function office-reader-audio--sync "office-reader-audio")
(declare-function office-reader-deck-dyn-execute "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-count "office-reader-deck-dyn")
(declare-function office-reader-grid-dyn-execute "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-save-ods "office-reader-grid-dyn")
(declare-function office-reader-deck-dyn-save-odp "office-reader-deck-dyn")
(declare-function office-reader-epub-dyn-spine "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-chapter-xhtml "office-reader-epub-dyn")
(declare-function office-reader-azw4--extract "office-reader-azw4")
(defvar office-reader-azw4--source)
(declare-function office-reader-comic-dyn-save-as "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-page-data "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-page-name "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-page-count "office-reader-comic-dyn")
(declare-function office-reader-comic--refresh-info "office-reader-comic")
(declare-function office-reader-djvu-dyn-render "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-page-text "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-info "office-reader-djvu-dyn")
(defvar shr-use-fonts)
(defvar shr-inhibit-images)
(defvar shr-width)
(declare-function shr-insert-document "shr")
(declare-function libxml-parse-html-region "xml.c")

(defgroup office-reader-formats nil
  "Saving and exporting office documents."
  :group 'office-reader
  :prefix "office-reader-formats-")

(defcustom office-reader-formats-language nil
  "Language of format names and prompts: `ko', `en' or nil to follow the
language environment."
  :type '(choice (const :tag "Follow the language environment" nil)
                 (const :tag "Korean" ko)
                 (const :tag "English" en))
  :group 'office-reader-formats)

;;;; Registry

(cl-defstruct (office-reader-save-format
               (:constructor office-reader-save-format--make)
               (:copier nil))
  "One format an engine writes.
ID is a symbol unique across formats.  FORMAT is the engine (`hwp', `pdf',
...).  LABEL is (KO . EN).  KIND is `save' (document formats, listed by
`office-reader-save-as') or `export' (copies, listed by
`office-reader-export').  VISITS non-nil makes Save As leave the buffer
visiting the new file.  OUTPUT is `file' or `numbered'.  OPTIONS is a list of
option plists (:key :type :label :default :choices :required :when); WRITER is
called as (WRITER FILE OPTIONS) in the document buffer."
  id format label description extensions kind visits (output 'file) options writer)

(defvar office-reader-save-formats nil
  "Every registered `office-reader-save-format', in registration order.")

(cl-defun office-reader-register-save-format
    (&key id format label description extensions (kind 'export) visits (output 'file)
          options writer)
  "Register a writer, replacing an entry with the same ID.  Return the entry."
  (cl-assert (and id format label extensions writer))
  (let ((entry (office-reader-save-format--make
                :id id :format format :label label :description description
                :extensions extensions :kind kind :visits visits :output output
                :options options :writer writer)))
    (setq office-reader-save-formats
          (append (cl-remove id office-reader-save-formats
                             :key #'office-reader-save-format-id)
                  (list entry)))
    entry))

(defun office-reader-save-formats-for (format &optional kind)
  "Registered entries of FORMAT, only those of KIND when given."
  (cl-remove-if-not
   (lambda (e) (and (eq (office-reader-save-format-format e) format)
                    (or (null kind) (eq (office-reader-save-format-kind e) kind))))
   office-reader-save-formats))

(defun office-reader-save-format-get (id)
  "The entry registered under ID, or signal."
  (or (cl-find id office-reader-save-formats :key #'office-reader-save-format-id)
      (error "office-reader: no save format `%s'" id)))

(defun office-reader-formats--lang ()
  "The language in use: `ko' or `en'."
  (or office-reader-formats-language
      (if (and (stringp current-language-environment)
               (string-match-p "\\`Korean" current-language-environment))
          'ko 'en)))

(defun office-reader-formats--pick (pair)
  "The Korean or English half of PAIR (KO . EN) in use."
  (if (consp pair)
      (if (eq (office-reader-formats--lang) 'ko) (car pair) (cdr pair))
    pair))

(defun office-reader-save-format-name (entry)
  "ENTRY's label in the language in use."
  (office-reader-formats--pick (office-reader-save-format-label entry)))

;;;; Pure helpers

(defun office-reader-formats-parse-pages (spec total)
  "Pages named by SPEC (\"1-3,5,9-\") among TOTAL, as a sorted list of integers.
A blank SPEC names every page.  Signal a `user-error' for a page outside
1..TOTAL or a range that runs backwards."
  (if (string-blank-p (or spec ""))
      (number-sequence 1 total)
    (let (pages)
      (dolist (part (split-string spec "," t "[ \t]+"))
        (unless (string-match "\\`\\([0-9]*\\)\\(-\\)?\\([0-9]*\\)\\'" part)
          (user-error "Not a page range: %s" part))
        (let* ((from (match-string 1 part))
               (dash (match-string 2 part))
               (to (match-string 3 part))
               (lo (if (string-empty-p from) 1 (string-to-number from)))
               (hi (cond ((not dash) lo)
                         ((string-empty-p to) total)
                         (t (string-to-number to)))))
          (when (and (string-empty-p from) (string-empty-p to))
            (user-error "Not a page range: %s" part))
          (when (or (< lo 1) (> hi total) (> lo hi))
            (user-error "Pages %s are outside 1-%d" part total))
          (setq pages (append pages (number-sequence lo hi)))))
      (sort (delete-dups pages) #'<))))

(defun office-reader-formats--pages-spec (pages)
  "PAGES, a sorted list of integers, as a spec \"1-3,5\"."
  (let (runs)
    (dolist (p pages)
      (if (and runs (= p (1+ (cdar runs))))
          (setcdr (car runs) p)
        (push (cons p p) runs)))
    (mapconcat (lambda (r) (if (= (car r) (cdr r))
                               (number-to-string (car r))
                             (format "%d-%d" (car r) (cdr r))))
               (nreverse runs) ",")))

(defconst office-reader-formats-encodings
  '((utf-8 . "UTF-8")
    (utf-8-with-signature . "UTF-8 with BOM")
    (utf-16le-with-signature . "UTF-16 LE with BOM")
    (utf-16be-with-signature . "UTF-16 BE with BOM")
    (korean-cp949 . "CP949 (Korean, Windows)")
    (euc-kr . "EUC-KR")
    (iso-8859-1 . "ISO-8859-1 (Latin-1)")
    (windows-1252 . "Windows-1252")
    (japanese-shift-jis . "Shift-JIS")
    (chinese-gbk . "GBK"))
  "Encodings offered when writing text, as (CODING-SYSTEM . LABEL).")

(defun office-reader-formats-encode (string coding eol)
  "STRING as unibyte bytes in CODING with line ends EOL (`lf' or `crlf').
Signal a `user-error' naming the first character CODING cannot hold."
  (let ((string (if (eq eol 'crlf)
                    (replace-regexp-in-string "\r?\n" "\r\n" string t t)
                  (replace-regexp-in-string "\r\n" "\n" string t t)))
        (cs (or coding 'utf-8)))
    (when-let* ((bad (unencodable-char-position 0 (length string) cs nil string)))
      (user-error "The character %c (U+%04X) is not in %s; choose a Unicode encoding"
                  (aref string bad) (aref string bad)
                  (or (cdr (assq cs office-reader-formats-encodings)) cs)))
    (encode-coding-string string cs t)))

(defun office-reader-formats-write-bytes (bytes file)
  "Write the unibyte string BYTES to FILE, replacing it."
  (let ((coding-system-for-write 'no-conversion))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert bytes)
      (write-region nil nil file nil 'silent))))

(defun office-reader-formats-write-text (string file &optional coding eol)
  "Write STRING to FILE in CODING (default UTF-8), line ends EOL (default `lf')."
  (office-reader-formats-write-bytes
   (office-reader-formats-encode string coding (or eol 'lf)) file)
  (list file))

(defun office-reader-formats--numbered (file number)
  "FILE with -NUMBER before its extension."
  (concat (file-name-sans-extension file) (format "-%d" number)
          (if-let* ((ext (file-name-extension file))) (concat "." ext) "")))

(defun office-reader-formats--params (&rest plist)
  "JSON text for PLIST: nil values are left out, lists become arrays."
  (json-serialize
   (cl-loop for (key value) on plist by #'cddr
            when value
            append (list key (if (and (consp value) (not (eq (car value) :false)))
                                 (vconcat value)
                               value)))
   :false-object :false))

(defun office-reader-formats--exec (format id &rest params)
  "Run engine command ID of FORMAT on the buffer's document with PARAMS.
Return the parsed result.  Keys of PARAMS are keywords; nil values are left out,
the keyword `:false' stands for JSON false."
  (office-reader-require-module format)
  (let ((result (funcall (intern (format "office-reader-%s-dyn-execute" format))
                         office-reader--doc id (apply #'office-reader-formats--params params))))
    (if (stringp result)
        (json-parse-string result :object-type 'plist :array-type 'list
                           :null-object nil :false-object nil)
      result)))

(defun office-reader-formats--bool (value)
  "VALUE as a JSON boolean for `office-reader-formats--params'."
  (if value t :false))

;;;; Writing

(defun office-reader-formats--option-defaults (entry)
  "ENTRY's options with defaults for the keys the caller left out."
  (cl-loop for opt in (office-reader-save-format-options entry)
           for key = (plist-get opt :key)
           collect key
           collect (plist-get opt :default)))

(defun office-reader-save-format-check (entry file options)
  "Check that ENTRY can write the current document to FILE; return OPTIONS merged
with the entry's defaults.  Signal a `user-error' when the entry belongs to
another format, a required option is blank or FILE's folder is missing."
  (office-reader--require-doc)
  (unless (eq (office-reader-save-format-format entry) office-reader-format)
    (user-error "%s writes %s documents, not %s"
                (office-reader-save-format-name entry)
                (office-reader-save-format-format entry) office-reader-format))
  (let ((merged (copy-sequence (office-reader-formats--option-defaults entry))))
    (cl-loop for (key value) on options by #'cddr do (setq merged (plist-put merged key value)))
    (dolist (opt (office-reader-save-format-options entry))
      (when (and (plist-get opt :required) (string-blank-p (format "%s" (or (plist-get merged (plist-get opt :key)) ""))))
        (user-error "%s needs %s" (office-reader-save-format-name entry)
                    (office-reader-formats--pick (plist-get opt :label)))))
    (let ((dir (file-name-directory (expand-file-name file))))
      (unless (file-directory-p dir)
        (user-error "No folder %s" dir)))
    merged))

(defun office-reader-save-format-write (entry file &optional options)
  "Write the current document through ENTRY to FILE with OPTIONS.
Return the list of files written.  Run in the document's buffer."
  (let* ((merged (office-reader-save-format-check entry file options))
         (files (funcall (office-reader-save-format-writer entry)
                         (expand-file-name file) merged)))
    (unless files
      (error "office-reader: %s wrote no file" (office-reader-save-format-id entry)))
    (dolist (f files)
      (unless (file-exists-p f)
        (error "office-reader: %s did not write %s" (office-reader-save-format-id entry) f)))
    files))

(defun office-reader-formats--with-extension (entry file)
  "FILE, with ENTRY's first extension added when it ends in none of them."
  (let ((ext (downcase (or (file-name-extension file) ""))))
    (if (member ext (office-reader-save-format-extensions entry))
        file
      (concat (file-name-sans-extension file) "."
              (car (office-reader-save-format-extensions entry))))))

(defun office-reader-formats--rebind (file)
  "Make the buffer visit FILE, which the engine just wrote, unmodified."
  (office-reader--clear-pending-save-as)
  (cl-incf office-reader--save-gen)
  (let ((change-major-mode-with-file-name nil))
    (set-visited-file-name file t t))
  (set-visited-file-modtime)
  (set-buffer-modified-p nil))

(defun office-reader-formats-save (id file &optional options)
  "Write the current document as registry entry ID to FILE with OPTIONS.
An entry that visits leaves the buffer visiting FILE.  Return the files written."
  (let* ((entry (office-reader-save-format-get id))
         (file (office-reader-formats--with-extension entry (expand-file-name file)))
         (_ (when (fboundp 'office-reader-jobs-drain-key)
              (office-reader-jobs-drain-key (file-truename file))))
         (files (office-reader-save-format-write entry file options)))
    (when (office-reader-save-format-visits entry)
      (office-reader-formats--rebind file))
    files))

;;;; Background writing

(defun office-reader-formats--async-plan (entry file options)
  "How the interactive write of ENTRY to FILE can run in the background, or nil.
`native' when the engine saves a snapshot on a worker thread (an entry that
leaves the buffer visiting FILE); `file' when a child Emacs can read the
document from disk because the buffer holds no unsaved change; `snapshot' when
the engine can first save the unsaved state to a scratch copy for the child."
  (and office-reader-async-save
       (not noninteractive)
       (not office-reader-synchronous)
       (null office-reader--password)
       buffer-file-name
       (office-reader-jobs-printable-p options)
       (if (office-reader-save-format-visits entry)
           (and (office-reader-backend-async-save-p office-reader-format file) 'native)
         (cond ((and (not (buffer-modified-p)) (file-exists-p buffer-file-name)) 'file)
               ((office-reader-backend-async-save-p office-reader-format buffer-file-name)
                'snapshot)))))

(defun office-reader-formats--child-form (entry source file options)
  "The form a child Emacs evaluates to write SOURCE through ENTRY to FILE."
  `(progn
     (require 'office-reader)
     (with-current-buffer (find-file-noselect ,source)
       (office-reader-save-format-write
        (office-reader-save-format-get ',(office-reader-save-format-id entry))
        ,file ',options))))

(defun office-reader-formats--run-child (job entry source file options)
  "Start the child Emacs of JOB that writes SOURCE through ENTRY to FILE."
  (office-reader-jobs-run-emacs
   job (office-reader-formats--child-form entry source file options)))

(defun office-reader-formats--snapshot-then (job buffer doc format source-file entry file options)
  "Save BUFFER's unsaved state to a scratch copy on a worker, then run the child.
The scratch copy keeps the document's own file name inside a private folder."
  (unless (and (buffer-live-p buffer)
               (eq (buffer-local-value 'office-reader--doc buffer) doc))
    (error "office-reader: document changed or closed before export started"))
  (let* ((dir (make-temp-file "office-reader-snapshot-" t))
         (copy (expand-file-name (file-name-nondirectory source-file) dir)))
    (setf (office-reader-job-cleanup-fn job) (lambda () (delete-directory dir t)))
    (let ((started (office-reader-backend-snapshot-async format doc copy)))
      (unless started
        (error "office-reader: %s cannot be saved in the background" format))
      (office-reader-jobs-attach
       job format (car started) nil
       (lambda (job) (office-reader-formats--run-child job entry (cdr started) file options))))))

(defun office-reader-formats--native-then (job buffer doc format gen file)
  "Save BUFFER's DOC to FILE on a worker and leave the buffer visiting it."
  (unless (and (buffer-live-p buffer)
               (eq (buffer-local-value 'office-reader--doc buffer) doc)
               (eql (buffer-local-value 'office-reader--save-gen buffer) gen))
    (error "office-reader: save superseded by a newer Save As or revert"))
  (let* ((real-file (file-truename file))
         (started (office-reader-backend-save-async
                   format doc real-file (office-reader-backend-save-format format file))))
    (unless started
      (error "office-reader: %s cannot be saved in the background" format))
    (office-reader-jobs-attach
     job format (car started)
     (lambda (_job)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (when (and (eq office-reader--doc doc)
                      (eql office-reader--save-gen gen))
             (funcall (cdr started))
             (let ((change-major-mode-with-file-name nil))
               (set-visited-file-name file t t))
             (office-reader--saved buffer real-file doc format gen))))))))

(defun office-reader-formats-save-async (id file &optional options callback errback)
  "Write the current document as registry entry ID to FILE without blocking Emacs.
OPTIONS is as for `office-reader-formats-save'.  CALLBACK is called with the
list of files written, ERRBACK with the error message.  Return the job, or nil
when this entry or document cannot run in the background; the write then
happens at once (and CALLBACK is called before this returns).

The engine snapshots the document here, on the main thread.  A format whose
Save As is its own save (DOCX, XLSX, PPTX) is written by a worker thread; any
other entry runs in a child Emacs that reads the document from disk, or from a
scratch copy of the unsaved state."
  (let* ((entry (office-reader-save-format-get id))
         (file (office-reader-formats--with-extension entry (expand-file-name file)))
         (real-file (file-truename file))
         (source-file buffer-file-name)
         (doc office-reader--doc)
         (format office-reader-format)
         (plan (office-reader-formats--async-plan entry file options))
         (buffer (current-buffer)))
    (if (null plan)
        (let ((files (office-reader-formats-save id file options)))
          (when callback (funcall callback files))
          nil)
      (office-reader--require-doc)
      (office-reader-save-format-check entry file options)
      (let* ((gen (if (eq plan 'native) (cl-incf office-reader--save-gen) office-reader--save-gen))
             (cleanup (when (eq plan 'native)
                        (setq office-reader--pending-save-as file)
                        (lambda ()
                          (when (buffer-live-p buffer)
                            (with-current-buffer buffer
                              (when (eql office-reader--save-gen gen)
                                (setq office-reader--pending-save-as nil))))))))
        (office-reader-jobs-run
         (format "%s: %s" (office-reader-save-format-name entry) (file-name-nondirectory file))
         (lambda (job)
           (unless (and (buffer-live-p buffer)
                        (eq (buffer-local-value 'office-reader--doc buffer) doc))
             (error "office-reader: document changed or closed before job started"))
           (pcase plan
             ('native (office-reader-formats--native-then job buffer doc format gen file))
             ('file (office-reader-formats--run-child job entry source-file file options))
             ('snapshot (office-reader-formats--snapshot-then job buffer doc format source-file entry file options))))
         :key real-file :buffer buffer :file file :cleanup cleanup
         :callback (lambda (result) (when callback (funcall callback (if (eq plan 'native) (list file) result))))
         :errback (lambda (message _job) (when errback (funcall errback message))))))))

;;;; Prompts

(defun office-reader-formats--read-option (opt)
  "Ask for option OPT and return its value."
  (let* ((label (office-reader-formats--pick (plist-get opt :label)))
         (default (plist-get opt :default))
         (choices (plist-get opt :choices)))
    (pcase (plist-get opt :type)
      ('boolean (y-or-n-p (format "%s? " label)))
      ('choice
       (let* ((names (mapcar (lambda (c) (cons (format "%s" (if (consp c) (cdr c) c))
                                               (if (consp c) (car c) c)))
                             choices))
              (shown (car (rassoc default names)))
              (pick (completing-read (format "%s%s: " label (if shown (format " (default %s)" shown) ""))
                                     (mapcar #'car names) nil t nil nil shown)))
         (cdr (assoc pick names))))
      ('integer (read-number (format "%s: " label) default))
      ('number (read-number (format "%s: " label) default))
      ('password (read-passwd (format "%s: " label)))
      ('encoding
       (let* ((names (mapcar (lambda (c) (cons (cdr c) (car c))) office-reader-formats-encodings))
              (pick (completing-read (format "%s: " label) (mapcar #'car names) nil t nil nil
                                     (car (rassoc default names)))))
         (cdr (assoc pick names))))
      (_ (read-string (format "%s%s: " label (if (and default (not (equal default "")))
                                                  (format " (default %s)" default) ""))
                      nil nil default)))))

(defun office-reader-formats--read-options (entry)
  "Ask for each option of ENTRY and return the plist."
  (let (options)
    (dolist (opt (office-reader-save-format-options entry))
      (when (or (null (plist-get opt :when))
                (funcall (plist-get opt :when) options))
        (setq options (plist-put options (plist-get opt :key)
                                 (office-reader-formats--read-option opt)))))
    options))

(defun office-reader-formats--candidates (kind)
  "Alist (DISPLAY . ENTRY) of the entries of KIND for the buffer's format."
  (mapcar (lambda (e)
            (cons (format "%s (%s)" (office-reader-save-format-name e)
                          (mapconcat (lambda (x) (concat "." x))
                                     (office-reader-save-format-extensions e) " "))
                  e))
          (office-reader-save-formats-for office-reader-format kind)))

(defun office-reader-formats--read-entry (kind prompt)
  "Ask which entry of KIND to use, with each description beside it."
  (office-reader--require-doc)
  (let* ((cands (or (office-reader-formats--candidates kind)
                    (user-error "No %s formats for %s documents" kind office-reader-format)))
         (completion-extra-properties
          (list :annotation-function
                (lambda (s) (when-let* ((e (cdr (assoc s cands)))
                                        (d (office-reader-save-format-description e)))
                              (concat "  " (office-reader-formats--pick d)))))))
    (let ((pick (completing-read prompt cands nil t)))
      (or (cdr (assoc pick cands))
          (user-error "No %s format named %S for %s documents" kind pick office-reader-format)))))

(defun office-reader-formats--default-file (entry)
  "A file name for ENTRY next to the buffer's file."
  (let ((base (if buffer-file-name
                  (file-name-sans-extension buffer-file-name)
                (expand-file-name (or (and (not (string-empty-p (buffer-name)))
                                           (file-name-sans-extension (buffer-name)))
                                      "document")
                                  default-directory))))
    (concat base "." (car (office-reader-save-format-extensions entry)))))

(defun office-reader-formats--read-file (entry)
  "Ask for the file ENTRY writes, confirming before replacing one."
  (let* ((default (office-reader-formats--default-file entry))
         (file (read-file-name (if (eq (office-reader-save-format-output entry) 'numbered)
                                   "Base file name (pages get -N): " "File: ")
                               (file-name-directory default) default nil
                               (file-name-nondirectory default)))
         (file (office-reader-formats--with-extension entry (expand-file-name file))))
    (let ((existing
           (if (eq (office-reader-save-format-output entry) 'numbered)
               (let* ((dir (file-name-directory file))
                      (base (file-name-sans-extension (file-name-nondirectory file)))
                      (ext (file-name-extension file))
                      (rx (format "\\`%s-[0-9]+%s\\'"
                                  (regexp-quote base)
                                  (if ext (concat "\\." (regexp-quote ext)) ""))))
                 (and (file-directory-p dir)
                      (car (directory-files dir t rx))))
             (and (file-exists-p file) file))))
      (when (and existing
                 (not (y-or-n-p (format "%s exists; replace it? " (abbreviate-file-name existing)))))
        (user-error "Not replaced")))
    file))

(defun office-reader-formats--report (entry files)
  "Say what ENTRY wrote to FILES."
  (message "%s: %s" (office-reader-save-format-name entry)
           (if (cdr files)
               (format "%d files, from %s" (length files) (abbreviate-file-name (car files)))
             (abbreviate-file-name (or (car files) "nothing written")))))

(defun office-reader-formats--command (kind id file options interactive)
  "Shared body of the two commands: write as ID (a symbol, or nil to ask).
INTERACTIVE non-nil lets the write run in the background; a call from Lisp
returns after the file is written."
  (let* ((entry (if id (office-reader-save-format-get id)
                  (office-reader-formats--read-entry kind "Format: ")))
         (file (or file (office-reader-formats--read-file entry)))
         (options (if (or options id) options
                    (office-reader-formats--read-options entry))))
    (if interactive
        (office-reader-formats-save-async
         (office-reader-save-format-id entry) file options
         (lambda (files) (office-reader-formats--report entry files)))
      (office-reader-formats--report
       entry (office-reader-formats-save (office-reader-save-format-id entry) file options)))))

;;;###autoload
(defun office-reader-save-as (&optional id file options)
  "Save the document in another document format.
Interactively choose the format from everything the engine writes (the
list shows each one's variants), answer its options and name the file.
ID, FILE and OPTIONS (a plist keyed by the option keys) make it
non-interactive.  Formats marked as copies leave this buffer on its own
file; the others leave it visiting the new one."
  (interactive)
  (office-reader-formats--command 'save id file options (called-interactively-p 'any)))

;;;###autoload
(defun office-reader-export (&optional id file options)
  "Write a copy of the document: PDF variants, images, text, HTML.
The buffer keeps its file and its unsaved changes.  Interactively choose
the format, answer its options (page range, DPI, ...) and name the file; a
format that writes one file per page or slide takes a base name and adds
-N.  ID, FILE and OPTIONS make it non-interactive."
  (interactive)
  (office-reader-formats--command 'export id file options (called-interactively-p 'any)))

;;;; Shared engine helpers

(defun office-reader-formats--pdf-module ()
  "Load the PDF module or tell the user why a PDF step cannot run."
  (office-reader-require-module 'pdf))

(defun office-reader-formats-call-with-pdf (file fn)
  "Call FN with a scratch PDF document holding the PDF file FILE."
  (office-reader-formats--pdf-module)
  (funcall fn (if office-reader--password
                  (office-reader-pdf-dyn-open-with-password file office-reader--password)
                (office-reader-pdf-dyn-open file))))

(defun office-reader-formats--pdf-scratch (fn)
  "Call FN with a throw-away copy of the open PDF's current state.
Edits made to the copy never reach the buffer's document."
  (let ((tmp (make-temp-file "office-reader-scratch-" nil ".pdf")))
    (unwind-protect
        (progn
          (office-reader-formats--exec 'pdf "doc_save" :path tmp)
          (office-reader-formats-call-with-pdf tmp fn))
      (delete-file tmp))))

(defun office-reader-formats--pdf-tool (doc tool &rest params)
  "Run PDF engine TOOL on DOC with PARAMS and return the parsed result."
  (json-parse-string
   (office-reader-pdf-dyn-execute doc tool (apply #'office-reader-formats--params params))
   :object-type 'plist :array-type 'list :null-object nil :false-object nil))

(defun office-reader-formats-pdf-extract (pdf file pages)
  "Write pages PAGES (1-based integers) of the PDF file PDF to FILE."
  (office-reader-formats-call-with-pdf
   pdf (lambda (doc) (office-reader-formats--pdf-tool doc "page_extract" :pages pages :out file)))
  (list file))

(defun office-reader-formats--total-pages ()
  "Pages or slides in the buffer's document."
  (pcase office-reader-format
    ('word (office-reader-word-dyn-page-count office-reader--doc))
    ('deck (office-reader-deck-dyn-slide-count office-reader--doc))
    ('pdf (office-reader-pdf-dyn-page-count office-reader--doc))
    (_ (office-reader-page-count))))

(defun office-reader-formats--text-options (&optional default-eol)
  "The encoding options of the text writers."
  `((:key :encoding :type encoding :default utf-8 :label ("인코딩" . "Encoding"))
    (:key :eol :type choice :default ,(or default-eol 'lf)
          :choices ((lf . "LF") (crlf . "CRLF")) :label ("줄 끝" . "Line ends"))))

(defun office-reader-formats--write-text-with-options (string file options)
  "Write STRING to FILE with the :encoding and :eol of OPTIONS."
  (office-reader-formats-write-text string file (plist-get options :encoding)
                                    (plist-get options :eol)))

(defconst office-reader-formats--pages-option
  '(:key :pages :type string :default "" :label ("쪽 범위 (예: 1-3,5, 비우면 전체)" . "Page range (e.g. 1-3,5; blank for all)"))
  "Option: the pages or slides to write.")

;;;; HWP

(defun office-reader-formats--hwp-save (format-name)
  "Writer saving the HWP document as FORMAT-NAME (\"hwp\" or \"hwpx\")."
  (lambda (file _options)
    (office-reader-backend-save 'hwp office-reader--doc file format-name)
    (list file)))

(defun office-reader-formats--hwp-pdf (file _options)
  "Write the HWP document as PDF to FILE."
  (office-reader-formats--exec 'hwp "file:print-to-pdf" :path file)
  (list file))

(defun office-reader-formats--hwp-html (file _options)
  "Write the HWP document as HTML to FILE."
  (office-reader-formats--exec 'hwp "file:export-html" :path file)
  (list file))

(defun office-reader-formats--hwp-text (file options)
  "Write the text of the HWP document to FILE."
  (office-reader-require-module 'hwp)
  (office-reader-formats--write-text-with-options
   (office-reader-hwp-dyn-text office-reader--doc) file options))

(office-reader-register-save-format
 :id 'hwp-hwp :format 'hwp :kind 'save :visits t :extensions '("hwp")
 :label '("한글 문서 (HWP 5.x)" . "Hangul document (HWP 5.x)")
 :description '("한컴오피스 2010 이후가 여는 이진 형식" . "binary format opened by Hancom Office 2010 and later")
 :writer (office-reader-formats--hwp-save "hwp"))

(office-reader-register-save-format
 :id 'hwp-hwpx :format 'hwp :kind 'save :visits t :extensions '("hwpx")
 :label '("한글 문서 (HWPX)" . "Hangul document (HWPX)")
 :description '("OWPML 압축 형식" . "OWPML zip package")
 :writer (office-reader-formats--hwp-save "hwpx"))

(office-reader-register-save-format
 :id 'hwp-pdf :format 'hwp :extensions '("pdf")
 :label '("PDF" . "PDF")
 :description '("모든 쪽, 벡터 글자" . "all pages, vector text")
 :writer #'office-reader-formats--hwp-pdf)

(office-reader-register-save-format
 :id 'hwp-html :format 'hwp :extensions '("html")
 :label '("HTML" . "HTML")
 :description '("문서 전체를 한 파일로" . "the whole document in one file")
 :writer #'office-reader-formats--hwp-html)

(office-reader-register-save-format
 :id 'hwp-text :format 'hwp :extensions '("txt")
 :label '("텍스트" . "Plain text")
 :description '("본문 글자만" . "body text only")
 :options (office-reader-formats--text-options)
 :writer #'office-reader-formats--hwp-text)

(office-reader-register-save-format
 :id 'hwp-org :format 'hwp :extensions '("org")
 :label '("Org 문서" . "Org mode")
 :description '("제목·표·본문을 Org 문서로" . "headings, tables and text as Org")
 :options (office-reader-formats--text-options)
 :writer #'office-reader-to-org-write)

;;;; PDF

(defun office-reader-formats--pdf-save (file options)
  "Save the PDF to FILE: the engine appends or rewrites as :mode says.
A Kindle Print Replica book (AZW4) is read-only: its PDF is written out as it is."
  (if office-reader-azw4--source
      (office-reader-azw4--extract office-reader-azw4--source file)
    (office-reader-pdf-dyn-save office-reader--doc file
                                (pcase (plist-get options :mode)
                                  ('incremental t) ('full 'full) (_ nil))))
  (list file))

(defun office-reader-formats--pdf-copy (file _options)
  "Write a rewritten copy of the PDF with its current edits to FILE."
  (office-reader-formats--exec 'pdf "doc_save" :path file)
  (list file))

(defun office-reader-formats--pdf-optimized (file options)
  "Write an optimised copy (Acrobat PDF Optimizer) to FILE."
  (office-reader-formats--pdf-tool office-reader--doc "doc_optimize" :path file
                                   :preset (symbol-name (plist-get options :preset))
                                   :compatibility (plist-get options :version))
  (list file))

(defun office-reader-formats--pdf-reduced (file _options)
  "Write the reduced-size copy to FILE; signal when it would not be smaller."
  (let ((result (office-reader-formats--pdf-tool office-reader--doc "doc_reduce" :path file)))
    (unless (plist-get result :written)
      (user-error "Reducing would not make the file smaller; nothing written"))
    (list file)))

(defun office-reader-formats--pdf-conformance (level)
  "Writer converting a scratch copy to PDF/A LEVEL (\"2b\" or \"3b\")."
  (lambda (file _options)
    (office-reader-formats--pdf-scratch
     (lambda (doc)
       (let ((result (office-reader-formats--pdf-tool doc "pdfa_convert" :level level)))
         (unless (plist-get result :compliant)
           (message "office-reader: PDF/A-%s: %d issue(s) the engine cannot fix"
                    level (length (plist-get result :issues))))
         (office-reader-pdf-dyn-save doc file 'full))))
    (list file)))

(defun office-reader-formats--pdf-encrypted (file options)
  "Write a copy protected with the passwords of OPTIONS.
Printing, changes and copying limits apply when a permissions password is given."
  (let* ((open (plist-get options :open-password))
         (owner (plist-get options :permissions-password))
         (restrict (not (string-blank-p (or owner "")))))
    (when (and (string-blank-p (or open "")) (string-blank-p (or owner "")))
      (user-error "Give an open password, a permissions password or both"))
    (office-reader-formats--pdf-scratch
     (lambda (doc)
       (office-reader-formats--pdf-tool
        doc "doc_protect"
        :open_password (and (not (string-blank-p (or open ""))) open)
        :permissions_password (and restrict owner)
        :printing (and restrict (symbol-name (plist-get options :printing)))
        :changes (and restrict (symbol-name (plist-get options :changes)))
        :copy (and restrict (office-reader-formats--bool (plist-get options :copy)))
        :compatibility (symbol-name (plist-get options :cipher)))
       (office-reader-pdf-dyn-save doc file 'full)))
    (list file)))

(defun office-reader-formats--pdf-flattened (file options)
  "Write a copy with comments and/or form fields merged into the pages."
  (office-reader-formats--pdf-scratch
   (lambda (doc)
     (office-reader-formats--pdf-tool
      doc "doc_flatten"
      :comments (office-reader-formats--bool (plist-get options :comments))
      :fields (office-reader-formats--bool (plist-get options :fields)))
     (office-reader-pdf-dyn-save doc file 'full)))
  (list file))

(defun office-reader-formats--pdf-pages (file options)
  "Write the pages of OPTIONS' :pages to FILE as a PDF."
  (let ((pages (office-reader-formats-parse-pages (plist-get options :pages)
                                                  (office-reader-page-count)))
        (tmp (make-temp-file "office-reader-copy-" nil ".pdf")))
    (unwind-protect
        (progn (office-reader-formats--exec 'pdf "doc_save" :path tmp)
               (office-reader-formats-pdf-extract tmp file pages))
      (delete-file tmp))))

(defun office-reader-formats--pdf-images (format-name extension)
  "Writer exporting each page as FORMAT-NAME images ending in EXTENSION."
  (lambda (file options)
    (let* ((pages (office-reader-formats-parse-pages (plist-get options :pages)
                                                     (office-reader-page-count)))
           (dir (make-temp-file "office-reader-images-" t))
           (written nil))
      (unwind-protect
          (let ((result (office-reader-formats--pdf-tool
                         office-reader--doc "doc_export_images"
                         :folder dir :format format-name :dpi (plist-get options :dpi)
                         :pages pages
                         :quality (and (equal format-name "jpeg") (plist-get options :quality)))))
            (dolist (src (plist-get result :files))
              (unless (string-match "_page_\\([0-9]+\\)\\.[a-z]+\\'" src)
                (error "office-reader: unexpected image name %s" src))
              (let ((target (concat (file-name-sans-extension file)
                                    "-" (match-string 1 src) "." extension)))
                (rename-file src target t)
                (push target written))))
        (delete-directory dir t))
      (nreverse written))))

(defun office-reader-formats--pdf-text (file options)
  "Write the PDF's text to FILE (pages separated by form feeds)."
  (let ((pages (office-reader-formats-parse-pages (plist-get options :pages)
                                                  (office-reader-page-count))))
    (office-reader-formats--pdf-tool office-reader--doc "doc_export_text" :path file
                                     :pages (and (plist-get options :pages)
                                                 (not (string-blank-p (plist-get options :pages)))
                                                 pages))
    (list file)))

(defun office-reader-formats--pdf-office (file options)
  "Convert the PDF to Word, PowerPoint, HTML, RTF or Markdown by FILE's extension."
  (office-reader-formats--pdf-tool office-reader--doc "doc_export_office" :path file
                                   :html_mode (and (member (file-name-extension file) '("html"))
                                                   (symbol-name (plist-get options :html-mode))))
  (list file))

(defun office-reader-formats--pdf-data (file options)
  "Write the comments and/or form data to FILE."
  (office-reader-formats--pdf-tool office-reader--doc "doc_export_data" :path file
                                   :what (symbol-name (plist-get options :what)))
  (list file))

(defconst office-reader-formats--dpi-option
  '(:key :dpi :type integer :default 150 :label ("해상도 (DPI, 18-1200)" . "Resolution (DPI, 18-1200)")))

(defconst office-reader-formats--pdf-versions
  '(("retain" . "keep") ("1.4" . "1.4") ("1.5" . "1.5") ("1.6" . "1.6") ("1.7" . "1.7") ("2.0" . "2.0")))

(office-reader-register-save-format
 :id 'pdf-save :format 'pdf :kind 'save :visits t :extensions '("pdf")
 :label '("PDF (이 문서)" . "PDF (this document)")
 :description '("증분 저장은 서명을 지키고, 전체 저장은 파일을 다시 씁니다" . "incremental keeps signatures, full rewrites the file")
 :options '((:key :mode :type choice :default auto :label ("저장 방식" . "Save mode")
                  :choices ((auto . "auto") (incremental . "incremental") (full . "full"))))
 :writer #'office-reader-formats--pdf-save)

(office-reader-register-save-format
 :id 'pdf-copy :format 'pdf :extensions '("pdf")
 :label '("PDF 사본" . "PDF copy")
 :description '("편집 내용을 담아 새로 쓴 사본" . "rewritten copy with the current edits")
 :writer #'office-reader-formats--pdf-copy)

(office-reader-register-save-format
 :id 'pdf-optimized :format 'pdf :extensions '("pdf")
 :label '("최적화된 PDF" . "Optimized PDF")
 :description '("PDF 버전 지정 가능, 크기 줄임" . "choose the PDF version, smaller file")
 :options `((:key :preset :type choice :default standard :label ("프리셋" . "Preset")
                  :choices ((standard . "standard") (mobile . "mobile")))
            (:key :version :type choice :default "retain" :label ("PDF 버전" . "PDF version")
                  :choices ,(mapcar (lambda (v) (cons (car v) (cdr v))) office-reader-formats--pdf-versions)))
 :writer #'office-reader-formats--pdf-optimized)

(office-reader-register-save-format
 :id 'pdf-reduced :format 'pdf :extensions '("pdf")
 :label '("파일 크기 줄인 PDF" . "Reduced-size PDF")
 :description '("더 작아질 때만 씁니다" . "written only when smaller")
 :writer #'office-reader-formats--pdf-reduced)

(office-reader-register-save-format
 :id 'pdf-a2b :format 'pdf :extensions '("pdf")
 :label '("PDF/A-2b" . "PDF/A-2b")
 :description '("장기 보존용, 가능한 항목은 자동 수정" . "archival; fixes what can be fixed")
 :writer (office-reader-formats--pdf-conformance "2b"))

(office-reader-register-save-format
 :id 'pdf-a3b :format 'pdf :extensions '("pdf")
 :label '("PDF/A-3b" . "PDF/A-3b")
 :description '("PDF/A-2b에 첨부 파일 허용" . "PDF/A-2b with embedded files allowed")
 :writer (office-reader-formats--pdf-conformance "3b"))

(office-reader-register-save-format
 :id 'pdf-encrypted :format 'pdf :extensions '("pdf")
 :label '("암호화된 PDF" . "Encrypted PDF")
 :description '("열기 암호와 권한 암호, AES-256 등" . "open and permissions passwords, AES-256 and others")
 :options '((:key :open-password :type password :default "" :label ("열기 암호 (비우면 없음)" . "Open password (blank for none)"))
            (:key :permissions-password :type password :default "" :label ("권한 암호 (비우면 없음)" . "Permissions password (blank for none)"))
            (:key :printing :type choice :default high :label ("인쇄 허용" . "Printing")
                  :choices ((none . "none") (low . "low resolution") (high . "high resolution")))
            (:key :changes :type choice :default none :label ("변경 허용" . "Changes")
                  :choices ((none . "none") (pages . "page assembly") (fill-sign . "fill forms and sign")
                            (comment-fill-sign . "comment, fill forms, sign")
                            (any-except-extract . "anything except extracting pages")))
            (:key :copy :type boolean :default nil :label ("내용 복사 허용" . "Allow copying text"))
            (:key :cipher :type choice :default aes-256 :label ("암호화 방식" . "Encryption")
                  :choices ((aes-256 . "AES 256-bit") (aes-128 . "AES 128-bit")
                            (rc4-128 . "RC4 128-bit") (rc4-40 . "RC4 40-bit"))))
 :writer #'office-reader-formats--pdf-encrypted)

(office-reader-register-save-format
 :id 'pdf-flattened :format 'pdf :extensions '("pdf")
 :label '("평면화된 PDF" . "Flattened PDF")
 :description '("주석과 양식 필드를 쪽 내용에 합칩니다" . "merges comments and form fields into the pages")
 :options '((:key :comments :type boolean :default t :label ("주석 평면화" . "Flatten comments"))
            (:key :fields :type boolean :default t :label ("양식 필드 평면화" . "Flatten form fields")))
 :writer #'office-reader-formats--pdf-flattened)

(office-reader-register-save-format
 :id 'pdf-pages :format 'pdf :extensions '("pdf")
 :label '("일부 쪽만 PDF로" . "Some pages as PDF")
 :options (list (plist-put (copy-sequence office-reader-formats--pages-option) :required t))
 :writer #'office-reader-formats--pdf-pages)

(office-reader-register-save-format
 :id 'pdf-png :format 'pdf :output 'numbered :extensions '("png")
 :label '("쪽별 PNG 이미지" . "PNG image per page")
 :options (list office-reader-formats--dpi-option office-reader-formats--pages-option)
 :writer (office-reader-formats--pdf-images "png" "png"))

(office-reader-register-save-format
 :id 'pdf-jpeg :format 'pdf :output 'numbered :extensions '("jpg" "jpeg")
 :label '("쪽별 JPEG 이미지" . "JPEG image per page")
 :options (list office-reader-formats--dpi-option office-reader-formats--pages-option
                '(:key :quality :type integer :default 85 :label ("품질 (1-100)" . "Quality (1-100)")))
 :writer (office-reader-formats--pdf-images "jpeg" "jpg"))

(office-reader-register-save-format
 :id 'pdf-tiff :format 'pdf :output 'numbered :extensions '("tif" "tiff")
 :label '("쪽별 TIFF 이미지" . "TIFF image per page")
 :options (list office-reader-formats--dpi-option office-reader-formats--pages-option)
 :writer (office-reader-formats--pdf-images "tiff" "tif"))

(office-reader-register-save-format
 :id 'pdf-text :format 'pdf :extensions '("txt")
 :label '("텍스트" . "Plain text")
 :description '("쪽 사이는 폼 피드" . "pages separated by form feeds")
 :options (list office-reader-formats--pages-option)
 :writer #'office-reader-formats--pdf-text)

(dolist (spec '((pdf-docx "docx" ("Word 문서" . "Word document") ("글 흐름으로 변환" . "converted to flowing text"))
                (pdf-pptx "pptx" ("PowerPoint" . "PowerPoint") ("쪽마다 슬라이드 하나" . "one slide per page"))
                (pdf-html "html" ("HTML" . "HTML") ("그림 포함 한 파일" . "one file with the pictures inline"))
                (pdf-rtf "rtf" ("RTF" . "RTF") nil)
                (pdf-md "md" ("Markdown" . "Markdown") nil)))
  (pcase-let ((`(,id ,ext ,label ,description) spec))
    (office-reader-register-save-format
     :id id :format 'pdf :extensions (list ext) :label label :description description
     :options (when (eq id 'pdf-html)
                '((:key :html-mode :type choice :default rich :label ("HTML 형식" . "HTML mode")
                        :choices ((rich . "rich") (simple . "simple")))))
     :writer #'office-reader-formats--pdf-office)))

(office-reader-register-save-format
 :id 'pdf-xfdf :format 'pdf :extensions '("xfdf")
 :label '("주석·양식 데이터 (XFDF)" . "Comments and form data (XFDF)")
 :options '((:key :what :type choice :default all :label ("내용" . "What")
                  :choices ((all . "all") (comments . "comments") (fields . "form fields"))))
 :writer #'office-reader-formats--pdf-data)

(office-reader-register-save-format
 :id 'pdf-org :format 'pdf :extensions '("org")
 :label '("Org 문서" . "Org mode")
 :description '("쪽별 텍스트와 메타데이터를 Org 문서로" . "pages and metadata as Org")
 :options (append (list office-reader-formats--pages-option) (office-reader-formats--text-options))
 :writer #'office-reader-to-org-write)

;;;; EPUB

(defun office-reader-formats--epub-save (file _options)
  "Save the book to FILE; the package keeps its EPUB version."
  (office-reader-backend-save 'epub office-reader--doc file nil)
  (list file))

(defun office-reader-formats-epub-text ()
  "The text of every spine item of the open book, chapters apart by a blank line."
  (require 'shr)
  (let ((doc office-reader--doc)
        (chapters nil))
    (dotimes (i (length (office-reader-epub-dyn-spine doc)))
      (with-temp-buffer
        (insert (office-reader-epub-dyn-chapter-xhtml doc i))
        (let ((dom (libxml-parse-html-region (point-min) (point-max))))
          (erase-buffer)
          (let ((shr-use-fonts nil) (shr-inhibit-images t) (shr-width 78))
            (shr-insert-document dom)))
        (push (string-trim (buffer-substring-no-properties (point-min) (point-max))) chapters)))
    (mapconcat #'identity (nreverse chapters) "\n\n")))

(defun office-reader-formats--epub-text (file options)
  "Write the book's text to FILE."
  (office-reader-formats--write-text-with-options (office-reader-formats-epub-text) file options))

(office-reader-register-save-format
 :id 'epub-save :format 'epub :kind 'save :visits t :extensions '("epub")
 :label '("EPUB (책의 버전 유지: 2 또는 3)" . "EPUB (keeps the book's version: 2 or 3)")
 :description '("EPUB 2는 2.0으로, EPUB 3은 3.0으로 저장됩니다" . "an EPUB 2 book saves as 2.0, an EPUB 3 book as 3.0")
 :writer #'office-reader-formats--epub-save)

(office-reader-register-save-format
 :id 'epub-text :format 'epub :extensions '("txt")
 :label '("텍스트" . "Plain text")
 :description '("모든 장을 이어서" . "every chapter in reading order")
 :options (office-reader-formats--text-options)
 :writer #'office-reader-formats--epub-text)

(office-reader-register-save-format
 :id 'epub-org :format 'epub :extensions '("org")
 :label '("Org 문서" . "Org mode")
 :description '("장별 구조와 메타데이터를 Org 문서로" . "chapters and metadata as Org")
 :options (office-reader-formats--text-options)
 :writer #'office-reader-to-org-write)

;;;; Comic

(defun office-reader-formats--comic-save (file _options)
  "Write the comic to FILE; the extension (cbz, cb7 or cbt) picks the archive."
  (office-reader-comic-dyn-save-as office-reader--doc file)
  (office-reader-comic--refresh-info)
  (list file))

(defun office-reader-formats--comic-images (file options)
  "Write the selected pages' original image files to BASE-N.EXT beside FILE."
  (let ((doc office-reader--doc))
    (mapcar (lambda (n)
              (let ((target (concat (file-name-sans-extension file) (format "-%d" n) "."
                                    (file-name-extension
                                     (office-reader-comic-dyn-page-name doc (1- n))))))
                (office-reader-formats-write-bytes (office-reader-comic-dyn-page-data doc (1- n))
                                                   target)
                target))
            (office-reader-formats-parse-pages (plist-get options :pages)
                                               (office-reader-comic-dyn-page-count doc)))))

(dolist (spec '((comic-cbz "cbz" ("CBZ (ZIP)" . "CBZ (ZIP)")
                           ("가장 널리 쓰이는 형식" . "the common format"))
                (comic-cb7 "cb7" ("CB7 (7-Zip)" . "CB7 (7-Zip)")
                           ("더 작은 파일" . "smaller files"))
                (comic-cbt "cbt" ("CBT (TAR)" . "CBT (TAR)")
                           ("압축하지 않음" . "uncompressed"))))
  (pcase-let ((`(,id ,ext ,label ,description) spec))
    (office-reader-register-save-format
     :id id :format 'comic :kind 'save :visits t :extensions (list ext)
     :label label :description description
     :writer #'office-reader-formats--comic-save)))

(office-reader-register-save-format
 :id 'comic-images :format 'comic :output 'numbered :extensions '("png" "jpg" "jpeg" "webp" "gif" "bmp" "jxl")
 :label '("쪽별 원본 이미지" . "Original image of each page")
 :description '("파일 이름 뒤에 -번호를 붙여 페이지 이미지를 그대로 꺼냅니다" . "the page pictures as stored, numbered -N")
 :options (list office-reader-formats--pages-option)
 :writer #'office-reader-formats--comic-images)

;;;; DjVu

(defun office-reader-formats--djvu-images (file options)
  "Write the selected pages as PNG images at the DPI of OPTIONS to BASE-N.png beside FILE."
  (let* ((doc office-reader--doc)
         (dpi (plist-get options :dpi))
         (page-info (plist-get (json-parse-string (office-reader-djvu-dyn-info doc)
                                                  :object-type 'plist :array-type 'list)
                               :pageInfo)))
    (mapcar (lambda (n)
              (let ((target (office-reader-formats--numbered file n))
                    (page-dpi (plist-get (nth (1- n) page-info) :dpi)))
                (office-reader-formats-write-bytes
                 (office-reader-djvu-dyn-render doc (1- n) (/ (float dpi) page-dpi) 0 nil)
                 target)
                target))
            (office-reader-formats-parse-pages (plist-get options :pages)
                                               (office-reader-page-count)))))

(defun office-reader-formats--djvu-text (file options)
  "Write the text layer of the selected pages to FILE, pages apart by a form feed."
  (office-reader-formats--write-text-with-options
   (mapconcat (lambda (n) (office-reader-djvu-dyn-page-text office-reader--doc (1- n)))
              (office-reader-formats-parse-pages (plist-get options :pages) (office-reader-page-count))
              "\f")
   file options))

(office-reader-register-save-format
 :id 'djvu-png :format 'djvu :output 'numbered :extensions '("png")
 :label '("쪽별 PNG 이미지" . "PNG image per page")
 :description '("파일 이름 뒤에 -번호를 붙입니다" . "numbered -N")
 :options (list office-reader-formats--dpi-option office-reader-formats--pages-option)
 :writer #'office-reader-formats--djvu-images)

(office-reader-register-save-format
 :id 'djvu-text :format 'djvu :extensions '("txt")
 :label '("텍스트" . "Plain text")
 :description '("OCR 텍스트 층, 쪽 사이는 폼 피드" . "the OCR text layer, pages separated by form feeds")
 :options (append (list office-reader-formats--pages-option) (office-reader-formats--text-options))
 :writer #'office-reader-formats--djvu-text)

(office-reader-register-save-format
 :id 'djvu-org :format 'djvu :extensions '("org")
 :label '("Org 문서" . "Org mode")
 :description '("쪽별 숨은 글자 층을 Org 문서로" . "pages from hidden text layer as Org")
 :options (append (list office-reader-formats--pages-option) (office-reader-formats--text-options))
 :writer #'office-reader-to-org-write)

;;;; Grid

(defun office-reader-formats--grid-save-xlsx (file _options)
  "Save the workbook to FILE as XLSX."
  (office-reader-backend-save 'grid office-reader--doc file "xlsx")
  (list file))

(defun office-reader-formats--grid-save-as (file _options)
  "Write the workbook to FILE in the format its extension names, as a copy."
  (office-reader-formats--exec 'grid "file.saveAs" :path file)
  (list file))

(defun office-reader-formats--grid-pdf (file options)
  "Write sheets of the workbook to FILE as PDF."
  (let ((range (plist-get options :range)))
    (office-reader-formats--exec
     'grid "file.exportPdf" :path file
     :sheets (symbol-name (plist-get options :sheets))
     :range (and (not (string-blank-p (or range ""))) range)
     :fitToPage (and (plist-get options :fit) t))
    (list file)))

(office-reader-register-save-format
 :id 'grid-xlsx :format 'grid :kind 'save :visits t :extensions '("xlsx")
 :label '("Excel 통합 문서" . "Excel workbook")
 :description '("모든 시트, 서식, 차트" . "all sheets, styles, charts")
 :writer #'office-reader-formats--grid-save-xlsx)

(dolist (spec '((grid-xlsm "xlsm" ("매크로 사용 통합 문서" . "Macro-enabled workbook") ("VBA 프로젝트가 있었다면 유지" . "keeps the VBA project when the source had one"))
                (grid-xltx "xltx" ("Excel 서식 파일" . "Excel template") nil)
                (grid-xltm "xltm" ("매크로 사용 서식 파일" . "Macro-enabled template") nil)
                (grid-json "json" ("GridCraft JSON" . "GridCraft JSON") ("엔진 고유 형식, 손실 없음" . "the engine's own lossless format"))
                (grid-html "html" ("웹 페이지 (표)" . "Web page (table)") ("활성 시트" . "the active sheet"))))
  (pcase-let ((`(,id ,ext ,label ,description) spec))
    (office-reader-register-save-format
     :id id :format 'grid :kind (if (memq id '(grid-xlsm grid-xltx grid-xltm)) 'save 'export)
     :extensions (list ext) :label label :description description
     :writer #'office-reader-formats--grid-save-as)))

(office-reader-register-save-format
 :id 'grid-pdf :format 'grid :extensions '("pdf")
 :label '("PDF" . "PDF")
 :description '("쪽 설정을 따릅니다" . "follows each sheet's Page Setup")
 :options '((:key :sheets :type choice :default active :label ("시트" . "Sheets")
                  :choices ((active . "active sheet") (all . "all sheets")))
            (:key :range :type string :default "" :label ("셀 범위 (예: A1:F40, 비우면 전체)" . "Cell range (e.g. A1:F40; blank for all)"))
            (:key :fit :type boolean :default nil :label ("쪽에 맞춤" . "Fit to page")))
 :writer #'office-reader-formats--grid-pdf)

(defun office-reader-formats--grid-save-ods (file _options)
  "Write a copy of the workbook to FILE as an OpenDocument spreadsheet.
The engine reads ODS back as values only, so the buffer stays on its own file."
  (office-reader-require-module 'grid)
  (office-reader-grid-dyn-save-ods office-reader--doc file)
  (list file))

(office-reader-register-save-format
 :id 'grid-ods :format 'grid :kind 'save :extensions '("ods")
 :label '("OpenDocument 스프레드시트" . "OpenDocument spreadsheet")
 :description '("수식, 서식, 병합, 이름, 메모, 그림, 차트 포함. 사본으로 저장됩니다" . "keeps formulas, styles, merges, names, comments, pictures and charts; saved as a copy")
 :writer #'office-reader-formats--grid-save-ods)

(office-reader-register-save-format
 :id 'grid-org :format 'grid :extensions '("org")
 :label '("Org 문서" . "Org mode")
 :description '("시트별 Org 표로 변환" . "each sheet as a named Org table")
 :options (office-reader-formats--text-options)
 :writer #'office-reader-to-org-write)

;;;; Deck

(defun office-reader-formats--deck-save-pptx (file _options)
  "Save the presentation to FILE as PPTX."
  (office-reader-backend-save 'deck office-reader--doc file nil)
  (list file))

(defun office-reader-formats--deck-export (file _options)
  "Write the presentation to FILE in the format its extension names, as a copy.
`file.export' leaves the modified flag alone, which `file.saveAs' resets."
  (office-reader-formats--exec 'deck "file.export" :path file)
  (list file))

(defun office-reader-formats--deck-pdf (file options)
  "Write the presentation to FILE as PDF with the layout of OPTIONS."
  (let ((spec (plist-get options :slides)))
    (office-reader-formats--exec
     'deck "file.export" :path file :format "pdf"
     :layout (symbol-name (plist-get options :layout))
     :perPage (and (eq (plist-get options :layout) 'handouts) (plist-get options :per-page))
     :paper (symbol-name (plist-get options :paper))
     :orientation (symbol-name (plist-get options :orientation))
     :slides (and (not (string-blank-p (or spec ""))) spec)
     :includeHidden (and (plist-get options :hidden) t))
    (list file)))

(defun office-reader-formats--deck-images (format-name extension)
  "Writer rendering each selected slide as FORMAT-NAME image ending in EXTENSION."
  (lambda (file options)
    (let ((slides (office-reader-formats-parse-pages (plist-get options :slides)
                                                     (office-reader-deck-dyn-slide-count
                                                      office-reader--doc)))
          (written nil))
      (dolist (n slides)
        (let ((target (concat (file-name-sans-extension file) (format "-%d.%s" n extension))))
          (office-reader-formats--exec 'deck "file.export" :path target :format format-name
                                       :slide (1- n) :scale (plist-get options :scale))
          (push target written)))
      (nreverse written))))

(defun office-reader-formats--deck-gif (file options)
  "Write the slide show to FILE as an animated GIF."
  (office-reader-formats--exec 'deck "file.export" :path file :format "gif"
                               :secondsPerSlide (plist-get options :seconds)
                               :loop (office-reader-formats--bool (plist-get options :loop))
                               :width (plist-get options :width))
  (list file))

(defconst office-reader-formats--slides-option
  '(:key :slides :type string :default "" :label ("슬라이드 범위 (예: 1-3,5, 비우면 전체)" . "Slide range (e.g. 1-3,5; blank for all)")))

(office-reader-register-save-format
 :id 'deck-pptx :format 'deck :kind 'save :visits t :extensions '("pptx")
 :label '("PowerPoint 프레젠테이션" . "PowerPoint presentation")
 :writer #'office-reader-formats--deck-save-pptx)

(defun office-reader-formats--deck-save-odp (file _options)
  "Write a copy of the presentation to FILE as an OpenDocument presentation.
The engine cannot open ODP, so the buffer stays on its own file."
  (office-reader-require-module 'deck)
  (office-reader-deck-dyn-save-odp office-reader--doc file)
  (list file))

(office-reader-register-save-format
 :id 'deck-odp :format 'deck :kind 'save :extensions '("odp")
 :label '("OpenDocument 프레젠테이션" . "OpenDocument presentation")
 :description '("슬라이드, 도형, 표, 그림, 발표자 노트, 전환 효과 포함. 사본으로 저장됩니다" . "keeps slides, shapes, tables, pictures, notes and transitions; saved as a copy")
 :writer #'office-reader-formats--deck-save-odp)

(dolist (spec '((deck-ppsx "ppsx" save ("PowerPoint 쇼" . "PowerPoint show") ("열면 바로 슬라이드 쇼" . "opens straight into the slide show"))
                (deck-potx "potx" save ("PowerPoint 서식 파일" . "PowerPoint template") nil)
                (deck-deckcraft "deckcraft" save ("DeckCraft 고유 형식" . "DeckCraft native") nil)
                (deck-text "txt" export ("개요 텍스트" . "Outline text") nil)
                (deck-rtf "rtf" export ("RTF 개요" . "RTF outline") nil)
                (deck-md "md" export ("Markdown" . "Markdown") nil)))
  (pcase-let ((`(,id ,ext ,kind ,label ,description) spec))
    (office-reader-register-save-format
     :id id :format 'deck :kind kind :extensions (list ext) :label label :description description
     :writer #'office-reader-formats--deck-export)))

(office-reader-register-save-format
 :id 'deck-pdf :format 'deck :extensions '("pdf")
 :label '("PDF" . "PDF")
 :description '("슬라이드, 발표자 노트 또는 유인물" . "slides, speaker notes or handouts")
 :options (list '(:key :layout :type choice :default slides :label ("배치" . "Layout")
                       :choices ((slides . "slides") (notes . "notes pages") (handouts . "handouts")))
                '(:key :per-page :type choice :default 4 :label ("유인물 쪽당 슬라이드" . "Slides per handout page")
                       :choices ((1 . "1") (2 . "2") (3 . "3") (4 . "4") (6 . "6") (9 . "9"))
                       :when (lambda (o) (eq (plist-get o :layout) 'handouts)))
                '(:key :paper :type choice :default a4 :label ("용지" . "Paper")
                       :choices ((letter . "Letter") (a4 . "A4") (legal . "Legal") (a3 . "A3")))
                '(:key :orientation :type choice :default landscape :label ("방향" . "Orientation")
                       :choices ((portrait . "portrait") (landscape . "landscape")))
                office-reader-formats--slides-option
                '(:key :hidden :type boolean :default nil :label ("숨긴 슬라이드 포함" . "Include hidden slides")))
 :writer #'office-reader-formats--deck-pdf)

(office-reader-register-save-format
 :id 'deck-png :format 'deck :output 'numbered :extensions '("png")
 :label '("슬라이드별 PNG 이미지" . "PNG image per slide")
 :options (list office-reader-formats--slides-option
                '(:key :scale :type number :default 2.0 :label ("배율 (pt당 픽셀, 2 = 1920x1080)" . "Scale (pixels per point; 2 = 1920x1080)")))
 :writer (office-reader-formats--deck-images "png" "png"))

(office-reader-register-save-format
 :id 'deck-jpeg :format 'deck :output 'numbered :extensions '("jpg" "jpeg")
 :label '("슬라이드별 JPEG 이미지" . "JPEG image per slide")
 :options (list office-reader-formats--slides-option
                '(:key :scale :type number :default 2.0 :label ("배율 (pt당 픽셀)" . "Scale (pixels per point)")))
 :writer (office-reader-formats--deck-images "jpeg" "jpg"))

(office-reader-register-save-format
 :id 'deck-gif :format 'deck :extensions '("gif")
 :label '("애니메이션 GIF" . "Animated GIF")
 :options '((:key :seconds :type number :default 5.0 :label ("슬라이드당 초 (0.1-600)" . "Seconds per slide (0.1-600)"))
            (:key :loop :type boolean :default t :label ("반복 재생" . "Loop forever"))
            (:key :width :type integer :default 960 :label ("너비 (픽셀, 16-3840)" . "Width (pixels, 16-3840)")))
 :writer #'office-reader-formats--deck-gif)

(office-reader-register-save-format
 :id 'deck-org :format 'deck :extensions '("org")
 :label '("Org 문서" . "Org mode")
 :description '("슬라이드 제목·목록·발표자 노트를 Org 문서로" . "slides, bullets and speaker notes as Org")
 :options (office-reader-formats--text-options)
 :writer #'office-reader-to-org-write)

;;;; Word

(defun office-reader-formats--word-save-docx (file _options)
  "Save the document to FILE as DOCX."
  (office-reader-backend-save 'word office-reader--doc file nil)
  (list file))

(defun office-reader-formats--word-copy (&optional xml-format)
  "Writer saving a copy by FILE's extension; XML-FORMAT picks the .xml flavour."
  (lambda (file options)
    (office-reader-formats--exec 'word "file.saveAs" :path file :copy t
                                 :format xml-format
                                 :markup (and (plist-get options :markup) t))
    (list file)))

(defun office-reader-formats--word-pdf (file options)
  "Write the document to FILE as PDF; a page range uses the print route."
  (let ((spec (plist-get options :pages)))
    (if (string-blank-p (or spec ""))
        (office-reader-formats--exec 'word "file.saveAs" :path file :copy t
                                     :markup (and (plist-get options :markup) t)
                                     :strict (and (plist-get options :strict) t))
      (office-reader-formats--exec 'word "file.printPdf" :path file :range "custom"
                                   :pages spec
                                   :compress (office-reader-formats--bool t)))
    (list file)))

(defun office-reader-formats--word-png (file options)
  "Write each selected page to its own PNG."
  (let ((pages (office-reader-formats-parse-pages (plist-get options :pages)
                                                  (office-reader-word-dyn-page-count
                                                   office-reader--doc)))
        (written nil))
    (dolist (n pages)
      (let ((target (office-reader-formats--numbered file n)))
        (office-reader-formats--exec 'word "file.exportPng" :path target :page n
                                     :scale (plist-get options :scale))
        (push target written)))
    (nreverse written)))

(defconst office-reader-formats--markup-option
  '(:key :markup :type boolean :default nil :label ("메모를 함께 (인쇄 마크업)" . "Include comments (print markup)")))

(office-reader-register-save-format
 :id 'word-docx :format 'word :kind 'save :visits t :extensions '("docx")
 :label '("Word 문서" . "Word document")
 :writer #'office-reader-formats--word-save-docx)

(dolist (spec '((word-docm "docm" save ("매크로 사용 Word 문서" . "Macro-enabled Word document") nil)
                (word-dotx "dotx" save ("Word 서식 파일" . "Word template") nil)
                (word-dotm "dotm" save ("매크로 사용 Word 서식 파일" . "Macro-enabled Word template") nil)
                (word-odt "odt" save ("OpenDocument 텍스트" . "OpenDocument text") nil)
                (word-ott "ott" save ("OpenDocument 텍스트 서식 파일" . "OpenDocument text template") nil)
                (word-fodt "fodt" save ("OpenDocument 단일 XML" . "OpenDocument flat XML") nil)
                (word-rtf "rtf" save ("서식 있는 텍스트 (RTF)" . "Rich Text Format (RTF)") nil)
                (word-html "html" export ("웹 페이지 (HTML)" . "Web page (HTML)") nil)
                (word-md "md" export ("Markdown" . "Markdown") nil)
                (word-text "txt" export ("일반 텍스트" . "Plain text") ("UTF-8, 줄 끝 CRLF" . "UTF-8, CRLF line ends"))
                (word-tex "tex" export ("LaTeX" . "LaTeX") nil)
                (word-xml "xml" export ("Word XML 문서" . "Word XML document") ("Flat OPC" . "Flat OPC"))))
  (pcase-let ((`(,id ,ext ,kind ,label ,description) spec))
    (office-reader-register-save-format
     :id id :format 'word :kind kind :extensions (list ext) :label label :description description
     :options (when (memq id '(word-html word-md word-text))
                (list office-reader-formats--markup-option))
     :writer (office-reader-formats--word-copy))))

(office-reader-register-save-format
 :id 'word-wordml2003 :format 'word :extensions '("xml")
 :label '("Word 2003 XML 문서" . "Word 2003 XML document")
 :writer (office-reader-formats--word-copy "wordml2003"))

(office-reader-register-save-format
 :id 'word-pdf :format 'word :extensions '("pdf")
 :label '("PDF" . "PDF")
 :description '("쪽 범위를 주면 인쇄 경로로 씁니다" . "a page range goes through the print route")
 :options (list office-reader-formats--pages-option
                office-reader-formats--markup-option
                '(:key :strict :type boolean :default nil
                       :label ("그릴 수 없는 글자가 있으면 중단" . "Refuse when a character cannot be drawn")))
 :writer #'office-reader-formats--word-pdf)

(office-reader-register-save-format
 :id 'word-png :format 'word :output 'numbered :extensions '("png")
 :label '("쪽별 PNG 이미지" . "PNG image per page")
 :options (list office-reader-formats--pages-option
                '(:key :scale :type number :default 2.0 :label ("배율 (pt당 픽셀)" . "Scale (pixels per point)")))
 :writer #'office-reader-formats--word-png)

(office-reader-register-save-format
 :id 'word-org :format 'word :extensions '("org")
 :label '("Org 문서" . "Org mode")
 :description '("제목·표·목록·본문을 Org 문서로" . "headings, tables, lists and text as Org")
 :options (office-reader-formats--text-options)
 :writer #'office-reader-to-org-write)

(defun office-reader-formats-export-hwp-html ()
  "Export a copy of the HWP document as HTML (asks for the file name)."
  (interactive)
  (office-reader-formats--command 'export 'hwp-html nil nil (called-interactively-p 'any)))

(defun office-reader-formats-export-hwp-pdf ()
  "Export a copy of the HWP document as PDF (asks for the file name)."
  (interactive)
  (office-reader-formats--command 'export 'hwp-pdf nil nil (called-interactively-p 'any)))

;;;; Photo

(defun office-reader-formats--photo-write (copy)
  "A writer that saves the image to FILE; COPY non-nil leaves the buffer's file alone."
  (lambda (file options)
    (office-reader-require-module 'photo)
    (let ((json (json-serialize
                 (cl-loop for (key value) on options by #'cddr
                          append (list key (if value value :false))))))
      (office-reader-photo-dyn-save office-reader--doc file nil json (and copy t)))
    (unless copy
      (when (fboundp 'office-reader-photo--sync) (office-reader-photo--sync)))
    (list file)))

(defconst office-reader-formats--photo-quality
  '(:key :quality :type integer :default 90 :label ("품질 (1-100)" . "Quality (1-100)")))

(dolist (spec '((photo-psd "psd" t ("Photoshop 문서 (레이어 유지)" . "Photoshop document (keeps layers)"))
                (photo-psb "psb" t ("Photoshop 대용량 문서" . "Photoshop large document"))
                (photo-pcraft "pcraft" t ("PhotoCraft 고유 형식 (레이어 유지)" . "PhotoCraft native (keeps layers)"))
                (photo-ora "ora" t ("OpenRaster (레이어 유지)" . "OpenRaster (keeps layers)"))))
  (pcase-let ((`(,id ,ext ,visits ,label) spec))
    (office-reader-register-save-format
     :id id :format 'photo :kind 'save :visits visits :extensions (list ext) :label label
     :writer (office-reader-formats--photo-write (not visits)))))

(office-reader-register-save-format
 :id 'photo-tiff :format 'photo :kind 'save :extensions '("tif" "tiff")
 :label '("TIFF" . "TIFF")
 :description '("레이어를 유지하거나 하나로 합쳐 저장합니다. 사본으로 저장됩니다"
                . "keeps the layers or flattens them; saved as a copy")
 :options '((:key :layers :type boolean :default t :label ("레이어 유지" . "Keep layers")))
 :writer (office-reader-formats--photo-write t))

(dolist (spec '((photo-png "png" ("PNG 이미지" . "PNG image") nil)
                (photo-jpg "jpg" ("JPEG 이미지" . "JPEG image") quality)
                (photo-webp "webp" ("WebP 이미지" . "WebP image") webp)
                (photo-gif "gif" ("GIF 이미지" . "GIF image") nil)
                (photo-bmp "bmp" ("BMP 이미지" . "BMP image") nil)
                (photo-tga "tga" ("Targa 이미지" . "Targa image") nil)
                (photo-ico "ico" ("아이콘 (ICO)" . "Icon (ICO)") nil)
                (photo-qoi "qoi" ("QOI 이미지" . "QOI image") nil)
                (photo-ppm "ppm" ("PNM 이미지" . "PNM image") nil)
                (photo-exr "exr" ("OpenEXR 이미지" . "OpenEXR image") nil)
                (photo-hdr "hdr" ("Radiance HDR 이미지" . "Radiance HDR image") nil)))
  (pcase-let ((`(,id ,ext ,label ,options) spec))
    (office-reader-register-save-format
     :id id :format 'photo :kind 'export :extensions (list ext) :label label
     :options (pcase options
                ('quality (list office-reader-formats--photo-quality))
                ('webp '((:key :webpLossless :type boolean :default t :label ("무손실" . "Lossless"))
                         (:key :webpQuality :type integer :default 80
                               :label ("손실 압축 품질 (0-100)" . "Lossy quality (0-100)"))))
                (_ nil))
     :writer (office-reader-formats--photo-write t))))

(office-reader-register-save-format
 :id 'photo-pdf :format 'photo :kind 'export :extensions '("pdf")
 :label '("PDF" . "PDF")
 :description '("이미지 한 장을 PDF로 내보냅니다 (인쇄에도 사용)" . "the flattened image as a PDF (also used for printing)")
 :writer (office-reader-formats--photo-write t))

;;;; Audio (SoundCraft)

(defvar office-reader-formats--force-copy nil
  "When non-nil, audio writers always save as a copy without mutating the session.")

(defun office-reader-formats--audio-write (copy &optional fixed-format)
  "Return a writer calling `office-reader-audio-dyn-save' (COPY non-nil keeps buffer file)."
  (lambda (file options)
    (office-reader-require-module 'audio)
    (let ((as-copy (or copy office-reader-formats--force-copy))
          (json-opts (if options (apply #'office-reader-formats--params options) "{}")))
      (office-reader-audio-dyn-save
       office-reader--doc (expand-file-name file) fixed-format json-opts as-copy)
      (unless as-copy (office-reader-audio--sync)))
    (list file)))

(office-reader-register-save-format
 :id 'audio-scraft :format 'audio :kind 'save :visits t :extensions '("scraft")
 :label '("SoundCraft 프로젝트 (.scraft)" . "SoundCraft project (.scraft)")
 :description '("멀티트랙·클립·FX·자동화·MIDI를 무손실로 보존합니다" . "preserves multitrack, clips, FX, automation, and MIDI")
 :writer (office-reader-formats--audio-write nil "scraft"))

(dolist (spec '((audio-wav  "WAV 무손실" "WAV (lossless)" ("wav" "bwf" "rf64") export nil "wav")
                (audio-flac "FLAC 무손실" "FLAC (lossless)" ("flac") export nil "flac")
                (audio-aiff "AIFF 무손실" "AIFF (lossless)" ("aiff" "aif") export nil "aiff")
                (audio-raw  "RAW PCM" "RAW PCM" ("raw" "pcm") export nil "raw")
                (audio-mp3  "MP3 (내장 LAME)" "MP3 (built-in LAME)" ("mp3") export nil "mp3")
                (audio-ogg  "Ogg Vorbis (ffmpeg)" "Ogg Vorbis (ffmpeg)" ("ogg") export nil "ogg")
                (audio-opus "Opus (ffmpeg)" "Opus (ffmpeg)" ("opus") export nil "opus")
                (audio-m4a  "AAC / M4A (ffmpeg)" "AAC / M4A (ffmpeg)" ("m4a" "aac") export nil "m4a")
                (audio-caf  "CAF / ALAC (ffmpeg)" "CAF / ALAC (ffmpeg)" ("caf") export nil "caf")))
  (pcase-let ((`(,id ,ko ,en ,exts ,kind ,visits ,fmt) spec))
    (office-reader-register-save-format
     :id id :format 'audio :kind kind :visits visits :extensions exts
     :label (cons ko en)
     :writer (office-reader-formats--audio-write (eq kind 'export) fmt))))

;; The formats' own Save As and Export rows run the format picker.
(defconst office-reader-formats--menu-ids
  '((hwp ("file:save-as" . office-reader-save-as)
         ("file:export-html" . office-reader-formats-export-hwp-html)
         ("file:print-to-pdf" . office-reader-formats-export-hwp-pdf))
    (pdf ("file.save_as" . office-reader-save-as))
    (word ("file.saveAs" . office-reader-save-as) ("file.exportPng" . office-reader-export))
    (grid ("file.saveAs" . office-reader-save-as) ("file.exportCsv" . office-reader-export)
          ("file.exportHtml" . office-reader-export) ("file.exportPdf" . office-reader-export))
    (deck ("file.saveAs" . office-reader-save-as) ("file.export" . office-reader-export))
    (photo ("file.saveACopy" . office-reader-export))
    (audio ("file.save_as" . office-reader-save-as) ("file.bounce" . office-reader-export)))
  "Engine command ids of each format that run the format picker instead.")

(defun office-reader-formats--install (format)
  "Make FORMAT's Save As and Export rows run `office-reader-save-as' / `office-reader-export'."
  (pcase-dolist (`(,id . ,command) (cdr (assq format office-reader-formats--menu-ids)))
    (setf (alist-get id (alist-get format office-reader-engine-overrides) nil nil #'equal)
          command)))

(dolist (format '(hwp pdf word grid deck photo audio))
  (with-eval-after-load (intern (format "office-reader-%s" format))
    (office-reader-formats--install format)))

(provide 'office-reader-formats)
;;; office-reader-formats.el ends here
