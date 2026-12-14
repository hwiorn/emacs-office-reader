;;; office-reader-comic-test.el --- Comic book reader tests  -*- lexical-binding: t; -*-

;; Every test opens a fixture with `find-file' (test/fixtures/comic/sample.*,
;; the standard comic of rust/comic-dyn/tests/support in each container) and
;; presses keys through the buffer's keymap.  The comic has five pages in
;; natural order page1, page2, page3, page10, page11 (the third is flagged
;; DoublePage and is twice as wide), ComicInfo Title "Test Comic" and
;; Manga=YesAndRightToLeft.  Tests skip when the comic module is not built
;; unless OFFICE_READER_REQUIRE_MODULES lists `comic'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-verify-util)

(defconst orc--extensions '("cbz" "cbt" "cb7" "cbr" "cba"))
(defconst orc--writable '("cbz" "cbt" "cb7"))

(defun orc--copy (ext &optional dir name)
  "A copy of the sample comic with extension EXT in DIR (default a fresh one)."
  (let* ((dir (or dir (make-temp-file "orc" t)))
         (dest (expand-file-name (or name (concat "sample." ext)) dir)))
    (copy-file (expand-file-name (concat "comic/sample." ext) orv-fixtures) dest t)
    dest))

(defmacro orc--with (ext &rest body)
  "Visit a copy of the sample comic EXT and run BODY there; FILE names the copy."
  (declare (indent 1))
  `(progn
     (orv-require 'comic)
     (let ((file (orc--copy ,ext)))
       (orv-with-save-place
         (orv-visiting file ,@body)))))

(defmacro orc--deftest-each (name exts &rest body)
  "Define one test per extension of EXTS; NAME is a format string for the extension.
BODY runs with `ext' bound to it."
  (declare (indent 2))
  `(progn
     ,@(mapcar (lambda (ext)
                 `(ert-deftest ,(intern (format name ext)) ()
                    (let ((ext ,ext)) ,@body)))
               (eval exts t))))

