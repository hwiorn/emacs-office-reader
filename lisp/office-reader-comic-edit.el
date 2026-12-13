;;; office-reader-comic-edit.el --- Comic page and metadata editing  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Edit mode of `office-reader-comic-mode': reorder, delete, insert and
;; replace pages, choose the cover, edit ComicInfo metadata, flag manga and
;; double pages, rotate or crop a page's pixels.  Every edit is an undo step
;; of the module; the buffer is modified until the comic is saved.  CBZ, CBT
;; and CB7 save in place; CBR and CBA are read-only archives, so the edited
;; comic is written with Save As to a .cbz, .cb7 or .cbt copy.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-comic)

(declare-function office-reader-comic-dyn-page-size "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-delete-page "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-move-page "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-insert-pages "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-replace-page "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-set-cover "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-set-fields "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-set-manga "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-set-double-page "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-transform-page "office-reader-comic-dyn")
(declare-function office-reader-dialog-open "office-reader-dialog")

(defun office-reader-comic--apply-result (&optional _result)
  "Show the comic after an edit, undo or redo: new views, info and modified flag."
  (office-reader-comic--refresh-info)
  (setq office-reader-comic--strip-key nil)
  (office-reader-comic--rebuild)
  (set-buffer-modified-p (office-reader-backend-modified-p office-reader-format office-reader--doc))
  (office-reader-comic--show)
  (office-reader--schedule-status)
  nil)

(defmacro office-reader-comic--editing (&rest body)
  "Run the module edit BODY and show the result; module errors are user errors."
  (declare (indent 0))
  `(progn
     (office-reader--require-editing)
     (condition-case err
         (progn ,@body)
       (rust-error (user-error "%s" (cadr err))))
     (setq office-reader-comic--redo-depth 0)
     (office-reader-comic--apply-result)))

(defun office-reader-comic--current-page ()
  "0-based number of the page being edited: the first page of the view."
  (1- (office-reader-comic-current-page-number)))

(defun office-reader-comic-move-page (from to)
  "Move page FROM (0-based) so that it becomes page TO, and show it there."
  (office-reader-comic--editing
    (office-reader-comic-dyn-move-page office-reader--doc from to))
  (office-reader-comic-goto-page (1+ to)))

(defun office-reader-comic-move-page-up ()
  "Move the current page one place earlier."
  (interactive)
  (let ((page (office-reader-comic--current-page)))
    (when (zerop page) (user-error "This is the first page"))
    (office-reader-comic-move-page page (1- page))))

(defun office-reader-comic-move-page-down ()
  "Move the current page one place later."
  (interactive)
  (let ((page (office-reader-comic--current-page)))
    (when (= (1+ page) (office-reader-comic-page-count)) (user-error "This is the last page"))
    (office-reader-comic-move-page page (1+ page))))

(defun office-reader-comic-delete-page (&optional no-confirm)
  "Delete the current page, asking first unless NO-CONFIRM."
  (interactive)
  (let ((page (office-reader-comic--current-page)))
    (when (or no-confirm (y-or-n-p (format "Delete page %d? " (1+ page))))
      (office-reader-comic--editing
        (office-reader-comic-dyn-delete-page office-reader--doc page))
      (message "Deleted page %d" (1+ page)))))

(defun office-reader-comic--read-image-files ()
  "Ask for image files one at a time until a blank answer; return the list."
  (let (files file)
    (while (not (string-empty-p
                 (setq file (read-file-name
                             (format "Insert image (%d chosen; blank to finish): " (length files))
                             nil "" t))))
      (push (expand-file-name file) files))
    (or (nreverse files) (user-error "No image chosen"))))

(defun office-reader-comic-insert-images (files)
  "Insert the image FILES after the current page."
  (interactive (list (office-reader-comic--read-image-files)))
  (let ((at (1+ (office-reader-comic--current-page))) count)
    (office-reader-comic--editing
      (setq count (office-reader-comic-dyn-insert-pages office-reader--doc at files)))
    (office-reader-comic-goto-page (1+ at))
    (message "Inserted %d page%s" count (if (= count 1) "" "s"))))

(defun office-reader-comic-replace-image (file)
  "Replace the current page by the image FILE."
  (interactive (list (read-file-name "Replace page by image: " nil nil t)))
  (let ((page (office-reader-comic--current-page)))
    (office-reader-comic--editing
      (office-reader-comic-dyn-replace-page office-reader--doc page (expand-file-name file)))))

