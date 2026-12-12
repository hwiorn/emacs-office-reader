;;; office-reader-word-results.el --- What Word commands answer  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Some wordcraft commands change the document and also say something about it:
;; how many headings a table of contents lists, which mail merge record is
;; previewed, how many changes a comparison found.  This shows it in the echo
;; area, the mode line or the reviewing pane, and turns Finish & Merge into a
;; file the merged document is saved to.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-word-panes)

(declare-function office-reader-word--call "office-reader-word")
(declare-function office-reader-word-dyn-outline "office-reader-word-dyn")

(defvar-local office-reader-word-results--merge nil
  "Plist (:record N :of M) of the mail merge record on show, or nil.")

(defconst office-reader-word-results--merge-ids
  '("mailings.preview" "mailings.next" "mailings.previous" "mailings.first" "mailings.last"
    "mailings.goToRecord" "mailings.findRecipient")
  "The commands that move the mail merge preview.")

(defun office-reader-word-results-merge-status ()
  "The mail merge record on show as mode-line text, or nil."
  (when office-reader-word-results--merge
    (format " record %d%s" (plist-get office-reader-word-results--merge :record)
            (if-let* ((of (plist-get office-reader-word-results--merge :of)))
                (format "/%d" of)
              ""))))

(defun office-reader-word-results--refresh-status ()
  "Update the mode line now."
  (office-reader--refresh-status (current-buffer)))

(defun office-reader-word-results-handle (id params result _requests)
  "Show what command ID answered: PARAMS were its parameters, RESULT the backend's result."
  (when (eq office-reader-format 'word)
    (let ((answer (plist-get result :result)))
      (cond
       ((member id '("references.toc" "references.updateToc" "references.tableOfFigures"
                     "references.updateFigures" "references.index" "references.updateIndex"))
        (message "%s: %d heading%s" (if (string-match-p "toc\\|Toc" id) "Table of contents" "Table")
                 (length (office-reader-word-dyn-outline office-reader--doc))
                 (if (= 1 (length (office-reader-word-dyn-outline office-reader--doc))) "" "s")))
       ((member id office-reader-word-results--merge-ids)
        (when-let* ((record (plist-get answer :record)))
          (setq office-reader-word-results--merge (list :record record :of (plist-get answer :of)))
          (office-reader-word-results--refresh-status)
          (message "Mail merge preview:%s" (office-reader-word-results-merge-status))))
       ((equal id "mailings.checkErrors")
        (message (if (plist-get answer :ok)
                     "Mail merge: %d records, every field is known"
                   "Mail merge: %d records, unknown fields: %s")
                 (plist-get answer :records)
                 (string-join (plist-get answer :unknownFields) ", ")))
       ((equal id "mailings.finish")
        (message "Merged %d record%s%s" (plist-get answer :records)
                 (if (eql 1 (plist-get answer :records)) "" "s")
                 (if-let* ((path (plist-get params :path))) (format " into %s" path) "")))
       ((member id '("review.compare" "review.combine"))
        (message "%s: %d change%s" (if (equal id "review.compare") "Compared" "Combined")
                 (plist-get answer :changes) (if (eql 1 (plist-get answer :changes)) "" "s"))
        (office-reader-word-pane-open 'changes))
       ((equal id "review.wordCount")
        (office-reader-word-results--refresh-status))))))

(defun office-reader-word-mailings-finish ()
  "Merge every record into a document saved to a file you choose, and offer to open it."
  (interactive)
  (office-reader--require-doc)
  (let ((path (expand-file-name
               (read-file-name "Save the merged document as: " nil nil nil
                               (and buffer-file-name
                                    (concat (file-name-base buffer-file-name) "-merged.docx"))))))
    (office-reader-execute "mailings.finish" (list :path path :records "all"))
    (when (y-or-n-p (format "Open %s? " (file-name-nondirectory path)))
      (find-file path))))

(add-hook 'office-reader-execute-functions #'office-reader-word-results-handle)

(provide 'office-reader-word-results)
;;; office-reader-word-results.el ends here
