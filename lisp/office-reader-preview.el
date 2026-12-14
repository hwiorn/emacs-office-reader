;;; office-reader-preview.el --- Previews of documents, comics and images as a public API -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Reads a document without a document buffer and answers with something a
;; caller can show: an image spec, or a string where images cannot be shown.
;; Dired, image-dired, dirvish, consult and embark use it, and so can any
;; other code.
;;
;;   (office-reader-preview-file FILE &optional PAGE WIDTH HEIGHT)
;;       image spec (or text string), cached by file name and mtime
;;   (office-reader-preview-buffer FILE &optional PAGE)
;;       fill the reusable preview buffer and return it
;;   (office-reader-preview-display FILE &optional PAGE ACTION)
;;       show that buffer with `display-buffer'
;;   (office-reader-preview-render FILE &optional PAGE MAX-PX OPENED)
;;       (TYPE . DATA) bytes of one page, no spec
;;   (office-reader-preview-register FORMAT &key render text pages)
;;       how a format that cannot use the backend generics is previewed
;;
;; Which files are documents is decided by `office-reader-formats'; a format
;; that registers itself needs nothing here when its backend renders pages
;; (`office-reader-backend-render-page').  PAGE is 0-based.  The design is
;; docs/specs/2026-12-13-dired-integration-design.md.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'image)
(require 'image-file)
(require 'office-reader)
(require 'office-reader-core)

(defgroup office-reader-preview nil
  "Previews of office-reader documents."
  :group 'office-reader)

(defcustom office-reader-preview-width 480
  "Default width and height bound of a preview, in pixels."
  :type 'integer)

(defcustom office-reader-preview-cache-size 64
  "Previews `office-reader-preview-file' keeps; the oldest are dropped."
  :type 'integer)

(defcustom office-reader-preview-text-limit 2000
  "Characters of text a preview shows where images cannot be displayed."
  :type 'integer)

(defcustom office-reader-preview-display-action
  '(display-buffer-in-side-window (side . right) (window-width . 0.4)
                                  (preserve-size . (t . nil)))
  "`display-buffer' action of `office-reader-preview-display'."
  :type 'sexp)

(defconst office-reader-preview-buffer-name "*Office Reader Preview*"
  "Name of the reusable preview buffer.")

;;;; Documents without a buffer

(defun office-reader-preview-format-of (file)
  "Format symbol of FILE in `office-reader-formats', or nil."
  (let ((case-fold-search t))
    (car (cl-find-if (lambda (entry)
                       (when-let* ((regexp (plist-get (cdr entry) :regexp)))
                         (string-match-p regexp file)))
                     office-reader-formats))))

(defun office-reader-preview-engine-of (file)
  "Format whose engine shows FILE: its registered format, or the `:backend' that replaces it."
  (when-let* ((format (office-reader-preview-format-of file)))
    (or (plist-get (alist-get format office-reader-formats) :backend) format)))

(defun office-reader-preview-image-file-p (file)
  "Non-nil when FILE is a plain image Emacs can show."
  (and (string-match-p (image-file-name-regexp) file)
       (not (office-reader-preview-format-of file))))

(defun office-reader-preview-open (file)
  "Open FILE with its module and return (FORMAT . DOC).
Signal a `user-error' when the format's Lisp or module is missing."
  (let* ((registered (or (office-reader-preview-format-of file)
                         (user-error "%s is not an office-reader document" (file-name-nondirectory file))))
         (entry (alist-get registered office-reader-formats))
         (library (plist-get entry :library))
         ;; A format may be shown by another one's engine (AZW4 is a PDF).
         (format (or (plist-get entry :backend) registered)))
    (unless (or (null library) (require (intern library) nil t))
      (user-error "Library %s of the %s format is missing" library registered))
    (office-reader-require-module format)
    (cons format (office-reader-backend-open format (file-truename file) nil))))

;;;; Per-format previews

(defvar office-reader-preview-formats nil
  "Alist FORMAT -> plist (:render :text :pages).\nSee `office-reader-preview-register'.")

(cl-defun office-reader-preview-register (format &key render text pages)
  "Preview documents of FORMAT with RENDER, TEXT and PAGES.
Each is called with OPENED, a (FORMAT . DOC): RENDER also with FILE, PAGE
and MAX-PX and returns (TYPE . DATA) with TYPE a symbol such as `png' or
`svg'; TEXT with FILE and PAGE and returns a string; PAGES returns the number
of pages.  Omitted ones use the backend generics."
  (setf (alist-get format office-reader-preview-formats)
        (list :render render :text text :pages pages)))

(defun office-reader-preview--hook (opened key)
  "Function KEY of the registration of OPENED's format, or nil."
  (plist-get (alist-get (car opened) office-reader-preview-formats) key))

(defun office-reader-preview-page-count (opened)
  "Number of pages of OPENED, a (FORMAT . DOC)."
  (if-let* ((fn (office-reader-preview--hook opened :pages)))
      (funcall fn opened)
    (office-reader-backend-page-count (car opened) (cdr opened))))

(defun office-reader-preview--check-page (file opened page)
  "Signal a `user-error' unless PAGE exists in OPENED (document FILE)."
  (let ((count (office-reader-preview-page-count opened)))
    (unless (and (>= page 0) (< page count))
      (user-error "%s has no page %d (it has %d)" (file-name-nondirectory file) (1+ page) count))))

(defun office-reader-preview-render (file &optional page max-px opened)
  "Render 0-based PAGE (default 0) of the document FILE as (TYPE . DATA).
The longer side is MAX-PX pixels when given.  OPENED, a (FORMAT . DOC) from
`office-reader-preview-open', saves opening FILE again."
  (let* ((opened (or opened (office-reader-preview-open file)))
         (page (or page 0)))
    (office-reader-preview--check-page file opened page)
    (if-let* ((fn (office-reader-preview--hook opened :render)))
        (funcall fn opened file page max-px)
      (let* ((format (car opened))
             (doc (cdr opened))
             (size (office-reader-backend-page-size format doc page))
             (longest (max 1 (car size) (cdr size)))
             (scale (if max-px (/ (float max-px) longest) 1.0)))
        (office-reader-backend-render-page format doc page scale 0 nil)))))

(defun office-reader-preview--excerpt (text)
  "TEXT cut to `office-reader-preview-text-limit' characters."
  (truncate-string-to-width (string-trim text) office-reader-preview-text-limit))

(defun office-reader-preview-text (file &optional page opened)
  "Text of PAGE (0-based, default 0) of the document FILE for a text-only preview."
  (let* ((opened (or opened (office-reader-preview-open file)))
         (page (or page 0))
         (text (if-let* ((fn (office-reader-preview--hook opened :text)))
                   (funcall fn opened file page)
                 (condition-case nil
                     (office-reader-backend-text (car opened) (cdr opened))
                   (error nil)))))
    (if (and text (not (string-empty-p (string-trim text))))
        (office-reader-preview--excerpt text)
      (format "(%s has no text to show)" (file-name-nondirectory file)))))

;;;; Full text

(defun office-reader-preview-document-text (opened file)
  "Whole text of the document OPENED (a (FORMAT . DOC)) read from FILE.
Formats whose backend has no text answer with the text of each page."
  (condition-case nil
      (office-reader-backend-text (car opened) (cdr opened))
    (user-error
     (mapconcat (lambda (page)
                  (if-let* ((fn (office-reader-preview--hook opened :text)))
                      (funcall fn opened file page)
                    ""))
                (number-sequence 0 (1- (office-reader-preview-page-count opened)))
                "\n\n"))))

;;;; Tiles and the formats the backends do not render

(defun office-reader-preview--bytes (string)
  "STRING as unibyte UTF-8 bytes, the form image data has."
  (let ((bytes (encode-coding-string string 'utf-8 t)))
    (if (multibyte-string-p bytes) (string-to-unibyte bytes) bytes)))

(defun office-reader-preview--escape (text)
  "TEXT with the XML special characters escaped."
  (xml-escape-string (or text "")))

(defun office-reader-preview-tile (title &optional lines)
  "SVG data of a tile headed TITLE with the strings LINES below it."
  (let ((y 100))
    (office-reader-preview--bytes
     (concat
     "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"256\" height=\"256\" viewBox=\"0 0 256 256\">"
     "<rect width=\"256\" height=\"256\" rx=\"14\" fill=\"#f1f3f4\" stroke=\"#9aa0a6\"/>"
     "<text x=\"128\" y=\"74\" font-size=\"34\" font-family=\"sans-serif\" font-weight=\"bold\" "
     "text-anchor=\"middle\" fill=\"#3c4043\">" (office-reader-preview--escape title) "</text>"
     (mapconcat
      (lambda (line)
        (prog1 (format "<text x=\"128\" y=\"%d\" font-size=\"14\" font-family=\"sans-serif\" text-anchor=\"middle\" fill=\"#5f6368\">%s</text>"
                       y (office-reader-preview--escape
                          (truncate-string-to-width line 30 nil nil "…")))
          (cl-incf y 22)))
      (seq-take lines 6) "")
     "</svg>"))))

(defun office-reader-preview--sniff (data)
  "Image type symbol of the bytes DATA, or nil."
  (cond ((string-prefix-p "\x89PNG" data) 'png)
        ((string-prefix-p "\xff\xd8" data) 'jpeg)
        ((string-prefix-p "GIF8" data) 'gif)
        ((string-match-p "\\`[ \t\n]*<\\(?:\\?xml\\|svg\\)" data) 'svg)))

(defun office-reader-preview--epub-render (opened _file _page _max-px)
  "Cover image of the EPUB OPENED, or a tile with its title and author."
  (let* ((doc (cdr opened))
         (cover (office-reader-epub-dyn-cover doc))
         (data (and cover (office-reader-epub-dyn-resource doc cover nil)))
         (type (and data (office-reader-preview--sniff data))))
    (if type
        (cons type data)
      (let ((meta (office-reader-epub-dyn-metadata doc)))
        (cons 'svg (office-reader-preview-tile
                    "EPUB" (delq nil (list (car (plist-get meta :title))
                                           (car (plist-get meta :creator))))))))))

(defun office-reader-preview--cell (cell)
  "Displayed text of the viewport CELL; an empty cell is nil or has no text."
  (format "%s" (or (and (arrayp cell) (aref cell 0)) "")))

(defun office-reader-preview--grid-render (opened _file page _max-px)
  "SVG of the first rows of sheet PAGE of the spreadsheet OPENED."
  (let* ((doc (cdr opened))
         (sheet (aref (vconcat (office-reader-grid-dyn-sheets doc)) page))
         (rows 14) (cols 6) (cw 96) (rh 24)
         (vp (office-reader-grid-dyn-viewport doc page 0 0 rows cols))
         (cells (aref vp 4))
         (height (+ 30 (* rh (length cells))))
         (width (+ 10 (* cw cols))))
    (cons 'svg
          (office-reader-preview--bytes
           (concat
           (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">"
                   width height width height)
           (format "<rect width=\"%d\" height=\"%d\" fill=\"#ffffff\"/>" width height)
           (format "<text x=\"6\" y=\"18\" font-size=\"13\" font-family=\"sans-serif\" font-weight=\"bold\" fill=\"#188038\">%s</text>"
                   (office-reader-preview--escape (aref sheet 0)))
           (cl-loop for row across cells for r from 0
                    concat (cl-loop for cell across row for c from 0
                                    concat (format "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"none\" stroke=\"#dadce0\"/><text x=\"%d\" y=\"%d\" font-size=\"12\" font-family=\"sans-serif\" fill=\"#202124\">%s</text>"
                                                   (+ 5 (* c cw)) (+ 26 (* r rh)) cw rh
                                                   (+ 9 (* c cw)) (+ 42 (* r rh))
                                                   (office-reader-preview--escape
                                                    (truncate-string-to-width
                                                     (office-reader-preview--cell cell) 12 nil nil "…")))))
           "</svg>")))))

(defun office-reader-preview--grid-text (opened _file page)
  "Tab separated text of sheet PAGE of the spreadsheet OPENED."
  (if (fboundp 'office-reader-grid--sheet-text)
      (office-reader-grid--sheet-text (cdr opened) page)
    (let ((vp (office-reader-grid-dyn-viewport (cdr opened) page 0 0 30 10)))
      (mapconcat (lambda (row)
                   (mapconcat (lambda (cell) (office-reader-preview--cell cell)) row "\t"))
                 (aref vp 4) "\n"))))

(declare-function office-reader-epub-dyn-cover "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-resource "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-metadata "office-reader-epub-dyn")
(declare-function office-reader-grid-dyn-sheets "office-reader-grid-dyn")
(declare-function office-reader-grid-dyn-viewport "office-reader-grid-dyn")

(office-reader-preview-register 'epub :render #'office-reader-preview--epub-render
                                :pages (lambda (_) 1))
(office-reader-preview-register 'grid :render #'office-reader-preview--grid-render
                                :text #'office-reader-preview--grid-text
                                :pages (lambda (opened)
                                         (length (office-reader-grid-dyn-sheets (cdr opened)))))

;;;; Information

(defun office-reader-preview--parse-info (string)
  "Alist of (KEY . VALUE) from the \"key  value\" lines of the info STRING."
  (let (result)
    (dolist (line (split-string (or string "") "\n" t))
      (when (string-match "\\`\\([^ \t]+\\)[ \t]+\\(.*\\)\\'" line)
        (let ((value (string-trim (match-string 2 line))))
          (unless (member value '("" "nil"))
            (push (cons (downcase (match-string 1 line)) value) result)))))
    (nreverse result)))

(defun office-reader-preview-info-alist (file)
  "Alist of facts about FILE.
Keys: `format', `size', `mtime', `pages', `title', `author'.  Keys the
document does not have are absent; a document that cannot be opened gives
`error' with the reason."
  (let* ((attributes (file-attributes file))
         (format (office-reader-preview-format-of file))
         (info (list (cons 'size (file-attribute-size attributes))
                     (cons 'mtime (file-attribute-modification-time attributes)))))
    (when format
      (push (cons 'format format) info)
      (condition-case err
          (let* ((opened (office-reader-preview-open file))
                 (meta (office-reader-preview--parse-info
                        (condition-case nil
                            (office-reader-backend-info (car opened) (cdr opened))
                          (error nil)))))
            (push (cons 'pages (office-reader-preview-page-count opened)) info)
            (dolist (key '(title author))
              (when-let* ((value (cdr (assoc (symbol-name key) meta))))
                (push (cons key value) info))))
        (error (push (cons 'error (error-message-string err)) info))))
    (nreverse info)))

(defun office-reader-preview-summary (file)
  "One line about FILE: name, format, size, pages, title and author."
  (let* ((info (office-reader-preview-info-alist file))
         (pages (alist-get 'pages info))
         (parts (delq nil
                      (list (and (alist-get 'format info)
                                 (upcase (symbol-name (alist-get 'format info))))
                            (file-size-human-readable (alist-get 'size info))
                            (and pages (format "%d page%s" pages (if (= pages 1) "" "s")))
                            (alist-get 'title info)
                            (alist-get 'author info)
                            (alist-get 'error info)))))
    (format "%s  %s" (file-name-nondirectory file) (string-join parts " · "))))

;;;; Image specs

(defun office-reader-preview--images-p ()
  "Non-nil when the selected frame can display images."
  (display-images-p))

(defun office-reader-preview--spec (type data width height)
  "Image spec of the TYPE bytes DATA bounded by WIDTH and HEIGHT."
  (create-image data type t :max-width width :max-height height))

(defvar office-reader-preview--cache (make-hash-table :test #'equal)
  "(TRUENAME PAGE WIDTH HEIGHT MTIME) -> image spec or string.")
(defvar office-reader-preview--cache-order nil "Keys of the cache, newest first.")

(defun office-reader-preview-clear-cache ()
  "Forget every cached preview."
  (interactive)
  (clrhash office-reader-preview--cache)
  (setq office-reader-preview--cache-order nil))

(defun office-reader-preview--cache-put (key value)
  "Cache VALUE under KEY, dropping the oldest entries past the size limit."
  (puthash key value office-reader-preview--cache)
  (push key office-reader-preview--cache-order)
  (while (> (length office-reader-preview--cache-order) (max 1 office-reader-preview-cache-size))
    (remhash (car (last office-reader-preview--cache-order)) office-reader-preview--cache)
    (setq office-reader-preview--cache-order (butlast office-reader-preview--cache-order))))

(defun office-reader-preview--compute (file page width height)
  "Image spec or text of PAGE of FILE bounded by WIDTH and HEIGHT; not cached."
  (cond
   ((file-directory-p file) (format "%s/" (file-name-nondirectory (directory-file-name file))))
   ((office-reader-preview-image-file-p file)
    (if (office-reader-preview--images-p)
        (create-image file nil nil :max-width width :max-height height)
      (office-reader-preview-summary file)))
   ((office-reader-preview-format-of file)
    (let ((opened (office-reader-preview-open file)))
      (if (office-reader-preview--images-p)
          (let ((image (office-reader-preview-render file page (max width (or height 0)) opened)))
            (office-reader-preview--spec (car image) (cdr image) width height))
        (concat (office-reader-preview-summary file) "\n\n"
                (office-reader-preview-text file page opened)))))
   (t (user-error "%s is not previewable" (file-name-nondirectory file)))))

(defun office-reader-preview-file (file &optional page width height)
  "Preview of PAGE (0-based, default 0) of FILE: an image spec, or a string.
WIDTH and HEIGHT bound the image in pixels (default
`office-reader-preview-width').  The result is a text string when the
frame cannot display images, and for a file that cannot be read (the
reason).  Results for the same file, mtime, page and size are cached.
FILE may be a document, a comic, or a plain image."
  (let* ((file (expand-file-name file))
         (page (or page 0))
         (width (or width office-reader-preview-width))
         (key (list (file-truename file) page width height (office-reader-preview--images-p)
                    (file-attribute-modification-time (file-attributes file)))))
    (or (gethash key office-reader-preview--cache)
        (condition-case err
            (let ((value (office-reader-preview--compute file page width height)))
              (office-reader-preview--cache-put key value)
              value)
          (error (error-message-string err))))))

;;;; The preview buffer

(defvar-local office-reader-preview--file nil "File the preview buffer shows.")
(defvar-local office-reader-preview--page 0 "0-based page the preview buffer shows.")
(defvar-local office-reader-preview--count 1 "Pages of the file the preview buffer shows.")
(defvar-local office-reader-preview--opened nil
  "(KEY . (FORMAT . DOC)) of the document the preview buffer keeps open.")

(defvar-keymap office-reader-preview-mode-map
  :doc "Keymap of `office-reader-preview-mode'."
  "n" #'office-reader-preview-next-page
  "p" #'office-reader-preview-previous-page
  "SPC" #'office-reader-preview-next-page
  "DEL" #'office-reader-preview-previous-page)

(define-derived-mode office-reader-preview-mode special-mode "Office-Preview"
  "Preview of one page of a document, comic or image."
  (setq-local cursor-type nil)
  (setq-local truncate-lines t))

(defun office-reader-preview--document (file)
  "Open FILE for the preview buffer, reusing the handle while FILE is unchanged."
  (let ((key (cons (file-truename file)
                   (file-attribute-modification-time (file-attributes file)))))
    (unless (equal (car office-reader-preview--opened) key)
      (setq office-reader-preview--opened nil)
      (setq office-reader-preview--opened (cons key (office-reader-preview-open file))))
    (cdr office-reader-preview--opened)))

(defun office-reader-preview--fill (file page)
  "Fill the current buffer with PAGE (0-based) of FILE."
  (let ((inhibit-read-only t)
        (header (file-name-nondirectory (directory-file-name file))))
    (erase-buffer)
    (setq office-reader-preview--file file
          office-reader-preview--page 0
          office-reader-preview--count 1)
    (condition-case err
        (cond
         ((file-directory-p file) (insert "(directory)"))
         ((office-reader-preview-image-file-p file)
          (insert (if (office-reader-preview--images-p)
                      (propertize " " 'display (office-reader-preview-file file))
                    (office-reader-preview-summary file))))
         ((office-reader-preview-format-of file)
          (let* ((opened (office-reader-preview--document file))
                 (count (max 1 (office-reader-preview-page-count opened)))
                 (page (max 0 (min page (1- count)))))
            (setq office-reader-preview--page page
                  office-reader-preview--count count
                  header (format "%s  page %d / %d" header (1+ page) count))
            (if (office-reader-preview--images-p)
                (let ((image (office-reader-preview-render file page office-reader-preview-width opened)))
                  (insert (propertize " " 'display
                                      (office-reader-preview--spec
                                       (car image) (cdr image) office-reader-preview-width
                                       office-reader-preview-width))))
              (insert (office-reader-preview-text file page opened)))))
         (t (insert (format "%s  (not a document)" header))))
      (error (insert (error-message-string err))))
    (setq header-line-format (concat " " header))
    (goto-char (point-min))))

(defun office-reader-preview-buffer (file &optional page)
  "Fill the reusable preview buffer with PAGE (0-based) of FILE and return it.
Show it with `display-buffer' or `office-reader-preview-display'."
  (let ((buffer (get-buffer-create office-reader-preview-buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'office-reader-preview-mode)
        (office-reader-preview-mode))
      (office-reader-preview--fill (expand-file-name file) (or page 0)))
    buffer))

(defun office-reader-preview-display (file &optional page action)
  "Show PAGE of FILE in the preview buffer; return its window.
ACTION is a `display-buffer' action, `office-reader-preview-display-action'
by default."
  (display-buffer (office-reader-preview-buffer file page)
                  (or action office-reader-preview-display-action)))

(defun office-reader-preview--move (delta)
  "Show the page DELTA pages from the shown one in the preview buffer."
  (let ((buffer (get-buffer office-reader-preview-buffer-name)))
    (unless (and buffer (buffer-local-value 'office-reader-preview--file buffer))
      (user-error "No preview to turn the pages of"))
    (with-current-buffer buffer
      (let ((target (+ office-reader-preview--page delta)))
        (when (< target 0) (user-error "First page"))
        (when (>= target office-reader-preview--count) (user-error "Last page"))
        (office-reader-preview--fill office-reader-preview--file target)))))

(defun office-reader-preview-next-page (&optional n)
  "Show the page N (default 1) pages on in the preview buffer."
  (interactive "p")
  (office-reader-preview--move (or n 1)))

(defun office-reader-preview-previous-page (&optional n)
  "Show the page N (default 1) pages back in the preview buffer."
  (interactive "p")
  (office-reader-preview--move (- (or n 1))))

(defun office-reader-preview-previewable-p (file)
  "Non-nil when FILE is a document, comic or image this package can preview."
  (and (stringp file) (not (file-directory-p file))
       (or (office-reader-preview-format-of file) (office-reader-preview-image-file-p file))
       t))

;;;; Integrations (each only when the package is present)

(defun office-reader-preview-consult-state ()
  "Consult state function previewing the file candidate in a side window.
Use it as the `:state' of `consult--read' over files."
  (let (window)
    (lambda (action candidate)
      (pcase action
        ('preview
         (if (and candidate (file-exists-p candidate) (office-reader-preview-previewable-p candidate))
             (setq window (office-reader-preview-display (expand-file-name candidate)))
           (when (window-live-p window) (delete-window window) (setq window nil))))
        ((or 'exit 'return)
         (when (window-live-p window) (delete-window window) (setq window nil)))))))

(declare-function consult--read "consult")

;;;###autoload
(defun office-reader-preview-find-file ()
  "Read a file, previewing the candidate under point when consult is present."
  (interactive)
  (find-file
   (if (require 'consult nil t)
       (consult--read (directory-files default-directory nil directory-files-no-dot-files-regexp)
                      :prompt "File: " :require-match t
                      :state (office-reader-preview-consult-state))
     (read-file-name "File: " nil nil t))))

;;;###autoload
(defun office-reader-preview-embark-file (file)
  "Preview the embark target FILE."
  (interactive "fPreview file: ")
  (office-reader-preview-display file))

(defvar embark-file-map)
(with-eval-after-load 'embark
  (keymap-set embark-file-map "P" #'office-reader-preview-embark-file))

(defun office-reader-preview-dirvish-dispatcher (file _ext _preview-window _dv)
  "Dirvish preview dispatcher: FILE as the preview buffer.
Return nil when FILE is not previewable."
  (when (office-reader-preview-previewable-p file)
    `(buffer . ,(office-reader-preview-buffer file))))

(defvar dirvish-preview-dispatchers)
(defun office-reader-preview--install-dirvish ()
  "Register the dirvish dispatcher (dirvish calls `office-reader' by name)."
  (when (fboundp 'dirvish-define-preview)
    (eval '(dirvish-define-preview office-reader (file ext preview-window dv)
             "Preview of an office document, comic or image through office-reader."
             (office-reader-preview-dirvish-dispatcher file ext preview-window dv))
          t)
    (add-to-list 'dirvish-preview-dispatchers 'office-reader)))

(with-eval-after-load 'dirvish
  (office-reader-preview--install-dirvish))

(provide 'office-reader-preview)
;;; office-reader-preview.el ends here
