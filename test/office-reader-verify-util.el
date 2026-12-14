;;; office-reader-verify-util.el --- Helpers for the cross-format verification tests  -*- lexical-binding: t; -*-

;;; Commentary:

;; Shared by test/office-reader-verify-*-test.el.  Every helper is prefixed
;; `orv-' so it cannot collide with the per-format test files that
;; `make test-elisp' loads into the same Emacs.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'saveplace)
(require 'bookmark)

(defvar image-types)

(defconst orv-fixtures
  (expand-file-name "fixtures/" (file-name-directory (or load-file-name buffer-file-name)))
  "Directory of the shared fixtures.")

(defconst orv-formats
  '((hwp . ("hwp/multipage3.hwpx" . office-reader-hwp))
    (pdf . ("pdf/multipage4.pdf" . office-reader-pdf))
    (word . ("word/sample.docx" . office-reader-word))
    (grid . ("grid/multisheet.xlsx" . office-reader-grid))
    (deck . ("deck/sample.pptx" . office-reader-deck))
    (epub . ("epub/epub3-ko.epub" . office-reader-epub))
    (comic . ("comic/sample.cbz" . office-reader-comic))
    (photo . ("photo/small.psd" . office-reader-photo))
    (vector . ("vector/dusk-poster.vectorcraft" . office-reader-vector))
    (djvu . ("djvu/in-flanders-fields-1921.djvu" . office-reader-djvu))
    (audio . ("audio/sample.scraft" . office-reader-audio)))
  "Format symbol -> (FIXTURE . FEATURE).")

