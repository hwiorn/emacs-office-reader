;;; office-reader-word-util.el --- Helpers of the Word tests  -*- lexical-binding: t; -*-

;; Fixtures, a visiting macro and mouse helpers the Word test files share.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-word)

(defvar image-types)

(defconst orw-test--fixtures
  (expand-file-name "fixtures/word/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orw-test--require-module ()
  "Load the word module, or skip unless OFFICE_READER_REQUIRE_MODULES lists word."
  (let ((ready (or (featurep 'office-reader-word-dyn) (office-reader-module-path 'word))))
    (if (member "word" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                     "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-word-dyn is not built")))
    (office-reader-require-module 'word)))

(defun orw-test--copy (name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "orw-test" t)))
    (copy-file (expand-file-name name orw-test--fixtures) (expand-file-name name dir))
    (expand-file-name name dir)))

(defmacro orw-test--visiting (file &rest body)
  "Visit FILE with `find-file' as on a graphic display, run BODY, kill the buffer.
Batch Emacs has no image display, so the image-capability checks answer yes;
the page images themselves come from the engine."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
             ((symbol-function 'image-type-available-p)
              (lambda (type) (memq type '(png svg))))
             ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
     (let* ((image-types (append '(png svg) (bound-and-true-p image-types)))
            ;; A size regression fails an assertion instead of waiting at the
            ;; "File is large, really open?" prompt forever.
            (large-file-warning-threshold nil)
            (buf (find-file ,file)))
       (unwind-protect
           (with-current-buffer buf
             ;; What redisplay runs when the buffer appears in the window.
             (run-hook-with-args 'window-buffer-change-functions (selected-window))
             ,@body)
         (with-current-buffer buf (set-buffer-modified-p nil))
         (kill-buffer buf)))))

(defun orw-test--display ()
  "The image shown for the selected window's page."
  (overlay-get (window-parameter (selected-window) 'office-reader-overlay) 'display))

(defun orw-test--text ()
  "Plain text of the current buffer's document."
  (office-reader-backend-text 'word office-reader--doc))

(defun orw-test--posn (x y)
  "A mouse position on the page image at page point X Y."
  (let ((scale (office-reader-current-scale)))
    (list (selected-window) 1 (cons 0 0) 0 nil 1 (cons 0 0)
          (orw-test--display)
          (cons (round (* x scale)) (round (* y scale)))
          (cons 100 100))))

(defun orw-test--click (x y)
  "Click the page at point X Y with the edit-mode mouse binding."
  (let ((posn (orw-test--posn x y)))
    (setq unread-command-events (list (list 'mouse-1 posn)))
    (let ((last-input-event (list 'down-mouse-1 posn)))
      (call-interactively (key-binding [down-mouse-1]) nil (vector last-input-event)))))

(defun orw-test--caret-at (prefix char)
  "Page point (PAGE X Y) inside the line of the paragraph starting with PREFIX at CHAR."
  (let* ((lines (split-string (office-reader-word-dyn-text office-reader--doc) "\n"))
         (pos (vector nil (vector (cl-position-if (lambda (l) (string-prefix-p prefix l)) lines))
                      char))
         (rect (office-reader-word-dyn-caret-rect office-reader--doc pos)))
    (list (nth 0 rect) (+ (nth 1 rect) 0.5) (+ (nth 2 rect) (/ (nth 4 rect) 2.0)))))

(defun orw-test--click-at (prefix char)
  "Show the page of paragraph PREFIX and click before its CHAR-th character."
  (pcase-let ((`(,page ,x ,y) (orw-test--caret-at prefix char)))
    (office-reader-goto-page (1+ page))
    (orw-test--click x y)))

(defun orw-test--renders ()
  "Start recording the pages the engine renders.
Return a function that stops recording and returns them in order."
  (let ((calls nil))
    (advice-add 'office-reader-word-dyn-render-page-view :before
                (lambda (_doc page &rest _) (push page calls))
                '((name . orw-test--count)))
    (lambda () (prog1 (reverse calls)
                 (advice-remove 'office-reader-word-dyn-render-page-view 'orw-test--count)))))

(defun orw-test--edit-binding (key)
  "The command KEY runs in the Word edit keymap built with the Windows Office keys."
  (let* ((office-reader-cua-keys t)
         (table (office-reader-commands-build 'word)))
    (keymap-lookup (plist-get table :edit) key)))

(defun orwp-test--pane (kind)
  "The pane buffer of KIND of the current document."
  (office-reader-word-pane-open kind))

(defun orwp-test--ids (pane)
  "The entry ids listed in PANE."
  (with-current-buffer pane (mapcar #'car tabulated-list-entries)))

(defun orwp-test--row-text (pane id)
  "The columns of entry ID of PANE joined by spaces."
  (with-current-buffer pane
    (mapconcat #'identity (cadr (assoc id tabulated-list-entries)) " ")))

(defun orwp-test--goto-entry (pane id)
  "Put point in PANE on the entry ID."
  (with-current-buffer pane
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal (tabulated-list-get-id) id)))
      (forward-line 1))
    (should (equal (tabulated-list-get-id) id))))

(defun orwp-test--select (prefix from to)
  "Select characters FROM to TO of the paragraph starting with PREFIX."
  (let* ((lines (split-string (office-reader-word-dyn-text office-reader--doc) "\n"))
         (index (cl-position-if (lambda (l) (string-prefix-p prefix l)) lines)))
    (office-reader-word-dyn-set-selection office-reader--doc (vector nil (vector index) from)
                                          (vector nil (vector index) to))
    (office-reader--apply-result (office-reader-word--state office-reader--doc))))

(provide 'office-reader-word-util)
;;; office-reader-word-util.el ends here
