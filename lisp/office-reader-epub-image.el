;;; office-reader-epub-image.el --- Image viewer of the EPUB reader  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Open a picture of the book in a window of its own, at its full size, and
;; zoom it: the picture at point (or the one double-clicked) is shown in an
;; `image-mode' buffer taking over the window.  + and - zoom, 0 fits it to the
;; window again and q goes back to the book.

;;; Code:

(require 'image-mode)
(require 'office-reader-core)
(require 'office-reader-epub)

(defvar-keymap office-reader-epub-image-mode-map
  :doc "Keys of the image viewer."
  "+" #'image-increase-size
  "=" #'image-increase-size
  "-" #'image-decrease-size
  "0" #'office-reader-epub-image-fit
  "q" #'office-reader-epub-image-quit)

(define-derived-mode office-reader-epub-image-mode image-mode "EPUB-Image"
  "Viewer of a picture of an EPUB book.")

(defun office-reader-epub-image-fit ()
  "Show the whole picture, fitted to the window."
  (interactive)
  (image-transform-fit-both))

(defun office-reader-epub-image-quit ()
  "Close the viewer and show the book again."
  (interactive)
  (quit-window t))

(defun office-reader-epub--image-buffer (path)
  "A buffer holding the picture PATH of the book."
  (let ((data (condition-case err
                  (office-reader-epub-dyn-resource office-reader--doc path nil)
                (rust-error (user-error "Cannot read %s: %s" path (error-message-string err)))))
        (buffer (generate-new-buffer (format "*EPUB image: %s*" path))))
    (with-current-buffer buffer
      (set-buffer-multibyte nil)
      (insert data)
      (goto-char (point-min))
      (setq buffer-file-name nil)
      (office-reader-epub-image-mode)
      (set-buffer-modified-p nil))
    buffer))

(defun office-reader-epub-view-image (&optional pos)
  "View the picture at POS (default point) in the whole window."
  (interactive)
  (office-reader--require-doc)
  (let ((path (get-text-property (or pos (point)) 'office-reader-epub-image)))
    (unless path
      (user-error "No picture here"))
    (unless (display-images-p)
      (user-error "This display cannot show pictures"))
    (pop-to-buffer-same-window (office-reader-epub--image-buffer path))))

(defun office-reader-epub-mouse-view-image (event)
  "View the picture double-clicked with EVENT."
  (interactive "e")
  (let ((pos (posn-point (event-start event))))
    (when (and pos (get-text-property pos 'office-reader-epub-image))
      (office-reader-epub-view-image pos))))

(provide 'office-reader-epub-image)
;;; office-reader-epub-image.el ends here
