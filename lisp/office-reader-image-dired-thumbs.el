;;; office-reader-image-dired-thumbs.el --- The image-dired thumbnail buffer for documents -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-image-dired-thumbs-mode' is on in image-dired's thumbnail
;; buffer.  It adds
;;
;; - document actions on the thumbnail at point or on the marked thumbnails
;;   (image-dired's marks are dired marks): under `;' or `C-c o', the keys of
;;   `office-reader-dired-command-map' (O open, s convert, e export pages,
;;   P print, T text, o Org export, t template merge, i info, v preview,
;;   ? menu), plus E for open in the system's program.  The actions are the
;;   commands of office-reader-dired-actions.el, run in the thumbnails'
;;   dired buffer with point on the thumbnail's file;
;; - a context menu with the same actions, on right click (the thumbnail is
;;   selected first, as image-dired does) and on a long press;
;; - touch gestures: tap selects (image-dired's own binding), a double tap
;;   or double click on a document opens it in office-reader (on an image,
;;   image-dired's display), a horizontal swipe or sideways wheel moves to
;;   the next or previous thumbnail, a pinch scales the thumbnails;
;; - the page count, title and author of the document at point in the header
;;   line, from the cached document information.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'image-dired)
(require 'office-reader-gesture)
(require 'office-reader-preview)

(declare-function dired-goto-file "dired")
(declare-function office-reader-image-dired-document-p "office-reader-image-dired")
(declare-function office-reader-image-dired-info "office-reader-image-dired")
(declare-function office-reader-preview-display "office-reader-preview")
(declare-function image-dired-mouse-select-thumbnail "image-dired")
(declare-function image-dired-mouse-display-image "image-dired")

(autoload 'office-reader-image-dired-menu "office-reader-image-dired-menu" nil t)

(defgroup office-reader-image-dired-thumbs nil
  "The image-dired thumbnail buffer for documents."
  :group 'office-reader-image-dired)

(defcustom office-reader-image-dired-thumbs-scale-limits '(0.25 . 4.0)
  "Smallest and largest factor a pinch scales the thumbnails by."
  :type '(cons number number))

;;;; Actions

(defun office-reader-image-dired-thumbs--file ()
  "The original file of the thumbnail at point."
  (or (image-dired-original-file-name) (user-error "No thumbnail at point")))

(defun office-reader-image-dired-thumbs--run (command &optional prefix)
  "Call COMMAND interactively in the thumbnails' dired buffer.
Point is on the file of the thumbnail at point, so COMMAND acts on the
marked files, or on that file when none is marked.  PREFIX is the prefix
argument COMMAND sees."
  (let ((file (office-reader-image-dired-thumbs--file))
        (dired-buffer (image-dired-associated-dired-buffer)))
    (unless (buffer-live-p dired-buffer)
      (user-error "The dired buffer of these thumbnails is gone"))
    (with-current-buffer dired-buffer
      (save-excursion
        (unless (dired-goto-file file)
          (user-error "%s is not in %s" (file-name-nondirectory file) (buffer-name)))
        (let ((current-prefix-arg prefix))
          (call-interactively command))))))

(defmacro office-reader-image-dired-thumbs--define-action (name command doc)
  "Define the interactive function NAME that runs COMMAND on the thumbnails; DOC says what."
  (declare (indent 2))
  `(defun ,name (&optional arg)
     ,(concat doc "\nActs on the marked thumbnails, else on the thumbnail at point.")
     (interactive "P" image-dired-thumbnail-mode)
     (office-reader-image-dired-thumbs--run #',command arg)))

(office-reader-image-dired-thumbs--define-action office-reader-image-dired-thumbs-open
    office-reader-dired-open
  "Open the documents in office-reader; with a prefix argument in the system's program.")
(office-reader-image-dired-thumbs--define-action office-reader-image-dired-thumbs-convert
    office-reader-dired-convert
  "Convert the documents or save them as another format.")
(office-reader-image-dired-thumbs--define-action office-reader-image-dired-thumbs-export-images
    office-reader-dired-export-images
  "Export the pages of the documents as images.")
(office-reader-image-dired-thumbs--define-action office-reader-image-dired-thumbs-print
    office-reader-dired-print
  "Print the documents.")
(office-reader-image-dired-thumbs--define-action office-reader-image-dired-thumbs-extract-text
    office-reader-dired-extract-text
  "Extract the text of the documents.")
(office-reader-image-dired-thumbs--define-action office-reader-image-dired-thumbs-org-export
    office-reader-dired-org-export
  "Export the Org files to another format.")
(office-reader-image-dired-thumbs--define-action office-reader-image-dired-thumbs-template-merge
    office-reader-dired-template-merge
  "Generate the documents the #+TEMPLATE: keywords of the Org files name.")
(office-reader-image-dired-thumbs--define-action office-reader-image-dired-thumbs-info
    office-reader-dired-info
  "Say what is known about the document: format, size, pages, title.")

(defun office-reader-image-dired-thumbs-open-external ()
  "Open the documents in the system's program."
  (interactive nil image-dired-thumbnail-mode)
  (office-reader-image-dired-thumbs--run #'office-reader-dired-open t))

(defun office-reader-image-dired-thumbs-preview ()
  "Show the preview of the document at point."
  (interactive nil image-dired-thumbnail-mode)
  (office-reader-preview-display (office-reader-image-dired-thumbs--file)))

(defvar-keymap office-reader-image-dired-thumbs-command-map
  :doc "Commands of `office-reader-image-dired-thumbs-mode' under its prefix keys."
  :prefix 'office-reader-image-dired-prefix
  "O" #'office-reader-image-dired-thumbs-open
  "E" #'office-reader-image-dired-thumbs-open-external
  "v" #'office-reader-image-dired-thumbs-preview
  "i" #'office-reader-image-dired-thumbs-info
  "s" #'office-reader-image-dired-thumbs-convert
  "e" #'office-reader-image-dired-thumbs-export-images
  "P" #'office-reader-image-dired-thumbs-print
  "T" #'office-reader-image-dired-thumbs-extract-text
  "o" #'office-reader-image-dired-thumbs-org-export
  "t" #'office-reader-image-dired-thumbs-template-merge
  "?" #'office-reader-image-dired-menu)

;;;; Context menu

(defconst office-reader-image-dired-thumbs--context-items
  '((office-reader-image-dired-thumbs-open "Open in office-reader")
    (office-reader-image-dired-thumbs-open-external "Open externally")
    (office-reader-image-dired-thumbs-preview "Preview")
    (office-reader-image-dired-thumbs-info "Info")
    (office-reader-image-dired-thumbs-convert "Convert / save as...")
    (office-reader-image-dired-thumbs-export-images "Export pages as images")
    (office-reader-image-dired-thumbs-print "Print...")
    (office-reader-image-dired-thumbs-extract-text "Extract text")
    (office-reader-image-dired-thumbs-org-export "Org export...")
    (office-reader-image-dired-thumbs-template-merge "Template merge"))
  "Context menu entries: (COMMAND LABEL).")

(defun office-reader-image-dired-thumbs-context-menu (menu _click)
  "Add the actions to the context MENU when the thumbnail at point is a document."
  (when (and (derived-mode-p 'image-dired-thumbnail-mode)
             (office-reader-image-dired-document-p (image-dired-original-file-name)))
    (define-key menu [office-reader-image-dired-separator] menu-bar-separator)
    (dolist (item (reverse office-reader-image-dired-thumbs--context-items))
      (define-key menu (vector (car item))
                  `(menu-item ,(cadr item) ,(car item) :help "office-reader"))))
  menu)

(defun office-reader-image-dired-thumbs-popup (event)
  "Select the thumbnail at EVENT, as image-dired does, and open the context menu."
  (interactive "e")
  (image-dired-mouse-select-thumbnail event)
  (let ((menu (office-reader-image-dired-thumbs-context-menu
               (make-sparse-keymap "office-reader") event)))
    (when (cdr (cdr menu))
      (popup-menu menu event))))

(defun office-reader-image-dired-thumbs-open-at (event)
  "Open the document double-clicked or double-tapped at EVENT; show an image."
  (interactive "e")
  (image-dired-mouse-select-thumbnail event)
  (let ((file (image-dired-original-file-name)))
    (if (office-reader-image-dired-document-p file)
        (find-file file)
      (image-dired-mouse-display-image event))))

;;;; Thumbnail size

(defvar-local office-reader-image-dired-thumbs--scale 1.0
  "Factor the thumbnails of this buffer are scaled by.")

(defun office-reader-image-dired-thumbs--rescale (scale)
  "Show every thumbnail of the buffer at SCALE times its size."
  (setq office-reader-image-dired-thumbs--scale scale)
  (let ((inhibit-read-only t)
        (pos (point-min)))
    (while (setq pos (text-property-not-all pos (point-max) 'image-dired-thumbnail nil))
      (let ((end (or (next-single-property-change pos 'image-dired-thumbnail) (point-max)))
            (spec (get-text-property pos 'display)))
        (when (eq (car-safe spec) 'image)
          (let ((copy (copy-tree spec)))
            (setf (image-property copy :scale) scale)
            (put-text-property pos end 'display copy)))
        (setq pos end)))))

(defun office-reader-image-dired-thumbs--reflow (scale)
  "Line the thumbnails up again for thumbnails SCALE times their size."
  (when (get-buffer-window (current-buffer))
    (let ((size (round (* scale (office-reader-image-dired--thumb-size)))))
      (cl-letf (((symbol-function 'image-dired--thumb-size) (lambda () size)))
        (image-dired-line-up-dynamic)))))

(defun office-reader-image-dired-thumbs--clamp (scale)
  "SCALE within `office-reader-image-dired-thumbs-scale-limits'."
  (max (car office-reader-image-dired-thumbs-scale-limits)
       (min (cdr office-reader-image-dired-thumbs-scale-limits) scale)))

(cl-defmethod office-reader-gesture-step ((_ (eql image-dired-thumbs)) n)
  (if (> n 0) (image-dired-forward-image n) (image-dired-backward-image (- n))))

(cl-defmethod office-reader-gesture-text-view-p ((_ (eql image-dired-thumbs)))
  t)

(cl-defmethod office-reader-gesture-selection-p ((_ (eql image-dired-thumbs)))
  nil)

(cl-defmethod office-reader-gesture-zoom-base ((_ (eql image-dired-thumbs)))
  office-reader-image-dired-thumbs--scale)

(cl-defmethod office-reader-gesture-zoom-preview ((_ (eql image-dired-thumbs)) window ratio state)
  (with-current-buffer (window-buffer window)
    (office-reader-image-dired-thumbs--rescale
     (office-reader-image-dired-thumbs--clamp (* ratio (plist-get state :base))))))

(cl-defmethod office-reader-gesture-zoom ((_ (eql image-dired-thumbs)) window ratio state)
  (with-current-buffer (window-buffer window)
    (let ((scale (office-reader-image-dired-thumbs--clamp (* ratio (plist-get state :base)))))
      (office-reader-image-dired-thumbs--rescale scale)
      (office-reader-image-dired-thumbs--reflow scale))))

(cl-defmethod office-reader-gesture-toggle-fit ((_ (eql image-dired-thumbs)))
  (office-reader-image-dired-thumbs--rescale 1.0)
  (office-reader-image-dired-thumbs--reflow 1.0))

;;;; Mode

(defvar-keymap office-reader-image-dired-thumbs-mode-map
  :doc "Keymap of `office-reader-image-dired-thumbs-mode'."
  ";" 'office-reader-image-dired-prefix
  "C-c o" 'office-reader-image-dired-prefix
  "<double-mouse-1>" #'office-reader-image-dired-thumbs-open-at
  "<down-mouse-3>" #'office-reader-image-dired-thumbs-popup
  "<wheel-left>" #'office-reader-gesture-wheel-horizontal
  "<wheel-right>" #'office-reader-gesture-wheel-horizontal
  "<touchscreen-scroll>" #'office-reader-gesture-touch-scroll)

(office-reader-gesture-install-map office-reader-image-dired-thumbs-mode-map t)

;;;###autoload
(define-minor-mode office-reader-image-dired-thumbs-mode
  "Document actions, context menu and gestures in image-dired's thumbnail buffer.
\\{office-reader-image-dired-thumbs-mode-map}"
  :lighter " Office"
  (if office-reader-image-dired-thumbs-mode
      (add-hook 'context-menu-functions #'office-reader-image-dired-thumbs-context-menu 90 t)
    (remove-hook 'context-menu-functions #'office-reader-image-dired-thumbs-context-menu t)))

;;;; Information in the header line

(defun office-reader-image-dired-thumbs--summary (file)
  "Page count, title and author of the document FILE, or nil."
  (let* ((info (office-reader-image-dired-info file))
         (pages (alist-get 'pages info))
         (parts (delq nil (list (and pages (format "%d page%s" pages (if (= pages 1) "" "s")))
                                (alist-get 'title info)
                                (alist-get 'author info)))))
    (and parts (string-join parts " · "))))

(defun office-reader-image-dired-thumbs--info-line ()
  "Append the information of the document at point to the header line.
Advice after `image-dired--update-header-line'."
  (when (and (derived-mode-p 'image-dired-thumbnail-mode) (stringp header-line-format))
    (when-let* ((file (image-dired-original-file-name))
                ((office-reader-image-dired-document-p file))
                (summary (office-reader-image-dired-thumbs--summary file)))
      (setq header-line-format
            (concat header-line-format "  " (replace-regexp-in-string "%" "%%" summary))))))

(provide 'office-reader-image-dired-thumbs)
;;; office-reader-image-dired-thumbs.el ends here
