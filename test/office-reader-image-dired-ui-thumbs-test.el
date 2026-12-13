;;; office-reader-image-dired-ui-thumbs-test.el --- Tests for the image-dired thumbnail buffer -*- lexical-binding: t; -*-

;;; Commentary:

;; Events are built the way Emacs delivers them (see office-reader-gesture-test)
;; and sent through the key binding of the thumbnail buffer, so the tests
;; prove the bindings and not only the commands.  The dired document actions
;; are replaced by recorders that note where they ran and which files they saw.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-gesture)
(require 'office-reader-image-dired-ui-source-test)

(defconst ordit--documents '("pdf/four-pages.pdf" "pdf/multipage4.pdf" "word/sample.docx"))

(defmacro ordit-with-thumbs (&rest body)
  "Run BODY in a thumbnail buffer of three marked documents; DIR is their folder."
  (declare (indent 0))
  `(progn
     (orv-require 'pdf)
     (orv-require 'word)
     (ordiu-with-thumbs (dir "pdf/four-pages.pdf" "pdf/multipage4.pdf" "word/sample.docx")
       (let ((office-reader-gesture-enabled t))
         (setq office-reader-gesture--swipe nil office-reader-gesture--pinch nil)
         ,@body))))

(defun ordit--posn (name)
  "A click position on the thumbnail of NAME in the selected window."
  (let ((pos (cdr (assoc name (ordiu--thumbs)))))
    (list (selected-window) pos (cons 5 5) 0 nil pos '(0 . 0) nil '(0 . 0) '(1 . 1))))

(defun ordit--send (event)
  "Run the command the thumbnail buffer binds to the type of EVENT, with EVENT."
  (let ((command (key-binding (vector (car event)) t)))
    (should command)
    (let ((last-command-event event))
      (funcall-interactively command event))))

(defun ordit--current-name ()
  "File name of the thumbnail at point."
  (file-name-nondirectory (image-dired-original-file-name)))

(defun ordit--dired-name ()
  "File name at point in the dired buffer of the thumbnails."
  (file-name-nondirectory
   (with-current-buffer (image-dired-associated-dired-buffer) (dired-get-filename))))

(ert-deftest ordit-the-keys-are-free-in-image-dired-and-reach-every-action ()
  (ordit-with-thumbs
    (dolist (key '(";" "C-c o"))
      (should-not (commandp (lookup-key image-dired-thumbnail-mode-map (kbd key))))
      (should (eq (key-binding (kbd key)) 'office-reader-image-dired-prefix)))
    (dolist (spec '(("O" . office-reader-image-dired-thumbs-open)
                    ("E" . office-reader-image-dired-thumbs-open-external)
                    ("v" . office-reader-image-dired-thumbs-preview)
                    ("i" . office-reader-image-dired-thumbs-info)
                    ("s" . office-reader-image-dired-thumbs-convert)
                    ("e" . office-reader-image-dired-thumbs-export-images)
                    ("P" . office-reader-image-dired-thumbs-print)
                    ("T" . office-reader-image-dired-thumbs-extract-text)
                    ("o" . office-reader-image-dired-thumbs-org-export)
                    ("t" . office-reader-image-dired-thumbs-template-merge)
                    ("?" . office-reader-image-dired-menu)))
      (should (eq (key-binding (kbd (concat "; " (car spec)))) (cdr spec)))
      (should (eq (key-binding (kbd (concat "C-c o " (car spec)))) (cdr spec))))
    (should (eq (key-binding (kbd "o")) #'office-reader-image-dired-open-document))))

(ert-deftest ordit-actions-run-in-dired-on-all-marked-thumbnails ()
  (ordit-with-thumbs
    (let (calls)
      (dolist (spec '((office-reader-image-dired-thumbs-open . office-reader-dired-open)
                      (office-reader-image-dired-thumbs-convert . office-reader-dired-convert)
                      (office-reader-image-dired-thumbs-export-images . office-reader-dired-export-images)
                      (office-reader-image-dired-thumbs-print . office-reader-dired-print)
                      (office-reader-image-dired-thumbs-extract-text . office-reader-dired-extract-text)
                      (office-reader-image-dired-thumbs-org-export . office-reader-dired-org-export)
                      (office-reader-image-dired-thumbs-template-merge . office-reader-dired-template-merge)
                      (office-reader-image-dired-thumbs-info . office-reader-dired-info)))
        (let ((target (cdr spec)))
          (cl-letf (((symbol-function target)
                     (lambda (&rest _)
                       (interactive)
                       (push (list target (current-buffer) (dired-get-marked-files)) calls))))
            (ordiu--goto "multipage4.pdf")
            (call-interactively (car spec)))))
      (should (= (length calls) 8))
      (dolist (call calls)
        (should (eq (nth 1 call) dired-buffer))
        (should (equal (mapcar #'file-name-nondirectory (nth 2 call))
                       '("four-pages.pdf" "multipage4.pdf" "sample.docx")))))))

(ert-deftest ordit-without-marks-the-action-takes-the-thumbnail-at-point ()
  (ordit-with-thumbs
    (with-current-buffer dired-buffer (dired-unmark-all-marks))
    (let (seen)
      (cl-letf (((symbol-function 'office-reader-dired-convert)
                 (lambda (&rest _) (interactive) (setq seen (dired-get-marked-files)))))
        (ordiu--goto "multipage4.pdf")
        (call-interactively #'office-reader-image-dired-thumbs-convert))
      (should (equal (mapcar #'file-name-nondirectory seen) '("multipage4.pdf"))))))

(ert-deftest ordit-open-external-and-the-prefix-argument-mean-the-systems-program ()
  (ordit-with-thumbs
    (let (prefixes)
      (cl-letf (((symbol-function 'office-reader-dired-open)
                 (lambda (&rest _) (interactive) (push current-prefix-arg prefixes))))
        (ordiu--goto "four-pages.pdf")
        (call-interactively #'office-reader-image-dired-thumbs-open)
        (office-reader-image-dired-thumbs-open-external)
        (let ((current-prefix-arg '(4)))
          (call-interactively #'office-reader-image-dired-thumbs-open)))
      (should (equal (nreverse prefixes) '(nil t (4)))))))

(ert-deftest ordit-preview-shows-the-document-at-point ()
  (ordit-with-thumbs
    (let (shown)
      (cl-letf (((symbol-function 'office-reader-preview-display) (lambda (f &rest _) (setq shown f))))
        (ordiu--goto "multipage4.pdf")
        (call-interactively (key-binding (kbd "; v"))))
      (should (equal shown (expand-file-name "multipage4.pdf" dir))))))

(ert-deftest ordit-a-tap-selects-the-thumbnail-and-dired-follows ()
  (ordit-with-thumbs
    (should (eq (key-binding [mouse-1] t) #'image-dired-mouse-select-thumbnail))
    (ordit--send (list 'mouse-1 (ordit--posn "multipage4.pdf")))
    (should (equal (ordit--current-name) "multipage4.pdf"))
    (should (equal (ordit--dired-name) "multipage4.pdf"))))

(ert-deftest ordit-a-double-tap-opens-a-document-in-office-reader-and-shows-an-image ()
  (ordit-with-thumbs
    (let (opened shown)
      (cl-letf (((symbol-function 'find-file) (lambda (f) (setq opened f)))
                ((symbol-function 'image-dired-mouse-display-image) (lambda (&rest _) (setq shown t))))
        (ordit--send (list 'double-mouse-1 (ordit--posn "multipage4.pdf")))
        (should (equal opened (expand-file-name "multipage4.pdf" dir)))
        (should-not shown)
        (cl-letf (((symbol-function 'office-reader-image-dired-document-p) #'ignore))
          (setq opened nil)
          (ordit--send (list 'double-mouse-1 (ordit--posn "four-pages.pdf")))
          (should-not opened)
          (should shown))))))

(ert-deftest ordit-a-swipe-moves-to-the-next-and-previous-thumbnail ()
  (ordit-with-thumbs
    (let ((window (selected-window)))
      (ordiu--goto "four-pages.pdf")
      (ordit--send (list 'touchscreen-scroll window -60 0))
      (should (equal (ordit--current-name) "four-pages.pdf"))
      (ordit--send (list 'touchscreen-scroll window -60 0))
      (should (equal (ordit--current-name) "multipage4.pdf"))
      (should (equal (ordit--dired-name) "multipage4.pdf"))
      (setq office-reader-gesture--swipe nil)
      (ordit--send (list 'touchscreen-scroll window 120 0))
      (should (equal (ordit--current-name) "four-pages.pdf"))
      (should (equal (ordit--dired-name) "four-pages.pdf")))))

(ert-deftest ordit-the-sideways-wheel-moves-between-thumbnails ()
  (ordit-with-thumbs
    (let ((posn (ordit--posn "four-pages.pdf")))
      (ordiu--goto "four-pages.pdf")
      (ordit--send (list 'wheel-right posn 1 nil (cons 130.0 0.0)))
      (should (equal (ordit--current-name) "multipage4.pdf"))
      (setq office-reader-gesture--swipe nil)
      (ordit--send (list 'wheel-left posn 1 nil (cons 130.0 0.0)))
      (should (equal (ordit--current-name) "four-pages.pdf")))))

(defun ordit--scales ()
  "The :scale of every thumbnail image of the buffer."
  (let (scales (pos (point-min)))
    (while (setq pos (text-property-not-all pos (point-max) 'image-dired-thumbnail nil))
      (push (image-property (get-text-property pos 'display) :scale) scales)
      (setq pos (next-single-property-change pos 'image-dired-thumbnail nil (point-max))))
    (nreverse scales)))

(ert-deftest ordit-a-pinch-scales-the-thumbnails-within-limits ()
  (ordit-with-thumbs
    (let ((posn (ordit--posn "four-pages.pdf")))
      (ordit--send (list 'pinch posn 0.0 0.0 1.0 0.0))
      (ordit--send (list 'pinch posn 0.01 0.0 1.5 0.0))
      (should (equal (ordit--scales) '(1.5 1.5 1.5)))
      (office-reader-gesture--pinch-commit (current-buffer))
      (should (= office-reader-image-dired-thumbs--scale 1.5))
      (ordit--send (list 'pinch posn 0.0 0.0 1.0 0.0))
      (ordit--send (list 'pinch posn 0.01 0.0 100.0 0.0))
      (office-reader-gesture--pinch-commit (current-buffer))
      (should (= office-reader-image-dired-thumbs--scale (cdr office-reader-image-dired-thumbs-scale-limits)))
      (ordit--send (list 'pinch posn 0.0 0.0 1.0 0.0))
      (ordit--send (list 'pinch posn 0.01 0.0 0.0001 0.0))
      (office-reader-gesture--pinch-commit (current-buffer))
      (should (= office-reader-image-dired-thumbs--scale (car office-reader-image-dired-thumbs-scale-limits))))))

(ert-deftest ordit-a-pinch-lines-the-thumbnails-up-for-their-new-size ()
  (ordit-with-thumbs
    (let (sizes (posn (ordit--posn "four-pages.pdf")))
      (cl-letf (((symbol-function 'image-dired-line-up-dynamic)
                 (lambda () (push (image-dired--thumb-size) sizes))))
        (ordit--send (list 'pinch posn 0.0 0.0 1.0 0.0))
        (ordit--send (list 'pinch posn 0.01 0.0 2.0 0.0))
        (office-reader-gesture--pinch-commit (current-buffer)))
      (should (equal sizes (list (round (* 2.0 (office-reader-image-dired--thumb-size)))))))))

(ert-deftest ordit-right-click-and-long-press-open-the-context-menu ()
  (ordit-with-thumbs
    (let (menus)
      (cl-letf (((symbol-function 'popup-menu) (lambda (menu &rest _) (push menu menus))))
        (ordit--send (list 'down-mouse-3 (ordit--posn "multipage4.pdf")))
        (should (equal (ordit--current-name) "multipage4.pdf"))
        (should (equal (ordit--dired-name) "multipage4.pdf"))
        (ordit--send (list 'touchscreen-hold (ordit--posn "four-pages.pdf")))
        (should (equal (ordit--current-name) "four-pages.pdf")))
      (should (= (length menus) 2))
      (dolist (menu menus)
        (dolist (item office-reader-image-dired-thumbs--context-items)
          (should (eq (lookup-key menu (vector (car item))) (car item))))))))

(ert-deftest ordit-the-context-menu-is-only-for-documents ()
  (ordit-with-thumbs
    (let (menus)
      (cl-letf (((symbol-function 'popup-menu) (lambda (menu &rest _) (push menu menus)))
                ((symbol-function 'office-reader-image-dired-document-p) #'ignore))
        (ordit--send (list 'down-mouse-3 (ordit--posn "multipage4.pdf"))))
      (should-not menus))))

(ert-deftest ordit-the-context-menu-functions-hook-adds-the-items ()
  (ordit-with-thumbs
    (ordiu--goto "four-pages.pdf")
    (should (memq #'office-reader-image-dired-thumbs-context-menu context-menu-functions))
    (let ((menu (office-reader-image-dired-thumbs-context-menu (make-sparse-keymap) nil)))
      (should (lookup-key menu [office-reader-image-dired-thumbs-convert])))))

(ert-deftest ordit-the-header-line-says-pages-title-and-author ()
  (ordit-with-thumbs
    (ordiu--goto "four-pages.pdf")
    (image-dired--update-header-line)
    (should (stringp header-line-format))
    (should (string-match-p "four-pages\\.pdf" header-line-format))
    (should (string-match-p "4 pages" header-line-format))
    (ordiu--goto "sample.docx")
    (image-dired--update-header-line)
    (let ((info (office-reader-image-dired-info (expand-file-name "sample.docx" dir))))
      (should (string-match-p (format "%d page" (alist-get 'pages info)) header-line-format))
      (when-let* ((title (alist-get 'title info)))
        (should (string-match-p (regexp-quote (replace-regexp-in-string "%" "%%" title)) header-line-format)))
      (when-let* ((author (alist-get 'author info)))
        (should (string-match-p (regexp-quote (replace-regexp-in-string "%" "%%" author)) header-line-format))))))

(ert-deftest ordit-the-header-line-shows-title-and-author-with-percent-signs-safely ()
  (ordit-with-thumbs
    (cl-letf (((symbol-function 'office-reader-image-dired-info)
               (lambda (_) '((pages . 1) (title . "100% Report") (author . "A. Writer")))))
      (ordiu--goto "four-pages.pdf")
      (image-dired--update-header-line)
      (should (string-match-p "1 page · 100%% Report · A\\. Writer" header-line-format)))))

(ert-deftest ordit-the-document-information-is-read-once-per-version ()
  (ordit-with-thumbs
    (let ((reads 0) (file (expand-file-name "four-pages.pdf" dir)))
      (clrhash office-reader-image-dired--info-cache)
      (cl-letf* ((read (symbol-function 'office-reader-preview-info-alist))
                 ((symbol-function 'office-reader-preview-info-alist)
                  (lambda (&rest args) (cl-incf reads) (apply read args))))
        (office-reader-image-dired-info file)
        (office-reader-image-dired-info file)
        (should (= reads 1))
        (set-file-times file (time-add (current-time) 3600))
        (office-reader-image-dired-info file)
        (should (= reads 2))))))

(ert-deftest ordit-the-minor-mode-follows-the-global-mode ()
  (ordit-with-thumbs
    (should office-reader-image-dired-thumbs-mode)
    (should (memq #'office-reader-image-dired-thumbs-mode image-dired-thumbnail-mode-hook))
    (office-reader-image-dired-mode -1)
    (unwind-protect
        (should-not (memq #'office-reader-image-dired-thumbs-mode image-dired-thumbnail-mode-hook))
      (office-reader-image-dired-mode 1))))

(provide 'office-reader-image-dired-ui-thumbs-test)
;;; office-reader-image-dired-ui-thumbs-test.el ends here
