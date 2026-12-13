;;; office-reader-epub-reading.el --- Reading comforts and annotations of the EPUB reader  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Parts of the EPUB reader that concern reading rather than editing:
;; - the view settings (theme, text size, font family, line spacing, margins)
;;   remembered per book in `office-reader-epub-settings-file';
;; - the progress through the book, shown in the mode line, and go to percent;
;; - a two-page spread: two windows of the book under `follow-mode';
;; - dictionary lookup of the word at point or the selection;
;; - spell checking of the text in the chapter source buffer;
;; - highlights and notes kept in a sidecar file (office-reader-annotate.el),
;;   anchored by EPUB CFIs (a range CFI `epubcfi(PARENT,START,END)' for a
;;   selection) and drawn as overlays on the text.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-epub)

(declare-function office-reader-annotation-records "office-reader-annotate")
(declare-function office-reader-epub--layout-settings "office-reader-epub-layout")
(declare-function office-reader-epub--restore-layout "office-reader-epub-layout")
(declare-function office-reader-epub-columns "office-reader-epub-layout")
(declare-function office-reader-annotation-location "office-reader-annotate")
(declare-function office-reader-annotation-color "office-reader-annotate")
(declare-function office-reader-annotation-style "office-reader-annotate")
(declare-function dictionary-search "dictionary")
(declare-function office-reader-epub--refresh-panels "office-reader-epub-panels")
(defvar office-reader-annotations-mode)
(defvar flyspell-generic-check-word-predicate)
(defvar ispell-program-name)
(defvar follow-mode)

;;;; View settings per book

(defcustom office-reader-epub-settings-file
  (locate-user-emacs-file "office-reader-epub-settings.eld")
  "File where the view settings of each book are kept (theme, size, font, spacing, margins)."
  :type 'file :group 'office-reader-epub)

(defvar-local office-reader-epub--restoring nil
  "Non-nil while remembered view settings are applied, so they are not written back.")

(defun office-reader-epub--read-settings ()
  "Alist of book file to its view settings plist."
  (when (file-readable-p office-reader-epub-settings-file)
    (with-temp-buffer
      (insert-file-contents office-reader-epub-settings-file)
      (condition-case nil (read (current-buffer)) (end-of-file nil)))))

(defun office-reader-epub--current-settings ()
  "View settings of this buffer as a plist."
  (append (list :theme office-reader-epub--theme
                :scale (if (bound-and-true-p text-scale-mode) text-scale-mode-amount 0)
                :family (and (bound-and-true-p buffer-face-mode)
                             (plist-get buffer-face-mode-face :family))
                :spacing line-spacing
                :margin left-margin-width)
          (office-reader-epub--layout-settings)))

(defun office-reader-epub--remember-settings ()
  "Write this book's view settings to `office-reader-epub-settings-file'."
  (when (and buffer-file-name office-reader--doc (not office-reader-epub--restoring))
    (let* ((file (file-truename buffer-file-name))
           (all (cons (cons file (office-reader-epub--current-settings))
                      (assoc-delete-all file (office-reader-epub--read-settings)))))
      (make-directory (file-name-directory (expand-file-name office-reader-epub-settings-file)) t)
      (with-temp-file office-reader-epub-settings-file
        (let ((print-length nil) (print-level nil))
          (insert ";; office-reader EPUB view settings  -*- lisp-data -*-\n")
          (prin1 (seq-take all 500) (current-buffer))
          (insert "\n"))))))

(defun office-reader-epub--restore-settings ()
  "Apply the remembered view settings of this book."
  (when-let* ((settings (and buffer-file-name
                             (cdr (assoc (file-truename buffer-file-name)
                                         (office-reader-epub--read-settings))))))
    (let ((office-reader-epub--restoring t)
          (inhibit-message t))
      (office-reader-epub--restore-layout settings)
      (when-let* ((theme (plist-get settings :theme)))
        (unless (eq theme office-reader-epub--theme) (office-reader-epub-theme theme)))
      (text-scale-set (or (plist-get settings :scale) 0))
      (when-let* ((family (plist-get settings :family)))
        (buffer-face-set (list :family family)))
      (setq-local line-spacing (plist-get settings :spacing))
      (office-reader-epub--set-margin (or (plist-get settings :margin) 0)))))

