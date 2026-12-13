;;; office-reader-dired.el --- Dired integration for office documents, comics and images -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Reads documents without a document buffer (a first-page image, the page
;; count, the title) and builds the dired features on that: the minor mode
;; `office-reader-dired-mode' with a preview side window that follows point,
;; an info line and metadata columns, dimmed sidecar files and hidden office
;; lock files.  The commands on marked files are in
;; office-reader-dired-actions.el, the menus in office-reader-dired-menu.el.
;; Which files are documents is decided by `office-reader-formats', so a
;; format that registers itself is covered with no change here.  The design
;; is docs/specs/2026-12-13-dired-integration-design.md.
;;
;;   (add-hook 'dired-mode-hook #'office-reader-dired-mode)
;;
;; Keys, under `;' or `C-c o' (both free in dired, dired-x and image-dired):
;;   v preview  n/p page  i info  c columns  l lock files  s convert
;;   e export pages as images  P print  m merge PDFs  x extract pages
;;   o Org export  t template merge  T text  / search  a sidecars  O open
;;   ? menu

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'dired)
(require 'image-file)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-preview)

(declare-function office-reader-annotation-sidecar-candidates "office-reader-annotate")

(defgroup office-reader-dired nil
  "Dired and image-dired integration of office-reader."
  :group 'office-reader)

(defcustom office-reader-dired-preview-delay 0.2
  "Seconds point must rest on a file before the preview shows it."
  :type 'number)

(defcustom office-reader-dired-hide-lock-files t
  "Non-nil hides the lock files of Microsoft Office and LibreOffice.
They are named ~$name and .~lock.name#."
  :type 'boolean)

(defcustom office-reader-dired-columns-limit 200
  "Most files the metadata columns of one dired buffer open."
  :type 'integer)

(defcustom office-reader-dired-auto nil
  "Non-nil enables `office-reader-dired-mode' in every dired buffer."
  :type 'boolean
  :set (lambda (symbol value)
         (set-default symbol value)
         (if value
             (add-hook 'dired-mode-hook #'office-reader-dired-mode)
           (remove-hook 'dired-mode-hook #'office-reader-dired-mode))))

(defface office-reader-dired-sidecar '((t :inherit shadow))
  "Face of annotation sidecar files in dired.")

(defface office-reader-dired-column '((t :inherit font-lock-comment-face))
  "Face of the metadata after a document in dired.")

;;;; Preview

(defvar-local office-reader-dired--preview-timer nil "Debounce timer of a dired buffer.")
(defvar-local office-reader-dired--preview-on nil "Non-nil while this dired buffer drives the preview.")

(defun office-reader-dired--preview-update (dired-buffer)
  "Show the file at point of DIRED-BUFFER in the preview when it changed."
  (when (and (buffer-live-p dired-buffer)
             (buffer-local-value 'office-reader-dired--preview-on dired-buffer))
    (with-current-buffer dired-buffer
      (when-let* ((file (ignore-errors (dired-get-filename nil t))))
        (let ((buffer (get-buffer office-reader-preview-buffer-name)))
          (unless (and buffer (get-buffer-window buffer)
                       (equal file (buffer-local-value 'office-reader-preview--file buffer)))
            (office-reader-preview-display file)))))))

(defun office-reader-dired--preview-schedule ()
  "Restart the debounce timer of this dired buffer."
  (when office-reader-dired--preview-on
    (when (timerp office-reader-dired--preview-timer)
      (cancel-timer office-reader-dired--preview-timer))
    (setq office-reader-dired--preview-timer
          (run-with-timer office-reader-dired-preview-delay nil
                          #'office-reader-dired--preview-update (current-buffer)))))

;;;###autoload
(defun office-reader-dired-preview-toggle ()
  "Show or hide the preview of the file at point; it follows point while shown."
  (interactive)
  (if office-reader-dired--preview-on
      (progn
        (setq office-reader-dired--preview-on nil)
        (when (timerp office-reader-dired--preview-timer)
          (cancel-timer office-reader-dired--preview-timer))
        (remove-hook 'post-command-hook #'office-reader-dired--preview-schedule t)
        (when-let* ((window (get-buffer-window office-reader-preview-buffer-name)))
          (delete-window window)))
    (setq office-reader-dired--preview-on t)
    (add-hook 'post-command-hook #'office-reader-dired--preview-schedule nil t)
    (office-reader-dired--preview-update (current-buffer))))

(defalias 'office-reader-dired-preview-next-page #'office-reader-preview-next-page)
(defalias 'office-reader-dired-preview-previous-page #'office-reader-preview-previous-page)

;;;; Info and columns

;;;###autoload
(defun office-reader-dired-info (&optional file)
  "Say what is known about FILE (the file at point): format, size, pages, title."
  (interactive (list (dired-get-filename nil t)))
  (let ((file (or file (dired-get-filename nil t) (user-error "No file at point"))))
    (message "%s" (office-reader-preview-summary file))))

(defvar office-reader-dired--column-cache (make-hash-table :test #'equal)
  "(FILE . MTIME) -> text of the metadata column.")

(defun office-reader-dired--column-text (file)
  "Metadata column text of the document FILE, cached by its mtime."
  (let ((key (cons file (file-attribute-modification-time (file-attributes file)))))
    (or (gethash key office-reader-dired--column-cache)
        (puthash key
                 (let* ((info (office-reader-preview-info-alist file))
                        (pages (alist-get 'pages info)))
                   (string-join (delq nil (list (and pages (format "%dp" pages))
                                                (alist-get 'title info)
                                                (alist-get 'author info)
                                                (and (alist-get 'error info) "?")))
                                " · "))
                 office-reader-dired--column-cache))))

(defvar-local office-reader-dired--columns-on nil "Non-nil while the metadata columns show.")

(defconst office-reader-dired--lock-file-regexp "\\`\\(?:~\\$\\|\\.~lock\\..*#\\'\\)"
  "Names of Microsoft Office and LibreOffice lock files.")

(defconst office-reader-dired-sidecar-regexp "\\.annotations\\.\\(?:org\\|tsv\\|el\\)\\'"
  "Names of annotation sidecar files.")

(defun office-reader-dired--sidecar-p (file)
  "Non-nil when FILE names an annotation sidecar."
  (string-match-p office-reader-dired-sidecar-regexp file))

(defun office-reader-dired--has-sidecar-p (file)
  "Non-nil when an annotation sidecar of the document FILE exists."
  (require 'office-reader-annotate)
  (cl-some #'file-readable-p (office-reader-annotation-sidecar-candidates file)))

(defun office-reader-dired--clear-decorations ()
  "Remove the overlays this mode put into the buffer."
  (remove-overlays (point-min) (point-max) 'office-reader-dired t))

(defun office-reader-dired--hide-lock-files ()
  "Delete the lines of office lock files from the buffer."
  (save-excursion
    (let ((inhibit-read-only t))
      (goto-char (point-min))
      (while (not (eobp))
        (let ((name (dired-get-filename 'no-dir t)))
          (if (and name (string-match-p office-reader-dired--lock-file-regexp name))
              (delete-region (line-beginning-position) (progn (forward-line 1) (point)))
            (forward-line 1)))))))

(defun office-reader-dired--decorate ()
  "Hide lock files, dim sidecars and add the columns of this dired buffer."
  (when office-reader-dired-mode
    (office-reader-dired--clear-decorations)
    (when office-reader-dired-hide-lock-files
      (office-reader-dired--hide-lock-files))
    (save-excursion
      (goto-char (point-min))
      (let ((count 0))
        (while (not (eobp))
          (when-let* ((file (dired-get-filename nil t))
                      (name (file-name-nondirectory file)))
            (cond
             ((office-reader-dired--sidecar-p name)
              (let ((ov (make-overlay (line-beginning-position) (line-end-position))))
                (overlay-put ov 'office-reader-dired t)
                (overlay-put ov 'face 'office-reader-dired-sidecar)))
             ((and (not (file-directory-p file)) (office-reader-preview-format-of name))
              (let* ((mark (and (office-reader-dired--has-sidecar-p file) " ✎"))
                     (text (and office-reader-dired--columns-on
                                (< count office-reader-dired-columns-limit)
                                (progn (cl-incf count)
                                       (office-reader-dired--column-text file)))))
                (when (or mark text)
                  (let ((ov (make-overlay (line-end-position) (line-end-position))))
                    (overlay-put ov 'office-reader-dired t)
                    (overlay-put ov 'after-string
                                 (propertize (concat mark (and text (concat "  " text)))
                                             'face 'office-reader-dired-column))))))))
          (forward-line 1))))))

;;;###autoload
(defun office-reader-dired-toggle-columns ()
  "Show or hide the page count, title and author after each document."
  (interactive)
  (setq office-reader-dired--columns-on (not office-reader-dired--columns-on))
  (office-reader-dired--decorate))

;;;###autoload
(defun office-reader-dired-toggle-lock-files ()
  "Hide or show the office lock files in this dired buffer."
  (interactive)
  (setq office-reader-dired-hide-lock-files (not office-reader-dired-hide-lock-files))
  (revert-buffer)
  (message "Office lock files %s" (if office-reader-dired-hide-lock-files "hidden" "shown")))

;;;; Mode

(autoload 'office-reader-dired-convert "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-export-images "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-print "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-merge-pdfs "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-extract-pages "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-org-export "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-template-merge "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-extract-text "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-search "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-open-with-sidecars "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-open "office-reader-dired-actions" nil t)
(autoload 'office-reader-dired-menu "office-reader-dired-menu" nil t)
(autoload 'office-reader-dired-context-menu "office-reader-dired-menu")

(defvar-keymap office-reader-dired-command-map
  :doc "Commands of `office-reader-dired-mode' under its prefix keys."
  :prefix 'office-reader-dired-prefix
  "v" #'office-reader-dired-preview-toggle
  "n" #'office-reader-dired-preview-next-page
  "p" #'office-reader-dired-preview-previous-page
  "i" #'office-reader-dired-info
  "c" #'office-reader-dired-toggle-columns
  "l" #'office-reader-dired-toggle-lock-files
  "s" #'office-reader-dired-convert
  "e" #'office-reader-dired-export-images
  "P" #'office-reader-dired-print
  "m" #'office-reader-dired-merge-pdfs
  "x" #'office-reader-dired-extract-pages
  "o" #'office-reader-dired-org-export
  "t" #'office-reader-dired-template-merge
  "T" #'office-reader-dired-extract-text
  "/" #'office-reader-dired-search
  "a" #'office-reader-dired-open-with-sidecars
  "O" #'office-reader-dired-open
  "?" #'office-reader-dired-menu)

(defvar-keymap office-reader-dired-mode-map
  :doc "Keymap of `office-reader-dired-mode'."
  ";" 'office-reader-dired-prefix
  "C-c o" 'office-reader-dired-prefix)

;;;###autoload
(define-minor-mode office-reader-dired-mode
  "Preview, metadata and marked-file commands for office documents in dired.
\\{office-reader-dired-mode-map}"
  :lighter " Office"
  :keymap office-reader-dired-mode-map
  (if office-reader-dired-mode
      (progn
        (unless (derived-mode-p 'dired-mode)
          (setq office-reader-dired-mode nil)
          (user-error "`office-reader-dired-mode' is for dired buffers"))
        (add-hook 'dired-after-readin-hook #'office-reader-dired--decorate nil t)
        (add-hook 'context-menu-functions #'office-reader-dired-context-menu 90 t)
        (office-reader-dired--decorate))
    (remove-hook 'dired-after-readin-hook #'office-reader-dired--decorate t)
    (remove-hook 'context-menu-functions #'office-reader-dired-context-menu t)
    (when office-reader-dired--preview-on (office-reader-dired-preview-toggle))
    (office-reader-dired--clear-decorations)
    (revert-buffer)))

(provide 'office-reader-dired)
;;; office-reader-dired.el ends here
