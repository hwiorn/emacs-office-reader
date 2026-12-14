;;; office-reader-image-dired-view.el --- The image-dired display buffer for documents -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-image-dired-view-mode' is on in the image-dired display
;; buffer (`*image-dired-display-image*'), which shows the image of a page
;; of a document or an image file.  The buffer knows the file it shows
;; (`office-reader-image-dired--source'), so `office-reader-image-mode''s
;; file commands (C-c C-i c, m, d, i, e) act on it; `o' opens it and
;; `dired-jump' goes to its folder.
;;
;; A document has pages.  image-dired keeps n, p, SPC and DEL for the next
;; and previous file and image-mode keeps the arrow keys and S-SPC for
;; scrolling, so the pages take the keys nobody uses there:
;;
;;   ]  [               next and previous page
;;   C-<next> C-<prior> next and previous page
;;   <next> <prior>     scroll; past the bottom or top of the page, turn it
;;   M-< M->            first and last page
;;   g                  go to a page (`g' is `revert-buffer' in this buffer,
;;                      which has no file to revert)
;;
;; The page is rendered when it is shown (office-reader-image-dired.el) and
;; kept under the thumbnail folder by document, modification time, page and
;; size.  The header line and the mode line say "page k/n".  The gestures of
;; `office-reader-gesture' are on: a swipe or a tap in the left or right zone
;; turns the page (or goes to the next file past the last page), a pinch
;; zooms and a double tap toggles the fit.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'image-mode)
(require 'office-reader-gesture)
(require 'office-reader-image)

(defvar image-dired-display-image-buffer)
(defvar office-reader-image-dired--source)
(defvar office-reader-image-dired--page)
(defvar office-reader-image-dired--pages)
(defvar office-reader-image-dired--requested-page)
(declare-function image-dired-display-image "image-dired")
(declare-function image-dired-display-next "image-dired")
(declare-function dired-jump "dired-x")

;;;; Files

(defun office-reader-image-dired-open-source ()
  "Open the document or image the display buffer shows."
  (interactive)
  (find-file (or office-reader-image-dired--source (user-error "No file is shown here"))))

(defun office-reader-image-dired-jump ()
  "Jump to the dired buffer of the shown document, with point on it."
  (interactive)
  (dired-jump nil (or office-reader-image-dired--source (user-error "No file is shown here"))))

;;;; Pages

(defun office-reader-image-dired-view--pages ()
  "Number of pages of the shown document, else a `user-error'."
  (or office-reader-image-dired--pages (user-error "This is not a document with pages")))

(defun office-reader-image-dired-view-goto-page (page)
  "Show the 1-based PAGE of the document."
  (interactive (list (read-number (format "Go to page (1-%d): " (office-reader-image-dired-view--pages))
                                  (1+ office-reader-image-dired--page))))
  (let ((pages (office-reader-image-dired-view--pages)))
    (unless (<= 1 page pages)
      (user-error "Page %d is outside 1-%d" page pages))
    (let ((office-reader-image-dired--requested-page (1- page))
          (in-display (equal (buffer-name) image-dired-display-image-buffer)))
      (save-current-buffer
        (image-dired-display-image office-reader-image-dired--source))
      (when (and in-display (get-buffer image-dired-display-image-buffer))
        (set-buffer (get-buffer image-dired-display-image-buffer))))))

(defun office-reader-image-dired-view--shift (delta)
  "Show the page DELTA pages on; a `user-error' past the first or last page."
  (let ((pages (office-reader-image-dired-view--pages))
        (target (+ 1 office-reader-image-dired--page delta)))
    (cond ((< target 1) (user-error "First page"))
          ((> target pages) (user-error "Last page"))
          (t (office-reader-image-dired-view-goto-page target)))))

(defun office-reader-image-dired-view-next-page (&optional n)
  "Show the page N (default 1) pages on."
  (interactive "p")
  (office-reader-image-dired-view--shift (or n 1)))

(defun office-reader-image-dired-view-previous-page (&optional n)
  "Show the page N (default 1) pages back."
  (interactive "p")
  (office-reader-image-dired-view--shift (- (or n 1))))

(defun office-reader-image-dired-view-first-page ()
  "Show the first page."
  (interactive)
  (office-reader-image-dired-view-goto-page 1))

(defun office-reader-image-dired-view-last-page ()
  "Show the last page."
  (interactive)
  (office-reader-image-dired-view-goto-page (office-reader-image-dired-view--pages)))

