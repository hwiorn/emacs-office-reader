;;; office-reader-vector-panes.el --- Layers and properties panes of vector drawings -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Two side panes of a vector drawing buffer, both read from the engine's
;; `document.inspect' and `document.node':
;;
;;   `office-reader-vector-layers'      the layer and object tree; RET selects
;;                                      an object, v shows or hides it, l
;;                                      locks or unlocks it
;;   `office-reader-vector-properties'  the selected object's properties
;;
;; Both follow the drawing: after an edit `office-reader-vector-panes-refresh'
;; draws them again.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'office-reader-core)

(declare-function office-reader-vector--inspect "office-reader-vector")
(declare-function office-reader-vector--exec "office-reader-vector")
(declare-function office-reader-vector--sync "office-reader-vector")

(defvar-local office-reader-vector-panes--source nil
  "The drawing buffer a pane shows.")

(defun office-reader-vector-panes--rows (nodes depth)
  "Tabulated rows of NODES, children indented by DEPTH."
  (cl-loop for node in nodes
           for id = (plist-get node :id)
           collect (list id (vector (concat (make-string (* 2 depth) ?\s)
                                            (or (plist-get node :name) (format "%s" (plist-get node :kind))))
                                    (format "%s" (or (plist-get node :kind) "Layer"))
                                    (if (eq (plist-get node :visible) :false) "hidden" "shown")
                                    (if (eq (plist-get node :locked) t) "locked" "")))
           append (office-reader-vector-panes--rows (plist-get node :children) (1+ depth))))

(define-derived-mode office-reader-vector-layers-mode tabulated-list-mode "Vector-Layers"
  "Layers and objects of a vector drawing.
\\[office-reader-vector-layers-select] selects the object, \\[office-reader-vector-layers-toggle-visible]
shows or hides it, \\[office-reader-vector-layers-toggle-locked] locks or unlocks it."
  (setq tabulated-list-format [("Name" 34 nil) ("Kind" 12 nil) ("Visible" 8 nil) ("Locked" 8 nil)]
        tabulated-list-padding 1)
  (tabulated-list-init-header))

(defun office-reader-vector-layers--draw ()
  "Fill the layers pane from its drawing."
  (when (buffer-live-p office-reader-vector-panes--source)
    (let ((layers (with-current-buffer office-reader-vector-panes--source
                    (plist-get (office-reader-vector--inspect 8) :layers))))
      (setq tabulated-list-entries (office-reader-vector-panes--rows layers 0))
      (tabulated-list-print t))))

(defun office-reader-vector-layers--run (command &rest params)
  "Run engine COMMAND with PARAMS in the drawing and draw the panes again."
  (let ((source office-reader-vector-panes--source))
    (unless (buffer-live-p source) (user-error "The drawing buffer is gone"))
    (with-current-buffer source
      (office-reader--require-editing)
      (office-reader-vector--exec command params)
      (office-reader-vector--sync))))

(defun office-reader-vector-layers-select ()
  "Select the object on this line."
  (interactive)
  (let ((id (or (tabulated-list-get-id) (user-error "No object on this line"))))
    (let ((source office-reader-vector-panes--source))
      (with-current-buffer source
        (office-reader-vector--exec "select.set" (list :ids (vector id)))
        (office-reader-vector--sync)))))

(defun office-reader-vector-layers-toggle-visible ()
  "Show or hide the object on this line."
  (interactive)
  (let* ((id (or (tabulated-list-get-id) (user-error "No object on this line")))
         (hidden (equal (aref (tabulated-list-get-entry) 2) "hidden")))
    (office-reader-vector-layers--run "object.setProps" :ids (vector id) :visible (if hidden t :false))))

(defun office-reader-vector-layers-toggle-locked ()
  "Lock or unlock the object on this line."
  (interactive)
  (let* ((id (or (tabulated-list-get-id) (user-error "No object on this line")))
         (locked (equal (aref (tabulated-list-get-entry) 3) "locked")))
    (office-reader-vector-layers--run "object.setProps" :ids (vector id) :locked (if locked :false t))))

(define-key office-reader-vector-layers-mode-map (kbd "RET") #'office-reader-vector-layers-select)
(define-key office-reader-vector-layers-mode-map (kbd "v") #'office-reader-vector-layers-toggle-visible)
(define-key office-reader-vector-layers-mode-map (kbd "l") #'office-reader-vector-layers-toggle-locked)

;;;###autoload
(defun office-reader-vector-layers ()
  "Show the layers and objects of this drawing in a side window."
  (interactive)
  (office-reader--require-doc)
  (let ((source (current-buffer))
        (buffer (get-buffer-create (format "*Vector Layers: %s*" (buffer-name)))))
    (with-current-buffer buffer
      (office-reader-vector-layers-mode)
      (setq office-reader-vector-panes--source source)
      (office-reader-vector-layers--draw))
    (display-buffer-in-side-window buffer '((side . right) (window-width . 44)))))

(define-derived-mode office-reader-vector-properties-mode special-mode "Vector-Properties"
  "Properties of the selected object of a vector drawing.")

(defun office-reader-vector-properties--text (source)
  "Description of SOURCE's selected objects."
  (with-current-buffer source
    (let* ((inspected (office-reader-vector--inspect 0))
           (ids (plist-get inspected :selection))
           (bounds (plist-get inspected :selectionBounds)))
      (if (null ids)
          "Nothing is selected.\n"
        (concat
         (format "%d object%s selected\n" (length ids) (if (cdr ids) "s" ""))
         (when bounds
           (format "Position  %.1f, %.1f pt\nSize      %.1f x %.1f pt\n"
                   (plist-get bounds :x) (plist-get bounds :y)
                   (plist-get bounds :width) (plist-get bounds :height)))
         (mapconcat
          (lambda (id)
            (let ((node (office-reader-vector--exec "document.node" (list :id id :summary t))))
              (format "\n#%s %s\n  Kind     %s\n  Fill     %s\n  Stroke   %s (%s pt)\n  Visible  %s  Locked %s\n"
                      id (or (plist-get node :name) "") (plist-get node :kind)
                      (or (plist-get node :fill) "None") (or (plist-get node :stroke) "None")
                      (or (plist-get node :strokeWidth) 0)
                      (if (eq (plist-get node :visible) :false) "no" "yes")
                      (if (eq (plist-get node :locked) t) "yes" "no"))))
          (seq-take ids 20) ""))))))

(defun office-reader-vector-properties--draw ()
  "Fill the properties pane."
  (when (buffer-live-p office-reader-vector-panes--source)
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (office-reader-vector-properties--text office-reader-vector-panes--source))
      (goto-char (point-min)))))

;;;###autoload
(defun office-reader-vector-properties ()
  "Show the properties of the selected objects in a side window."
  (interactive)
  (office-reader--require-doc)
  (let ((source (current-buffer))
        (buffer (get-buffer-create (format "*Vector Properties: %s*" (buffer-name)))))
    (with-current-buffer buffer
      (office-reader-vector-properties-mode)
      (setq office-reader-vector-panes--source source)
      (office-reader-vector-properties--draw))
    (display-buffer-in-side-window buffer '((side . right) (window-width . 44) (slot . 1)))))

(defun office-reader-vector-panes-refresh ()
  "Draw the panes of the current drawing again."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and office-reader-vector-panes--source
                 (buffer-live-p office-reader-vector-panes--source))
        (cond ((derived-mode-p 'office-reader-vector-layers-mode) (office-reader-vector-layers--draw))
              ((derived-mode-p 'office-reader-vector-properties-mode) (office-reader-vector-properties--draw)))))))

(provide 'office-reader-vector-panes)
;;; office-reader-vector-panes.el ends here
