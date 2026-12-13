;;; office-reader-photo-process.el --- Headless image processing through the photo engine  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-photo-process-image' applies a list of operations to image
;; bytes with the photocraft engine and returns the result in the same format.
;; It needs no buffer and no window: the comic viewer calls it to correct a page
;; before showing it.  The module loads on the first call.
;;
;;   (office-reader-photo-process-image
;;    bytes "jpg"
;;    '((:op "rotate" :degrees 90)
;;      (:op "crop" :x 10 :y 20 :width 800 :height 1200)
;;      (:op "auto-levels")
;;      (:op "sharpen" :amount 80 :radius 1.0)))
;;
;; Operations run in order.  Each is a plist whose `:op' is one of:
;;
;;   "rotate"               :degrees (a number; quarter turns are lossless)
;;   "flip"                 :axis "horizontal" or "vertical"
;;   "crop"                 :x :y :width :height (pixels)
;;   "levels"               :inBlack 0-253 :gamma 0.01-9.99 :inWhite 2-255
;;                          :outBlack :outWhite (all optional)
;;   "curves"               :points ((IN OUT) ...) with values 0-255, 2-19 points
;;   "brightness-contrast"  :brightness -150..150 :contrast -50..100
;;   "sharpen"              :amount 1-500 :radius 0.1-1000 :threshold 0-255
;;   "auto-levels"          no parameters (the engine's Auto Tone)
;;
;; A bad operation signals a `user-error' naming it; nothing is returned
;; partially.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'office-reader)

(declare-function office-reader-photo-dyn-process-image "office-reader-photo-dyn")

(defconst office-reader-photo-process-operations
  '("rotate" "flip" "crop" "levels" "curves" "brightness-contrast" "sharpen" "auto-levels")
  "The operations `office-reader-photo-process-image' knows.")

(defun office-reader-photo-process--ops-json (ops)
  "The operations OPS (a list of plists) as the JSON text the engine reads."
  (json-serialize
   (vconcat
    (mapcar
     (lambda (op)
       (let ((name (plist-get op :op)))
         (unless (member name office-reader-photo-process-operations)
           (user-error "office-reader-photo: unknown operation %S (known: %s)" name
                       (string-join office-reader-photo-process-operations ", ")))
         (cl-loop for (key value) on op by #'cddr
                  append (list key (if (and (listp value) (consp value) (not (keywordp (car value))))
                                       (vconcat (mapcar (lambda (p) (if (listp p) (vconcat p) p)) value))
                                     value)))))
     ops))))

(defun office-reader-photo-process-image (bytes ext ops)
  "Apply the operations OPS to the image BYTES (a unibyte string) of file type EXT.
EXT is the extension (\"png\", \"jpg\", \"webp\", ...); the result is encoded in the
same format.  See the file commentary for the operations."
  (unless (stringp bytes) (signal 'wrong-type-argument (list 'stringp bytes)))
  (when (multibyte-string-p bytes)
    (user-error "office-reader-photo: image bytes must be a unibyte string"))
  (let ((json (office-reader-photo-process--ops-json ops)))
    (office-reader-require-module 'photo)
    (condition-case err
        (office-reader-photo-dyn-process-image bytes (string-remove-prefix "." ext) json)
      (rust-error (user-error "office-reader-photo: %s" (error-message-string err))))))

(provide 'office-reader-photo-process)
;;; office-reader-photo-process.el ends here