(defun office-reader-comic-set-cover ()
  "Make the current page the cover."
  (interactive)
  (let ((page (office-reader-comic--current-page)))
    (office-reader-comic--editing
      (office-reader-comic-dyn-set-cover office-reader--doc page))
    (message "Page %d is the cover" (1+ page))))

(defun office-reader-comic-toggle-manga-flag ()
  "Flip the comic's own right-to-left (manga) flag in ComicInfo."
  (interactive)
  (let ((rtl (not (office-reader-comic--info-get :manga))))
    (office-reader-comic--editing
      (office-reader-comic-dyn-set-manga office-reader--doc rtl))
    (setq office-reader-comic--manga :auto)
    (office-reader-comic--rebuild)
    (message "ComicInfo manga flag: %s" (if rtl "right to left" "off"))))

(defun office-reader-comic-toggle-double-page-flag ()
  "Flip the DoublePage flag of the current page in ComicInfo."
  (interactive)
  (let* ((page (office-reader-comic--current-page))
         (double (not (plist-get (nth page (office-reader-comic--info-get :pages)) :double))))
    (office-reader-comic--editing
      (office-reader-comic-dyn-set-double-page office-reader--doc page double))
    (message "Page %d %s a double page" (1+ page) (if double "is now" "is no longer"))))

;;;; Metadata

(defconst office-reader-comic--manga-values '("Unknown" "No" "Yes" "YesAndRightToLeft")
  "Values of the ComicInfo Manga field.")

(defun office-reader-comic--metadata-schema ()
  "Form schema of the editable ComicInfo fields."
  (list :fields
        (mapcar (lambda (name)
                  (if (equal name "Manga")
                      (list :name name :type 'enum :choices office-reader-comic--manga-values)
                    (list :name name :type 'string)))
                office-reader-comic--info-fields)))

(defun office-reader-comic--metadata-defaults ()
  "Current ComicInfo values as form defaults."
  (cl-loop for name in office-reader-comic--info-fields
           when (office-reader-comic--field name)
           append (list (intern (concat ":" name)) (office-reader-comic--field name))))

(defun office-reader-comic-set-metadata (params)
  "Write the ComicInfo field values of PARAMS (a plist keyed `:Title' ...).
A field missing from PARAMS is cleared.  Only fields that changed are written."
  (let (changes)
    (dolist (name office-reader-comic--info-fields)
      (let ((new (or (plist-get params (intern (concat ":" name))) ""))
            (old (or (office-reader-comic--field name) "")))
        (unless (equal new old)
          (setq changes (append changes (list (intern (concat ":" name)) new))))))
    (if (null changes)
        (message "ComicInfo unchanged")
      (office-reader-comic--editing
        (office-reader-comic-dyn-set-fields office-reader--doc (json-serialize changes)))
      (message "ComicInfo updated"))))

(defun office-reader-comic-edit-metadata ()
  "Edit the ComicInfo metadata in a form."
  (interactive)
  (office-reader--require-editing)
  (office-reader-dialog-open "Comic metadata" (office-reader-comic--metadata-schema)
                             :defaults (office-reader-comic--metadata-defaults)
                             :on-ok #'office-reader-comic-set-metadata))

;;;; Page pixels

(defun office-reader-comic--transform (rotation &optional crop)
  "Turn the current page ROTATION degrees clockwise, then keep CROP (X Y W H)."
  (let ((page (office-reader-comic--current-page)))
    (office-reader-comic--editing
      (apply #'office-reader-comic-dyn-transform-page office-reader--doc page rotation
             (or crop (list nil nil nil nil))))))

(defun office-reader-comic-rotate-page-cw ()
  "Rotate the pixels of the current page a quarter turn clockwise."
  (interactive)
  (office-reader-comic--transform 90))

(defun office-reader-comic-rotate-page-ccw ()
  "Rotate the pixels of the current page a quarter turn counter-clockwise."
  (interactive)
  (office-reader-comic--transform 270))

(defun office-reader-comic-rotate-page-180 ()
  "Turn the pixels of the current page upside down."
  (interactive)
  (office-reader-comic--transform 180))

(defun office-reader-comic-crop-page (x y width height)
  "Keep the rectangle X Y WIDTH HEIGHT (pixels) of the current page."
  (interactive
   (let ((size (office-reader-comic-dyn-page-size office-reader--doc
                                                  (office-reader-comic--current-page))))
     (list (read-number "Crop from x: " 0) (read-number "Crop from y: " 0)
           (read-number "Width: " (car size)) (read-number "Height: " (cdr size)))))
  (office-reader-comic--transform 0 (mapcar #'round (list x y width height))))

(provide 'office-reader-comic-edit)
;;; office-reader-comic-edit.el ends here
