;;; office-reader-word-markup.el --- Comment balloons, revision and link hints of Word pages  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The page image has the engine's own marks.  This adds what wordcraft's editor
;; draws beside it: a balloon in the right margin for each comment, joined to the
;; text it is about, a tooltip over each tracked change that says who made it and
;; when, and a tooltip over each hyperlink with its target.  They are page
;; decorations (see `office-reader-page-decoration-functions'), computed once per
;; change of the document's content.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-word-panes)

(declare-function office-reader-word--call "office-reader-word")
(declare-function office-reader-word-dyn-content-revision "office-reader-word-dyn")
(declare-function office-reader-word-dyn-caret-rect "office-reader-word-dyn")
(declare-function office-reader-word-dyn-selection-rects "office-reader-word-dyn")
(declare-function office-reader-word-dyn-page-size "office-reader-word-dyn")
(declare-function office-reader-word-dyn-links "office-reader-word-dyn")

(defcustom office-reader-word-balloons t
  "Draw a balloon in the margin for each comment when non-nil."
  :type 'boolean :group 'office-reader)

(defconst office-reader-word-markup--balloon-width 64.0 "Width of a comment balloon in points.")
(defconst office-reader-word-markup--balloon-height 13.0 "Height of a comment balloon in points.")

(defvar-local office-reader-word-markup--cache nil
  "Cons of a content revision and the decorations of every page computed for it.")

(defun office-reader-word-markup--initials (author)
  "Initials of AUTHOR."
  (mapconcat (lambda (word) (upcase (substring word 0 1)))
             (cl-subseq (split-string author "[ \t]+" t) 0 (min 2 (length (split-string author "[ \t]+" t))))
             ""))

(defun office-reader-word-markup--thread-note (root comments)
  "Tooltip text of the thread ROOT and its replies among COMMENTS."
  (mapconcat
   (lambda (c)
     (format "%s%s: %s%s" (if (plist-get c :parent) "  " "") (plist-get c :author)
             (plist-get c :text) (if (plist-get c :resolved) " (resolved)" "")))
   (cons root (cl-remove-if-not (lambda (r) (eql (plist-get r :parent) (plist-get root :id)))
                                comments))
   "\n"))

(defun office-reader-word-markup--balloons (comments)
  "Alist of page and balloon decorations of the COMMENTS' threads."
  (let ((by-page nil))
    (dolist (root (cl-remove-if (lambda (c) (plist-get c :parent)) comments))
      (when-let* ((pos (office-reader-word--pos-vector (plist-get root :anchor)))
                  (rect (office-reader-word-dyn-caret-rect office-reader--doc pos)))
        (push (list root rect) (alist-get (nth 0 rect) by-page))))
    (cl-loop for (page . threads) in by-page
             append
             (let ((page-width (car (office-reader-word-dyn-page-size office-reader--doc page)))
                   (floor nil))
               (cl-loop for (root rect) in (sort threads (lambda (a b) (< (nth 2 (cadr a)) (nth 2 (cadr b)))))
                        collect
                        (let* ((y (max (nth 2 rect) (or floor 0.0)))
                               (resolved (plist-get root :resolved)))
                          (setq floor (+ y office-reader-word-markup--balloon-height 2.0))
                          (cons page
                                (list :bounds (list :x (- page-width office-reader-word-markup--balloon-width 6.0)
                                                    :y y
                                                    :width office-reader-word-markup--balloon-width
                                                    :height office-reader-word-markup--balloon-height)
                                      :color (if resolved "#cfd8dc" "#ffd54f")
                                      :marker t
                                      :label (truncate-string-to-width
                                              (format "%s %s"
                                                      (office-reader-word-markup--initials
                                                       (plist-get root :author))
                                                      (plist-get root :text))
                                              15 nil nil "…")
                                      :leader (cons (nth 1 rect) (+ (nth 2 rect) (/ (nth 4 rect) 2.0)))
                                      :note (office-reader-word-markup--thread-note root comments)))))))))

(defun office-reader-word-markup--hovers (spans note)
  "Hover-only decorations over each of SPANS ((START END . DATA)), noted by NOTE of DATA."
  (cl-loop for (start end . data) in spans
           append (cl-loop for rect in (office-reader-word-dyn-selection-rects
                                        office-reader--doc start end)
                           collect (cons (nth 0 rect)
                                         (list :bounds (list :x (nth 1 rect) :y (nth 2 rect)
                                                             :width (nth 3 rect) :height (nth 4 rect))
                                               :hover t :note (funcall note data))))))

(defun office-reader-word-markup--change-note (change)
  "Tooltip text of the tracked CHANGE."
  (format "%s by %s, %s\n%s"
          (pcase (plist-get change :kind)
            ("insert" "Inserted") ("delete" "Deleted") (kind (capitalize (or kind "Changed"))))
          (plist-get change :author)
          (replace-regexp-in-string "T" " " (replace-regexp-in-string "Z\\'" "" (or (plist-get change :date) "")))
          (truncate-string-to-width (or (plist-get change :text) "") 60 nil nil "…")))

(defun office-reader-word-markup--compute ()
  "Alist of page and decorations for the current content of the document."
  (let* ((doc office-reader--doc)
         (comments (office-reader-word--call doc "review.comments"))
         (changes (office-reader-word--call doc "review.changes")))
    (append
     (and office-reader-word-balloons (office-reader-word-markup--balloons comments))
     (office-reader-word-markup--hovers
      (mapcar (lambda (c) (cons (office-reader-word--pos-vector (plist-get c :start))
                                (cons (office-reader-word--pos-vector (plist-get c :end)) c)))
              changes)
      #'office-reader-word-markup--change-note)
     (office-reader-word-markup--hovers
      (mapcar (lambda (l) (cons (nth 0 l) (cons (nth 1 l) (nth 2 l))))
              (office-reader-word-dyn-links doc))
      (lambda (url) (format "%s\nC-c C-l follows it" url))))))

(defun office-reader-word-markup-decorations (page)
  "Decorations of 0-based PAGE: comment balloons, change and link tooltips."
  (when office-reader--doc
    (let ((revision (office-reader-word-dyn-content-revision office-reader--doc)))
      (unless (eql (car office-reader-word-markup--cache) revision)
        (setq office-reader-word-markup--cache (cons revision (office-reader-word-markup--compute))))
      (cl-loop for (p . deco) in (cdr office-reader-word-markup--cache)
               when (eql p page) collect deco))))

(provide 'office-reader-word-markup)
;;; office-reader-word-markup.el ends here
