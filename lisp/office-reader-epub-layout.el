;;; office-reader-epub-layout.el --- Page layout of the EPUB reader  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; How the pages of an EPUB are laid out, remembered per book with the other
;; view settings (office-reader-epub-reading.el):
;; - columns: the book is spread over 1, 2 or (auto) as many windows as fit,
;;   which continue one another under `follow-mode'; the margin of
;;   `office-reader-epub-margin' is the gap around each column;
;; - a maximum text width: a window wider than that gets side margins that
;;   centre the text, again when the window is resized;
;; - justified text: each paragraph is filled to the text width and justified,
;;   the wrapping newlines marked so that copying gives the paragraph back;
;; - hyphenation: the soft hyphens of the book are kept, so a word can break
;;   at them, instead of being dropped;
;; - custom theme colours next to light, dark and sepia;
;; - the full-screen frame and the reload of the book.
;; `office-reader-epub-view-settings' offers all of them in one menu.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-epub)

(defvar follow-mode)

(defconst office-reader-epub--soft-hyphen ?­
  "Character a book uses to mark where a word may be broken.")

(defconst office-reader-epub--soft-hyphen-mark ?\u02d7
  "Rare character of the same byte length standing for a soft hyphen while `shr' renders.")

(defvar-local office-reader-epub--columns 1
  "How many columns the book is shown in: 1, 2 or `auto'.")

(defvar-local office-reader-epub--max-width nil
  "Widest text, in columns, or nil for the window's width.")

(defvar-local office-reader-epub--justify nil
  "Non-nil when paragraphs are justified.")

(defvar-local office-reader-epub--hyphenate nil
  "Non-nil when the soft hyphens of the book are kept as places to break a word.")

(defvar-local office-reader-epub--colors nil
  "Custom theme colours: (:background COLOR :foreground COLOR), or nil.")

(defvar-local office-reader-epub--columns-pending nil
  "Non-nil until the columns have been set up in a window showing the book.")

(defvar-local office-reader-epub--justified-width nil
  "Text width the chapters on show were justified for.")

(defvar office-reader-epub--fitting nil
  "Non-nil while the windows of a book are being fitted, so that it does not recurse.")

