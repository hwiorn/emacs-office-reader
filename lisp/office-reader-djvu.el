;;; office-reader-djvu.el --- DjVu viewer mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-djvu-mode' views DjVu documents with the module
;; `office-reader-djvu-dyn' (the djvu-rs crate).  It is a page-image viewer on
;; the core: paging, zoom with a fit that follows every page, rotation, dark
;; pages, thumbnails, outline, bookmarks and a remembered position.  When
;; the file has an OCR text layer, search highlights matches on the page, the
;; text view and "copy page text" read the layer, and dragging the mouse
;; over the page selects words to copy.  DjVu is view only: nothing edits or
;; writes it.  \\[office-reader-export] writes the pages as PNG images or the
;; text layer as text.  Keys, menus and the context menu come from
;; command-map/djvu.eld.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)

(declare-function office-reader-djvu-dyn-open "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-page-count "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-page-size "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-render "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-thumbnail "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-page-text "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-words "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-search "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-outline "office-reader-djvu-dyn")
(declare-function office-reader-djvu-dyn-info "office-reader-djvu-dyn")
(declare-function bookmark-prop-get "bookmark")
(declare-function bookmark-set "bookmark")
(declare-function bookmark-jump "bookmark")
(declare-function bookmark-get-filename "bookmark")
(declare-function bookmark-maybe-load-default-file "bookmark")
(defvar bookmark-alist)

(defgroup office-reader-djvu nil
  "DjVu viewer."
  :group 'office-reader :prefix "office-reader-djvu-")

(defcustom office-reader-djvu-default-fit 'fit-width
  "Fit a DjVu document opens with: `fit-width', `fit-height', `fit-page' or a scale."
  :type '(choice (const fit-width) (const fit-height) (const fit-page) (number :tag "Fixed scale"))
  :group 'office-reader-djvu)

(defcustom office-reader-djvu-thumbnail-edge 140
  "Longest side in pixels of a thumbnail."
  :type 'integer :group 'office-reader-djvu)

(defcustom office-reader-djvu-selection-color "#1a73e8"
  "Colour of the words selected with the mouse."
  :type 'color :group 'office-reader-djvu)

;;;; State

(defvar-local office-reader-djvu--fit nil "Fit mode kept on every page, or nil after a manual zoom.")
(defvar-local office-reader-djvu--info nil "Parsed description of the document.")
(defvar-local office-reader-djvu--word-cache nil "Hash of 0-based page to the vector of its words.")
(defvar-local office-reader-djvu--selection nil
  "The selected words as (PAGE FIRST LAST), indexes into `office-reader-djvu--words'.")

(defconst office-reader-djvu--fit-cycle '(fit-width fit-height fit-page 1.0)
  "Fits `office-reader-djvu-fit-cycle' goes through.")

;;;; Backend

(defun office-reader-djvu--json (string)
  "Parse the module's JSON STRING; arrays become lists."
  (json-parse-string string :object-type 'plist :array-type 'list :null-object nil :false-object nil))

(defun office-reader-djvu--page-text (doc page)
  "Text of 0-based PAGE of DOC."
  (office-reader-djvu-dyn-page-text doc page))