(defun office-reader-epub--set-margin (columns)
  "Give the text COLUMNS columns of margin on both sides."
  (setq-local left-margin-width columns
              right-margin-width columns)
  (dolist (window (get-buffer-window-list (current-buffer) nil t))
    (set-window-margins window columns columns)))

(defun office-reader-epub-margin (columns)
  "Set the width of the left and right margins to COLUMNS columns."
  (interactive (list (read-number "Margin in columns: " left-margin-width)))
  (office-reader--require-doc)
  (office-reader-epub--set-margin (max 0 (truncate columns)))
  (office-reader-epub--remember-settings))

;;;; Progress

(defun office-reader-epub-progress (&optional pos)
  "Fraction (0 to 1) of the book before POS (default the window start)."
  (let* ((pos (or pos (window-start)))
         (index (office-reader-epub--chapter-at pos))
         (bounds (office-reader-epub--chapter-bounds index))
         (length (if bounds (max 1 (- (cdr bounds) (car bounds))) 1))
         (fraction (if bounds (/ (float (max 0 (- pos (car bounds)))) length) 0.0)))
    (min 1.0 (/ (+ index (min 1.0 fraction)) (max 1 (office-reader-epub--count))))))

(defun office-reader-epub-goto-percent (percent)
  "Go to PERCENT (0 to 100) of the book."
  (interactive (list (read-number "Go to percent: " (round (* 100 (office-reader-epub-progress))))))
  (office-reader--require-doc)
  (let* ((count (office-reader-epub--count))
         (position (* (/ (max 0.0 (min 100.0 (float percent))) 100.0) count))
         (index (min (1- count) (floor position)))
         (fraction (min 1.0 (- position index))))
    (office-reader-epub-goto index)
    (let ((bounds (office-reader-epub--chapter-bounds index)))
      (goto-char (min (cdr bounds) (+ (car bounds) (round (* fraction (- (cdr bounds) (car bounds)))))))
      (beginning-of-line)
      (office-reader-epub--recenter))))

;;;; Two-page spread

(defun office-reader-epub-toggle-spread ()
  "Show the book as a two-page spread (two columns), or back in one."
  (interactive)
  (office-reader--require-doc)
  (office-reader-epub-columns (if (bound-and-true-p follow-mode) 1 2)))

;;;; Dictionary

