;;; office-reader-epub-panels.el --- Sidebar panels of the EPUB reader  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The panels beside the page: the table of contents, the annotations of the
;; book (in reading order, drawn in their own style), the bookmarks of the
;; book and the results of the book search.  Each panel is a buffer shown in
;; a side window; the toggle commands open the panel, or close it when it is
;; already shown.  In a panel RET goes to the entry, d deletes it, e edits its
;; note, g redraws and q closes the panel.  A bookmark can be toggled at the
;; current page.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'bookmark)
(require 'office-reader-core)
(require 'office-reader-annotate)
(require 'office-reader-epub)
(require 'office-reader-epub-location)
(require 'office-reader-epub-annotations)
(require 'office-reader-epub-search)

(defcustom office-reader-epub-sidebar-width 36
  "Columns of the sidebar."
  :type 'natnum
  :group 'office-reader-epub)

(defvar-local office-reader-epub--panel nil
  "The panel a sidebar buffer shows: `toc', `annotations', `bookmarks' or `search'.")

(defvar-local office-reader-epub--sidebar-panel 'toc
  "The panel of this book the sidebar shows when it is opened without one.")

(defconst office-reader-epub--panel-titles
  '((toc . "Contents") (annotations . "Annotations") (bookmarks . "Bookmarks") (search . "Search"))
  "Title of each panel.")

(declare-function office-reader-epub--toc-buffer "office-reader-epub")

;;;; Panel buffers

(defvar-keymap office-reader-epub-panel-mode-map
  :doc "Keys of the annotation, bookmark and search panels."
  "RET" #'office-reader-epub-panel-visit
  "<mouse-1>" #'office-reader-epub-panel-visit
  "d" #'office-reader-epub-panel-delete
  "e" #'office-reader-epub-panel-edit
  "g" #'office-reader-epub-panel-refresh
  "n" #'office-reader-epub-panel-next
  "p" #'office-reader-epub-panel-previous)

(define-derived-mode office-reader-epub-panel-mode special-mode "EPUB-Panel"
  "Annotations, bookmarks or search results of an EPUB book."
  (setq-local truncate-lines nil
              cursor-type nil))

(defun office-reader-epub--book-of-panel ()
  "The live book buffer the panel at point belongs to."
  (if (buffer-live-p office-reader-epub--book)
      office-reader-epub--book
    (user-error "The book of this panel is closed")))

(defun office-reader-epub--panel-buffer (panel)
  "The buffer showing PANEL of the current book, filled."
  (let ((book (current-buffer)))
    (office-reader--require-doc)
    (if (eq panel 'toc)
        (with-current-buffer (office-reader-epub--toc-buffer)
          (setq office-reader-epub--panel 'toc)
          (current-buffer))
      (let ((buffer (get-buffer-create (format "*EPUB %s: %s*"
                                               (alist-get panel office-reader-epub--panel-titles)
                                               (buffer-name book)))))
        (with-current-buffer buffer
          (unless (derived-mode-p 'office-reader-epub-panel-mode)
            (office-reader-epub-panel-mode))
          (setq office-reader-epub--book book
                office-reader-epub--panel panel)
          (office-reader-epub--panel-fill))
        buffer))))

(defun office-reader-epub--panel-entry (text item)
  "TEXT as one panel entry carrying ITEM."
  (propertize text 'office-reader-epub-panel-item item 'mouse-face 'highlight))

(defun office-reader-epub--panel-fill ()
  "Draw the panel of this buffer from its book."
  (let* ((panel office-reader-epub--panel)
         (here (line-number-at-pos))
         (entries (with-current-buffer office-reader-epub--book
                    (pcase panel
                      ('annotations (office-reader-epub--annotation-entries))
                      ('bookmarks (office-reader-epub--bookmark-entries))
                      ('search (office-reader-epub--search-entries)))))
         (inhibit-read-only t))
    (erase-buffer)
    (mapc #'insert entries)
    (when (null entries)
      (insert (propertize (format "No %s.\n" (downcase (alist-get panel office-reader-epub--panel-titles)))
                          'face 'shadow)))
    (goto-char (point-min))
    (forward-line (1- here))
    (setq header-line-format (alist-get panel office-reader-epub--panel-titles))))

;;;; Entries

(defun office-reader-epub--annotation-entries ()
  "The annotations of the book as panel entries, in reading order."
  (mapcar
   (lambda (record)
     (let* ((position (office-reader-epub--annotation-position record))
            (label (if (= (car position) most-positive-fixnum) "Unplaced"
                     (office-reader-epub--chapter-label (car position))))
            (quote (string-trim (office-reader-epub--flatten (plist-get record :quote))))
            (note (plist-get record :note)))
       (office-reader-epub--panel-entry
        (concat (propertize label 'face 'bold) "\n"
                (propertize (if (string-empty-p quote) "(note)" (truncate-string-to-width quote 120 nil nil "…"))
                            'face (office-reader-epub--annotation-face record))
                "\n"
                (if (string-empty-p note) "" (concat "  " (office-reader-epub--flatten note) "\n"))
                "\n")
        (cons 'annotation record))))
   (office-reader-epub--annotations-in-book-order)))

(defun office-reader-epub--bookmark-entries ()
  "The bookmarks of the book as panel entries, in reading order."
  (let ((marks (mapcar (lambda (name) (cons name (bookmark-get-bookmark name)))
                       (office-reader-epub--file-bookmarks))))
    (mapcar
     (lambda (mark)
       (let ((note (bookmark-get-annotation (car mark))))
         (office-reader-epub--panel-entry
          (concat (propertize (car mark) 'face 'bold) "\n"
                  (if (or (null note) (string-empty-p note)) "" (concat "  " note "\n"))
                  "\n")
          (cons 'bookmark (car mark)))))
     (cl-sort marks #'< :key (lambda (mark) (or (bookmark-prop-get (cdr mark) 'spine) 0))))))

(defun office-reader-epub--search-entries ()
  "The results of the last book search as panel entries."
  (let ((index -1)
        (last-spine nil)
        (current (plist-get office-reader-epub--search :index)))
    (cl-loop for result across (plist-get office-reader-epub--search :results)
             do (cl-incf index)
             collect
             (let ((heading (unless (eql last-spine (plist-get result :spine))
                              (setq last-spine (plist-get result :spine))
                              (propertize (concat (office-reader-epub--chapter-label last-spine) "\n")
                                          'face 'bold))))
               (office-reader-epub--panel-entry
                (concat (or heading "")
                        (if (eql index current) "> " "  ")
                        (plist-get result :before)
                        (propertize (plist-get result :match) 'face 'office-reader-epub-search-match)
                        (plist-get result :after) "\n")
                (cons 'search index))))))

;;;; Actions in a panel

(defun office-reader-epub--panel-item ()
  "The item (KIND . DATA) of the entry at point."
  (or (get-text-property (point) 'office-reader-epub-panel-item)
      (get-text-property (max (point-min) (1- (point))) 'office-reader-epub-panel-item)
      (user-error "No entry here")))

(defun office-reader-epub--select-book-window (book)
  "Select a window showing BOOK, displaying it when none does."
  (select-window (or (get-buffer-window book t) (display-buffer book))))

(defun office-reader-epub-panel-visit ()
  "Go to the entry at point."
  (interactive)
  (let ((item (office-reader-epub--panel-item))
        (book (office-reader-epub--book-of-panel)))
    (office-reader-epub--select-book-window book)
    (pcase (car item)
      ('annotation (office-reader-annotation-goto (cdr item)))
      ('bookmark (bookmark-jump (cdr item)))
      ('search (office-reader-epub--search-visit (cdr item))))))

(defun office-reader-epub-panel-delete ()
  "Delete the annotation or bookmark at point."
  (interactive)
  (let ((item (office-reader-epub--panel-item))
        (book (office-reader-epub--book-of-panel)))
    (pcase (car item)
      ('annotation (with-current-buffer book (office-reader-annotation-delete (cdr item))))
      ('bookmark (bookmark-delete (cdr item)))
      (_ (user-error "Search results cannot be deleted")))
    (office-reader-epub--refresh-panels book)))

(defun office-reader-epub-panel-edit ()
  "Edit the note of the annotation or bookmark at point."
  (interactive)
  (let* ((item (office-reader-epub--panel-item))
         (book (office-reader-epub--book-of-panel))
         (old (pcase (car item)
                ('annotation (plist-get (cdr item) :note))
                ('bookmark (or (bookmark-get-annotation (cdr item)) ""))
                (_ (user-error "Search results have no note"))))
         (note (read-string "Note: " old)))
    (pcase (car item)
      ('annotation (with-current-buffer book
                     (office-reader-annotation-edit (cdr item) note (plist-get (cdr item) :color))))
      ('bookmark (bookmark-set-annotation (cdr item) note)
                 (bookmark-save)))
    (office-reader-epub--refresh-panels book)))

(defun office-reader-epub-panel-refresh ()
  "Redraw the panel."
  (interactive)
  (office-reader-epub--panel-fill))

(defun office-reader-epub-panel-next ()
  "Move to the next entry."
  (interactive)
  (let ((here (get-text-property (point) 'office-reader-epub-panel-item)))
    (if-let* ((next (text-property-not-all (point) (point-max) 'office-reader-epub-panel-item here)))
        (goto-char next)
      (user-error "No next entry"))))

(defun office-reader-epub-panel-previous ()
  "Move to the previous entry."
  (interactive)
  (let* ((start (or (previous-single-property-change (point) 'office-reader-epub-panel-item) (point-min)))
         (start (if (get-text-property start 'office-reader-epub-panel-item)
                    start
                  (or (previous-single-property-change start 'office-reader-epub-panel-item) (point-min)))))
    (if (and (= start (point-min)) (= (point) (point-min)))
        (user-error "No previous entry")
      (goto-char (or (previous-single-property-change start 'office-reader-epub-panel-item) (point-min))))))

;;;; The sidebar

(dolist (map (list office-reader-epub-panel-mode-map office-reader-epub-toc-mode-map))
  (keymap-set map "<f9>" #'office-reader-epub-sidebar)
  (keymap-set map "C-t" #'office-reader-epub-toc-sidebar)
  (keymap-set map "C-M-a" #'office-reader-epub-annotations-sidebar)
  (keymap-set map "C-M-d" #'office-reader-epub-bookmarks-sidebar))

(defun office-reader-epub--panel-windows (&optional book)
  "Windows of the selected frame showing a panel of BOOK (default the current one)."
  (let ((book (or book (current-buffer))))
    (cl-remove-if-not
     (lambda (window)
       (let ((buffer (window-buffer window)))
         (and (eq (buffer-local-value 'office-reader-epub--book buffer) book)
              (eq (window-parameter window 'window-side) 'left))))
     (window-list nil 'no-minibuf))))

(defun office-reader-epub--show-panel (panel)
  "Show PANEL of the current book in the sidebar; return the window."
  (let* ((book (current-buffer))
         (buffer (office-reader-epub--panel-buffer panel))
         (window (display-buffer-in-side-window
                  buffer `((side . left) (slot . 0) (window-width . ,office-reader-epub-sidebar-width)
                           (preserve-size . (t . nil))
                           (window-parameters . ((no-delete-other-windows . t)))))))
    (with-current-buffer book (setq office-reader-epub--sidebar-panel panel))
    window))

(defun office-reader-epub--toggle-panel (panel)
  "Close the sidebar when it shows PANEL of this book, else show and select PANEL."
  (let* ((book (office-reader-epub--book-buffer))
         (shown (progn
                  (with-current-buffer book (office-reader--require-doc))
                  (cl-find-if
                   (lambda (w) (eq panel (buffer-local-value 'office-reader-epub--panel (window-buffer w))))
                   (office-reader-epub--panel-windows book)))))
    (if shown
        (progn (delete-window shown)
               (select-window (or (get-buffer-window book) (selected-window))))
      (select-window (with-current-buffer book (office-reader-epub--show-panel panel))))))

(defun office-reader-epub--show-results ()
  "Show the book search results in the sidebar."
  (office-reader-epub--show-panel 'search))

(defun office-reader-epub--refresh-panels (&optional book)
  "Redraw the panels of BOOK (default the current book) that are shown."
  (let ((book (or book (current-buffer))))
    (dolist (window (office-reader-epub--panel-windows book))
      (with-current-buffer (window-buffer window)
        (when (derived-mode-p 'office-reader-epub-panel-mode)
          (office-reader-epub--panel-fill))))))

(defun office-reader-epub-sidebar ()
  "Show the sidebar with the panel last used (the contents first), or close it."
  (interactive)
  (let ((book (office-reader-epub--book-buffer)))
    (with-current-buffer book (office-reader--require-doc))
    (if-let* ((windows (office-reader-epub--panel-windows book)))
        (progn (mapc #'delete-window windows)
               (select-window (or (get-buffer-window book) (selected-window))))
      (select-window (with-current-buffer book
                       (office-reader-epub--show-panel office-reader-epub--sidebar-panel))))))

(defun office-reader-epub-toc-sidebar ()
  "Toggle the table of contents in the sidebar."
  (interactive)
  (office-reader-epub--toggle-panel 'toc))

(defun office-reader-epub-annotations-sidebar ()
  "Toggle the list of annotations in the sidebar."
  (interactive)
  (office-reader-epub--toggle-panel 'annotations))

(defun office-reader-epub-bookmarks-sidebar ()
  "Toggle the list of bookmarks in the sidebar."
  (interactive)
  (office-reader-epub--toggle-panel 'bookmarks))

(defun office-reader-epub-search-sidebar ()
  "Toggle the book search results in the sidebar."
  (interactive)
  (office-reader-epub--toggle-panel 'search))

;;;; Bookmark at this page

(defun office-reader-epub--bookmark-position (name)
  "Position (SPINE . OFFSET) of bookmark NAME, or nil."
  (when-let* ((cfi (bookmark-prop-get name 'cfi)))
    (condition-case nil
        (office-reader-epub-dyn-cfi-resolve office-reader--doc cfi)
      (rust-error nil))))

(defun office-reader-epub--bookmarks-here ()
  "Names of the bookmarks of this book that lie on the page on show."
  (let ((from (office-reader-epub--search-position-at (window-start)))
        (to (office-reader-epub--search-position-at (max (window-start) (1- (window-end nil t))))))
    (cl-remove-if-not
     (lambda (name)
       (when-let* ((p (office-reader-epub--bookmark-position name)))
         (and (not (office-reader-epub--position< p from))
              (not (office-reader-epub--position< to p)))))
     (office-reader-epub--file-bookmarks))))

(defun office-reader-epub--position< (a b)
  "Non-nil when position A (SPINE . OFFSET) comes before B."
  (or (< (car a) (car b)) (and (= (car a) (car b)) (< (cdr a) (cdr b)))))

(defun office-reader-epub--search-position-at (pos)
  "The place of POS as (SPINE . OFFSET) in the chapter text."
  (save-excursion
    (goto-char pos)
    (office-reader-epub--search-position)))

(defun office-reader-epub-bookmark-toggle ()
  "Bookmark the current page, or remove the bookmarks on it."
  (interactive)
  (office-reader--require-doc)
  (if-let* ((names (office-reader-epub--bookmarks-here)))
      (progn (mapc #'bookmark-delete names)
             (message "Removed %d bookmark%s" (length names) (if (cdr names) "s" "")))
    (let* ((page (and (not office-reader-epub--continuous) (not office-reader-epub--fixed)
                      (car (office-reader-epub--page-of-chapter))))
           (name (format "%s, %s" (car (bookmark-make-record))
                         (if page (format "page %d" page)
                           (format "location %d" (car (office-reader-epub--location-number)))))))
      (bookmark-set name)
      (message "Bookmarked %s" name)))
  (office-reader-epub--refresh-panels))

(provide 'office-reader-epub-panels)
;;; office-reader-epub-panels.el ends here
