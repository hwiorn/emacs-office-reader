;;; office-reader-dired-nav.el --- Round trips between document buffers and dired -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; From an office-reader buffer: `dired-jump' (C-x C-j) lands on the file,
;; `C-M-<next>' and `C-M-<prior>' open the next and previous document of the same
;; folder, and dired buffers of a folder are reverted after a document is
;; saved or converted there.  The folder listing is `office-reader-dired-nav-files',
;; also used to walk through the images of a folder.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'dired)
(require 'office-reader)
(require 'office-reader-preview)

(defgroup office-reader-dired-nav nil
  "Moving between a document and its folder."
  :group 'office-reader-dired)

(defcustom office-reader-dired-nav t
  "Non-nil turns `office-reader-dired-nav-mode' on in every document buffer."
  :type 'boolean)

(defcustom office-reader-dired-nav-wrap nil
  "Non-nil makes the next document after the last one the first."
  :type 'boolean)

(defcustom office-reader-dired-nav-refresh t
  "Non-nil reverts the dired buffers of a folder after a document is written there."
  :type 'boolean)

(defun office-reader-dired-nav--key (name)
  "Sort key of the file NAME: lower case, so the order matches a dired listing."
  (downcase name))

(defun office-reader-dired-nav-files (directory predicate)
  "Files of DIRECTORY for which PREDICATE holds, in natural name order.
Hidden files and directories are left out; digits compare as numbers, so
\"page2\" comes before \"page10\", as in `dired' with a version sort."
  (let ((files (cl-remove-if (lambda (f) (or (string-prefix-p "." (file-name-nondirectory f))
                                             (file-directory-p f)
                                             (not (funcall predicate f))))
                             (directory-files directory t nil t))))
    (sort files (lambda (a b)
                  (let ((ka (office-reader-dired-nav--key (file-name-nondirectory a)))
                        (kb (office-reader-dired-nav--key (file-name-nondirectory b))))
                    (if (equal ka kb) (string< a b) (string-version-lessp ka kb)))))))

(defun office-reader-dired-nav-neighbour (file delta predicate)
  "File DELTA places from FILE among the files of its folder matching PREDICATE.
Nil past either end unless `office-reader-dired-nav-wrap'."
  (let* ((file (expand-file-name file))
         (files (office-reader-dired-nav-files (file-name-directory file) predicate))
         (index (cl-position file files :test #'file-equal-p)))
    (when (and files index)
      (let ((target (+ index delta)))
        (cond ((and (>= target 0) (< target (length files))) (nth target files))
              (office-reader-dired-nav-wrap (nth (mod target (length files)) files)))))))

(defun office-reader-dired-nav--visit (delta)
  "Replace the current document buffer with the document DELTA places on."
  (let* ((file (or buffer-file-name (user-error "Buffer is not visiting a file")))
         (target (or (office-reader-dired-nav-neighbour file delta #'office-reader-preview-format-of)
                     (user-error (if (> delta 0) "No next document in this folder"
                                   "No previous document in this folder"))))
         (old (current-buffer)))
    (find-file target)
    (unless (or (eq old (current-buffer)) (buffer-modified-p old))
      (kill-buffer old))
    (current-buffer)))

(defun office-reader-dired-nav-next-file (&optional n)
  "Open the document N (default 1) places on in this folder."
  (interactive "p")
  (office-reader-dired-nav--visit (or n 1)))

(defun office-reader-dired-nav-previous-file (&optional n)
  "Open the document N (default 1) places back in this folder."
  (interactive "p")
  (office-reader-dired-nav--visit (- (or n 1))))

(defun office-reader-dired-refresh-directory (directory)
  "Revert the dired buffers that list DIRECTORY."
  (when office-reader-dired-nav-refresh
    (dolist (buffer (dired-buffers-for-dir (expand-file-name directory)))
      (with-current-buffer buffer (revert-buffer nil t)))))

(defun office-reader-dired-nav--after-save ()
  "Refresh dired for the folder of the document just saved."
  (when (and buffer-file-name (derived-mode-p 'office-reader-mode))
    (office-reader-dired-refresh-directory (file-name-directory buffer-file-name))))

(defun office-reader-dired-nav--after-formats-save (_id file &rest _)
  "Refresh dired for the folder FILE was written to."
  (office-reader-dired-refresh-directory (file-name-directory (expand-file-name file))))

(defvar-keymap office-reader-dired-nav-mode-map
  :doc "Keymap of `office-reader-dired-nav-mode'."
  "C-M-<next>" #'office-reader-dired-nav-next-file
  "C-M-<prior>" #'office-reader-dired-nav-previous-file)

;; The keys avoid every C-c prefix: a minor mode map that holds C-c M-n makes
;; C-c a prefix there, which shadows the CUA C-c of the format maps.
(define-minor-mode office-reader-dired-nav-mode
  "Next and previous document of the folder, from a document buffer."
  :lighter nil
  :keymap office-reader-dired-nav-mode-map)

(defun office-reader-dired-nav--enable ()
  "Turn `office-reader-dired-nav-mode' on in a document buffer.
Only when `office-reader-dired-nav' says so."
  (when (and office-reader-dired-nav buffer-file-name)
    (office-reader-dired-nav-mode 1)))

(add-hook 'office-reader-mode-hook #'office-reader-dired-nav--enable)
(add-hook 'after-save-hook #'office-reader-dired-nav--after-save)
(with-eval-after-load 'office-reader-formats
  (advice-add 'office-reader-formats-save :after #'office-reader-dired-nav--after-formats-save))

(provide 'office-reader-dired-nav)
;;; office-reader-dired-nav.el ends here