(defmacro orc--capturing (&rest body)
  "Run BODY and return the messages it printed, oldest first."
  (declare (indent 0))
  `(let (seen)
     (cl-letf (((symbol-function 'message)
                (lambda (fmt &rest args) (when fmt (push (apply #'format fmt args) seen)) nil)))
       ,@body)
     (nreverse seen)))

(defun orc--pages ()
  "Pages (1-based) of the current view, left to right as drawn."
  (mapcar #'1+ (office-reader-comic--view-pages (office-reader-current-page))))

(defun orc--panel ()
  "The thumbnails buffer of the current comic buffer."
  (get-buffer (format "*Pages of %s*" (buffer-name))))

(defun orc--names (&optional doc)
  "Archive names of every page of DOC (default the buffer's comic)."
  (let ((doc (or doc office-reader--doc)))
    (cl-loop for i below (office-reader-comic-dyn-page-count doc)
             collect (office-reader-comic-dyn-page-name doc i))))

(defun orc--press (keys)
  "Press KEYS and stay in whichever buffer the commands leave current."
  (execute-kbd-macro (kbd keys)))

(defun orc--edit ()
  "Switch the buffer to edit mode with the keys a user presses."
  (orv-keys "C-x C-q")
  (should-not buffer-read-only))

;;;; Opening

(ert-deftest orc-extensions-open-in-comic-mode-whatever-their-case ()
  (dolist (name '("a.cbz" "a.CBT" "a.Cb7" "a.cbr" "a.CBA"))
    (should (eq 'office-reader-comic-mode (assoc-default name auto-mode-alist #'string-match-p)))))

(dolist (ext orc--extensions)
  (eval
   `(ert-deftest ,(intern (format "orc-opens-%s-in-natural-page-order-with-its-comicinfo" ext)) ()
      (orc--with ,ext
        (should (eq major-mode 'office-reader-comic-mode))
        (should buffer-read-only)
        (should (= 5 (office-reader-comic-page-count)))
        (should (equal '("page1.png" "page2.png" "page3.png" "page10.png" "page11.png") (orc--names)))
        (should (equal "Test Comic" (office-reader-comic--field "Title")))
        (should (office-reader-comic-rtl-p))
        (should (eq 'png (car (office-reader-backend-render-page 'comic office-reader--doc 0 1.0 0 nil))))
        (let ((overlay (cl-find-if (lambda (o) (overlay-get o 'office-reader)) (overlays-in (point-min) (point-max)))))
          (should (eq 'image (car (overlay-get overlay 'display)))))))
   t))

(ert-deftest orc-every-command-map-row-runs-a-real-command ()
  (orv-require 'comic)
  (let ((rows (cl-remove-if (lambda (row) (plist-get row :hidden))
                            (office-reader-command-map-rows 'comic))))
    (should (> (length rows) 60))
    (dolist (row rows)
      (should (commandp (office-reader-commands-ui-command 'comic (plist-get row :id)))))))

(ert-deftest orc-the-registry-knows-the-comic-format ()
  (should (assq 'comic office-reader-formats))
  (should (memq 'comic office-reader-command-map-formats)))

;;;; Paging, keys and Evil

(ert-deftest orc-paging-keys-turn-pages-and-jump ()
  (orc--with "cbz"
    (orv-keys "n") (should (= 1 (office-reader-current-page)))
    (orv-keys "<next>") (should (= 2 (office-reader-current-page)))
    (orv-keys "p") (should (= 1 (office-reader-current-page)))
    (orv-keys "<prior>") (should (= 0 (office-reader-current-page)))
    (orv-keys ">") (should (= 4 (office-reader-current-page)))
    (orv-keys "<") (should (= 0 (office-reader-current-page)))
    (orv-keys "<end>") (should (= 4 (office-reader-current-page)))
    (orv-keys "<home>") (should (= 0 (office-reader-current-page)))
    (cl-letf (((symbol-function 'read-number) (lambda (&rest _) 4)))
      (orv-keys "G"))
    (should (= 3 (office-reader-current-page)))
    (should (= 4 (office-reader-comic-current-page-number)))
    (should-error (office-reader-comic-goto-page 9) :type 'user-error)))

(ert-deftest orc-left-and-right-follow-the-reading-direction ()
  (orc--with "cbz"
    (should (office-reader-comic-rtl-p))
    (orv-keys "<left>") (should (= 1 (office-reader-current-page)))
    (orv-keys "<right>") (should (= 0 (office-reader-current-page)))
    (orv-keys "j")
    (should-not (office-reader-comic-rtl-p))
    (orv-keys "<right>") (should (= 1 (office-reader-current-page)))
    (orv-keys "<left>") (should (= 0 (office-reader-current-page)))))

(ert-deftest orc-evil-motion-keys-are-registered-for-the-view-keymap ()
  ;; The rows name the mode's own commands only once the mode's library is loaded.
  (require 'office-reader-comic)
  (let ((evil (plist-get (office-reader-commands-build 'comic) :evil)))
    (dolist (want '((motion "J" office-reader-comic-next-page)
                    (motion "K" office-reader-comic-previous-page)
                    (motion "g g" office-reader-comic-first-page)
                    (motion "G" office-reader-comic-last-page)
                    (motion "z d" office-reader-comic-double-page)
                    (motion "z m" office-reader-comic-manga)
                    (motion "z v" office-reader-comic-scroll-mode)
                    (motion "] c" office-reader-comic-next-comic)
                    (motion "j" office-reader-comic-scroll-line-down)))
      (should (cl-find-if (lambda (e) (and (eq (car e) (nth 0 want)) (equal (nth 1 e) (nth 1 want))
                                           (eq (nth 2 e) (nth 2 want))))
                          evil)))))

(ert-deftest orc-yacreader-keys-are-bound-on-the-default-layer ()
  (orc--with "cbz"
    (let ((view (plist-get (office-reader-commands-build 'comic) :view)))
      (dolist (want '(("d" . office-reader-comic-double-page) ("j" . office-reader-comic-manga)
                      ("a" . office-reader-comic-fit-cycle) ("w" . office-reader-comic-fit-width)
                      ("l" . office-reader-comic-rotate-left) ("r" . office-reader-comic-rotate-right)
                      ("f" . office-reader-comic-fullscreen) ("h" . office-reader-comic-toggle-toolbar)
                      ("s" . office-reader-comic-thumbnails) ("z" . office-reader-comic-magnifier)
                      ("]" . office-reader-comic-magnifier-size-up) ("[" . office-reader-comic-magnifier-size-down)
                      ("*" . office-reader-comic-magnifier-zoom-in) ("_" . office-reader-comic-magnifier-zoom-out)
                      ("/" . office-reader-comic-magnifier-reset) ("M" . office-reader-comic-bookmark-list)
                      ("C-m" . office-reader-comic-bookmark-set) ("b" . office-reader-comic-auto-scroll-backward)
                      ("C-SPC" . office-reader-comic-auto-scroll) ("i" . office-reader-document-info)
                      ("C-S-<right>" . office-reader-comic-spread-offset-increase)
                      ("C-S-<left>" . office-reader-comic-spread-offset-decrease)
                      ("C-<right>" . office-reader-comic-next-comic) ("C-<left>" . office-reader-comic-previous-comic)
                      ("+" . office-reader-comic-zoom-in) ("-" . office-reader-comic-zoom-out)
                      ("0" . office-reader-comic-zoom-reset) ("g" . office-reader-comic-goto-page)
                      ("q" . office-reader-comic-quit-window) ("v" . office-reader-comic-scroll-mode)))
        (should (eq (cdr want) (keymap-lookup view (car want))))))))

;;;; Spreads and manga

(ert-deftest orc-double-page-pairs-pages-and-leaves-the-cover-and-wide-pages-alone ()
  (orc--with "cbz"
    (should (equal [(0) (1) (2) (3) (4)] office-reader-comic--views))
    (orv-keys "d")
    (should (eq 'double office-reader-comic--layout))
    ;; Page 3 is flagged DoublePage: it stands alone, so page 2 does too.
    (should (equal [(0) (1) (2) (3 4)] office-reader-comic--views))
    (should (= 4 office-reader--page-count))
    (orv-keys "d")
    (should (equal [(0) (1) (2) (3) (4)] office-reader-comic--views))))

(ert-deftest orc-spread-offset-moves-the-pairing-by-one-page ()
  (orc--with "cbz"
    (orv-keys "d")
    (orv-keys "C-S-<right>")
    (should (= 1 office-reader-comic--offset))
    (should (equal [(0 1) (2) (3 4)] office-reader-comic--views))
    (orv-keys "C-S-<left>")
    (should (= 0 office-reader-comic--offset))
    (should (equal [(0) (1) (2) (3 4)] office-reader-comic--views))
    (orv-keys "d")
    (should-error (orv-keys "C-S-<right>") :type 'user-error)))

(ert-deftest orc-manga-draws-a-spread-right-to-left ()
  (orc--with "cbz"
    (orv-keys "d")
    (orv-keys ">")
    (should (equal '(5 4) (orc--pages)))
    (let ((doc office-reader--doc))
      (should (equal (office-reader-comic-dyn-render doc '(4 3) 1.0 0 nil)
                     (cdr (office-reader-backend-render-page 'comic doc (office-reader-current-page) 1.0 0 nil))))
      (orv-keys "j")
      (should (equal (office-reader-comic-dyn-render doc '(3 4) 1.0 0 nil)
                     (cdr (office-reader-backend-render-page 'comic doc (office-reader-current-page) 1.0 0 nil))))
      (should-not (equal (office-reader-comic-dyn-render doc '(4 3) 1.0 0 nil)
                         (office-reader-comic-dyn-render doc '(3 4) 1.0 0 nil))))))

(ert-deftest orc-a-spread-keeps-the-page-being-read ()
  (orc--with "cbz"
    (orv-keys "<end>")
    (orv-keys "d")
    (should (= 4 (office-reader-comic-current-page-number)))
    (should (equal '(5 4) (orc--pages)))
    (orv-keys "d")
    (should (= 3 (office-reader-current-page)))
    (should (= 4 (office-reader-comic-current-page-number)))))

;;;; Fit, zoom, rotation, dark pages

(ert-deftest orc-fit-cycles-width-height-page-original ()
  (orc--with "cbz"
    (should (eq 'fit-width office-reader-comic--fit))
    (let (seen)
      (dotimes (_ 4)
        (orv-keys "a")
        (push (cons office-reader-comic--fit (office-reader-current-scale)) seen))
      (setq seen (nreverse seen))
      (should (equal '(fit-height fit-page 1.0 fit-width) (mapcar #'car seen)))
      (should (= 1.0 (cdr (nth 2 seen))))
      (should (= (cdr (nth 0 seen)) (office-reader--compute-fit-scale 'fit-height)))
      (should (= (cdr (nth 3 seen)) (office-reader--compute-fit-scale 'fit-width))))))

(ert-deftest orc-the-fit-follows-the-page-and-a-zoom-key-releases-it ()
  (orc--with "cbz"
    (orv-keys "d")
    (orv-keys "<end>")
    (should (= (office-reader--compute-fit-scale 'fit-width) (office-reader-current-scale)))
    (let ((before (office-reader-current-scale)))
      (orv-keys "+")
      (should (> (office-reader-current-scale) before))
      (should-not office-reader-comic--fit)
      (orv-keys "-") (orv-keys "-")
      (should (< (office-reader-current-scale) before))
      (orv-keys "0")
      (should (= 1.0 (office-reader-current-scale)))
      (orv-keys "w")
      (should (= (office-reader--compute-fit-scale 'fit-width) (office-reader-current-scale))))))

(ert-deftest orc-ctrl-wheel-zooms-ten-percent-a-step ()
  (orc--with "cbz"
    (orv-keys "0")
    (should (= 1.0 (office-reader-current-scale)))
    (office-reader-comic-wheel-zoom-in)
    (should (< (abs (- 1.1 (office-reader-current-scale))) 0.001))
    (office-reader-comic-wheel-zoom-out)
    (should (< (abs (- 1.0 (office-reader-current-scale))) 0.001))
    (should (eq 'office-reader-comic-wheel-zoom-in (keymap-lookup office-reader-comic-mode-map "C-<wheel-up>")))))

(ert-deftest orc-rotate-keys-turn-the-view ()
  (orc--with "cbz"
    (orv-keys "r") (should (= 90 (office-reader-current-rotation)))
    (orv-keys "l") (orv-keys "l") (should (= 270 (office-reader-current-rotation)))
    (let ((size (office-reader-backend-page-size 'comic office-reader--doc 0)))
      (should (equal '(40 . 60) size)))))

(ert-deftest orc-dark-pages-render-inverted ()
  (orc--with "cbz"
    (let ((normal (cdr (office-reader--render-data 0 1.0 0 nil 1.0))))
      (orv-keys "I")
      (should office-reader--dark-p)
      (let ((inverted (cdr (office-reader--render-data 0 1.0 0 office-reader--dark-p 1.0))))
        (should-not (equal normal inverted))
        (should (> (orv-png-mean-luminance normal) 0.0))
        (should-not (= (orv-png-mean-luminance normal) (orv-png-mean-luminance inverted))))
      (orv-keys "I")
      (should-not office-reader--dark-p))))

(ert-deftest orc-brightness-contrast-gamma-change-the-pixels-and-reset ()
  (orc--with "cbz"
    (let ((plain (cdr (office-reader--render-data 1 1.0 0 nil 1.0))))
      (office-reader-comic--apply-adjust '(0.4 1.0 1.0))
      (let ((bright (cdr (office-reader--render-data 1 1.0 0 nil 1.0))))
        (should (> (orv-png-mean-luminance bright) (orv-png-mean-luminance plain))))
      (orv-keys "E")
      (should (equal plain (cdr (office-reader--render-data 1 1.0 0 nil 1.0))))
      (should (equal '(0.0 1.0 1.0) office-reader-comic--adjust)))))

(ert-deftest orc-the-adjust-form-previews-and-commits ()
  (orc--with "cbz"
    (orv-keys "e")
    (let ((form (get-buffer "*Office Reader: Adjust image*")))
      (should form)
      (office-reader-dialog-set form "Brightness" "0.25")
      (office-reader-dialog-set form "Gamma" "1.5")
      (office-reader-dialog-ok form))
    (should (equal '(0.25 1.0 1.5) office-reader-comic--adjust))
    (orv-keys "e")
    (office-reader-dialog-cancel (get-buffer "*Office Reader: Adjust image*"))
    (should (equal '(0.25 1.0 1.5) office-reader-comic--adjust))))

;;;; Continuous (webtoon) scroll

(ert-deftest orc-webtoon-builds-one-line-per-page-and-follows-the-scroll-offset ()
  (orc--with "cbz"
    (orv-keys "v")
    (should (eq 'scroll office-reader-comic--layout))
    (should (= 5 (office-reader-page-count)))
    (should (= 6 (length office-reader-comic--page-tops)))
    (should (= 5 (cl-count ?\n (buffer-string))))
    (let ((tops office-reader-comic--page-tops))
      (should (= 0 (aref tops 0)))
      (should (cl-every (lambda (i) (> (aref tops (1+ i)) (aref tops i))) (number-sequence 0 4))))
    (should (eq 'image (car (get-text-property (office-reader-comic--page-position 0) 'display))))
    (orv-keys "<down>")
    (should (> office-reader-comic--scroll-y 0))
    (orv-keys "<up>")
    (should (= 0 office-reader-comic--scroll-y))
    (orv-keys "n")
    (should (= 1 (office-reader-current-page)))
    (should (= (aref office-reader-comic--page-tops 1) office-reader-comic--scroll-y))
    (orv-keys ">")
    (should (= 4 (office-reader-current-page)))
    (should (= (aref office-reader-comic--page-tops 4) (min office-reader-comic--scroll-y
                                                           (aref office-reader-comic--page-tops 4))))
    (orv-keys "v")
    (should (eq 'single office-reader-comic--layout))
    (should (= 4 (office-reader-current-page)))))

(ert-deftest orc-webtoon-scrolling-past-a-page-moves-to-the-next ()
  (orc--with "cbz"
    (orv-keys "v")
    (let ((tops office-reader-comic--page-tops))
      (office-reader-comic--scroll-pixels (+ 5 (aref tops 1)))
      (should (= 1 (office-reader-current-page)))
      (office-reader-comic--scroll-pixels (- (aref tops 1)))
      (should (= 0 (office-reader-current-page)))
      (office-reader-comic--scroll-pixels 100000)
      (should (= 4 (office-reader-current-page)))
      (should (<= office-reader-comic--scroll-y (aref tops 5))))))

(ert-deftest orc-webtoon-shows-images-near-the-window-and-placeholders-far-away ()
  (orc--with "cbz"
    (orv-keys "v")
    (cl-letf (((symbol-function 'window-body-height) (lambda (&rest _) 100)))
      (office-reader-comic--scroll-to-y (selected-window) 0)
      (let ((tops office-reader-comic--page-tops))
        (office-reader-comic--scroll-to-y (selected-window) (aref tops 4)))
      (should (eq 'space (car (get-text-property (office-reader-comic--page-position 0) 'display))))
      (should (eq 'image (car (get-text-property (office-reader-comic--page-position 4) 'display)))))))

(ert-deftest orc-webtoon-keeps-one-scale-for-every-page-and-redraws-after-an-adjustment ()
  (orc--with "cbz"
    (orv-keys "v")
    (let ((scale (office-reader-current-scale))
          (tops (copy-sequence office-reader-comic--page-tops))
          (before (plist-get (cdr (get-text-property (office-reader-comic--page-position 0) 'display)) :data)))
      (office-reader-goto-page 3)
      (should (= scale (office-reader-current-scale)))
      (should (equal tops office-reader-comic--page-tops))
      (office-reader-goto-page 1)
      (office-reader-comic--apply-adjust '(0.4 1.0 1.0))
      (should-not (equal before (plist-get (cdr (get-text-property (office-reader-comic--page-position 0) 'display))
                                           :data))))))

(ert-deftest orc-webtoon-zoom-rebuilds-the-strip ()
  (orc--with "cbz"
    (orv-keys "v")
    (let ((height (aref office-reader-comic--page-tops 5)))
      (orv-keys "+")
      (should (> (aref office-reader-comic--page-tops 5) height)))))

;;;; Wheel, edges and neighbours

(ert-deftest orc-second-wheel-tick-at-the-page-edge-turns-the-page ()
  (orc--with "cbz"
    (cl-letf (((symbol-function 'set-window-vscroll) (lambda (_w v &rest _) (ignore v) 0)))
      (orv-keys "<wheel-down>")
      (should (= 0 (office-reader-current-page)))
      (orv-keys "<wheel-down>")
      (should (= 1 (office-reader-current-page)))
      (orv-keys "<wheel-up>")
      (should (= 1 (office-reader-current-page)))
      (orv-keys "<wheel-up>")
      (should (= 0 (office-reader-current-page))))))

(defun orc--folder (&rest names)
  "A folder holding copies of the sample comic named NAMES; return it."
  (let ((dir (make-temp-file "orc-folder" t)))
    (dolist (name names)
      (when (string-match-p office-reader-comic-file-regexp (downcase name))
        (orc--copy (downcase (file-name-extension name)) dir name))
      (unless (string-match-p office-reader-comic-file-regexp (downcase name))
        (with-temp-file (expand-file-name name dir) (insert "x"))))
    dir))

(ert-deftest orc-folder-neighbours-use-natural-order ()
  (orv-require 'comic)
  (let ((folder (orc--folder "vol-1.cbz" "vol-10.cbz" "vol-2.CBR" "notes.txt")))
    (should (equal '("vol-1.cbz" "vol-2.CBR" "vol-10.cbz")
                   (mapcar #'file-name-nondirectory
                           (office-reader-comic--folder-comics (expand-file-name "vol-2.CBR" folder)))))))

(ert-deftest orc-cover-then-last-page-messages-then-the-neighbouring-comic-opens ()
  (orv-require 'comic)
  (let ((folder (orc--folder "vol-1.cbz" "vol-2.cbz" "vol-10.cbz")))
    (orv-with-save-place
      (orv-visiting (expand-file-name "vol-2.cbz" folder)
        (let ((messages (orc--capturing (orc--press "p"))))
          (should (cl-some (lambda (m) (string-match-p "Cover!" m)) messages)))
        (should (equal "vol-2.cbz" (file-name-nondirectory buffer-file-name)))
        (orc--press "p")
        (should (equal "vol-1.cbz" (file-name-nondirectory buffer-file-name)))
        (should-error (orc--press "C-<left>") :type 'user-error)
        (orc--press "C-<right>")
        (should (equal "vol-2.cbz" (file-name-nondirectory buffer-file-name)))
        (orc--press ">")
        (let ((messages (orc--capturing (orc--press "n"))))
          (should (cl-some (lambda (m) (string-match-p "Last page!" m)) messages)))
        (should (equal "vol-2.cbz" (file-name-nondirectory buffer-file-name)))
        (orc--press "n")
        (should (equal "vol-10.cbz" (file-name-nondirectory buffer-file-name)))
        (should-not (get-buffer "vol-2.cbz"))
        (should (eq 'office-reader-comic-mode major-mode))
        (should-error (orc--press "C-<right>") :type 'user-error)
        (kill-buffer (current-buffer))))))

(ert-deftest orc-open-comic-picks-from-the-folder ()
  (orv-require 'comic)
  (let ((folder (orc--folder "a.cbz" "b.cbt" "c.cb7")))
    (orv-with-save-place
      (orv-visiting (expand-file-name "a.cbz" folder)
        (cl-letf (((symbol-function 'completing-read) (lambda (_p choices &rest _) (nth 2 choices))))
          (orc--press "o"))
        (should (equal "c.cb7" (file-name-nondirectory buffer-file-name)))
        (kill-buffer (current-buffer))))))

;;;; Auto-scroll, magnifier, thumbnails, window

(ert-deftest orc-auto-scroll-toggles-and-moves-the-webtoon ()
  (orc--with "cbz"
    (orv-keys "v")
    (orv-keys "C-SPC")
    (should (timerp (cdr office-reader-comic--auto-scroll)))
    (should (= 1 (car office-reader-comic--auto-scroll)))
    (let ((before office-reader-comic--scroll-y))
      (office-reader-comic--auto-scroll-tick (current-buffer))
      (should (= (+ before office-reader-comic-auto-scroll-pixels) office-reader-comic--scroll-y)))
    (orv-keys "C-SPC")
    (should-not office-reader-comic--auto-scroll)
    (orv-keys "b")
    (should (= -1 (car office-reader-comic--auto-scroll)))
    (orv-keys "b")
    (should-not office-reader-comic--auto-scroll)))

(ert-deftest orc-auto-scroll-turns-pages-in-a-single-page-layout-and-stops-at-the-end ()
  (orc--with "cbz"
    (orv-keys "C-SPC")
    (cl-letf (((symbol-function 'set-window-vscroll) (lambda (&rest _) 0)))
      (office-reader-comic--auto-scroll-tick (current-buffer))
      (should (= 1 (office-reader-current-page)))
      (orv-keys ">")
      (office-reader-comic--auto-scroll-tick (current-buffer))
      (should-not office-reader-comic--auto-scroll))))

(ert-deftest orc-magnifier-keys-set-the-lens-and-draw-it-over-the-page ()
  (orc--with "cbz"
    (orv-keys "z")
    (should (plist-get office-reader-comic--magnifier :on))
    (should track-mouse)
    (orv-keys "]")
    (should (= 250 (office-reader-comic--magnifier-get :size)))
    (orv-keys "[") (orv-keys "[")
    (should (< (office-reader-comic--magnifier-get :size) 200))
    (orv-keys "*")
    (should (= 2.5 (office-reader-comic--magnifier-get :zoom)))
    (orv-keys "_") (orv-keys "_")
    (should (< (office-reader-comic--magnifier-get :zoom) 2.0))
    (orv-keys "/")
    (should (= 200 (office-reader-comic--magnifier-get :size)))
    (should (= 2.0 (office-reader-comic--magnifier-get :zoom)))
    (office-reader-comic--magnify-at 30 40)
    (let* ((overlay (cl-find-if (lambda (o) (overlay-get o 'office-reader)) (overlays-in (point-min) (point-max))))
           (display (overlay-get overlay 'display)))
      (should (eq 'svg (plist-get (cdr display) :type)))
      (should (string-match-p "<clipPath id=\"lens\"" (plist-get (cdr display) :data)))
      (should (= 3 (length (split-string (plist-get (cdr display) :data) "<image")))))
    (orv-keys "z")
    (should-not (plist-get office-reader-comic--magnifier :on))
    (should-not track-mouse)))

(ert-deftest orc-the-magnifier-follows-the-page-after-a-turn ()
  (orc--with "cbz"
    (orv-keys "z")
    (office-reader-comic--magnify-at 10 10)
    (orv-keys "n")
    (let ((overlay (cl-find-if (lambda (o) (overlay-get o 'office-reader)) (overlays-in (point-min) (point-max)))))
      (should (eq 'svg (plist-get (cdr (overlay-get overlay 'display)) :type))))
    (orv-keys "v")
    (should-not (plist-get office-reader-comic--magnifier :on))
    (should-not track-mouse)
    (should-error (orv-keys "z") :type 'user-error)))

(ert-deftest orc-thumbnails-list-every-page-and-click-jumps ()
  (orc--with "cbz"
    (let ((source (current-buffer)))
      (orv-keys "s")
      (let ((panel (orc--panel)))
        (set-buffer panel)
        (should (eq 'office-reader-comic-thumbnails-mode major-mode))
        (should (equal '(0 1 2 3 4)
                       (let (pages)
                         (goto-char (point-min))
                         (while (< (point) (point-max))
                           (when-let* ((p (get-text-property (point) 'office-reader-page)))
                             (unless (memq p pages) (push p pages)))
                           (forward-char 1))
                         (sort pages #'<))))
        (goto-char (point-min))
        (office-reader-comic-thumbnails-next)
        (office-reader-comic-thumbnails-next)
        (should (= 2 (office-reader-comic-thumbnails--page-at)))
        (office-reader-comic-thumbnails-visit)
        (with-current-buffer source
          (should (= 2 (office-reader-current-page))))
        (kill-buffer panel)))))

(ert-deftest orc-full-screen-and-the-tool-strip-toggle ()
  (orc--with "cbz"
    ;; A batch frame ignores `fullscreen'; the frame parameter is stood in for by a cell.
    (let ((state nil))
      (cl-letf (((symbol-function 'frame-parameter)
                 (lambda (_frame parameter) (and (eq parameter 'fullscreen) state)))
                ((symbol-function 'set-frame-parameter)
                 (lambda (_frame parameter value) (when (eq parameter 'fullscreen) (setq state value)))))
        (orv-keys "f")
        (should (eq 'fullboth state))
        (orv-keys "<f11>")
        (should-not state)))
    (should office-reader-tool-strip)
    (orv-keys "h")
    (should-not office-reader-tool-strip)
    (orv-keys "h")
    (should office-reader-tool-strip)))

(ert-deftest orc-info-shows-comicinfo-fields ()
  (orc--with "cbz"
    (orv-keys "i")
    (with-current-buffer "*Office Document Info*"
      (should (string-match-p "Title: +Test Comic" (buffer-string)))
      (should (string-match-p "Series: +Series" (buffer-string)))
      (should (string-match-p "Pages: +5" (buffer-string)))
      (should (string-match-p "right to left" (buffer-string))))))

;;;; Bookmarks and remembered position

(ert-deftest orc-ctrl-m-bookmarks-the-page-and-M-lists-this-comics-bookmarks ()
  (orv-require 'comic)
  (let* ((file (orc--copy "cbz")) (bookmark-default-file (expand-file-name "bookmarks" (make-temp-file "orc-bm" t))) (bookmark-alist nil)
         (bookmark-save-flag nil))
    (orv-with-save-place
      (orv-visiting file
        (orv-keys "n") (orv-keys "n") (orv-keys "C-m")
        (should (= 1 (length (office-reader-comic--own-bookmarks))))
        (should (string-match-p "p\\.3\\'" (car (car (office-reader-comic--own-bookmarks)))))
        (orv-keys "<home>")
        (cl-letf (((symbol-function 'completing-read) (lambda (_p choices &rest _) (car choices))))
          (orv-keys "M"))
        (should (= 2 (office-reader-current-page)))))))

(ert-deftest orc-position-layout-and-adjustment-come-back-after-reopening ()
  (orv-require 'comic)
  (let ((file (orc--copy "cbz")) before)
    (orv-with-save-place
      (orv-visiting file
        (orv-keys "d") (orv-keys ">") (orv-keys "j") (orv-keys "a")
        (office-reader-comic--apply-adjust '(0.1 1.2 1.0))
        (setq before (list (office-reader-comic-current-page-number) office-reader-comic--layout
                           (office-reader-comic-rtl-p) office-reader-comic--fit office-reader-comic--adjust)))
      (orv-emacs-restart 'raw)
      (orv-visiting file
        (should (equal before (list (office-reader-comic-current-page-number) office-reader-comic--layout
                                    (office-reader-comic-rtl-p) office-reader-comic--fit
                                    office-reader-comic--adjust)))))))

(ert-deftest orc-an-emacs-bookmark-restores-the-page-and-layout ()
  (orv-require 'comic)
  (let* ((file (orc--copy "cbt")) (bookmark-default-file (expand-file-name "bookmarks" (make-temp-file "orc-bm" t))) (bookmark-alist nil)
         (bookmark-save-flag nil) record)
    (orv-with-save-place
      (orv-visiting file
        (orv-keys "d") (orv-keys ">")
        (setq record (office-reader-bookmark-make-record))
        (should (= 4 (plist-get (alist-get 'position record) :comic-page)))))
    (orv-with-save-place
      (orv-visiting file
        (should (= 0 (office-reader-current-page)))
        (office-reader--restore-record record)
        (should (eq 'double office-reader-comic--layout))
        (should (= 4 (office-reader-comic-current-page-number)))))))

;;;; Editing

(orc--deftest-each "orc-edit-reorder-delete-cover-undo-save-and-reopen-%s" orc--writable
      (orc--with ext
        (orc--edit)
        (orv-keys "M-<down>")
        (should (equal '("page2.png" "page1.png" "page3.png" "page10.png" "page11.png") (orc--names)))
        (should (= 1 (office-reader-current-page)))
        (should (buffer-modified-p))
        (orv-keys "M-<up>")
        (should (equal "page1.png" (car (orc--names))))
        (orv-keys "C-/") (orv-keys "C-/")
        (should (equal '("page1.png" "page2.png" "page3.png" "page10.png" "page11.png") (orc--names)))
        (should-not (buffer-modified-p))
        (orv-keys "C-?")
        (should (equal "page2.png" (car (orc--names))))
        (office-reader-comic-goto-page 3)
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
          (orv-keys "C-c C-d"))
        (should (equal '("page2.png" "page1.png" "page10.png" "page11.png") (orc--names)))
        (orv-keys "C-c C-f")
        (should (= 2 (office-reader-comic--info-get :cover)))
        (orv-keys "C-x C-s")
        (should-not (buffer-modified-p))
        (let ((names (orc--names)))
          (kill-buffer)
          (orv-visiting file
            (should (equal names (orc--names)))
            (should (= 4 (office-reader-comic-page-count)))
            (should (= 2 (office-reader-comic--info-get :cover)))))))

(orc--deftest-each "orc-edit-insert-replace-and-pixels-%s" orc--writable
      (orc--with ext
        (orc--edit)
        (let ((extra (expand-file-name "extra.png" (make-temp-file "orc-img" t)))
              (wide (office-reader-comic-dyn-page-data office-reader--doc 2)))
          (let ((coding-system-for-write 'no-conversion))
            (with-temp-file extra
              (set-buffer-multibyte nil)
              (insert wide)))
          (cl-letf (((symbol-function 'read-file-name)
                     (let ((answers (list extra "")))
                       (lambda (&rest _) (pop answers)))))
            (orv-keys "C-c C-i"))
          (should (= 6 (office-reader-comic-page-count)))
          (should (= 1 (office-reader-current-page)))
          (should (equal "extra.png" (nth 1 (orc--names))))
          (should (equal '(80 . 60) (office-reader-comic-dyn-page-size office-reader--doc 1)))
          (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) extra)))
            (orv-keys "<home>")
            (orv-keys "C-c C-r"))
          (should (equal '(80 . 60) (office-reader-comic-dyn-page-size office-reader--doc 0))))
        (orv-keys "C-c C-t r")
        (should (equal '(60 . 80) (office-reader-comic-dyn-page-size office-reader--doc 0)))
        (orv-keys "C-c C-t l")
        (should (equal '(80 . 60) (office-reader-comic-dyn-page-size office-reader--doc 0)))
        (cl-letf (((symbol-function 'read-number)
                   (let ((answers (list 10 5 30 20)))
                     (lambda (&rest _) (pop answers)))))
          (orv-keys "C-c C-t c"))
        (should (equal '(30 . 20) (office-reader-comic-dyn-page-size office-reader--doc 0)))
        (orv-keys "C-c C-t d")
        (should (equal '(30 . 20) (office-reader-comic-dyn-page-size office-reader--doc 0)))
        (orv-keys "C-x C-s")
        (kill-buffer)
        (orv-visiting file
          (should (= 6 (office-reader-comic-page-count)))
          (should (equal '(30 . 20) (office-reader-comic-dyn-page-size office-reader--doc 0))))))

(orc--deftest-each "orc-edit-comicinfo-metadata-and-flags-%s" orc--writable
      (orc--with ext
        (orc--edit)
        (orv-keys "C-c C-e")
        (let ((form (get-buffer "*Office Reader: Comic metadata*")))
          (should form)
          (office-reader-dialog-set form "Title" "Renamed")
          (office-reader-dialog-set form "Writer" "")
          (office-reader-dialog-set form "Publisher" "Press")
          (office-reader-dialog-ok form))
        (should (equal "Renamed" (office-reader-comic--field "Title")))
        (should-not (office-reader-comic--field "Writer"))
        (should (equal "Press" (office-reader-comic--field "Publisher")))
        (should (equal "Series" (office-reader-comic--field "Series")))
        (orv-keys "C-c C-j")
        (should-not (office-reader-comic--info-get :manga))
        (should-not (office-reader-comic-rtl-p))
        (orv-keys "C-c C-w")
        (should (plist-get (nth 0 (office-reader-comic--info-get :pages)) :double))
        (orv-keys "C-/") (orv-keys "C-/") (orv-keys "C-/")
        (should (equal "Test Comic" (office-reader-comic--field "Title")))
        (should (equal "Writer" (office-reader-comic--field "Writer")))
        (should (office-reader-comic-rtl-p))
        (orv-keys "C-?") (orv-keys "C-?") (orv-keys "C-?")
        (orv-keys "C-x C-s")
        (kill-buffer)
        (orv-visiting file
          (should (equal "Renamed" (office-reader-comic--field "Title")))
          (should (equal "Press" (office-reader-comic--field "Publisher")))
          (should-not (office-reader-comic-rtl-p)))))

(ert-deftest orc-unchanged-metadata-is-not-an-edit ()
  (orc--with "cbz"
    (orc--edit)
    (office-reader-comic-set-metadata (office-reader-comic--metadata-defaults))
    (should-not (buffer-modified-p))
    (should-not (office-reader-comic--undo-labels))))

(ert-deftest orc-undo-history-lists-the-edits ()
  (orc--with "cbz"
    (orc--edit)
    (orv-keys "M-<down>")
    (orv-keys "C-c C-f")
    (let (offered)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_p choices &rest _) (setq offered (mapcar #'car choices)) (car (car (last choices))))))
        (orv-keys "C-c C-/"))
      (should (cl-some (lambda (c) (string-match-p "Set cover" c)) offered))
      (should (cl-some (lambda (c) (string-match-p "Move page" c)) offered)))
    (should (equal "page1.png" (car (orc--names))))
    (should-not (buffer-modified-p))))

(ert-deftest orc-edits-leave-the-spread-layout-consistent ()
  (orc--with "cbz"
    (orc--edit)
    (orv-keys "d")
    (orv-keys ">")
    (should (equal '(5 4) (orc--pages)))
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
      (orv-keys "C-c C-d"))
    (should (= 4 (office-reader-comic-page-count)))
    (should (equal '(4) (orc--pages)))
    (orv-keys "C-/")
    (should (= 5 (office-reader-comic-page-count)))
    (should (equal [(0) (1) (2) (3 4)] office-reader-comic--views))))

(ert-deftest orc-a-failed-edit-is-a-user-error-and-leaves-the-comic-alone ()
  (orc--with "cbz"
    (orc--edit)
    (should-error (office-reader-comic-crop-page 0 0 900 900) :type 'user-error)
    (should (equal "page1.png" (car (orc--names))))
    (should-not (buffer-modified-p))
    (should-error (office-reader-comic-move-page-up) :type 'user-error)))

(ert-deftest orc-the-thumbnail-panel-reorders-pages ()
  (orc--with "cbz"
    (orc--edit)
    (orv-keys "s")
    (let ((panel (orc--panel)))
      (set-buffer panel)
      (goto-char (point-min))
      (office-reader-comic-thumbnails-next)
      (office-reader-comic-thumbnails-move-down)
      (should (equal '("page1.png" "page3.png" "page2.png" "page10.png" "page11.png")
                     (with-current-buffer office-reader-comic-thumbnails--source (orc--names))))
      (should (= 2 (office-reader-comic-thumbnails--page-at)))
      (office-reader-comic-thumbnails--move 4 0)
      (should (equal "page11.png" (with-current-buffer office-reader-comic-thumbnails--source
                                     (car (orc--names)))))
      (kill-buffer panel))))

(ert-deftest orc-thumbnails-refuse-to-reorder-a-read-only-comic ()
  (orc--with "cbz"
    (orv-keys "s")
    (let ((panel (orc--panel)))
      (set-buffer panel)
      (should-error (office-reader-comic-thumbnails--move 0 2) :type 'user-error)
      (kill-buffer panel))))

;;;; Read-only archives and Save As

(orc--deftest-each "orc-%s-refuses-an-in-place-save-and-saves-as-cbz-and-cb7" '("cbr" "cba")
      (orc--with ext
        (let ((before (with-temp-buffer (set-buffer-multibyte nil)
                                        (insert-file-contents-literally file) (buffer-string))))
          (orc--edit)
          (orv-keys "M-<down>")
          (should (buffer-modified-p))
          (let ((err (should-error (orv-keys "C-x C-s") :type 'user-error)))
            (should (string-match-p "Save As" (cadr err)))
            (should (string-match-p (upcase ext) (cadr err))))
          (should (equal before (with-temp-buffer (set-buffer-multibyte nil)
                                                  (insert-file-contents-literally file) (buffer-string))))
          (let ((target (expand-file-name "copy.cbz" (file-name-directory file))))
            (office-reader-formats-save 'comic-cbz target)
            (should (equal target buffer-file-name))
            (should-not (buffer-modified-p))
            (should (office-reader-comic--info-get :writable))
            (orv-keys "M-<down>")
            (orv-keys "C-x C-s")
            (should-not (buffer-modified-p))
            (let ((names (orc--names)))
              (kill-buffer)
              (orv-visiting target
                (should (equal names (orc--names)))
                (should (= 5 (office-reader-comic-page-count)))))))))

(ert-deftest orc-save-as-cb7-and-cbt-write-archives-the-module-reopens ()
  (orc--with "cbr"
    (let ((dir (file-name-directory file)))
      (dolist (ext '("cb7" "cbt"))
        (let ((target (expand-file-name (concat "out." ext) dir)))
          (office-reader-formats-save (intern (concat "comic-" ext)) target)
          (should (equal target buffer-file-name))
          (let ((again (office-reader-comic-dyn-open target nil)))
            (should (equal (orc--names) (orc--names again)))))))))

(ert-deftest orc-export-writes-the-original-page-images-of-a-selection ()
  (orc--with "cbz"
    (let* ((dir (make-temp-file "orc-export" t))
           (files (office-reader-formats-save 'comic-images (expand-file-name "pg.png" dir) '(:pages "2-3"))))
      (should (equal '("pg-2.png" "pg-3.png") (mapcar #'file-name-nondirectory files)))
      (should (equal (office-reader-comic-dyn-page-data office-reader--doc 1)
                     (with-temp-buffer (set-buffer-multibyte nil)
                                       (insert-file-contents-literally (car files)) (buffer-string)))))))

(ert-deftest orc-save-as-from-the-keymap-offers-only-the-archive-formats ()
  (orc--with "cbr"
    (should (equal '(comic-cbz comic-cb7 comic-cbt)
                   (mapcar #'office-reader-save-format-id
                           (office-reader-save-formats-for 'comic 'save))))
    (should (equal '(comic-images)
                   (mapcar #'office-reader-save-format-id
                           (office-reader-save-formats-for 'comic 'export))))))

(ert-deftest orc-an-archive-with-a-wrong-password-or-no-images-is-reported ()
  (orv-require 'comic)
  (let ((dir (make-temp-file "orc-bad" t)))
    (with-temp-file (expand-file-name "empty.cbz" dir) (insert "not an archive"))
    (should-error (office-reader-comic-dyn-open (expand-file-name "empty.cbz" dir) nil))))

(ert-deftest orc-write-file-saves-to-new-path-without-clobbering-original ()
  (orc--with "cbz"
    (let* ((orig file)
           (orig-count (office-reader-comic-page-count))
           (target (expand-file-name "saved-as.cbz" (file-name-directory orig))))
      (should (eq (key-binding (kbd "C-x C-w")) #'office-reader-write-file))
      (read-only-mode -1)
      (should (eq (key-binding (kbd "C-x C-w")) #'office-reader-write-file))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t))
                ((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
        (office-reader-comic-delete-page)
        (should (= (1- orig-count) (office-reader-comic-page-count)))
        (funcall (key-binding (kbd "C-x C-w")) target)
        (should (equal (file-truename target) (file-truename buffer-file-name)))
        (should (file-exists-p target))
        ;; Further edit + C-x C-s must write to target and still leave orig untouched.
        (office-reader-comic-delete-page)
        (should (= (- orig-count 2) (office-reader-comic-page-count)))
        (office-reader-save))
      (let ((orig-doc (office-reader-comic-dyn-open orig nil))
            (new-doc (office-reader-comic-dyn-open target nil)))
        (should (= orig-count (length (orc--names orig-doc))))
        (should (= (- orig-count 2) (length (orc--names new-doc))))))))

(provide 'office-reader-comic-test)
;;; office-reader-comic-test.el ends here
