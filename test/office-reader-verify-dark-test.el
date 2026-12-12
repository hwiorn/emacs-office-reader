;;; office-reader-verify-dark-test.el --- Dark view in every format  -*- lexical-binding: t; -*-

;;; Commentary:

;; Measures what the user sees: the mean luminance of the PNG a module
;; renders (and the window displays) before and after the dark view, and the
;; WCAG contrast of the colours the package puts on text under a dark and a
;; light Emacs background.

;;; Code:

(require 'office-reader-verify-util)

(defconst orv-dark--min-contrast 4.5 "WCAG AA contrast for body text.")

;;;; Page images

(dolist (format '(hwp pdf word deck))
  (let ((gap (eq format 'deck)))
    (eval
     `(ert-deftest ,(intern (format "orv-dark/%s/module-should-render-inverted-pages-dark-with-light-text" format)) ()
        ,@(when gap '(:expected-result :failed))
        (orv-require ',format)
        (let* ((fixture (expand-file-name (cadr (assq ',format orv-formats)) orv-fixtures))
               (doc (office-reader-backend-open ',format fixture nil))
               (normal (orv-png-luminance-stats
                        (cdr (office-reader-backend-render-page ',format doc 0 0.3 0 nil))))
               (inverted (orv-png-luminance-stats
                          (cdr (office-reader-backend-render-page ',format doc 0 0.3 0 t)))))
          (should (> (plist-get normal :mean) 0.8))
          (should (< (plist-get inverted :mean) 0.2))
          ;; light text: some pixels are clearly brighter than the dark paper
          (should (> (- (plist-get inverted :max) (plist-get inverted :mean)) 0.25))))
     t)))

(defun orv-dark--toggle (format)
  "Turn FORMAT's dark view on through its user entry point; return the how."
  (pcase format
    ((or 'hwp 'pdf) (orv-keys "d") "d")
    ('word (office-reader-run-command "view.darkMode") "palette view.darkMode")
    ('deck (call-interactively #'office-reader-dark-mode) "M-x office-reader-dark-mode")))

(dolist (format '(hwp pdf word deck))
  (let ((gap (memq format '(word deck))))
    (eval
     `(ert-deftest ,(intern (format "orv-dark/%s/should-show-dark-page-image-and-restore-on-toggle-back" format)) ()
        ,@(when gap '(:expected-result :failed))
        (orv-require ',format)
        (orv-visiting (orv-copy ',format)
          ;; small pages keep the pure-Lisp PNG decoder fast on a real display
          (when (derived-mode-p 'office-reader-mode)
            (ignore-errors (office-reader-set-scale 0.25)))
          (let ((before (orv-displayed-luminance)))
            (should (> before 0.8))
            (orv-dark--toggle ',format)
            (let ((dark (orv-displayed-luminance)))
              (should (< dark 0.2))
              (orv-dark--toggle ',format)
              (let ((back (orv-displayed-luminance)))
                (should (< (abs (- back before)) 0.01)))))))
     t)))

(ert-deftest orv-dark/word/m-x-office-reader-dark-mode-should-darken-and-restore-the-page ()
  "The core command works in DOCX; only its menu/key entry (view.darkMode) is a no-op."
  (orv-require 'word)
  (orv-visiting (orv-copy 'word)
    (office-reader-set-scale 0.25)
    (let ((before (orv-displayed-luminance)))
      (call-interactively #'office-reader-dark-mode)
      (should (< (orv-displayed-luminance) 0.2))
      (call-interactively #'office-reader-dark-mode)
      (should (< (abs (- before (orv-displayed-luminance))) 0.01)))))

(ert-deftest orv-dark/word/should-bind-a-key-to-the-dark-view-like-the-other-paged-formats ()
  :expected-result :failed
  (orv-require 'word)
  (orv-visiting (orv-copy 'word)
    (should (commandp (key-binding (kbd "d"))))
    (should-not (eq (key-binding (kbd "d")) 'self-insert-command))))

;;;; Grid

(defun orv-dark--require-colour-display ()
  "Skip unless faces resolve their colour specs (a graphic or 256-colour display)."
  (when (< (display-color-cells) 88)
    (ert-skip "face colour specs need a colour display (run in a GUI Emacs)")))

(defun orv-dark--grid-contrasts ()
  "Contrast of every alphanumeric run in the grid buffer, lowest first."
  (office-reader-grid-redraw)
  (orv-text-contrasts))

(dolist (mode '(dark light))
  (eval
   `(ert-deftest ,(intern (format "orv-dark/grid/package-faces-should-be-readable-on-a-%s-background" mode)) ()
      (orv-require 'grid)
      (orv-dark--require-colour-display)
      (orv-with-emacs-background ',mode
        (dolist (spec '((office-reader-grid-header . :self)
                        (office-reader-grid-header-active . :self)
                        (office-reader-grid-chart . :self)))
          (let ((fg (face-attribute (car spec) :foreground nil t))
                (bg (face-attribute (car spec) :background nil t)))
            (should (> (orv-contrast fg bg) orv-dark--min-contrast))))
        ;; Cell text uses the default foreground on these backgrounds.
        (dolist (face '(office-reader-grid-selection office-reader-grid-active-cell))
          (let ((bg (face-attribute face :background nil t))
                (fg (face-attribute 'default :foreground)))
            (should (> (orv-contrast fg bg) orv-dark--min-contrast))))))
   t))

(dolist (mode '(dark light))
  (eval
   `(ert-deftest ,(intern (format "orv-dark/grid/plain-cells-and-chrome-should-be-readable-on-a-%s-background" mode)) ()
      (orv-require 'grid)
      (orv-with-emacs-background ',mode
        (orv-visiting (orv-copy 'grid "grid/simple.csv")
          (let ((worst (car (orv-dark--grid-contrasts))))
            (should (> (car worst) orv-dark--min-contrast)))
          ;; selection over the data
          (office-reader-grid--select-cell 1 1)
          (office-reader-grid-redraw)
          (let ((worst (car (let ((orv-ignore-faces '(office-reader-grid-fill-handle)))
                              (orv-text-contrasts)))))
            (should (> (car worst) orv-dark--min-contrast)))))
      t)
   t))

(ert-deftest orv-dark/grid/fill-handle-should-not-hide-the-last-character-of-the-selected-cell ()
  "The handle face paints foreground and background alike, so the character
under it (the last one of the corner cell) is invisible."
  (orv-dark--require-colour-display)
  (orv-require 'grid)
  (orv-visiting (orv-copy 'grid "grid/simple.csv")
    (office-reader-grid--select-cell 1 1)
    (office-reader-grid-redraw)
    (let ((hidden (cl-remove-if-not (lambda (r) (< (car r) 1.1)) (orv-text-contrasts))))
      (should-not hidden))))

(ert-deftest orv-dark/grid/cell-with-a-light-fill-and-default-text-should-stay-readable-on-a-dark-theme ()
  "ext.xlsx B1 has a yellow fill and no font colour: Excel draws it black."
  (orv-require 'grid)
  (orv-with-emacs-background 'dark
    (orv-visiting (orv-copy 'grid "grid/ext.xlsx")
      (let ((low (cl-remove-if (lambda (r) (> (car r) orv-dark--min-contrast))
                               (orv-dark--grid-contrasts))))
        (should-not low)))))

(ert-deftest orv-dark/grid/should-switch-faces-with-the-emacs-background ()
  (orv-require 'grid)
  (orv-dark--require-colour-display)
  (let (dark-bg light-bg)
    (orv-with-emacs-background 'dark
      (setq dark-bg (face-attribute 'office-reader-grid-header :background nil t)))
    (orv-with-emacs-background 'light
      (setq light-bg (face-attribute 'office-reader-grid-header :background nil t)))
    (should-not (equal dark-bg light-bg))
    (should (< (orv-png-luminance-from-colour dark-bg) 0.2))
    (should (> (orv-png-luminance-from-colour light-bg) 0.7))))

(defun orv-png-luminance-from-colour (colour)
  "Relative luminance of COLOUR."
  (cl-destructuring-bind (r g b) (orv-rgb colour)
    (+ (* 0.2126 r) (* 0.7152 g) (* 0.0722 b))))

;;;; Deck thumbnails and notes

(ert-deftest orv-dark/deck/notes-and-thumbnail-labels-should-be-readable-on-a-dark-background ()
  (orv-require 'deck)
  (orv-with-emacs-background 'dark
    (orv-visiting (orv-copy 'deck)
      (office-reader-deck-toggle-layout)
      (dolist (buf (list office-reader-deck--thumbnails-buffer office-reader-deck--notes-buffer))
        (should (buffer-live-p buf))
        (with-current-buffer buf
          (when-let* ((worst (car (orv-text-contrasts))))
            (should (> (car worst) orv-dark--min-contrast)))))
      (office-reader-deck-toggle-layout))))

;;;; EPUB

(ert-deftest orv-dark/epub/dark-theme-should-use-light-text-on-dark-and-restore-on-cycling-back ()
  (orv-require 'epub)
  (orv-visiting (orv-copy 'epub)
    (let ((names (mapcar #'car office-reader-epub-themes)))
      (should (eq 'light office-reader-epub--theme))
      (orv-keys "d")
      (should (eq 'dark office-reader-epub--theme))
      (let* ((attrs (alist-get 'dark office-reader-epub-themes))
             (fg (plist-get attrs :foreground)) (bg (plist-get attrs :background)))
        (should (> (orv-contrast fg bg) orv-dark--min-contrast))
        (should (< (orv-png-luminance-from-colour bg) 0.2))
        (should (> (orv-png-luminance-from-colour fg) 0.5))
        (should (equal bg (plist-get (cadr (assq 'default face-remapping-alist)) :background))))
      (dotimes (_ (1- (length names))) (orv-keys "d"))
      (should (eq 'light office-reader-epub--theme))
      (should-not (cl-find-if (lambda (e) (and (eq (car e) 'default) (plist-get (cadr e) :background)))
                              face-remapping-alist)))))

(ert-deftest orv-dark/epub/sepia-and-dark-themes-should-meet-contrast ()
  (dolist (theme '(dark sepia))
    (let ((attrs (alist-get theme office-reader-epub-themes)))
      (should (> (orv-contrast (plist-get attrs :foreground) (plist-get attrs :background))
                 orv-dark--min-contrast)))))

(dolist (emacs-mode '(dark light))
  (dolist (epub-theme '(light dark))
    (eval
     `(ert-deftest ,(intern (format "orv-dark/epub/text-should-be-readable-with-%s-emacs-and-%s-epub-theme" emacs-mode epub-theme)) ()
        (orv-require 'epub)
        (orv-with-emacs-background ',emacs-mode
          (orv-visiting (orv-copy 'epub)
            (office-reader-epub-theme ',epub-theme)
            (let* ((attrs (alist-get ',epub-theme office-reader-epub-themes))
                   (default-fg (or (plist-get attrs :foreground) (face-attribute 'default :foreground)))
                   (default-bg (or (plist-get attrs :background) (face-attribute 'default :background)))
                   (low nil))
              (dolist (run (orv-text-contrasts))
                (cl-destructuring-bind (_c text fg bg) run
                  (let ((fg (if (equal fg (face-attribute 'default :foreground)) default-fg fg))
                        (bg (if (equal bg (face-attribute 'default :background)) default-bg bg)))
                    (when (< (orv-contrast fg bg) orv-dark--min-contrast)
                      (push (list text fg bg (orv-contrast fg bg)) low)))))
              (should-not low)))))
     t)))

;; The sheet tabs name tab-line faces that exist only once tab-line.el is
;; loaded; in a fresh Emacs the GUI logs "Invalid face reference:
;; tab-line-tab-current" on every redraw and the tabs are unstyled.
(defconst orv-dark--lisp-dir
  (expand-file-name "../lisp" (file-name-directory (or load-file-name buffer-file-name)))
  "The package's lisp directory, found when this file loads.")

(ert-deftest orv-dark/grid/sheet-tab-faces-should-exist-without-loading-tab-line-first ()
  (let ((out (shell-command-to-string
              (format "%s --batch -Q -L %s --eval %s 2>&1"
                      (shell-quote-argument (expand-file-name invocation-name invocation-directory))
                      (shell-quote-argument orv-dark--lisp-dir)
                      (shell-quote-argument
                       "(progn (require 'office-reader-grid) (princ (mapcar (lambda (f) (and (facep f) t)) '(tab-line-tab-current tab-line-tab tab-line-highlight tab-line))))")))))
    (should (string-match-p "(t t t t)" out))))

(provide 'office-reader-verify-dark-test)
;;; office-reader-verify-dark-test.el ends here
