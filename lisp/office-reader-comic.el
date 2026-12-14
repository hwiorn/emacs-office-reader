;;; office-reader-comic.el --- Comic book view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-comic-mode' reads CBZ, CBT, CB7, CBR and CBA comic books
;; with the module `office-reader-comic-dyn'.  The core viewer pages through
;; "views": a view is one page, or two pages side by side in double-page
;; mode (right to left for manga), so every core command (paging, zoom, fit,
;; rotation, dark pages, bookmarks, remembered position) works on views and
;; this file translates between views and page numbers.
;;
;; Reading features live here: layouts, fit cycle, neighbouring comics, the
;; ComicInfo view.  `office-reader-comic-reading' adds the continuous
;; (webtoon) scroll, magnifier, auto-scroll, image adjustment, thumbnails and
;; full screen; `office-reader-comic-edit' edits pages and metadata.  Keys,
;; menus and the context menu come from command-map/comic.eld.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)

(declare-function office-reader-comic-dyn-open "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-page-count "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-page-size "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-view-size "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-render "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-page-name "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-info "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-undo "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-redo "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-undo-labels "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-modified-p "office-reader-comic-dyn")
(declare-function office-reader-comic-dyn-save "office-reader-comic-dyn")
(declare-function bookmark-prop-get "bookmark")
(declare-function bookmark-set "bookmark")
(declare-function bookmark-jump "bookmark")
(declare-function bookmark-get-filename "bookmark")
(declare-function bookmark-maybe-load-default-file "bookmark")
(declare-function office-reader-comic--scroll-window "office-reader-comic-reading")
(declare-function office-reader-comic--scroll-pixels "office-reader-comic-reading")
(declare-function office-reader-comic-magnifier-move "office-reader-comic-reading")
(declare-function office-reader-comic--apply-result "office-reader-comic-edit")
(declare-function office-reader-comic--scroll-display "office-reader-comic-reading")
(declare-function office-reader-comic--draw-magnifier "office-reader-comic-reading")
(declare-function office-reader-comic--stop-auto-scroll "office-reader-comic-reading")
(declare-function office-reader-comic--apply-adjust "office-reader-comic-reading")
(declare-function office-reader-comic--reading-position "office-reader-comic-reading")
(declare-function office-reader-comic--restore-reading "office-reader-comic-reading")
(declare-function office-reader-comic-magnifier "office-reader-comic-reading")
(defvar office-reader-comic--magnifier)
(defvar bookmark-alist)

(defgroup office-reader-comic nil
  "Comic book reader."
  :group 'office-reader :prefix "office-reader-comic-")

(defcustom office-reader-comic-default-layout 'single
  "Layout a comic opens in: `single' page, `double' page spread or `scroll'.
`scroll' is the continuous vertical (webtoon) view."
  :type '(choice (const single) (const double) (const scroll))
  :group 'office-reader-comic)

