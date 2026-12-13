;;; office-reader-epub-search.el --- Search across a whole EPUB book  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Search the text of every chapter, not only the one on show.  The chapters
;; are searched as the engine reports their text; each match is kept with the
;; words around it and a CFI, so the list of results (shown by
;; office-reader-epub-panels.el) and next/previous match can take the reader
;; to a chapter that is not yet drawn.  Matches in the drawn chapters are
;; highlighted.  A query matches in any letter case unless it has capitals, and
;; any run of white space in it matches any run of white space in the book.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-epub)

(defface office-reader-epub-search-match
  '((t :inherit lazy-highlight))
  "Face of the matches of the book search."
  :group 'office-reader-epub)

(defface office-reader-epub-search-current
  '((t :inherit isearch))
  "Face of the match the reader was taken to."
  :group 'office-reader-epub)

(defconst office-reader-epub--search-context 40
  "Characters of the book kept on each side of a match.")

(defvar-local office-reader-epub--search nil
  "The last book search: (:query :regexp :results :index :point).
RESULTS is a vector of plists (:spine :offset :cfi :before :match :after).")

(declare-function office-reader-epub--show-results "office-reader-epub-panels")
(declare-function office-reader-epub--refresh-panels "office-reader-epub-panels")

(defun office-reader-epub--search-regexp (query)
  "Regular expression matching QUERY with free white space."
  (mapconcat #'regexp-quote (split-string query "[ \t\n ]+" t) "[ \t\n ]+"))

(defun office-reader-epub--search-chapter (index regexp)
  "The matches of REGEXP in chapter INDEX, as result plists."
  (let* ((pieces (cdr (office-reader-epub-dyn-chapter-annotated office-reader--doc index)))
         (starts (let ((at 0))
                   (mapcar (lambda (piece) (prog1 at (setq at (+ at (length (nth 2 piece)))))) pieces)))
         (text (mapconcat (lambda (piece) (nth 2 piece)) pieces ""))
         (case-fold-search (let ((case-fold-search nil)) (not (string-match-p "[[:upper:]]" regexp))))
         (from 0)
         out)
    (while (and (< from (length text)) (string-match regexp text from))
      (let* ((beg (match-beginning 0))
             (end (match-end 0))
             (k (1- (or (cl-position-if (lambda (s) (> s beg)) starts) (length pieces))))
             (piece (nth k pieces)))
        (push (list :spine index :offset beg
                    :cfi (office-reader-epub-dyn-cfi-make office-reader--doc index (nth 0 piece)
                                                          (+ (nth 1 piece) (- beg (nth k starts))))
                    :before (office-reader-epub--flatten
                             (substring text (max 0 (- beg office-reader-epub--search-context)) beg))
                    :match (office-reader-epub--flatten (substring text beg end))
                    :after (office-reader-epub--flatten
                            (substring text end (min (length text) (+ end office-reader-epub--search-context)))))
              out)
        (setq from (max end (1+ beg)))))
    (nreverse out)))

(defun office-reader-epub--flatten (string)
  "STRING with each run of white space as one space."
  (replace-regexp-in-string "[ \t\n ]+" " " string))

(defun office-reader-epub--search-book (query)
  "Search every chapter for QUERY; return the vector of results."
  (let ((regexp (office-reader-epub--search-regexp query)))
    (vconcat (cl-loop for index below (office-reader-epub--count)
                      unless office-reader-epub--fixed
                      append (office-reader-epub--search-chapter index regexp)))))

;;;; Highlighting

(defun office-reader-epub--search-draw ()
  "Highlight the matches of the last search in the drawn chapters."
  (remove-overlays (point-min) (point-max) 'office-reader-epub-search t)
  (when-let* ((query (plist-get office-reader-epub--search :query)))
    (let ((regexp (office-reader-epub--search-regexp query))
          (case-fold-search (not (string-match-p "[[:upper:]]" query))))
      (save-excursion
        (goto-char (point-min))
        (while (re-search-forward regexp nil t)
          (let ((overlay (make-overlay (match-beginning 0) (match-end 0))))
            (overlay-put overlay 'office-reader-epub-search t)
            (overlay-put overlay 'face 'office-reader-epub-search-match)))))))

(defun office-reader-epub-search-clear ()
  "Forget the book search and remove its highlights."
  (interactive)
  (setq office-reader-epub--search nil)
  (remove-overlays (point-min) (point-max) 'office-reader-epub-search t))

;;;; Going to a match

(defun office-reader-epub--search-visit (index)
  "Take the reader to result INDEX of the last search and mark it."
  (let* ((results (plist-get office-reader-epub--search :results))
         (result (aref results index)))
    (push (office-reader-epub--location) office-reader-epub--back)
    (setq office-reader-epub--forward nil)
    (goto-char (office-reader-epub--cfi-position (plist-get result :cfi)))
    (office-reader-epub--search-draw)
    (let ((case-fold-search (not (string-match-p "[[:upper:]]" (plist-get office-reader-epub--search :query)))))
      (when (looking-at (plist-get office-reader-epub--search :regexp))
        (let ((overlay (make-overlay (match-beginning 0) (match-end 0))))
          (overlay-put overlay 'office-reader-epub-search t)
          (overlay-put overlay 'priority 10)
          (overlay-put overlay 'face 'office-reader-epub-search-current))))
    (office-reader-epub--recenter)
    (setq office-reader-epub--search
          (plist-put (plist-put office-reader-epub--search :index index) :point (point)))
    (office-reader-epub--refresh-panels)
    (message "Match %d of %d" (1+ index) (length results))
    index))

(defun office-reader-epub--search-position ()
  "The reader's place as (SPINE . OFFSET) in the chapter text."
  (or (when-let* ((cfi (office-reader-epub-cfi-at)))
        (office-reader-epub-dyn-cfi-resolve office-reader--doc cfi))
      (let ((bounds (office-reader-epub--chapter-bounds (office-reader-epub--chapter-at))))
        (cons (office-reader-epub--chapter-at)
              (if (and bounds (>= (point) (cdr bounds))) most-positive-fixnum 0)))))

(defun office-reader-epub--search-next-index (step)
  "Index of the result after (STEP 1) or before (STEP -1) the reader's place."
  (let* ((results (plist-get office-reader-epub--search :results))
         (count (length results)))
    (if (and (plist-get office-reader-epub--search :index)
             (eql (point) (plist-get office-reader-epub--search :point)))
        (mod (+ (plist-get office-reader-epub--search :index) step) count)
      (let* ((here (office-reader-epub--search-position))
             (before (cl-count-if (lambda (r)
                                    (or (< (plist-get r :spine) (car here))
                                        (and (= (plist-get r :spine) (car here))
                                             (< (plist-get r :offset) (cdr here)))))
                                  results)))
        (mod (if (> step 0) before (1- before)) count)))))

(defun office-reader-epub-search-next (&optional n)
  "Go to the Nth next match of the book search (default 1)."
  (interactive "p")
  (office-reader--require-doc)
  (unless (and office-reader-epub--search (> (length (plist-get office-reader-epub--search :results)) 0))
    (user-error "No book search; start one with the search command"))
  (let ((index (office-reader-epub--search-next-index 1)))
    (office-reader-epub--search-visit (mod (+ index (1- (or n 1)))
                                           (length (plist-get office-reader-epub--search :results))))))

(defun office-reader-epub-search-previous (&optional n)
  "Go to the Nth previous match of the book search (default 1)."
  (interactive "p")
  (office-reader--require-doc)
  (unless (and office-reader-epub--search (> (length (plist-get office-reader-epub--search :results)) 0))
    (user-error "No book search; start one with the search command"))
  (let ((index (office-reader-epub--search-next-index -1)))
    (office-reader-epub--search-visit (mod (- index (1- (or n 1)))
                                           (length (plist-get office-reader-epub--search :results))))))

(defun office-reader-epub-search-book (query)
  "Search the whole book for QUERY and go to the first match from here.
The selection, when there is one, is the suggested query."
  (interactive
   (progn (office-reader--require-doc)
          (list (read-string "Search book: "
                             (and (use-region-p)
                                  (string-trim (buffer-substring-no-properties
                                                (region-beginning) (region-end))))))))
  (office-reader--require-doc)
  (when (string-blank-p query)
    (user-error "Nothing to search for"))
  (let ((results (office-reader-epub--search-book query)))
    (setq office-reader-epub--search
          (list :query query :regexp (office-reader-epub--search-regexp query)
                :results results :index nil :point nil))
    (deactivate-mark)
    (office-reader-epub--show-results)
    (if (zerop (length results))
        (progn (office-reader-epub--search-draw)
               (message "No match for %s" query))
      (office-reader-epub--search-visit (office-reader-epub--search-next-index 1)))
    (length results)))

(provide 'office-reader-epub-search)
;;; office-reader-epub-search.el ends here
