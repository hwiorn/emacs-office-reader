;;; office-reader-gesture-formats.el --- What gestures do in each viewer  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Methods of the generic functions of office-reader-gesture.el for the
;; formats whose page turns, zoom or scrolling differ from the paged image
;; viewers of the core (HWP, PDF, Word): comic books, EPUB, slides (and slide
;; shows), spreadsheets and plain images.  Everything is written against the
;; format's own commands, so a gesture is always a command the user can also
;; run from the keyboard.

;;; Code:

(require 'cl-lib)
(require 'office-reader-gesture)

(defvar office-reader-comic--fit)
(defvar office-reader-comic--layout)
(defvar office-reader-deck--zoom)
(defvar office-reader-grid--zoom)
(defvar office-reader-image--fit)
(defvar office-reader-photo--fit)
(defvar office-reader-photo--view)
(defvar office-reader-photo--rotation)
(defvar office-reader-vector--zoom)
(defvar office-reader-vector--view)

(declare-function office-reader-comic--turn "office-reader-comic")
(declare-function office-reader-comic-rtl-p "office-reader-comic")
(declare-function office-reader-comic--set-fit "office-reader-comic")
(declare-function office-reader-comic--scroll-pixels "office-reader-comic-reading")
(declare-function office-reader-epub-next-page "office-reader-epub")
(declare-function office-reader-epub-previous-page "office-reader-epub")
(declare-function office-reader-epub--metadata-values "office-reader-epub-location")
(declare-function office-reader-epub--remember-settings "office-reader-epub")
(declare-function office-reader-deck-next-slide "office-reader-deck")
(declare-function office-reader-deck-prev-slide "office-reader-deck")
(declare-function office-reader-deck-show-next "office-reader-deck")
(declare-function office-reader-deck-show-prev "office-reader-deck")
(declare-function office-reader-deck--set-zoom "office-reader-deck")
(declare-function office-reader-grid--zoom-by "office-reader-grid")
(declare-function office-reader-grid-scroll "office-reader-grid")
(declare-function office-reader-image-next "office-reader-image")
(declare-function office-reader-image-previous "office-reader-image")
(declare-function office-reader-image-fit "office-reader-image")
(declare-function image-increase-size "image-mode")
(declare-function office-reader-photo--current-zoom "office-reader-photo")
(declare-function office-reader-photo--set-zoom "office-reader-photo")
(declare-function office-reader-photo--pan "office-reader-photo")
(declare-function office-reader-photo-fit-window "office-reader-photo")
(declare-function office-reader-photo-fit-width "office-reader-photo")
(declare-function office-reader-vector--set-zoom "office-reader-vector")
(declare-function office-reader-vector--pan "office-reader-vector")
(declare-function office-reader-vector-zoom-fit "office-reader-vector")
(declare-function office-reader-vector-zoom-actual "office-reader-vector")

;;;; Comic

(cl-defmethod office-reader-gesture-step ((_ (eql comic)) n)
  (office-reader-comic--turn n))

(cl-defmethod office-reader-gesture-rtl-p ((_ (eql comic)))
  (office-reader-comic-rtl-p))

(cl-defmethod office-reader-gesture-zoom ((_ (eql comic)) _window _ratio _state)
  (setq office-reader-comic--fit nil)
  (cl-call-next-method))

(cl-defmethod office-reader-gesture-toggle-fit ((_ (eql comic)))
  (let* ((cycle (or (cl-remove-if-not (lambda (fit) (memq fit '(fit-page fit-width fit-height)))
                                      office-reader-gesture-fit-cycle)
                    '(fit-page fit-width)))
         (at (cl-position office-reader-comic--fit cycle)))
    (office-reader-comic--set-fit (nth (if at (mod (1+ at) (length cycle)) 0) cycle))))

(cl-defmethod office-reader-gesture-scroll ((_ (eql comic)) window dx dy)
  (if (eq office-reader-comic--layout 'scroll)
      (with-selected-window window
        (cons (office-reader-gesture--hscroll (- dx))
              (office-reader-comic--scroll-pixels (- dy))))
    (cl-call-next-method)))

;;;; EPUB

(defconst office-reader-gesture--rtl-languages '("ar" "he" "fa" "ur" "yi" "ps" "sd" "ug" "dv")
  "Primary language subtags of the languages written right to left.")

(cl-defmethod office-reader-gesture-step ((_ (eql epub)) n)
  (dotimes (_ (abs n))
    (if (> n 0) (office-reader-epub-next-page) (office-reader-epub-previous-page))))

(cl-defmethod office-reader-gesture-rtl-p ((_ (eql epub)))
  (when-let* ((language (car (office-reader-epub--metadata-values "language"))))
    (and (member (downcase (car (split-string language "[-_]"))) office-reader-gesture--rtl-languages) t)))

(cl-defmethod office-reader-gesture-text-view-p ((_ (eql epub)))
  t)

(cl-defmethod office-reader-gesture-zoom ((_ (eql epub)) _window _ratio _state)
  (cl-call-next-method)
  (office-reader-epub--remember-settings))

(cl-defmethod office-reader-gesture-toggle-fit ((_ (eql epub)))
  (text-scale-set 0)
  (office-reader-epub--remember-settings))

;;;; Slides

(cl-defmethod office-reader-gesture-step ((_ (eql deck)) n)
  (if (> n 0) (office-reader-deck-next-slide n) (office-reader-deck-prev-slide (- n))))

(cl-defmethod office-reader-gesture-zoom-base ((_ (eql deck)))
  office-reader-deck--zoom)

(cl-defmethod office-reader-gesture-zoom-preview ((_ (eql deck)) _window _ratio _state)
  nil)

(cl-defmethod office-reader-gesture-zoom ((_ (eql deck)) _window ratio state)
  (office-reader-deck--set-zoom (* (plist-get state :base) ratio)))

(cl-defmethod office-reader-gesture-toggle-fit ((_ (eql deck)))
  (office-reader-deck--set-zoom (if (< (abs (- office-reader-deck--zoom 1.0)) 0.01) 2.0 1.0)))

(cl-defmethod office-reader-gesture-scroll ((_ (eql deck)) _window _dx _dy)
  (cons nil nil))

(cl-defmethod office-reader-gesture-text-view-p ((_ (eql deck)))
  nil)

(cl-defmethod office-reader-gesture-step ((_ (eql deck-show)) n)
  (dotimes (_ (abs n))
    (if (> n 0) (office-reader-deck-show-next) (office-reader-deck-show-prev))))

(cl-defmethod office-reader-gesture-scroll ((_ (eql deck-show)) _window _dx _dy)
  (cons nil nil))

(cl-defmethod office-reader-gesture-text-view-p ((_ (eql deck-show)))
  nil)

(cl-defmethod office-reader-gesture-selection-p ((_ (eql deck-show)))
  nil)

(cl-defmethod office-reader-gesture-selection-p ((_ (eql deck)))
  nil)

;;;; Spreadsheet

(defvar-local office-reader-gesture--grid-rest (cons 0.0 0.0)
  "Pixels of two-finger motion not yet worth a whole row or column of the grid.")

(cl-defmethod office-reader-gesture-zoom-base ((_ (eql grid)))
  office-reader-grid--zoom)

(cl-defmethod office-reader-gesture-zoom-preview ((_ (eql grid)) _window _ratio _state)
  nil)

(cl-defmethod office-reader-gesture-zoom ((_ (eql grid)) _window ratio state)
  (let ((target (max 0.3 (min 4.0 (* (plist-get state :base) ratio)))))
    (office-reader-grid--zoom-by (/ target office-reader-grid--zoom))))

(cl-defmethod office-reader-gesture-scroll ((_ (eql grid)) window dx dy)
  (let* ((row (float (window-default-line-height window)))
         (column (* 6.0 (frame-char-width)))
         (cols (+ (car office-reader-gesture--grid-rest) (/ (- dx) column)))
         (rows (+ (cdr office-reader-gesture--grid-rest) (/ (- dy) row))))
    (setq office-reader-gesture--grid-rest (cons (- cols (truncate cols)) (- rows (truncate rows))))
    (unless (and (zerop (truncate rows)) (zerop (truncate cols)))
      (office-reader-grid-scroll (truncate rows) (truncate cols)))
    (cons t t)))

(cl-defmethod office-reader-gesture-text-view-p ((_ (eql grid)))
  nil)

(cl-defmethod office-reader-gesture-selection-p ((_ (eql grid)))
  nil)

;;;; Photos and drawings: one viewport the engine renders, no pages

(cl-defmethod office-reader-gesture-zoom-base ((_ (eql photo)))
  (office-reader-photo--current-zoom))

(cl-defmethod office-reader-gesture-zoom-preview ((_ (eql photo)) _window _ratio _state)
  nil)

(cl-defmethod office-reader-gesture-zoom ((_ (eql photo)) _window ratio state)
  (let ((view office-reader-photo--view))
    (office-reader-photo--set-zoom
     (* (plist-get state :base) ratio)
     (and view (zerop office-reader-photo--rotation) (plist-get view :zoom)
          (cons (+ (plist-get view :x0) (/ (plist-get state :cx) (plist-get view :zoom)))
                (+ (plist-get view :y0) (/ (plist-get state :cy) (plist-get view :zoom))))))))

(cl-defmethod office-reader-gesture-toggle-fit ((_ (eql photo)))
  (if (eq office-reader-photo--fit 'window)
      (office-reader-photo-fit-width)
    (office-reader-photo-fit-window)))

(cl-defmethod office-reader-gesture-scroll ((_ (eql photo)) _window dx dy)
  (office-reader-photo--pan (- dx) (- dy))
  (cons t t))

(cl-defmethod office-reader-gesture-text-view-p ((_ (eql photo)))
  nil)

(cl-defmethod office-reader-gesture-selection-p ((_ (eql photo)))
  nil)

(cl-defmethod office-reader-gesture-zoom-base ((_ (eql vector)))
  (or office-reader-vector--zoom (car office-reader-vector--view) 1.0))

(cl-defmethod office-reader-gesture-zoom-preview ((_ (eql vector)) _window _ratio _state)
  nil)

(cl-defmethod office-reader-gesture-zoom ((_ (eql vector)) _window ratio state)
  (office-reader-vector--set-zoom (* (plist-get state :base) ratio)))

(cl-defmethod office-reader-gesture-toggle-fit ((_ (eql vector)))
  (if office-reader-vector--zoom
      (office-reader-vector-zoom-fit)
    (office-reader-vector-zoom-actual)))

(cl-defmethod office-reader-gesture-scroll ((_ (eql vector)) _window dx dy)
  (office-reader-vector--pan (- dx) (- dy))
  (cons t t))

(cl-defmethod office-reader-gesture-text-view-p ((_ (eql vector)))
  nil)

(cl-defmethod office-reader-gesture-selection-p ((_ (eql vector)))
  nil)

;;;; Plain images

(defvar office-reader-image-gesture-step-function)

(cl-defmethod office-reader-gesture-step ((_ (eql image)) n)
  (cond (office-reader-image-gesture-step-function (funcall office-reader-image-gesture-step-function n))
        ((> n 0) (office-reader-image-next n))
        (t (office-reader-image-previous (- n)))))

(cl-defmethod office-reader-gesture-text-view-p ((_ (eql image)))
  nil)

(cl-defmethod office-reader-gesture-selection-p ((_ (eql image)))
  nil)

(cl-defmethod office-reader-gesture-zoom-base ((_ (eql image)))
  1.0)

(cl-defmethod office-reader-gesture-zoom-preview ((_ (eql image)) _window _ratio _state)
  nil)

(cl-defmethod office-reader-gesture-zoom ((_ (eql image)) window ratio _state)
  (with-selected-window window
    (image-increase-size ratio)))

(cl-defmethod office-reader-gesture-toggle-fit ((_ (eql image)))
  (office-reader-image-fit (if (eq office-reader-image--fit 'page) 'width 'page)))

(provide 'office-reader-gesture-formats)
;;; office-reader-gesture-formats.el ends here