(defcustom office-reader-comic-default-fit 'fit-width
  "Fit a comic opens with: `fit-width', `fit-height', `fit-page' or a scale."
  :type '(choice (const fit-width) (const fit-height) (const fit-page) (number :tag "Fixed scale"))
  :group 'office-reader-comic)

(defcustom office-reader-comic-wide-pages-alone t
  "In double-page mode show pages flagged DoublePage, and wider ones, alone."
  :type 'boolean :group 'office-reader-comic)

(defcustom office-reader-comic-kill-on-neighbour t
  "Kill the unmodified comic buffer when its neighbour in the folder opens."
  :type 'boolean :group 'office-reader-comic)

(defcustom office-reader-comic-neighbour-confirm-seconds 3
  "Seconds in which a second turn past the first or last page opens the neighbour."
  :type 'number :group 'office-reader-comic)

(defconst office-reader-comic-file-regexp "\\.cb[ztr7a]\\'"
  "File names the comic reader opens (compared case-insensitively).")

;;;; State

(defvar-local office-reader-comic--layout nil "`single', `double' or `scroll'.")
(defvar-local office-reader-comic--manga :auto
  "Right-to-left reading: t, nil, or `:auto' to follow the comic's ComicInfo.")
(defvar-local office-reader-comic--offset 0 "Double-page pairing offset, 0 or 1.")
(defvar-local office-reader-comic--views nil "Vector of page lists, one per view.")
(defvar-local office-reader-comic--view-of-page nil "Vector from page number to view index.")
(defvar-local office-reader-comic--info nil "Parsed ComicInfo and archive description plist.")
(defvar-local office-reader-comic--fit nil "Fit mode kept on every page, or nil after a manual zoom.")
(defvar-local office-reader-comic--redo-depth 0 "Edits undone and not yet redone.")
(defvar-local office-reader-comic--strip-key nil
  "Key of the continuous-scroll strip last built; nil forces a rebuild.")
(defvar-local office-reader-comic--edge nil "Pending (DIRECTION . TIME) of a turn past the first or last page.")

;;;; Backend

(defun office-reader-comic--parse-info (doc)
  "Plist parsed from the module's description of DOC."
  (office-reader--parse-json (office-reader-comic-dyn-info doc)))

(defun office-reader-comic--refresh-info ()
  "Read the comic's description again."
  (setq office-reader-comic--info (office-reader-comic--parse-info office-reader--doc)))

(defun office-reader-comic--info-get (key)
  "Value of KEY in the comic's description."
  (plist-get office-reader-comic--info key))

(defun office-reader-comic--field (name)
  "ComicInfo field NAME (a string) of the open comic, or nil."
  (plist-get (office-reader-comic--info-get :fields) (intern (concat ":" name))))

(defun office-reader-comic-rtl-p ()
  "Non-nil when the comic reads right to left."
  (if (eq office-reader-comic--manga :auto)
      (and (office-reader-comic--info-get :manga) t)
    office-reader-comic--manga))

(defun office-reader-comic--wide-p (doc page)
  "Non-nil when PAGE of DOC is flagged as a double page or is wider than tall."
  (and office-reader-comic-wide-pages-alone
       (or (plist-get (nth page (office-reader-comic--info-get :pages)) :double)
           (let ((size (office-reader-comic-dyn-page-size doc page)))
             (> (car size) (cdr size))))))

(defun office-reader-comic--build-views (doc layout offset)
  "Vector of page lists of DOC for LAYOUT and pairing OFFSET."
  (let ((count (office-reader-comic-dyn-page-count doc))
        (views nil)
        (i 0))
    (if (not (eq layout 'double))
        (dotimes (page count) (push (list page) views))
      (when (and (zerop offset) (> count 0))
        (push (list 0) views)
        (setq i 1))
      (while (< i count)
        (if (or (>= (1+ i) count)
                (office-reader-comic--wide-p doc i)
                (office-reader-comic--wide-p doc (1+ i)))
            (progn (push (list i) views) (setq i (1+ i)))
          (push (list i (1+ i)) views)
          (setq i (+ i 2)))))
    (vconcat (nreverse views))))

(defun office-reader-comic--index-views ()
  "Rebuild the table from page number to view index."
  (let ((table (make-vector (office-reader-comic-dyn-page-count office-reader--doc) 0)))
    (dotimes (view (length office-reader-comic--views))
      (dolist (page (aref office-reader-comic--views view))
        (aset table page view)))
    (setq office-reader-comic--view-of-page table)))

(defun office-reader-comic--ensure-views ()
  "Compute the views of the buffer's comic when they are missing."
  (unless office-reader-comic--views
    (unless office-reader-comic--info
      (office-reader-comic--refresh-info))
    (unless office-reader-comic--layout
      (setq office-reader-comic--layout office-reader-comic-default-layout))
    (setq office-reader-comic--views
          (office-reader-comic--build-views office-reader--doc office-reader-comic--layout
                                            office-reader-comic--offset))
    (office-reader-comic--index-views))
  office-reader-comic--views)

(defun office-reader-comic--view-pages (view)
  "Pages of VIEW (an index) in the order they are drawn, left to right."
  (let ((pages (aref (office-reader-comic--ensure-views) view)))
    (if (office-reader-comic-rtl-p) (reverse pages) pages)))

(defvar-local office-reader-comic--doc-file nil
  "Absolute path of the archive currently owned by `office-reader--doc'.")

(cl-defmethod office-reader-backend-open ((_ (eql comic)) file password)
  (setq office-reader-comic--views nil
        office-reader-comic--info nil
        office-reader-comic--redo-depth 0
        office-reader-comic--doc-file (expand-file-name file))
  (condition-case err
      (let ((doc (office-reader-comic-dyn-open (expand-file-name file) password)))
        (when (zerop (office-reader-comic-dyn-page-count doc))
          (user-error "%s holds no page images" (file-name-nondirectory file)))
        doc)
    (rust-error
     (if (string-match-p "password" (error-message-string err))
         (signal 'office-reader-password-required (list file))
       (signal (car err) (cdr err))))))

(cl-defmethod office-reader-backend-page-count ((_ (eql comic)) _doc)
  (length (office-reader-comic--ensure-views)))

(cl-defmethod office-reader-backend-page-size ((_ (eql comic)) doc view)
  (office-reader-comic-dyn-view-size doc (aref (office-reader-comic--ensure-views) view)))

(cl-defmethod office-reader-backend-render-page ((_ (eql comic)) doc view scale rotation invert)
  (cons 'png (office-reader-comic-dyn-render doc (office-reader-comic--view-pages view)
                                             scale rotation invert)))

(cl-defmethod office-reader-backend-info ((_ (eql comic)) _doc)
  (office-reader-comic--description))

(cl-defmethod office-reader-backend-editable-p ((_ (eql comic)) _doc) t)

(cl-defmethod office-reader-backend-state ((_ (eql comic)) _doc)
  (list :collapsed t
        :canUndo (and (office-reader-comic--undo-labels) t)
        :canRedo (> office-reader-comic--redo-depth 0)))

(cl-defmethod office-reader-backend-selection-rects ((_ (eql comic)) _doc) nil)

(cl-defmethod office-reader-backend-modified-p ((_ (eql comic)) doc)
  (office-reader-comic-dyn-modified-p doc))

(cl-defmethod office-reader-backend-save-format ((_ (eql comic)) _file) nil)

(cl-defmethod office-reader-backend-save ((_ (eql comic)) doc file _save-format)
  (let* ((dest (file-truename (expand-file-name file)))
         (source (or office-reader--save-source-file
                     office-reader-comic--doc-file
                     buffer-file-name))
         (orig (and source (file-truename source)))
         (same-file (and orig (equal dest orig))))
    (if (not same-file)
        (progn
          (office-reader-comic-dyn-save-as doc (expand-file-name file))
          (setq office-reader-comic--doc-file (expand-file-name file)))
      (unless (office-reader-comic--info-get :writable)
        (user-error "%s archives cannot be written in place; Save As (C-x C-w) a .cbz, .cb7 or .cbt copy"
                    (upcase (or (office-reader-comic--info-get :kind) "this"))))
      (office-reader-comic-dyn-save doc))
    (office-reader-comic--refresh-info)))

(defun office-reader-comic--undo-labels ()
  "Labels of the edits that can be undone, newest first."
  (json-parse-string (office-reader-comic-dyn-undo-labels office-reader--doc)
                     :array-type 'list))

(cl-defmethod office-reader-backend-undo-history ((_ (eql comic)) _doc)
  (office-reader-comic--undo-labels))

(cl-defmethod office-reader-backend-undo ((_ (eql comic)) doc)
  (office-reader-comic-dyn-undo doc)
  (cl-incf office-reader-comic--redo-depth)
  (list :collapsed t))

(cl-defmethod office-reader-backend-redo ((_ (eql comic)) doc)
  (office-reader-comic-dyn-redo doc)
  (cl-decf office-reader-comic--redo-depth)
  (list :collapsed t))

;;;; Views and page numbers

(defun office-reader-comic-page-count ()
  "Number of pages (not views) of the comic."
  (office-reader-comic-dyn-page-count office-reader--doc))

(defun office-reader-comic-current-page-number (&optional window)
  "1-based number of the first page shown in WINDOW."
  (1+ (car (aref (office-reader-comic--ensure-views) (office-reader-current-page window)))))

(defun office-reader-comic--rebuild (&optional page)
  "Rebuild views after the layout or the pages changed; stay near PAGE (0-based).
PAGE defaults to the page now shown."
  (let ((page (or page (1- (office-reader-comic-current-page-number)))))
    (setq office-reader-comic--views nil)
    (office-reader-comic--ensure-views)
    (setq office-reader--page-count (length office-reader-comic--views))
    (office-reader--cache-clear office-reader--cache)
    (office-reader--set-page
     (aref office-reader-comic--view-of-page
           (max 0 (min page (1- (length office-reader-comic--view-of-page))))))))

(defun office-reader-comic--show ()
  "Draw the current view again."
  (when (eq office-reader--view-mode 'image)
    (office-reader--redisplay))
  (force-mode-line-update))

(defun office-reader-comic-goto-page (page)
  "Go to the view that holds 1-based PAGE."
  (interactive (list (read-number (format "Go to page (1-%d): " (office-reader-comic-page-count))
                                  (office-reader-comic-current-page-number))))
  (office-reader--require-doc)
  (unless (<= 1 page (office-reader-comic-page-count))
    (user-error "No page %d (the comic has %d)" page (office-reader-comic-page-count)))
  (office-reader-goto-page (1+ (aref office-reader-comic--view-of-page (1- page))))
  (message "Page %d / %d" page (office-reader-comic-page-count)))

;;;; Layout

(defun office-reader-comic--set-layout (layout)
  "Show the comic in LAYOUT (`single', `double' or `scroll')."
  (let ((page (1- (office-reader-comic-current-page-number))))
    (when (and (eq layout 'scroll) (plist-get office-reader-comic--magnifier :on))
      (office-reader-comic-magnifier))
    (setq office-reader-comic--layout layout
          office-reader-comic--strip-key nil)
    (office-reader-comic--stop-auto-scroll)
    (setq-local office-reader-display-function
                (if (eq layout 'scroll) #'office-reader-comic--scroll-display
                  #'office-reader-comic--display))
    (office-reader-comic--rebuild page)
    (office-reader-comic--show)))

(defun office-reader-comic-double-page ()
  "Toggle the double-page (spread) layout."
  (interactive)
  (office-reader--require-doc)
  (office-reader-comic--set-layout (if (eq office-reader-comic--layout 'double) 'single 'double))
  (message "Layout: %s" office-reader-comic--layout))

(defun office-reader-comic-scroll-mode ()
  "Toggle the continuous vertical (webtoon) layout."
  (interactive)
  (office-reader--require-doc)
  (office-reader-comic--set-layout (if (eq office-reader-comic--layout 'scroll) 'single 'scroll))
  (message "Layout: %s" office-reader-comic--layout))

(defun office-reader-comic-manga ()
  "Toggle right-to-left (manga) reading for this session."
  (interactive)
  (office-reader--require-doc)
  (let ((page (1- (office-reader-comic-current-page-number))))
    (setq office-reader-comic--manga (not (office-reader-comic-rtl-p)))
    (office-reader-comic--rebuild page)
    (office-reader-comic--show)
    (message "Reading order: %s" (if (office-reader-comic-rtl-p) "right to left" "left to right"))))

(defun office-reader-comic--shift-offset (delta)
  "Move the double-page pairing by DELTA pages."
  (office-reader--require-doc)
  (unless (eq office-reader-comic--layout 'double)
    (user-error "The spread offset applies to the double-page layout (press d)"))
  (let ((page (1- (office-reader-comic-current-page-number))))
    (setq office-reader-comic--offset (mod (+ office-reader-comic--offset delta) 2))
    (office-reader-comic--rebuild page)
    (office-reader-comic--show)
    (message "Spread offset: %d" office-reader-comic--offset)))

(defun office-reader-comic-spread-offset-increase ()
  "Pair the pages one further on in the double-page layout."
  (interactive)
  (office-reader-comic--shift-offset 1))

(defun office-reader-comic-spread-offset-decrease ()
  "Pair the pages one earlier in the double-page layout."
  (interactive)
  (office-reader-comic--shift-offset -1))

;;;; Fit and zoom

(defconst office-reader-comic--fit-cycle '(fit-width fit-height fit-page 1.0)
  "Fits `office-reader-comic-fit-cycle' goes through.")

(defvar-local office-reader-comic--fit-key nil
  "Fit and window width the continuous scroll was last fitted for.")

(defun office-reader-comic--apply-fit (&optional force win)
  "Scale the current view to the remembered fit in WIN.
The continuous scroll keeps one scale for every page, so it refits only when
the fit or the window width changed, or when FORCE."
  (when office-reader-comic--fit
    (let ((buf (current-buffer)))
      (with-selected-window (or win (selected-window))
        (with-current-buffer buf
          (let ((key (list office-reader-comic--fit (window-body-width nil t))))
            (when (or force (not (eq office-reader-comic--layout 'scroll))
                      (not (equal key office-reader-comic--fit-key)))
              (setq office-reader-comic--fit-key key)
              (office-reader--set-scale-value
               (office-reader--compute-fit-scale office-reader-comic--fit)))))))))

(defun office-reader-comic--set-fit (fit)
  "Keep FIT (a fit symbol or scale) on every page."
  (setq office-reader-comic--fit fit)
  (office-reader-comic--apply-fit t)
  (office-reader-comic--show))

(defun office-reader-comic--fit-name (fit)
  "Name of FIT for messages."
  (pcase fit
    ('fit-width "width") ('fit-height "height") ('fit-page "page")
    ((pred numberp) "original size") (_ "custom zoom")))

(defun office-reader-comic-fit-cycle ()
  "Cycle the fit: width, height, whole page, original size."
  (interactive)
  (office-reader--require-doc)
  (let* ((tail (cdr (member office-reader-comic--fit office-reader-comic--fit-cycle)))
         (next (or (car tail) (car office-reader-comic--fit-cycle))))
    (office-reader-comic--set-fit next)
    (message "Fit: %s" (office-reader-comic--fit-name next))))

(defun office-reader-comic-fit-width () "Fit the page width." (interactive) (office-reader-comic--set-fit 'fit-width))
(defun office-reader-comic-fit-height () "Fit the page height." (interactive) (office-reader-comic--set-fit 'fit-height))
(defun office-reader-comic-fit-page () "Fit the whole page." (interactive) (office-reader-comic--set-fit 'fit-page))
(defun office-reader-comic-zoom-reset () "Show pages at their original size." (interactive) (office-reader-comic--set-fit 1.0))

(defun office-reader-comic-zoom-in ()
  "Zoom in; the fit is no longer kept."
  (interactive)
  (setq office-reader-comic--fit nil)
  (office-reader-zoom-in-quick))

(defun office-reader-comic-zoom-out ()
  "Zoom out; the fit is no longer kept."
  (interactive)
  (setq office-reader-comic--fit nil)
  (office-reader-zoom-out-quick))

(defun office-reader-comic-wheel-zoom-in (&rest _)
  "Zoom in by a wheel step of 10%."
  (interactive)
  (setq office-reader-comic--fit nil)
  (office-reader-set-scale (* (office-reader-current-scale) 1.1)))

(defun office-reader-comic-wheel-zoom-out (&rest _)
  "Zoom out by a wheel step of 10%."
  (interactive)
  (setq office-reader-comic--fit nil)
  (office-reader-set-scale (/ (office-reader-current-scale) 1.1)))

(defun office-reader-comic-rotate-left () "Rotate the view a quarter turn counter-clockwise." (interactive) (office-reader-rotate-ccw))
(defun office-reader-comic-rotate-right () "Rotate the view a quarter turn clockwise." (interactive) (office-reader-rotate-cw))

;;;; Display

(defun office-reader-comic--display (win)
  "Draw the current view in WIN: fitted page image, then the magnifier."
  (office-reader-comic--apply-fit)
  (office-reader--display-page-image win)
  (office-reader-comic--draw-magnifier win))

;;;; Paging

(defun office-reader-comic--rtl-sign ()
  "-1 when pages turn right to left, else 1."
  (if (office-reader-comic-rtl-p) -1 1))

(defun office-reader-comic--edge-turn (direction)
  "A page turn went past the first (DIRECTION -1) or last (1) page.
The first attempt says so; a second one soon after opens the neighbour."
  (let ((pending office-reader-comic--edge))
    (if (and pending (eq (car pending) direction)
             (< (- (float-time) (cdr pending)) office-reader-comic-neighbour-confirm-seconds))
        (progn (setq office-reader-comic--edge nil)
               (if (> direction 0) (office-reader-comic-next-comic) (office-reader-comic-previous-comic)))
      (setq office-reader-comic--edge (cons direction (float-time)))
      (message (if (> direction 0) "Last page!  Again for the next comic"
                 "Cover!  Again for the previous comic")))))

(defun office-reader-comic--turn (n)
  "Turn N views forward (negative: back), or report the edge."
  (office-reader--require-doc)
  (let* ((current (office-reader-current-page))
         (target (+ current n)))
    (cond ((and (> n 0) (>= target office-reader--page-count) (= current (1- office-reader--page-count)))
           (office-reader-comic--edge-turn 1))
          ((and (< n 0) (< target 0) (= current 0))
           (office-reader-comic--edge-turn -1))
          (t (setq office-reader-comic--edge nil)
             (office-reader-goto-page (1+ (max 0 (min target (1- office-reader--page-count)))))))))

(defun office-reader-comic-next-page (&optional n)
  "Go forward N views."
  (interactive "p")
  (office-reader-comic--turn (or n 1)))

(defun office-reader-comic-previous-page (&optional n)
  "Go back N views."
  (interactive "p")
  (office-reader-comic--turn (- (or n 1))))

(defun office-reader-comic-page-right ()
  "Turn towards the right edge: forward, or back in a manga."
  (interactive)
  (office-reader-comic--turn (office-reader-comic--rtl-sign)))

(defun office-reader-comic-page-left ()
  "Turn towards the left edge: back, or forward in a manga."
  (interactive)
  (office-reader-comic--turn (- (office-reader-comic--rtl-sign))))

(defun office-reader-comic-first-page () "Go to the first page." (interactive) (office-reader-goto-page 1))
(defun office-reader-comic-last-page () "Go to the last page." (interactive) (office-reader-goto-page office-reader--page-count))

(defun office-reader-comic-scroll-forward ()
  "Scroll down the page; at its bottom turn to the next."
  (interactive)
  (if (eq office-reader-comic--layout 'scroll)
      (office-reader-comic--scroll-window 1)
    (let ((cur (window-vscroll nil t))
          (step (max 40 (- (window-body-height nil t) 40))))
      (when (= (set-window-vscroll nil (+ cur step) t) cur)
        (office-reader-comic--turn 1)))))

(defun office-reader-comic-scroll-backward ()
  "Scroll up the page; at its top turn to the previous."
  (interactive)
  (if (eq office-reader-comic--layout 'scroll)
      (office-reader-comic--scroll-window -1)
    (let ((cur (window-vscroll nil t)))
      (if (> cur 0)
          (set-window-vscroll nil (max 0 (- cur (max 40 (- (window-body-height nil t) 40)))) t)
        (office-reader-comic--turn -1)))))

(defun office-reader-comic-scroll-line-down ()
  "Scroll down a few lines."
  (interactive)
  (if (eq office-reader-comic--layout 'scroll)
      (office-reader-comic--scroll-pixels office-reader-vscroll-step)
    (set-window-vscroll nil (+ (window-vscroll nil t) office-reader-vscroll-step) t)))

(defun office-reader-comic-scroll-line-up ()
  "Scroll up a few lines."
  (interactive)
  (if (eq office-reader-comic--layout 'scroll)
      (office-reader-comic--scroll-pixels (- office-reader-vscroll-step))
    (set-window-vscroll nil (max 0 (- (window-vscroll nil t) office-reader-vscroll-step)) t)))

(defun office-reader-comic-scroll-left () "Scroll left." (interactive) (office-reader-scroll-left))
(defun office-reader-comic-scroll-right () "Scroll right." (interactive) (office-reader-scroll-right))

(defun office-reader-comic-wheel-down (&optional _event)
  "Scroll down; a second tick at the bottom edge turns the page."
  (interactive)
  (if (eq office-reader-comic--layout 'scroll)
      (office-reader-comic--scroll-pixels office-reader-vscroll-step)
    (let ((cur (window-vscroll nil t)))
      (if (/= (set-window-vscroll nil (+ cur office-reader-vscroll-step) t) cur)
          (setq office-reader-comic--edge nil)
        (if (and office-reader-comic--edge (eq (car office-reader-comic--edge) 'wheel-down))
            (progn (setq office-reader-comic--edge nil) (office-reader-comic--turn 1))
          (setq office-reader-comic--edge (cons 'wheel-down (float-time))))))))

(defun office-reader-comic-wheel-up (&optional _event)
  "Scroll up; a second tick at the top edge turns back a page."
  (interactive)
  (if (eq office-reader-comic--layout 'scroll)
      (office-reader-comic--scroll-pixels (- office-reader-vscroll-step))
    (let ((cur (window-vscroll nil t)))
      (if (> cur 0)
          (progn (set-window-vscroll nil (max 0 (- cur office-reader-vscroll-step)) t)
                 (setq office-reader-comic--edge nil))
        (if (and office-reader-comic--edge (eq (car office-reader-comic--edge) 'wheel-up))
            (progn (setq office-reader-comic--edge nil) (office-reader-comic--turn -1))
          (setq office-reader-comic--edge (cons 'wheel-up (float-time))))))))

;;;; Neighbouring comics

(defun office-reader-comic--natural< (a b)
  "Non-nil when file name A sorts before B, numbers compared as numbers."
  (let ((pa (office-reader-comic--natural-key a))
        (pb (office-reader-comic--natural-key b)))
    (catch 'done
      (while (and pa pb)
        (let ((x (pop pa)) (y (pop pb)))
          (cond ((and (numberp x) (numberp y))
                 (unless (= x y) (throw 'done (< x y))))
                ((numberp x) (throw 'done t))
                ((numberp y) (throw 'done nil))
                ((not (string= x y)) (throw 'done (string< x y))))))
      (and (null pa) pb t))))

(defun office-reader-comic--natural-key (name)
  "NAME split into lower-case text and number parts."
  (let ((parts nil) (start 0) (name (downcase name)))
    (while (string-match "[0-9]+" name start)
      (when (> (match-beginning 0) start)
        (push (substring name start (match-beginning 0)) parts))
      (push (string-to-number (match-string 0 name)) parts)
      (setq start (match-end 0)))
    (when (< start (length name))
      (push (substring name start) parts))
    (nreverse parts)))

(defun office-reader-comic--folder-comics (file)
  "Comic files in FILE's folder in natural order, as absolute names."
  (let ((case-fold-search t))
    (sort (cl-remove-if-not
           (lambda (name)
             (and (string-match-p office-reader-comic-file-regexp name)
                  (not (file-directory-p name))))
           (directory-files (file-name-directory (expand-file-name file)) t "\\`[^.]"))
          (lambda (a b) (office-reader-comic--natural< (file-name-nondirectory a)
                                                       (file-name-nondirectory b))))))

(defun office-reader-comic--neighbour (offset)
  "The comic OFFSET places from this one in its folder, or signal."
  (let* ((file (expand-file-name (or buffer-file-name (user-error "The comic has no file"))))
         (all (office-reader-comic--folder-comics file))
         (here (cl-position file all :test #'string=))
         (target (and here (+ here offset))))
    (if (and target (>= target 0) (< target (length all)))
        (nth target all)
      (user-error "No %s comic in %s" (if (> offset 0) "next" "previous")
                  (abbreviate-file-name (file-name-directory file))))))

(defun office-reader-comic--visit (file)
  "Open comic FILE in this window, dropping the unmodified buffer shown before."
  (let ((old (current-buffer)))
    (find-file file)
    (when (and office-reader-comic-kill-on-neighbour (not (eq old (current-buffer)))
               (buffer-live-p old) (not (buffer-modified-p old)))
      (kill-buffer old))))

(defun office-reader-comic-next-comic ()
  "Open the next comic of the folder."
  (interactive)
  (office-reader-comic--visit (office-reader-comic--neighbour 1)))

(defun office-reader-comic-previous-comic ()
  "Open the previous comic of the folder."
  (interactive)
  (office-reader-comic--visit (office-reader-comic--neighbour -1)))

(defun office-reader-comic-open-comic ()
  "Open a comic from this one's folder."
  (interactive)
  (let* ((all (office-reader-comic--folder-comics
               (or buffer-file-name (user-error "The comic has no file"))))
         (names (mapcar #'file-name-nondirectory all))
         (pick (completing-read "Open comic: " names nil t)))
    (office-reader-comic--visit (nth (cl-position pick names :test #'string=) all))))

;;;; Information

(defconst office-reader-comic--info-fields
  '("Title" "Series" "Number" "Volume" "Year" "Month" "Day" "Writer" "Penciller" "Inker"
    "Colorist" "Letterer" "CoverArtist" "Editor" "Publisher" "Genre" "Tags" "LanguageISO"
    "AgeRating" "Manga" "Summary")
  "ComicInfo fields shown and edited, in this order.")

(defun office-reader-comic--description ()
  "Text describing the comic: archive, pages and ComicInfo fields."
  (let ((lines nil))
    (cl-flet ((add (label value) (when value (push (format "%-12s %s" (concat label ":") value) lines))))
      (add "File" (and buffer-file-name (abbreviate-file-name buffer-file-name)))
      (add "Archive" (upcase (or (office-reader-comic--info-get :kind) "")))
      (add "Pages" (number-to-string (office-reader-comic-page-count)))
      (add "Reading" (if (office-reader-comic-rtl-p) "right to left (manga)" "left to right"))
      (add "Cover" (format "page %d" (1+ (or (office-reader-comic--info-get :cover) 0))))
      (add "Editable" (if (office-reader-comic--info-get :writable) "saved in place"
                        "read-only archive: Save As .cbz, .cb7 or .cbt"))
      (dolist (name office-reader-comic--info-fields)
        (add name (office-reader-comic--field name))))
    (mapconcat #'identity (nreverse lines) "\n")))

(defun office-reader-comic-options ()
  "Customize the comic reader."
  (interactive)
  (customize-group 'office-reader-comic))

;;;; Bookmarks and position

(defun office-reader-comic--position ()
  "Plist describing the reading position, for bookmarks and remembered places."
  (append (list :comic-page (office-reader-comic-current-page-number)
                :layout office-reader-comic--layout
                :manga (if (eq office-reader-comic--manga :auto) :auto
                         (if office-reader-comic--manga :yes :no))
                :offset office-reader-comic--offset
                :fit office-reader-comic--fit)
          (office-reader-comic--reading-position)))

(defun office-reader-comic--restore-position (position)
  "Return to POSITION, a plist `office-reader-comic--position' made."
  (when (eq office-reader--view-mode 'image)
    (let ((layout (plist-get position :layout))
          (manga (plist-get position :manga)))
      (setq office-reader-comic--offset (or (plist-get position :offset) 0)
            office-reader-comic--manga (pcase manga (:yes t) (:no nil) (_ :auto))
            office-reader-comic--fit (plist-get position :fit))
      (office-reader-comic--restore-reading position)
      (if (and layout (not (eq layout office-reader-comic--layout)))
          (office-reader-comic--set-layout layout)
        (office-reader-comic--rebuild))
      (when-let* ((page (plist-get position :comic-page)))
        (when (<= 1 page (office-reader-comic-page-count))
          (office-reader-comic-goto-page page)))
      (office-reader-comic--show))))

(defun office-reader-comic--own-bookmarks ()
  "Alist (NAME . BOOKMARK) of the Emacs bookmarks that point into this comic."
  (require 'bookmark)
  (bookmark-maybe-load-default-file)
  (let ((file (and buffer-file-name (file-truename buffer-file-name))))
    (cl-loop for mark in bookmark-alist
             when (and file (bookmark-get-filename mark)
                       (equal (file-truename (bookmark-get-filename mark)) file)
                       (eq (bookmark-prop-get mark 'handler) 'office-reader-bookmark-jump))
             collect (cons (car mark) mark))))

(defun office-reader-comic-bookmark-set ()
  "Bookmark the current page of this comic without asking for a name."
  (interactive)
  (office-reader--require-doc)
  (require 'bookmark)
  (let ((name (format "%s p.%d" (file-name-nondirectory buffer-file-name)
                      (office-reader-comic-current-page-number))))
    (bookmark-set name)
    (message "Bookmarked page %d" (office-reader-comic-current-page-number))))

(defun office-reader-comic-bookmark-list ()
  "Jump to one of this comic's bookmarks."
  (interactive)
  (let ((marks (or (office-reader-comic--own-bookmarks)
                   (user-error "No bookmarks in this comic (Ctrl+M sets one)"))))
    (bookmark-jump (completing-read "Bookmark: " (mapcar #'car marks) nil t))))

(defun office-reader-comic-bookmark-jump ()
  "Jump to any Emacs bookmark."
  (interactive)
  (office-reader-bookmark-jump-command))

;;;; Context target

(defun office-reader-comic--context-target ()
  "Context target of the comic buffer."
  'page)

;;;; Mode

(defvar-keymap office-reader-comic-mode-map
  :doc "User bindings for comic view mode; they take precedence over generated keys."
  "<wheel-down>" #'office-reader-comic-wheel-down
  "<wheel-up>" #'office-reader-comic-wheel-up
  "C-<wheel-up>" #'office-reader-comic-wheel-zoom-in
  "C-<wheel-down>" #'office-reader-comic-wheel-zoom-out
  "<mouse-movement>" #'office-reader-comic-magnifier-move)

(defvar-keymap office-reader-comic-edit-map
  :doc "User bindings for comic edit mode; they take precedence over generated keys."
  :parent office-reader-comic-mode-map)

(defun office-reader-comic--load-hook ()
  "Finish setting a freshly loaded comic up: layout, fit and display function."
  (when office-reader--doc
    (setq office-reader-comic--fit office-reader-comic-default-fit)
    (setq-local office-reader-display-function
                (if (eq office-reader-comic--layout 'scroll) #'office-reader-comic--scroll-display
                  #'office-reader-comic--display))
    (office-reader-comic--apply-fit)
    (office-reader--redisplay)))

;;;###autoload
(define-derived-mode office-reader-comic-mode office-reader-mode "Comic"
  "Major mode for comic books: CBZ, CBT, CB7, CBR and CBA.
Opens read-only; \\[office-reader-toggle-read-only] edits pages and ComicInfo
metadata (CBZ, CBT and CB7 save in place; CBR and CBA save as a copy).  Keys,
menus and the context menu come from command-map/comic.eld;
`office-reader-comic-mode-map' and `office-reader-comic-edit-map' hold user
bindings that win over them."
  (setq-local office-reader-context-target-function #'office-reader-comic--context-target)
  (setq-local office-reader-apply-result-function #'office-reader-comic--apply-result)
  (setq-local office-reader-position-function #'office-reader-comic--position)
  (setq-local office-reader-restore-position-function #'office-reader-comic--restore-position)
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'comic)))
    (office-reader-setup 'comic
                         (make-composed-keymap office-reader-comic-mode-map view)
                         (make-composed-keymap office-reader-comic-edit-map edit)))
  (office-reader-comic--load-hook))

(defun office-reader-comic-download-module ()
  "Download the prebuilt comic module."
  (interactive)
  (office-reader-download-module 'comic))

(defun office-reader-comic-build-module ()
  "Build the comic module from source."
  (interactive)
  (office-reader-build-module 'comic))

(provide 'office-reader-comic)
(require 'office-reader-comic-reading)
(require 'office-reader-comic-edit)
;;; office-reader-comic.el ends here
