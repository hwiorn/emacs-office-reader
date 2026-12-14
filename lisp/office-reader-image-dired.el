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
;; document.  The display buffer remembers the document it shows (and the
;; page), so its file commands act on the document and never on the cached
;; page image; turning pages, gestures, the menus and the info line are in
;; office-reader-image-dired-view.el and office-reader-image-dired-thumbs.el.
;; The design is docs/specs/2026-12-13-dired-integration-design.md.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'image-dired)
(require 'office-reader-preview)
(require 'office-reader-image)
(require 'office-reader-image-dired-view)
(require 'office-reader-image-dired-thumbs)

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

(defun office-reader-image-dired--image-bytes (file size &optional page)
  "Bytes of an image of FILE's PAGE (0-based, default the first), SIZE pixels.
A tile on failure."
  (condition-case err
      (cdr (office-reader-preview-render file (or page 0) size))
    (error
     (setf (alist-get file office-reader-image-dired-failures nil nil #'equal)
           (error-message-string err))
     (office-reader-preview-tile
      (upcase (symbol-name (office-reader-preview-format-of file)))
      (list (file-name-nondirectory file))))))

(defun office-reader-image-dired--write (file target size &optional page)
  "Write the image of FILE's PAGE, SIZE pixels, to TARGET unless it is fresh.
Return TARGET."
  (unless (office-reader-image-dired--fresh-p file target)
    (make-directory (file-name-directory target) t)
    (let ((data (office-reader-image-dired--image-bytes file size page))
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

(defun office-reader-image-dired--display-file (file &optional page)
  "File with the image of PAGE (0-based) of the document FILE.
The name holds page and size and the file the modification time of FILE, so a
page is rendered once per document version and size."
  (let ((page (or page 0)))
    (office-reader-image-dired--write
     file (format "%s-display-p%d-%d.png"
                  (file-name-sans-extension (image-dired-thumb-name file))
                  page office-reader-image-dired-display-size)
     office-reader-image-dired-display-size page)))

;;;; Document information

(defvar office-reader-image-dired--info-cache (make-hash-table :test #'equal)
  "(FILE . MODIFICATION-TIME) -> alist of `office-reader-preview-info-alist'.")

(defun office-reader-image-dired-info (file)
  "Facts about the document FILE (pages, title, author), cached by mtime."
  (let ((key (cons file (file-attribute-modification-time (file-attributes file)))))
    (or (gethash key office-reader-image-dired--info-cache)
        (puthash key (office-reader-preview-info-alist file)
                 office-reader-image-dired--info-cache))))

(defun office-reader-image-dired-page-count (file)
  "Number of pages of the document FILE, or nil when it cannot be read."
  (alist-get 'pages (office-reader-image-dired-info file)))

;;;; The display buffer

(defvar-local office-reader-image-dired--source nil
  "The file the display buffer shows: the original document or image.")
(put 'office-reader-image-dired--source 'permanent-local t)

(defvar-local office-reader-image-dired--page 0
  "The 0-based page of the document the display buffer shows.")
(put 'office-reader-image-dired--page 'permanent-local t)

(defvar-local office-reader-image-dired--pages nil
  "Number of pages of the document in the display buffer; nil for an image.")
(put 'office-reader-image-dired--pages 'permanent-local t)

(defvar office-reader-image-dired--requested-page 0
  "The 0-based page the next `image-dired-display-image' of a document shows.")

(defun office-reader-image-dired--step-file (delta)
  "Show the file DELTA thumbnails on in image-dired's order."
  (let ((in-display (equal (buffer-name) image-dired-display-image-buffer)))
    (image-dired-display-next delta)
    (when (and in-display (get-buffer image-dired-display-image-buffer))
      (set-buffer (get-buffer image-dired-display-image-buffer)))))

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
  "Show FILE in the display buffer; call ORIGINAL with FILE and ARGS.
A document is shown as the image of its page.  The buffer remembers FILE
itself and steps through the files in image-dired's order."
  (if (not (stringp file))
      (apply original file args)
    (let* ((source (expand-file-name file))
           (pages (and (office-reader-image-dired-document-p source)
                       (office-reader-image-dired-page-count source)))
           (page (if pages (max 0 (min (1- pages) office-reader-image-dired--requested-page)) 0))
           (remember (lambda ()
                       (setq office-reader-image-dired--source source
                             office-reader-image-dired--page page
                             office-reader-image-dired--pages pages
                             office-reader-image-source source
                             office-reader-image-step-function #'office-reader-image-dired--step-file))))
      (with-current-buffer (get-buffer-create image-dired-display-image-buffer)
        (funcall remember))
      (prog1 (apply original
                    (if (office-reader-image-dired-document-p source)
                        (office-reader-image-dired--display-file source page)
                      file)
                    args)
        ;; Emacs 29/30 may kill and recreate the display buffer while showing
        ;; the file (and Emacs 29 may set `buffer-file-name' to the cache PNG),
        ;; so set the buffer it left up again.
        (with-current-buffer (get-buffer-create image-dired-display-image-buffer)
          (when (office-reader-image-dired-document-p source)
            (setq buffer-file-name nil))
          (funcall remember)
          (office-reader-image-dired-view-mode 1))))))

(defconst office-reader-image-dired--advice
  '((image-dired--file-name-regexp :filter-return office-reader-image-dired--regexp)
    (image-dired-image-file-name-regexp :filter-return office-reader-image-dired--regexp)
    (image-dired-thumb-name :around office-reader-image-dired--around-thumb-name)
    (image-dired--get-create-thumbnail-file :around office-reader-image-dired--around-get-create)
    (image-dired-create-thumb :around office-reader-image-dired--around-create-thumb)
    (image-dired-display-image :around office-reader-image-dired--around-display)
    (image-dired--update-header-line :after office-reader-image-dired-thumbs--info-line))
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
      (progn
        (add-hook 'image-dired-thumbnail-mode-hook #'office-reader-image-dired-thumbs-mode)
        (keymap-set image-dired-thumbnail-mode-map "o" #'office-reader-image-dired-open-document))
    (remove-hook 'image-dired-thumbnail-mode-hook #'office-reader-image-dired-thumbs-mode)
    (keymap-unset image-dired-thumbnail-mode-map "o" t)))

(when office-reader-image-dired-auto
  (office-reader-image-dired-mode 1))

(provide 'office-reader-image-dired)
;;; office-reader-image-dired.el ends here