(defun office-reader-epub-lookup-word ()
  "Look the selected text, or the word at point, up in the dictionary."
  (interactive)
  (let ((word (if (use-region-p)
                  (buffer-substring-no-properties (region-beginning) (region-end))
                (thing-at-point 'word t))))
    (unless (and word (not (string-blank-p word))) (user-error "No word at point"))
    (unless (or (fboundp 'dictionary-search) (require 'dictionary nil t))
      (user-error "Dictionary lookup needs dictionary.el"))
    (dictionary-search (string-trim word))))

;;;; Spell checking of the chapter source

(defcustom office-reader-epub-source-spell-check t
  "Non-nil checks the spelling of the text in a chapter source buffer.
Markup is not checked.  Needs the spell checker `ispell-program-name' names."
  :type 'boolean :group 'office-reader-epub)

(defun office-reader-epub--spell-program ()
  "The spell checking program, or nil when there is none."
  (require 'ispell)
  (and (stringp ispell-program-name) (executable-find ispell-program-name)))

(defun office-reader-epub--spell-predicate ()
  "Non-nil when the word before point is text, not markup, in the source buffer.
nXML draws character data in `nxml-text'; a mode that draws it plainly has no face there."
  (font-lock-ensure (line-beginning-position) (line-end-position))
  (let ((face (get-text-property (max (point-min) (1- (point))) 'face)))
    (or (null face) (memq 'nxml-text (ensure-list face)))))

(defun office-reader-epub--spell-on ()
  "Turn flyspell on with the predicate that skips markup.
Flyspell takes the major mode's predicate when it starts, so ours is set after."
  (flyspell-mode 1)
  (setq-local flyspell-generic-check-word-predicate #'office-reader-epub--spell-predicate))

(defun office-reader-epub--source-spell-setup ()
  "Check the text of a chapter source buffer with flyspell."
  (when (and office-reader-epub-source-spell-check
             office-reader-epub-source-mode
             (office-reader-epub--spell-program))
    (office-reader-epub--spell-on)))

(add-hook 'office-reader-epub-source-mode-hook #'office-reader-epub--source-spell-setup)

(defun office-reader-epub-source-toggle-spell-check ()
  "Turn the spell checking of the chapter source on or off."
  (interactive)
  (if (bound-and-true-p flyspell-mode)
      (flyspell-mode -1)
    (unless (office-reader-epub--spell-program)
      (user-error "No spell checker found (see `ispell-program-name')"))
    (office-reader-epub--spell-on)))

;;;; Annotations: CFI anchors

(defun office-reader-epub--cfi-tokens (cfi)
  "Steps of the point CFI as a list of strings, without the leading slash."
  (split-string (string-remove-suffix ")" (string-remove-prefix "epubcfi(" cfi)) "/" t))

(defun office-reader-epub--range-cfi (start end)
  "Range CFI `epubcfi(PARENT,START,END)' from the point CFIs START and END.
Equal ones give START alone."
  (if (equal start end)
      start
    (let ((a (office-reader-epub--cfi-tokens start))
          (b (office-reader-epub--cfi-tokens end))
          (parent nil))
      (while (and (cdr a) (cdr b) (equal (car a) (car b)) (not (string-search ":" (car a))))
        (push (pop a) parent)
        (pop b))
      (format "epubcfi(/%s,/%s,/%s)" (string-join (nreverse parent) "/")
              (string-join a "/") (string-join b "/")))))

(defun office-reader-epub--cfi-range (cfi)
  "The point CFIs (START . END) of CFI, which is a point or a range."
  (let ((parts (split-string (string-remove-suffix ")" (string-remove-prefix "epubcfi(" cfi)) ",")))
    (if (= (length parts) 3)
        (cons (format "epubcfi(%s%s)" (nth 0 parts) (nth 1 parts))
              (format "epubcfi(%s%s)" (nth 0 parts) (nth 2 parts)))
      (cons cfi cfi))))

(defun office-reader-epub--end-position (cfi)
  "Buffer position just after the character the end CFI names the end of."
  (if (string-match ":\\([0-9]+\\))\\'" cfi)
      (let ((offset (string-to-number (match-string 1 cfi))))
        (if (> offset 0)
            (1+ (office-reader-epub--cfi-position
                 (replace-match (number-to-string (1- offset)) t t cfi 1)))
          (office-reader-epub--cfi-position cfi)))
    (office-reader-epub--cfi-position cfi)))

(defun office-reader-epub--range-positions (cfi)
  "Buffer positions (START . END) of CFI when its chapter is in the buffer, else nil."
  (pcase-let* ((`(,start . ,end) (office-reader-epub--cfi-range cfi))
               (`(,index . ,_) (office-reader-epub-dyn-cfi-resolve office-reader--doc start)))
    (when (or office-reader-epub--continuous (= index office-reader-epub--chapter))
      (let ((from (office-reader-epub--cfi-position start)))
        (cons from (max from (if (equal start end) from (office-reader-epub--end-position end))))))))

(defun office-reader-epub--text-bounds (beg end)
  "BEG and END moved inward to the first and last positions that hold book text."
  (while (and (< beg end) (not (get-text-property beg 'office-reader-epub-node))) (cl-incf beg))
  (while (and (< beg end) (not (get-text-property (1- end) 'office-reader-epub-node))) (cl-decf end))
  (cons beg end))

(defun office-reader-epub--selection-anchor (beg end)
  "Annotation anchor (:location :quote) of the text between BEG and END."
  (pcase-let ((`(,beg . ,end) (office-reader-epub--text-bounds beg end)))
    (when (= beg end) (user-error "Select book text first"))
    (unless (= (office-reader-epub--chapter-at beg) (office-reader-epub--chapter-at (1- end)))
      (user-error "Select text within one chapter"))
    (let* ((start (office-reader-epub-cfi-at beg))
           (last (office-reader-epub-cfi-at (1- end)))
           (stop (progn (string-match ":\\([0-9]+\\))\\'" last)
                        (replace-match (number-to-string (1+ (string-to-number (match-string 1 last))))
                                       t t last 1))))
      (list :location (list :cfi (office-reader-epub--range-cfi start stop))
            :quote (string-trim (replace-regexp-in-string
                                 "[ \t\n\r]+" " " (buffer-substring-no-properties beg end)))))))

(cl-defmethod office-reader-annotation-selection ((_ (eql epub)) _doc)
  "The selected text as a range CFI, or the text at point as a point CFI."
  (if (use-region-p)
      (office-reader-epub--selection-anchor (region-beginning) (region-end))
    (when-let* ((cfi (office-reader-epub-cfi-at)))
      (list :location (list :cfi cfi) :quote ""))))

(cl-defmethod office-reader-annotation-selection-text ((_ (eql epub)) _doc)
  (when (use-region-p)
    (buffer-substring-no-properties (region-beginning) (region-end))))

(cl-defmethod office-reader-annotation-goto-location ((_ (eql epub)) location)
  (office-reader-epub--goto-location
   (list :cfi (car (office-reader-epub--cfi-range (plist-get location :cfi))))))

;;;; Annotations: drawing

(defface office-reader-epub-annotation-marker
  '((t :inherit font-lock-warning-face :weight bold))
  "Face of the marker after text that carries a note.")

(defun office-reader-epub--annotation-face (record)
  "Face attributes drawing annotation RECORD in its style and colour."
  (let ((color (office-reader-annotation-color record)))
    (pcase (office-reader-annotation-style record)
      ('underline (list :underline (list :color color :style 'line)))
      ('squiggly (list :underline (list :color color :style 'wave)))
      ('strikethrough (list :strike-through color))
      (_ (append (list :background color :foreground "#000000")
                 (and (equal (plist-get record :kind) "note") '(:underline t)))))))

(defun office-reader-epub--annotation-overlay (record beg end)
  "Draw annotation RECORD over BEG to END."
  (let* ((overlay (make-overlay beg end nil t nil))
         (note (plist-get record :note))
         (note (and note (not (string-empty-p note)) note))
         (kind (plist-get record :kind)))
    (overlay-put overlay 'office-reader-epub-annotation t)
    (overlay-put overlay 'office-reader-annotation-id (plist-get record :id))
    (overlay-put overlay 'help-echo (or note (plist-get record :quote)))
    (when (< beg end)
      (overlay-put overlay 'face (office-reader-epub--annotation-face record)))
    (when (equal kind "note")
      (overlay-put overlay 'after-string
                   (propertize "✎" 'face 'office-reader-epub-annotation-marker
                               'help-echo (or note (plist-get record :quote)))))))

(defun office-reader-epub--draw-annotations ()
  "Draw the sidecar annotations whose chapter is in the buffer."
  (remove-overlays (point-min) (point-max) 'office-reader-epub-annotation t)
  (when (and (bound-and-true-p office-reader-annotations-mode) office-reader--doc
             (fboundp 'office-reader-annotation-records))
    (dolist (record (office-reader-annotation-records))
      (let* ((location (office-reader-annotation-location record))
             (cfi (plist-get location :cfi)))
        (when (and cfi (not (plist-get location :orphaned)))
          (condition-case nil
              (when-let* ((span (office-reader-epub--range-positions cfi)))
                (office-reader-epub--annotation-overlay record (car span) (cdr span)))
            (rust-error nil)))))))

(defun office-reader-epub--refresh-annotations (&rest _)
  "Redraw the annotations after the sidecar set changed."
  (when (derived-mode-p 'office-reader-epub-mode)
    (office-reader-epub--draw-annotations)
    (office-reader-epub--refresh-panels)))

(with-eval-after-load 'office-reader-annotate
  (advice-add 'office-reader-annotation--refresh :after #'office-reader-epub--refresh-annotations))

(provide 'office-reader-epub-reading)
;;; office-reader-epub-reading.el ends here