(defun orv-require (format)
  "Load FORMAT's Lisp and module, or skip the calling test."
  (let ((feature (cddr (assq format orv-formats))))
    (unless (office-reader-module-path format)
      (if (member (symbol-name format)
                  (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")))
          (error "Required %s module missing" format)
        (ert-skip (format "%s module not built" format))))
    (require (or feature (cdr (cdr (assq format orv-formats)))))
    (office-reader-require-module format)))

(defun orv-copy (format &optional fixture)
  "Copy FORMAT's fixture (or FIXTURE) into a fresh temp dir; return the path."
  (let* ((rel (or fixture (cadr (assq format orv-formats))))
         (dir (make-temp-file "orv" t))
         (dest (expand-file-name (file-name-nondirectory rel) dir)))
    (copy-file (expand-file-name rel orv-fixtures) dest)
    dest))

;; The batch frame reuses one window for every test; clear what the package
;; keeps in window parameters so one test cannot leak into the next.  (The leak
;; itself is covered by a dedicated test in office-reader-verify-features-test.)
(defun orv-reset-window ()
  "Forget office-reader's per-window state in the selected window."
  (dolist (key '(office-reader-page office-reader-scale office-reader-rotation
                 office-reader-overlay office-reader-deck-slide office-reader-epub-spine
                 office-reader-epub-node office-reader-grid-formula))
    (set-window-parameter nil key nil)))

(defmacro orv-visiting (file &rest body)
  "Visit FILE with image display stubbed (batch has no display); run BODY there."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
             ((symbol-function 'image-type-available-p)
              (lambda (type) (memq type '(png svg))))
             ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
     (cl-progv '(image-types large-file-warning-threshold)
         (list (append '(png svg) (bound-and-true-p image-types)) nil)
       (let ((buf (progn (delete-other-windows) (orv-reset-window) (find-file ,file))))
         (unwind-protect
             (with-current-buffer buf
               (switch-to-buffer buf)
               (run-hook-with-args 'window-buffer-change-functions (selected-window))
               ,@body)
           (when (buffer-live-p buf)
             (with-current-buffer buf (set-buffer-modified-p nil))
             (kill-buffer buf)))))))

(defun orv-keys (keys)
  "Run the key sequence KEYS (kbd syntax) in the current buffer."
  (let ((buf (current-buffer)))
    (execute-kbd-macro (kbd keys))
    (set-buffer buf)))

(defun orv-png-p (data)
  "Non-nil if DATA is a PNG byte string."
  (and (stringp data) (> (length data) 8)
       (string= (substring data 1 4) "PNG")))

;; Pure-elisp PNG decoding (8-bit, non-interlaced, colour types 0/2/4/6 -
;; what the modules emit), so the dark-mode checks measure real pixels.
(defun orv-png-mean-luminance (png)
  "Mean relative luminance 0.0-1.0 of PNG, a unibyte byte string."
  (plist-get (orv-png-luminance-stats png) :mean))

(defun orv-png-luminance-stats (png)
  "Plist (:mean :max :light) of PNG's luminance in 0.0-1.0.
:max is the brightest sampled pixel, :light the share of samples above 0.6."
  (unless (zlib-available-p) (ert-skip "Emacs built without zlib"))
  (let ((p 8) (idat nil) w h ct)
    (while (< p (length png))
      (let ((n (logior (ash (aref png p) 24) (ash (aref png (+ p 1)) 16)
                       (ash (aref png (+ p 2)) 8) (aref png (+ p 3))))
            (type (substring png (+ p 4) (+ p 8))))
        (cond ((string= type "IHDR")
               (setq w (logior (ash (aref png (+ p 8)) 24) (ash (aref png (+ p 9)) 16)
                               (ash (aref png (+ p 10)) 8) (aref png (+ p 11)))
                     h (logior (ash (aref png (+ p 12)) 24) (ash (aref png (+ p 13)) 16)
                               (ash (aref png (+ p 14)) 8) (aref png (+ p 15)))
                     ct (aref png (+ p 17))))
              ((string= type "IDAT") (push (substring png (+ p 8) (+ p 8 n)) idat)))
        (setq p (+ p 12 n))))
    (let* ((raw (with-temp-buffer
                  (set-buffer-multibyte nil)
                  (insert (apply #'concat (nreverse idat)))
                  (unless (zlib-decompress-region (point-min) (point-max))
                    (error "PNG inflate failed"))
                  (buffer-string)))
           (ch (pcase ct (0 1) (2 3) (4 2) (6 4) (_ (error "PNG colour type %s" ct))))
           (stride (* w ch))
           (prev (make-vector stride 0))
           (sum 0.0) (count 0) (o 0) (mx 0.0) (light 0))
      (dotimes (_y h)
        (let ((f (aref raw o)) (row (make-vector stride 0)))
          (setq o (1+ o))
          (dotimes (i stride)
            (let* ((x (aref raw (+ o i)))
                   (a (if (>= i ch) (aref row (- i ch)) 0))
                   (b (aref prev i))
                   (c (if (>= i ch) (aref prev (- i ch)) 0)))
              (aset row i
                    (logand 255
                            (+ x (pcase f
                                   (0 0) (1 a) (2 b) (3 (ash (+ a b) -1))
                                   (4 (let* ((pa (abs (- b c))) (pb (abs (- a c)))
                                             (pc (abs (- (+ a b) (* 2 c)))))
                                        (cond ((and (<= pa pb) (<= pa pc)) a)
                                              ((<= pb pc) b) (t c))))))))))
          (setq o (+ o stride) prev row)
          (cl-loop for x from 0 below w by 2
                   do (let ((l (if (>= ch 3)
                                   (+ (* 0.2126 (aref row (* x ch)))
                                      (* 0.7152 (aref row (+ 1 (* x ch))))
                                      (* 0.0722 (aref row (+ 2 (* x ch)))))
                                 (aref row (* x ch)))))
                        (setq sum (+ sum l) count (1+ count) mx (max mx l))
                        (when (> l 153) (setq light (1+ light)))))))
      (list :mean (/ sum count 255.0) :max (/ mx 255.0) :light (/ (float light) count)))))

(defun orv-displayed-png ()
  "PNG data of the page or slide image shown in the selected window, or nil."
  (let* ((ov (window-parameter (selected-window) 'office-reader-overlay))
         (disp (or (and ov (overlay-get ov 'display))
                   (get-text-property (point-min) 'display)))
         (data (and (consp disp) (plist-get (cdr disp) :data))))
    (and data (eq (plist-get (cdr disp) :type) 'png) (orv-png-p data) data)))

(defun orv-displayed-luminance ()
  "Mean luminance of the image shown in the selected window."
  (orv-png-mean-luminance (or (orv-displayed-png) (error "No PNG shown"))))

(defmacro orv-with-emacs-background (mode &rest body)
  "Run BODY as if Emacs used a MODE (`dark' or `light') theme.
Sets `frame-background-mode' and the default face colours (black on white,
or white on black), which stand in for a loaded theme in batch Emacs."
  (declare (indent 1))
  `(let ((old-mode frame-background-mode)
         (_ (when (and custom-enabled-themes
                       (not (eq ,mode (frame-parameter nil 'background-mode))))
              (ert-skip (format "a %s theme is loaded; this case needs a %s one"
                                (frame-parameter nil 'background-mode) ,mode))))
         (old-bg (face-attribute 'default :background))
         (old-fg (face-attribute 'default :foreground)))
     (unwind-protect
         (progn
           (setq frame-background-mode ,mode)
           (frame-set-background-mode (selected-frame))
           (set-face-attribute 'default nil
                               :background (if (eq ,mode 'dark) "#000000" "#ffffff")
                               :foreground (if (eq ,mode 'dark) "#ffffff" "#000000"))
           ,@body)
       (setq frame-background-mode old-mode)
       (set-face-attribute 'default nil :background old-bg :foreground old-fg)
       (frame-set-background-mode (selected-frame)))))

(defun orv-face-colour (faces attr)
  "Colour ATTR (:foreground or :background) of FACES (a `face' property value).
The first face in FACES that specifies ATTR wins, as in redisplay; the
default face is the fallback."
  (let ((value nil))
    (cl-labels ((walk (f)
                  (cond (value)
                        ((null f))
                        ((and (consp f) (keywordp (car f)))
                         (let ((v (plist-get f attr)))
                           (when (and (stringp v) (not (string-prefix-p "unspecified" v)))
                             (setq value v))))
                        ((consp f) (dolist (x f) (walk x)))
                        ((facep f)
                         (let ((v (face-attribute f attr nil t)))
                           (when (and (stringp v) (not (string-prefix-p "unspecified" v)))
                             (setq value v)))))))
      (walk faces))
    (or value (face-attribute 'default attr nil t))))

(defvar orv-ignore-faces nil
  "Faces `orv-text-contrasts' skips (decorations that hide text on purpose).")

(defun orv-text-contrasts (&optional beg end regexp)
  "Contrast of every run of text matching REGEXP between BEG and END.
Return a list of (CONTRAST TEXT FG BG), lowest first.  Runs share one
`face' property value; a run counts when REGEXP (default word characters)
matches it."
  (let ((p (or beg (point-min))) (end (or end (point-max))) out)
    (while (< p end)
      (let* ((next (min end (next-single-char-property-change p 'face nil end)))
             (text (buffer-substring-no-properties p next)))
        (when (and (string-match-p (or regexp "[[:alnum:]]") text)
                   (not (memq (get-char-property p 'face) orv-ignore-faces)))
          (let* ((faces (get-char-property p 'face))
                 (fg (orv-face-colour faces :foreground))
                 (bg (orv-face-colour faces :background)))
            (push (list (orv-contrast fg bg) (string-trim text) fg bg) out)))
        (setq p next)))
    (sort out (lambda (a b) (< (car a) (car b))))))

(defun orv-rgb (colour)
  "RGB list (0.0-1.0 each) of COLOUR.
Hex colours are parsed here: in batch Emacs `color-name-to-rgb' snaps them
to the terminal's eight colours."
  (if (string-match "\\`#\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\'" colour)
      (mapcar (lambda (i) (/ (string-to-number (match-string i colour) 16) 255.0)) '(1 2 3))
    (color-name-to-rgb colour)))

(defun orv-contrast (fg bg)
  "WCAG contrast ratio between colours FG and BG."
  (cl-flet ((lum (c)
              (let ((rgb (orv-rgb c)))
                (unless rgb (error "Unresolvable colour %S" c))
                (cl-destructuring-bind (r g b)
                    (mapcar (lambda (v) (if (<= v 0.03928) (/ v 12.92)
                                          (expt (/ (+ v 0.055) 1.055) 2.4)))
                            rgb)
                  (+ (* 0.2126 r) (* 0.7152 g) (* 0.0722 b))))))
    (let ((a (lum fg)) (b (lum bg)))
      (/ (+ (max a b) 0.05) (+ (min a b) 0.05)))))

;;;; A non-initial position in every format

(defvar office-reader-epub--spine)

(defun orv-goto (format)
  "Move the current FORMAT buffer to a non-initial position."
  (pcase format
    ((or 'hwp 'pdf 'word) (office-reader-goto-page 3))
    ('deck (office-reader-deck-goto 3))
    ('grid (office-reader-grid-activate-sheet 1)
           (office-reader-grid--select-cell 19 3))
    ('epub (office-reader-epub-goto 2)
           (forward-line 6))))

(defun orv-where (format)
  "Comparable description of the position in the current FORMAT buffer."
  (pcase format
    ((or 'hwp 'pdf 'word 'deck) (office-reader-current-page))
    ('grid (list office-reader-grid--sheet (office-reader-grid-active-ref)))
    ('epub (office-reader-epub--location))))

(defconst orv-where-expected
  '((hwp . 2) (pdf . 2) (word . 2) (deck . 3)
    (grid . (1 "D20")))
  "Where `orv-goto' puts each format (EPUB is compared to itself).")

;;;; save-place and bookmark environments

(defvar save-place-alist)
(defvar save-place-loaded)
(defvar save-place-file)
(defvar bookmark-alist)
(defvar bookmark-default-file)
(defvar bookmark-save-flag)
(defvar bookmark-bmenu-toggle-filenames)
(defvar office-reader-epub-places-file)

(defmacro orv-with-save-place (&rest body)
  "Run BODY with `save-place-mode' and `office-reader-saveplace-mode' on.
The save-place file and the EPUB places file live in a fresh temp dir."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "orv-sp" t))
          (save-place-file (expand-file-name "places" dir))
          (office-reader-epub-places-file (expand-file-name "epub-places.eld" dir))
          (office-reader-places-file (expand-file-name "office-places.eld" dir))
          (office-reader--places nil)
          (save-place-alist nil)
          (save-place-loaded nil)
          (was-sp (bound-and-true-p save-place-mode))
          (was-or (bound-and-true-p office-reader-saveplace-mode)))
     (require 'saveplace)
     (unwind-protect
         (progn (save-place-mode 1) (office-reader-saveplace-mode 1) ,@body)
       (save-place-mode (if was-sp 1 -1))
       (office-reader-saveplace-mode (if was-or 1 -1)))))

(defun orv-emacs-restart (&optional raw)
  "Write the save-place file and forget everything in memory, as a restart does.
With RAW, read the file back with `read' and mark the alist loaded, which
skips `save-place--normalize-alist'; otherwise the next `find-file' reloads
the file through the normal `save-place-load-alist-from-file' path."
  (office-reader-saveplace--save-all)
  (save-place-alist-to-file)
  (setq office-reader--places nil save-place-alist nil save-place-loaded nil)
  (when raw
    (with-temp-buffer
      (insert-file-contents save-place-file)
      (setq save-place-alist (read (current-buffer))
            save-place-loaded t))))

(defmacro orv-with-bookmarks (&rest body)
  "Run BODY with an empty bookmark list persisted to a temp file."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "orv-bm" t))
          (bookmark-default-file (expand-file-name "bookmarks" dir))
          (bookmark-alist nil)
          (bookmark-save-flag nil))
     (require 'bookmark)
     ,@body))

(provide 'office-reader-verify-util)
;;; office-reader-verify-util.el ends here
