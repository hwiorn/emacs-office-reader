;;; office-reader-hwp.el --- HWP/HWPX view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-hwp-mode' shows Hangul (.hwp, .hwpx) documents with the
;; rhwp engine (module `office-reader-hwp-dyn') and edits them on the page.
;; It supersedes emacs-hwp-reader; the old `hwp-reader-*' names remain as
;; obsolete aliases.

;;; Code:

(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)

(declare-function office-reader-hwp-dyn-open "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-page-count "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-page-size "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-render-page "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-page-html "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-document-html "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-text "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-outline "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-search "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-info "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-editable-p "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-state "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-hit-test "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-selection-rects "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-insert-text "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-edit-command "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-execute "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-undo "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-redo "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-undo-history "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-modified-p "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-save "office-reader-hwp-dyn")
(declare-function office-reader-hwp-dyn-backend "office-reader-hwp-dyn")

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql hwp)) file password)
  (office-reader-hwp-dyn-open (expand-file-name file) password))
(cl-defmethod office-reader-backend-page-count ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-page-count doc))
(cl-defmethod office-reader-backend-page-size ((_ (eql hwp)) doc page)
  (office-reader-hwp-dyn-page-size doc page))
(cl-defmethod office-reader-backend-render-page ((_ (eql hwp)) doc page scale rotation invert)
  (office-reader-hwp-dyn-render-page doc page (float scale) rotation invert))
(cl-defmethod office-reader-backend-page-html ((_ (eql hwp)) doc page)
  (office-reader-hwp-dyn-page-html doc page))
(cl-defmethod office-reader-backend-document-html ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-document-html doc))
(cl-defmethod office-reader-backend-text ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-text doc))
(cl-defmethod office-reader-backend-outline ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-outline doc))
(cl-defmethod office-reader-backend-search ((_ (eql hwp)) doc query case-sensitive limit)
  (office-reader-hwp-dyn-search doc query case-sensitive limit))
(cl-defmethod office-reader-backend-info ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-info doc))
(cl-defmethod office-reader-backend-editable-p ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-editable-p doc))
(cl-defmethod office-reader-backend-state ((_ (eql hwp)) doc)
  (office-reader--parse-json (office-reader-hwp-dyn-state doc)))
(cl-defmethod office-reader-backend-hit-test ((_ (eql hwp)) doc page x y extend)
  (office-reader--parse-json
   (office-reader-hwp-dyn-hit-test doc page (float x) (float y) extend)))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql hwp)) doc)
  (office-reader--parse-json (office-reader-hwp-dyn-selection-rects doc)))
(cl-defmethod office-reader-backend-insert-text ((_ (eql hwp)) doc text)
  (office-reader--parse-json (office-reader-hwp-dyn-insert-text doc text)))
(cl-defmethod office-reader-backend-edit-command ((_ (eql hwp)) doc command)
  (office-reader--parse-json (office-reader-hwp-dyn-edit-command doc (json-serialize command))))
(cl-defmethod office-reader-backend-execute ((_ (eql hwp)) doc id params)
  (office-reader--parse-json
   (office-reader-hwp-dyn-execute doc id (and params (json-serialize params)))))
(cl-defmethod office-reader-backend-undo ((_ (eql hwp)) doc)
  (office-reader--parse-json (office-reader-hwp-dyn-undo doc)))
(cl-defmethod office-reader-backend-redo ((_ (eql hwp)) doc)
  (office-reader--parse-json (office-reader-hwp-dyn-redo doc)))
(cl-defmethod office-reader-backend-undo-history ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-undo-history doc))
(cl-defmethod office-reader-backend-modified-p ((_ (eql hwp)) doc)
  (office-reader-hwp-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql hwp)) doc file save-format)
  (office-reader-hwp-dyn-save doc (expand-file-name file) save-format))
(cl-defmethod office-reader-backend-save-format ((_ (eql hwp)) file)
  (pcase (downcase (or (file-name-extension file) ""))
    ("hwpx" "hwpx")
    ("hwp" "hwp")))

;;;; Commands the engine id table maps to Emacs

