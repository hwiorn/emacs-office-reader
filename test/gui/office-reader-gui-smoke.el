;;; office-reader-gui-smoke.el --- Real-GUI smoke check  -*- lexical-binding: t; -*-

;; Run in a graphical Emacs (no batch, no stubs: real image display):
;;
;;   ORV_ROOT=$PWD ORV_LOG=/tmp/orv-gui.log \
;;     /Applications/Emacs.app/Contents/MacOS/Emacs -Q -l $PWD/test/gui/office-reader-gui-smoke.el
;;
;; Give -l an absolute path: a GUI Emacs started from a shell does not start
;; in the shell's directory, and a failed load waits in the debugger.
;;
;; Opens every fixture in its mode, drives a few commands through key
;; sequences, logs one OK/FAIL line per step plus the *Messages* buffer to
;; ORV_LOG, and exits (status 0 when every step passed).  ORV_THEME names a
;; theme to load first (default modus-vivendi).

;;; Code:

(defvar orv-gui-root (or (getenv "ORV_ROOT") default-directory))
(defvar orv-gui-log (or (getenv "ORV_LOG") (expand-file-name "orv-gui.log" temporary-file-directory)))
(defvar orv-gui-failures 0)

(setq debugger (lambda (&rest args)
                (write-region (format "UNHANDLED %S\n" (cdr args)) nil orv-gui-log t 'silent)
                (kill-emacs 2)))
(add-to-list 'load-path (expand-file-name "lisp" orv-gui-root))
(add-to-list 'load-path (expand-file-name "test" orv-gui-root))
(setq debug-on-error nil
      large-file-warning-threshold nil
      make-backup-files nil
      confirm-kill-processes nil)

(require 'office-reader)
(require 'office-reader-core)
(dolist (feature '(office-reader-hwp office-reader-pdf office-reader-word office-reader-grid
                   office-reader-deck office-reader-epub office-reader-verify-util bookmark saveplace))
  (require feature))

(defun orv-gui-log (fmt &rest args)
  (write-region (concat (apply #'format fmt args) "\n") nil orv-gui-log t 'silent))

(defvar orv-gui-main-buffer nil "The document the current steps work on.")

(defmacro orv-gui-step (name &rest body)
  "Run BODY in the document window; log NAME as OK or FAIL with the error."
  (declare (indent 1))
  `(condition-case err
       (progn
         (when (buffer-live-p orv-gui-main-buffer)
           (delete-other-windows)
           (switch-to-buffer orv-gui-main-buffer))
         ,@body (orv-gui-log "OK   %s" ,name))
     (error (setq orv-gui-failures (1+ orv-gui-failures))
            (orv-gui-log "FAIL %s: %S" ,name err))))

(defun orv-gui-keys (keys)
  (let ((buf (current-buffer)))
    (execute-kbd-macro (kbd keys))
    (set-buffer buf)
    (redisplay t)))

(defun orv-gui-copy (rel)
  (let ((dir (make-temp-file "orv-gui" t)))
    (copy-file (expand-file-name rel (expand-file-name "test/fixtures" orv-gui-root))
               (expand-file-name (file-name-nondirectory rel) dir))
    (expand-file-name (file-name-nondirectory rel) dir)))

(defun orv-gui-image ()
  "Image shown for the page or slide of the current buffer, or nil."
  (let* ((ov (window-parameter (selected-window) 'office-reader-overlay))
         (disp (or (and ov (overlay-get ov 'display)) (get-text-property (point-min) 'display))))
    (and (consp disp) (eq (car disp) 'image) disp)))

(defmacro orv-gui-visit (rel &rest body)
  `(let ((buf (find-file (orv-gui-copy ,rel))))
     (unwind-protect
         (with-current-buffer buf
           (setq orv-gui-main-buffer buf)
           (delete-other-windows)
           (switch-to-buffer buf)
           (redisplay t)
           (sit-for 0.3)
           ,@body)
       (when (buffer-live-p buf)
         (with-current-buffer buf (set-buffer-modified-p nil))
         (kill-buffer buf)))))

(defun orv-gui-paged (fmt rel type-text)
  "Smoke-check the paged FMT on fixture REL; TYPE-TEXT also types and saves."
  (orv-gui-visit rel
    (orv-gui-step (format "%s open: mode, image shown" fmt)
      (should (derived-mode-p 'office-reader-mode))
      (should (orv-gui-image))
      (orv-gui-log "     %s page image %S px, pages=%d" fmt
                   (image-size (orv-gui-image) t) office-reader--page-count))
    (orv-gui-step (format "%s next/last/first page" fmt)
      (office-reader-goto-page 2) (orv-gui-keys "n")
      (should (= 2 (office-reader-current-page)))
      (office-reader-goto-page 1))
    (orv-gui-step (format "%s zoom in/out" fmt)
      (let ((s (office-reader-current-scale)))
        (office-reader-set-scale (* s 1.25)) (redisplay t)
        (should (> (office-reader-current-scale) s))
        (office-reader-set-scale s)))
    (orv-gui-step (format "%s text view and back" fmt)
      (office-reader-set-view-mode 'text) (redisplay t)
      (should (> (buffer-size) 20))
      (office-reader-set-view-mode 'image) (redisplay t)
      (should (orv-gui-image)))
    (orv-gui-step (format "%s dark mode on/off" fmt)
      (office-reader-dark-mode 1) (redisplay t)
      (let ((img (orv-gui-image)))
        (should img)
        (orv-gui-log "     %s dark luminance %.3f" fmt
                     (orv-png-mean-luminance (plist-get (cdr img) :data))))
      (office-reader-dark-mode -1) (redisplay t))
    (orv-gui-step (format "%s outline" fmt) (office-reader-outline))
    (orv-gui-step (format "%s bookmark set/jump" fmt)
      (office-reader-goto-page 2)
      (bookmark-set (format "gui-%s" fmt))
      (office-reader-goto-page 1)
      (bookmark-jump (format "gui-%s" fmt))
      (should (= 1 (office-reader-current-page))))
    (when type-text
      (orv-gui-step (format "%s edit: type, undo, redo, save" fmt)
        (orv-gui-keys "C-x C-q")
        (should-not buffer-read-only)
        (orv-gui-keys "Z Q X")
        (should (string-match-p "ZQX" (office-reader-backend-text fmt office-reader--doc)))
        (orv-gui-keys "C-/")
        (should-not (string-match-p "ZQX" (office-reader-backend-text fmt office-reader--doc)))
        (orv-gui-keys "C-?")
        (orv-gui-keys "C-x C-s")
        (should-not (buffer-modified-p))))))

(defun orv-gui-run ()
  "Every step; failures are counted, not raised."
  (when-let* ((theme (or (getenv "ORV_THEME") "modus-vivendi")))
    (unless (string-empty-p theme) (load-theme (intern theme) t)))
  (orv-gui-log "== GUI %s graphic=%s colours=%s bg=%s theme=%S"
               emacs-version (display-graphic-p) (display-color-cells)
               (face-attribute 'default :background) custom-enabled-themes)
  (let ((dir (make-temp-file "orv-gui-state" t)))
    (setq bookmark-default-file (expand-file-name "bm" dir)
          save-place-file (expand-file-name "sp" dir)
          office-reader-epub-places-file (expand-file-name "ep.eld" dir))
    (save-place-mode 1)
    (office-reader-saveplace-mode 1))
  (dolist (fmt '(hwp pdf word grid deck epub))
    (orv-gui-step (format "module %s" fmt) (office-reader-require-module fmt)))
  (orv-gui-paged 'hwp "hwp/multipage3.hwpx" t)
  (orv-gui-paged 'pdf "pdf/multipage4.pdf" nil)
  (orv-gui-paged 'word "word/sample.docx" t)
  (orv-gui-visit "deck/sample.pptx"
    (orv-gui-step "deck open: slide image shown" (should (orv-gui-image)))
    (orv-gui-step "deck next/prev slide"
      (orv-gui-keys "n n p") (should (= 1 (office-reader-current-page))))
    (orv-gui-step "deck layout toggle"
      (orv-gui-keys "C-c C-l") (redisplay t) (orv-gui-keys "C-c C-l"))
    (orv-gui-step "deck bookmark set/jump"
      (office-reader-deck-goto 3) (bookmark-set "gui-deck") (office-reader-deck-goto 0)
      (bookmark-jump "gui-deck") (should (= 3 (office-reader-current-page))))
    (orv-gui-step "deck edit toggle" (orv-gui-keys "C-x C-q") (orv-gui-keys "C-x C-q")))
  (orv-gui-visit "grid/multisheet.xlsx"
    (orv-gui-step "grid open and move"
      (orv-gui-keys "C-n C-f") (should (equal "B2" (office-reader-grid-active-ref))))
    (orv-gui-step "grid edit, recalc, undo"
      (orv-gui-keys "C-x C-q") (orv-gui-keys "7 7 RET") (orv-gui-keys "C-/")
      (orv-gui-keys "C-x C-q"))
    (orv-gui-step "grid sheet switch"
      (orv-gui-keys "C-<next>") (should (= 1 office-reader-grid--sheet)))
    (orv-gui-step "grid bookmark" (bookmark-set "gui-grid")))
  (orv-gui-visit "epub/epub3-ko.epub"
    (orv-gui-step "epub open" (should (string-match-p "Probe Book" (buffer-string))))
    (orv-gui-step "epub chapters" (orv-gui-keys "] ] ["))
    (orv-gui-step "epub toc" (office-reader-epub-toc))
    (orv-gui-step "epub theme cycle"
      (orv-gui-keys "d d d") (should (eq 'light office-reader-epub--theme)))
    (orv-gui-step "epub bookmark set/jump"
      (office-reader-epub-goto 2) (bookmark-set "gui-epub") (office-reader-epub-goto 0)
      (bookmark-jump "gui-epub")
      (should (= 2 (plist-get (office-reader-epub--location) :spine)))))
  (orv-gui-log "---- *Messages* tail ----")
  (with-current-buffer "*Messages*"
    (orv-gui-log "%s" (buffer-substring (max (point-min) (- (point-max) 3000)) (point-max)))))

(defun orv-gui-main ()
  "Run the steps, report, and exit."
  (condition-case err
      (orv-gui-run)
    (error (orv-gui-log "FATAL %S" err) (setq orv-gui-failures (1+ orv-gui-failures))))
  (orv-gui-log "== failures: %d" orv-gui-failures)
  (kill-emacs (if (zerop orv-gui-failures) 0 1)))

;; Inline, not on a timer: a GUI Emacs started from a script does not run
;; timers until its event loop is up, which may never happen headless.
(orv-gui-main)

;;; office-reader-gui-smoke.el ends here