(defcustom office-reader-epub-max-auto-columns 6
  "Most columns the `auto' setting uses (and upper limit unless `office-reader-max-columns' is larger)."
  :type 'natnum
  :group 'office-reader)

(declare-function office-reader-epub--remember-settings "office-reader-epub-reading")

;;;; Settings

(defun office-reader-epub--layout-settings ()
  "The layout settings of this buffer as a plist."
  (list :flow (if office-reader-epub--continuous 'continuous 'paginated)
        :columns office-reader-epub--columns
        :max-width office-reader-epub--max-width
        :justify office-reader-epub--justify
        :hyphenate office-reader-epub--hyphenate
        :colors office-reader-epub--colors))

(defun office-reader-epub--restore-layout (settings)
  "Take the layout from SETTINGS (a plist); windows follow when the book is shown."
  (when (plist-member settings :flow)
    (setq office-reader-epub--continuous (eq (plist-get settings :flow) 'continuous)))
  (setq office-reader-epub--columns (or (plist-get settings :columns) 1)
        office-reader-epub--max-width (plist-get settings :max-width)
        office-reader-epub--justify (plist-get settings :justify)
        office-reader-epub--hyphenate (plist-get settings :hyphenate)
        office-reader-epub--colors (plist-get settings :colors)
        office-reader-epub--columns-pending (not (eql 1 office-reader-epub--columns))))

;;;; Windows: columns and maximum width

(defun office-reader-epub--book-windows ()
  "Windows of the selected frame showing this book, left to right."
  (sort (get-buffer-window-list (current-buffer) nil nil)
        (lambda (a b) (< (car (window-edges a)) (car (window-edges b))))))

(defun office-reader-epub--window-room (window)
  "Columns of WINDOW that text and margins share."
  (let ((margins (window-margins window)))
    (+ (window-body-width window) (or (car margins) 0) (or (cdr margins) 0))))

(defun office-reader-epub--wanted-columns ()
  "How many columns to show: the setting, or as many as fit for `auto'."
  (if (eq office-reader-epub--columns 'auto)
      (let* ((windows (office-reader-epub--book-windows))
             (room (apply #'+ (mapcar #'office-reader-epub--window-room windows)))
             (unit (+ (or office-reader-epub--max-width 80) (* 2 (max 1 left-margin-width)))))
        (max 1 (min office-reader-epub-max-auto-columns (floor room unit))))
    office-reader-epub--columns))

(defun office-reader-epub--arrange-columns ()
  "Show the book in as many side-by-side windows as columns are wanted."
  (let ((windows (office-reader-epub--book-windows))
        (wanted (office-reader-epub--wanted-columns)))
    (when windows
      (dolist (window windows)
        (set-window-margins window 0 0))
      (while (< (length windows) wanted)
        (let* ((widest (car (sort (copy-sequence windows)
                                  (lambda (a b) (> (window-total-width a) (window-total-width b))))))
               (new (condition-case nil (split-window widest nil 'right) (error nil))))
          (if new
              (progn
                (set-window-buffer new (current-buffer))
                (setq windows (office-reader-epub--book-windows))
                (when (> (length windows) 1)
                  (balance-windows (window-parent (car windows)))))
            (setq wanted (length windows)))))
      (while (> (length windows) wanted)
        (delete-window (car (last windows)))
        (setq windows (office-reader-epub--book-windows)))
      (when (> wanted 1)
        (balance-windows (window-parent (car windows))))
      (if (> wanted 1)
          (unless (bound-and-true-p follow-mode) (follow-mode 1))
        (when (bound-and-true-p follow-mode) (follow-mode -1))))))

(defun office-reader-epub--side-margin (window)
  "Columns of margin on each side of the text in WINDOW: the gap, or what centres the text."
  (let ((gap (max 0 left-margin-width)))
    (if office-reader-epub--max-width
        (max gap (/ (- (office-reader-epub--window-room window) office-reader-epub--max-width) 2))
      gap)))

(defun office-reader-epub--fit-margins ()
  "Centre the text of each window of the book within the maximum width."
  (dolist (window (office-reader-epub--book-windows))
    (let ((side (office-reader-epub--side-margin window)))
      (unless (equal (window-margins window) (cons side side))
        (set-window-margins window side side)))))

(defun office-reader-epub--text-width ()
  "Columns of text a line has in the first window showing the book."
  (let ((window (or (car (office-reader-epub--book-windows)) (selected-window))))
    (max 20 (- (office-reader-epub--window-room window)
               (* 2 (office-reader-epub--side-margin window))))))

(defun office-reader-epub--fit-windows (&rest _)
  "Set up the columns and margins of the book after the windows changed."
  (when (and (derived-mode-p 'office-reader-epub-mode) office-reader--doc
             (not office-reader-epub--fitting)
             (get-buffer-window (current-buffer)))
    (let ((office-reader-epub--fitting t))
      (when (or office-reader-epub--columns-pending (eq office-reader-epub--columns 'auto))
        (setq office-reader-epub--columns-pending nil)
        (office-reader-epub--arrange-columns))
      (office-reader-epub--fit-margins)
      (when (and office-reader-epub--justify
                 (not (eql office-reader-epub--justified-width (office-reader-epub--text-width))))
        (office-reader-epub--rerender-in-place)))))

(defun office-reader-epub--rerender-in-place ()
  "Draw the book again, keeping the reader's place."
  (let ((location (office-reader-epub--location)))
    (office-reader-epub--render)
    (office-reader-epub--goto-location location)))

(defun office-reader-epub--max-columns ()
  "Maximum allowed column count for EPUB views."
  (max 1 (or (and (boundp 'office-reader-max-columns) office-reader-max-columns)
             office-reader-epub-max-auto-columns)))

(defun office-reader-epub-columns (columns)
  "Show the book in COLUMNS columns: 1..max or `auto' (as many as fit)."
  (interactive
   (let* ((limit (office-reader-epub--max-columns))
          (choices (append (mapcar #'number-to-string (number-sequence 1 limit)) '("auto")))
          (choice (completing-read (format "Columns (1-%d or auto): " limit) choices nil t nil nil "1")))
     (list (if (equal choice "auto") 'auto (string-to-number choice)))))
  (office-reader--require-doc)
  (let ((limit (office-reader-epub--max-columns)))
    (unless (or (eq columns 'auto)
                (and (integerp columns) (>= columns 1) (<= columns limit)))
      (user-error "Columns are 1 through %d or auto" limit)))
  (setq office-reader-epub--columns columns
        office-reader-epub--columns-pending t)
  (office-reader-epub--fit-windows)
  (office-reader-epub--remember-settings)
  (message "Columns: %s" columns)
  columns)

(defun office-reader-epub-max-width (columns)
  "Limit the text to COLUMNS columns; zero removes the limit."
  (interactive (list (read-number "Maximum text width in columns (0 for none): "
                                  (or office-reader-epub--max-width 0))))
  (office-reader--require-doc)
  (setq office-reader-epub--max-width (and (> columns 0) (max 20 (truncate columns))))
  (office-reader-epub--fit-windows)
  (office-reader-epub--remember-settings)
  (message "Maximum width: %s" (or office-reader-epub--max-width "none")))

;;;; Justified text and hyphenation

(defun office-reader-epub--map-text (dom function)
  "Replace each text string of DOM with the result of FUNCTION on it, in place."
  (when (consp dom)
    (let ((cell (cddr dom)))
      (while cell
        (cond ((stringp (car cell)) (setcar cell (funcall function (car cell))))
              ((consp (car cell)) (office-reader-epub--map-text (car cell) function)))
        (setq cell (cdr cell)))))
  dom)

(defun office-reader-epub--mark-soft-hyphens (dom)
  "Keep the soft hyphens of DOM through `shr', which would drop them."
  (when office-reader-epub--hyphenate
    (office-reader-epub--map-text
     dom (lambda (text) (subst-char-in-string office-reader-epub--soft-hyphen
                                               office-reader-epub--soft-hyphen-mark text))))
  dom)

(defun office-reader-epub--restore-soft-hyphens (start end)
  "Turn the placeholders between START and END back into soft hyphens."
  (subst-char-in-region start end office-reader-epub--soft-hyphen-mark office-reader-epub--soft-hyphen))

(defun office-reader-epub--justify-paragraph (beg end)
  "Fill and justify the paragraph of the line BEG to END, marking the new line breaks."
  (save-excursion
    (goto-char beg)
    (let* ((indent (and (looking-at "^ +") (match-string 0)))
           (fill-prefix indent)
           (adaptive-fill-mode nil)
           (fill-column (office-reader-epub--text-width))
           (end-marker (copy-marker end t)))
      (when (> (- end beg) fill-column)
        (fill-region-as-paragraph beg end 'full)
        (goto-char beg)
        (while (search-forward "\n" (1- end-marker) t)
          (put-text-property (1- (point)) (point) 'office-reader-epub-wrap t))))))

(defun office-reader-epub--justify-region (start end)
  "Justify the paragraphs between START and END, skipping lines that hold pictures."
  (let ((end-marker (copy-marker end t)))
    (save-excursion
      (goto-char start)
      (while (< (point) end-marker)
        (let ((beg (point))
              (eol (line-end-position)))
          (when (and (< beg eol)
                     (not (text-property-not-all beg eol 'office-reader-epub-image nil))
                     (not (text-property-not-all beg eol 'display nil)))
            (office-reader-epub--justify-paragraph beg eol))
          (goto-char (min end-marker (1+ (line-end-position)))))))
    (setq office-reader-epub--justified-width (office-reader-epub--text-width))))

(defun office-reader-epub--typeset (start end)
  "Apply the justification and hyphenation settings to the chapter between START and END."
  (when office-reader-epub--hyphenate
    (office-reader-epub--restore-soft-hyphens start end))
  (when office-reader-epub--justify
    (office-reader-epub--justify-region start end)))

(defun office-reader-epub--unwrap (text)
  "TEXT, a copy of justified text, with each wrapping newline a space and spaces not doubled."
  (if (not office-reader-epub--justify)
      text
    (let ((chars (string-to-list text))
          (i 0))
      (dolist (c chars)
        (when (and (eq c ?\n) (get-text-property i 'office-reader-epub-wrap text))
          (aset text i ?\s))
        (setq i (1+ i)))
      (replace-regexp-in-string "\\([^ \n]\\) \\{2,\\}\\([^ \n]\\)" "\\1 \\2" text))))

(defun office-reader-epub-toggle-justify ()
  "Justify the paragraphs, or leave them ragged."
  (interactive)
  (office-reader--require-doc)
  (setq office-reader-epub--justify (not office-reader-epub--justify))
  (office-reader-epub--rerender-in-place)
  (office-reader-epub--remember-settings)
  (message "Justify: %s" (if office-reader-epub--justify "on" "off")))

(defun office-reader-epub-toggle-hyphenation ()
  "Let words break at the soft hyphens of the book, or drop them."
  (interactive)
  (office-reader--require-doc)
  (setq office-reader-epub--hyphenate (not office-reader-epub--hyphenate))
  (office-reader-epub--rerender-in-place)
  (office-reader-epub--remember-settings)
  (message "Hyphenation: %s" (if office-reader-epub--hyphenate "on" "off")))

;;;; Colours, full screen, reload

(defun office-reader-epub-theme-colors (background foreground)
  "Use BACKGROUND and FOREGROUND as the colours of the book (the `custom' theme)."
  (interactive
   (progn (office-reader--require-doc)
          (list (read-color "Background: ")
                (read-color "Text colour: "))))
  (office-reader--require-doc)
  (setq office-reader-epub--colors (list :background background :foreground foreground))
  (office-reader-epub-theme 'custom))

(defun office-reader-epub-fullscreen ()
  "Make the frame full screen, or bring it back."
  (interactive)
  (set-frame-parameter nil 'fullscreen
                       (unless (eq (frame-parameter nil 'fullscreen) 'fullboth) 'fullboth)))

(defun office-reader-epub-reload ()
  "Read the book from its file again."
  (interactive)
  (office-reader--require-doc)
  (revert-buffer nil t))

(defconst office-reader-epub--view-settings-menu
  '(("Flow: paginated or continuous" . office-reader-epub-toggle-paginated)
    ("Columns" . office-reader-epub-columns)
    ("Margin and column gap" . office-reader-epub-margin)
    ("Maximum text width" . office-reader-epub-max-width)
    ("Justify" . office-reader-epub-toggle-justify)
    ("Hyphenation" . office-reader-epub-toggle-hyphenation)
    ("Theme" . office-reader-epub-theme)
    ("Theme colours" . office-reader-epub-theme-colors)
    ("Font family" . office-reader-epub-font-family)
    ("Line spacing" . office-reader-epub-line-spacing)
    ("Larger text" . office-reader-epub-font-size-increase)
    ("Smaller text" . office-reader-epub-font-size-decrease)
    ("Reset text size" . office-reader-epub-font-size-reset))
  "The view settings the menu offers, with the command that changes each.")

(defun office-reader-epub-view-settings ()
  "Choose a view setting (font, layout, theme) to change."
  (interactive)
  (office-reader--require-doc)
  (let ((choice (completing-read "View setting: " office-reader-epub--view-settings-menu nil t)))
    (call-interactively (cdr (assoc choice office-reader-epub--view-settings-menu)))))

(provide 'office-reader-epub-layout)
;;; office-reader-epub-layout.el ends here