(defun office-reader-hwp--save-as (extension)
  "Save the document under a name ending in EXTENSION."
  (let* ((base (and buffer-file-name (file-name-sans-extension
                                      (file-name-nondirectory buffer-file-name))))
         (file (read-file-name (format "Save as %s: " (upcase extension)) nil nil nil
                               (and base (concat base "." extension)))))
    (unless (string-equal (downcase (or (file-name-extension file) "")) extension)
      (setq file (concat file "." extension)))
    (office-reader-write-file file)))

(defun office-reader-hwp-save-as-hwp ()
  "Save the document as binary HWP."
  (interactive)
  (office-reader-hwp--save-as "hwp"))

(defun office-reader-hwp-save-as-hwpx ()
  "Save the document as HWPX."
  (interactive)
  (office-reader-hwp--save-as "hwpx"))

(dolist (pct '(50 75 100 125 150 200 300 500))
  (defalias (intern (format "office-reader-zoom-%d" pct))
    (lambda () (interactive) (office-reader-set-scale (/ pct 100.0)))
    (format "Zoom to %d%%." pct)))

(setf (alist-get 'hwp office-reader-engine-overrides)
      '(("file:save" . office-reader-save)
        ("file:save-as" . office-reader-write-file)
        ("file:save-as-hwp" . office-reader-hwp-save-as-hwp)
        ("file:save-as-hwpx" . office-reader-hwp-save-as-hwpx)
        ("edit:undo" . office-reader-undo)
        ("edit:redo" . office-reader-redo)
        ("edit:copy" . office-reader-copy)
        ("edit:paste" . office-reader-yank)
        ("edit:find" . office-reader-occur)
        ("edit:find-again" . office-reader-search-next)
        ("edit:goto" . office-reader-goto-page)
        ("view:zoom-in" . office-reader-zoom-in-quick)
        ("view:zoom-out" . office-reader-zoom-out-quick)
        ("view:zoom-dialog" . office-reader-set-scale)
        ("view:zoom-fit-page" . office-reader-fit-page)
        ("view:zoom-fit-width" . office-reader-fit-width)
        ("view:zoom-50" . office-reader-zoom-50)
        ("view:zoom-75" . office-reader-zoom-75)
        ("view:zoom-100" . office-reader-zoom-100)
        ("view:zoom-125" . office-reader-zoom-125)
        ("view:zoom-150" . office-reader-zoom-150)
        ("view:zoom-200" . office-reader-zoom-200)
        ("view:zoom-300" . office-reader-zoom-300)
        ("view:zoom-500" . office-reader-zoom-500)))

(setf (alist-get 'hwp office-reader-engine-params)
      `(("table:create" . ,(lambda ()
                              (list :rows (read-number "Rows: " 2)
                                    :columns (read-number "Columns: " 2))))
        ("insert:equation" . ,(lambda () (list :script (read-string "Equation: "))))
        ("format:apply-style" . ,(lambda () (list :style_id (read-number "Style id: " 0))))
        ("insert:shape" . ,(lambda ()
                              (list :shape (completing-read "Shape: "
                                                            '("rectangle" "ellipse" "line")
                                                            nil t))))))

;;;; Mode

(define-obsolete-variable-alias 'hwp-reader-mode-hook 'office-reader-hwp-mode-hook "office-reader 0.1.0")
(define-obsolete-variable-alias 'hwp-reader-mode-map 'office-reader-hwp-mode-map "office-reader 0.1.0")

(defvar-keymap office-reader-hwp-edit-map
  :doc "User bindings for HWP edit mode; they take precedence over generated keys.")

;;;###autoload
(define-derived-mode office-reader-hwp-mode office-reader-mode "HWP"
  "Major mode for Hangul (.hwp, .hwpx) documents.
Opens read-only; \\[office-reader-toggle-read-only] edits on the page and
\\[save-buffer] saves through rhwp.  Keys, menus and the context menu come
from command-map/hwp.eld; `office-reader-hwp-mode-map' and
`office-reader-hwp-edit-map' hold user bindings that win over them."
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'hwp)))
    (office-reader-setup 'hwp
                         (make-composed-keymap office-reader-hwp-mode-map view)
                         (make-composed-keymap office-reader-hwp-edit-map edit))))

;; The format maps carry their own bindings; do not inherit `special-mode-map'.
(set-keymap-parent office-reader-mode-map nil)

(defun office-reader-hwp-download-module ()
  "Download the prebuilt HWP module."
  (interactive)
  (office-reader-download-module 'hwp))

(defun office-reader-hwp-build-module ()
  "Build the HWP module from source."
  (interactive)
  (office-reader-build-module 'hwp))

(defun office-reader-hwp-version ()
  "Show the package version and the HWP rendering backend."
  (interactive)
  (office-reader-require-module 'hwp)
  (message "office-reader %s (hwp backend: %s)" office-reader-version
           (office-reader-hwp-dyn-backend)))

;;;; Obsolete hwp-reader names


(dolist (pair '((hwp-reader-mode . office-reader-hwp-mode)
                (hwp-reader-download-module . office-reader-hwp-download-module)
                (hwp-reader-build . office-reader-hwp-build-module)
                (hwp-reader-version . office-reader-hwp-version)
                (hwp-reader-page-count . office-reader-page-count)
                (hwp-reader-current-page . office-reader-current-page)
                (hwp-reader-current-scale . office-reader-current-scale)
                (hwp-reader-current-rotation . office-reader-current-rotation)
                (hwp-reader-goto-page . office-reader-goto-page)
                (hwp-reader-next-page . office-reader-page-next)
                (hwp-reader-previous-page . office-reader-page-previous)
                (hwp-reader-first-page . office-reader-page-first)
                (hwp-reader-last-page . office-reader-page-last)
                (hwp-reader-scroll-down . office-reader-scroll-down)
                (hwp-reader-scroll-up . office-reader-scroll-up)
                (hwp-reader-scroll-right . office-reader-scroll-right)
                (hwp-reader-scroll-left . office-reader-scroll-left)
                (hwp-reader-set-scale . office-reader-set-scale)
                (hwp-reader-enlarge . office-reader-zoom-in-quick)
                (hwp-reader-shrink . office-reader-zoom-out-quick)
                (hwp-reader-reset-scale . office-reader-zoom-reset)
                (hwp-reader-fit-to-width . office-reader-fit-width)
                (hwp-reader-fit-to-height . office-reader-fit-height)
                (hwp-reader-fit-to-page . office-reader-fit-page)
                (hwp-reader-set-rotation . office-reader-set-rotation)
                (hwp-reader-rotate-clockwise . office-reader-rotate-cw)
                (hwp-reader-rotate-counter-clockwise . office-reader-rotate-ccw)
                (hwp-reader-set-view-mode . office-reader-set-view-mode)
                (hwp-reader-toggle-view-mode . office-reader-toggle-text-view)
                (hwp-reader-show-info . office-reader-document-info)
                (hwp-reader-dark-mode . office-reader-dark-mode)
                (hwp-reader-global-dark-mode . office-reader-global-dark-mode)
                (hwp-reader-presentation-mode . office-reader-presentation-mode)
                (hwp-reader-text-render . office-reader-text-render)
                (hwp-reader-text-toggle-scope . office-reader-text-view-scope)
                (hwp-reader-copy-page-text . office-reader-copy-page-text)
                (hwp-reader-outline-show . office-reader-outline)
                (hwp-reader-outline-mode . office-reader-outline-mode)
                (hwp-reader-outline-visit . office-reader-outline-visit)
                (hwp-reader-outline-visit-other-window . office-reader-outline-visit-other-window)
                (hwp-reader-imenu-create-index . office-reader-imenu-create-index)
                (hwp-reader-imenu-goto-function . office-reader-imenu-goto)
                (hwp-reader-occur . office-reader-occur)
                (hwp-reader-occur-mode . office-reader-occur-mode)
                (hwp-reader-occur-visit . office-reader-occur-visit)
                (hwp-reader-occur-visit-other-window . office-reader-occur-visit-other-window)
                (hwp-reader-search-next . office-reader-search-next)
                (hwp-reader-search-previous . office-reader-search-previous)
                (hwp-reader-bookmark-make-record . office-reader-bookmark-make-record)
                (hwp-reader-bookmark-jump . office-reader-bookmark-jump)
                (hwp-reader-saveplace-mode . office-reader-saveplace-mode)))
  (define-obsolete-function-alias (car pair) (cdr pair) "office-reader 0.1.0"))

(provide 'office-reader-hwp)
;;; office-reader-hwp.el ends here
