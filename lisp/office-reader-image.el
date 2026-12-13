;;; office-reader-image.el --- Folder navigation, fit, rotate and file commands for image-mode -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-image-mode' is a minor mode for plain images in
;; `image-mode'.  It binds nothing that `image-mode' already binds: every key
;; is under `C-c C-i' (or `office-reader-image-prefix').
;;
;;   n p  next / previous image of the folder   s   slideshow
;;   f    fit: width, height, page, original    r l rotate right / left
;;   h v  flip horizontally / vertically        + - 0  zoom in / out / original
;;   i    metadata (size, EXIF)                 b   dark background
;;   c m d  copy / move / delete the file       e   edit in the photo editor
;;
;; The folder order is the one of dired (natural, case-insensitive; hidden
;; files left out).  Rotating and flipping rewrite the file through
;; `office-reader-photo-process-image' (lossless) when that is defined; without
;; it they only transform the display.  Switch it on for every image with
;; `office-reader-image-auto'.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'image-mode)
(require 'exif)
(require 'face-remap)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-preview)
(require 'office-reader-dired-nav)

(declare-function office-reader-photo-process-image "office-reader-photo")
(defvar image-transform-resize)

(defgroup office-reader-image nil
  "Enhancements of `image-mode'."
  :group 'office-reader)

(defcustom office-reader-image-auto nil
  "Non-nil turns `office-reader-image-mode' on in every `image-mode' buffer."
  :type 'boolean
  :set (lambda (symbol value)
         (set-default symbol value)
         (if value
             (add-hook 'image-mode-hook #'office-reader-image-mode)
           (remove-hook 'image-mode-hook #'office-reader-image-mode))))

(defcustom office-reader-image-slideshow-interval 3
  "Seconds between the images of a slideshow."
  :type 'number)

(defcustom office-reader-image-dark-background "#101010"
  "Background colour of the dark-background toggle."
  :type 'string)

(defcustom office-reader-image-photo-ops
  '((rotate-right . ((:op "rotate" :degrees 90)))
    (rotate-left . ((:op "rotate" :degrees 270)))
    (flip-horizontal . ((:op "flip" :axis "horizontal")))
    (flip-vertical . ((:op "flip" :axis "vertical"))))
  "Operations `office-reader-photo-process-image' is given for each command."
  :type '(alist :key-type symbol :value-type sexp))

(defcustom office-reader-image-photo-editors
  '(office-reader-photo-edit-file office-reader-photo-open office-reader-photo-edit)
  "Commands tried, first defined first, by `office-reader-image-edit'."
  :type '(repeat function))

(defconst office-reader-image-fit-modes '(width height page original)
  "Fit modes `office-reader-image-fit' cycles through.")

(defvar-local office-reader-image-source nil
  "The file a buffer shows without visiting it, such as image-dired's display buffer.
Every file command of `office-reader-image-mode' acts on it when set.")
(put 'office-reader-image-source 'permanent-local t)

(defvar-local office-reader-image-step-function nil
  "Function that shows the image DELTA places on, when the buffer is not walked by folder.
It takes DELTA and is called by `office-reader-image-next' and
`office-reader-image-previous' instead of visiting the folder's neighbour.")
(put 'office-reader-image-step-function 'permanent-local t)

(defvar-local office-reader-image-gesture-step-function nil
  "Function the swipes and tap zones of the buffer call with DELTA, when set.
It replaces `office-reader-image-next' and `office-reader-image-previous' there.")

(defvar-local office-reader-image--fit nil "Fit mode last chosen in this buffer.")
(defvar-local office-reader-image--dark-cookie nil "Face remapping of the dark background.")
(defvar office-reader-image--slideshow-timer nil "Timer of the running slideshow.")

;;;; Folder

(defun office-reader-image-file-p (file)
  "Non-nil when FILE is a plain image (not one of `office-reader-formats')."
  (office-reader-preview-image-file-p file))

(defun office-reader-image--file ()
  "The file this buffer shows: `office-reader-image-source' or the file it visits."
  (or office-reader-image-source buffer-file-name))

(defun office-reader-image-files (&optional file)
  "Images of FILE's folder (the buffer's file by default), in dired's order."
  (let ((file (or file (office-reader-image--file) (user-error "Buffer is not visiting a file"))))
    (office-reader-dired-nav-files (file-name-directory file) #'office-reader-image-file-p)))

(defun office-reader-image--visit (target)
  "Show the image TARGET in place of the current buffer, with this mode on."
  (let ((old (current-buffer)))
    (find-file target)
    (unless (or (eq old (current-buffer)) (buffer-modified-p old))
      (kill-buffer old))
    (unless office-reader-image-mode (office-reader-image-mode 1))
    (current-buffer)))

(defun office-reader-image--step (delta)
  "Show the image DELTA places on in the folder, or as the step function says."
  (if office-reader-image-step-function
      (funcall office-reader-image-step-function delta)
    (let ((target (office-reader-dired-nav-neighbour (office-reader-image--file) delta
                                                     #'office-reader-image-file-p)))
      (unless target
        (user-error (if (> delta 0) "No next image in this folder" "No previous image in this folder")))
      (office-reader-image--visit target))))

(defun office-reader-image-next (&optional n)
  "Show the image N (default 1) places on in the folder."
  (interactive "p")
  (office-reader-image--step (or n 1)))

(defun office-reader-image-previous (&optional n)
  "Show the image N (default 1) places back in the folder."
  (interactive "p")
  (office-reader-image--step (- (or n 1))))

;;;; Slideshow

(defun office-reader-image-slideshow-stop ()
  "Stop the slideshow."
  (interactive)
  (when (timerp office-reader-image--slideshow-timer)
    (cancel-timer office-reader-image--slideshow-timer))
  (setq office-reader-image--slideshow-timer nil))

(defun office-reader-image--slideshow-tick (buffer)
  "Advance the slideshow from BUFFER; stop when it is gone."
  (if (not (buffer-live-p buffer))
      (office-reader-image-slideshow-stop)
    (with-current-buffer (if (eq (window-buffer) buffer) buffer (current-buffer))
      (let ((office-reader-dired-nav-wrap t))
        (if (and (office-reader-image--file) (derived-mode-p 'image-mode))
            (office-reader-image-next)
          (office-reader-image-slideshow-stop))))))

(defun office-reader-image-slideshow-toggle ()
  "Start or stop a slideshow of the folder's images."
  (interactive)
  (if office-reader-image--slideshow-timer
      (progn (office-reader-image-slideshow-stop) (message "Slideshow stopped"))
    (setq office-reader-image--slideshow-timer
          (run-with-timer office-reader-image-slideshow-interval office-reader-image-slideshow-interval
                          #'office-reader-image--slideshow-tick (current-buffer)))
    (message "Slideshow every %s s" office-reader-image-slideshow-interval)))

;;;; Fit, zoom, dark

(defun office-reader-image--resize (resize)
  "Make `image-mode' size the image by RESIZE.
RESIZE is `fit-width', `fit-height' or `fit-window'."
  (setq image-transform-resize resize)
  (image-toggle-display-image))

(defun office-reader-image-fit (&optional mode)
  "Fit the image to the window: MODE is `width', `height', `page' or `original'.
Interactively cycle through the modes."
  (interactive)
  (let ((mode (or mode
                  (nth (mod (1+ (or (cl-position office-reader-image--fit office-reader-image-fit-modes) -1))
                            (length office-reader-image-fit-modes))
                       office-reader-image-fit-modes))))
    (pcase mode
      ('width (office-reader-image--resize 'fit-width))
      ('height (office-reader-image--resize 'fit-height))
      ('page (office-reader-image--resize 'fit-window))
      ('original (image-transform-reset-to-original))
      (_ (user-error "Unknown fit mode %S" mode)))
    (setq office-reader-image--fit mode)
    (message "Fit: %s" mode)))

(defun office-reader-image-zoom-in ()
  "Enlarge the image by `office-reader-enlarge-factor'."
  (interactive)
  (image-increase-size office-reader-enlarge-factor))

(defun office-reader-image-zoom-out ()
  "Shrink the image by `office-reader-shrink-factor'."
  (interactive)
  (image-increase-size office-reader-shrink-factor))

(defun office-reader-image-zoom-reset ()
  "Show the image at its original size."
  (interactive)
  (office-reader-image-fit 'original))

(defun office-reader-image-dark-toggle ()
  "Toggle a dark background behind the image."
  (interactive)
  (if office-reader-image--dark-cookie
      (progn (face-remap-remove-relative office-reader-image--dark-cookie)
             (setq office-reader-image--dark-cookie nil))
    (setq office-reader-image--dark-cookie
          (face-remap-add-relative 'default :background office-reader-image-dark-background))))

;;;; Rotate and flip

(defun office-reader-image--lossless (command)
  "Rewrite the file through the photo module for COMMAND; return non-nil when done."
  (when (and (fboundp 'office-reader-photo-process-image) buffer-file-name
             (alist-get command office-reader-image-photo-ops))
    (let* ((file buffer-file-name)
           (ext (downcase (or (file-name-extension file) "")))
           (bytes (with-temp-buffer
                    (set-buffer-multibyte nil)
                    (insert-file-contents-literally file)
                    (buffer-string)))
           (result (office-reader-photo-process-image
                    bytes ext (alist-get command office-reader-image-photo-ops))))
      (let ((coding-system-for-write 'binary))
        (with-temp-file file
          (set-buffer-multibyte nil)
          (insert result)))
      (revert-buffer t t t)
      (office-reader-dired-refresh-directory (file-name-directory file))
      t)))

(defun office-reader-image--transform (command display)
  "Do COMMAND losslessly on the file when possible.
Otherwise call DISPLAY, which transforms the view."
  (unless (and (not (buffer-modified-p)) (office-reader-image--lossless command))
    (funcall display)))

(defun office-reader-image-rotate-right ()
  "Rotate the image 90 degrees clockwise."
  (interactive)
  (office-reader-image--transform 'rotate-right (lambda () (image-rotate 90))))

(defun office-reader-image-rotate-left ()
  "Rotate the image 90 degrees counter-clockwise."
  (interactive)
  (office-reader-image--transform 'rotate-left (lambda () (image-rotate -90))))

(defun office-reader-image-flip-horizontally ()
  "Mirror the image left to right."
  (interactive)
  (office-reader-image--transform 'flip-horizontal #'image-flip-horizontally))

(defun office-reader-image-flip-vertically ()
  "Mirror the image top to bottom."
  (interactive)
  (office-reader-image--transform 'flip-vertical #'image-flip-vertically))

;;;; Metadata

(defun office-reader-image-metadata (&optional file)
  "Alist of facts about the image FILE: name, size, modified, and EXIF fields."
  (let* ((file (or file (office-reader-image--file) (user-error "Buffer is not visiting a file")))
         (attributes (file-attributes file))
         (result `((name . ,(file-name-nondirectory file))
                   (size . ,(file-attribute-size attributes))
                   (modified . ,(format-time-string "%F %T" (file-attribute-modification-time attributes))))))
    (when (office-reader-preview-format-of file)
      (let ((info (office-reader-preview-info-alist file)))
        (dolist (key '(pages title author))
          (when-let* ((value (alist-get key info)))
            (setq result (append result (list (cons key value))))))))
    (when-let* ((data (ignore-errors (exif-parse-file file))))
      (dolist (field '(make model date-time exposure-time f-number iso-speed-ratings focal-length
                            pixel-x-dimension pixel-y-dimension orientation))
        (when-let* ((value (ignore-errors (exif-field field data))))
          (setq result (append result (list (cons field value)))))))
    result))

(defun office-reader-image-info ()
  "Show the metadata of the image."
  (interactive)
  (let ((info (office-reader-image-metadata)))
    (message "%s" (mapconcat (lambda (cell) (format "%s: %s" (car cell) (cdr cell))) info "  "))
    info))

;;;; File commands

(defun office-reader-image--target (to)
  "Full name of TO: a folder keeps the current file name."
  (let ((to (expand-file-name to)))
    (if (file-directory-p to)
        (expand-file-name (file-name-nondirectory (office-reader-image--file)) to)
      to)))

(defun office-reader-image-copy (to)
  "Copy the image file to TO (a file or a folder)."
  (interactive "GCopy image to: ")
  (let ((target (office-reader-image--target to)))
    (copy-file (office-reader-image--file) target 1)
    (office-reader-dired-refresh-directory (file-name-directory target))
    target))

(defun office-reader-image--neighbour (file)
  "The image after FILE in its folder, else the one before it, else nil."
  (or (office-reader-dired-nav-neighbour file 1 #'office-reader-image-file-p)
      (office-reader-dired-nav-neighbour file -1 #'office-reader-image-file-p)))

(defun office-reader-image--leave (neighbour)
  "Move off the buffer of a removed file: show NEIGHBOUR, or kill the buffer.
A buffer with a step function shows the next image through it and stays."
  (cond (office-reader-image-step-function
         (condition-case err
             (funcall office-reader-image-step-function 1)
           (error (message "%s" (error-message-string err)))))
        (neighbour (office-reader-image--visit neighbour))
        (t (kill-buffer (current-buffer)))))

(defun office-reader-image-move (to)
  "Move the image file to TO (a file or a folder) and show the next image."
  (interactive "GMove image to: ")
  (let* ((file (office-reader-image--file))
         (target (office-reader-image--target to))
         (neighbour (office-reader-image--neighbour file)))
    (rename-file file target 1)
    (office-reader-dired-refresh-directory (file-name-directory file))
    (office-reader-dired-refresh-directory (file-name-directory target))
    (office-reader-image--leave neighbour)
    target))

(defun office-reader-image-delete (&optional force)
  "Delete the image file, after asking unless FORCE, and show the next image."
  (interactive)
  (let* ((file (office-reader-image--file))
         (neighbour (office-reader-image--neighbour file)))
    (when (or force (y-or-n-p (format "Delete %s? " (file-name-nondirectory file))))
      (delete-file file delete-by-moving-to-trash)
      (office-reader-dired-refresh-directory (file-name-directory file))
      (office-reader-image--leave neighbour)
      file)))

(defun office-reader-image-edit ()
  "Edit the image in the photo editor, when office-reader-photo is installed."
  (interactive)
  (require 'office-reader-photo nil t)
  (let ((editor (cl-find-if #'fboundp office-reader-image-photo-editors)))
    (unless editor (user-error "The photo editor (office-reader-photo) is not installed"))
    (funcall editor (office-reader-image--file))))

;;;; Mode

(defvar-keymap office-reader-image-command-map
  :doc "Commands of `office-reader-image-mode' under its prefix."
  :prefix 'office-reader-image-prefix
  "n" #'office-reader-image-next
  "p" #'office-reader-image-previous
  "s" #'office-reader-image-slideshow-toggle
  "f" #'office-reader-image-fit
  "r" #'office-reader-image-rotate-right
  "l" #'office-reader-image-rotate-left
  "h" #'office-reader-image-flip-horizontally
  "v" #'office-reader-image-flip-vertically
  "+" #'office-reader-image-zoom-in
  "-" #'office-reader-image-zoom-out
  "0" #'office-reader-image-zoom-reset
  "i" #'office-reader-image-info
  "c" #'office-reader-image-copy
  "m" #'office-reader-image-move
  "d" #'office-reader-image-delete
  "e" #'office-reader-image-edit
  "b" #'office-reader-image-dark-toggle)

(defvar-keymap office-reader-image-mode-map
  :doc "Keymap of `office-reader-image-mode'."
  "C-c C-i" 'office-reader-image-prefix)

(defvar office-reader-image-gesture-map
  (let ((map (make-sparse-keymap)))
    (office-reader-gesture-install-map map)
    map)
  "Gesture bindings of `office-reader-image-mode', kept apart from its key map.")

;;;###autoload
(define-minor-mode office-reader-image-mode
  "Folder navigation, fit, rotate and file commands for an image buffer.
\\{office-reader-image-mode-map}"
  :lighter " Img+"
  :keymap office-reader-image-mode-map
  (when (and office-reader-image-mode (not (office-reader-image--file)))
    (setq office-reader-image-mode nil)
    (user-error "`office-reader-image-mode' needs an image file")))

(add-to-list 'minor-mode-map-alist (cons 'office-reader-image-mode office-reader-image-gesture-map))

(provide 'office-reader-image)
;;; office-reader-image.el ends here
