;;; office-reader-annotate.el --- Highlights and annotations, native and in sidecar files -*- lexical-binding: t; -*-

;; Copyright (C) 2026 office-reader contributors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Two kinds of annotation (docs/specs/2026-12-12-annotations-design.md):
;;
;; - native: written into the document by the format's own feature (PDF
;;   annotations, DOCX comments, ...) through the backend's engine commands;
;; - external: records kept in a sidecar file (org, TSV or Emacs Lisp) that
;;   names positions in the document, drawn on it and never written into it.
;;   Sharing the sidecar shares the annotations.
;;
;; A record is a plist (:id :kind :location :quote :color :note :author
;; :created :modified); its location is a string such as
;; "page=3;rect=72,100.5,200,14", "sheet=Budget;range=B2:C4", "slide=4" or
;; "cfi=epubcfi(/6/8!/4/2/1:0)".  Sidecar files are parsed, never evaluated.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)

(declare-function org-mode "org")
(declare-function org-collect-keywords "org")
(declare-function org-map-entries "org")
(declare-function org-entry-get "org")
(declare-function org-entry-put "org")
(declare-function org-get-heading "org")
(declare-function org-end-of-meta-data "org")
(declare-function org-end-of-subtree "org")
(declare-function org-back-to-heading "org")
(declare-function org-cut-subtree "org")
(declare-function office-reader-pdf--selected "office-reader-pdf")

(defgroup office-reader-annotation nil
  "Highlights and annotations in office-reader documents."
  :group 'office-reader
  :prefix "office-reader-annotation-")

