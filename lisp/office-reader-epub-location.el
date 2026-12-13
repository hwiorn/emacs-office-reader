;;; office-reader-epub-location.el --- Where the reader is in an EPUB book  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The answers to "where am I?": the chapter (named from the table of contents),
;; the page within the chapter, the location number, the share of the book read
;; and the time left in the chapter and in the book, estimated from
;; `office-reader-epub-reading-speed'.  They feed the mode line, the
;; show-location command, citations and the annotation export.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-epub)

(defcustom office-reader-epub-reading-speed 900
  "Characters read per minute; the time left in the mode line is estimated from it."
  :type 'natnum
  :group 'office-reader-epub)

(defconst office-reader-epub-characters-per-location 1500
  "Characters in one location, the unit of `office-reader-epub-goto-location'.")

(defvar-local office-reader-epub--chapter-chars nil
  "Vector of the number of characters of each spine item, or nil until counted.")

(defvar-local office-reader-epub--page-cache nil
  "Pages of the chapter on show: (:key (INDEX WIDTH HEIGHT) :pages N).")

(declare-function office-reader-epub-goto "office-reader-epub")

;;;; Book facts

(defun office-reader-epub--metadata-list (key)
  "The values of metadata KEY of the book, as a list of strings."
  (let ((value (plist-get (office-reader-epub-dyn-metadata office-reader--doc) key)))
    (if (listp value) value (list value))))

(defun office-reader-epub--book-title ()
  "Title of the book, or the file's base name."
  (or (car (office-reader-epub--metadata-list :title))
      (file-name-base (or buffer-file-name (buffer-name)))))

(defun office-reader-epub--book-authors ()
  "Authors of the book joined with commas, or nil."
  (when-let* ((authors (office-reader-epub--metadata-list :creator)))
    (string-join authors ", ")))

(defun office-reader-epub--chapter-label (index)
  "Table of contents label of the entry that covers spine item INDEX."
  (let (label)
    (dolist (entry (office-reader-epub--toc-flat))
      (when (and (nth 2 entry) (<= (nth 2 entry) index))
        (setq label (nth 1 entry))))
    (or label (format "Chapter %d" (1+ index)))))

(defun office-reader-epub--chapter-lengths ()
  "Characters of each spine item (counted once per book)."
  (let ((count (office-reader-epub--count)))
    (unless (and office-reader-epub--chapter-chars
                 (= count (length office-reader-epub--chapter-chars)))
      (setq office-reader-epub--chapter-chars
            (vconcat (mapcar (lambda (i)
                               (if office-reader-epub--fixed
                                   1
                                 (apply #'+ (mapcar (lambda (node) (length (nth 2 node)))
                                                    (cdr (office-reader-epub-dyn-chapter-annotated
                                                          office-reader--doc i))))))
                             (number-sequence 0 (1- count))))))
    office-reader-epub--chapter-chars))

;;;; Position in the chapter

(defun office-reader-epub--chapter-fraction (&optional pos)
  "Fraction (0 to 1) of the chapter at POS (default the window start) that lies before it."
  (let* ((pos (or pos (window-start)))
         (bounds (office-reader-epub--chapter-bounds (office-reader-epub--chapter-at pos))))
    (if (and bounds (> (cdr bounds) (car bounds)))
        (min 1.0 (max 0.0 (/ (float (- pos (car bounds))) (- (cdr bounds) (car bounds)))))
      0.0)))

(defun office-reader-epub--page-of-chapter (&optional pos)
  "Page (PAGE . TOTAL) of the chapter at POS (default the window start), by screen lines."
  (let* ((pos (or pos (window-start)))
         (index (office-reader-epub--chapter-at pos))
         (bounds (office-reader-epub--chapter-bounds index))
         (width (window-body-width))
         (height (max 1 (1- (window-body-height)))))
    (let ((key (list index width height)))
      (unless (equal key (plist-get office-reader-epub--page-cache :key))
        (setq office-reader-epub--page-cache
              (list :key key
                    :pages (max 1 (ceiling (count-screen-lines (car bounds) (cdr bounds)) height)))))
      (let ((total (plist-get office-reader-epub--page-cache :pages)))
        (cons (min total (1+ (/ (count-screen-lines (car bounds) pos) height))) total)))))

;;;; Time left and locations

