;;; office-reader-command-map-render.el --- Render command maps for review  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Turns a format's command map into an Org document grouped by menu path,
;; so people can review labels, keys and context menus.  Usage:
;;   emacs --batch -L lisp -l office-reader-command-map-render \
;;     -f office-reader-command-map-render-all

;;; Code:

(require 'office-reader-command-map)
(require 'seq)
(require 'cl-lib)
(require 'subr-x)

(defconst office-reader-command-map-render--key-columns
  '(:mac :cua :office :emacs :hancom :show)
  "Key layers shown as columns, in order.")

(defun office-reader-command-map-render--cell (text)
  "Return TEXT as an Org table cell, escaping pipes."
  (if (or (null text) (string-empty-p text))
      "| "
    (format "| %s " (string-replace "|" "\\vert{}" text))))

(defun office-reader-command-map-render--code (key)
  "Return KEY (a string or list of strings) in Org verbatim markup, or nil.
A `|' cannot sit inside a table cell's verbatim, so it is written as
`\\vert{}' between the verbatim parts around it."
  (and key
       (mapconcat
        (lambda (k)
          (string-trim
           (string-join
            (mapcar (lambda (part)
                      (let ((part (string-trim part)))
                        (if (string-empty-p part) "" (format "=%s=" part))))
                    (split-string k "|"))
            " \\vert{} ")))
        (ensure-list key) " ")))

(defun office-reader-command-map-render--evil (evil)
  "Return the EVIL plist as \"state: =key=\" pairs."
  (string-join
   (cl-loop for (state key) on evil by #'cddr
            when key
            collect (format "%s: %s" (substring (symbol-name state) 1)
                            (office-reader-command-map-render--code key)))
   ", "))

(defun office-reader-command-map-render--line (row engine-cmd)
  "Return the Org table line for visible ROW; ENGINE-CMD may be nil."
  (let ((keys (plist-get row :keys)))
    (concat
     (office-reader-command-map-render--cell (plist-get row :ko))
     (office-reader-command-map-render--cell
      (or (plist-get row :en) (alist-get 'label engine-cmd)))
     (mapconcat (lambda (layer)
                  (office-reader-command-map-render--cell
                   (office-reader-command-map-render--code (plist-get keys layer))))
                office-reader-command-map-render--key-columns "")
     (office-reader-command-map-render--cell
      (office-reader-command-map-render--evil (plist-get row :evil)))
     (office-reader-command-map-render--cell
      (mapconcat #'symbol-name (plist-get row :context) ", "))
     (office-reader-command-map-render--cell (and (plist-get row :strip) "✓"))
     (office-reader-command-map-render--cell
      (office-reader-command-map-render--code (plist-get row :id)))
     "|")))

(defun office-reader-command-map-render--menu (row engine-cmd)
  "Return the menu heading for ROW."
  (let ((path (or (plist-get row :menu)
                  (append (alist-get 'menu engine-cmd) nil))))
    (if path (string-join path " › ") "(no menu)")))

(defun office-reader-command-map-render-org (format rows engine)
  "Return the review document for FORMAT's ROWS against ENGINE as a string."
  (let* ((by-id (make-hash-table :test #'equal))
         (visible (seq-remove (lambda (r) (plist-get r :hidden)) rows))
         (hidden (seq-filter (lambda (r) (plist-get r :hidden)) rows))
         (groups nil))
    (dolist (cmd (append (alist-get 'commands engine) nil))
      (puthash (alist-get 'id cmd) cmd by-id))
    (dolist (row visible)
      (let* ((cmd (gethash (plist-get row :id) by-id))
             (menu (office-reader-command-map-render--menu row cmd))
             (cell (assoc menu groups)))
        (if cell
            (push row (cdr cell))
          (push (list menu row) groups))))
    (with-temp-buffer
      (insert (format "#+TITLE: Command map — %s\n" format)
              (format "#+SUBTITLE: engine %s @ %s\n\n"
                      (alist-get 'source engine) (alist-get 'rev engine))
              (format "Summary: visible %d, hidden %d, tool strip %d, with context menu %d\n\n"
                      (length visible) (length hidden)
                      (seq-count (lambda (r) (plist-get r :strip)) visible)
                      (seq-count (lambda (r) (plist-get r :context)) visible))
              "* Commands\n")
      (dolist (group (sort (nreverse groups) (lambda (a b) (string< (car a) (car b)))))
        (insert (format "** %s\n" (car group))
                "| 한국어 | English | macOS | CUA | Office | Emacs | Hancom | Show | Evil | Context | Strip | id |\n"
                "|-\n")
        (dolist (row (nreverse (cdr group)))
          (insert (office-reader-command-map-render--line
                   row (gethash (plist-get row :id) by-id))
                  "\n"))
        (insert "\n"))
      (insert "* Hidden\n| id | Engine label | Reason |\n|-\n")
      (dolist (row hidden)
        (insert (office-reader-command-map-render--cell
                 (office-reader-command-map-render--code (plist-get row :id)))
                (office-reader-command-map-render--cell
                 (alist-get 'label (gethash (plist-get row :id) by-id)))
                (office-reader-command-map-render--cell (plist-get row :hidden))
                "|\n"))
      (buffer-string))))

(defun office-reader-command-map-render-all ()
  "Write docs/command-map/FORMAT.org for every format that has a map."
  (let ((out-dir (expand-file-name "../docs/command-map/" office-reader-command-map-root)))
    (make-directory out-dir t)
    (dolist (format office-reader-command-map-formats)
      (when (file-exists-p (expand-file-name (format "%s.eld" format)
                                             office-reader-command-map-root))
        (with-temp-file (expand-file-name (format "%s.org" format) out-dir)
          (insert (office-reader-command-map-render-org
                   format
                   (office-reader-command-map-rows format)
                   (office-reader-command-map--read-engine format))))
        (message "rendered %s" format)))))

(provide 'office-reader-command-map-render)
;;; office-reader-command-map-render.el ends here
