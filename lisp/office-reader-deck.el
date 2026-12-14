;;; office-reader-deck.el --- PPTX presentation view and edit mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-deck-mode' shows presentations (.pptx; legacy .ppt/.pps
;; read-only) with the deckcraft engine (module `office-reader-deck-dyn').
;;
;; - Slide view (default): the current slide fills the window, like
;;   doc-view.  \\[office-reader-deck-toggle-layout] switches to the deck
;;   layout: a thumbnail strip with sections on the left, the slide, and the
;;   speaker notes below.  `office-reader-deck-initial-view' picks the first.
;; - Edit mode (\\[office-reader-toggle-read-only]): mouse gestures go to the
;;   engine (select, move and resize shapes, place the caret), typed text and
;;   keys go to the engine, the caret and selected shapes are drawn over the
;;   slide.  Tab cycles shapes, arrows nudge them.  Notes edit in the notes
;;   window; thumbnails reorder by dragging or with M-up / M-down.
;; - F5 / S-F5 present the deck full screen with PowerPoint's show keys
;;   (the `:show' layer of command-map/deck.eld).
;;
;; Engine commands of command-map/deck.eld run through `office-reader-execute'
;; and the backend methods below; every backend call that changes the deck
;; resynchronises the slide, the panes and the modified flag.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'face-remap)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)
(require 'office-reader-deck-dialogs)
(require 'office-reader-deck-overlay)
(require 'office-reader-deck-present)

(declare-function office-reader-deck-dyn-open "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-new "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-set-recovery-dir "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-count "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-size "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-sections "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-notes "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-slide-text "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-current-slide "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-goto-slide "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-set-edit-view "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-render-slide "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-thumbnail "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-render-layout "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-masters "office-reader-deck-dyn")
(declare-function office-reader-deck-panes-refresh "office-reader-deck-panes")
(declare-function office-reader-deck-panes-kill "office-reader-deck-panes")
(declare-function office-reader-deck-dyn-hit-test "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-shape-rect "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-selection "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-pointer "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-key "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-type-text "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-caret-rect "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-execute "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-query "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-commands "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-undo "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-redo "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-modified-p "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-save "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-save-async "office-reader-deck-dyn")
(declare-function office-reader-deck-dyn-save-commit "office-reader-deck-dyn")


(defgroup office-reader-deck nil
  "Presentation (PPTX) mode of office-reader."
  :group 'office-reader
  :prefix "office-reader-deck-")

(defcustom office-reader-deck-initial-view 'slide
  "Layout a presentation opens in.
`slide' fills the window with the current slide; `deck' shows the
thumbnail strip, the slide and the speaker notes."
  :type '(choice (const :tag "Full-frame slide" slide)
                 (const :tag "Thumbnails, slide and notes" deck)))

(defcustom office-reader-deck-thumbnails-width 30
  "Width in columns of the thumbnail window of the deck layout."
  :type 'integer)

(defcustom office-reader-deck-notes-height 8
  "Height in lines of the notes window of the deck layout."
  :type 'integer)

(defcustom office-reader-deck-thumbnail-pixels 160
  "Width in pixels of slide thumbnails."
  :type 'integer)

(defcustom office-reader-deck-zoom-step 1.25
  "Factor one zoom step changes the slide size by."
  :type 'number)

(defcustom office-reader-deck-show-new-frame t
  "Present slide shows in a new full-screen frame on graphic displays."
  :type 'boolean)

(defcustom office-reader-deck-pen-color "#e53935"
  "Colour of slide show pen strokes."
  :type 'color)

(defcustom office-reader-deck-highlighter-color "#ffe600"
  "Colour of the slide show highlighter."
  :type 'color)

(defcustom office-reader-deck-selection-color "#1a73e8"
  "Colour of the outline and handles of selected shapes."
  :type 'color)

(defconst office-reader-deck--px-per-pt (/ 4.0 3.0)
  "Reference pixels per slide point (96 dpi).")

;;;; Buffer state

(defvar-local office-reader-deck--ref-width 1280
  "Width in pixels of the reference rendering all engine coordinates use.")
(defvar-local office-reader-deck--display-width nil
  "Displayed width in pixels of the slide image, or nil in text view.")
(defvar-local office-reader-deck--renders nil "Slide PNGs by (SLIDE WIDTH EDIT).")
(defvar-local office-reader-deck--thumbs nil "Thumbnail PNGs by slide index.")
(defvar-local office-reader-deck--layout 'slide "`slide' or `deck'.")
(defvar-local office-reader-deck--layout-pending nil
  "Non-nil until the deck layout is laid out in a window showing the deck.")
(defvar-local office-reader-deck--zoom 1.0 "Slide size relative to fitting the window.")
(defvar-local office-reader-deck--thumbnails-buffer nil "Thumbnail buffer of this deck.")
(defvar-local office-reader-deck--notes-buffer nil "Notes buffer of this deck.")
(defvar-local office-reader-deck--source nil "Deck buffer of a thumbnails, notes or show buffer.")
(defvar-local office-reader-deck--last-copy nil "Text of the last engine copy.")
(defvar-local office-reader-deck--hidden-cache 'unknown
  "Indices of the hidden slides as of the last engine change, or `unknown'.")
(defvar-local office-reader-deck--folded nil
  "Names of the sections folded in the thumbnail pane.")

;;;; Engine glue

(defun office-reader-deck--doc ()
  "The deck of the current buffer; signal when there is none."
  (or office-reader--doc (user-error "No presentation in this buffer")))

(defun office-reader-deck--json (string)
  "Parse the engine JSON STRING into Lisp data."
  (office-reader--parse-json string))

(defun office-reader-deck--exec (id &optional params)
  "Run engine command ID with PARAMS (a plist) and return its parsed result.
The UI requests the last command queued stay queued, so reading the deck
to draw it after a command never drops the dialog that command asked for."
  (office-reader-deck--json
   (office-reader-deck-dyn-query (office-reader-deck--doc) id
                                   (if params (json-serialize params) "{}"))))

(defun office-reader-deck--current ()
  "Index of the engine's current slide."
  (office-reader-deck-dyn-current-slide (office-reader-deck--doc)))

(defun office-reader-deck--caret-rect ()
  "Caret line (X1 Y1 X2 Y2) in reference pixels while editing text, else nil."
  (office-reader-deck-dyn-caret-rect (office-reader-deck--doc) office-reader-deck--ref-width))

(defun office-reader-deck--selected-ids ()
  "Ids of the selected shapes."
  (append (plist-get (office-reader-deck-dyn-selection (office-reader-deck--doc)) :shapes) nil))

(defun office-reader-deck--editing-text-p ()
  "Non-nil while the engine edits text in a shape."
  (plist-get (office-reader-deck-dyn-selection (office-reader-deck--doc)) :text))

(defun office-reader-deck--legacy-file-p (&optional file)
  "Non-nil when FILE (default: the visited file) is a binary .ppt/.pps deck."
  (let ((name (or file buffer-file-name)))
    (and name (member (downcase (or (file-name-extension name) "")) '("ppt" "pps" "pot")))))

(defun office-reader-deck-current-slide ()
  "Index of the slide the deck buffer shows."
  office-reader--current-page)

(defun office-reader-deck--set-current (index)
  "Record INDEX as the shown slide in every window showing this buffer."
  (setq office-reader--current-page index)
  (dolist (win (get-buffer-window-list (current-buffer) nil t))
    (office-reader--set-window-param win 'office-reader-page index)))

(defun office-reader-deck--sync (&optional structural)
  "Follow the engine after a change: slide, panes, modified flag, display.
STRUCTURAL non-nil means any slide may have changed, else only the current one."
  (let ((doc (office-reader-deck--doc)))
    (setq office-reader--page-count (office-reader-deck-dyn-slide-count doc)
          office-reader-deck--hidden-cache 'unknown)
    (office-reader-deck--set-current (office-reader-deck--current))
    (clrhash office-reader-deck--renders)
    (if structural
        (clrhash office-reader-deck--thumbs)
      (remhash office-reader--current-page office-reader-deck--thumbs))
    (set-buffer-modified-p (office-reader-deck-dyn-modified-p doc))
    (office-reader-deck--redisplay)
    (office-reader-deck--refresh-panes structural)))

(defun office-reader-deck--state ()
  "Caret, selection and history plist in the shape core's edit state uses."
  (let* ((doc (office-reader-deck--doc))
         (caret (office-reader-deck--caret-rect))
         (commands (office-reader-deck--json (office-reader-deck-dyn-commands doc)))
         (enabled (lambda (id)
                    (plist-get (cl-find id commands :key (lambda (c) (plist-get c :id))
                                        :test #'equal)
                               :enabled))))
    (list :collapsed (not (office-reader-deck--selected-ids))
          :caret (and caret (list :page (office-reader-deck--current)
                                  :x (nth 0 caret) :y (nth 1 caret)
                                  :height (- (nth 3 caret) (nth 1 caret))))
          :canUndo (funcall enabled "edit.undo")
          :canRedo (funcall enabled "edit.redo")
          :pageCount (office-reader-deck-dyn-slide-count doc))))

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql deck)) file _password)
  (office-reader-deck-dyn-open (expand-file-name file)))
(cl-defmethod office-reader-backend-page-count ((_ (eql deck)) doc)
  (office-reader-deck-dyn-slide-count doc))
(cl-defmethod office-reader-backend-page-size ((_ (eql deck)) doc _page)
  (let ((size (office-reader-deck-dyn-slide-size doc)))
    (cons (* office-reader-deck--px-per-pt (car size))
          (* office-reader-deck--px-per-pt (cdr size)))))
(cl-defmethod office-reader-backend-render-page ((_ (eql deck)) doc page scale rotation invert)
  (let ((width (car (office-reader-backend-page-size 'deck doc page))))
    (cons 'png (office-reader-deck-dyn-render-slide doc page (max 16 (round (* width scale)))
                                                    rotation invert))))
(cl-defmethod office-reader-backend-page-html ((_ (eql deck)) doc page)
  (office-reader-deck--slide-html doc page))
(cl-defmethod office-reader-backend-document-html ((_ (eql deck)) doc)
  (let ((count (office-reader-deck-dyn-slide-count doc)))
    (mapconcat (lambda (i) (concat (format "<h1>Page %d / %d</h1>" (1+ i) count)
                                   (office-reader-deck--slide-html doc i)))
               (number-sequence 0 (1- count)) "\n")))
(cl-defmethod office-reader-backend-text ((_ (eql deck)) doc)
  (mapconcat (lambda (i) (office-reader-deck-dyn-slide-text doc i))
             (number-sequence 0 (1- (office-reader-deck-dyn-slide-count doc))) "\n\n"))
(cl-defmethod office-reader-backend-outline ((_ (eql deck)) doc)
  (office-reader-deck--outline doc))
(cl-defmethod office-reader-backend-search ((_ (eql deck)) doc query case-sensitive limit)
  (office-reader-deck--search doc query case-sensitive limit))
(cl-defmethod office-reader-backend-info ((_ (eql deck)) doc)
  (with-temp-buffer
    (insert (office-reader-deck-dyn-execute doc "file.info" "{}"))
    (json-pretty-print-buffer)
    (buffer-string)))
(cl-defmethod office-reader-backend-editable-p ((_ (eql deck)) _doc)
  (not (office-reader-deck--legacy-file-p)))
(cl-defmethod office-reader-backend-state ((_ (eql deck)) _doc)
  (office-reader-deck--state))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql deck)) doc)
  (let ((page (office-reader-deck-dyn-current-slide doc)))
    (delq nil (mapcar (lambda (id)
                        (when-let* ((r (office-reader-deck-dyn-shape-rect
                                        doc id office-reader-deck--ref-width)))
                          (list :page page :bounds (list :x (nth 0 r) :y (nth 1 r)
                                                         :width (nth 2 r) :height (nth 3 r)))))
                      (office-reader-deck--selected-ids)))))
(cl-defmethod office-reader-backend-insert-text ((_ (eql deck)) doc text)
  (office-reader-deck-dyn-type-text doc text)
  (office-reader-deck--sync)
  (office-reader-deck--state))
(cl-defmethod office-reader-backend-execute ((_ (eql deck)) doc id params)
  (let ((result (office-reader-deck--json
                 (office-reader-deck-dyn-execute doc id (if params (json-serialize params) "{}")))))
    (office-reader-deck--sync t)
    (append (and (consp result) (plist-get result :text)
                 (list :text (setq office-reader-deck--last-copy (plist-get result :text))))
            (list :changedPages (number-sequence 0 (1- office-reader--page-count))
                  :result result)
            (office-reader-deck--state))))
(cl-defmethod office-reader-backend-ui-requests ((_ (eql deck)) doc)
  (office-reader-deck--json (office-reader-deck-dyn-take-ui-requests doc)))
(cl-defmethod office-reader-backend-command-enabled ((_ (eql deck)) doc)
  (office-reader-enabled-table (office-reader-deck--json (office-reader-deck-dyn-commands doc))))
(cl-defmethod office-reader-backend-toggle-source ((_ (eql deck)) doc)
  (office-reader-deck--json (office-reader-deck-dyn-execute doc "format.state" "{}")))
(cl-defmethod office-reader-backend-undo ((_ (eql deck)) doc)
  (office-reader-deck-dyn-undo doc)
  (office-reader-deck--sync t)
  (office-reader-deck--state))
(cl-defmethod office-reader-backend-redo ((_ (eql deck)) doc)
  (office-reader-deck-dyn-redo doc)
  (office-reader-deck--sync t)
  (office-reader-deck--state))
(cl-defmethod office-reader-backend-undo-history ((_ (eql deck)) _doc)
  nil)
(cl-defmethod office-reader-backend-modified-p ((_ (eql deck)) doc)
  (office-reader-deck-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql deck)) doc file _save-format)
  (let ((target (if (file-name-extension file) file (or buffer-file-name file))))
    (when (office-reader-deck--legacy-file-p target)
      (user-error "office-reader: cannot write %s; save as .pptx with C-x C-w"
                  (file-name-nondirectory target))))
  (office-reader-deck-dyn-save doc (expand-file-name file))
  (office-reader-deck--refresh-modeline))
(cl-defmethod office-reader-backend-async-save-p ((_ (eql deck)) file)
  (equal (downcase (or (file-name-extension file) "")) "pptx"))
(cl-defmethod office-reader-backend-save-async ((_ (eql deck)) doc file _save-format)
  (when-let* ((id (office-reader-deck-dyn-save-async doc (expand-file-name file))))
    (cons id (lambda ()
               (office-reader-deck-dyn-save-commit doc id)
               (office-reader-deck--refresh-modeline)))))
(cl-defmethod office-reader-backend-save-format ((_ (eql deck)) _file)
  "pptx")

(defun office-reader-deck--escape-html (string)
  "STRING escaped for HTML text."
  (replace-regexp-in-string "[&<>]" (lambda (c) (pcase c ("&" "&amp;") ("<" "&lt;") (_ "&gt;")))
                            string t t))

(defun office-reader-deck--slide-html (doc i)
  "HTML of slide I of DOC: its shapes' text, then the speaker notes."
  (let ((notes (office-reader-deck-dyn-notes doc i)))
    (concat (mapconcat (lambda (line) (format "<p>%s</p>" (office-reader-deck--escape-html line)))
                       (split-string (office-reader-deck-dyn-slide-text doc i) "\n" t) "\n")
            (if (string-empty-p notes)
                ""
              (format "\n<h3>Notes</h3>\n<p>%s</p>" (office-reader-deck--escape-html notes))))))

(defun office-reader-deck--title (doc i)
  "Title of slide I of DOC: the first line of its text."
  (or (car (split-string (office-reader-deck-dyn-slide-text doc i) "\n" t)) ""))

(defun office-reader-deck--outline (doc)
  "Sections (level 1) and slides (level 2) of DOC as (LEVEL TITLE PAGE)."
  (let ((sections (append (office-reader-deck-dyn-sections doc) nil))
        (slides (lambda (indices)
                  (mapcar (lambda (i) (list 2 (format "%d. %s" (1+ i) (office-reader-deck--title doc i)) i))
                          indices))))
    (if sections
        (cl-loop for section in sections
                 for indices = (append (plist-get section :slides) nil)
                 when indices
                 collect (list 1 (plist-get section :name) (car indices))
                 and append (funcall slides indices))
      (funcall slides (number-sequence 0 (1- (office-reader-deck-dyn-slide-count doc)))))))

(defun office-reader-deck--search (doc query case-sensitive limit)
  "Lines of slide text and notes of DOC matching QUERY: (PAGE TEXT CONTEXT)."
  (let ((case-fold-search (not case-sensitive))
        (regexp (regexp-quote query))
        hits)
    (catch 'full
      (dotimes (i (office-reader-deck-dyn-slide-count doc))
        (dolist (line (split-string (concat (office-reader-deck-dyn-slide-text doc i) "\n"
                                            (office-reader-deck-dyn-notes doc i))
                                    "\n" t))
          (when (string-match regexp line)
            (push (list i (match-string 0 line) line) hits)
            (when (>= (length hits) limit)
              (throw 'full nil))))))
    (nreverse hits)))

;;;; Slide display

(defun office-reader-deck--main-window ()
  "A window showing this deck buffer, or nil."
  (get-buffer-window (current-buffer) t))

(defun office-reader-deck--fit-width (window)
  "Displayed slide width in pixels that fits WINDOW, times the zoom."
  (let* ((edges (window-inside-pixel-edges window))
         (win-w (max 100 (- (nth 2 edges) (nth 0 edges) 8)))
         (win-h (max 60 (- (nth 3 edges) (nth 1 edges) 8)))
         (size (office-reader-deck-dyn-slide-size (office-reader-deck--doc)))
         (aspect (/ (float (car size)) (max 1.0 (cdr size)))))
    (max 64 (round (* office-reader-deck--zoom (min win-w (* win-h aspect)))))))

(defun office-reader-deck--view-target ()
  "The engine's edit target: (:kind \"slides\"), or a master or layout in master view."
  (plist-get (office-reader-deck-dyn-selection (office-reader-deck--doc)) :target))

(defun office-reader-deck--master-view-p (&optional target)
  "Non-nil when TARGET (default the engine's) is a slide master or layout being edited."
  (member (plist-get (or target (office-reader-deck--view-target)) :kind) '("master" "layout")))

(defun office-reader-deck--render (index width)
  "PNG of slide INDEX WIDTH pixels wide in the current look, cached.
In master view it is the master or layout being edited instead."
  (let* ((edit (not buffer-read-only))
         (target (office-reader-deck--view-target))
         (key (list index width edit office-reader--dark-p target)))
    (or (gethash key office-reader-deck--renders)
        (puthash key
                 (if (office-reader-deck--master-view-p target)
                     (office-reader-deck-dyn-render-layout
                      (office-reader-deck--doc) (or (plist-get target :master) 0)
                      (and (equal (plist-get target :kind) "layout") (plist-get target :layout))
                      width 0 office-reader--dark-p)
                   (office-reader-deck-dyn-render-slide (office-reader-deck--doc) index width
                                                        0 office-reader--dark-p))
                 office-reader-deck--renders))))

(defun office-reader-deck--svg-escape (string)
  "STRING escaped for SVG text."
  (replace-regexp-in-string "[&<>\"]" (lambda (c) (pcase c ("&" "&amp;") ("<" "&lt;")
                                                     (">" "&gt;") (_ "&quot;")))
                            string t t))

(defun office-reader-deck--stroke-svg (stroke f)
  "SVG of ink STROKE, scaled by F.
A stroke is a polyline of (X . Y) points drawn with the pen, or (TOOL . POINTS)
with TOOL `highlighter' (wide, translucent) or `laser' (a dot at the last point)."
  (let ((tool (and (symbolp (car stroke)) (car stroke)))
        (points (if (symbolp (car stroke)) (cdr stroke) stroke)))
    (pcase tool
      ('laser
       (format "<circle class=\"laser\" cx=\"%.1f\" cy=\"%.1f\" r=\"%.1f\" fill=\"#ff1a1a\" fill-opacity=\"0.85\" stroke=\"#ffffff\" stroke-opacity=\"0.5\" stroke-width=\"3\"/>"
               (* f (car (car (last points)))) (* f (cdr (car (last points)))) (* f 9)))
      (_
       (format "<polyline class=\"%s\" fill=\"none\" stroke=\"%s\" stroke-width=\"%.1f\" stroke-linecap=\"round\" stroke-linejoin=\"round\"%s points=\"%s\"/>"
               (if tool "highlight" "ink")
               (if tool office-reader-deck-highlighter-color
                 (office-reader-deck--svg-escape office-reader-deck-pen-color))
               (if tool (* f 22) 3)
               (if tool " stroke-opacity=\"0.4\"" "")
               (mapconcat (lambda (p) (format "%.1f,%.1f" (* f (car p)) (* f (cdr p)))) points " "))))))

(defun office-reader-deck-overlay-svg (png width height factor rects caret &optional strokes
                                        layers decorations)
  "SVG of slide PNG (WIDTH x HEIGHT pixels) with edit and ink layers.
FACTOR converts reference pixels to image pixels.  RECTS are selected
shape boxes (X Y W H) outlined with resize handles, CARET is the caret
line (X1 Y1 X2 Y2) or nil, STROKES are pen polylines (lists of (X . Y)).
LAYERS is a function of FACTOR giving SVG drawn over the slide (guides,
rulers), DECORATIONS are the comment markers and annotations."
  (let ((parts nil)
        (f factor))
    (push (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">"
                  width height width height)
          parts)
    (push (format "<image x=\"0\" y=\"0\" width=\"%d\" height=\"%d\" xlink:href=\"data:image/png;base64,%s\"/>"
                  width height (base64-encode-string png t))
          parts)
    (when layers
      (push (funcall layers f) parts))
    (when decorations
      (push (office-reader--decoration-svg decorations f) parts))
    (push "<g class=\"selection\">" parts)
    (dolist (r rects)
      (pcase-let ((`(,x ,y ,w ,h) (mapcar (lambda (v) (* f v)) r)))
        (push (format "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"none\" stroke=\"%s\" stroke-width=\"1.5\"/>"
                      x y w h office-reader-deck-selection-color)
              parts)
        (dolist (handle (list (cons x y) (cons (+ x (/ w 2)) y) (cons (+ x w) y)
                              (cons (+ x w) (+ y (/ h 2))) (cons (+ x w) (+ y h))
                              (cons (+ x (/ w 2)) (+ y h)) (cons x (+ y h)) (cons x (+ y (/ h 2)))))
          (push (format "<rect x=\"%.1f\" y=\"%.1f\" width=\"6\" height=\"6\" fill=\"white\" stroke=\"%s\"/>"
                        (- (car handle) 3) (- (cdr handle) 3) office-reader-deck-selection-color)
                parts))))
    (push "</g>" parts)
    (when caret
      (pcase-let ((`(,x1 ,y1 ,x2 ,y2) (mapcar (lambda (v) (* f v)) caret)))
        (push (format "<line class=\"caret\" x1=\"%.1f\" y1=\"%.1f\" x2=\"%.1f\" y2=\"%.1f\" stroke=\"%s\" stroke-width=\"2\"/>"
                      x1 y1 x2 y2 office-reader-caret-color)
              parts)))
    (dolist (stroke strokes)
      (push (office-reader-deck--stroke-svg stroke f) parts))
    (push "</svg>" parts)
    (apply #'concat (nreverse parts))))

(defun office-reader-deck--image-spec (png backing &optional rects caret strokes layers decorations)
  "Image descriptor of slide PNG rendered BACKING times the displayed size.
RECTS, CARET, STROKES, LAYERS and DECORATIONS are drawn over it when SVG is
available; decorations with a note show it on hover."
  (let* ((size (office-reader--png-size png))
         (factor (/ (float (car size)) office-reader-deck--ref-width)))
    (if (and (or rects caret strokes layers decorations) (image-type-available-p 'svg))
        (append (list 'image :type 'svg :ascent 'center :scale (/ 1.0 backing)
                      :data (office-reader-deck-overlay-svg png (car size) (cdr size) factor
                                                            rects caret strokes layers decorations))
                (and decorations
                     (when-let* ((map (office-reader--decoration-map decorations factor backing)))
                       (list :map map))))
      (list 'image :type 'png :ascent 'center :scale (/ 1.0 backing) :data png))))

(defun office-reader-deck--selection-boxes ()
  "Boxes (X Y W H) of the selected shapes in reference pixels."
  (let ((doc (office-reader-deck--doc)))
    (delq nil (mapcar (lambda (id) (office-reader-deck-dyn-shape-rect doc id office-reader-deck--ref-width))
                      (office-reader-deck--selected-ids)))))

(defun office-reader-deck--text-view (index)
  "Slide INDEX as text: number, shape text and notes."
  (let* ((doc (office-reader-deck--doc))
         (notes (office-reader-deck-dyn-notes doc index)))
    (concat (propertize (format "Slide %d / %d\n\n" (1+ index) office-reader--page-count)
                        'face 'bold)
            (office-reader-deck-dyn-slide-text doc index) "\n"
            (if (string-empty-p notes)
                ""
              (concat "\n" (propertize "Notes\n" 'face 'italic) notes "\n")))))

(defun office-reader-deck--redisplay ()
  "Draw the current slide in the deck buffer."
  (let* ((inhibit-read-only t)
         (modified (buffer-modified-p))
         (index office-reader--current-page)
         (win (or (office-reader-deck--main-window) (selected-window))))
    (erase-buffer)
    (setq office-reader-deck--decorations (office-reader-deck-overlay--decorations index))
    (if (not (office-reader--can-display-images-p))
        (progn (setq office-reader-deck--display-width nil)
               (insert (office-reader-deck--text-view index)))
      (let* ((backing (office-reader--backing-scale win))
             (width (office-reader-deck--fit-width win))
             (png (office-reader-deck--render index (round (* width backing))))
             (editing (not buffer-read-only))
             (decorations office-reader-deck--decorations))
        (setq office-reader-deck--display-width width)
        (insert (propertize " " 'display
                            (office-reader-deck--image-spec
                             png backing
                             (and editing (office-reader-deck--selection-boxes))
                             (and editing (office-reader-deck--caret-rect))
                             nil
                             (and editing (office-reader-deck-overlay--layers
                                           (office-reader-deck-dyn-slide-size
                                            (office-reader-deck--doc))))
                             decorations)
                            'pointer 'arrow))))
    (goto-char (point-min))
    (set-buffer-modified-p modified)
    (office-reader-deck--refresh-modeline)))

(defun office-reader-deck--refresh-modeline ()
  "Update the mode line of the deck buffer."
  (force-mode-line-update))

(defun office-reader-deck--mode-line ()
  "Mode-line position: slide number, clickable zoom and read/edit state."
  (concat (if (and office-reader--doc (office-reader-deck--master-view-p))
              (let ((target (office-reader-deck--view-target)))
                (format " %s " (if (equal (plist-get target :kind) "layout")
                                   (format "Layout %d" (1+ (plist-get target :layout)))
                                 "Master")))
            (format " Slide %d/%d " (1+ office-reader--current-page) (max 1 office-reader--page-count)))
          (propertize (format "%d%%" (round (* 100 office-reader-deck--zoom)))
                      'local-map (let ((map (make-sparse-keymap)))
                                   (define-key map [mode-line mouse-1] #'office-reader-deck-zoom-set)
                                   map)
                      'mouse-face 'mode-line-highlight
                      'help-echo "mouse-1: set the zoom")
          (format "[%s]" (if buffer-read-only "RO" "EDIT"))))

(defun office-reader-deck--window-size-change (_window)
  "Refit the slide after its window changed size."
  (when (and office-reader--doc office-reader-deck--display-width)
    (office-reader-deck--redisplay)))

(defun office-reader-deck--window-buffer-change (window)
  "Lay out the deck layout the first time the buffer shows in WINDOW."
  (when (and (window-live-p window) (eq (window-buffer window) (current-buffer)))
    (office-reader--set-window-param window 'office-reader-page office-reader--current-page))
  (when (and office-reader-deck--layout-pending (window-live-p window)
             (eq (window-buffer window) (current-buffer)))
    (setq office-reader-deck--layout-pending nil)
    (with-selected-window window
      (office-reader-deck--show-deck-layout))))

;;;; Recovery

(defcustom office-reader-deck-recovery-directory
  (locate-user-emacs-file "office-reader/deck-recovery/")
  "Folder where edited presentations are saved for recovery after a crash."
  :type 'directory :group 'office-reader)

(defcustom office-reader-deck-recovery-interval 30
  "Seconds of idle time after which an edited presentation is saved for recovery."
  :type 'number :group 'office-reader)

(defvar-local office-reader-deck--recovery-timer nil
  "Repeating idle timer that saves the edited presentation for recovery.")

(defun office-reader-deck--autosave (buffer)
  "Save BUFFER's presentation for recovery when it is being edited and modified."
  (when (and (buffer-live-p buffer) (buffer-local-value 'office-reader--doc buffer))
    (with-current-buffer buffer
      (when (and (not buffer-read-only) (buffer-modified-p))
        (condition-case err
            (office-reader-deck-dyn-execute office-reader--doc "file.recovery.save" "{}")
          (rust-error (message "office-reader: recovery save failed: %s"
                               (error-message-string err))))))))

(defun office-reader-deck--enable-recovery ()
  "Give the engine its recovery folder and save for recovery while idle."
  (office-reader-deck-dyn-set-recovery-dir
   office-reader--doc (expand-file-name office-reader-deck-recovery-directory))
  (unless (timerp office-reader-deck--recovery-timer)
    (setq office-reader-deck--recovery-timer
          (run-with-idle-timer office-reader-deck-recovery-interval t
                               #'office-reader-deck--autosave (current-buffer)))
    (add-hook 'kill-buffer-hook
              (lambda () (when (timerp office-reader-deck--recovery-timer)
                           (cancel-timer office-reader-deck--recovery-timer)))
              nil t)))

;;;; Loading

(defun office-reader-deck--load ()
  "Open the visited presentation and show its first slide."
  (let ((file (buffer-file-name)))
    (unless (and file (file-exists-p file))
      (user-error "Buffer is not visiting an existing file"))
    (setq office-reader--doc (office-reader-deck-dyn-open (file-truename file))
          office-reader--cache (office-reader--cache-create)
          office-reader--edit-state nil
          office-reader--selection-rects nil
          office-reader-deck--renders (make-hash-table :test #'equal)
          office-reader-deck--thumbs (make-hash-table)
          office-reader-deck--ref-width
          (round (* office-reader-deck--px-per-pt
                    (car (office-reader-deck-dyn-slide-size office-reader--doc)))))
    (setq office-reader--page-count (office-reader-deck-dyn-slide-count office-reader--doc))
    (office-reader-deck--set-current 0)
    (setq buffer-read-only t)
    (office-reader-deck-dyn-set-edit-view office-reader--doc nil)
    (set-buffer-modified-p nil)
    (office-reader--install-keymap)
    (office-reader-deck--enable-recovery)
    (office-reader-deck--redisplay)
    (office-reader-deck--refresh-panes t)))

(defun office-reader-deck--dark-changed ()
  "Draw the slides and thumbnails again after the dark view was switched."
  (clrhash office-reader-deck--renders)
  (clrhash office-reader-deck--thumbs)
  (office-reader-deck--redisplay)
  (office-reader-deck--refresh-panes t))

(defun office-reader-deck--revert-buffer (_ignore-auto noconfirm)
  "Reload the presentation from disk."
  (when (office-reader--confirm-revert noconfirm)
    (office-reader-deck--load)))

(defun office-reader-deck-revert ()
  "Reload the presentation from disk, discarding unsaved edits after confirmation."
  (interactive)
  (revert-buffer nil (not (buffer-modified-p))))

(defun office-reader-deck--after-read-only ()
  "Switch the engine look and the panes between viewing and editing."
  (when office-reader--doc
    (office-reader-deck-dyn-set-edit-view office-reader--doc (not buffer-read-only))
    (unless buffer-read-only
      (office-reader-deck-dyn-goto-slide office-reader--doc office-reader--current-page))
    (clrhash office-reader-deck--renders)
    (office-reader-deck--redisplay)
    (office-reader-deck--refresh-panes nil)))

;;;; Navigation

(defun office-reader-deck-goto (index)
  "Show slide INDEX (0-based, clamped) and make it the engine's current slide."
  (let* ((doc (office-reader-deck--doc))
         (i (max 0 (min index (1- office-reader--page-count)))))
    (unless (= i (office-reader-deck-dyn-current-slide doc))
      (office-reader-deck-dyn-goto-slide doc i))
    (office-reader-deck--set-current i)
    (office-reader-deck--redisplay)
    (office-reader-deck--refresh-panes nil)
    (message "Slide %d / %d" (1+ i) office-reader--page-count)
    i))

(defun office-reader-deck-next-slide (&optional n)
  "Show the slide N (default 1) after the current one."
  (interactive "p")
  (office-reader-deck-goto (+ office-reader--current-page (or n 1))))

(defun office-reader-deck-prev-slide (&optional n)
  "Show the slide N (default 1) before the current one."
  (interactive "p")
  (office-reader-deck-goto (- office-reader--current-page (or n 1))))

(defun office-reader-deck-first-slide ()
  "Show the first slide."
  (interactive)
  (office-reader-deck-goto 0))

(defun office-reader-deck-last-slide ()
  "Show the last slide."
  (interactive)
  (office-reader-deck-goto (1- office-reader--page-count)))

(defun office-reader-deck-goto-slide (number)
  "Show slide NUMBER (1-based)."
  (interactive (list (read-number (format "Go to slide (1-%d): " office-reader--page-count)
                                  (1+ office-reader--current-page))))
  (office-reader-deck-goto (1- number)))

(defun office-reader-deck-home ()
  "Line start while editing text, else the first slide."
  (interactive)
  (if (and (not buffer-read-only) (office-reader-deck--editing-text-p))
      (office-reader-deck-key "Home")
    (office-reader-deck-first-slide)))

(defun office-reader-deck-end ()
  "Line end while editing text, else the last slide."
  (interactive)
  (if (and (not buffer-read-only) (office-reader-deck--editing-text-p))
      (office-reader-deck-key "End")
    (office-reader-deck-last-slide)))

(defun office-reader-deck-mouse-wheel (event)
  "Change slide with the wheel EVENT."
  (interactive "e")
  (with-current-buffer (window-buffer (posn-window (event-start event)))
    (if (memq (event-basic-type event) '(wheel-down mouse-5))
        (office-reader-deck-next-slide)
      (office-reader-deck-prev-slide))))

;;;; Zoom

(defun office-reader-deck--set-zoom (zoom)
  "Set the slide size to ZOOM times the fitting size."
  (setq office-reader-deck--zoom (max 0.2 (min 5.0 zoom)))
  (office-reader-deck--redisplay)
  (message "Zoom %d%%" (round (* 100 office-reader-deck--zoom))))

(defun office-reader-deck-zoom-set (&optional _event)
  "Ask for the slide zoom in percent of the fitting size (mode-line click)."
  (interactive "e")
  (office-reader-deck--set-zoom
   (/ (read-number "Zoom %: " (round (* 100 office-reader-deck--zoom))) 100.0)))

(defun office-reader-deck-zoom-in ()
  "Enlarge the slide."
  (interactive)
  (office-reader-deck--set-zoom (* office-reader-deck--zoom office-reader-deck-zoom-step)))

(defun office-reader-deck-zoom-out ()
  "Shrink the slide."
  (interactive)
  (office-reader-deck--set-zoom (/ office-reader-deck--zoom office-reader-deck-zoom-step)))

(defun office-reader-deck-zoom-fit ()
  "Fit the slide to the window."
  (interactive)
  (office-reader-deck--set-zoom 1.0))

;;;; Editing: pointer, keys and text

(defun office-reader-deck--require-editing ()
  "Signal unless the deck is in edit mode."
  (office-reader-deck--doc)
  (when buffer-read-only
    (user-error "Read-only presentation; press C-x C-q to edit")))

(defun office-reader-deck--ensure-engine-slide ()
  "Make the engine's current slide the shown one."
  (let ((page office-reader--current-page))
    (unless (= page (office-reader-deck--current))
      (office-reader-deck-dyn-goto-slide (office-reader-deck--doc) page))))

(defun office-reader-deck-pointer (kind x y mods)
  "Send pointer step KIND at reference pixel X, Y with MODS to the engine.
KIND is `down', `drag', `up', `move', `double-click', `triple-click' or
`context-click'; MODS are `event-modifiers' symbols."
  (office-reader-deck--require-editing)
  (office-reader-deck--ensure-engine-slide)
  (prog1 (office-reader-deck-dyn-pointer (office-reader-deck--doc) kind (float x) (float y)
                                         mods office-reader-deck--ref-width)
    (office-reader-deck--sync)))

(defun office-reader-deck-key (name &optional mods)
  "Send key NAME (\"Enter\", \"ArrowLeft\", ...) with MODS to the engine."
  (office-reader-deck--require-editing)
  (office-reader-deck--ensure-engine-slide)
  (prog1 (office-reader-deck-dyn-key (office-reader-deck--doc) name mods)
    (office-reader-deck--sync t)))

(defun office-reader-deck-type (text)
  "Type TEXT into the text being edited or the selected shape."
  (interactive "sType: ")
  (office-reader-deck--require-editing)
  (office-reader-deck--ensure-engine-slide)
  (setq office-reader--preedit nil)
  (prog1 (office-reader-deck-dyn-type-text (office-reader-deck--doc) text)
    (office-reader-deck--sync)))

(defun office-reader-deck-self-insert (n)
  "Type the character that invoked this command N times."
  (interactive "p")
  (office-reader-deck--require-editing)
  (let ((char last-command-event))
    (unless (characterp char)
      (user-error "Not a character: %S" char))
    (office-reader-deck-type (make-string (max 1 n) char))))

(defmacro office-reader-deck--define-keys (&rest specs)
  "Define commands sending engine keys from SPECS (NAME KEY MODS DOC)."
  `(progn
     ,@(cl-loop for (name key mods doc) in specs
                collect `(defun ,(intern (format "office-reader-deck-%s" name)) ()
                           ,doc
                           (interactive)
                           (office-reader-deck-key ,key ',mods)))))

(office-reader-deck--define-keys
 (newline "Enter" nil "New paragraph while editing text; edit the selected shape's text.")
 (line-break "Enter" (shift) "Line break inside the paragraph being edited.")
 (delete-backward "Backspace" nil "Delete before the caret, or the selected shapes.")
 (delete-forward "Delete" nil "Delete after the caret, or the selected shapes.")
 (escape "Escape" nil "Leave text editing, then clear the selection.")
 (select-next-shape "Tab" nil "Select the next shape (next cell or tab while editing text).")
 (select-prev-shape "Tab" (shift) "Select the previous shape.")
 (nudge-left "ArrowLeft" nil "Move the selected shapes left (the caret while editing text).")
 (nudge-right "ArrowRight" nil "Move the selected shapes right (the caret while editing text).")
 (nudge-up "ArrowUp" nil "Move the selected shapes up (the caret while editing text).")
 (nudge-down "ArrowDown" nil "Move the selected shapes down (the caret while editing text).")
 (nudge-fine-left "ArrowLeft" (alt) "Move the selected shapes left by one point.")
 (nudge-fine-right "ArrowRight" (alt) "Move the selected shapes right by one point.")
 (nudge-fine-up "ArrowUp" (alt) "Move the selected shapes up by one point.")
 (nudge-fine-down "ArrowDown" (alt) "Move the selected shapes down by one point.")
 (caret-word-forward "ArrowRight" (control) "Move the caret to the next word.")
 (caret-word-backward "ArrowLeft" (control) "Move the caret to the previous word."))

(defun office-reader-deck--slide-shapes (&optional index)
  "Shapes of slide INDEX (default the current one) from `slide.inspect'."
  (plist-get (office-reader-deck--exec "slide.inspect"
                                       (list :index (or index (office-reader-deck--current))))
             :shapes))

(defun office-reader-deck-next-placeholder ()
  "Edit the text of the next placeholder on the slide (PowerPoint C-RET)."
  (interactive)
  (office-reader-deck--require-editing)
  (office-reader-deck--ensure-engine-slide)
  (let* ((placeholders (cl-remove-if-not (lambda (s) (equal (plist-get s :kind) "placeholder"))
                                         (office-reader-deck--slide-shapes)))
         (ids (mapcar (lambda (s) (plist-get s :id)) placeholders))
         (selection (office-reader-deck-dyn-selection (office-reader-deck--doc)))
         (current (or (plist-get (plist-get selection :text) :shape)
                      (car (append (plist-get selection :shapes) nil))))
         (next (or (cadr (memq current ids)) (car ids))))
    (unless next
      (user-error "This slide has no placeholders"))
    (office-reader-deck-dyn-execute (office-reader-deck--doc) "text.edit"
                                    (json-serialize (list :id next :end t)))
    (office-reader-deck--sync)))

(defun office-reader-deck-undo ()
  "Undo the last change to the presentation."
  (interactive)
  (office-reader-deck--require-editing)
  (unless (office-reader-deck-dyn-undo (office-reader-deck--doc))
    (user-error "No further undo information"))
  (office-reader-deck--sync t))

(defun office-reader-deck-redo ()
  "Redo the last undone change."
  (interactive)
  (office-reader-deck--require-editing)
  (unless (office-reader-deck-dyn-redo (office-reader-deck--doc))
    (user-error "No further redo information"))
  (office-reader-deck--sync t))

(defun office-reader-deck-undo-history (steps)
  "Undo STEPS changes at once (prompted)."
  (interactive (list (read-number "Undo how many steps: " 1)))
  (office-reader-deck--require-editing)
  (let ((done 0))
    (while (and (< done steps) (office-reader-deck-dyn-undo (office-reader-deck--doc)))
      (setq done (1+ done)))
    (office-reader-deck--sync t)
    (message "Undid %d step%s" done (if (= done 1) "" "s"))
    done))

(defun office-reader-deck-paste ()
  "Paste the engine clipboard after an engine copy, else the latest kill."
  (interactive)
  (office-reader-deck--require-editing)
  (let ((kill (current-kill 0 t)))
    (office-reader-execute "edit.paste"
                           (and kill (not (equal kill office-reader-deck--last-copy))
                                (list :text kill)))))

;;;; Mouse

(defun office-reader-deck--image-origin (window)
  "Pixel position (X . Y) of the slide image in WINDOW, or nil."
  (let ((posn (posn-at-point (point-min) window)))
    (and posn (posn-x-y posn))))

(defun office-reader-deck--event-xy (event)
  "Reference pixel coordinates (X . Y) of mouse EVENT, or nil off the slide."
  (let* ((posn (event-start event))
         (win (posn-window posn)))
    (when (and (windowp win) office-reader-deck--display-width)
      (let ((origin (office-reader-deck--image-origin win))
            (xy (posn-x-y posn))
            (f (/ (float office-reader-deck--ref-width) office-reader-deck--display-width)))
        (when (and origin xy)
          (cons (* f (- (car xy) (car origin))) (* f (- (cdr xy) (cdr origin)))))))))

(defun office-reader-deck-mouse-down (event)
  "Press at EVENT: select, move or resize shapes, or place the caret; drag to move."
  (interactive "e")
  (office-reader-deck--require-editing)
  (let ((xy (office-reader-deck--event-xy event))
        (mods (event-modifiers event)))
    (cond
     ((and xy (office-reader-deck-overlay-comment-index-at xy))
      (setq office-reader-deck--comment-index (office-reader-deck-overlay-comment-index-at xy))
      (message "%s" (plist-get (cl-find office-reader-deck--comment-index office-reader-deck--decorations
                                        :key (lambda (d) (plist-get d :comment)))
                               :note)))
     ((and xy office-reader-deck--show-guides
           (let ((guides (office-reader-deck--exec "guide.list")))
             (when-let* ((index (office-reader-deck-overlay-guide-at guides xy)))
               (office-reader-deck--drag-guide index (nth index guides))
               t))))
     (t (office-reader-deck--mouse-down xy mods)))))

(defun office-reader-deck--drag-guide (index guide)
  "Follow the mouse until it is released, then move guide INDEX (plist GUIDE) there."
  (let ((last nil) ev)
    (track-mouse
      (while (progn (setq ev (read-event))
                    (mouse-movement-p ev))
        (setq last (or (office-reader-deck--event-xy ev) last))))
    (when-let* ((p (or (and (mouse-event-p ev) (office-reader-deck--event-xy ev)) last)))
      (office-reader-deck-overlay-drag-guide index guide p))))

(defun office-reader-deck--mouse-down (xy mods)
  "Press at reference point XY with MODS on the slide and follow the drag."
  (when xy
    (office-reader-deck-pointer 'down (car xy) (cdr xy) mods)
    (let ((last xy) ev)
      (track-mouse
        (while (progn (setq ev (read-event))
                      (mouse-movement-p ev))
          (when-let* ((p (office-reader-deck--event-xy ev)))
            (setq last p)
            (office-reader-deck-pointer 'drag (car p) (cdr p) mods))))
      (let ((p (or (and (mouse-event-p ev) (office-reader-deck--event-xy ev)) last)))
        (office-reader-deck-pointer 'up (car p) (cdr p) mods)))))

(defun office-reader-deck-mouse-double (event)
  "Double click at EVENT: select a word or edit the shape's text."
  (interactive "e")
  (when-let* ((xy (office-reader-deck--event-xy event)))
    (office-reader-deck-pointer 'double-click (car xy) (cdr xy) (event-modifiers event))))

(defun office-reader-deck-mouse-triple (event)
  "Triple click at EVENT: select a paragraph."
  (interactive "e")
  (when-let* ((xy (office-reader-deck--event-xy event)))
    (office-reader-deck-pointer 'triple-click (car xy) (cdr xy) (event-modifiers event))))

;;;; IME composition (macOS NS): drawn by the engine at the caret

(defvar ns-working-text)

(defun office-reader-deck--ime-target-p ()
  "Non-nil when IME composition goes to the slide text being edited."
  (and (derived-mode-p 'office-reader-deck-mode) office-reader--doc (not buffer-read-only)
       (not (and (fboundp 'ns-in-echo-area) (ns-in-echo-area)))))

(defun office-reader-deck--compose (text)
  "Show IME composition TEXT at the caret through the engine (\"\" cancels it)."
  (office-reader-deck-dyn-execute (office-reader-deck--doc) "text.compose"
                                  (json-serialize (list :text text)))
  (office-reader-deck--sync))

(defun office-reader-deck--ns-put-working-text (orig &rest args)
  "Around `ns-put-working-text' (ORIG with ARGS): compose on the slide."
  (if (office-reader-deck--ime-target-p)
      (office-reader-deck--compose (or (and (boundp 'ns-working-text) ns-working-text) ""))
    (apply orig args)))

(defun office-reader-deck--ns-unput-working-text (orig &rest args)
  "Around `ns-unput-working-text' (ORIG with ARGS): cancel the slide composition."
  (if (office-reader-deck--ime-target-p)
      (office-reader-deck--compose "")
    (apply orig args)))

(with-eval-after-load 'ns-win
  (advice-add 'ns-put-working-text :around #'office-reader-deck--ns-put-working-text)
  (advice-add 'ns-unput-working-text :around #'office-reader-deck--ns-unput-working-text))

;;;; Context menu

(defun office-reader-deck--shape-target (id)
  "Context target of shape ID on the current slide."
  (let* ((shape (cl-find id (office-reader-deck--slide-shapes) :key (lambda (s) (plist-get s :id))))
         (kind (downcase (or (plist-get shape :kind) ""))))
    (cond ((equal kind "placeholder") 'placeholder)
          ((string-match-p "picture\\|image" kind) 'picture)
          ((string-match-p "table" kind) 'table)
          ((string-match-p "chart" kind) 'chart)
          ((string-match-p "smartart\\|diagram" kind) 'smartart)
          ((string-match-p "group" kind) 'group)
          ((string-match-p "connector\\|line" kind) 'connector)
          ((string-match-p "media\\|video\\|audio" kind) 'media)
          (t 'shape))))

(defun office-reader-deck-context-target-at (xy)
  "Context target at reference point XY (X . Y), or of the selection when nil."
  (let ((doc (office-reader-deck--doc)))
    (cond
     ((office-reader-deck--editing-text-p) 'text-in-shape)
     ((and xy (office-reader-deck-overlay-comment-index-at xy))
      (setq office-reader-deck--comment-index (office-reader-deck-overlay-comment-index-at xy))
      'comment)
     (xy (let ((hit (office-reader-deck-dyn-hit-test doc (car xy) (cdr xy)
                                                     office-reader-deck--ref-width)))
           (setq office-reader-deck--click-point xy)
           (if (plist-get hit :id)
               (office-reader-deck--shape-target (plist-get hit :id))
             'slide-canvas)))
     ((office-reader-deck--selected-ids)
      (office-reader-deck--shape-target (car (office-reader-deck--selected-ids))))
     (t 'slide-canvas))))

(defun office-reader-deck--context-target ()
  "Context target of the deck buffer for the command surfaces."
  (if office-reader--doc (office-reader-deck-context-target-at nil) 'slide-canvas))

(defun office-reader-deck--popup (target event)
  "Pop up the command map's menu for TARGET at EVENT."
  (popup-menu (office-reader-commands-context-keymap 'deck target) event))

(defun office-reader-deck-context-menu (&optional event)
  "Menu of the object under the mouse EVENT (or the selection)."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (let ((xy (and event (office-reader-deck--event-xy event))))
    (when (and xy (not buffer-read-only))
      (office-reader-deck-pointer 'context-click (car xy) (cdr xy) nil))
    (office-reader-deck--popup (if (and buffer-read-only
                                        (not (and xy (office-reader-deck-overlay-comment-index-at xy))))
                                   'slide-canvas
                                 (office-reader-deck-context-target-at xy))
                               event)))

;;;; Thumbnails

(defun office-reader-deck--panes-live-p (buffer)
  "Non-nil when BUFFER is live."
  (and buffer (buffer-live-p buffer)))

(defun office-reader-deck--hidden-slides ()
  "Indices of the hidden slides of the current deck."
  (when (eq office-reader-deck--hidden-cache 'unknown)
    (setq office-reader-deck--hidden-cache
          (cl-loop for slide in (plist-get (office-reader-deck--exec "document.inspect") :slides)
                   when (plist-get slide :hidden) collect (plist-get slide :index))))
  office-reader-deck--hidden-cache)

(defun office-reader-deck--thumbnail (index)
  "Thumbnail PNG of slide INDEX, cached."
  (or (gethash index office-reader-deck--thumbs)
      (puthash index (office-reader-deck-dyn-thumbnail (office-reader-deck--doc) index
                                                       office-reader-deck-thumbnail-pixels
                                                       0 office-reader--dark-p)
               office-reader-deck--thumbs)))

(defun office-reader-deck--thumbnail-entry (deck index images)
  "Line of slide INDEX of DECK for the thumbnail buffer; with IMAGES a picture."
  (let* ((doc (buffer-local-value 'office-reader--doc deck))
         (hidden (with-current-buffer deck (memq index (office-reader-deck--hidden-slides))))
         (title (if hidden
                    (propertize (concat "⊘ " (office-reader-deck--title doc index))
                                'face 'shadow)
                  (office-reader-deck--title doc index)))
         (picture (and images
                       (with-current-buffer deck
                         (let ((png (office-reader-deck--thumbnail index)))
                           (propertize " " 'display
                                       (list 'image :type 'png :data png :ascent 'center)))))))
    (propertize (concat (format "%3d " (1+ index)) (or picture "")
                        (if picture "\n    " "") title "\n")
                'office-reader-deck-slide index
                'mouse-face 'highlight
                'help-echo "mouse-1: show this slide; Shift/Ctrl+mouse-1: select several; drag: move it")))

(defun office-reader-deck--fill-thumbnails (deck)
  "Fill the current buffer with the sections and slides of DECK."
  (let* ((inhibit-read-only t)
         (doc (buffer-local-value 'office-reader--doc deck))
         (count (office-reader-deck-dyn-slide-count doc))
         (sections (append (office-reader-deck-dyn-sections doc) nil))
         (images (office-reader--can-display-images-p))
         (listed nil))
    (erase-buffer)
    (dolist (section sections)
      (let ((name (plist-get section :name)))
        (insert (propertize (format "%s %s\n" (if (member name (buffer-local-value
                                                                'office-reader-deck--folded deck))
                                                  "▸" "▾")
                                    name)
                            'face 'bold 'office-reader-deck-section name
                            'mouse-face 'highlight
                            'help-echo "TAB or mouse-1: fold or unfold this section")))
      (dolist (i (append (plist-get section :slides) nil))
        (push i listed)
        (insert (office-reader-deck--thumbnail-entry deck i images))))
    (dotimes (i count)
      (unless (memq i listed)
        (insert (office-reader-deck--thumbnail-entry deck i images))))
    (office-reader-deck--apply-folds deck)))

(defun office-reader-deck--section-bounds (pos)
  "Start and end of the section whose header line contains POS in the thumbnail buffer."
  (save-excursion
    (goto-char pos)
    (let ((start (line-beginning-position)))
      (forward-line 1)
      (let ((end (or (next-single-property-change (point) 'office-reader-deck-section nil (point-max))
                     (point-max))))
        (cons start end)))))

(defun office-reader-deck--apply-folds (deck)
  "Hide the entries of the sections DECK has folded in the current thumbnail buffer."
  (remove-overlays (point-min) (point-max) 'office-reader-deck-fold t)
  (save-excursion
    (goto-char (point-min))
    (let (match)
      (while (setq match (text-property-search-forward 'office-reader-deck-section nil
                                                  (lambda (_value found) found)))
        (when (member (prop-match-value match) (buffer-local-value 'office-reader-deck--folded deck))
          (let* ((bounds (office-reader-deck--section-bounds (prop-match-beginning match)))
                 (header-end (save-excursion (goto-char (car bounds)) (line-end-position)))
                 (ov (make-overlay (1+ header-end) (cdr bounds))))
            (overlay-put ov 'office-reader-deck-fold t)
            (overlay-put ov 'invisible t)))))))

(defun office-reader-deck-thumbnails-toggle-section (&optional event)
  "Fold or unfold the section at point (or at the mouse EVENT) in the thumbnail pane."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (let* ((pos (if event (posn-point (event-start event)) (point)))
         (name (get-text-property pos 'office-reader-deck-section))
         (deck office-reader-deck--source))
    (unless name
      (user-error "Not on a section header"))
    (with-current-buffer deck
      (setq office-reader-deck--folded
            (if (member name office-reader-deck--folded)
                (delete name office-reader-deck--folded)
              (cons name office-reader-deck--folded))))
    (office-reader-deck--fill-thumbnails deck)
    (goto-char (or (text-property-any (point-min) (point-max) 'office-reader-deck-section name)
                   (point-min)))))

(defun office-reader-deck--thumbnail-pos (index)
  "Position of slide INDEX's entry in the thumbnail buffer, or nil."
  (save-excursion
    (goto-char (point-min))
    (when-let* ((match (text-property-search-forward 'office-reader-deck-slide index #'eql)))
      (prop-match-beginning match))))

(defun office-reader-deck--selected-slides ()
  "Indices of the slides selected together, in order, or nil for a single slide."
  (let* ((doc (office-reader-deck--doc))
         (ids (append (plist-get (office-reader-deck-dyn-selection doc) :slides) nil)))
    (when (cdr ids)
      (let ((slides (plist-get (office-reader-deck--exec "document.inspect") :slides)))
        (sort (delq nil (mapcar (lambda (slide)
                                  (and (memq (plist-get slide :id) ids) (plist-get slide :index)))
                                slides))
              #'<)))))

(defun office-reader-deck--mark-selected (slides)
  "Highlight the entries of SLIDES (indices) in the thumbnail buffer."
  (dolist (ov (overlays-in (point-min) (point-max)))
    (when (overlay-get ov 'office-reader-deck-selected)
      (delete-overlay ov)))
  (dolist (index slides)
    (when-let* ((pos (office-reader-deck--thumbnail-pos index)))
      (let ((ov (make-overlay pos (next-single-property-change pos 'office-reader-deck-slide
                                                               nil (point-max)))))
        (overlay-put ov 'office-reader-deck-selected t)
        (overlay-put ov 'face 'secondary-selection)))))

(defun office-reader-deck--mark-thumbnail (index)
  "Highlight slide INDEX in the thumbnail buffer and move point there."
  (office-reader-deck--mark-selected
   (and office-reader-deck--source
        (buffer-live-p office-reader-deck--source)
        (with-current-buffer office-reader-deck--source (office-reader-deck--selected-slides))))
  (let ((pos (office-reader-deck--thumbnail-pos index))
        (ov (or (car (cl-remove-if-not (lambda (o) (overlay-get o 'office-reader-deck-current))
                                       (overlays-in (point-min) (point-max))))
                (let ((o (make-overlay 1 1)))
                  (overlay-put o 'office-reader-deck-current t)
                  (overlay-put o 'face 'region)
                  o))))
    (if (not pos)
        (delete-overlay ov)
      (move-overlay ov pos (next-single-property-change pos 'office-reader-deck-slide nil (point-max)))
      (goto-char pos)
      (dolist (win (get-buffer-window-list (current-buffer) nil t))
        (set-window-point win pos)))))

(defun office-reader-deck--refresh-panes (structural)
  "Update the thumbnail and notes buffers; STRUCTURAL rebuilds the thumbnails."
  (let ((deck (current-buffer))
        (index office-reader--current-page))
    (when (office-reader-deck--panes-live-p office-reader-deck--thumbnails-buffer)
      (with-current-buffer office-reader-deck--thumbnails-buffer
        (let ((pos (office-reader-deck--thumbnail-pos index)))
          (if (or structural (not pos))
              (office-reader-deck--fill-thumbnails deck)
            (let ((inhibit-read-only t)
                  (end (next-single-property-change pos 'office-reader-deck-slide nil (point-max))))
              (delete-region pos end)
              (save-excursion
                (goto-char pos)
                (insert (office-reader-deck--thumbnail-entry
                         deck index (office-reader--can-display-images-p)))))))
        (office-reader-deck--mark-thumbnail index)))
    (when (office-reader-deck--panes-live-p office-reader-deck--notes-buffer)
      (with-current-buffer office-reader-deck--notes-buffer
        (office-reader-deck--fill-notes deck index)))
    (office-reader-deck-panes-refresh)))

(defun office-reader-deck--thumbnail-at (&optional pos)
  "Slide index of the thumbnail at POS (default point)."
  (or (get-text-property (or pos (point)) 'office-reader-deck-slide)
      (user-error "No slide here")))

(defun office-reader-deck-thumbnails-visit (&optional event)
  "Show the slide at point (or at mouse EVENT) in the deck."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (if (get-text-property (if event (posn-point (event-start event)) (point))
                         'office-reader-deck-section)
      (office-reader-deck-thumbnails-toggle-section event)
    (let ((index (office-reader-deck--thumbnail-at (and event (posn-point (event-start event)))))
          (deck office-reader-deck--source))
      (with-current-buffer deck
        (office-reader-deck-goto index)))))

(defun office-reader-deck-select-slide-range (index)
  "Select the slides from the current one to INDEX."
  (office-reader-deck--exec "slide.selectRange" (list :to index))
  (office-reader-deck--sync))

(defun office-reader-deck-toggle-slide-selection (index)
  "Add slide INDEX to the selected slides, or take it out when it is in them."
  (let* ((chosen (or (office-reader-deck--selected-slides) (list office-reader--current-page)))
         (new (if (memq index chosen) (remq index chosen) (cons index chosen))))
    (when new
      (office-reader-deck--exec "slide.selectSlides" (list :indices (vconcat (sort new #'<))))
      (office-reader-deck--sync))))

(defun office-reader-deck-thumbnails-click (event)
  "Click on a thumbnail: show the slide; Shift extends the selection to it,
Ctrl or Super toggles it in the selection."
  (interactive "e")
  (if (get-text-property (posn-point (event-start event)) 'office-reader-deck-section)
      (office-reader-deck-thumbnails-toggle-section event)
    (office-reader-deck--thumbnails-click event)))

(defun office-reader-deck--thumbnails-click (event)
  "Select the slide of the thumbnail clicked in EVENT, as its modifiers say."
  (let ((index (office-reader-deck--thumbnail-at (posn-point (event-start event))))
        (modifiers (event-modifiers event)))
    (with-current-buffer office-reader-deck--source
      (cond ((memq 'shift modifiers) (office-reader-deck-select-slide-range index))
            ((or (memq 'control modifiers) (memq 'super modifiers))
             (office-reader-deck-toggle-slide-selection index))
            (t (office-reader-deck-goto index))))))

(defun office-reader-deck--move-slides (deck slides to)
  "Move the selected SLIDES (indices) of DECK next to slide TO.
They land after TO when TO lies below them, else before it, as dragging a
single thumbnail does."
  (with-current-buffer deck
    (office-reader-deck--require-editing)
    (unless (memq to slides)
      (let ((target (cl-count-if (lambda (i)
                                   (and (not (memq i slides))
                                        (if (> to (car slides)) (<= i to) (< i to))))
                                 (number-sequence 0 (1- office-reader--page-count)))))
        (office-reader-execute
         "slide.move"
         (list :ids (plist-get (office-reader-deck-dyn-selection (office-reader-deck--doc)) :slides)
               :to target))))))

(defun office-reader-deck--move-slide (deck from to)
  "Move slide FROM of DECK to index TO."
  (with-current-buffer deck
    (office-reader-deck--require-editing)
    (unless (= from to)
      (office-reader-execute "slide.move" (list :from from :to to))
      (office-reader-deck-goto to))))

(defun office-reader-deck-thumbnails-drag (event)
  "Move the slide dragged by EVENT to the slide it was dropped on.
Dragging one of several selected slides moves them all."
  (interactive "e")
  (let ((from (get-text-property (posn-point (event-start event)) 'office-reader-deck-slide))
        (to (get-text-property (posn-point (event-end event)) 'office-reader-deck-slide))
        (deck office-reader-deck--source))
    (when (and from to)
      (let ((selected (with-current-buffer deck (office-reader-deck--selected-slides))))
        (if (memq from selected)
            (office-reader-deck--move-slides deck selected to)
          (office-reader-deck--move-slide deck from to))))))

(defun office-reader-deck-thumbnails-move-up ()
  "Move the slide at point one place up."
  (interactive)
  (let* ((from (office-reader-deck--thumbnail-at))
         (selected (with-current-buffer office-reader-deck--source
                     (office-reader-deck--selected-slides))))
    (cond
     ((memq from selected)
      (when (> (car selected) 0)
        (office-reader-deck--move-slides office-reader-deck--source selected (1- (car selected)))))
     ((> from 0)
      (office-reader-deck--move-slide office-reader-deck--source from (1- from))))))

(defun office-reader-deck-thumbnails-move-down ()
  "Move the slide at point one place down."
  (interactive)
  (let* ((from (office-reader-deck--thumbnail-at))
         (count (buffer-local-value 'office-reader--page-count office-reader-deck--source))
         (selected (with-current-buffer office-reader-deck--source
                     (office-reader-deck--selected-slides))))
    (cond
     ((memq from selected)
      (when (< (car (last selected)) (1- count))
        (office-reader-deck--move-slides office-reader-deck--source selected
                                         (1+ (car (last selected))))))
     ((< from (1- count))
      (office-reader-deck--move-slide office-reader-deck--source from (1+ from))))))

(defun office-reader-deck-thumbnails-next ()
  "Show the next slide."
  (interactive)
  (with-current-buffer office-reader-deck--source (office-reader-deck-next-slide)))

(defun office-reader-deck-thumbnails-previous ()
  "Show the previous slide."
  (interactive)
  (with-current-buffer office-reader-deck--source (office-reader-deck-prev-slide)))

(defun office-reader-deck-thumbnails-context-menu (event)
  "Slide thumbnail menu at EVENT."
  (interactive "e")
  (let ((index (get-text-property (posn-point (event-start event)) 'office-reader-deck-slide)))
    (with-current-buffer office-reader-deck--source
      (when index (office-reader-deck-goto index))
      (office-reader-deck--popup 'slide-thumbnail event))))

(defvar-keymap office-reader-deck-thumbnails-mode-map
  "RET" #'office-reader-deck-thumbnails-visit
  "TAB" #'office-reader-deck-thumbnails-toggle-section
  "<mouse-1>" #'office-reader-deck-thumbnails-click
  "S-<mouse-1>" #'office-reader-deck-thumbnails-click
  "C-<mouse-1>" #'office-reader-deck-thumbnails-click
  "s-<mouse-1>" #'office-reader-deck-thumbnails-click
  "<drag-mouse-1>" #'office-reader-deck-thumbnails-drag
  "<down-mouse-3>" #'office-reader-deck-thumbnails-context-menu
  "<mouse-3>" #'ignore
  "M-<up>" #'office-reader-deck-thumbnails-move-up
  "M-<down>" #'office-reader-deck-thumbnails-move-down
  "n" #'office-reader-deck-thumbnails-next
  "p" #'office-reader-deck-thumbnails-previous)

(define-derived-mode office-reader-deck-thumbnails-mode special-mode "Slides"
  "Sections and slide thumbnails of a presentation.
\\<office-reader-deck-thumbnails-mode-map>\\[office-reader-deck-thumbnails-visit] shows a slide; drag a thumbnail or press \\[office-reader-deck-thumbnails-move-up] / \\[office-reader-deck-thumbnails-move-down] to reorder."
  (setq-local truncate-lines t)
  (setq-local cursor-type nil))

;;;; Notes

(defvar-local office-reader-deck--notes-slide nil "Slide whose notes the buffer shows.")
(defvar-local office-reader-deck--notes-inhibit nil "Non-nil while the buffer is refilled.")

(defun office-reader-deck--fill-notes (deck index)
  "Show the notes of slide INDEX of DECK in the current notes buffer."
  (let* ((doc (buffer-local-value 'office-reader--doc deck))
         (text (office-reader-deck-dyn-notes doc index))
         (office-reader-deck--notes-inhibit t)
         (inhibit-read-only t))
    (unless (and (eql index office-reader-deck--notes-slide) (equal text (buffer-string)))
      (let ((pos (point)))
        (erase-buffer)
        (insert text)
        (goto-char (min pos (point-max))))
      (unless (eql index office-reader-deck--notes-slide)
        (setq buffer-undo-list nil)))
    (setq office-reader-deck--notes-slide index
          buffer-read-only (buffer-local-value 'buffer-read-only deck)
          header-line-format (format "Notes: slide %d%s" (1+ index)
                                     (if buffer-read-only " (read-only)" "")))))

(defun office-reader-deck--notes-changed (_beg _end _len)
  "Write the edited notes to the slide (`after-change-functions')."
  (unless office-reader-deck--notes-inhibit
    (let ((text (buffer-string))
          (index office-reader-deck--notes-slide))
      (with-current-buffer office-reader-deck--source
        (office-reader-deck--exec "slide.notes" (list :index index :text text :coalesce t))
        (set-buffer-modified-p (office-reader-deck-dyn-modified-p office-reader--doc))
        (office-reader-deck--refresh-modeline)))))

(defun office-reader-deck-notes-context-menu (event)
  "Notes menu at EVENT."
  (interactive "e")
  (with-current-buffer office-reader-deck--source
    (office-reader-deck--popup 'notes event)))

(defvar-keymap office-reader-deck-notes-mode-map
  "<down-mouse-3>" #'office-reader-deck-notes-context-menu
  "<mouse-3>" #'ignore)

(define-derived-mode office-reader-deck-notes-mode text-mode "Notes"
  "Speaker notes of the current slide; edits are written to the presentation."
  (add-hook 'after-change-functions #'office-reader-deck--notes-changed nil t))

;;;; Layout

(defun office-reader-deck--pane-buffer (kind)
  "The thumbnails or notes buffer (KIND) of this deck, created on demand."
  (let* ((var (if (eq kind 'thumbnails) 'office-reader-deck--thumbnails-buffer
                'office-reader-deck--notes-buffer))
         (buf (symbol-value var)))
    (unless (office-reader-deck--panes-live-p buf)
      (let ((deck (current-buffer)))
        (setq buf (get-buffer-create (format (if (eq kind 'thumbnails) "*Slides: %s*" "*Notes: %s*")
                                             (buffer-name))))
        (with-current-buffer buf
          (if (eq kind 'thumbnails)
              (office-reader-deck-thumbnails-mode)
            (office-reader-deck-notes-mode))
          (setq office-reader-deck--source deck))
        (set var buf)
        (office-reader-deck--refresh-panes t)))
    buf))

(defun office-reader-deck--leave-side-window ()
  "Select a window that is not a side pane when a side pane is selected.
Other windows cannot be deleted from a side window."
  (when (window-parameter (selected-window) 'window-side)
    (select-window (or (get-buffer-window (current-buffer))
                       (cl-find-if-not (lambda (w) (window-parameter w 'window-side))
                                       (window-list))))))

(defun office-reader-deck--show-deck-layout ()
  "Split the selected window into thumbnails, slide and notes."
  (let ((deck (current-buffer))
        (thumbs (office-reader-deck--pane-buffer 'thumbnails))
        (notes (office-reader-deck--pane-buffer 'notes)))
    (office-reader-deck--leave-side-window)
    (delete-other-windows)
    (let* ((main (selected-window))
           (left (split-window main (- office-reader-deck-thumbnails-width) 'left))
           (bottom (split-window main (- office-reader-deck-notes-height) 'below)))
      (set-window-buffer left thumbs)
      (set-window-buffer bottom notes)
      (set-window-dedicated-p left t)
      (set-window-buffer main deck)
      (select-window main))
    (setq office-reader-deck--layout 'deck)
    (office-reader-deck--set-current office-reader--current-page)
    (office-reader-deck--redisplay)
    (office-reader-deck--refresh-panes nil)))

(defun office-reader-deck--show-slide-layout ()
  "Keep only the slide window."
  (let ((main (or (get-buffer-window (current-buffer)) (selected-window))))
    (select-window main)
    (dolist (buf (list office-reader-deck--thumbnails-buffer office-reader-deck--notes-buffer))
      (when (office-reader-deck--panes-live-p buf)
        (dolist (win (get-buffer-window-list buf nil t))
          (unless (eq win main)
            (set-window-dedicated-p win nil)
            (delete-window win)))))
    (delete-other-windows main)
    (setq office-reader-deck--layout 'slide)
    (office-reader-deck--redisplay)))

(defun office-reader-deck-toggle-layout ()
  "Switch between the full-frame slide and the deck layout."
  (interactive)
  (office-reader-deck--doc)
  (setq office-reader-deck--layout-pending nil)
  (if (eq office-reader-deck--layout 'deck)
      (office-reader-deck--show-slide-layout)
    (office-reader-deck--show-deck-layout)))

(defun office-reader-deck-notes-page-view ()
  "Show the slide above its speaker notes, half the window each, with the notes ready to edit."
  (interactive)
  (office-reader-deck--doc)
  (let ((deck (current-buffer))
        (notes (office-reader-deck--pane-buffer 'notes)))
    (office-reader-deck--leave-side-window)
    (delete-other-windows)
    (let* ((main (selected-window))
           (bottom (split-window main (- (floor (window-total-height main) 2)) 'below)))
      (set-window-buffer main deck)
      (set-window-buffer bottom notes)
      (select-window bottom))
    (setq office-reader-deck--layout 'notes)
    (with-current-buffer deck
      (office-reader-deck--set-current office-reader--current-page)
      (office-reader-deck--redisplay)
      (office-reader-deck--refresh-panes nil))))

(defun office-reader-deck--focus-pane (kind)
  "Select the window of pane KIND, laying out the deck when needed."
  (let ((deck (or office-reader-deck--source (current-buffer))))
    (with-current-buffer deck
      (unless (and (eq office-reader-deck--layout 'deck)
                   (get-buffer-window (office-reader-deck--pane-buffer kind)))
        (select-window (or (get-buffer-window deck) (selected-window)))
        (switch-to-buffer deck)
        (office-reader-deck--show-deck-layout))
      (select-window (get-buffer-window (office-reader-deck--pane-buffer kind))))))

(defun office-reader-deck-focus-thumbnails ()
  "Move to the thumbnail window."
  (interactive)
  (office-reader-deck--focus-pane 'thumbnails))

(defun office-reader-deck-focus-notes ()
  "Move to the notes window."
  (interactive)
  (office-reader-deck--focus-pane 'notes))

(defun office-reader-deck-next-pane ()
  "Cycle through the slide, notes and thumbnail windows (F6)."
  (interactive)
  (let* ((deck (or office-reader-deck--source (current-buffer)))
         (wins (delq nil (with-current-buffer deck
                           (list (get-buffer-window deck)
                                 (and (office-reader-deck--panes-live-p office-reader-deck--notes-buffer)
                                      (get-buffer-window office-reader-deck--notes-buffer))
                                 (and (office-reader-deck--panes-live-p office-reader-deck--thumbnails-buffer)
                                      (get-buffer-window office-reader-deck--thumbnails-buffer))))))
         (next (or (cadr (memq (selected-window) wins)) (car wins))))
    (if (cdr wins)
        (select-window next)
      (other-window 1))))

(defun office-reader-deck--kill-panes ()
  "Kill the thumbnail, notes and side pane buffers with the deck."
  (office-reader-deck-panes-kill)
  (dolist (buf (list office-reader-deck--thumbnails-buffer office-reader-deck--notes-buffer))
    (when (office-reader-deck--panes-live-p buf)
      (kill-buffer buf))))

;;;; Slide show

(defvar-local office-reader-deck--show-index 0 "Slide shown in a show buffer.")
(defvar-local office-reader-deck--show-digits "" "Slide number typed before RET.")
(defvar-local office-reader-deck--show-screen nil
  "nil (the slide), `black', `white' or `end' (after the last slide).")
(defvar-local office-reader-deck--show-tool 'pointer
  "Mouse tool of the show, one of `office-reader-deck--show-tools'.")
(defvar-local office-reader-deck--show-zoom nil
  "Magnification of the shown slide: nil, or (FACTOR CX . CY) with the centre as slide fractions.")
(defvar-local office-reader-deck--show-ink nil "Pen strokes: hash of slide index to polylines.")
(defvar-local office-reader-deck--show-frame nil "Frame the show created, or nil.")
(defvar-local office-reader-deck--show-winconf nil "Window configuration before the show.")
(defvar-local office-reader-deck--show-remap nil "Face remapping cookie of the screen colour.")
(defvar-local office-reader-deck--show-slides nil "Indices of the slides the show visits.")

(defvar office-reader-deck--show-map nil "Keymap of slide shows, built from the `:show' layer.")

(defconst office-reader-deck--show-tools '(pointer pen highlighter laser eraser)
  "Tools of a slide show; all but `pointer' act while the left button is down.")

(defun office-reader-deck--segment-distance-squared (p a b)
  "Squared distance of point P to the segment from A to B; all are (X . Y)."
  (let* ((dx (- (car b) (car a))) (dy (- (cdr b) (cdr a)))
         (len2 (+ (* dx dx) (* dy dy)))
         (u (if (zerop len2) 0.0
              (max 0.0 (min 1.0 (/ (+ (* (- (car p) (car a)) dx) (* (- (cdr p) (cdr a)) dy))
                                   (float len2))))))
         (qx (- (car p) (+ (car a) (* u dx)))) (qy (- (cdr p) (+ (cdr a) (* u dy)))))
    (+ (* qx qx) (* qy qy))))

(defun office-reader-deck--show-erase-near (points)
  "Remove the strokes of the shown slide that pass within 20 pixels of POINTS."
  (let* ((index office-reader-deck--show-index)
         (near (lambda (stroke)
                 (let ((line (if (symbolp (car stroke)) (cdr stroke) stroke)))
                   (cl-some (lambda (q)
                              (cl-loop for (a b) on line
                                       thereis (< (office-reader-deck--segment-distance-squared
                                                   q a (or b a))
                                                  400)))
                            points)))))
    (puthash index (cl-remove-if near (gethash index office-reader-deck--show-ink))
             office-reader-deck--show-ink)
    (office-reader-deck--show-draw)))

(defun office-reader-deck--show-tool-stroke (points temporary)
  "Apply the current tool to the drag POINTS; TEMPORARY while the button is down."
  (pcase office-reader-deck--show-tool
    ('pen (office-reader-deck--show-add-stroke points temporary))
    ('highlighter (office-reader-deck--show-add-stroke (cons 'highlighter points) temporary))
    ('laser (office-reader-deck--show-draw
             (and temporary
                  (append (gethash office-reader-deck--show-index office-reader-deck--show-ink)
                          (list (cons 'laser points))))))
    ('eraser (office-reader-deck--show-erase-near points))))

(defun office-reader-deck-show-pen-down (event)
  "Draw, highlight, point or erase with the current tool from EVENT until the button is released."
  (interactive "e")
  (if (or (eq office-reader-deck--show-tool 'pointer) office-reader-deck--show-zoom)
      (ignore event)
    (let ((points nil) ev)
      (when-let* ((p (office-reader-deck--show-event-xy event)))
        (push p points)
        (office-reader-deck--show-tool-stroke (list p) t))
      (track-mouse
        (while (progn (setq ev (read-event))
                      (mouse-movement-p ev))
          (when-let* ((p (office-reader-deck--show-event-xy ev)))
            (push p points)
            (office-reader-deck--show-tool-stroke (reverse points) t))))
      (when points
        (office-reader-deck--show-tool-stroke (nreverse points) nil)
        (when (eq office-reader-deck--show-tool 'laser)
          (office-reader-deck--show-draw))))))

(defvar-keymap office-reader-deck-show-base-map
  :doc "Bindings of slide shows besides the command map's `:show' keys."
  "<down-mouse-1>" #'office-reader-deck-show-pen-down
  "C-g" #'office-reader-deck-show-end)

(office-reader-gesture-install-map office-reader-deck-show-base-map)

(defun office-reader-deck-show-keymap ()
  "Keymap of slide shows: every `:show' key of command-map/deck.eld."
  (or office-reader-deck--show-map
      (let ((map (make-sparse-keymap)))
        (set-keymap-parent map office-reader-deck-show-base-map)
        (dolist (row (office-reader-command-map-rows 'deck))
          (pcase-dolist (`(,layer ,key ,id ,_prop) (office-reader-command-map--row-bindings row))
            (when (eq layer 'show)
              (keymap-set map key (office-reader-commands-command-for 'deck id)))))
        (setq office-reader-deck--show-map map))))

(define-derived-mode office-reader-deck-show-mode special-mode "Show"
  "Full-screen slide show of a presentation; PowerPoint's show keys."
  (use-local-map (office-reader-deck-show-keymap))
  (setq-local mode-line-format nil
              header-line-format nil
              cursor-type nil
              truncate-lines t
              office-reader-deck--show-ink (make-hash-table))
  (add-hook 'window-size-change-functions #'office-reader-deck--show-window-change nil t))

(defun office-reader-deck--show-window-change (_window)
  "Refit the shown slide after a window size change."
  (office-reader-deck--show-draw))

(defun office-reader-deck--show-visible-slides (deck)
  "Indices of the slides of DECK a show visits (hidden slides are skipped)."
  (with-current-buffer deck
    (let* ((count office-reader--page-count)
           (hidden (plist-get (office-reader-deck--exec "file.info") :hiddenSlides)))
      (if (and (numberp hidden) (> hidden 0))
          (cl-remove-if (lambda (i) (plist-get (office-reader-deck--exec "slide.inspect" (list :index i))
                                               :hidden))
                        (number-sequence 0 (1- count)))
        (number-sequence 0 (1- count))))))

(defun office-reader-deck--show-window ()
  "Window of the show buffer."
  (or (get-buffer-window (current-buffer) t) (selected-window)))

(defun office-reader-deck--show-fit (window)
  "Displayed slide width that fits WINDOW entirely."
  (let* ((edges (window-inside-pixel-edges window))
         (win-w (max 100 (- (nth 2 edges) (nth 0 edges))))
         (win-h (max 60 (- (nth 3 edges) (nth 1 edges))))
         (size (with-current-buffer office-reader-deck--source
                 (office-reader-deck-dyn-slide-size office-reader--doc)))
         (aspect (/ (float (car size)) (max 1.0 (cdr size)))))
    (max 64 (round (min win-w (* win-h aspect))))))

(defun office-reader-deck--show-event-xy (event)
  "Reference pixel coordinates of EVENT on the shown slide, or nil."
  (let* ((posn (event-start event))
         (win (posn-window posn))
         (width (get-text-property (point-min) 'office-reader-deck-width)))
    (when (and (windowp win) width)
      (let ((origin (office-reader-deck--image-origin win))
            (xy (posn-x-y posn))
            (ref (buffer-local-value 'office-reader-deck--ref-width office-reader-deck--source)))
        (when (and origin xy)
          (let ((f (/ (float ref) width)))
            (cons (* f (- (car xy) (car origin))) (* f (- (cdr xy) (cdr origin))))))))))

(defun office-reader-deck--show-add-stroke (points temporary)
  "Draw pen stroke POINTS; keep it unless TEMPORARY."
  (let ((ink (gethash office-reader-deck--show-index office-reader-deck--show-ink)))
    (unless temporary
      (puthash office-reader-deck--show-index (append ink (list points)) office-reader-deck--show-ink))
    (office-reader-deck--show-draw (and temporary (append ink (list points))))))

(defun office-reader-deck--show-set-screen (screen)
  "Show SCREEN: nil for the slide, `black', `white' or `end'."
  (setq office-reader-deck--show-screen screen)
  (when office-reader-deck--show-remap
    (face-remap-remove-relative office-reader-deck--show-remap))
  (setq office-reader-deck--show-remap
        (face-remap-add-relative 'default :background (if (eq screen 'white) "white" "black")
                                 :foreground (if (eq screen 'white) "black" "gray70")))
  (office-reader-deck--show-draw))

(defun office-reader-deck--show-draw (&optional strokes)
  "Draw the show screen; STROKES override the stored pen strokes."
  (let ((inhibit-read-only t)
        (index office-reader-deck--show-index)
        (deck office-reader-deck--source))
    (erase-buffer)
    (pcase office-reader-deck--show-screen
      ('end (insert "\n  End of slide show, click to exit."))
      ((or 'black 'white) (insert " "))
      (_
       (if (not (office-reader--can-display-images-p))
           (insert (with-current-buffer deck (office-reader-deck--text-view index)))
         (let* ((win (office-reader-deck--show-window))
                (backing (office-reader--backing-scale win))
                (width (office-reader-deck--show-fit win))
                (zoom (or (car office-reader-deck--show-zoom) 1.0))
                (ink (or strokes (gethash index office-reader-deck--show-ink)))
                (png (with-current-buffer deck
                       (office-reader-deck-dyn-thumbnail office-reader--doc index
                                                         (round (* width zoom backing)) 0 nil)))
                (spec (with-current-buffer deck
                        (office-reader-deck--image-spec png (/ backing zoom) nil nil ink)))
                (size (office-reader--png-size png))
                (height (round (/ (* width (cdr size)) (float (car size)))))
                (edges (window-inside-pixel-edges win))
                (win-w (- (nth 2 edges) (nth 0 edges)))
                (win-h (- (nth 3 edges) (nth 1 edges)))
                (pad (max 0 (/ (- win-w width) 2)))
                (display (if (> zoom 1.0)
                             (let* ((cx (cadr office-reader-deck--show-zoom))
                                    (cy (cddr office-reader-deck--show-zoom))
                                    (full-w (round (* zoom width))) (full-h (round (* zoom height)))
                                    (vw (min win-w full-w)) (vh (min win-h full-h))
                                    (x (max 0 (min (- full-w vw) (round (- (* cx full-w) (/ vw 2))))))
                                    (y (max 0 (min (- full-h vh) (round (- (* cy full-h) (/ vh 2)))))))
                               (list (list 'slice x y vw vh) spec))
                           spec)))
           (insert (propertize " " 'display display 'office-reader-deck-width width
                               'office-reader-deck-height height
                               'line-prefix (propertize " " 'display `(space :width (,pad)))))))))
    (goto-char (point-min))
    (office-reader-deck-presenter-update)))

(defun office-reader-deck--show-start (index)
  "Start a slide show at slide INDEX of the current deck."
  (let* ((deck (current-buffer))
         (slides (office-reader-deck--show-visible-slides deck))
         (buf (get-buffer-create (format "*Slide Show: %s*" (buffer-name deck))))
         (winconf (current-window-configuration))
         (frame (and office-reader-deck-show-new-frame (display-graphic-p)
                     (make-frame '((fullscreen . fullboth) (undecorated . t) (minibuffer . nil)
                                   (menu-bar-lines . 0) (tool-bar-lines . 0) (tab-bar-lines . 0)
                                   (vertical-scroll-bars . nil) (left-fringe . 0) (right-fringe . 0)
                                   (internal-border-width . 0) (background-color . "black")
                                   (name . "Slide Show"))))))
    (unless slides
      (user-error "Every slide is hidden"))
    (if frame
        (progn (select-frame-set-input-focus frame)
               (switch-to-buffer buf))
      (office-reader-deck--leave-side-window)
      (delete-other-windows)
      (switch-to-buffer buf))
    (with-current-buffer buf
      (office-reader-deck-show-mode)
      (setq office-reader-deck--source deck
            office-reader-deck--show-slides slides
            office-reader-deck--show-index (or (car (cl-member index slides :test #'<=))
                                               (car (last slides)))
            office-reader-deck--show-frame frame
            office-reader-deck--show-winconf (and (not frame) winconf))
      (office-reader-deck--show-set-screen nil)
      (when office-reader-deck-show-presenter-view
        (office-reader-deck-presenter-view)))
    buf))

(defun office-reader-deck-show-from-start ()
  "Present the slides from the first one (F5)."
  (interactive)
  (office-reader-deck--doc)
  (office-reader-deck--show-start 0))

(defun office-reader-deck-show-from-current ()
  "Present the slides from the current one (S-F5)."
  (interactive)
  (office-reader-deck--doc)
  (office-reader-deck--show-start office-reader--current-page))

(defun office-reader-deck--show-require ()
  "Signal unless the current buffer is a slide show."
  (unless (derived-mode-p 'office-reader-deck-show-mode)
    (user-error "Not in a slide show; start one with F5")))

(defun office-reader-deck--show-go (index)
  "Show slide INDEX in the running show."
  (setq office-reader-deck--show-index index
        office-reader-deck--show-digits ""
        office-reader-deck--show-zoom nil)
  (office-reader-deck--show-set-screen nil))

(defun office-reader-deck-show-next ()
  "Next slide; after typed digits, go to that slide number (number + RET)."
  (interactive)
  (office-reader-deck--show-require)
  (let ((slides office-reader-deck--show-slides))
    (cond
     ((not (string-empty-p office-reader-deck--show-digits))
      (let ((n (1- (string-to-number office-reader-deck--show-digits))))
        (office-reader-deck--show-go
         (max 0 (min n (1- (buffer-local-value 'office-reader--page-count
                                               office-reader-deck--source)))))))
     ((memq office-reader-deck--show-screen '(black white))
      (office-reader-deck--show-set-screen nil))
     ((eq office-reader-deck--show-screen 'end)
      (office-reader-deck-show-end))
     ((cadr (memq office-reader-deck--show-index slides))
      (office-reader-deck--show-go (cadr (memq office-reader-deck--show-index slides))))
     (t (office-reader-deck--show-set-screen 'end)))))

(defun office-reader-deck-show-prev ()
  "Previous slide."
  (interactive)
  (office-reader-deck--show-require)
  (setq office-reader-deck--show-digits "")
  (if (memq office-reader-deck--show-screen '(black white end))
      (office-reader-deck--show-set-screen nil)
    (let ((before (cl-remove-if-not (lambda (i) (< i office-reader-deck--show-index))
                                    office-reader-deck--show-slides)))
      (when before
        (office-reader-deck--show-go (car (last before)))))))

(defun office-reader-deck-show-first ()
  "First slide of the show."
  (interactive)
  (office-reader-deck--show-require)
  (office-reader-deck--show-go (car office-reader-deck--show-slides)))

(defun office-reader-deck-show-last ()
  "Last slide of the show."
  (interactive)
  (office-reader-deck--show-require)
  (office-reader-deck--show-go (car (last office-reader-deck--show-slides))))

(defun office-reader-deck-show-black ()
  "Black screen; again returns to the slide."
  (interactive)
  (office-reader-deck--show-require)
  (office-reader-deck--show-set-screen (unless (eq office-reader-deck--show-screen 'black) 'black)))

(defun office-reader-deck-show-white ()
  "White screen; again returns to the slide."
  (interactive)
  (office-reader-deck--show-require)
  (office-reader-deck--show-set-screen (unless (eq office-reader-deck--show-screen 'white) 'white)))

(defun office-reader-deck-show-goto (digit)
  "Add DIGIT (a character) to the slide number RET jumps to."
  (interactive (list last-command-event))
  (office-reader-deck--show-require)
  (unless (and (characterp digit) (<= ?0 digit ?9))
    (user-error "Not a digit: %S" digit))
  (setq office-reader-deck--show-digits (concat office-reader-deck--show-digits (string digit)))
  (message "Go to slide %s (RET)" office-reader-deck--show-digits))

(defun office-reader-deck-show-all-slides (index)
  "Pick slide INDEX from a list of every slide and show it."
  (interactive
   (let* ((deck office-reader-deck--source)
          (doc (buffer-local-value 'office-reader--doc deck))
          (choices (mapcar (lambda (i) (cons (format "%d. %s" (1+ i) (office-reader-deck--title doc i)) i))
                           (number-sequence 0 (1- (buffer-local-value 'office-reader--page-count deck))))))
     (list (cdr (assoc (completing-read "Slide: " choices nil t) choices)))))
  (office-reader-deck--show-require)
  (office-reader-deck--show-go index))

(defun office-reader-deck--show-use-tool (tool message)
  "Make TOOL the mouse tool of the running show and say MESSAGE."
  (office-reader-deck--show-require)
  (setq office-reader-deck--show-tool tool)
  (message "%s" message))

(defun office-reader-deck-show-pen ()
  "Draw on the slides with the mouse."
  (interactive)
  (office-reader-deck--show-use-tool 'pen "Pen: drag to draw; C-a for the pointer"))

(defun office-reader-deck-show-highlighter ()
  "Highlight on the slides with the mouse."
  (interactive)
  (office-reader-deck--show-use-tool 'highlighter "Highlighter: drag to highlight; C-a for the pointer"))

(defun office-reader-deck-show-laser ()
  "Point with a laser dot that follows the mouse while the button is down."
  (interactive)
  (office-reader-deck--show-use-tool 'laser "Laser pointer: hold the button; C-a for the pointer"))

(defun office-reader-deck-show-eraser ()
  "Erase the pen and highlighter strokes the mouse is dragged over."
  (interactive)
  (office-reader-deck--show-use-tool 'eraser "Eraser: drag over strokes; C-a for the pointer"))

(defun office-reader-deck-show-erase-all ()
  "Erase every pen and highlighter stroke on the shown slide."
  (interactive)
  (office-reader-deck--show-require)
  (puthash office-reader-deck--show-index nil office-reader-deck--show-ink)
  (office-reader-deck--show-draw))

(defun office-reader-deck-show-pointer ()
  "Use the mouse as the arrow pointer again (clicks advance)."
  (interactive)
  (office-reader-deck--show-use-tool 'pointer "Pointer"))

(defun office-reader-deck--show-mouse-fraction ()
  "Position of the mouse on the whole slide as fractions (X . Y); the centre when unknown."
  (let* ((pos (mouse-pixel-position))
         (win (office-reader-deck--show-window))
         (origin (office-reader-deck--image-origin win))
         (width (get-text-property (point-min) 'office-reader-deck-width))
         (height (get-text-property (point-min) 'office-reader-deck-height))
         (edges (window-inside-pixel-edges win))
         (zoom (or (car office-reader-deck--show-zoom) 1.0)))
    (if (and (eq (car pos) (window-frame win)) (cadr pos) origin width height)
        (cons (/ (- (cadr pos) (nth 0 edges) (car origin)) (* zoom width))
              (/ (- (cddr pos) (nth 1 edges) (cdr origin)) (* zoom height)))
      (cons 0.5 0.5))))

(defun office-reader-deck-show-zoom-in ()
  "Magnify the shown slide around the mouse (up to 4 times); the pen is off while zoomed."
  (interactive)
  (office-reader-deck--show-require)
  (let ((factor (min 4.0 (* 1.5 (or (car office-reader-deck--show-zoom) 1.0))))
        (centre (office-reader-deck--show-mouse-fraction)))
    (setq office-reader-deck--show-zoom
          (cons factor (if office-reader-deck--show-zoom (cdr office-reader-deck--show-zoom) centre)))
    (office-reader-deck--show-draw)))

(defun office-reader-deck-show-zoom-reset ()
  "Show the whole slide again."
  (interactive)
  (office-reader-deck--show-require)
  (setq office-reader-deck--show-zoom nil)
  (office-reader-deck--show-draw))

(defun office-reader-deck-show-end ()
  "End the show and return to the deck at the last shown slide."
  (interactive)
  (office-reader-deck--show-require)
  (let ((deck office-reader-deck--source)
        (index office-reader-deck--show-index)
        (frame office-reader-deck--show-frame)
        (winconf office-reader-deck--show-winconf)
        (show (current-buffer)))
    (when (buffer-live-p office-reader-deck--presenter)
      (kill-buffer office-reader-deck--presenter))
    (cond ((frame-live-p frame) (delete-frame frame))
          (winconf (set-window-configuration winconf)))
    (kill-buffer show)
    (when (buffer-live-p deck)
      (switch-to-buffer deck)
      (office-reader-deck-goto index))))

;;;; Files

(defun office-reader-deck-new (file)
  "Create a presentation with one title slide, save it as FILE and visit it."
  (interactive (list (read-file-name "New presentation: " nil nil nil "presentation.pptx")))
  (office-reader-require-module 'deck)
  (let ((path (expand-file-name (if (file-name-extension file) file (concat file ".pptx")))))
    (when (file-exists-p path)
      (user-error "%s already exists" path))
    (office-reader-deck-dyn-save (office-reader-deck-dyn-new) path)
    (find-file path)))

(defun office-reader-deck-open (file)
  "Visit presentation FILE."
  (interactive (list (read-file-name "Open presentation: ")))
  (find-file file))

(defun office-reader-deck-info ()
  "Show the presentation's file information."
  (interactive)
  (office-reader-document-info))

(defun office-reader-deck-bookmark-make-record ()
  "Bookmark record of the current slide."
  `(,(format "%s: slide %d" (buffer-name) (1+ office-reader--current-page))
    (filename . ,(buffer-file-name))
    (slide . ,office-reader--current-page)
    (handler . office-reader-deck-bookmark-jump)))

;;;###autoload
(defun office-reader-deck-bookmark-jump (bookmark)
  "Jump to the slide of BOOKMARK."
  (declare-function bookmark-prop-get "bookmark")
  (switch-to-buffer (find-file-noselect (bookmark-prop-get bookmark 'filename)))
  (when (derived-mode-p 'office-reader-deck-mode)
    (office-reader-deck-goto (or (bookmark-prop-get bookmark 'slide) 0))))

(defun office-reader-deck--imenu-goto (_name index &rest _)
  "Imenu jump to slide INDEX."
  (when (integerp index)
    (office-reader-deck-goto index)))

(setf (alist-get 'deck office-reader-engine-overrides)
      '(("file.new" . office-reader-deck-new)
        ("file.open" . office-reader-deck-open)
        ("file.save" . office-reader-save)
        ("file.saveAs" . office-reader-write-file)
        ("file.close" . kill-current-buffer)
        ("file.revert" . office-reader-deck-revert)
        ("file.info" . office-reader-deck-info)
        ("window.next" . office-reader-deck-next-pane)
        ("edit.undo" . office-reader-deck-undo)
        ("edit.redo" . office-reader-deck-redo)
        ("edit.paste" . office-reader-deck-paste)
        ("edit.delete" . office-reader-deck-delete-forward)
        ("edit.deselect" . office-reader-deck-escape)
        ("slide.first" . office-reader-deck-home)
        ("slide.last" . office-reader-deck-end)
        ("show.fromStart" . office-reader-deck-show-from-start)
        ("show.fromCurrent" . office-reader-deck-show-from-current)))

(setf (alist-get 'deck office-reader-engine-params)
      `(("slide.move" . ,(lambda ()
                            (append
                             (list :to (1- (read-number "Move the slide to position: "
                                                        (1+ office-reader--current-page))))
                             (when (office-reader-deck--selected-slides)
                               (list :ids (plist-get (office-reader-deck-dyn-selection
                                                      (office-reader-deck--doc))
                                                     :slides))))))
        ("slide.rename" . ,(lambda () (list :name (read-string "Slide name: "))))
        ("slide.layout" . ,(lambda ()
                              (list :layout (completing-read
                                             "Layout: "
                                             '("title" "titleAndContent" "sectionHeader" "twoContent"
                                               "comparison" "titleOnly" "blank" "contentWithCaption"
                                               "pictureWithCaption")
                                             nil t))))
        ("show.customShow" . ,(lambda ()
                                 (list :name (read-string "Custom show name: ")
                                       :slides (vconcat
                                                (mapcar (lambda (s) (1- (string-to-number s)))
                                                        (split-string (read-string "Slides (e.g. 1 3 4): ")
                                                                      "[ ,]+" t))))))))

;;;; Mode

(defvar-keymap office-reader-deck-view-base-map
  :doc "Bindings of every deck view keymap besides the command map's."
  "<wheel-down>" #'office-reader-deck-mouse-wheel
  "<wheel-up>" #'office-reader-deck-mouse-wheel
  "C-<wheel-up>" #'office-reader-deck-zoom-in
  "C-<wheel-down>" #'office-reader-deck-zoom-out
  "SPC" #'office-reader-deck-next-slide
  "DEL" #'office-reader-deck-prev-slide
  "<down-mouse-3>" #'office-reader-deck-context-menu
  "<mouse-3>" #'ignore)

(defvar-keymap office-reader-deck-edit-base-map
  :doc "Bindings of every deck edit keymap: typing, keys and the mouse go to the engine."
  "<remap> <self-insert-command>" #'office-reader-deck-self-insert
  "<remap> <undo>" #'office-reader-deck-undo
  "<remap> <undo-only>" #'office-reader-deck-undo
  "<remap> <advertised-undo>" #'office-reader-deck-undo
  "<remap> <undo-redo>" #'office-reader-deck-redo
  "<remap> <vundo>" #'office-reader-deck-undo-history
  "<remap> <forward-char>" #'office-reader-deck-nudge-right
  "<remap> <backward-char>" #'office-reader-deck-nudge-left
  "<remap> <next-line>" #'office-reader-deck-nudge-down
  "<remap> <previous-line>" #'office-reader-deck-nudge-up
  "<remap> <forward-word>" #'office-reader-deck-caret-word-forward
  "<remap> <backward-word>" #'office-reader-deck-caret-word-backward
  "<remap> <move-beginning-of-line>" #'office-reader-deck-home
  "<remap> <move-end-of-line>" #'office-reader-deck-end
  "<remap> <delete-char>" #'office-reader-deck-delete-forward
  "<remap> <delete-forward-char>" #'office-reader-deck-delete-forward
  "<remap> <delete-backward-char>" #'office-reader-deck-delete-backward
  "<remap> <newline>" #'office-reader-deck-newline
  "RET" #'office-reader-deck-newline
  "S-<return>" #'office-reader-deck-line-break
  "DEL" #'office-reader-deck-delete-backward
  "<backspace>" #'office-reader-deck-delete-backward
  "<deletechar>" #'office-reader-deck-delete-forward
  "C-x C-s" #'save-buffer
  "<down-mouse-1>" #'office-reader-deck-mouse-down
  "<mouse-1>" #'ignore
  "<drag-mouse-1>" #'ignore
  "<double-down-mouse-1>" #'ignore
  "<double-mouse-1>" #'office-reader-deck-mouse-double
  "<triple-down-mouse-1>" #'ignore
  "<triple-mouse-1>" #'office-reader-deck-mouse-triple
  "<down-mouse-3>" #'office-reader-deck-context-menu
  "<mouse-3>" #'ignore
  "<wheel-down>" #'office-reader-deck-mouse-wheel
  "<wheel-up>" #'office-reader-deck-mouse-wheel)

(defvar-keymap office-reader-deck-edit-map
  :doc "User bindings for deck edit mode; they take precedence over generated keys.")

(defun office-reader-deck--prepare-keymaps (view edit)
  "Give the generated VIEW and EDIT keymaps the deck base keymaps.
Printable keys in EDIT type text, as on a slide."
  (set-keymap-parent view office-reader-deck-view-base-map)
  (set-keymap-parent edit office-reader-deck-edit-base-map)
  (dolist (map (list view edit))
    (keymap-set map "<down-mouse-3>" #'office-reader-deck-context-menu))
  (map-keymap (lambda (key binding)
                (when (and (characterp key) (<= ?\s key ?~) (not (eq binding 'office-reader-deck-self-insert)))
                  (define-key edit (vector key) #'office-reader-deck-self-insert)))
              edit))

;; The format maps carry their own bindings; do not inherit `special-mode-map'.
(set-keymap-parent office-reader-mode-map nil)

;;;###autoload
(define-derived-mode office-reader-deck-mode office-reader-mode "Deck"
  "Major mode for presentations (.pptx; .ppt and .pps read-only).
Opens read-only with the slide filling the window;
\\[office-reader-deck-toggle-layout] shows thumbnails, slide and notes;
\\[office-reader-toggle-read-only] edits with the mouse and keyboard;
F5 presents.  Keys, menus and the context menu come from
command-map/deck.eld; `office-reader-deck-mode-map' and
`office-reader-deck-edit-map' hold user bindings that win over them."
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'deck)))
    (office-reader-deck--prepare-keymaps view edit)
    (setq office-reader-format 'deck
          office-reader--view-map (make-composed-keymap office-reader-deck-mode-map view)
          office-reader--edit-map (make-composed-keymap office-reader-deck-edit-map edit)
          office-reader--view-mode 'slide
          buffer-undo-list t
          office-reader-deck--renders (make-hash-table :test #'equal)
          office-reader-deck--thumbs (make-hash-table)
          office-reader-deck--layout (if (eq office-reader-deck-initial-view 'deck) 'deck 'slide)
          office-reader-deck--layout-pending (eq office-reader-deck-initial-view 'deck)))
  (setq-local revert-buffer-function #'office-reader-deck--revert-buffer)
  (setq-local bookmark-make-record-function #'office-reader-deck-bookmark-make-record)
  (setq-local imenu-default-goto-function #'office-reader-deck--imenu-goto)
  (setq-local mode-line-position '((:eval (office-reader-deck--mode-line))))
  (setq-local office-reader-context-target-function #'office-reader-deck--context-target)
  (add-hook 'read-only-mode-hook #'office-reader-deck--after-read-only 90 t)
  (add-hook 'window-size-change-functions #'office-reader-deck--window-size-change nil t)
  (add-hook 'window-buffer-change-functions #'office-reader-deck--window-buffer-change nil t)
  (add-hook 'kill-buffer-hook #'office-reader-deck--kill-panes nil t)
  (add-hook 'office-reader-dark-mode-hook #'office-reader-deck--dark-changed nil t)
  (office-reader-require-module 'deck)
  (when (buffer-file-name)
    (office-reader-deck--load)))

(defun office-reader-deck-download-module ()
  "Download the prebuilt deck module."
  (interactive)
  (office-reader-download-module 'deck))

(defun office-reader-deck-build-module ()
  "Build the deck module from source."
  (interactive)
  (office-reader-build-module 'deck))

(require 'office-reader-deck-panes)
(require 'office-reader-deck-views)

(provide 'office-reader-deck)
;;; office-reader-deck.el ends here
