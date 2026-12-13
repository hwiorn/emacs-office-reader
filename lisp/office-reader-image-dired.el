;;; office-reader-image-dired.el --- image-dired thumbnails of documents, comics and layered images -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-image-dired-mode' (on by default once image-dired is
;; loaded) lets image-dired thumbnail every file of `office-reader-formats':
;; the first page, the cover of an EPUB or comic, the composite of a layered
;; image.  The page is rendered through the format's module
;; (office-reader-preview.el) and written where `image-dired-thumb-name' says,
;; with the document's modification time, so a changed document (newer or
;; older) is thumbnailed again.  The documents are matched by the image-dired
;; file name regexp only: `image-file-name-regexp' is untouched, so Emacs does
;; not treat them as images anywhere else.  A document whose module is
;; missing or that cannot be read gets a tile with its format and name.
;;
;; In the thumbnail buffer RET and SPC show the page image in the display
;; buffer; `o' (`office-reader-image-dired-open-document') opens the
;; document.  The design is docs/specs/2026-12-13-dired-integration-design.md.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'image-dired)
(require 'office-reader-preview)

(defgroup office-reader-image-dired nil
  "Thumbnails of office-reader files in image-dired."
  :group 'office-reader-dired)

(defcustom office-reader-image-dired-auto t
  "Non-nil turns `office-reader-image-dired-mode' on when this library is loaded."
  :type 'boolean)

(defcustom office-reader-image-dired-display-size 900
  "Pixels of the longer side of the page image shown in the display buffer."
  :type 'integer)

(defvar office-reader-image-dired-failures nil
  "Alist (FILE . REASON) of the documents that got a tile instead of a page.")

(defun office-reader-image-dired--thumb-size ()
  "Thumbnail size in pixels."
  (if (fboundp 'image-dired--thumb-size) (image-dired--thumb-size) image-dired-thumb-size))

(defun office-reader-image-dired-document-p (file)
  "Non-nil when FILE is a document image-dired should thumbnail."
  (and (stringp file) (office-reader-preview-format-of file) t))

(defun office-reader-image-dired--stamp (file target)
  "Give TARGET the modification time of FILE."
  (set-file-times target (file-attribute-modification-time (file-attributes file))))

(defun office-reader-image-dired--fresh-p (file target)
  "Non-nil when TARGET was made from the current FILE (same modification time)."
  (and (file-exists-p target)
       (time-equal-p (file-attribute-modification-time (file-attributes target))
                     (file-attribute-modification-time (file-attributes file)))))

(defun office-reader-image-dired--image-bytes (file size)
  "Bytes of an image of FILE's first page, SIZE pixels; a tile on failure."
  (condition-case err
      (cdr (office-reader-preview-render file 0 size))
    (error
     (setf (alist-get file office-reader-image-dired-failures nil nil #'equal)
           (error-message-string err))
     (office-reader-preview-tile
      (upcase (symbol-name (office-reader-preview-format-of file)))
      (list (file-name-nondirectory file))))))

(defun office-reader-image-dired--write (file target size)
  "Write the image of FILE, SIZE pixels, to TARGET unless it is fresh.
Return TARGET."
  (unless (office-reader-image-dired--fresh-p file target)
    (make-directory (file-name-directory target) t)
    (let ((data (office-reader-image-dired--image-bytes file size))
          (coding-system-for-write 'binary))
      (with-temp-file target
        (set-buffer-multibyte nil)
        (insert data))
      (set-file-modes target #o600)
      (office-reader-image-dired--stamp file target)
      (when (fboundp 'clear-image-cache)
        (clear-image-cache target))))
  target)

(defun office-reader-image-dired-ensure-thumbnail (file &optional thumbnail)
  "Make the thumbnail of the document FILE when it is missing or stale.
THUMBNAIL names it, `image-dired-thumb-name' by default.  Return its name."
  (office-reader-image-dired--write
   file (or thumbnail (image-dired-thumb-name file)) (office-reader-image-dired--thumb-size)))

(defun office-reader-image-dired--display-file (file)
  "File holding the page image of the document FILE for the display buffer."
  (office-reader-image-dired--write
   file (concat (file-name-sans-extension (image-dired-thumb-name file)) "-display.png")
   office-reader-image-dired-display-size))

;;;; Advice

(defun office-reader-image-dired--regexp (original)
  "Return the regexp of ORIGINAL (a regexp) joined with the document regexps."
  (let ((case-fold-search nil))
    (mapconcat (lambda (re) (concat "\\(?:" re "\\)"))
               (cons original
                     (delq nil (mapcar (lambda (entry) (plist-get (cdr entry) :regexp))
                                       office-reader-formats)))
               "\\|")))

(defun office-reader-image-dired--around-thumb-name (original file)
  "Name a document's thumbnail .png; else call ORIGINAL for FILE.
ORIGINAL is `image-dired-thumb-name'."
  (let ((name (funcall original file)))
    (if (and (office-reader-image-dired-document-p file) (string-suffix-p ".jpg" name))
        (concat (file-name-sans-extension name) ".png")
      name)))

(defun office-reader-image-dired--around-get-create (original file)
  "Thumbnail documents synchronously; call ORIGINAL for other FILE."
  (if (office-reader-image-dired-document-p file)
      (office-reader-image-dired-ensure-thumbnail file)
    (funcall original file)))

(defun office-reader-image-dired--around-create-thumb (original file thumbnail)
  "Thumbnail documents synchronously; call ORIGINAL for other FILE and THUMBNAIL."
  (if (office-reader-image-dired-document-p file)
      (office-reader-image-dired-ensure-thumbnail file thumbnail)
    (funcall original file thumbnail)))

(defun office-reader-image-dired--around-display (original file &rest args)
  "Show the page image of a document; call ORIGINAL with FILE and ARGS otherwise."
  (apply original
         (if (and (stringp file) (office-reader-image-dired-document-p (expand-file-name file)))
             (office-reader-image-dired--display-file (expand-file-name file))
           file)
         args))

(defconst office-reader-image-dired--advice
  '((image-dired--file-name-regexp :filter-return office-reader-image-dired--regexp)
    (image-dired-image-file-name-regexp :filter-return office-reader-image-dired--regexp)
    (image-dired-thumb-name :around office-reader-image-dired--around-thumb-name)
    (image-dired--get-create-thumbnail-file :around office-reader-image-dired--around-get-create)
    (image-dired-create-thumb :around office-reader-image-dired--around-create-thumb)
    (image-dired-display-image :around office-reader-image-dired--around-display))
  "Functions of image-dired that get advice: (FUNCTION HOW ADVICE).")

;;;; Commands

;;;###autoload
(defun office-reader-image-dired-open-document ()
  "Open the document of the thumbnail at point (or the file at point in dired)."
  (interactive)
  (let ((file (if (derived-mode-p 'image-dired-thumbnail-mode)
                  (image-dired-original-file-name)
                (dired-get-filename nil t))))
    (unless file (user-error "No file here"))
    (find-file file)))

(defvar image-dired-thumbnail-mode-map)

;;;###autoload
(define-minor-mode office-reader-image-dired-mode
  "Thumbnails of office-reader documents in image-dired."
  :global t
  :group 'office-reader-image-dired
  (dolist (spec office-reader-image-dired--advice)
    (cl-destructuring-bind (function how advice) spec
      (when (fboundp function)
        (if office-reader-image-dired-mode
            (advice-add function how advice)
          (advice-remove function advice)))))
  (if office-reader-image-dired-mode
      (keymap-set image-dired-thumbnail-mode-map "o" #'office-reader-image-dired-open-document)
    (keymap-unset image-dired-thumbnail-mode-map "o" t)))

(when office-reader-image-dired-auto
  (office-reader-image-dired-mode 1))

(provide 'office-reader-image-dired)
;;; office-reader-image-dired.el ends here