(defun office-reader-epub--minutes-left (&optional pos)
  "Minutes left (CHAPTER . BOOK) from POS (default the window start)."
  (let* ((pos (or pos (window-start)))
         (index (office-reader-epub--chapter-at pos))
         (lengths (office-reader-epub--chapter-lengths))
         (in-chapter (* (aref lengths index) (- 1.0 (office-reader-epub--chapter-fraction pos))))
         (after (apply #'+ (cl-loop for i from (1+ index) below (length lengths) collect (aref lengths i))))
         (speed (float (max 1 office-reader-epub-reading-speed))))
    (cons (/ in-chapter speed) (/ (+ in-chapter after) speed))))

(defun office-reader-epub--format-minutes (minutes)
  "MINUTES as `<1m', `12m' or `3h20m'."
  (let ((m (round minutes)))
    (cond ((< minutes 1) "<1m")
          ((< m 60) (format "%dm" m))
          (t (format "%dh%02dm" (/ m 60) (% m 60))))))

(defun office-reader-epub--location-number (&optional pos)
  "Location (NUMBER . TOTAL) at POS (default the window start)."
  (let* ((pos (or pos (window-start)))
         (index (office-reader-epub--chapter-at pos))
         (lengths (office-reader-epub--chapter-lengths))
         (before (apply #'+ (cl-loop for i below index collect (aref lengths i))))
         (chars (+ before (* (aref lengths index) (office-reader-epub--chapter-fraction pos))))
         (total (apply #'+ (append lengths nil)))
         (size office-reader-epub-characters-per-location))
    (cons (1+ (floor chars size)) (max 1 (ceiling total size)))))

(defun office-reader-epub-goto-location (number)
  "Go to location NUMBER of the book (see `office-reader-epub-characters-per-location')."
  (interactive
   (progn (office-reader--require-doc)
          (list (read-number (format "Go to location (1-%d): "
                                     (cdr (office-reader-epub--location-number)))
                             (car (office-reader-epub--location-number))))))
  (office-reader--require-doc)
  (let* ((lengths (office-reader-epub--chapter-lengths))
         (total (cdr (office-reader-epub--location-number)))
         (target (* (1- (max 1 (min total (truncate number)))) office-reader-epub-characters-per-location))
         (index 0))
    (while (and (< index (1- (length lengths))) (>= target (aref lengths index)))
      (setq target (- target (aref lengths index))
            index (1+ index)))
    (office-reader-epub-goto index)
    (let ((bounds (office-reader-epub--chapter-bounds index)))
      (goto-char (min (cdr bounds)
                      (+ (car bounds) (round (* (/ (float target) (max 1 (aref lengths index)))
                                                (- (cdr bounds) (car bounds)))))))
      (beginning-of-line)
      (office-reader-epub--recenter))))

;;;; Showing the location

(defun office-reader-epub-location-string ()
  "The reader's location in words: chapter, page, location, share read, time left."
  (let* ((index (office-reader-epub--chapter-at (window-start)))
         (page (and (not office-reader-epub--continuous) (not office-reader-epub--fixed)
                    (office-reader-epub--page-of-chapter)))
         (loc (office-reader-epub--location-number))
         (left (office-reader-epub--minutes-left)))
    (format "%s%s; location %d of %d; %d%% read; %s left in chapter, %s in book"
            (office-reader-epub--chapter-label index)
            (if page (format ", page %d of %d" (car page) (cdr page)) "")
            (car loc) (cdr loc)
            (round (* 100 (office-reader-epub-progress)))
            (office-reader-epub--format-minutes (car left))
            (office-reader-epub--format-minutes (cdr left)))))

(defun office-reader-epub-show-location ()
  "Show where the reader is: chapter, page, location, share read, time left."
  (interactive)
  (office-reader--require-doc)
  (message "%s" (office-reader-epub-location-string)))

(defun office-reader-epub--mode-line ()
  "Mode-line position: chapter, page, time left in the book, share read, read/edit state."
  (let* ((index (office-reader-epub--chapter-at (window-start)))
         (page (and (not office-reader-epub--continuous) (not office-reader-epub--fixed)
                    (office-reader-epub--page-of-chapter))))
    (format " Ch%d/%d%s%s %d%%%%[%s]" (1+ index) (office-reader-epub--count)
            (if page (format " p%d/%d" (car page) (cdr page)) "")
            (if office-reader-epub--fixed ""
              (concat " " (office-reader-epub--format-minutes (cdr (office-reader-epub--minutes-left)))))
            (round (* 100 (office-reader-epub-progress)))
            (if buffer-read-only "RO" "EDIT"))))

(provide 'office-reader-epub-location)
;;; office-reader-epub-location.el ends here
