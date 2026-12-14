;;; office-reader-epub.el --- EPUB reading and source-first editing mode  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `office-reader-epub-mode' reads EPUB 2/3 books with the module
;; `office-reader-epub-dyn' (rbook plus our own CFI and archive code).
;;
;; - Reflowable books are rendered with shr, one chapter at a time
;;   (paginated: SPC/n turn window-height pages and cross chapter ends) or
;;   the whole book in one buffer (continuous, \\[office-reader-epub-toggle-paginated]).
;;   Fixed-layout books show each page as its image.
;; - Every text piece of a chapter carries its index in the module's CFI
;;   node list as the `office-reader-epub-node' text property, so a position
;;   becomes an EPUB CFI and back: the last position is saved per file in
;;   `office-reader-epub-places-file', bookmarks store CFIs.
;; - TOC, links, footnote popups, history, read-aloud (macOS `say' or
;;   speech-dispatcher `spd-say', sentence by sentence with a highlight).
;; - Editing is source first: \\[office-reader-epub-open-chapter-source] opens
;;   the chapter XHTML in an nXML buffer whose edits update the preview
;;   live.  In edit mode (\\[office-reader-toggle-read-only]) text typed in the
;;   preview is written into the source text node it came from, so undo and
;;   redo are source-buffer undo and redo.  Metadata, split/merge,
;;   resources and validation (with epubcheck when installed) work on the
;;   book; saving rewrites only changed archive entries.

;;; Code:

(require 'cl-lib)
(require 'dom)
(require 'face-remap)
(require 'shr)
(require 'subr-x)
(require 'text-property-search)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-commands)

(declare-function office-reader-epub-dyn-refusal "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-open "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-metadata "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-spine "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-toc "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-rendition "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-chapter-xhtml "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-chapter-annotated "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-resource "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-cfi-resolve "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-cfi-make "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-set-chapter "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-set-metadata "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-split-chapter "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-merge-chapters "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-add-resource "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-remove-resource "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-rename-resource "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-undo "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-redo "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-undo-labels "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-validate "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-save "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-modified-p "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-origin "office-reader-epub-dyn")
(declare-function bookmark-prop-get "bookmark")
(declare-function bookmark-get-filename "bookmark")
(declare-function bookmark-delete "bookmark")
(declare-function bookmark-maybe-load-default-file "bookmark")
(declare-function nxml-mode "nxml-mode")
(declare-function office-reader-epub--draw-annotations "office-reader-epub-reading")
(declare-function office-reader-epub--search-draw "office-reader-epub-search")
(declare-function office-reader-epub--mark-soft-hyphens "office-reader-epub-layout")
(declare-function office-reader-epub--typeset "office-reader-epub-layout")
(declare-function office-reader-epub--fit-windows "office-reader-epub-layout")
(declare-function office-reader-epub--remember-settings "office-reader-epub-reading")
(declare-function office-reader-epub--restore-settings "office-reader-epub-reading")
(declare-function office-reader-epub-progress "office-reader-epub-reading")
(declare-function follow-scroll-up "follow")
(declare-function follow-scroll-down "follow")
(declare-function office-reader-gesture-tap "office-reader-gesture")

(defvar shr-fill-text)
(defvar bookmark-alist)

(defgroup office-reader-epub nil
  "EPUB mode of office-reader."
  :group 'office-reader
  :prefix "office-reader-epub-")

(defcustom office-reader-epub-continuous nil
  "Non-nil opens books as one continuous scroll instead of chapter pages."
  :type 'boolean)

(defcustom office-reader-epub-places-file
  (locate-user-emacs-file "office-reader-epub-places.eld")
  "File remembering the last reading position (a CFI) of each book."
  :type 'file)

(defcustom office-reader-epub-restore-position t
  "Non-nil returns to the saved position when a book is opened."
  :type 'boolean)

(defcustom office-reader-epub-live-preview t
  "Non-nil updates the preview while a chapter source buffer is edited."
  :type 'boolean)

(defcustom office-reader-epub-live-delay 0.3
  "Seconds after the last source edit before the preview updates."
  :type 'number)

(defcustom office-reader-epub-speech-program nil
  "Program that speaks one sentence given as its last argument.
nil finds macOS `say' or speech-dispatcher's `spd-say'."
  :type '(choice (const :tag "Find automatically" nil) file))

(defcustom office-reader-epub-themes
  '((light . nil)
    (dark . (:background "#1e1e1e" :foreground "#d4d4d4"))
    (sepia . (:background "#f4ecd8" :foreground "#5b4636")))
  "Reading themes cycled by `office-reader-epub-theme': name to face attributes."
  :type '(alist :key-type symbol :value-type plist))

(defface office-reader-epub-reading
  '((t :inherit highlight))
  "Face of the sentence being read aloud.")

;;;; Buffer state

(cl-defstruct (office-reader-epub--piece (:constructor office-reader-epub--piece-make))
  "A text piece of a chapter: the module's CFI node and its source span."
  path offset text start end shown)

(defvar-local office-reader-epub--spine nil "Spine items (plists) as a vector.")
(defvar-local office-reader-epub--toc nil "Table of contents tree.")
(defvar-local office-reader-epub--fixed nil "Non-nil for a fixed-layout book.")
(defvar-local office-reader-epub--chapter 0 "Spine index shown in paginated mode.")
(defvar-local office-reader-epub--continuous nil "Non-nil shows every chapter.")
(defvar-local office-reader-epub--pieces nil "Hash of spine index to a vector of pieces.")
(defvar-local office-reader-epub--sources nil "Hash of archive path to its source buffer.")
(defvar-local office-reader-epub--back nil "Locations to go back to.")
(defvar-local office-reader-epub--forward nil "Locations to go forward to.")
(defvar-local office-reader-epub--theme 'light "Current reading theme.")
(defvar-local office-reader-epub--theme-cookie nil "Face remapping of the theme.")
(defvar-local office-reader-epub--rendering nil "Non-nil while the preview is redrawn.")
(defvar-local office-reader-epub--live t "Non-nil while source edits update the preview.")
(defvar-local office-reader-epub--reading nil "Read-aloud state plist.")
(defvar-local office-reader-epub--findings nil "Validation findings buffer.")
(defvar-local office-reader-epub--book nil "Book buffer of a source, TOC or findings buffer.")

;;;; Small helpers

(defun office-reader-epub--doc ()
  "The book of the current buffer; signal when there is none."
  (or office-reader--doc (user-error "No EPUB book in this buffer")))

(defun office-reader-epub--book-buffer ()
  "The book buffer the current buffer belongs to."
  (let ((book (if (derived-mode-p 'office-reader-epub-mode) (current-buffer) office-reader-epub--book)))
    (unless (buffer-live-p book)
      (user-error "No EPUB book for this buffer"))
    book))

(defmacro office-reader-epub--in-book (&rest body)
  "Run BODY in the book buffer of the current buffer."
  (declare (indent 0))
  `(with-current-buffer (office-reader-epub--book-buffer) ,@body))

(defun office-reader-epub--count ()
  "Number of spine items."
  (length office-reader-epub--spine))

(defun office-reader-epub--path (index)
  "Archive path of spine item INDEX."
  (plist-get (aref office-reader-epub--spine index) :href))

(defun office-reader-epub--index-of-path (path)
  "Spine index of archive PATH, or nil."
  (cl-position path office-reader-epub--spine :key (lambda (s) (plist-get s :href)) :test #'equal))

(defun office-reader-epub--normalize (path)
  "PATH with \".\" and \"..\" segments resolved."
  (let (out)
    (dolist (seg (split-string path "/"))
      (pcase seg
        ((or "" ".") nil)
        (".." (pop out))
        (_ (push seg out))))
    (mapconcat #'identity (nreverse out) "/")))

(defun office-reader-epub--resolve (base ref)
  "Resolve link REF from archive path BASE: (PATH . FRAGMENT), or nil if external.
A query is dropped, a path starting with \"/\" is relative to the archive root."
  (unless (or (string-match-p "\\`[a-zA-Z][a-zA-Z0-9+.-]*:" ref) (string-empty-p ref))
    (let* ((hash (string-search "#" ref))
           (locator (if hash (substring ref 0 hash) ref))
           (file (decode-coding-string
                  (url-unhex-string (car (split-string locator "?")))
                  'utf-8))
           (fragment (and hash (substring ref (1+ hash))))
           (path (cond ((string-empty-p file) base)
                       ((string-prefix-p "/" file) (office-reader-epub--normalize file))
                       (t (office-reader-epub--normalize
                           (concat (or (file-name-directory base) "") file))))))
      (cons path (and fragment (not (string-empty-p fragment)) fragment)))))

(defun office-reader-epub--escape (string)
  "STRING escaped for XML text."
  (replace-regexp-in-string "[&<>]" (lambda (c) (pcase c ("&" "&amp;") ("<" "&lt;") (_ "&gt;")))
                            string t t))

(defun office-reader-epub--entity (name)
  "Character of XML entity NAME (without & and ;), or nil."
  (cond ((string-prefix-p "#x" name) (string-to-number (substring name 2) 16))
        ((string-prefix-p "#" name) (string-to-number (substring name 1)))
        (t (pcase name ("amp" ?&) ("lt" ?<) ("gt" ?>) ("quot" ?\") ("apos" ?') ("nbsp" ?\u00a0)))))

(defun office-reader-epub--text-map (string &optional entities)
  "Whitespace-collapsed, trimmed STRING with the index of each character.
Return (TEXT . INDICES): INDICES[J] is where character J of TEXT starts in
STRING and its last element is where the trimmed content ends.  With
ENTITIES, STRING is raw XML text and each entity counts as one character."
  (let ((n (length string)) (i 0) chars)
    (while (< i n)
      (let ((c (aref string i)))
        (if (and entities (eq c ?&)
                 (eq (string-match "&\\(#[0-9]+\\|#x[0-9a-fA-F]+\\|[a-zA-Z]+\\);" string i) i)
                 (office-reader-epub--entity (match-string 1 string)))
            (progn (push (list (office-reader-epub--entity (match-string 1 string)) i (match-end 0))
                         chars)
                   (setq i (match-end 0)))
          (push (list c i (1+ i)) chars)
          (setq i (1+ i)))))
    (let (out idx space (end 0))
      (dolist (ch (nreverse chars))
        (if (memq (car ch) '(?\s ?\t ?\n ?\r ?\f))
            (when (and out (not space)) (setq space (nth 1 ch)))
          (when space
            (push ?\s out)
            (push space idx)
            (setq space nil))
          (push (car ch) out)
          (push (nth 1 ch) idx)
          (setq end (nth 2 ch))))
      (cons (apply #'string (nreverse out)) (vconcat (nreverse idx) (list end))))))

(defun office-reader-epub--map-index (indices position)
  "Index J of the character of a text map INDICES that holds POSITION."
  (let ((j 0) (last (1- (length indices))))
    (while (and (< j last) (<= (aref indices (1+ j)) position) (< (1+ j) last))
      (setq j (1+ j)))
    (if (and (= j (1- last)) (>= position (aref indices last))) last j)))

(defun office-reader-epub--piece-spans (annotated)
  "Source spans (START . END) of the text pieces of ANNOTATED chapter XHTML."
  (let ((pos 0) (removed 0) spans)
    (while (string-match "<span data-cfi-node=\"[0-9]+\">" annotated pos)
      (let* ((open-beg (match-beginning 0))
             (open-end (match-end 0))
             (close (string-search "</span>" annotated open-end))
             (start (- open-beg removed)))
        (setq removed (+ removed (- open-end open-beg)))
        (push (cons start (- close removed)) spans)
        (setq removed (+ removed 7)
              pos (+ close 7))))
    (nreverse spans)))

;;;; Rendering

(defun office-reader-epub--image-spec (data)
  "Image descriptor of image DATA fitted to the window, or nil."
  (when-let* ((type (image-type-from-data data)))
    (let* ((edges (window-inside-pixel-edges))
           (w (max 100 (- (nth 2 edges) (nth 0 edges) 16)))
           (h (max 100 (- (nth 3 edges) (nth 1 edges) 16))))
      (list 'image :type type :data data :max-width w :max-height h :ascent 'center))))

(defun office-reader-epub--insert-image (href alt chapter-path)
  "Insert image HREF of CHAPTER-PATH, or ALT in text frames."
  (let* ((target (office-reader-epub--resolve chapter-path href))
         (path (car target))
         (start (point))
         (data (and path (office-reader--can-display-images-p)
                    (condition-case err
                        (office-reader-epub-dyn-resource office-reader--doc path nil)
                      (rust-error
                       (message "office-reader: image %s not shown: %s" path
                                (error-message-string err))
                       nil))))
         (spec (and data (office-reader-epub--image-spec data))))
    (insert (if spec (propertize (or alt "*") 'display spec) (format "[%s]" (or alt "image"))))
    (add-text-properties start (point) (list 'office-reader-epub-image path 'help-echo path))))

(defvar office-reader-epub--render-path nil "Archive path of the chapter being rendered.")

(defun office-reader-epub--shr-span (dom)
  "Render a span; keep the CFI node index of annotated text pieces."
  (let ((node (dom-attr dom 'data-cfi-node))
        (start (point)))
    (shr-generic dom)
    (when node
      (put-text-property start (point) 'office-reader-epub-node (string-to-number node)))))

(defun office-reader-epub--shr-img (dom &rest _)
  "Render an img from the book's archive."
  (office-reader-epub--insert-image (or (dom-attr dom 'src) "") (dom-attr dom 'alt)
                                    office-reader-epub--render-path))

(defun office-reader-epub--shr-a (dom)
  "Render a link; links are followed in the book, not with a browser."
  (let ((start (point))
        (href (dom-attr dom 'href))
        (type (concat (or (dom-attr dom 'epub:type) "") " " (or (dom-attr dom 'type) "")
                      " " (or (dom-attr dom 'role) ""))))
    (shr-tag-a dom)
    (when href
      (remove-text-properties start (point) '(keymap nil follow-link nil))
      (add-text-properties start (point)
                           (list 'office-reader-epub-link href
                                 'office-reader-epub-noteref
                                 (and (string-match-p "noteref" type) t)
                                 'mouse-face 'highlight)))))

(defun office-reader-epub--parse-html (xhtml)
  "DOM of XHTML."
  (unless (fboundp 'libxml-parse-html-region)
    (user-error "office-reader: this Emacs lacks libxml2, needed to render EPUB chapters"))
  (with-temp-buffer
    (insert xhtml)
    (libxml-parse-html-region (point-min) (point-max))))

;;;; KEPUB

;; A Kobo book wraps each sentence in <span class="koboSpan" id="kobo.N.M">.
;; The wrappers stay in the file (Kobo's reading position and highlights use
;; their ids); reading ignores them where they would split text.

(defun office-reader-epub--kobo-span-p (node)
  "Non-nil when DOM NODE is a `koboSpan' wrapper."
  (and (consp node) (eq (dom-tag node) 'span)
       (string-match-p "\\(?:\\`\\|[ \t\n]\\)koboSpan\\(?:[ \t\n]\\|\\'\\)" (or (dom-attr node 'class) ""))))

(defun office-reader-epub--unwrap-kobo-spans (node)
  "DOM NODE with every `koboSpan' replaced by its content, adjacent text merged."
  (if (not (consp node))
      node
    (let (out)
      (dolist (child (dom-children node))
        (let ((child (office-reader-epub--unwrap-kobo-spans child)))
          (dolist (piece (if (office-reader-epub--kobo-span-p child) (dom-children child) (list child)))
            (if (and (stringp piece) (stringp (car out)))
                (setcar out (concat (car out) piece))
              (push piece out)))))
      `(,(dom-tag node) ,(dom-attributes node) ,@(nreverse out)))))

(defun office-reader-epub--kobo-parent (path)
  "CFI path of the element holding the `koboSpan' text piece PATH, or nil."
  (and (string-match "\\`\\(.*\\)/[0-9]+\\[kobo\\.[^]/]*\\]/[0-9]+\\'" path)
       (match-string 1 path)))

(defun office-reader-epub--join-nodes (nodes)
  "Text of the chapter pieces NODES, one line per element.
Sentences wrapped in `koboSpan's of one element run on, as in the plain book."
  (let (out parent)
    (dolist (node nodes)
      (let ((this (office-reader-epub--kobo-parent (car node))))
        (when out
          (push (if (and this (equal this parent)) "" "\n") out))
        (push (nth 2 node) out)
        (setq parent this)))
    (apply #'concat (nreverse out))))

(defun office-reader-epub--insert-fixed-page (index)
  "Insert the image of fixed-layout page INDEX."
  (let* ((path (office-reader-epub--path index))
         (xhtml (office-reader-epub-dyn-chapter-xhtml office-reader--doc index))
         (src (and (string-match "<\\(?:img[^>]*?\\bsrc\\|image[^>]*?\\bhref\\)=\"\\([^\"]+\\)\"" xhtml)
                   (match-string 1 xhtml))))
    (if src
        (office-reader-epub--insert-image src (format "page %d" (1+ index)) path)
      (insert (format "[page %d]" (1+ index))))
    (insert "\n")))

(defun office-reader-epub--insert-chapter (index)
  "Insert spine item INDEX at point and record its text pieces."
  (let ((start (point))
        (path (office-reader-epub--path index)))
    (cond
     ((null path)
      (insert (format "[%s is not in the book's manifest]"
                      (plist-get (aref office-reader-epub--spine index) :idref)))
      (puthash index [] office-reader-epub--pieces))
     (office-reader-epub--fixed
      (office-reader-epub--insert-fixed-page index)
      (puthash index [] office-reader-epub--pieces))
     (t
      (let* ((annotated (office-reader-epub-dyn-chapter-annotated office-reader--doc index))
             (spans (office-reader-epub--piece-spans (car annotated)))
             (pieces (cl-loop for (p o text) in (cdr annotated)
                              for (s . e) in spans
                              collect (office-reader-epub--piece-make :path p :offset o :text text
                                                                      :start s :end e)))
             (dom (office-reader-epub--parse-html (car annotated)))
             (body (office-reader-epub--mark-soft-hyphens (or (car (dom-by-tag dom 'body)) dom)))
             (office-reader-epub--render-path path)
             (shr-external-rendering-functions
              (append '((span . office-reader-epub--shr-span)
                        (img . office-reader-epub--shr-img)
                        (a . office-reader-epub--shr-a))
                      shr-external-rendering-functions))
             (shr-fill-text nil)
             (shr-use-fonts (display-graphic-p))
             (shr-inhibit-images nil))
        (save-restriction
          (narrow-to-region (point) (point))
          (shr-insert-document `(html nil ,body))
          (office-reader-epub--typeset (point-min) (point-max))
          (goto-char (point-max)))
        (puthash index (vconcat pieces) office-reader-epub--pieces))))
    (unless (bolp) (insert "\n"))
    (insert "\n")
    (put-text-property start (point) 'office-reader-epub-spine index)
    (office-reader-epub--protect start (point))
    (unless office-reader-epub--fixed
      (office-reader-epub--record-shown index start (point)))))

(defun office-reader-epub--protect (start end)
  "Make text between START and END that is not a text piece read-only.
Insertion stays possible at both ends of every piece."
  (let ((pos start))
    (while (< pos end)
      (let ((next (next-single-property-change pos 'office-reader-epub-node nil end)))
        (unless (get-text-property pos 'office-reader-epub-node)
          ;; Text may be added at the end of the piece before the run, not inside it.
          (add-text-properties pos next '(read-only t rear-nonsticky (read-only)))
          (when (< (1+ pos) next)
            (add-text-properties (1+ pos) next '(front-sticky (read-only)))))
        (setq pos next)))))

(defun office-reader-epub--piece-region (index node &optional bounds)
  "Region (BEG . END) of piece NODE of chapter INDEX in the buffer, or nil."
  (let* ((bounds (or bounds (office-reader-epub--chapter-bounds index)))
         (beg nil) (end nil) (pos (car bounds)))
    (while (and pos (< pos (cdr bounds)))
      (let ((next (next-single-property-change pos 'office-reader-epub-node nil (cdr bounds))))
        (when (eql (get-text-property pos 'office-reader-epub-node) node)
          (setq beg (or beg pos) end next))
        (setq pos next)))
    (and beg (cons beg end))))

(defun office-reader-epub--record-shown (index start end)
  "Store the text the preview shows for each piece of chapter INDEX (START..END)."
  (let ((pieces (gethash index office-reader-epub--pieces)))
    (dotimes (k (length pieces))
      (let ((region (office-reader-epub--piece-region index k (cons start end))))
        (setf (office-reader-epub--piece-shown (aref pieces k))
              (if region (buffer-substring-no-properties (car region) (cdr region)) ""))))))

(defun office-reader-epub--chapter-bounds (index)
  "Region (BEG . END) of chapter INDEX in the buffer, or nil."
  (save-excursion
    (goto-char (point-min))
    (when-let* ((match (text-property-search-forward 'office-reader-epub-spine index #'eql)))
      (cons (prop-match-beginning match) (prop-match-end match)))))

(defun office-reader-epub--chapter-at (&optional pos)
  "Spine index of the chapter at POS (default point)."
  (let ((pos (or pos (point))))
    (or (get-text-property pos 'office-reader-epub-spine)
        (and (> pos (point-min)) (get-text-property (1- pos) 'office-reader-epub-spine))
        office-reader-epub--chapter)))

(defun office-reader-epub--render ()
  "Redraw the book: the current chapter, or every chapter in continuous mode."
  (let ((inhibit-read-only t)
        (office-reader-epub--rendering t)
        (modified (buffer-modified-p)))
    (erase-buffer)
    (clrhash office-reader-epub--pieces)
    (if office-reader-epub--continuous
        (dotimes (i (office-reader-epub--count))
          (office-reader-epub--insert-chapter i))
      (when (> (office-reader-epub--count) 0)
        (office-reader-epub--insert-chapter office-reader-epub--chapter)))
    (goto-char (point-min))
    (set-buffer-modified-p modified)
    (office-reader-epub--draw-annotations)
    (office-reader-epub--search-draw)
    (force-mode-line-update)))

(defun office-reader-epub--rerender-chapter (index)
  "Redraw chapter INDEX in place when it is shown, keeping the position."
  (when-let* ((bounds (office-reader-epub--chapter-bounds index)))
    (let* ((here (point))
           (inside (and (>= here (car bounds)) (< here (cdr bounds))))
           (offset (- here (car bounds)))
           (inhibit-read-only t)
           (office-reader-epub--rendering t)
           (modified (buffer-modified-p)))
      (goto-char (car bounds))
      (delete-region (car bounds) (cdr bounds))
      (office-reader-epub--insert-chapter index)
      (goto-char (if inside
                     (min (+ (car bounds) offset) (max (point-min) (1- (point))))
                   here))
      (set-buffer-modified-p modified)
      (office-reader-epub--draw-annotations))))

;;;; Positions: CFI

(defun office-reader-epub--piece-at (pos)
  "(INDEX NODE . BEG) of the text piece at or after POS in its chapter, or nil."
  (let* ((index (office-reader-epub--chapter-at pos))
         (bounds (office-reader-epub--chapter-bounds index)))
    (when bounds
      (let ((p (max pos (car bounds))))
        (unless (get-text-property p 'office-reader-epub-node)
          (setq p (next-single-property-change p 'office-reader-epub-node nil (cdr bounds))))
        (when (and (< p (cdr bounds)) (get-text-property p 'office-reader-epub-node))
          (let ((node (get-text-property p 'office-reader-epub-node)))
            (list index node (car (office-reader-epub--piece-region index node bounds)))))))))

(defun office-reader-epub-cfi-at (&optional pos)
  "EPUB CFI of POS (default point), or nil where there is no text."
  (when-let* ((hit (office-reader-epub--piece-at (or pos (point)))))
    (pcase-let* ((`(,index ,node ,beg) hit)
                 (piece (aref (gethash index office-reader-epub--pieces) node))
                 (shown (office-reader-epub--text-map (office-reader-epub--piece-shown piece)))
                 (text (office-reader-epub--text-map (office-reader-epub--piece-text piece)))
                 (j (office-reader-epub--map-index (cdr shown) (max 0 (- (or pos (point)) beg))))
                 (char (aref (cdr text) (min j (1- (length (cdr text)))))))
      (office-reader-epub-dyn-cfi-make office-reader--doc index
                                       (office-reader-epub--piece-path piece)
                                       (+ (office-reader-epub--piece-offset piece) char)))))

(defun office-reader-epub--show-chapter (index)
  "Make chapter INDEX present in the buffer."
  (unless (or office-reader-epub--continuous (= index office-reader-epub--chapter))
    (setq office-reader-epub--chapter index)
    (office-reader-epub--render)))

(defun office-reader-epub--cfi-position (cfi)
  "Show the chapter of CFI and return the buffer position it names."
  (pcase-let ((`(,index . ,offset) (office-reader-epub-dyn-cfi-resolve office-reader--doc cfi)))
    (office-reader-epub--show-chapter index)
    (let* ((bounds (office-reader-epub--chapter-bounds index))
           (pieces (gethash index office-reader-epub--pieces))
           (k 0) (rest offset))
      (while (and (< (1+ k) (length pieces))
                  (>= rest (length (office-reader-epub--piece-text (aref pieces k)))))
        (setq rest (- rest (length (office-reader-epub--piece-text (aref pieces k))))
              k (1+ k)))
      (or (when-let* ((piece (and (< k (length pieces)) (aref pieces k)))
                      (region (office-reader-epub--piece-region index k bounds)))
            (let* ((text (office-reader-epub--text-map (office-reader-epub--piece-text piece)))
                   (shown (office-reader-epub--text-map (office-reader-epub--piece-shown piece)))
                   (j (office-reader-epub--map-index (cdr text) rest)))
              (min (cdr region)
                   (+ (car region) (aref (cdr shown) (min j (1- (length (cdr shown)))))))))
          (car bounds)))))

(defun office-reader-epub--location ()
  "Current location: (:spine INDEX :cfi CFI-OR-NIL)."
  (list :spine (office-reader-epub--chapter-at) :cfi (office-reader-epub-cfi-at)))

(defun office-reader-epub--goto-location (location)
  "Go to LOCATION from `office-reader-epub--location'."
  (let ((cfi (plist-get location :cfi))
        (index (plist-get location :spine)))
    (if cfi
        (goto-char (office-reader-epub--cfi-position cfi))
      (office-reader-epub--show-chapter (min index (1- (office-reader-epub--count))))
      (goto-char (car (office-reader-epub--chapter-bounds index))))
    (office-reader-epub--recenter)))

(defun office-reader-epub--recenter ()
  "Show point at the top of the selected window when it shows the book."
  (when (eq (window-buffer) (current-buffer))
    (set-window-start nil (line-beginning-position))))

(defun office-reader-epub--fragment-position (index fragment)
  "Position of element id FRAGMENT in chapter INDEX, or the chapter start."
  (let ((bounds (office-reader-epub--chapter-bounds index)))
    (or (and fragment
             (save-excursion
               (goto-char (car bounds))
               (when-let* ((match (text-property-search-forward
                                   'shr-target-id fragment
                                   (lambda (frag value) (if (listp value) (member frag value)
                                                          (equal frag value))))))
                 (and (< (prop-match-beginning match) (cdr bounds))
                      (prop-match-beginning match)))))
        (car bounds))))

(defun office-reader-epub-goto (index &optional fragment)
  "Show spine item INDEX at element FRAGMENT and record the jump in the history."
  (let ((index (max 0 (min index (1- (office-reader-epub--count))))))
    (push (office-reader-epub--location) office-reader-epub--back)
    (setq office-reader-epub--forward nil)
    (office-reader-epub--show-chapter index)
    (goto-char (office-reader-epub--fragment-position index fragment))
    (office-reader-epub--recenter)
    (force-mode-line-update)
    index))

;;;; Places (last position per file)

(defun office-reader-epub--read-places ()
  "Alist of file to saved location."
  (when (file-readable-p office-reader-epub-places-file)
    (with-temp-buffer
      (insert-file-contents office-reader-epub-places-file)
      (condition-case nil (read (current-buffer)) (end-of-file nil)))))

(defun office-reader-epub-save-position ()
  "Remember the current location of the book in `office-reader-epub-places-file'."
  (interactive)
  (when (and office-reader--doc buffer-file-name)
    (let ((places (cons (cons (file-truename buffer-file-name) (office-reader-epub--location))
                        (assoc-delete-all (file-truename buffer-file-name)
                                          (office-reader-epub--read-places)))))
      (make-directory (file-name-directory (expand-file-name office-reader-epub-places-file)) t)
      (with-temp-file office-reader-epub-places-file
        (let ((print-length nil) (print-level nil))
          (insert ";; office-reader EPUB reading positions  -*- lisp-data -*-\n")
          (prin1 (seq-take places 500) (current-buffer))
          (insert "\n"))))))

(defun office-reader-epub--saved-location ()
  "Saved location of the visited book, or nil."
  (and buffer-file-name
       (cdr (assoc (file-truename buffer-file-name) (office-reader-epub--read-places)))))

(defun office-reader-epub-restore-position ()
  "Go to the last saved reading position of this book."
  (interactive)
  (let ((location (or (office-reader-epub--saved-location)
                      (user-error "No saved position for this book"))))
    (condition-case err
        (office-reader-epub--goto-location location)
      (rust-error (message "office-reader: saved position is invalid: %s" (error-message-string err))))))

;;;; Backend

(cl-defmethod office-reader-backend-open ((_ (eql epub)) file _password)
  (let ((file (expand-file-name file)))
    (condition-case err
        (office-reader-epub-dyn-open file)
      (rust-error
       (if-let* ((refusal (office-reader-epub-dyn-refusal file)))
           (user-error "%s" refusal)
         (signal (car err) (cdr err)))))))
(cl-defmethod office-reader-backend-page-count ((_ (eql epub)) doc)
  (length (office-reader-epub-dyn-spine doc)))
(cl-defmethod office-reader-backend-text ((_ (eql epub)) doc)
  (mapconcat (lambda (i) (office-reader-epub--join-nodes
                          (cdr (office-reader-epub-dyn-chapter-annotated doc i))))
             (number-sequence 0 (1- (length (office-reader-epub-dyn-spine doc)))) "\n\n"))
(cl-defmethod office-reader-backend-outline ((_ (eql epub)) doc)
  (let (out)
    (cl-labels ((walk (nodes level)
                  (dolist (n nodes)
                    (push (list level (plist-get n :label) (plist-get n :spine)) out)
                    (walk (plist-get n :children) (1+ level)))))
      (walk (office-reader-epub-dyn-toc doc) 1))
    (nreverse out)))
(cl-defmethod office-reader-backend-info ((_ (eql epub)) doc)
  (let ((md (office-reader-epub-dyn-metadata doc)))
    (mapconcat (lambda (pair) (format "%s: %s" (substring (symbol-name (car pair)) 1)
                                      (if (listp (cadr pair)) (string-join (cadr pair) "; ") (cadr pair))))
               (seq-partition md 2) "\n")))
(defun office-reader-epub--converted-p (doc)
  "Non-nil when DOC was converted from MOBI, AZW3 or FB2 and is read-only."
  (not (equal (office-reader-epub-dyn-origin doc) "epub")))

(cl-defmethod office-reader-backend-editable-p ((_ (eql epub)) doc)
  (and (not office-reader-epub--fixed)
       (not (office-reader-epub--converted-p doc))))
(cl-defmethod office-reader-backend-uneditable-reason ((_ (eql epub)) doc)
  (when (office-reader-epub--converted-p doc)
    (format "%s books are read-only; Save As EPUB (C-x C-w, a name ending in .epub) to edit a copy"
            (upcase (office-reader-epub-dyn-origin doc)))))
(cl-defmethod office-reader-backend-state ((_ (eql epub)) _doc)
  (list :collapsed t))
(cl-defmethod office-reader-backend-selection-rects ((_ (eql epub)) _doc)
  nil)
(cl-defmethod office-reader-backend-save-format ((_ (eql epub)) _file)
  "epub")
(cl-defmethod office-reader-backend-modified-p ((_ (eql epub)) doc)
  (office-reader-epub-dyn-modified-p doc))
(cl-defmethod office-reader-backend-save ((_ (eql epub)) doc file _save-format)
  (office-reader-epub--flush-sources)
  (condition-case err
      (office-reader-epub-dyn-save doc (expand-file-name file))
    (rust-error
     (if (office-reader-epub--converted-p doc)
         (user-error "%s" (cadr err))
       (signal (car err) (cdr err)))))
  (maphash (lambda (_path buf)
             (when (buffer-live-p buf)
               (with-current-buffer buf (set-buffer-modified-p nil))))
           office-reader-epub--sources))

;;;; Source buffers

(defvar-local office-reader-epub--source-path nil "Archive path of a source buffer.")
(defvar-local office-reader-epub--applied nil "Source text last given to the book.")
(defvar-local office-reader-epub--source-error nil "Last error applying the source, or nil.")
(defvar-local office-reader-epub--source-timer nil "Pending live preview update.")
(defvar-local office-reader-epub--source-inhibit nil "Non-nil while the source is changed from the preview.")

(defun office-reader-epub--source-buffer (index &optional create)
  "Source buffer of spine item INDEX; CREATE makes it when missing."
  (let* ((path (office-reader-epub--path index))
         (buf (gethash path office-reader-epub--sources)))
    (if (buffer-live-p buf)
        buf
      (when create
        (when (office-reader-epub--converted-p office-reader--doc)
          (user-error "%s" (office-reader-backend-uneditable-reason 'epub office-reader--doc)))
        (let ((book (current-buffer))
              (xhtml (office-reader-epub-dyn-chapter-xhtml office-reader--doc index)))
          (setq buf (generate-new-buffer (format "*EPUB source: %s %s*" (buffer-name) path)))
          (with-current-buffer buf
            (insert xhtml)
            (if (fboundp 'nxml-mode) (nxml-mode) (xml-mode))
            (setq office-reader-epub--book book
                  office-reader-epub--source-path path
                  office-reader-epub--applied xhtml)
            (office-reader-epub-source-mode 1)
            (set-buffer-modified-p nil)
            ;; Loading the text is not an edit: undo must not empty the chapter.
            (setq buffer-undo-list nil)
            (goto-char (point-min)))
          (puthash path buf office-reader-epub--sources)
          buf)))))

(defun office-reader-epub--source-changed (_beg _end _len)
  "Schedule the live preview update after a source edit."
  (unless office-reader-epub--source-inhibit
    (when (and (buffer-live-p office-reader-epub--book)
               (buffer-local-value 'office-reader-epub--live office-reader-epub--book))
      (when (timerp office-reader-epub--source-timer)
        (cancel-timer office-reader-epub--source-timer))
      (setq office-reader-epub--source-timer
            (run-with-timer office-reader-epub-live-delay nil
                            #'office-reader-epub--source-timer-fire (current-buffer))))))

(defun office-reader-epub--source-timer-fire (buffer)
  "Apply source BUFFER to its book (live preview)."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq office-reader-epub--source-timer nil)
      (office-reader-epub-source-apply))))

(defun office-reader-epub-source-apply ()
  "Give the source buffer's XHTML to the book and update the preview.
Return non-nil on success; malformed XML is reported and kept."
  (interactive)
  (let ((xhtml (buffer-substring-no-properties (point-min) (point-max)))
        (book office-reader-epub--book)
        (path office-reader-epub--source-path))
    (unless (buffer-live-p book)
      (user-error "The book of this source buffer was closed"))
    (if (equal xhtml office-reader-epub--applied)
        t
      (let ((index (with-current-buffer book (office-reader-epub--index-of-path path))))
        (unless index
          (user-error "%s is no longer in the book's spine" path))
        (condition-case err
            (progn
              (with-current-buffer book
                (office-reader-epub-dyn-set-chapter office-reader--doc index xhtml))
              (setq office-reader-epub--applied xhtml
                    office-reader-epub--source-error nil)
              (with-current-buffer book
                (office-reader-epub--rerender-chapter index)
                (set-buffer-modified-p (office-reader-epub-dyn-modified-p office-reader--doc)))
              t)
          (rust-error
           (setq office-reader-epub--source-error (error-message-string err))
           (message "office-reader: %s: %s" path office-reader-epub--source-error)
           nil))))))

(defun office-reader-epub--flush-sources ()
  "Apply every source buffer of the book; signal when one is malformed."
  (maphash (lambda (path buf)
             (when (buffer-live-p buf)
               (with-current-buffer buf
                 (when (timerp office-reader-epub--source-timer)
                   (cancel-timer office-reader-epub--source-timer)
                   (setq office-reader-epub--source-timer nil))
                 (unless (office-reader-epub-source-apply)
                   (user-error "Fix the XML of %s first: %s" path office-reader-epub--source-error)))))
           office-reader-epub--sources))

(defun office-reader-epub--unapplied-sources ()
  "Return live chapter source buffers with unapplied edits as (PATH . BUF)."
  (let (dirty)
    (when office-reader-epub--sources
      (maphash (lambda (path buf)
                 (when (buffer-live-p buf)
                   (with-current-buffer buf
                     (when (and office-reader-epub--applied
                                (not (equal (buffer-string) office-reader-epub--applied)))
                       (push (cons path buf) dirty)))))
               office-reader-epub--sources))
    (nreverse dirty)))

(defvar office-reader-epub--force-refresh nil
  "When non-nil, `office-reader-epub--refresh-sources' overwrites without prompting.")

(defun office-reader-epub--refresh-sources ()
  "Reload source buffers from the book after a structural change."
  (maphash (lambda (path buf)
             (cond ((not (buffer-live-p buf)) (remhash path office-reader-epub--sources))
                   ((not (office-reader-epub--index-of-path path))
                    (let ((dirty (with-current-buffer buf
                                   (and office-reader-epub--applied
                                        (not (equal (buffer-string) office-reader-epub--applied))))))
                      (when (or (not dirty) office-reader-epub--force-refresh
                                (and (not noninteractive)
                                     (yes-or-no-p (format "Discard unapplied source edits in removed chapter %s? " path))))
                        (remhash path office-reader-epub--sources)
                        (kill-buffer buf))))
                   (t (let ((xhtml (office-reader-epub-dyn-chapter-xhtml
                                    office-reader--doc (office-reader-epub--index-of-path path))))
                        (with-current-buffer buf
                          (let ((office-reader-epub--source-inhibit t)
                                (pos (point))
                                (dirty (and office-reader-epub--applied
                                            (not (equal (buffer-string) office-reader-epub--applied)))))
                            (when (and (not (equal xhtml (buffer-string)))
                                       (or (not dirty) office-reader-epub--force-refresh
                                           (and (not noninteractive)
                                                (yes-or-no-p (format "Overwrite unapplied source edits in %s? " path)))))
                              (erase-buffer)
                              (insert xhtml)
                              (goto-char (min pos (point-max)))
                              (setq office-reader-epub--applied xhtml))))))))
           office-reader-epub--sources))

(defun office-reader-epub-source-save ()
  "Apply the source and save the book."
  (interactive)
  (let ((book office-reader-epub--book))
    (with-current-buffer book
      (office-reader-save))))

(defun office-reader-epub-source-toggle-live-preview ()
  "Toggle live preview of the book of this source buffer."
  (interactive)
  (office-reader-epub--in-book (office-reader-epub-toggle-live-preview)))

(defvar-keymap office-reader-epub-source-mode-map
  "C-c C-c" #'office-reader-epub-source-apply
  "C-c C-v" #'office-reader-epub-source-to-preview
  "C-c C-p" #'office-reader-epub-source-toggle-live-preview
  "C-c |" #'office-reader-epub-split-chapter
  "C-c !" #'office-reader-epub-validate
  "<remap> <save-buffer>" #'office-reader-epub-source-save)

(define-minor-mode office-reader-epub-source-mode
  "Chapter XHTML of an EPUB book: edits update the book's preview.
\\{office-reader-epub-source-mode-map}"
  :lighter " EPUB-src"
  (if office-reader-epub-source-mode
      (add-hook 'after-change-functions #'office-reader-epub--source-changed nil t)
    (remove-hook 'after-change-functions #'office-reader-epub--source-changed t)))

(defun office-reader-epub--source-offset (pos)
  "Source buffer offset (0-based) of preview POS, or nil."
  (when-let* ((hit (office-reader-epub--piece-at pos)))
    (pcase-let* ((`(,index ,node ,beg) hit)
                 (piece (aref (gethash index office-reader-epub--pieces) node))
                 (src (office-reader-epub--source-buffer index t))
                 (raw (with-current-buffer src
                        (buffer-substring-no-properties
                         (1+ (office-reader-epub--piece-start piece))
                         (1+ (office-reader-epub--piece-end piece)))))
                 (raw-map (office-reader-epub--text-map raw t))
                 (shown (office-reader-epub--text-map (office-reader-epub--piece-shown piece)))
                 (j (office-reader-epub--map-index (cdr shown) (max 0 (- pos beg))))
                 (at (string-search (car shown) (car raw-map))))
      (+ (office-reader-epub--piece-start piece)
         (if at (aref (cdr raw-map) (min (+ at j) (1- (length (cdr raw-map))))) 0)))))

(defun office-reader-epub-open-chapter-source (&optional pos)
  "Edit the XHTML source of the chapter at POS (default point), at that text."
  (interactive)
  (office-reader-epub--in-book
    (let* ((pos (or pos (point)))
           (index (office-reader-epub--chapter-at pos))
           (src (office-reader-epub--source-buffer index t))
           (offset (office-reader-epub--source-offset pos)))
      (pop-to-buffer src)
      (when offset
        (goto-char (1+ offset)))
      src)))

(defun office-reader-epub-preview-to-source ()
  "Jump from the preview text at point to its source."
  (interactive)
  (office-reader-epub-open-chapter-source))

(defun office-reader-epub-source-to-preview ()
  "Jump from point in a chapter source buffer to the preview."
  (interactive)
  (unless office-reader-epub-source-mode
    (user-error "Not in an EPUB chapter source buffer"))
  (office-reader-epub-source-apply)
  (let ((offset (1- (point)))
        (path office-reader-epub--source-path)
        (book office-reader-epub--book))
    (with-current-buffer book
      (let* ((index (office-reader-epub--index-of-path path))
             (_ (office-reader-epub--show-chapter index))
             (pieces (gethash index office-reader-epub--pieces))
             (k (or (cl-position-if (lambda (p) (> (office-reader-epub--piece-end p) offset)) pieces)
                    (1- (length pieces))))
             (pos (if (< k 0)
                      (car (office-reader-epub--chapter-bounds index))
                    (let* ((piece (aref pieces k))
                           (region (office-reader-epub--piece-region index k))
                           (inside (max 0 (- offset (office-reader-epub--piece-start piece))))
                           (src (gethash path office-reader-epub--sources))
                           (raw (with-current-buffer src
                                  (buffer-substring-no-properties
                                   (1+ (office-reader-epub--piece-start piece))
                                   (1+ (office-reader-epub--piece-end piece)))))
                           (raw-map (office-reader-epub--text-map raw t))
                           (shown (office-reader-epub--text-map (office-reader-epub--piece-shown piece)))
                           (j (- (office-reader-epub--map-index (cdr raw-map) inside)
                                 (or (string-search (car shown) (car raw-map)) 0))))
                      (if region
                          (min (cdr region)
                               (+ (car region) (aref (cdr shown) (max 0 (min j (1- (length (cdr shown))))))))
                        (car (office-reader-epub--chapter-bounds index)))))))
        (goto-char pos)
        (pop-to-buffer book)
        (goto-char pos)
        pos))))

(defun office-reader-epub-toggle-live-preview ()
  "Toggle updating the preview while chapter sources are edited."
  (interactive)
  (setq office-reader-epub--live (not office-reader-epub--live))
  (message "Live preview %s" (if office-reader-epub--live "on" "off")))

;;;; Preview edits

(defun office-reader-epub--common-prefix (a b)
  "Length of the common prefix of strings A and B."
  (let ((n (min (length a) (length b))) (i 0))
    (while (and (< i n) (eq (aref a i) (aref b i))) (setq i (1+ i)))
    i))

(defun office-reader-epub--common-suffix (a b)
  "Length of the common suffix of strings A and B."
  (let ((n (min (length a) (length b))) (i 0))
    (while (and (< i n) (eq (aref a (- (length a) i 1)) (aref b (- (length b) i 1))))
      (setq i (1+ i)))
    i))

(defun office-reader-epub--write-piece (index node new-shown)
  "Write NEW-SHOWN, the edited preview text of piece NODE of INDEX, to the source.
Return non-nil when the piece structure changed and the chapter needs redrawing."
  (let* ((pieces (gethash index office-reader-epub--pieces))
         (piece (aref pieces node))
         (src (office-reader-epub--source-buffer index t)))
    (with-current-buffer src
      (unless (equal (buffer-string) office-reader-epub--applied)
        (unless (office-reader-epub-source-apply)
          (user-error "Fix the XML of %s first" office-reader-epub--source-path))))
    (setq pieces (gethash index office-reader-epub--pieces)
          piece (aref pieces node))
    (let* ((start (office-reader-epub--piece-start piece))
           (end (office-reader-epub--piece-end piece))
           (raw (with-current-buffer src (buffer-substring-no-properties (1+ start) (1+ end))))
           (raw-map (office-reader-epub--text-map raw t))
           (old (car (office-reader-epub--text-map (office-reader-epub--piece-shown piece))))
           (new (car (office-reader-epub--text-map new-shown)))
           (at (string-search old (car raw-map))))
      (unless (equal old new)
        (pcase-let ((`(,rs ,re ,text)
                     (if at
                         (let* ((p (office-reader-epub--common-prefix old new))
                                (s (min (office-reader-epub--common-suffix old new)
                                        (- (length old) p) (- (length new) p))))
                           (list (aref (cdr raw-map) (+ at p))
                                 (aref (cdr raw-map) (+ at (- (length old) s)))
                                 (substring new p (- (length new) s))))
                       (list 0 (length raw) new))))
          (let* ((escaped (office-reader-epub--escape text))
                 (delta (- (length escaped) (- re rs))))
            (with-current-buffer src
              (let ((office-reader-epub--source-inhibit t))
                (undo-boundary)
                (save-excursion
                  (goto-char (+ 1 start rs))
                  (delete-region (point) (+ 1 start re))
                  (insert escaped))
                (setq office-reader-epub--applied (buffer-string))))
            (setf (office-reader-epub--piece-end piece) (+ end delta))
            (cl-loop for k from (1+ node) below (length pieces)
                     for p = (aref pieces k)
                     do (cl-incf (office-reader-epub--piece-start p) delta)
                     do (cl-incf (office-reader-epub--piece-end p) delta))
            (office-reader-epub-dyn-set-chapter office-reader--doc index
                                                (with-current-buffer src office-reader-epub--applied)))))
      (setf (office-reader-epub--piece-shown piece) new-shown)
      (string-blank-p new))))

(defun office-reader-epub--after-change (beg end _len)
  "Write a preview text edit between BEG and END to the chapter source."
  (unless (or office-reader-epub--rendering buffer-read-only (null office-reader--doc))
    (let* ((index (or (get-text-property beg 'office-reader-epub-spine)
                      (and (> beg (point-min)) (get-text-property (1- beg) 'office-reader-epub-spine))))
           (node (or (get-text-property beg 'office-reader-epub-node)
                     (and (< end (point-max)) (get-text-property end 'office-reader-epub-node))
                     (and (> beg (point-min)) (get-text-property (1- beg) 'office-reader-epub-node)))))
      (when (and index node)
        (when (< beg end)
          (add-text-properties beg end (list 'office-reader-epub-node node
                                             'office-reader-epub-spine index)))
        (condition-case err
            (let* ((region (office-reader-epub--piece-region index node))
                   (text (if region (buffer-substring-no-properties (car region) (cdr region)) "")))
              (when (office-reader-epub--write-piece index node text)
                (run-at-time 0 nil #'office-reader-epub--deferred-rerender (current-buffer) index))
              (set-buffer-modified-p t))
          (error
           (message "office-reader: %s" (error-message-string err))
           (run-at-time 0 nil #'office-reader-epub--deferred-rerender (current-buffer) index)))))))

(defun office-reader-epub--deferred-rerender (buffer index)
  "Redraw chapter INDEX of BUFFER from the book."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (office-reader-epub--rerender-chapter index))))

(defun office-reader-epub--edit-source ()
  "Source buffer of this chapter's text edits, or nil."
  (office-reader-epub--source-buffer (office-reader-epub--chapter-at)))

(defun office-reader-epub--source-groups (src)
  "Undo groups of the source buffer SRC, newest first."
  (and src (with-current-buffer src
             (office-reader-epub--undo-groups (cons nil buffer-undo-list)))))

(defun office-reader-epub--structural (step)
  "Run the book's structural STEP (`undo' or `redo'); show the book as it is now."
  (office-reader-epub--require-editing)
  (when (office-reader-epub--unapplied-sources)
    (if noninteractive
        (user-error "Book has unapplied chapter source edits; apply or discard them before %s" step)
      (unless (yes-or-no-p (format "Book has unapplied chapter source edits; discard them and %s? " step))
        (user-error "Cancelled"))))
  (let ((office-reader-epub--force-refresh t)
        (label (condition-case err
                   (if (eq step 'undo)
                       (office-reader-epub-dyn-undo office-reader--doc)
                     (office-reader-epub-dyn-redo office-reader--doc))
                 (rust-error (user-error "%s" (cadr err))))))
    (office-reader-epub--reload-structure
     (min (or office-reader-epub--chapter 0)
          (1- (length (office-reader-epub-dyn-spine office-reader--doc)))))
    (set-buffer-modified-p t)
    (message "%s: %s" (if (eq step 'undo) "Undid" "Redid") label)))

(defun office-reader-epub--text-step (src step)
  "Undo or redo (STEP) one edit of the source buffer SRC; nil when it has none."
  (with-current-buffer src
    (let ((office-reader-epub--source-inhibit t))
      (condition-case nil
          (progn (undo-boundary)
                 (if (eq step 'undo) (undo-only) (undo-redo))
                 (office-reader-epub-source-apply)
                 t)
        (user-error nil)))))

(defun office-reader-epub--history-step (step)
  "Undo or redo (STEP) the newest edit: a text edit of this chapter, else a book edit."
  (let ((src (office-reader-epub--edit-source)))
    (unless (and src (office-reader-epub--text-step src step))
      (office-reader-epub--structural step))))

(defun office-reader-epub-undo ()
  "Undo the last edit: of this chapter's source, else of the book structure.
Metadata, split, merge and resource changes are one step each."
  (interactive)
  (office-reader-epub--in-book (office-reader-epub--history-step 'undo)))

(defun office-reader-epub-redo ()
  "Redo the last undone edit of this chapter's source or of the book structure."
  (interactive)
  (office-reader-epub--in-book (office-reader-epub--history-step 'redo)))

(defun office-reader-epub--undo-group-label (group)
  "Label of the undo entries GROUP of a source buffer."
  (let ((parts nil))
    (dolist (entry group)
      (pcase entry
        (`(,(and beg (pred integerp)) . ,(and end (pred integerp)))
         (push (format "Insert %d characters" (abs (- end beg))) parts))
        (`(,(and text (pred stringp)) . ,_)
         (push (format "Delete \"%s\"" (truncate-string-to-width text 30 nil nil "…")) parts))))
    (if parts (string-join (nreverse parts) ", ") "Change")))

(defun office-reader-epub--undo-groups (undo-list)
  "Entries of UNDO-LIST that change text, split into one group per undo step."
  (let ((groups nil) (group nil))
    (dolist (entry undo-list)
      (cond ((null entry) (when group (push (nreverse group) groups) (setq group nil)))
            ((or (consp (car-safe entry)) (and (consp entry) (or (integerp (car entry))
                                                                (stringp (car entry)))))
             (push entry group))))
    (when group (push (nreverse group) groups))
    (nreverse groups)))

(defun office-reader-epub-undo-history ()
  "Undo back to an edit chosen from the edit list, newest first.
The list holds this chapter's text edits, then the book's metadata, split,
merge and resource edits."
  (interactive)
  (office-reader-epub--in-book
    (let* ((src (office-reader-epub--edit-source))
           (labels (append (mapcar #'office-reader-epub--undo-group-label
                                   (office-reader-epub--source-groups src))
                           (office-reader-epub-dyn-undo-labels office-reader--doc)))
           (choices (cl-loop for label in labels for step from 1
                             collect (cons (format "%d. %s" step label) step))))
      (unless choices (user-error "No undo history"))
      (let ((steps (cdr (assoc (completing-read "Undo back to: " choices nil t) choices)))
            (last-command last-command))
        (dotimes (_ steps)
          (office-reader-epub--history-step 'undo)
          (setq last-command 'undo))))))

(defun office-reader-epub-save ()
  "Save the book."
  (interactive)
  (office-reader-epub--in-book (office-reader-save)))

;;;; Navigation

(defun office-reader-epub--first-linear ()
  "Spine index of the first linear item that is in the book, or of the first item."
  (or (cl-position-if (lambda (s) (and (plist-get s :linear) (plist-get s :href)))
                      office-reader-epub--spine)
      (cl-position-if (lambda (s) (plist-get s :href)) office-reader-epub--spine)
      0))

(defun office-reader-epub-next-chapter (&optional n)
  "Go to the start of the chapter N (default 1) after this one."
  (interactive "p")
  (office-reader-epub-goto (+ (office-reader-epub--chapter-at) (or n 1))))

(defun office-reader-epub-previous-chapter (&optional n)
  "Go to the start of the chapter N (default 1) before this one."
  (interactive "p")
  (office-reader-epub-goto (- (office-reader-epub--chapter-at) (or n 1))))

(defun office-reader-epub-beginning-of-book ()
  "Go to the start of the book."
  (interactive)
  (office-reader-epub-goto 0))

(defun office-reader-epub-end-of-book ()
  "Go to the start of the last chapter."
  (interactive)
  (office-reader-epub-goto (1- (office-reader-epub--count))))

(defun office-reader-epub--chapter-boundary (step)
  "Go to the chapter STEP (1 or -1) away; at the book's ends, say so."
  (let ((target (+ (office-reader-epub--chapter-at) step)))
    (if (or (< target 0) (>= target (office-reader-epub--count)))
        (message (if (> step 0) "End of book" "Beginning of book"))
      (office-reader-epub-goto target)
      (when (and (< step 0) (not office-reader-epub--fixed))
        (goto-char (point-max))
        (when (eq (window-buffer) (current-buffer))
          (recenter -1))))))

(defun office-reader-epub--end-visible-p ()
  "Non-nil when the end of the buffer shows in a window of the book."
  (cl-some (lambda (window) (pos-visible-in-window-p (point-max) window))
           (get-buffer-window-list (current-buffer) nil t)))

(defun office-reader-epub-next-page ()
  "Show the next window-height page; past a chapter's end, the next chapter.
In a two-page spread the whole spread turns."
  (interactive)
  (if (or office-reader-epub--fixed
          (and (not office-reader-epub--continuous) (office-reader-epub--end-visible-p)))
      (office-reader-epub--chapter-boundary 1)
    (condition-case nil
        (let ((next-screen-context-lines 0))
          (if (bound-and-true-p follow-mode) (follow-scroll-up) (scroll-up nil)))
      (end-of-buffer (if office-reader-epub--continuous
                         (message "End of book")
                       (office-reader-epub--chapter-boundary 1))))))

(defun office-reader-epub-previous-page ()
  "Show the previous window-height page, or the end of the previous chapter."
  (interactive)
  (if (or office-reader-epub--fixed
          (and (not office-reader-epub--continuous) (= (window-start) (point-min))))
      (office-reader-epub--chapter-boundary -1)
    (condition-case nil
        (let ((next-screen-context-lines 0))
          (if (bound-and-true-p follow-mode) (follow-scroll-down) (scroll-down nil)))
      (beginning-of-buffer (if office-reader-epub--continuous
                               (message "Beginning of book")
                             (office-reader-epub--chapter-boundary -1))))))

(defun office-reader-epub-go-left ()
  "Turn to the page on the left: the previous one (the book reads left to right)."
  (interactive)
  (office-reader-epub-previous-page))

(defun office-reader-epub-go-right ()
  "Turn to the page on the right: the next one (the book reads left to right)."
  (interactive)
  (office-reader-epub-next-page))

(defun office-reader-epub-scroll-forward ()
  "Scroll down a page or go to the next one."
  (interactive)
  (office-reader-epub-next-page))

(defun office-reader-epub-scroll-backward ()
  "Scroll up a page or go to the previous one."
  (interactive)
  (office-reader-epub-previous-page))

(defun office-reader-epub-scroll-line-down (&optional n)
  "Scroll the text up N lines."
  (interactive "p")
  (scroll-up-line (or n 1)))

(defun office-reader-epub-scroll-line-up (&optional n)
  "Scroll the text down N lines."
  (interactive "p")
  (scroll-down-line (or n 1)))

(defun office-reader-epub-toggle-paginated ()
  "Switch between chapter pages and one continuous scroll, keeping the position."
  (interactive)
  (let ((location (office-reader-epub--location)))
    (setq office-reader-epub--continuous (not office-reader-epub--continuous)
          office-reader-epub--chapter (plist-get location :spine))
    (office-reader-epub--render)
    (office-reader-epub--goto-location location)
    (message "%s" (if office-reader-epub--continuous "Continuous" "Paginated"))))

(defun office-reader-epub-quit-window ()
  "Quit the window showing the book."
  (interactive)
  (quit-window))

(defun office-reader-epub--history-move (from to)
  "Go to the first location of stack FROM, pushing the current one onto TO."
  (let ((location (car (symbol-value from))))
    (unless location
      (user-error "No further history"))
    (set from (cdr (symbol-value from)))
    (set to (cons (office-reader-epub--location) (symbol-value to)))
    (office-reader-epub--goto-location location)))

(defun office-reader-epub-history-back ()
  "Go back to where the last jump came from."
  (interactive)
  (office-reader-epub--history-move 'office-reader-epub--back 'office-reader-epub--forward))

(defun office-reader-epub-history-forward ()
  "Go forward again after going back."
  (interactive)
  (office-reader-epub--history-move 'office-reader-epub--forward 'office-reader-epub--back))

;;;; Table of contents

(defun office-reader-epub--toc-flat ()
  "TOC entries as a list of (DEPTH LABEL SPINE FRAGMENT)."
  (let (out)
    (cl-labels ((walk (nodes depth)
                  (dolist (n nodes)
                    (push (list depth (plist-get n :label) (plist-get n :spine) (plist-get n :fragment))
                          out)
                    (walk (plist-get n :children) (1+ depth)))))
      (walk office-reader-epub--toc 0))
    (nreverse out)))

(defun office-reader-epub-goto-toc-entry (label)
  "Go to the TOC entry LABEL."
  (interactive
   (list (completing-read "Go to: " (mapcar #'cadr (office-reader-epub--in-book
                                                       (office-reader-epub--toc-flat)))
                          nil t)))
  (office-reader-epub--in-book
    (let ((entry (or (cl-find label (office-reader-epub--toc-flat) :key #'cadr :test #'equal)
                     (user-error "No TOC entry %s" label))))
      (unless (nth 2 entry)
        (user-error "TOC entry %s points outside the spine" label))
      (office-reader-epub-goto (nth 2 entry) (nth 3 entry)))))

(defun office-reader-epub-toc-visit ()
  "Go to the TOC entry at point."
  (interactive)
  (let ((entry (get-text-property (point) 'office-reader-epub-toc))
        (book office-reader-epub--book))
    (unless entry (user-error "No entry here"))
    (pop-to-buffer book)
    (office-reader-epub-goto (nth 2 entry) (nth 3 entry))))

(defvar-keymap office-reader-epub-toc-mode-map
  "RET" #'office-reader-epub-toc-visit
  "<mouse-1>" #'office-reader-epub-toc-visit
  "n" #'next-line
  "p" #'previous-line)

(define-derived-mode office-reader-epub-toc-mode special-mode "EPUB-TOC"
  "Table of contents of an EPUB book.")

(defun office-reader-epub--toc-buffer ()
  "The buffer listing the table of contents of this book, point on the current chapter."
  (office-reader-epub--in-book
    (let ((book (current-buffer))
          (flat (office-reader-epub--toc-flat))
          (current (office-reader-epub--chapter-at))
          (buf (get-buffer-create (format "*TOC: %s*" (buffer-name)))))
      (with-current-buffer buf
        (let ((inhibit-read-only t) here)
          (erase-buffer)
          (office-reader-epub-toc-mode)
          (setq office-reader-epub--book book)
          (dolist (entry flat)
            (when (and (not here) (eql (nth 2 entry) current))
              (setq here (point)))
            (insert (propertize (concat (make-string (* 2 (car entry)) ?\s) (nth 1 entry) "\n")
                                'office-reader-epub-toc entry 'mouse-face 'highlight)))
          (goto-char (or here (point-min)))))
      buf)))

(defun office-reader-epub-toc ()
  "Show the table of contents."
  (interactive)
  (pop-to-buffer (office-reader-epub--toc-buffer)))

;;;; Links and footnotes

(defun office-reader-epub--link-at (&optional pos)
  "Resolved target (PATH . FRAGMENT) or external URL string of the link at POS."
  (let* ((pos (or pos (point)))
         (href (get-text-property pos 'office-reader-epub-link)))
    (when href
      (or (office-reader-epub--resolve (office-reader-epub--path (office-reader-epub--chapter-at pos)) href)
          href))))

(defun office-reader-epub-follow-link (&optional pos)
  "Follow the link at POS (default point)."
  (interactive)
  (let ((target (or (office-reader-epub--link-at pos) (user-error "No link here"))))
    (if (stringp target)
        (browse-url target)
      (let ((index (or (office-reader-epub--index-of-path (car target))
                       (user-error "%s is not in the book's spine" (car target)))))
        (office-reader-epub-goto index (cdr target))))))

(defun office-reader-epub-mouse-follow-link (event)
  "Follow the link clicked with EVENT."
  (interactive "e")
  (let ((pos (posn-point (event-start event))))
    (if (and pos (get-text-property pos 'office-reader-epub-link))
        (office-reader-epub-follow-link pos)
      (office-reader-gesture-tap event))))

(defun office-reader-epub-footnote-text (target)
  "Text of the element TARGET (PATH . FRAGMENT) points to."
  (let* ((index (or (office-reader-epub--index-of-path (car target))
                    (user-error "%s is not in the book's spine" (car target))))
         (dom (office-reader-epub--unwrap-kobo-spans
               (office-reader-epub--parse-html
                (office-reader-epub-dyn-chapter-xhtml office-reader--doc index))))
         (el (and (cdr target) (car (dom-by-id dom (concat "\\`" (regexp-quote (cdr target)) "\\'"))))))
    (unless el
      (user-error "No element %s in %s" (cdr target) (car target)))
    (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " (string-join (dom-strings el) " ")))))

(defun office-reader-epub-footnote-popup (&optional pos)
  "Show the footnote the link at POS (default point) refers to."
  (interactive)
  (let* ((target (office-reader-epub--link-at pos))
         (text (if (consp target)
                   (office-reader-epub-footnote-text target)
                 (user-error "No footnote reference here"))))
    (if (and (display-graphic-p) (fboundp 'x-show-tip) (< (length text) 1000))
        (x-show-tip text nil nil 30)
      (display-message-or-buffer text "*EPUB footnote*"))
    text))

;;;; Bookmarks

(defun office-reader-epub-bookmark-make-record ()
  "Bookmark record of the current position (a CFI)."
  (let ((location (office-reader-epub--location)))
    `(,(format "%s: %s" (buffer-name)
               (or (cadr (cl-find (plist-get location :spine) (office-reader-epub--toc-flat)
                                  :key (lambda (e) (nth 2 e))))
                   (format "chapter %d" (1+ (plist-get location :spine)))))
      (filename . ,(buffer-file-name))
      (position . ,(point))
      (spine . ,(plist-get location :spine))
      (cfi . ,(plist-get location :cfi))
      (handler . office-reader-epub-bookmark-handler))))

;;;###autoload
(defun office-reader-epub-bookmark-handler (bookmark)
  "Jump to the CFI of BOOKMARK."
  (require 'bookmark)
  (switch-to-buffer (find-file-noselect (bookmark-prop-get bookmark 'filename)))
  (when (derived-mode-p 'office-reader-epub-mode)
    (office-reader-epub--goto-location (list :spine (or (bookmark-prop-get bookmark 'spine) 0)
                                             :cfi (bookmark-prop-get bookmark 'cfi)))))

(defun office-reader-epub--file-bookmarks ()
  "Names of the bookmarks of this book."
  (require 'bookmark)
  (bookmark-maybe-load-default-file)
  (let ((file (and buffer-file-name (file-truename buffer-file-name))))
    (cl-loop for bm in bookmark-alist
             when (and (bookmark-get-filename bm)
                       (equal (file-truename (bookmark-get-filename bm)) file))
             collect (car bm))))

(defun office-reader-epub-bookmark-add ()
  "Set a bookmark at the current position."
  (interactive)
  (require 'bookmark)
  (call-interactively #'bookmark-set))

(defun office-reader-epub-bookmark-jump (name)
  "Jump to bookmark NAME of this book."
  (interactive (list (completing-read "Bookmark: " (or (office-reader-epub--file-bookmarks)
                                                       (user-error "This book has no bookmarks"))
                                      nil t)))
  (bookmark-jump name))

(defun office-reader-epub-bookmark-list ()
  "List the bookmarks."
  (interactive)
  (require 'bookmark)
  (bookmark-bmenu-list)
  (pop-to-buffer "*Bookmark List*"))

(defun office-reader-epub-bookmark-delete (name)
  "Delete bookmark NAME of this book."
  (interactive (list (completing-read "Delete bookmark: "
                                      (or (office-reader-epub--file-bookmarks)
                                          (user-error "This book has no bookmarks"))
                                      nil t)))
  (bookmark-delete name))

;;;; Read aloud

(defun office-reader-epub--speech-command (text)
  "Command line speaking TEXT."
  (let ((program (or office-reader-epub-speech-program
                     (executable-find "say")
                     (executable-find "spd-say")
                     (user-error "No speech program: install macOS `say' or speech-dispatcher's `spd-say'"))))
    (if (string-match-p "spd-say" (file-name-nondirectory program))
        (list program "-w" text)
      (list program text))))

(defun office-reader-epub--sentence-end (pos)
  "End of the sentence starting at POS."
  (save-excursion
    (goto-char pos)
    (let ((limit (or (next-single-property-change pos 'office-reader-epub-node) (point-max))))
      (catch 'end
        (while (re-search-forward "[.!?。！？…]+[\"'”’)]*\\|\n" limit t)
          (when (or (>= (point) limit)
                    (memq (char-after) '(?\s ?\t ?\n ?\u00a0))
                    (string-match-p "[。！？]" (match-string 0)))
            (throw 'end (point))))
        limit))))

(defun office-reader-epub--next-sentence-start (pos)
  "Start of the first sentence at or after POS, or nil at the end of the buffer."
  (save-excursion
    (goto-char pos)
    (skip-chars-forward " \t\n\r\u00a0")
    (while (and (< (point) (point-max)) (not (get-text-property (point) 'office-reader-epub-node)))
      (goto-char (next-single-property-change (point) 'office-reader-epub-node nil (point-max)))
      (skip-chars-forward " \t\n\r\u00a0"))
    (and (< (point) (point-max)) (point))))

(defun office-reader-epub--speak-from (pos)
  "Speak the sentence at POS and continue with the next ones."
  (let ((start (office-reader-epub--next-sentence-start pos)))
    (if (not start)
        (if (and (not office-reader-epub--continuous)
                 (< office-reader-epub--chapter (1- (office-reader-epub--count))))
            (progn (office-reader-epub-next-chapter)
                   (office-reader-epub--speak-from (point-min)))
          (office-reader-epub-read-aloud-stop)
          (message "Finished reading"))
      (let* ((end (office-reader-epub--sentence-end start))
             (text (string-trim (buffer-substring-no-properties start end)))
             (book (current-buffer))
             (ov (or (plist-get office-reader-epub--reading :overlay)
                     (let ((o (make-overlay start end)))
                       (overlay-put o 'face 'office-reader-epub-reading)
                       o)))
             (proc (make-process
                    :name "office-reader-read-aloud"
                    :command (office-reader-epub--speech-command text)
                    :connection-type 'pipe
                    :noquery t
                    :sentinel (lambda (p _event)
                                (unless (process-live-p p)
                                  (office-reader-epub--sentence-done book p))))))
        (move-overlay ov start end)
        (goto-char start)
        (when (eq (window-buffer) book)
          (unless (pos-visible-in-window-p end)
            (recenter)))
        (setq office-reader-epub--reading
              (list :overlay ov :start start :end end :process proc :paused nil))))))

(defun office-reader-epub--sentence-done (book proc)
  "Continue reading in BOOK after PROC spoke a sentence."
  (when (buffer-live-p book)
    (with-current-buffer book
      (when (and office-reader-epub--reading
                 (eq proc (plist-get office-reader-epub--reading :process))
                 (not (process-get proc 'office-reader-epub-cancelled))
                 (not (plist-get office-reader-epub--reading :paused)))
        (office-reader-epub--speak-from (plist-get office-reader-epub--reading :end))))))

(defun office-reader-epub--cancel-speech ()
  "Stop the sentence being spoken without moving on."
  (let ((proc (plist-get office-reader-epub--reading :process)))
    (when (process-live-p proc)
      (process-put proc 'office-reader-epub-cancelled t)
      (delete-process proc))))

(defun office-reader-epub-read-aloud-start ()
  "Read the book aloud from point (or the region), sentence by sentence."
  (interactive)
  (office-reader-epub--doc)
  (office-reader-epub--speech-command "")
  (office-reader-epub-read-aloud-stop)
  (office-reader-epub--speak-from (if (use-region-p) (region-beginning) (point))))

(defun office-reader-epub-read-aloud-pause ()
  "Pause reading aloud, or resume at the current sentence."
  (interactive)
  (unless office-reader-epub--reading
    (user-error "Not reading aloud"))
  (if (plist-get office-reader-epub--reading :paused)
      (office-reader-epub--speak-from (plist-get office-reader-epub--reading :start))
    (office-reader-epub--cancel-speech)
    (setq office-reader-epub--reading (plist-put office-reader-epub--reading :paused t))
    (message "Reading paused")))

(defun office-reader-epub-read-aloud-stop ()
  "Stop reading aloud."
  (interactive)
  (when office-reader-epub--reading
    (office-reader-epub--cancel-speech)
    (when-let* ((ov (plist-get office-reader-epub--reading :overlay)))
      (delete-overlay ov))
    (setq office-reader-epub--reading nil)))

(defun office-reader-epub-read-aloud-next-sentence ()
  "Skip to the next sentence."
  (interactive)
  (unless office-reader-epub--reading
    (user-error "Not reading aloud"))
  (office-reader-epub--cancel-speech)
  (office-reader-epub--speak-from (plist-get office-reader-epub--reading :end)))

;;;; Appearance

(defun office-reader-epub--theme-attributes (theme)
  "Face attributes of THEME: from `office-reader-epub-themes', or the custom colours."
  (if (eq theme 'custom)
      office-reader-epub--colors
    (alist-get theme office-reader-epub-themes)))

(defun office-reader-epub-theme (&optional theme)
  "Switch to THEME, or the next of `office-reader-epub-themes' (and `custom' when set)."
  (interactive)
  (let* ((names (append (mapcar #'car office-reader-epub-themes)
                        (and office-reader-epub--colors '(custom))))
         (next (or theme (or (cadr (memq office-reader-epub--theme names)) (car names)))))
    (when office-reader-epub--theme-cookie
      (face-remap-remove-relative office-reader-epub--theme-cookie)
      (setq office-reader-epub--theme-cookie nil))
    (when-let* ((attrs (office-reader-epub--theme-attributes next)))
      (setq office-reader-epub--theme-cookie (apply #'face-remap-add-relative 'default attrs)))
    (setq office-reader-epub--theme next)
    (office-reader-epub--remember-settings)
    (message "Theme: %s" next)
    next))

(defun office-reader-epub-font-size-increase ()
  "Enlarge the text."
  (interactive)
  (text-scale-increase 1)
  (office-reader-epub--remember-settings))

(defun office-reader-epub-font-size-decrease ()
  "Shrink the text."
  (interactive)
  (text-scale-decrease 1)
  (office-reader-epub--remember-settings))

(defun office-reader-epub-font-size-reset ()
  "Reset the text size."
  (interactive)
  (text-scale-set 0)
  (office-reader-epub--remember-settings))

(defun office-reader-epub-font-family (family)
  "Show the book in font FAMILY."
  (interactive (list (completing-read "Font family: "
                                      (and (display-graphic-p) (delete-dups (font-family-list))))))
  (buffer-face-set (list :family family))
  (office-reader-epub--remember-settings))

(defun office-reader-epub-line-spacing (spacing)
  "Set the extra line SPACING (pixels or a fraction of the line height)."
  (interactive (list (read-number "Line spacing: " (or line-spacing 0))))
  (setq-local line-spacing (and (> spacing 0) spacing))
  (office-reader-epub--remember-settings))

;;;; Book edits

(defun office-reader-epub--require-editing ()
  "Signal unless the book is in edit mode."
  (office-reader-epub--doc)
  (when buffer-read-only
    (user-error "%s" (or (office-reader-backend-uneditable-reason 'epub office-reader--doc)
                         "Read-only book; press C-x C-q to edit"))))

(defun office-reader-epub--reload-structure (&optional index)
  "Reread spine and TOC after a structural edit, then show chapter INDEX."
  (setq office-reader-epub--spine (vconcat (office-reader-epub-dyn-spine office-reader--doc))
        office-reader-epub--toc (office-reader-epub-dyn-toc office-reader--doc)
        office-reader--page-count (office-reader-epub--count)
        office-reader-epub--chapter (max 0 (min (or index office-reader-epub--chapter)
                                                (1- (office-reader-epub--count)))))
  (office-reader-epub--refresh-sources)
  (office-reader-epub--render)
  (when index
    (goto-char (car (office-reader-epub--chapter-bounds index))))
  (set-buffer-modified-p (office-reader-epub-dyn-modified-p office-reader--doc)))

(defun office-reader-epub--metadata-values (key)
  "Current values of metadata element KEY (a string)."
  (plist-get (office-reader-epub-dyn-metadata office-reader--doc) (intern (concat ":" key))))

(defun office-reader-epub-set-metadata (key values)
  "Set Dublin Core element KEY (\"title\", \"creator\", ...) to the strings VALUES.
nil VALUES removes the element."
  (office-reader-epub--in-book
    (office-reader-epub--require-editing)
    (office-reader-epub-dyn-set-metadata office-reader--doc (list (intern (concat ":" key)) values))
    (set-buffer-modified-p t)))

(defun office-reader-epub-edit-metadata (key values)
  "Edit metadata element KEY; VALUES are separated by \"; \", empty removes it."
  (interactive
   (office-reader-epub--in-book
     (office-reader-epub--require-editing)
     (let ((key (completing-read "Metadata element: "
                                 '("title" "creator" "contributor" "language" "publisher" "date"
                                   "description" "subject" "rights" "identifier" "source" "type")
                                 nil nil)))
       (list key (split-string (read-string (format "%s (separate with \"; \"): " key)
                                            (string-join (office-reader-epub--metadata-values key) "; "))
                               "; *" t "[ \t]+")))))
  (office-reader-epub-set-metadata key values))

(defun office-reader-epub--split-offset ()
  "Index and UTF-8 byte offset of point in its chapter source."
  (if office-reader-epub-source-mode
      (let ((path office-reader-epub--source-path)
            (bytes (string-bytes (buffer-substring-no-properties (point-min) (point)))))
        (unless (office-reader-epub-source-apply)
          (user-error "Fix the XML of %s first" path))
        (with-current-buffer office-reader-epub--book
          (list (office-reader-epub--index-of-path path) bytes)))
    (let* ((index (office-reader-epub--chapter-at))
           (offset (or (office-reader-epub--source-offset (point))
                       (user-error "Put point on the text the new chapter starts with")))
           (src (office-reader-epub--source-buffer index t)))
      (with-current-buffer src
        (save-excursion
          (goto-char (1+ offset))
          (office-reader-epub--skip-start-tags-backward)
          (list index (string-bytes (buffer-substring-no-properties (point-min) (point)))))))))

(defun office-reader-epub--skip-start-tags-backward ()
  "Move back over the whitespace and start tags (not <body>) just before point.
A split at the first text of a heading then cuts before the heading's
section, so its id and the TOC entry go with the new chapter."
  (let ((continue t))
    (while continue
      (let ((here (point)))
        (skip-chars-backward " \t\n\r")
        (if (and (eq (char-before) ?>)
                 (looking-back "<\\([a-zA-Z][-a-zA-Z0-9:]*\\)\\(?:[^<>\"']\\|\"[^\"]*\"\\|'[^']*'\\)*>"
                               (line-beginning-position -20))
                 (not (eq (char-before (1- (point))) ?/))
                 (not (string= (downcase (match-string 1)) "body")))
            (goto-char (match-beginning 0))
          (goto-char here)
          (setq continue nil))))))

(defun office-reader-epub-split-chapter ()
  "Split the chapter at point into two files (spine, TOC and links follow)."
  (interactive)
  (pcase-let ((`(,index ,bytes) (office-reader-epub--split-offset)))
    (office-reader-epub--in-book
      (office-reader-epub--require-editing)
      (office-reader-epub--flush-sources)
      (let ((second (condition-case err
                        (office-reader-epub-dyn-split-chapter office-reader--doc index bytes)
                      (rust-error (user-error "Cannot split here: %s" (error-message-string err))))))
        (office-reader-epub--reload-structure second)
        (message "Split chapter %d; the new chapter is %d" (1+ index) (1+ second))
        second))))

(defun office-reader-epub-merge-chapter ()
  "Merge the next chapter into the chapter at point."
  (interactive)
  (office-reader-epub--in-book
    (office-reader-epub--require-editing)
    (let ((index (office-reader-epub--chapter-at)))
      (when (>= index (1- (office-reader-epub--count)))
        (user-error "This is the last chapter"))
      (office-reader-epub--flush-sources)
      (condition-case err
          (office-reader-epub-dyn-merge-chapters office-reader--doc index)
        (rust-error (user-error "Cannot merge: %s" (error-message-string err))))
      (office-reader-epub--reload-structure index)
      index)))

(defconst office-reader-epub--media-types
  '(("png" . "image/png") ("jpg" . "image/jpeg") ("jpeg" . "image/jpeg") ("gif" . "image/gif")
    ("svg" . "image/svg+xml") ("webp" . "image/webp") ("css" . "text/css")
    ("ttf" . "font/ttf") ("otf" . "font/otf") ("woff" . "font/woff") ("woff2" . "font/woff2")
    ("xhtml" . "application/xhtml+xml") ("html" . "application/xhtml+xml")
    ("js" . "application/javascript") ("mp3" . "audio/mpeg") ("mp4" . "video/mp4"))
  "Media types by file extension.")

(defun office-reader-epub--resource-candidates ()
  "Archive paths of the spine and the images shown."
  (delete-dups
   (append (mapcar (lambda (s) (plist-get s :href)) office-reader-epub--spine)
           (let (images (pos (point-min)))
             (while (setq pos (next-single-property-change pos 'office-reader-epub-image))
               (when-let* ((path (get-text-property pos 'office-reader-epub-image)))
                 (push path images)))
             images))))

(defun office-reader-epub-add-resource (file href)
  "Add the contents of FILE to the book as archive path HREF."
  (interactive
   (office-reader-epub--in-book
     (office-reader-epub--require-editing)
     (let* ((file (read-file-name "Add file: " nil nil t))
            (dir (file-name-directory (office-reader-epub--path 0)))
            (sub (pcase (downcase (or (file-name-extension file) ""))
                   ((or "png" "jpg" "jpeg" "gif" "svg" "webp") "images/")
                   ("css" "styles/")
                   ((or "ttf" "otf" "woff" "woff2") "fonts/")
                   (_ "")))
            (default (office-reader-epub--normalize
                      (concat (or dir "") "../" sub (file-name-nondirectory file)))))
       (list file (read-string "Archive path: " default)))))
  (office-reader-epub--in-book
    (office-reader-epub--require-editing)
    (let ((type (or (cdr (assoc (downcase (or (file-name-extension file) "")) office-reader-epub--media-types))
                    "application/octet-stream"))
          (data (with-temp-buffer
                  (set-buffer-multibyte nil)
                  (insert-file-contents-literally file)
                  (buffer-string))))
      (prog1 (office-reader-epub-dyn-add-resource office-reader--doc href type data nil)
        (set-buffer-modified-p t)
        (message "Added %s" href)))))

(defalias 'office-reader-epub-resource-add #'office-reader-epub-add-resource)

(defun office-reader-epub-remove-resource (href)
  "Remove archive file HREF from the book."
  (interactive
   (office-reader-epub--in-book
     (office-reader-epub--require-editing)
     (list (completing-read "Remove file: " (office-reader-epub--resource-candidates) nil nil
                            (get-text-property (point) 'office-reader-epub-image)))))
  (office-reader-epub--in-book
    (office-reader-epub--require-editing)
    (office-reader-epub--flush-sources)
    (condition-case err
        (office-reader-epub-dyn-remove-resource office-reader--doc href)
      (rust-error (user-error "Cannot remove %s: %s" href (error-message-string err))))
    (office-reader-epub--reload-structure (min office-reader-epub--chapter
                                               (1- (length (office-reader-epub-dyn-spine office-reader--doc)))))))

(defalias 'office-reader-epub-resource-remove #'office-reader-epub-remove-resource)

(defun office-reader-epub-rename-resource (old new)
  "Rename archive file OLD to NEW; references follow."
  (interactive
   (office-reader-epub--in-book
     (office-reader-epub--require-editing)
     (let ((old (completing-read "Rename file: " (office-reader-epub--resource-candidates) nil nil
                                 (get-text-property (point) 'office-reader-epub-image))))
       (list old (read-string "New archive path: " old)))))
  (office-reader-epub--in-book
    (office-reader-epub--require-editing)
    (office-reader-epub--flush-sources)
    (condition-case err
        (office-reader-epub-dyn-rename-resource office-reader--doc old new)
      (rust-error (user-error "Cannot rename %s: %s" old (error-message-string err))))
    (office-reader-epub--reload-structure office-reader-epub--chapter)))

(defalias 'office-reader-epub-resource-rename #'office-reader-epub-rename-resource)

;;;; Validation

(defvar-local office-reader-epub--finding-index -1 "Index of the visited finding.")

(defun office-reader-epub--visit-archive-file (path line column)
  "Show archive file PATH of the book at LINE and COLUMN."
  (let* ((index (office-reader-epub--index-of-path path))
         (buf (if index
                  (office-reader-epub--source-buffer index t)
                (let ((name (format "*EPUB file: %s %s*" (buffer-name) path)))
                  (or (get-buffer name)
                      (let ((data (condition-case nil
                                      (office-reader-epub-dyn-resource office-reader--doc path nil)
                                    (rust-error nil)))
                            (book (current-buffer)))
                        (with-current-buffer (get-buffer-create name)
                          (insert (if data (decode-coding-string data 'utf-8) ""))
                          (pcase (file-name-extension path)
                            ((or "opf" "ncx" "xml" "xhtml" "html") (if (fboundp 'nxml-mode) (nxml-mode)))
                            ("css" (css-mode)))
                          (setq buffer-read-only t
                                office-reader-epub--book book)
                          (current-buffer))))))))
    (pop-to-buffer buf)
    (goto-char (point-min))
    (when line
      (forward-line (1- line))
      (when column (move-to-column (max 0 (1- column)))))
    buf))

(defun office-reader-epub--findings-next-error (n &optional reset)
  "Visit the Nth next finding (`next-error-function'); RESET starts over."
  (when reset (setq office-reader-epub--finding-index -1))
  (let* ((findings (save-excursion
                     (goto-char (point-min))
                     (let (out match)
                       (while (setq match (text-property-search-forward 'office-reader-epub-finding))
                         (push (cons (prop-match-beginning match) (prop-match-value match)) out))
                       (nreverse out))))
         (index (+ office-reader-epub--finding-index n)))
    (unless findings
      (user-error "No validation findings"))
    (when (or (< index 0) (>= index (length findings)))
      (user-error "No more findings"))
    (setq office-reader-epub--finding-index index)
    (let ((entry (nth index findings))
          (book office-reader-epub--book))
      (goto-char (car entry))
      (dolist (win (get-buffer-window-list (current-buffer) nil t))
        (set-window-point win (car entry)))
      (with-current-buffer book
        (office-reader-epub--visit-archive-file (plist-get (cdr entry) :file)
                                                (plist-get (cdr entry) :line)
                                                (plist-get (cdr entry) :column))))))

(defun office-reader-epub-findings-visit ()
  "Visit the finding at point."
  (interactive)
  (let ((finding (or (get-text-property (point) 'office-reader-epub-finding)
                     (user-error "No finding here"))))
    (with-current-buffer office-reader-epub--book
      (office-reader-epub--visit-archive-file (plist-get finding :file) (plist-get finding :line)
                                              (plist-get finding :column)))))

(defvar-keymap office-reader-epub-findings-mode-map
  "RET" #'office-reader-epub-findings-visit
  "<mouse-1>" #'office-reader-epub-findings-visit
  "n" #'next-error-no-select
  "p" #'previous-error-no-select)

(define-derived-mode office-reader-epub-findings-mode special-mode "EPUB-Check"
  "Validation findings of an EPUB book, navigable with `next-error'."
  (setq-local next-error-function #'office-reader-epub--findings-next-error))

(defun office-reader-epub-validate ()
  "Check the book (epubcheck too when installed) and list the findings."
  (interactive)
  (office-reader-epub--in-book
    (office-reader-epub--flush-sources)
    (let ((book (current-buffer))
          (findings (office-reader-epub-dyn-validate office-reader--doc))
          (buf (get-buffer-create (format "*EPUB check: %s*" (buffer-name)))))
      (with-current-buffer buf
        (let ((inhibit-read-only t))
          (erase-buffer)
          (office-reader-epub-findings-mode)
          (setq office-reader-epub--book book
                office-reader-epub--finding-index -1)
          (insert (format "EPUB check of %s: %d finding%s\n\n" (buffer-name book) (length findings)
                          (if (= (length findings) 1) "" "s")))
          (dolist (f findings)
            (insert (propertize
                     (format "%s:%s:%s: %s: %s [%s]\n" (plist-get f :file) (or (plist-get f :line) "")
                             (or (plist-get f :column) "") (plist-get f :severity)
                             (plist-get f :message) (plist-get f :source))
                     'office-reader-epub-finding f
                     'face (pcase (plist-get f :severity)
                             ('error 'error) ('warning 'warning) (_ 'shadow))
                     'mouse-face 'highlight)))
          (goto-char (point-min))))
      (setq office-reader-epub--findings buf)
      (setq next-error-last-buffer buf)
      (unless noninteractive (display-buffer buf))
      (message "%d finding%s" (length findings) (if (= (length findings) 1) "" "s"))
      findings)))

(defun office-reader-epub--findings-buffer ()
  "Findings buffer of the book."
  (let ((buf (office-reader-epub--in-book office-reader-epub--findings)))
    (unless (buffer-live-p buf)
      (user-error "No findings; validate first with C-c !"))
    buf))

(defun office-reader-epub-next-finding (&optional n)
  "Visit the next N validation findings' place."
  (interactive "p")
  (with-current-buffer (office-reader-epub--findings-buffer)
    (office-reader-epub--findings-next-error (or n 1))))

(defun office-reader-epub-previous-finding (&optional n)
  "Visit the previous N validation findings' place."
  (interactive "p")
  (with-current-buffer (office-reader-epub--findings-buffer)
    (office-reader-epub--findings-next-error (- (or n 1)))))

;;;; Context menu

(defun office-reader-epub-context-target (&optional pos)
  "Context target of POS (default point) from command-map/targets.eld."
  (let ((pos (or pos (point))))
    (cond ((derived-mode-p 'office-reader-epub-toc-mode) 'toc-entry)
          ((bound-and-true-p office-reader-epub-source-mode) 'source-element)
          ((get-text-property pos 'office-reader-epub-image) 'image)
          ((get-text-property pos 'office-reader-epub-noteref) 'footnote-ref)
          ((get-text-property pos 'office-reader-epub-link) 'link)
          ((use-region-p) 'selection)
          ((get-text-property pos 'office-reader-epub-node) 'text)
          (t 'chapter))))

(defun office-reader-epub-context-menu (&optional event)
  "Menu of the object at mouse EVENT (or point)."
  (interactive (list (and (mouse-event-p last-input-event) last-input-event)))
  (let ((pos (or (and event (posn-point (event-start event))) (point))))
    (when event (goto-char pos))
    (popup-menu (office-reader-commands-context-keymap 'epub (office-reader-epub-context-target pos))
                event)))

;;;; Mode

(defvar-keymap office-reader-epub-view-base-map
  :doc "Bindings of every EPUB view keymap besides the command map's."
  "<mouse-1>" #'office-reader-epub-mouse-follow-link
  "<double-mouse-1>" #'office-reader-epub-mouse-view-image
  "<down-mouse-3>" #'office-reader-epub-context-menu
  "<mouse-3>" #'ignore)

(defvar-keymap office-reader-epub-edit-base-map
  :doc "Bindings of every EPUB edit keymap: plain text editing of the preview."
  "<remap> <undo>" #'office-reader-epub-undo
  "<remap> <undo-only>" #'office-reader-epub-undo
  "<remap> <advertised-undo>" #'office-reader-epub-undo
  "<remap> <undo-redo>" #'office-reader-epub-redo
  "<remap> <undo-fu-only-undo>" #'office-reader-epub-undo
  "<remap> <undo-fu-only-redo>" #'office-reader-epub-redo
  "<remap> <undo-tree-undo>" #'office-reader-epub-undo
  "<remap> <undo-tree-redo>" #'office-reader-epub-redo
  "<remap> <evil-undo>" #'office-reader-epub-undo
  "<remap> <evil-redo>" #'office-reader-epub-redo
  "<remap> <vundo>" #'office-reader-epub-undo-history
  "C-x C-s" #'save-buffer
  "<down-mouse-3>" #'office-reader-epub-context-menu
  "<mouse-3>" #'ignore)

(defvar-keymap office-reader-epub-edit-map
  :doc "User bindings for EPUB edit mode; they take precedence over generated keys.")

(defun office-reader-epub--prepare-keymaps (view edit)
  "Give the generated VIEW and EDIT keymaps the EPUB base keymaps.
Printable keys in EDIT insert text, as typing in the preview should."
  (set-keymap-parent view office-reader-epub-view-base-map)
  (set-keymap-parent edit office-reader-epub-edit-base-map)
  (dolist (map (list view edit))
    (keymap-set map "<down-mouse-3>" #'office-reader-epub-context-menu))
  (map-keymap (lambda (key binding)
                (when (and (characterp key) (<= ?\s key ?~) (not (eq binding 'self-insert-command)))
                  (define-key edit (vector key) #'self-insert-command)))
              edit))

(defun office-reader-epub--load ()
  "Open the visited book and show where reading stopped."
  (let ((file (buffer-file-name)))
    (unless (and file (file-exists-p file))
      (user-error "Buffer is not visiting an existing file"))
    (setq office-reader--doc (office-reader-backend-open 'epub (file-truename file) nil)
          office-reader-epub--spine (vconcat (office-reader-epub-dyn-spine office-reader--doc))
          office-reader-epub--toc (office-reader-epub-dyn-toc office-reader--doc)
          office-reader-epub--fixed (eq (plist-get (office-reader-epub-dyn-rendition office-reader--doc)
                                                   :layout)
                                        'pre-paginated)
          office-reader--page-count (office-reader-epub--count)
          office-reader--cache (office-reader--cache-create)
          office-reader-epub--pieces (make-hash-table)
          office-reader-epub--back nil
          office-reader-epub--forward nil
          office-reader-epub--chapter (office-reader-epub--first-linear))
    (setq buffer-read-only t)
    (office-reader-epub--restore-settings)
    (office-reader-epub--render)
    (set-buffer-modified-p nil)
    (office-reader--install-keymap)
    (when office-reader-epub-restore-position
      (when-let* ((location (office-reader-epub--saved-location)))
        (condition-case err
            (office-reader-epub--goto-location location)
          (rust-error
           (message "office-reader: could not restore the saved position: %s"
                    (error-message-string err))))))))

(defun office-reader-epub--revert-buffer (_ignore-auto noconfirm)
  "Reload the book from disk."
  (when (and (office-reader--confirm-revert noconfirm)
             (or noninteractive
                 (not (office-reader-epub--unapplied-sources))
                 (yes-or-no-p "Discard unapplied chapter source edits? ")))
    (office-reader-epub--kill-sources)
    (office-reader-epub--load)))

(defun office-reader-epub--kill-buffer-query ()
  "Confirm before killing an EPUB buffer with unapplied chapter source edits."
  (or noninteractive
      (not (office-reader-epub--unapplied-sources))
      (yes-or-no-p "Book has unapplied chapter source edits; close and discard them? ")))

(defun office-reader-epub--kill-sources ()
  "Kill the source buffers of the book."
  (when office-reader-epub--sources
    (maphash (lambda (_path buf) (when (buffer-live-p buf) (kill-buffer buf)))
             office-reader-epub--sources)
    (clrhash office-reader-epub--sources)))

(defun office-reader-epub--kill-buffer ()
  "Save the position, stop reading and close the source buffers."
  (when office-reader--doc
    (condition-case err
        (office-reader-epub-save-position)
      (error (message "office-reader: could not save the position: %s" (error-message-string err))))
    (office-reader-epub-read-aloud-stop)
    (office-reader-epub--kill-sources)))

(defun office-reader-epub--save-all-positions ()
  "Save the position of every open book (`kill-emacs-hook')."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (derived-mode-p 'office-reader-epub-mode) office-reader--doc)
        (office-reader-epub-save-position)))))

(add-hook 'kill-emacs-hook #'office-reader-epub--save-all-positions)

(defun office-reader-epub--imenu-goto (_name index &rest _)
  "Imenu jump to spine INDEX."
  (when (integerp index)
    (office-reader-epub-goto index)))

;; The format maps carry their own bindings; do not inherit `special-mode-map'.
(set-keymap-parent office-reader-mode-map nil)

;;;###autoload
(define-derived-mode office-reader-epub-mode office-reader-mode "EPUB"
  "Major mode for EPUB books.
Opens read-only at the last position; \\[office-reader-epub-toc] lists the
contents, \\[office-reader-epub-toggle-paginated] switches between pages and
one scroll, \\[office-reader-epub-open-chapter-source] edits the chapter
source with a live preview and \\[office-reader-toggle-read-only] lets text
be edited in the preview.  Keys, menus and the context menu come from
command-map/epub.eld; `office-reader-epub-mode-map' and
`office-reader-epub-edit-map' hold user bindings that win over them."
  (pcase-let ((`(,view . ,edit) (office-reader-commands-setup-buffer 'epub)))
    (office-reader-epub--prepare-keymaps view edit)
    (setq office-reader-format 'epub
          office-reader--view-map (make-composed-keymap office-reader-epub-mode-map view)
          office-reader--edit-map (make-composed-keymap office-reader-epub-edit-map edit)
          office-reader--view-mode 'epub
          office-reader-epub--continuous office-reader-epub-continuous
          office-reader-epub--live office-reader-epub-live-preview
          office-reader-epub--sources (make-hash-table :test #'equal)
          buffer-undo-list t))
  (setq-local revert-buffer-function #'office-reader-epub--revert-buffer)
  (setq-local bookmark-make-record-function #'office-reader-epub-bookmark-make-record)
  ;; The book keeps its CFI in `office-reader-epub-places-file'.
  (setq-local office-reader-own-position t)
  (setq-local imenu-default-goto-function #'office-reader-epub--imenu-goto)
  (setq-local mode-line-position '((:eval (office-reader-epub--mode-line))))
  (setq-local office-reader-context-target-function #'office-reader-epub-context-target)
  (setq-local truncate-lines nil)
  (visual-line-mode 1)
  (add-hook 'after-change-functions #'office-reader-epub--after-change nil t)
  (add-hook 'kill-buffer-query-functions #'office-reader-epub--kill-buffer-query nil t)
  (add-hook 'kill-buffer-hook #'office-reader-epub--kill-buffer nil t)
  (add-hook 'window-configuration-change-hook #'office-reader-epub--fit-windows nil t)
  (add-hook 'window-size-change-functions #'office-reader-epub--fit-windows nil t)
  (office-reader-require-module 'epub)
  (when (buffer-file-name)
    (office-reader-epub--load)))

(defun office-reader-epub-download-module ()
  "Download the prebuilt EPUB module."
  (interactive)
  (office-reader-download-module 'epub))

(defun office-reader-epub-build-module ()
  "Build the EPUB module from source."
  (interactive)
  (office-reader-build-module 'epub))

(provide 'office-reader-epub)
(require 'office-reader-epub-reading)
(require 'office-reader-epub-props)
(require 'office-reader-epub-location)
(require 'office-reader-epub-annotations)
(require 'office-reader-epub-search)
(require 'office-reader-epub-panels)
(require 'office-reader-epub-selection)
(require 'office-reader-epub-layout)
(require 'office-reader-epub-image)
;;; office-reader-epub.el ends here