(defcustom office-reader-annotation-format 'org
  "Encoding of new sidecar files: `org', `tsv' or `el'."
  :type '(choice (const org) (const tsv) (const el)))

(defcustom office-reader-annotation-directory
  (locate-user-emacs-file "office-reader/annotations/")
  "Second place sidecars are looked for, and where new ones go when the
document's folder is not writable."
  :type 'directory)

(defcustom office-reader-annotation-org-files nil
  "Org files whose headings may annotate documents.
A file applies to a document when its #+OFFICE_READER_DOCUMENT: keyword or
an org-noter :NOTER_DOCUMENT: property names the document."
  :type '(repeat file))

(defcustom office-reader-annotation-colors
  '(("yellow" . "#ffd400") ("green" . "#4cd964") ("blue" . "#5ac8fa")
    ("pink" . "#ff6fae") ("orange" . "#ff9500") ("purple" . "#af52de"))
  "Named highlight colours (name . #rrggbb)."
  :type '(alist :key-type string :value-type color))

(defcustom office-reader-annotation-default-color "yellow"
  "Colour of new highlights: a name in `office-reader-annotation-colors' or #rrggbb."
  :type 'string)

(defcustom office-reader-annotation-opacity 0.35
  "Fill opacity of highlights drawn on pages."
  :type 'number)

(defconst office-reader-annotation-fields
  '(id kind location quote color note author created modified style)
  "Record fields, in the column order of TSV sidecars.
`style' came last so that sidecars written without it still read.")

(defconst office-reader-annotation-styles
  '(highlight underline squiggly strikethrough)
  "How an annotation marks its text; an empty `style' field means `highlight'.")

(defconst office-reader-annotation-sidecar-suffixes
  '((org . ".annotations.org") (tsv . ".annotations.tsv") (el . ".annotations.el"))
  "Sidecar file name suffix per encoding, appended to the document's name.")

;;;; Locations

(defun office-reader-annotation-parse-location (string)
  "Plist of the location STRING: :page :rects :sheet :range :slide :shape :cfi.
Pages and slides are 1-based; each rect is (X Y W H).  A `cfi=' part runs to
the end of STRING, since a CFI may itself contain `;'."
  (let ((rest (string-trim (or string "")))
        (plist nil)
        (rects nil))
    (while (not (string-empty-p rest))
      (if (string-prefix-p "cfi=" rest)
          (setq plist (plist-put plist :cfi (substring rest 4))
                rest "")
        (let* ((end (or (string-search ";" rest) (length rest)))
               (part (substring rest 0 end))
               (eq (string-search "=" part)))
          (setq rest (string-trim-left (substring rest (min (length rest) (1+ end)))))
          (unless eq
            (error "Bad annotation location part %S in %S" part string))
          (let ((key (substring part 0 eq))
                (value (substring part (1+ eq))))
            (pcase key
              ("page" (setq plist (plist-put plist :page (string-to-number value))))
              ("slide" (setq plist (plist-put plist :slide (string-to-number value))))
              ("shape" (setq plist (plist-put plist :shape value)))
              ("sheet" (setq plist (plist-put plist :sheet value)))
              ("range" (setq plist (plist-put plist :range value)))
              ("vpos" (setq plist (plist-put plist :vpos (string-to-number value))))
              ("rect"
               (let ((nums (mapcar #'string-to-number (split-string value ","))))
                 (unless (= (length nums) 4)
                   (error "Bad annotation rect %S in %S" value string))
                 (push nums rects)))
              (_ (error "Unknown annotation location key %S in %S" key string)))))))
    (when rects
      (setq plist (plist-put plist :rects (nreverse rects))))
    plist))

(defun office-reader-annotation--number (n)
  "N to two decimals, without trailing zeros (100.5, 72)."
  (let ((r (/ (fround (float (* n 100))) 100.0)))
    (if (= r (ftruncate r)) (number-to-string (truncate r)) (number-to-string r))))

(defun office-reader-annotation-format-location (plist)
  "Location string of PLIST, the inverse of `office-reader-annotation-parse-location'."
  (string-join
   (append
    (cl-loop for (key . name) in '((:page . "page") (:vpos . "vpos") (:sheet . "sheet")
                                   (:range . "range") (:slide . "slide") (:shape . "shape"))
             for value = (plist-get plist key)
             when value collect (format "%s=%s" name (if (numberp value)
                                                         (office-reader-annotation--number value)
                                                       value)))
    (mapcar (lambda (r) (concat "rect=" (mapconcat #'office-reader-annotation--number r ",")))
            (plist-get plist :rects))
    (when-let* ((cfi (plist-get plist :cfi))) (list (concat "cfi=" cfi))))
   ";"))

;;;; Records

(defun office-reader-annotation--now ()
  "The current time in ISO 8601."
  (format-time-string "%FT%T%z"))

(defun office-reader-annotation-new (kind location quote &optional note color style)
  "A new record of KIND (`highlight' or `note') at LOCATION (a string).
STYLE is one of `office-reader-annotation-styles' (default `highlight')."
  (list :id (format "%08x" (random #xffffffff))
        :kind (symbol-name kind) :location location :quote (or quote "")
        :color (or color office-reader-annotation-default-color) :note (or note "")
        :author (or user-full-name "") :created (office-reader-annotation--now) :modified ""
        :style (if style (symbol-name style) "")))

(defun office-reader-annotation--normalize (record)
  "RECORD with every field a string, as all encodings store them."
  (cl-loop for field in office-reader-annotation-fields
           for key = (intern (concat ":" (symbol-name field)))
           for value = (plist-get record key)
           append (list key (cond ((null value) "")
                                  ((symbolp value) (symbol-name value))
                                  ((stringp value) value)
                                  (t (format "%s" value))))))

(defun office-reader-annotation-style (record)
  "The style symbol of RECORD (see `office-reader-annotation-styles')."
  (let ((style (intern (or (plist-get record :style) ""))))
    (if (memq style office-reader-annotation-styles) style 'highlight)))

(defun office-reader-annotation-color (record)
  "The #rrggbb colour of RECORD."
  (let ((c (plist-get record :color)))
    (cond ((and c (string-prefix-p "#" c)) c)
          ((cdr (assoc c office-reader-annotation-colors)))
          (t (cdr (assoc office-reader-annotation-default-color office-reader-annotation-colors))))))

;;;; Sidecar encodings

(cl-defstruct (office-reader-annotation-sidecar
               (:constructor office-reader-annotation-sidecar-create)
               (:copier nil))
  "Annotations of one document, as read from or written to FILE."
  file encoding document sha256 records read-only)

(defun office-reader-annotation--encoding (file)
  "Encoding of sidecar FILE from its extension."
  (pcase (downcase (or (file-name-extension file) ""))
    ("org" 'org) ("tsv" 'tsv) ("el" 'el)
    (ext (error "Unknown annotation file type .%s (org, tsv, el): %s" ext file))))

;;;;; Emacs Lisp

(defun office-reader-annotation--read-el (file)
  "Sidecar read from the Emacs Lisp FILE (read, never evaluated)."
  (let ((form (with-temp-buffer
                (insert-file-contents file)
                (goto-char (point-min))
                (condition-case err (read (current-buffer))
                  (error (error "%s is not a readable annotation form: %s"
                                file (error-message-string err)))))))
    (unless (and (consp form) (eq (car form) 'office-reader-annotations))
      (error "%s does not hold an (office-reader-annotations ...) form" file))
    (let ((props (cdr form)))
      (office-reader-annotation-sidecar-create
       :file file :encoding 'el
       :document (plist-get props :document) :sha256 (plist-get props :sha256)
       :records (mapcar #'office-reader-annotation--normalize (plist-get props :records))))))

(defun office-reader-annotation--write-el (sidecar)
  "Write SIDECAR as an Emacs Lisp form."
  (with-temp-file (office-reader-annotation-sidecar-file sidecar)
    (insert ";; -*- mode: lisp-data; coding: utf-8 -*-\n"
            ";; office-reader annotations (docs/specs/2026-12-12-annotations-design.md)\n")
    (let ((print-length nil) (print-level nil) (print-escape-newlines t))
      (insert "(office-reader-annotations\n :document "
              (prin1-to-string (office-reader-annotation-sidecar-document sidecar))
              " :sha256 " (prin1-to-string (office-reader-annotation-sidecar-sha256 sidecar))
              "\n :records\n (")
      (let ((first t))
        (dolist (r (office-reader-annotation-sidecar-records sidecar))
          (unless first (insert "\n  "))
          (setq first nil)
          (insert (prin1-to-string (office-reader-annotation--normalize r)))))
      (insert "))\n"))))

;;;;; TSV

(defun office-reader-annotation--tsv-escape (s)
  "S with backslash, tab and newline escaped."
  (replace-regexp-in-string
   "[\\\t\n\r]" (lambda (m) (pcase m ("\\" "\\\\\\\\") ("\t" "\\\\t") ("\n" "\\\\n") ("\r" "\\\\r")))
   s t))

(defun office-reader-annotation--tsv-unescape (s)
  "Undo `office-reader-annotation--tsv-escape' on S."
  (replace-regexp-in-string
   "\\\\\\([\\\\tnr]\\)"
   (lambda (m) (pcase (match-string 1 m) ("\\" "\\") ("t" "\t") ("n" "\n") ("r" "\r")))
   s t t))

(defun office-reader-annotation--read-tsv (file)
  "Sidecar read from the TSV FILE."
  (let (document sha256 columns records)
    (with-temp-buffer
      (insert-file-contents file)
      (dolist (line (split-string (buffer-string) "\r?\n" t))
        (cond
         ((string-match "\\`#document:[ \t]*\\(.*\\)" line) (setq document (match-string 1 line)))
         ((string-match "\\`#sha256:[ \t]*\\(.*\\)" line) (setq sha256 (match-string 1 line)))
         ((string-prefix-p "#" line))
         ((null columns)
          (setq columns (mapcar #'intern (split-string line "\t")))
          (unless (and (memq 'id columns) (memq 'location columns))
            (error "%s: the header must name at least the id and location columns" file)))
         (t
          (let ((values (split-string line "\t")))
            (push (office-reader-annotation--normalize
                   (cl-loop for col in columns
                            for v in values
                            when (memq col office-reader-annotation-fields)
                            append (list (intern (concat ":" (symbol-name col)))
                                         (office-reader-annotation--tsv-unescape v))))
                  records))))))
    (office-reader-annotation-sidecar-create
     :file file :encoding 'tsv :document document :sha256 sha256 :records (nreverse records))))

(defun office-reader-annotation--write-tsv (sidecar)
  "Write SIDECAR as TSV."
  (with-temp-file (office-reader-annotation-sidecar-file sidecar)
    (when-let* ((d (office-reader-annotation-sidecar-document sidecar)))
      (insert "#document: " d "\n"))
    (when-let* ((h (office-reader-annotation-sidecar-sha256 sidecar)))
      (insert "#sha256: " h "\n"))
    (insert (mapconcat #'symbol-name office-reader-annotation-fields "\t") "\n")
    (dolist (r (office-reader-annotation-sidecar-records sidecar))
      (insert (mapconcat (lambda (f)
                           (office-reader-annotation--tsv-escape
                            (plist-get (office-reader-annotation--normalize r)
                                       (intern (concat ":" (symbol-name f))))))
                         office-reader-annotation-fields "\t")
              "\n"))))

;;;;; Org

(defmacro office-reader-annotation--with-org (file &rest body)
  "Run BODY in a temporary Org buffer holding FILE (or empty if it is missing)."
  (declare (indent 1))
  `(with-temp-buffer
     (require 'org)
     (when (file-exists-p ,file) (insert-file-contents ,file))
     (let ((org-inhibit-startup t))
       (delay-mode-hooks (org-mode)))
     (goto-char (point-min))
     ,@body))

(defun office-reader-annotation--org-body ()
  "Text of the entry at point after its heading and drawers, before any child."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (outline-next-heading) (point))))
      (org-end-of-meta-data t)
      (string-trim (buffer-substring-no-properties (min (point) end) end)))))

(defun office-reader-annotation--noter-location (value)
  "Location string of an org-noter NOTER_PAGE VALUE: \"3\" or \"(3 . 0.4)\"."
  (let ((v (condition-case nil (car (read-from-string value)) (error nil))))
    (pcase v
      ((pred integerp) (format "page=%d" v))
      (`(,(and page (pred integerp)) . ,(and vpos (pred numberp)))
       (format "page=%d;vpos=%s" page (office-reader-annotation--number vpos)))
      (`(,(and page (pred integerp)) ,(and vpos (pred numberp)) . ,_)
       (format "page=%d;vpos=%s" page (office-reader-annotation--number vpos))))))

(defun office-reader-annotation--read-org (file)
  "Sidecar read from the Org FILE: OR_* headings, or org-noter NOTER_PAGE ones."
  (office-reader-annotation--with-org file
    (let* ((keywords (org-collect-keywords '("OFFICE_READER_DOCUMENT" "OFFICE_READER_SHA256")))
           (document (cadr (assoc "OFFICE_READER_DOCUMENT" keywords)))
           (sha256 (cadr (assoc "OFFICE_READER_SHA256" keywords)))
           (noter nil)
           (records nil))
      (org-map-entries
       (lambda ()
         (let ((location (org-entry-get nil "OR_LOCATION"))
               (noter-doc (org-entry-get nil "NOTER_DOCUMENT"))
               (noter-page (org-entry-get nil "NOTER_PAGE")))
           (when noter-doc
             (setq noter t document (or document noter-doc)))
           (cond
            (location
             (push (office-reader-annotation--normalize
                    (list :id (or (org-entry-get nil "OR_ID") (format "org-%d" (point)))
                          :kind (or (org-entry-get nil "OR_KIND") "note")
                          :location location
                          :quote (or (org-entry-get nil "OR_QUOTE")
                                     (org-get-heading t t t t))
                          :color (org-entry-get nil "OR_COLOR")
                          :note (office-reader-annotation--office-reader-body)
                          :author (org-entry-get nil "OR_AUTHOR")
                          :created (org-entry-get nil "OR_CREATED")
                          :modified (org-entry-get nil "OR_MODIFIED")
                          :style (org-entry-get nil "OR_STYLE")))
                   records))
            ((and noter-page (office-reader-annotation--noter-location noter-page))
             (setq noter t)
             (push (office-reader-annotation--normalize
                    (list :id (format "noter-%d" (point)) :kind "note"
                          :location (office-reader-annotation--noter-location noter-page)
                          :quote (org-get-heading t t t t)
                          :note (office-reader-annotation--office-reader-body)))
                   records))))))
      (office-reader-annotation-sidecar-create
       :file file :encoding 'org :document document :sha256 sha256
       :records (nreverse records) :read-only noter))))

(defun office-reader-annotation--office-reader-body ()
  "Body text of the Org entry at point."
  (office-reader-annotation--org-body))

(defun office-reader-annotation--org-heading (record)
  "Heading text of RECORD: its quote shortened, else its kind."
  (let ((q (string-trim (replace-regexp-in-string "[\n\t ]+" " " (plist-get record :quote)))))
    (if (string-empty-p q)
        (capitalize (plist-get record :kind))
      (truncate-string-to-width q 72 nil nil "…"))))

(defun office-reader-annotation--org-insert (record)
  "Insert RECORD as a top-level Org entry at point."
  (let ((r (office-reader-annotation--normalize record)))
    (insert "* " (office-reader-annotation--org-heading r) "\n:PROPERTIES:\n")
    (dolist (field '(id kind location quote color author created modified style))
      (let ((v (plist-get r (intern (concat ":" (symbol-name field))))))
        (unless (or (string-empty-p v)
                    (and (eq field 'quote) (equal v (office-reader-annotation--org-heading r))))
          (insert (format ":OR_%s: %s\n" (upcase (symbol-name field))
                          (replace-regexp-in-string "\n" " " v))))))
    (insert ":END:\n")
    (unless (string-empty-p (plist-get r :note))
      (insert (plist-get r :note) "\n"))))

(defun office-reader-annotation--org-find (id)
  "Move to the Org entry whose OR_ID is ID; nil when there is none."
  (goto-char (point-min))
  (let ((case-fold-search t))
    (cl-loop while (re-search-forward (format "^[ \t]*:OR_ID:[ \t]+%s[ \t]*$" (regexp-quote id)) nil t)
             do (progn (org-back-to-heading t) (cl-return t)))))

(defun office-reader-annotation--write-org (sidecar &optional changed removed)
  "Write SIDECAR's records to its Org file, keeping text the user added.
CHANGED records replace (or are appended as) entries with their ids;
REMOVED ids are cut.  Without either, the file is written afresh."
  (let ((file (office-reader-annotation-sidecar-file sidecar)))
    (office-reader-annotation--with-org file
      (if (file-exists-p file)
          (progn
            (dolist (id removed)
              (when (office-reader-annotation--org-find id)
                (org-cut-subtree)))
            (dolist (r (or changed (unless removed
                                     (office-reader-annotation-sidecar-records sidecar))))
              (if (office-reader-annotation--org-find (plist-get r :id))
                  (let ((start (point)))
                    (org-end-of-subtree t t)
                    (delete-region start (point))
                    (office-reader-annotation--org-insert r))
                (goto-char (point-max))
                (unless (bolp) (insert "\n"))
                (office-reader-annotation--org-insert r))))
        (insert "#+TITLE: Annotations: " (or (office-reader-annotation-sidecar-document sidecar) "") "\n"
                "#+OFFICE_READER_DOCUMENT: " (or (office-reader-annotation-sidecar-document sidecar) "") "\n"
                "#+OFFICE_READER_SHA256: " (or (office-reader-annotation-sidecar-sha256 sidecar) "") "\n\n")
        (dolist (r (office-reader-annotation-sidecar-records sidecar))
          (office-reader-annotation--org-insert r)))
      (let ((coding-system-for-write 'utf-8))
        (write-region (point-min) (point-max) file nil 'silent)))))

;;;;; Dispatch

(defun office-reader-annotation-read (file)
  "Read the sidecar FILE in whichever encoding its extension names."
  (pcase (office-reader-annotation--encoding file)
    ('org (office-reader-annotation--read-org file))
    ('tsv (office-reader-annotation--read-tsv file))
    ('el (office-reader-annotation--read-el file))))

(defun office-reader-annotation-write (sidecar &optional changed removed)
  "Write SIDECAR to its file; CHANGED and REMOVED narrow an Org rewrite."
  (when (office-reader-annotation-sidecar-read-only sidecar)
    (user-error "%s is an org-noter file; office-reader shows it but does not rewrite it"
                (office-reader-annotation-sidecar-file sidecar)))
  (make-directory (file-name-directory (office-reader-annotation-sidecar-file sidecar)) t)
  (pcase (office-reader-annotation-sidecar-encoding sidecar)
    ('org (office-reader-annotation--write-org sidecar changed removed))
    ('tsv (office-reader-annotation--write-tsv sidecar))
    ('el (office-reader-annotation--write-el sidecar))))

;;;; Discovery

(defun office-reader-annotation-document-sha256 (file)
  "SHA-256 of the document FILE's bytes."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (secure-hash 'sha256 (current-buffer))))

(defun office-reader-annotation-sidecar-candidates (file)
  "Sidecar files that may annotate the document FILE, existing or not."
  (let ((name (file-name-nondirectory file)))
    (cl-loop for dir in (delete-dups (list (file-name-directory (expand-file-name file))
                                           (file-name-as-directory
                                            (expand-file-name office-reader-annotation-directory))))
             append (cl-loop for (_ . suffix) in office-reader-annotation-sidecar-suffixes
                             collect (expand-file-name (concat name suffix) dir)))))

(defun office-reader-annotation-discover (file)
  "Sidecars of the document FILE: beside it, in the annotation directory, and
the `office-reader-annotation-org-files' that name it."
  (let* ((name (file-name-nondirectory file))
         (found (cl-loop for f in (office-reader-annotation-sidecar-candidates file)
                         when (file-readable-p f)
                         collect (office-reader-annotation-read f)))
         (sha nil))
    (dolist (org office-reader-annotation-org-files)
      (let ((org (expand-file-name org)))
        (when (and (file-readable-p org)
                   (not (cl-find org found :key #'office-reader-annotation-sidecar-file
                                 :test #'file-equal-p)))
          (let* ((sidecar (office-reader-annotation-read org))
                 (doc (office-reader-annotation-sidecar-document sidecar)))
            (when (and doc
                       (or (equal (file-name-nondirectory doc) name)
                           (and (office-reader-annotation-sidecar-sha256 sidecar)
                                (equal (office-reader-annotation-sidecar-sha256 sidecar)
                                       (or sha (setq sha (office-reader-annotation-document-sha256 file)))))))
              (push sidecar found))))))
    found))

;;;; Buffer state

(defvar-local office-reader-annotation--sidecars nil
  "Sidecars loaded for this document, first is where new records go.")

(defvar-local office-reader-annotation--anchored nil
  "Hash table id -> location plist re-anchored for this document version.")

(defun office-reader-annotation-records ()
  "External records of this buffer (merged by id, first sidecar wins)."
  (let ((seen (make-hash-table :test #'equal)) (out nil))
    (dolist (sc office-reader-annotation--sidecars)
      (dolist (r (office-reader-annotation-sidecar-records sc))
        (unless (gethash (plist-get r :id) seen)
          (puthash (plist-get r :id) t seen)
          (push r out))))
    (nreverse out)))

(defun office-reader-annotation--writable-sidecar ()
  "The sidecar new records go to, created beside the document when needed."
  (or (cl-find-if-not #'office-reader-annotation-sidecar-read-only office-reader-annotation--sidecars)
      (let* ((file (buffer-file-name))
             (suffix (alist-get office-reader-annotation-format office-reader-annotation-sidecar-suffixes))
             (beside (concat file suffix))
             (target (if (file-writable-p beside) beside
                       (expand-file-name (concat (file-name-nondirectory file) suffix)
                                         office-reader-annotation-directory)))
             (sc (office-reader-annotation-sidecar-create
                  :file target :encoding office-reader-annotation-format
                  :document (file-name-nondirectory file)
                  :sha256 (office-reader-annotation-document-sha256 file))))
        (setq office-reader-annotation--sidecars (append office-reader-annotation--sidecars (list sc)))
        sc)))

(defun office-reader-annotation-location (record)
  "Location plist of RECORD for the document as it is now (re-anchored)."
  (or (and office-reader-annotation--anchored
           (gethash (plist-get record :id) office-reader-annotation--anchored))
      (office-reader-annotation-parse-location (plist-get record :location))))

(defun office-reader-annotation--reanchor ()
  "Find each record's quote again when the document changed since its sidecar."
  (setq office-reader-annotation--anchored (make-hash-table :test #'equal))
  (let ((sha (and (buffer-file-name) (file-exists-p (buffer-file-name))
                  (office-reader-annotation-document-sha256 (buffer-file-name)))))
    (dolist (sc office-reader-annotation--sidecars)
      (let ((stored (office-reader-annotation-sidecar-sha256 sc)))
        (when (and stored (not (string-empty-p stored)) sha (not (equal stored sha)))
          (dolist (r (office-reader-annotation-sidecar-records sc))
            (let ((loc (office-reader-annotation-parse-location (plist-get r :location)))
                  (text (plist-get r :quote)))
              (when (and (plist-get loc :rects) (not (string-empty-p text)))
                (puthash (plist-get r :id)
                         (or (office-reader-annotation--find-quote text (plist-get loc :page))
                             (plist-put (copy-sequence loc) :orphaned t))
                         office-reader-annotation--anchored)))))))))

(defun office-reader-annotation--find-quote (quote page)
  "Location plist of QUOTE's match nearest 1-based PAGE, or nil."
  (let* ((hits (condition-case nil
                   (office-reader-backend-search office-reader-format office-reader--doc
                                                 quote nil 200)
                 (error nil)))
         (best (car (sort (cl-remove-if-not (lambda (h) (nth 3 h)) hits)
                          (lambda (a b) (< (abs (- (1+ (car a)) page))
                                           (abs (- (1+ (car b)) page))))))))
    (when best
      (list :page (1+ (car best))
            :rects (cl-loop for r in (nth 3 best)
                            for b = (plist-get r :bounds)
                            collect (list (plist-get b :x) (plist-get b :y)
                                          (plist-get b :width) (plist-get b :height)))))))

(defun office-reader-annotation-load-for-buffer ()
  "Load the sidecars of this buffer's document and draw them."
  (when (buffer-file-name)
    (setq office-reader-annotation--sidecars
          (condition-case err (office-reader-annotation-discover (buffer-file-name))
            (error (message "office-reader: annotations not loaded: %s" (error-message-string err))
                   nil)))
    (office-reader-annotation--reanchor)
    (office-reader-annotation--refresh)))

;;;; Anchors from the selection (per format)

(cl-defgeneric office-reader-annotation-selection (format doc)
  "Plist (:location PLIST :quote STRING) of the selection in DOC, or nil.")

(cl-defmethod office-reader-annotation-selection (_format doc)
  "Paged formats: the backend's selection rectangles on their first page."
  (let ((rects (and office-reader--selection-rects office-reader--selection-rects)))
    (when rects
      (let ((page (plist-get (car rects) :page)))
        (list :location
              (list :page (1+ page)
                    :rects (cl-loop for r in rects
                                    when (eql (plist-get r :page) page)
                                    collect (let ((b (plist-get r :bounds)))
                                              (list (plist-get b :x) (plist-get b :y)
                                                    (plist-get b :width) (plist-get b :height)))))
              :quote (or (office-reader-annotation-selection-text office-reader-format doc) ""))))))

(cl-defgeneric office-reader-annotation-selection-text (format doc)
  "Text of the selection in DOC, or nil.")

(cl-defmethod office-reader-annotation-selection-text (_format _doc) nil)

(cl-defmethod office-reader-annotation-selection-text ((_ (eql pdf)) doc)
  (plist-get (office-reader-pdf--selected doc) :text))

(cl-defmethod office-reader-annotation-selection-text ((_ (eql word)) doc)
  (plist-get (office-reader-backend-execute 'word doc "edit.copy" nil) :text))

(cl-defmethod office-reader-annotation-selection-text ((_ (eql hwp)) doc)
  (plist-get (office-reader-backend-execute 'hwp doc "edit:copy" nil) :text))

(cl-defmethod office-reader-annotation-selection ((_ (eql pdf)) doc)
  (when-let* ((sel (office-reader-pdf--selected doc)))
    (list :location (list :page (1+ (plist-get sel :page))
                          :rects (mapcar (pcase-lambda (`(,x0 ,y0 ,x1 ,y1))
                                           (list x0 y0 (- x1 x0) (- y1 y0)))
                                         (plist-get sel :rects)))
          :quote (or (plist-get sel :text) ""))))

;;;; Drawing on pages

(defun office-reader-annotation-page-decorations (page)
  "Decorations of 0-based PAGE for `office-reader-page-decoration-functions'."
  (when office-reader-annotations-mode
    (cl-loop for r in (office-reader-annotation-records)
             for loc = (office-reader-annotation-location r)
             when (and (eql (plist-get loc :page) (1+ page)) (not (plist-get loc :orphaned)))
             append
             (let ((color (office-reader-annotation-color r))
                   (note (unless (string-empty-p (plist-get r :note)) (plist-get r :note)))
                   (rects (plist-get loc :rects)))
               (if rects
                   (cl-loop for (x y w h) in rects
                            for first = t then nil
                            collect (list :bounds (list :x x :y y :width w :height h)
                                          :color color :opacity office-reader-annotation-opacity
                                          :underline (equal (plist-get r :kind) "note")
                                          :note (and first note) :id (plist-get r :id)))
                 ;; A page note without rectangles: a marker at the left margin.
                 (let* ((size (office-reader-backend-page-size office-reader-format office-reader--doc page))
                        (y (* (or (plist-get loc :vpos) 0.05) (cdr size))))
                   (list (list :bounds (list :x 4 :y y :width 14 :height 14)
                               :color color :opacity 0.9 :marker t
                               :note (or note (plist-get r :quote)) :id (plist-get r :id)))))))))

(defun office-reader-annotation--refresh ()
  "Redraw the pages with the current annotations."
  ;; Paged views keep a page cache; grids, decks and EPUB draw their own way.
  (when (and (derived-mode-p 'office-reader-mode) office-reader--doc office-reader--cache)
    (office-reader--cache-clear office-reader--cache)
    (office-reader--redisplay)))

(define-minor-mode office-reader-annotations-mode
  "Draw external highlights and notes on office-reader pages."
  :init-value t
  :lighter nil
  (when (derived-mode-p 'office-reader-mode)
    (if office-reader-annotations-mode
        (add-hook 'office-reader-page-decoration-functions
                  #'office-reader-annotation-page-decorations nil t)
      (remove-hook 'office-reader-page-decoration-functions
                   #'office-reader-annotation-page-decorations t))
    (office-reader-annotation--refresh)))

;;;; Commands

(defun office-reader-annotation--require-selection ()
  "The selection anchor, or a user error."
  (or (office-reader-annotation-selection office-reader-format office-reader--doc)
      (user-error "Select text first (drag with the mouse)")))

(defun office-reader-annotation--read-color ()
  "Read a colour name with completion."
  (completing-read "Colour: " (mapcar #'car office-reader-annotation-colors)
                   nil nil nil nil office-reader-annotation-default-color))

(defun office-reader-annotation--add (record)
  "Store RECORD in the writable sidecar and redraw."
  (let ((sc (office-reader-annotation--writable-sidecar)))
    (setf (office-reader-annotation-sidecar-records sc)
          (append (office-reader-annotation-sidecar-records sc) (list record)))
    (office-reader-annotation-write sc (list record))
    (office-reader-annotation--refresh)
    (message "Annotation saved in %s" (abbreviate-file-name (office-reader-annotation-sidecar-file sc)))
    record))

(defun office-reader-annotate-highlight (color)
  "Highlight the selection in COLOR, in the document's sidecar file."
  (interactive (list (if current-prefix-arg (office-reader-annotation--read-color)
                       office-reader-annotation-default-color)))
  (office-reader--require-doc)
  (let ((anchor (office-reader-annotation--require-selection)))
    (office-reader-annotation--add
     (office-reader-annotation-new 'highlight
                                   (office-reader-annotation-format-location (plist-get anchor :location))
                                   (plist-get anchor :quote) nil color))))

(defun office-reader-annotate-note (note)
  "Attach NOTE to the selection, or to the current page without one."
  (interactive (list (read-string "Note: ")))
  (office-reader--require-doc)
  (let* ((anchor (or (office-reader-annotation-selection office-reader-format office-reader--doc)
                     (list :location (list :page (1+ (office-reader-current-page))) :quote ""))))
    (office-reader-annotation--add
     (office-reader-annotation-new 'note
                                   (office-reader-annotation-format-location (plist-get anchor :location))
                                   (plist-get anchor :quote) note))))

(defun office-reader-annotations-load (file)
  "Load the shared sidecar FILE for this document."
  (interactive (list (read-file-name "Annotation file (org, tsv, el): " nil nil t)))
  (office-reader--require-doc)
  (let ((sc (office-reader-annotation-read (expand-file-name file))))
    (setq office-reader-annotation--sidecars
          (cons sc (cl-remove (office-reader-annotation-sidecar-file sc)
                              office-reader-annotation--sidecars
                              :key #'office-reader-annotation-sidecar-file :test #'equal)))
    (office-reader-annotation--reanchor)
    (office-reader-annotation--refresh)
    (message "Loaded %d annotations from %s"
             (length (office-reader-annotation-sidecar-records sc)) (abbreviate-file-name file))
    sc))

(defun office-reader-annotations-export (file)
  "Write this document's external annotations to FILE (org, tsv or el by extension)."
  (interactive (list (read-file-name "Export annotations to: " nil nil nil
                                     (concat (file-name-nondirectory (buffer-file-name)) ".annotations.org"))))
  (office-reader--require-doc)
  (let ((sc (office-reader-annotation-sidecar-create
             :file (expand-file-name file) :encoding (office-reader-annotation--encoding file)
             :document (file-name-nondirectory (buffer-file-name))
             :sha256 (office-reader-annotation-document-sha256 (buffer-file-name))
             :records (office-reader-annotation-records))))
    (when (file-exists-p (office-reader-annotation-sidecar-file sc))
      (delete-file (office-reader-annotation-sidecar-file sc)))
    (office-reader-annotation-write sc)
    (message "Exported %d annotations to %s"
             (length (office-reader-annotation-sidecar-records sc)) (abbreviate-file-name file))
    sc))

(defun office-reader-annotation--sidecar-of (id)
  "The loaded sidecar holding record ID."
  (cl-find-if (lambda (sc) (cl-find id (office-reader-annotation-sidecar-records sc)
                                    :key (lambda (r) (plist-get r :id)) :test #'equal))
              office-reader-annotation--sidecars))

(defun office-reader-annotation--choose ()
  "Read an annotation of this buffer with completion; return its record."
  (let* ((records (office-reader-annotation-records))
         (choices (mapcar (lambda (r)
                            (cons (format "%s  %s  %s" (plist-get r :location)
                                          (office-reader-annotation--org-heading r)
                                          (plist-get r :note))
                                  r))
                          records)))
    (unless records (user-error "No annotations"))
    (cdr (assoc (completing-read "Annotation: " choices nil t) choices))))

(defun office-reader-annotation-delete (record)
  "Delete the external annotation RECORD."
  (interactive (list (office-reader-annotation--choose)))
  (let ((sc (office-reader-annotation--sidecar-of (plist-get record :id))))
    (setf (office-reader-annotation-sidecar-records sc)
          (cl-remove (plist-get record :id) (office-reader-annotation-sidecar-records sc)
                     :key (lambda (r) (plist-get r :id)) :test #'equal))
    (office-reader-annotation-write sc nil (list (plist-get record :id)))
    (office-reader-annotation--refresh)))

(defun office-reader-annotation-edit (record note color)
  "Change RECORD's NOTE and COLOR."
  (interactive (let ((r (office-reader-annotation--choose)))
                 (list r (read-string "Note: " (plist-get r :note))
                       (office-reader-annotation--read-color))))
  (let* ((sc (office-reader-annotation--sidecar-of (plist-get record :id)))
         (new (plist-put (plist-put (plist-put (copy-sequence record) :note note) :color color)
                         :modified (office-reader-annotation--now))))
    (setf (office-reader-annotation-sidecar-records sc)
          (mapcar (lambda (r) (if (equal (plist-get r :id) (plist-get record :id)) new r))
                  (office-reader-annotation-sidecar-records sc)))
    (office-reader-annotation-write sc (list new))
    (office-reader-annotation--refresh)
    new))

(defun office-reader-annotation-goto (record)
  "Show the position of RECORD."
  (interactive (list (office-reader-annotation--choose)))
  (let ((loc (office-reader-annotation-location record)))
    (cond ((plist-get loc :page) (office-reader-goto-page (plist-get loc :page)))
          ((plist-get loc :slide) (office-reader-goto-page (plist-get loc :slide)))
          (t (office-reader-annotation-goto-location office-reader-format loc)))))

(cl-defgeneric office-reader-annotation-goto-location (format location)
  "Show LOCATION (a plist) in a FORMAT document.")

(cl-defmethod office-reader-annotation-goto-location (format _location)
  (user-error "office-reader: %s documents cannot show this annotation's location yet" format))

(defun office-reader-annotation--sorted ()
  "Records in document order (page or slide, then vertical position)."
  (sort (copy-sequence (office-reader-annotation-records))
        (lambda (a b)
          (let ((la (office-reader-annotation-location a))
                (lb (office-reader-annotation-location b)))
            (cl-flet ((key (l) (list (or (plist-get l :page) (plist-get l :slide) 0)
                                     (or (nth 1 (car (plist-get l :rects))) 0))))
              (let ((ka (key la)) (kb (key lb)))
                (or (< (car ka) (car kb))
                    (and (= (car ka) (car kb)) (< (cadr ka) (cadr kb))))))))))

(defun office-reader-annotation-next (&optional n)
  "Go to the Nth next annotation after the current page (previous when N < 0)."
  (interactive "p")
  (office-reader--require-doc)
  (let* ((page (1+ (office-reader-current-page)))
         (pages (delete-dups (mapcar (lambda (r) (let ((l (office-reader-annotation-location r)))
                                                   (or (plist-get l :page) (plist-get l :slide))))
                                     (office-reader-annotation--sorted))))
         (pages (delq nil pages))
         (target (if (> (or n 1) 0)
                     (nth (1- n) (cl-remove-if-not (lambda (p) (> p page)) pages))
                   (nth (1- (- n)) (reverse (cl-remove-if-not (lambda (p) (< p page)) pages))))))
    (unless target (user-error "No more annotations"))
    (office-reader-goto-page target)))

(defun office-reader-annotation-previous (&optional n)
  "Go to the Nth previous annotation."
  (interactive "p")
  (office-reader-annotation-next (- (or n 1))))

;;;;; List buffer

(defvar-local office-reader-annotation--list-source nil
  "The document buffer an annotation list shows.")

(define-derived-mode office-reader-annotation-list-mode tabulated-list-mode "Annotations"
  "Annotations of an office-reader document; RET shows one."
  (setq tabulated-list-format [("Where" 22 t) ("Kind" 9 t) ("Text" 40 t) ("Note" 0 nil)])
  (tabulated-list-init-header))

(define-key office-reader-annotation-list-mode-map (kbd "RET") #'office-reader-annotation-list-visit)
(define-key office-reader-annotation-list-mode-map (kbd "d") #'office-reader-annotation-list-delete)

(defun office-reader-annotations-list ()
  "List the external annotations of this document."
  (interactive)
  (office-reader--require-doc)
  (let ((source (current-buffer))
        (records (office-reader-annotation--sorted)))
    (with-current-buffer (get-buffer-create (format "*Annotations: %s*" (buffer-name source)))
      (office-reader-annotation-list-mode)
      (setq office-reader-annotation--list-source source
            tabulated-list-entries
            (mapcar (lambda (r)
                      (let ((loc (with-current-buffer source (office-reader-annotation-location r))))
                        (list (plist-get r :id)
                              (vector (concat (plist-get r :location) (if (plist-get loc :orphaned) " (gone)" ""))
                                      (plist-get r :kind)
                                      (propertize (office-reader-annotation--org-heading r)
                                                  'face (list :background (office-reader-annotation-color r)
                                                              :foreground "black"))
                                      (replace-regexp-in-string "\n" " " (plist-get r :note))))))
                    records))
      (tabulated-list-print)
      (pop-to-buffer (current-buffer))
      (current-buffer))))

(defun office-reader-annotation-list--record ()
  "The record on the current list line."
  (let ((id (tabulated-list-get-id)))
    (or (with-current-buffer office-reader-annotation--list-source
          (cl-find id (office-reader-annotation-records) :key (lambda (r) (plist-get r :id)) :test #'equal))
        (user-error "No annotation on this line"))))

(defun office-reader-annotation-list-visit ()
  "Show the annotation on this line in its document."
  (interactive)
  (let ((r (office-reader-annotation-list--record))
        (source office-reader-annotation--list-source))
    (pop-to-buffer source)
    (office-reader-annotation-goto r)))

(defun office-reader-annotation-list-delete ()
  "Delete the annotation on this line."
  (interactive)
  (let ((r (office-reader-annotation-list--record)))
    (when (y-or-n-p "Delete this annotation? ")
      (with-current-buffer office-reader-annotation--list-source
        (office-reader-annotation-delete r))
      (office-reader-annotations-list))))

;;;; Native annotations (written into the document)

(defconst office-reader-annotation-word-colors
  '(("yellow" . "yellow") ("green" . "brightGreen") ("blue" . "turquoise")
    ("pink" . "pink") ("orange" . "yellow") ("purple" . "violet"))
  "Word's highlight colour for each name of `office-reader-annotation-colors'.")

(defun office-reader-annotation--native (kind)
  "Engine command and params writing a native annotation of KIND into this document.
Return (ID . PARAMS-FUNCTION); PARAMS-FUNCTION nil runs ID through the
format's own parameter handling."
  (pcase (cons office-reader-format kind)
    ('(pdf . highlight) '("comment.highlight"))
    ('(pdf . note) '("comment.note"))
    ('(hwp . note) '("insert:comment"))
    ('(word . highlight)
     (cons "format.highlight"
           (lambda () (list :color (or (cdr (assoc (office-reader-annotation--read-color)
                                                   office-reader-annotation-word-colors))
                                       "yellow")))))
    ('(word . note) (cons "review.newComment" (lambda () (list :text (read-string "Comment: ")))))
    ('(deck . highlight)
     (cons "format.highlight"
           (lambda () (list :color (office-reader-annotation-color
                                    (list :color (office-reader-annotation--read-color)))))))
    ('(deck . note) (cons "comment.add" (lambda () (list :text (read-string "Comment: ")))))
    ('(grid . highlight)
     (cons "home.fillColor"
           (lambda () (list :color (upcase (office-reader-annotation-color
                                            (list :color (office-reader-annotation--read-color))))))))
    ('(grid . note) (cons "review.newNote" (lambda () (list :text (read-string "Note: ")))))
    (_ (user-error "office-reader: %s documents have no native %s; use the sidecar command (%s)"
                   office-reader-format kind
                   (if (eq kind 'note) "C-c a n" "C-c a h")))))

(defun office-reader-annotation--native-run (kind)
  "Write a native annotation of KIND with the format's engine command."
  (office-reader--require-doc)
  (office-reader--require-editing)
  (pcase-let ((`(,id . ,params) (office-reader-annotation--native kind)))
    (if params
        (office-reader-execute id (funcall params))
      (office-reader-run-engine-command office-reader-format id))))

(defun office-reader-annotate-native-highlight ()
  "Highlight the selection inside the document (PDF annotation, DOCX/PPTX
highlight, XLSX cell fill); saved with the document, undoable."
  (interactive)
  (office-reader-annotation--native-run 'highlight))

(defun office-reader-annotate-native-note ()
  "Add a comment inside the document (PDF note, DOCX/XLSX/PPTX comment,
HWP memo); saved with the document, undoable."
  (interactive)
  (office-reader-annotation--native-run 'note))

(add-hook 'office-reader-mode-hook #'office-reader-annotations-mode)
(add-hook 'office-reader-mode-hook #'office-reader-annotation-load-for-buffer 90)

(provide 'office-reader-annotate)
;;; office-reader-annotate.el ends here