(defun office-reader-djvu--rect-plist (page rect)
  "Selection-shaped plist of RECT (X0 Y0 X1 Y1 in page pixels) on PAGE."
  (pcase-let ((`(,x0 ,y0 ,x1 ,y1) rect))
    (list :page page :bounds (list :x x0 :y y0 :width (- x1 x0) :height (- y1 y0)))))

(cl-defmethod office-reader-backend-open ((_ (eql djvu)) file _password)
  (setq office-reader-djvu--info nil
        office-reader-djvu--word-cache (make-hash-table)
        office-reader-djvu--selection nil)
  (let ((doc (office-reader-djvu-dyn-open (expand-file-name file))))
    (when (zerop (office-reader-djvu-dyn-page-count doc))
      (user-error "%s holds no pages" (file-name-nondirectory file)))
    doc))

(cl-defmethod office-reader-backend-page-count ((_ (eql djvu)) doc)
  (office-reader-djvu-dyn-page-count doc))

(cl-defmethod office-reader-backend-page-size ((_ (eql djvu)) doc page)
  (office-reader-djvu-dyn-page-size doc page))

(cl-defmethod office-reader-backend-render-page ((_ (eql djvu)) doc page scale rotation invert)
  (cons 'png (office-reader-djvu-dyn-render doc page scale rotation invert)))

(defun office-reader-djvu--html (body)
  "An HTML document around BODY that libxml reads as UTF-8."
  (concat "<html><head><meta charset=\"utf-8\"></head><body>\n" body "\n</body></html>"))

(defun office-reader-djvu--page-html (doc page)
  "HTML paragraphs of the text lines of PAGE of DOC."
  (mapconcat (lambda (line) (format "<p>%s</p>" (office-reader--xml-escape line)))
             (split-string (office-reader-djvu--page-text doc page) "\n" t "[ \t\r]+")
             "\n"))

(cl-defmethod office-reader-backend-page-html ((_ (eql djvu)) doc page)
  (office-reader-djvu--html (office-reader-djvu--page-html doc page)))

(cl-defmethod office-reader-backend-document-html ((_ (eql djvu)) doc)
  (let ((count (office-reader-djvu-dyn-page-count doc)))
    (office-reader-djvu--html
     (mapconcat (lambda (page)
                  (format "<h2>Page %d / %d</h2>\n%s" (1+ page) count
                          (office-reader-djvu--page-html doc page)))
                (number-sequence 0 (1- count))
                "\n"))))

(cl-defmethod office-reader-backend-text ((_ (eql djvu)) doc)
  (mapconcat (lambda (page) (office-reader-djvu--page-text doc page))
             (number-sequence 0 (1- (office-reader-djvu-dyn-page-count doc)))
             "\n"))

(cl-defmethod office-reader-backend-outline ((_ (eql djvu)) doc)
  (cl-loop for entry in (office-reader-djvu--json (office-reader-djvu-dyn-outline doc))
           when (plist-get entry :page)
           collect (list (plist-get entry :level) (plist-get entry :title) (plist-get entry :page))))

(cl-defmethod office-reader-backend-search ((_ (eql djvu)) doc query case-sensitive limit)
  (mapcar (lambda (hit)
            (let ((page (plist-get hit :page)))
              (list page (plist-get hit :text) (plist-get hit :context)
                    (mapcar (lambda (rect) (office-reader-djvu--rect-plist page rect))
                            (plist-get hit :rects)))))
          (office-reader-djvu--json
           (office-reader-djvu-dyn-search doc query case-sensitive limit))))

(defun office-reader-djvu--description (doc)
  "The module's description of DOC as a plist."
  (office-reader-djvu--json (office-reader-djvu-dyn-info doc)))

(cl-defmethod office-reader-backend-info ((_ (eql djvu)) doc)
  (let* ((info (office-reader-djvu--description doc))
         (first (car (plist-get info :pageInfo)))
         (lines nil))
    (cl-flet ((add (label value) (when value (push (format "%-12s %s" (concat label ":") value) lines))))
      (add "Title" (plist-get info :title))
      (add "Author" (plist-get info :author))
      (add "Pages" (plist-get info :pages))
      (add "Page size" (and first (format "%d x %d px, %d dpi" (plist-get first :width)
                                          (plist-get first :height) (plist-get first :dpi))))
      (add "Outline" (if (plist-get info :hasOutline) "yes" "no"))
      (add "File size" (format "%d bytes" (plist-get info :fileSize))))
    (mapconcat #'identity (nreverse lines) "\n")))

(cl-defmethod office-reader-backend-state ((_ (eql djvu)) _doc)
  (list :collapsed t))

(cl-defmethod office-reader-backend-selection-rects ((_ (eql djvu)) _doc) nil)

(cl-defmethod office-reader-backend-modified-p ((_ (eql djvu)) _doc) nil)

(cl-defmethod office-reader-backend-save ((_ (eql djvu)) _doc _file _save-format)
  (user-error "%s" (substitute-command-keys
                    "DjVu documents are view only; export the pages as PNG with \\[office-reader-export]")))

;;;; Fit and zoom

(defun office-reader-djvu--apply-fit (&optional win)
  "Scale the current page to the remembered fit in WIN."
  (when office-reader-djvu--fit
    (let ((buf (current-buffer)))
      (with-selected-window (or win (selected-window))
        (with-current-buffer buf
          (office-reader--set-scale-value (office-reader--compute-fit-scale office-reader-djvu--fit)))))))

(defun office-reader-djvu--display (win)
  "Draw the current page in WIN at the remembered fit."
  (office-reader-djvu--apply-fit win)
  (office-reader--display-page-image win))

(defun office-reader-djvu--show ()
  "Draw the current page again."
  (when (eq office-reader--view-mode 'image)
    (office-reader--redisplay))
  (force-mode-line-update))

(defun office-reader-djvu--set-fit (fit)
  "Keep FIT (a fit symbol or scale) on every page."
  (setq office-reader-djvu--fit fit)
  (office-reader-djvu--apply-fit)
  (office-reader-djvu--show))

(defun office-reader-djvu--fit-name (fit)
  "Name of FIT for messages."
  (pcase fit
    ('fit-width "width") ('fit-height "height") ('fit-page "page")
    ((pred numberp) "original size") (_ "custom zoom")))

(defun office-reader-djvu-fit-cycle ()
  "Cycle the fit: width, height, whole page, original size."
  (interactive)
  (office-reader--require-doc)
  (let* ((tail (cdr (member office-reader-djvu--fit office-reader-djvu--fit-cycle)))
         (next (or (car tail) (car office-reader-djvu--fit-cycle))))
    (office-reader-djvu--set-fit next)
    (message "Fit: %s" (office-reader-djvu--fit-name next))))

(defun office-reader-djvu-fit-width () "Fit the page width." (interactive) (office-reader--require-doc) (office-reader-djvu--set-fit 'fit-width))
(defun office-reader-djvu-fit-height () "Fit the page height." (interactive) (office-reader--require-doc) (office-reader-djvu--set-fit 'fit-height))
(defun office-reader-djvu-fit-page () "Fit the whole page." (interactive) (office-reader--require-doc) (office-reader-djvu--set-fit 'fit-page))
(defun office-reader-djvu-zoom-reset () "Show the page at its own size." (interactive) (office-reader--require-doc) (office-reader-djvu--set-fit 1.0))

(defun office-reader-djvu-zoom-in ()
  "Zoom in one step; the fit is dropped."
  (interactive)
  (setq office-reader-djvu--fit nil)
  (office-reader-zoom-in-quick))

(defun office-reader-djvu-zoom-out ()
  "Zoom out one step; the fit is dropped."
  (interactive)
  (setq office-reader-djvu--fit nil)
  (office-reader-zoom-out-quick))

(defun office-reader-djvu-wheel-zoom-in (&optional _event)
  "Zoom in with the wheel."
  (interactive)
  (setq office-reader-djvu--fit nil)
  (office-reader-set-scale (* (office-reader-current-scale) 1.1)))

(defun office-reader-djvu-wheel-zoom-out (&optional _event)
  "Zoom out with the wheel."
  (interactive)
  (setq office-reader-djvu--fit nil)
  (office-reader-set-scale (/ (office-reader-current-scale) 1.1)))

(defun office-reader-djvu-rotate-left () "Turn the view counter-clockwise." (interactive) (office-reader-rotate-ccw))
(defun office-reader-djvu-rotate-right () "Turn the view clockwise." (interactive) (office-reader-rotate-cw))
(defun office-reader-djvu-invert-pages () "Toggle inverted (dark) pages." (interactive) (office-reader-dark-mode 'toggle))

;;;; Paging

(defun office-reader-djvu--turn (n)
  "Turn N pages forward (negative: back); at the first or last page say so."
  (office-reader--require-doc)
  (let ((target (+ (office-reader-current-page) n)))
    (if (or (< target 0) (>= target office-reader--page-count))
        (message (if (> n 0) "Last page" "First page"))
      (office-reader-goto-page (1+ target)))))

(defun office-reader-djvu-next-page (&optional n)
  "Go forward N pages."
  (interactive "p")
  (office-reader-djvu--turn (or n 1)))

(defun office-reader-djvu-previous-page (&optional n)
  "Go back N pages."
  (interactive "p")
  (office-reader-djvu--turn (- (or n 1))))

(defun office-reader-djvu-page-right () "Go forward one page." (interactive) (office-reader-djvu--turn 1))
(defun office-reader-djvu-page-left () "Go back one page." (interactive) (office-reader-djvu--turn -1))
(defun office-reader-djvu-first-page () "Go to the first page." (interactive) (office-reader-goto-page 1))
(defun office-reader-djvu-last-page () "Go to the last page." (interactive) (office-reader-goto-page office-reader--page-count))

(defun office-reader-djvu-goto-page (page)
  "Go to the 1-based PAGE."
  (interactive (list (read-number (format "Go to page (1-%d): " office-reader--page-count)
                                  (1+ (office-reader-current-page)))))
  (office-reader--require-doc)
  (unless (<= 1 page office-reader--page-count)
    (user-error "No page %d (the document has %d)" page office-reader--page-count))
  (office-reader-goto-page page)
  (message "Page %d / %d" page office-reader--page-count))

(defun office-reader-djvu-scroll-forward ()
  "Scroll down the page; at its bottom turn to the next."
  (interactive)
  (let ((cur (window-vscroll nil t))
        (step (max 40 (- (window-body-height nil t) 40))))
    (when (= (set-window-vscroll nil (+ cur step) t) cur)
      (office-reader-djvu--turn 1))))

(defun office-reader-djvu-scroll-backward ()
  "Scroll up the page; at its top turn to the previous."
  (interactive)
  (let ((cur (window-vscroll nil t)))
    (if (> cur 0)
        (set-window-vscroll nil (max 0 (- cur (max 40 (- (window-body-height nil t) 40)))) t)
      (office-reader-djvu--turn -1))))

(defun office-reader-djvu-scroll-line-down ()
  "Scroll down a few lines."
  (interactive)
  (set-window-vscroll nil (+ (window-vscroll nil t) office-reader-vscroll-step) t))

(defun office-reader-djvu-scroll-line-up ()
  "Scroll up a few lines."
  (interactive)
  (set-window-vscroll nil (max 0 (- (window-vscroll nil t) office-reader-vscroll-step)) t))

(defun office-reader-djvu-scroll-left () "Scroll left." (interactive) (office-reader-scroll-left))
(defun office-reader-djvu-scroll-right () "Scroll right." (interactive) (office-reader-scroll-right))

;;;; Text layer: search, selection, copy

(defvar office-reader-djvu--last-query nil "Last text searched with `office-reader-djvu-isearch-forward'.")

(defun office-reader-djvu--find (query backward)
  "Highlight every match of QUERY and go to the first one after this page.
BACKWARD goes to the last one before it."
  (office-reader--require-doc)
  (when (string-blank-p query)
    (user-error "Empty search query"))
  (let* ((hits (office-reader-backend-search 'djvu office-reader--doc query nil office-reader-search-limit))
         (page (office-reader-current-page))
         (index (if backward
                    (or (cl-position-if (lambda (h) (< (car h) page)) hits :from-end t)
                        (1- (length hits)))
                  (or (cl-position-if (lambda (h) (>= (car h) page)) hits) 0))))
    (unless hits
      (user-error "No match for \"%s\"" query))
    (setq office-reader-djvu--last-query query
          office-reader-search--hits hits
          office-reader-search--index (1- index)
          office-reader--highlight-rects (cl-loop for hit in hits append (nth 3 hit)))
    (office-reader-search-next)))

(defun office-reader-djvu-isearch-forward (query)
  "Find QUERY: highlight every match and go to the next page holding one."
  (interactive (list (read-string "Find: " nil nil office-reader-djvu--last-query)))
  (office-reader-djvu--find query nil))

(defun office-reader-djvu-isearch-backward (query)
  "Find QUERY: highlight every match and go to the previous page holding one."
  (interactive (list (read-string "Find backward: " nil nil office-reader-djvu--last-query)))
  (office-reader-djvu--find query t))

(defun office-reader-djvu--words (page)
  "Vector of the words of 0-based PAGE; each is a plist :text :x0 :y0 :x1 :y1 :line."
  (or (gethash page office-reader-djvu--word-cache)
      (puthash page (vconcat (office-reader-djvu--json (office-reader-djvu-dyn-words office-reader--doc page)))
               office-reader-djvu--word-cache)))

(defun office-reader-djvu--nearest-word (words x y)
  "Index in WORDS of the word nearest the point X Y: the one holding it, else the closest."
  (let ((best nil) (best-d nil))
    (dotimes (i (length words))
      (let* ((w (aref words i))
             (dx (max 0 (- (plist-get w :x0) x) (- x (plist-get w :x1))))
             (dy (max 0 (- (plist-get w :y0) y) (- y (plist-get w :y1))))
             (d (+ (* dx dx) (* dy dy))))
        (when (or (null best-d) (< d best-d))
          (setq best i best-d d))))
    best))

(defun office-reader-djvu--select-between (page x0 y0 x1 y1)
  "Select the words of 0-based PAGE from the point X0 Y0 to the point X1 Y1."
  (let ((words (office-reader-djvu--words page)))
    (if (zerop (length words))
        (office-reader-djvu--clear-selection)
      (let ((a (office-reader-djvu--nearest-word words x0 y0))
            (b (office-reader-djvu--nearest-word words x1 y1)))
        (setq office-reader-djvu--selection (list page (min a b) (max a b))
              office-reader--selection-rects
              (cl-loop for i from (min a b) to (max a b)
                       for w = (aref words i)
                       collect (office-reader-djvu--rect-plist
                                page (list (plist-get w :x0) (plist-get w :y0) (plist-get w :x1) (plist-get w :y1)))))
        (office-reader-djvu--show)))))

(defun office-reader-djvu--clear-selection ()
  "Forget the selected words."
  (when office-reader-djvu--selection
    (setq office-reader-djvu--selection nil
          office-reader--selection-rects nil)
    (office-reader-djvu--show)))

(defun office-reader-djvu--selected-text ()
  "Text of the selected words on the current page, or nil."
  (pcase office-reader-djvu--selection
    (`(,page ,first ,last)
     (when (eql page (office-reader-current-page))
       (let ((words (office-reader-djvu--words page)) (out "") (line nil))
         (cl-loop for i from first to last
                  for w = (aref words i)
                  do (setq out (concat out (cond ((null line) "") ((eql line (plist-get w :line)) " ") (t "\n"))
                                       (plist-get w :text))
                           line (plist-get w :line)))
         out)))))

(defun office-reader-djvu-mouse-select (event)
  "Select the words from where EVENT pressed to where the mouse is released."
  (interactive "e")
  (office-reader--require-doc)
  (let* ((start (office-reader--event-page-coords event))
         (page (office-reader-current-page (posn-window (event-start event)))))
    (if (not start)
        (office-reader-djvu--clear-selection)
      (let ((last start))
        (track-mouse
          (let (ev)
            (while (progn (setq ev (read-event)) (mouse-movement-p ev))
              (when-let* ((xy (office-reader--event-page-coords ev)))
                (setq last xy)))
            (when-let* ((xy (and (eventp ev) (listp ev) (office-reader--event-page-coords ev))))
              (setq last xy))))
        (if (and (< (abs (- (car start) (car last))) 3) (< (abs (- (cdr start) (cdr last))) 3))
            (office-reader-djvu--clear-selection)
          (office-reader-djvu--select-between page (car start) (cdr start) (car last) (cdr last)))))))

(defun office-reader-djvu-copy ()
  "Copy the selected words, or the page text without a selection."
  (interactive)
  (office-reader--require-doc)
  (if-let* ((text (office-reader-djvu--selected-text)))
      (progn (kill-new text)
             (message "Copied %d characters" (length text)))
    (office-reader-copy-page-text)))

;;;; Thumbnails

(defun office-reader-djvu-thumbnails ()
  "Show the pages of the document as clickable thumbnails."
  (interactive)
  (office-reader--require-doc)
  (let ((src (current-buffer))
        (images (office-reader--can-display-images-p))
        (current (office-reader-current-page))
        (buf (get-buffer-create (format "*Pages of %s*" (buffer-name)))))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (office-reader-thumbnails-mode)
        (setq office-reader-thumbnails--source src)
        (dotimes (page (buffer-local-value 'office-reader--page-count src))
          (let ((start (point)))
            (insert (format "%4d " (1+ page)))
            (when images
              (insert-image (create-image
                             (with-current-buffer src
                               (office-reader-djvu-dyn-thumbnail office-reader--doc page
                                                                 office-reader-djvu-thumbnail-edge))
                             'png t)))
            (insert "\n")
            (add-text-properties start (point)
                                 (list 'office-reader-page page 'mouse-face 'highlight))
            (when (= page current)
              (add-face-text-property start (point) 'match))))
        (goto-char (point-min))
        (while (and (not (eq (get-text-property (point) 'office-reader-page) current))
                    (< (point) (point-max)))
          (goto-char (or (next-single-property-change (point) 'office-reader-page) (point-max))))))
    (pop-to-buffer buf)
    buf))

;;;; Bookmarks and position

(defun office-reader-djvu--position ()
  "Plist describing the reading position, for bookmarks and remembered places."
  (list :djvu-page (1+ (office-reader-current-page)) :fit office-reader-djvu--fit))

(defun office-reader-djvu--restore-position (position)
  "Return to POSITION, a plist `office-reader-djvu--position' made."
  (when (eq office-reader--view-mode 'image)
    (setq office-reader-djvu--fit (plist-get position :fit))
    (when-let* ((page (plist-get position :djvu-page)))
      (when (<= 1 page office-reader--page-count)
        (office-reader-goto-page page)))
    (office-reader-djvu--show)))

(defun office-reader-djvu--own-bookmarks ()
  "Alist (NAME . BOOKMARK) of the Emacs bookmarks that point into this document."
  (require 'bookmark)
  (bookmark-maybe-load-default-file)
  (let ((file (and buffer-file-name (file-truename buffer-file-name))))
    (cl-loop for mark in bookmark-alist
             when (and file (bookmark-get-filename mark)
                       (equal (file-truename (bookmark-get-filename mark)) file)
                       (eq (bookmark-prop-get mark 'handler) 'office-reader-bookmark-jump))
             collect (cons (car mark) mark))))

(defun office-reader-djvu-bookmark-set ()
  "Bookmark the current page without asking for a name."
  (interactive)
  (office-reader--require-doc)
  (require 'bookmark)
  (let ((page (1+ (office-reader-current-page))))
    (bookmark-set (format "%s p.%d" (file-name-nondirectory buffer-file-name) page))
    (message "Bookmarked page %d" page)))

(defun office-reader-djvu-bookmark-list ()
  "Jump to one of this document's bookmarks."
  (interactive)
  (let ((marks (or (office-reader-djvu--own-bookmarks)
                   (user-error "No bookmarks in this document (Ctrl+M sets one)"))))
    (bookmark-jump (completing-read "Bookmark: " (mapcar #'car marks) nil t))))

(defun office-reader-djvu-bookmark-jump ()
  "Jump to any Emacs bookmark."
  (interactive)
  (office-reader-bookmark-jump-command))

;;;; Window commands

(defun office-reader-djvu-fullscreen ()
  "Toggle full screen for the frame."
  (interactive)
  (let ((on (not (eq (frame-parameter nil 'fullscreen) 'fullboth))))
    (set-frame-parameter nil 'fullscreen (and on 'fullboth))
    (message "Full screen: %s" (if on "on" "off"))))

(defun office-reader-djvu-toggle-toolbar ()
  "Show or hide the tool strip."
  (interactive)
  (setq-local office-reader-tool-strip (not office-reader-tool-strip))
  (force-mode-line-update)
  (message "Tool strip: %s" (if office-reader-tool-strip "shown" "hidden")))

(defun office-reader-djvu-quit-window ()
  "Leave the document's window."
  (interactive)
  (quit-window))

(defun office-reader-djvu-options ()
  "Customize the DjVu viewer."
  (interactive)
  (customize-group 'office-reader-djvu))

;;;; Mode

(defun office-reader-djvu--context-target ()
  "Context target of the DjVu buffer."
  'page)

(defvar-keymap office-reader-djvu-mode-map
  :doc "User bindings for DjVu view mode; they take precedence over generated keys."
  "<down-mouse-1>" #'office-reader-djvu-mouse-select
  "C-<wheel-up>" #'office-reader-djvu-wheel-zoom-in
  "C-<wheel-down>" #'office-reader-djvu-wheel-zoom-out)

(defvar-keymap office-reader-djvu-edit-map
  :doc "Bindings of the edit map; DjVu cannot be edited, so it is never active."
  :parent office-reader-djvu-mode-map)

(defun office-reader-djvu--load-hook ()
  "Finish setting a freshly loaded document up: fit and display function."
  (when office-reader--doc
    (setq office-reader-djvu--fit office-reader-djvu-default-fit)
    (setq-local office-reader-display-function #'office-reader-djvu--display)
    (office-reader-djvu--apply-fit)
    (office-reader--redisplay)))

;;;###autoload
(define-derived-mode office-reader-djvu-mode office-reader-mode "DjVu"
  "Major mode for DjVu documents (view only).
Pages turn with \\[office-reader-djvu-next-page] and
\\[office-reader-djvu-previous-page]; \\[office-reader-djvu-isearch-forward]
searches the text layer, and dragging the mouse over the page selects words
that \\[office-reader-djvu-copy] copies.  \\[office-reader-export] writes the
pages as PNG images.  Keys, menus and the context menu come from
command-map/djvu.eld; `office-reader-djvu-mode-map' holds user bindings that
win over them."
  (setq-local office-reader-context-target-function #'office-reader-djvu--context-target)
  (setq-local office-reader-position-function #'office-reader-djvu--position)
  (setq-local office-reader-restore-position-function #'office-reader-djvu--restore-position)
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'djvu)))
    (office-reader-setup 'djvu
                         (make-composed-keymap office-reader-djvu-mode-map view)
                         (make-composed-keymap office-reader-djvu-edit-map edit)))
  (office-reader-djvu--load-hook))

(defun office-reader-djvu-download-module ()
  "Download the prebuilt DjVu module."
  (interactive)
  (office-reader-download-module 'djvu))

(defun office-reader-djvu-build-module ()
  "Build the DjVu module from source."
  (interactive)
  (office-reader-build-module 'djvu))

(provide 'office-reader-djvu)
;;; office-reader-djvu.el ends here