(defun office-reader-image-dired-view-turn (delta)
  "Turn DELTA pages, or past the first or last page go DELTA files on.
The step of swipes and tap zones."
  (let ((target (and office-reader-image-dired--pages
                     (+ 1 office-reader-image-dired--page delta))))
    (if (and target (<= 1 target office-reader-image-dired--pages))
        (office-reader-image-dired-view-goto-page target)
      (image-dired-display-next delta))))

(defun office-reader-image-dired-view--scroll (scroll turn)
  "Call SCROLL; when the view did not move, call TURN to turn the page."
  (let ((before (cons (window-start) (window-vscroll nil t))))
    (funcall scroll)
    (when (equal before (cons (window-start) (window-vscroll nil t)))
      (funcall turn))))

(defun office-reader-image-dired-view-scroll-up ()
  "Scroll up; at the bottom of the page show the next page."
  (interactive)
  (office-reader-image-dired-view--scroll #'image-scroll-up #'office-reader-image-dired-view-next-page))

(defun office-reader-image-dired-view-scroll-down ()
  "Scroll down; at the top of the page show the previous page."
  (interactive)
  (office-reader-image-dired-view--scroll #'image-scroll-down #'office-reader-image-dired-view-previous-page))

;;;; Mode

(defvar-keymap office-reader-image-dired-view-mode-map
  :doc "Keymap of `office-reader-image-dired-view-mode'."
  "o" #'office-reader-image-dired-open-source
  "C-c C-i" 'office-reader-image-prefix
  "<remap> <dired-jump>" #'office-reader-image-dired-jump)

(defvar-local office-reader-image-dired-view--paged nil
  "Non-nil in a display buffer that shows a document; turns the page keys on.")

(defvar-keymap office-reader-image-dired-view-page-map
  :doc "Page keys of the display buffer of a document."
  "]" #'office-reader-image-dired-view-next-page
  "[" #'office-reader-image-dired-view-previous-page
  "C-<next>" #'office-reader-image-dired-view-next-page
  "C-<prior>" #'office-reader-image-dired-view-previous-page
  "M-<" #'office-reader-image-dired-view-first-page
  "M->" #'office-reader-image-dired-view-last-page
  "g" #'office-reader-image-dired-view-goto-page
  "<remap> <scroll-up-command>" #'office-reader-image-dired-view-scroll-up
  "<remap> <scroll-down-command>" #'office-reader-image-dired-view-scroll-down)

(defvar office-reader-image-dired-view-gesture-map
  (let ((map (make-sparse-keymap)))
    (office-reader-gesture-install-map map)
    map)
  "Gesture bindings of `office-reader-image-dired-view-mode'.")

(defun office-reader-image-dired-view--lighter ()
  "Mode line text: the page of a document, else the mode name."
  (if office-reader-image-dired--pages
      (format " page %d/%d" (1+ office-reader-image-dired--page) office-reader-image-dired--pages)
    " Img"))

(defun office-reader-image-dired-view--header ()
  "Header line: file name and page of the document."
  (format "%s  page %d/%d"
          (file-name-nondirectory office-reader-image-dired--source)
          (1+ office-reader-image-dired--page) office-reader-image-dired--pages))

(define-minor-mode office-reader-image-dired-view-mode
  "File commands, page turning and gestures in image-dired's display buffer.
\\{office-reader-image-dired-view-mode-map}"
  :lighter (:eval (office-reader-image-dired-view--lighter))
  :keymap office-reader-image-dired-view-mode-map
  (if office-reader-image-dired-view-mode
      (progn
        (setq buffer-read-only t)
        (setq office-reader-image-dired-view--paged (and office-reader-image-dired--pages t))
        (setq-local office-reader-image-gesture-step-function
                    (and office-reader-image-dired--pages #'office-reader-image-dired-view-turn))
        (setq-local header-line-format
                    (and office-reader-image-dired--pages
                         '(:eval (office-reader-image-dired-view--header)))))
    (setq office-reader-image-dired-view--paged nil)
    (kill-local-variable 'office-reader-image-gesture-step-function)
    (kill-local-variable 'header-line-format)))

(add-to-list 'minor-mode-map-alist
             (cons 'office-reader-image-dired-view-mode office-reader-image-dired-view-gesture-map))
(add-to-list 'minor-mode-map-alist
             (cons 'office-reader-image-dired-view--paged office-reader-image-dired-view-page-map))

(provide 'office-reader-image-dired-view)
;;; office-reader-image-dired-view.el ends here
