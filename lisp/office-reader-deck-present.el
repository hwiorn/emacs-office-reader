;;; office-reader-deck-present.el --- Presenter view of a slide show  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The presenter's screen while a slide show runs on the projector: the
;; current slide, the next one, the speaker notes and a timer, in a second
;; frame (a window on terminals).  Its keys are the slide show's: each is
;; forwarded to the show buffer, so SPC, the arrows, b, w and the digits
;; work from either screen.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)

(defvar office-reader-deck--source)
(defvar office-reader-deck--show-index)
(defvar office-reader-deck--show-slides)
(defvar office-reader-deck--show-screen)
(declare-function office-reader-deck-show-keymap "office-reader-deck")
(declare-function office-reader-deck--show-start "office-reader-deck")
(declare-function office-reader-deck--show-require "office-reader-deck")
(declare-function office-reader-deck--doc "office-reader-deck")
(declare-function office-reader-deck--title "office-reader-deck")
(declare-function office-reader-deck-dyn-thumbnail "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-notes "office-reader-deck-dyn")

(defcustom office-reader-deck-presenter-width 640
  "Width in pixels of the current slide in the presenter view."
  :type 'integer)

(defcustom office-reader-deck-presenter-next-width 320
  "Width in pixels of the next slide in the presenter view."
  :type 'integer)

(defcustom office-reader-deck-show-presenter-view nil
  "Non-nil opens the presenter view whenever a slide show starts."
  :type 'boolean)

(defvar-local office-reader-deck--presenter nil
  "In a show buffer: its presenter view buffer, or nil.")
(defvar-local office-reader-deck--presenter-show nil
  "In a presenter view: the show buffer it follows.")
(defvar-local office-reader-deck--presenter-frame nil
  "In a presenter view: the frame it created, or nil.")
(defvar-local office-reader-deck--presenter-started nil
  "In a presenter view: `float-time' the show started.")
(defvar-local office-reader-deck--presenter-timer nil
  "In a presenter view: the timer that updates the clock.")
(defvar-local office-reader-deck--presenter-shown nil
  "In a presenter view: the slide index it last drew, or nil.")

(defun office-reader-deck-presenter-forward ()
  "Run the slide show's command for the key just typed in the show buffer."
  (interactive)
  (let ((show office-reader-deck--presenter-show)
        (keys (this-command-keys-vector)))
    (unless (buffer-live-p show)
      (user-error "The slide show has ended"))
    (with-current-buffer show
      (if-let* ((command (lookup-key (current-local-map) keys)))
          (when (commandp command)
            (call-interactively command))
        (user-error "No slide show key %s" (key-description keys))))))

(defvar office-reader-deck--presenter-map nil "Keymap of presenter views, built on first use.")

(defun office-reader-deck--presenter-keymap ()
  "Keymap of the presenter view: every slide show key, forwarded to the show."
  (or office-reader-deck--presenter-map
      (let ((map (make-sparse-keymap)))
        (map-keymap (lambda (key binding)
                      (when (commandp binding)
                        (define-key map (vector key) #'office-reader-deck-presenter-forward)))
                    (office-reader-deck-show-keymap))
        (setq office-reader-deck--presenter-map map))))

(defvar-local office-reader-deck--presenter-title "" "Name of the presentation.")

(defun office-reader-deck--presenter-clock ()
  "Elapsed show time as H:MM:SS for the presenter's header line."
  (let ((seconds (floor (- (float-time) (or office-reader-deck--presenter-started (float-time))))))
    (format "%d:%02d:%02d" (/ seconds 3600) (% (/ seconds 60) 60) (% seconds 60))))

(defun office-reader-deck--presenter-header ()
  "Header line of the presenter view: title, slide number and elapsed time."
  (format " %s   Slide %d / %d   Elapsed %s"
          office-reader-deck--presenter-title
          (1+ (or office-reader-deck--presenter-shown 0))
          (buffer-local-value 'office-reader--page-count
                              (buffer-local-value 'office-reader-deck--source
                                                  office-reader-deck--presenter-show))
          (office-reader-deck--presenter-clock)))

(define-derived-mode office-reader-deck-presenter-mode special-mode "Presenter"
  "Presenter view of a running slide show: current and next slide, notes and a clock."
  (use-local-map (office-reader-deck--presenter-keymap))
  (setq-local cursor-type nil
              truncate-lines nil
              header-line-format '(:eval (office-reader-deck--presenter-header))))

(defun office-reader-deck--presenter-image (deck index width)
  "Image of slide INDEX of DECK WIDTH pixels wide."
  (with-current-buffer deck
    (create-image (office-reader-deck-dyn-thumbnail office-reader--doc index width 0 nil)
                  'png t :ascent 'center)))

(defun office-reader-deck--presenter-draw (show)
  "Draw the presenter view of SHOW (a show buffer) in the current buffer."
  (let* ((deck (buffer-local-value 'office-reader-deck--source show))
         (index (buffer-local-value 'office-reader-deck--show-index show))
         (slides (buffer-local-value 'office-reader-deck--show-slides show))
         (next (cadr (memq index slides)))
         (inhibit-read-only t))
    (erase-buffer)
    (if (not (office-reader--can-display-images-p))
        (insert (format "Slide %d\n" (1+ index)))
      (insert-image (office-reader-deck--presenter-image deck index office-reader-deck-presenter-width)
                    " ")
      (insert "\n\n"))
    (insert (propertize "Next\n" 'face 'bold))
    (cond ((null next) (insert "End of slide show\n"))
          ((office-reader--can-display-images-p)
           (insert-image (office-reader-deck--presenter-image
                          deck next office-reader-deck-presenter-next-width)
                         " ")
           (insert "\n"))
          (t (insert (format "Slide %d\n" (1+ next)))))
    (insert "\n" (propertize "Notes\n" 'face 'bold)
            (with-current-buffer deck
              (let ((notes (office-reader-deck-dyn-notes office-reader--doc index)))
                (if (string-empty-p notes) "(none)" notes)))
            "\n")
    (setq office-reader-deck--presenter-shown index)
    (goto-char (point-min))))

(defun office-reader-deck-presenter-update ()
  "Redraw the presenter view of the current show when its slide changed."
  (when (and (derived-mode-p 'office-reader-deck-show-mode)
             (buffer-live-p office-reader-deck--presenter))
    (let ((show (current-buffer)))
      (with-current-buffer office-reader-deck--presenter
        (unless (eql office-reader-deck--presenter-shown
                     (buffer-local-value 'office-reader-deck--show-index show))
          (office-reader-deck--presenter-draw show))))))

(defun office-reader-deck--presenter-kill ()
  "Stop the clock and close the frame of the presenter view being killed."
  (when (timerp office-reader-deck--presenter-timer)
    (cancel-timer office-reader-deck--presenter-timer))
  (when (and (frame-live-p office-reader-deck--presenter-frame)
             (cdr (frame-list)))
    (delete-frame office-reader-deck--presenter-frame)))

(defun office-reader-deck--presenter-open (show)
  "Create the presenter view for the show buffer SHOW and display it."
  (let* ((deck (buffer-local-value 'office-reader-deck--source show))
         (buf (get-buffer-create (format "*Presenter: %s*" (buffer-name deck))))
         (frame (and (display-graphic-p)
                     (make-frame '((name . "Presenter View") (width . 90) (height . 45)
                                   (minibuffer . nil) (tool-bar-lines . 0))))))
    (with-current-buffer buf
      (office-reader-deck-presenter-mode)
      (setq office-reader-deck--presenter-show show
            office-reader-deck--presenter-frame frame
            office-reader-deck--presenter-started (float-time)
            office-reader-deck--presenter-title (buffer-name deck)
            office-reader-deck--presenter-shown nil
            office-reader-deck--presenter-timer
            (run-with-timer 1 1 (lambda (b) (when (buffer-live-p b)
                                              (with-current-buffer b (force-mode-line-update))))
                            buf))
      (add-hook 'kill-buffer-hook #'office-reader-deck--presenter-kill nil t)
      (office-reader-deck--presenter-draw show))
    (with-current-buffer show
      (setq office-reader-deck--presenter buf))
    (if frame
        (with-selected-frame frame (switch-to-buffer buf))
      (display-buffer buf '(display-buffer-below-selected (window-height . 0.5))))
    buf))

(defun office-reader-deck-presenter-view ()
  "Open the presenter view of the running slide show, starting one from the current slide."
  (interactive)
  (unless (derived-mode-p 'office-reader-deck-show-mode)
    (office-reader-deck--doc)
    (office-reader-deck--show-start office-reader--current-page))
  (let ((show (current-buffer)))
    (if (buffer-live-p office-reader-deck--presenter)
        (pop-to-buffer office-reader-deck--presenter)
      (office-reader-deck--presenter-open show))
    (select-window (or (get-buffer-window show t) (selected-window)))))

(provide 'office-reader-deck-present)
;;; office-reader-deck-present.el ends here
