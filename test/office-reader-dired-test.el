;;; office-reader-dired-test.el --- Tests for office-reader-dired-mode -*- lexical-binding: t; -*-

;;; Commentary:

;; Dired buffers are made over a temporary folder holding copies of the
;; shared fixtures.  Modules that are not built skip the tests that need them.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'dired)
(require 'office-reader)
(require 'office-reader-dired)
(require 'office-reader-verify-util)

(defun ordd--folder (&rest formats)
  "Make a folder with the fixtures of FORMATS and a text file; return its name."
  (let ((dir (make-temp-file "ordd" t)))
    (dolist (format formats)
      (copy-file (expand-file-name (cadr (assq format orv-formats)) orv-fixtures)
                 (expand-file-name (file-name-nondirectory (cadr (assq format orv-formats))) dir)))
    (with-temp-file (expand-file-name "notes.txt" dir) (insert "hello"))
    dir))

(defmacro ordd-with-dired (dir &rest body)
  "Run BODY in a dired buffer of DIR with `office-reader-dired-mode' on."
  (declare (indent 1))
  `(save-window-excursion
     (delete-other-windows)
     (let ((buffer (dired ,dir)))
       (unwind-protect
           (with-current-buffer buffer
             (office-reader-dired-mode 1)
             ,@body)
         (when-let* ((pv (get-buffer office-reader-preview-buffer-name))) (kill-buffer pv))
         (kill-buffer buffer)))))

(defun ordd--goto (name)
  "Move point to the line of file NAME."
  (goto-char (point-min))
  (unless (re-search-forward (concat " " (regexp-quote name) "$") nil t)
    (error "No %s in the dired buffer" name))
  (dired-move-to-filename))

(ert-deftest ordd-the-mode-binds-the-prefix-keys ()
  (ordd-with-dired (ordd--folder)
    (should (eq (key-binding (kbd "; v")) #'office-reader-dired-preview-toggle))
    (should (eq (key-binding (kbd "C-c o v")) #'office-reader-dired-preview-toggle))
    (should (eq (key-binding (kbd "; s")) #'office-reader-dired-convert))
    (should (eq (key-binding (kbd "m")) #'dired-mark))))

(ert-deftest ordd-the-prefix-does-not-shadow-a-dired-binding ()
  (let ((map (copy-keymap dired-mode-map)))
    (should-not (lookup-key map (kbd ";")))
    (should-not (keymapp (lookup-key map (kbd "C-c o"))))
    (should-not (commandp (lookup-key map (kbd "C-c o"))))))

(ert-deftest ordd-the-mode-only-runs-in-dired ()
  (with-temp-buffer
    (should-error (office-reader-dired-mode 1) :type 'user-error)
    (should-not office-reader-dired-mode)))

(ert-deftest ordd-auto-adds-the-mode-to-the-dired-hook ()
  (let ((office-reader-dired-auto nil))
    (customize-set-variable 'office-reader-dired-auto t)
    (should (memq #'office-reader-dired-mode dired-mode-hook))
    (customize-set-variable 'office-reader-dired-auto nil)
    (should-not (memq #'office-reader-dired-mode dired-mode-hook))))

(ert-deftest ordd-preview-shows-the-file-at-point-and-follows-it ()
  (orv-require 'pdf)
  (let ((dir (ordd--folder 'pdf))
        (office-reader-dired-preview-delay 0.01))
    (cl-letf (((symbol-function 'display-images-p) #'ignore))
      (ordd-with-dired dir
        (ordd--goto "multipage4.pdf")
        (office-reader-dired-preview-toggle)
        (let ((window (get-buffer-window office-reader-preview-buffer-name)))
          (should (window-live-p window))
          (with-current-buffer office-reader-preview-buffer-name
            (should (string-match-p "page 1 / 4" header-line-format))))
        (office-reader-dired-preview-next-page)
        (with-current-buffer office-reader-preview-buffer-name
          (should (string-match-p "page 2 / 4" header-line-format)))
        (ordd--goto "notes.txt")
        (office-reader-dired--preview-schedule)
        (should (timerp office-reader-dired--preview-timer))
        (sleep-for 0.1)
        (with-current-buffer office-reader-preview-buffer-name
          (should (string-match-p "notes.txt" header-line-format)))
        (office-reader-dired-preview-toggle)
        (should-not (get-buffer-window office-reader-preview-buffer-name))
        (should-not (memq #'office-reader-dired--preview-schedule post-command-hook))))))

(ert-deftest ordd-preview-is-debounced ()
  (let ((office-reader-dired-preview-delay 0.05)
        (updates 0))
    (ordd-with-dired (ordd--folder)
      (setq office-reader-dired--preview-on t)
      (cl-letf (((symbol-function 'office-reader-dired--preview-update)
                 (lambda (_) (cl-incf updates))))
        (dotimes (_ 5) (office-reader-dired--preview-schedule))
        (let ((deadline (+ (float-time) 2.0)))
          (while (and (= updates 0) (< (float-time) deadline))
            (accept-process-output nil 0.05)
            (sleep-for 0.05)))
        (sleep-for 0.1)
        (should (= updates 1)))
      (setq office-reader-dired--preview-on nil))))

(ert-deftest ordd-info-puts-the-summary-in-the-echo-area ()
  (orv-require 'pdf)
  (ordd-with-dired (ordd--folder 'pdf)
    (ordd--goto "multipage4.pdf")
    (let (shown)
      (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (setq shown (apply #'format fmt args)))))
        (office-reader-dired-info))
      (should (string-match-p "multipage4.pdf.*4 pages" shown)))))

(ert-deftest ordd-columns-show-pages-after-documents-only ()
  (orv-require 'pdf)
  (ordd-with-dired (ordd--folder 'pdf)
    (office-reader-dired-toggle-columns)
    (let ((texts (mapcar (lambda (ov) (overlay-get ov 'after-string))
                         (overlays-in (point-min) (point-max)))))
      (should (cl-some (lambda (s) (and s (string-match-p "4p" s))) texts))
      (should (= (cl-count-if #'identity texts) 1)))
    (office-reader-dired-toggle-columns)
    (should-not (cl-some (lambda (ov) (overlay-get ov 'office-reader-dired))
                         (overlays-in (point-min) (point-max))))))

(ert-deftest ordd-columns-are-cached-by-mtime ()
  (orv-require 'pdf)
  (let ((file (orv-copy 'pdf))
        (opens 0))
    (clrhash office-reader-dired--column-cache)
    (cl-letf* ((open (symbol-function 'office-reader-preview-open))
               ((symbol-function 'office-reader-preview-open)
                (lambda (f) (cl-incf opens) (funcall open f))))
      (office-reader-dired--column-text file)
      (office-reader-dired--column-text file)
      (should (= opens 1))
      (set-file-times file (time-add (current-time) 50))
      (office-reader-dired--column-text file)
      (should (= opens 2)))))

(ert-deftest ordd-lock-files-are-hidden-and-can-be-shown ()
  (let ((dir (ordd--folder)))
    (dolist (name '("~$report.docx" ".~lock.sheet.xlsx#" "report.docx"))
      (with-temp-file (expand-file-name name dir) (insert "x")))
    (let ((office-reader-dired-hide-lock-files t))
      (ordd-with-dired dir
        (should (save-excursion (goto-char (point-min)) (search-forward "report.docx" nil t)))
        (should-not (save-excursion (goto-char (point-min)) (search-forward "~$report" nil t)))
        (should-not (save-excursion (goto-char (point-min)) (search-forward ".~lock." nil t)))
        (office-reader-dired-toggle-lock-files)
        (should (save-excursion (goto-char (point-min)) (search-forward "~$report" nil t)))
        (should (save-excursion (goto-char (point-min)) (search-forward ".~lock." nil t)))))))

(ert-deftest ordd-sidecars-are-dimmed-and-their-document-marked ()
  (orv-require 'pdf)
  (let ((dir (ordd--folder 'pdf)))
    (with-temp-file (expand-file-name "multipage4.pdf.annotations.org" dir) (insert "* x"))
    (ordd-with-dired dir
      (let ((faces nil) (marks nil))
        (dolist (ov (overlays-in (point-min) (point-max)))
          (when (eq (overlay-get ov 'face) 'office-reader-dired-sidecar) (push ov faces))
          (when-let* ((s (overlay-get ov 'after-string)))
            (when (string-match-p "✎" s) (push ov marks))))
        (should (= (length faces) 1))
        (should (= (length marks) 1))
        (should (string-match-p "annotations.org"
                                (buffer-substring (overlay-start (car faces)) (overlay-end (car faces)))))))))

(ert-deftest ordd-turning-the-mode-off-removes-the-decoration ()
  (orv-require 'pdf)
  (let ((dir (ordd--folder 'pdf)))
    (with-temp-file (expand-file-name "multipage4.pdf.annotations.org" dir) (insert "* x"))
    (ordd-with-dired dir
      (office-reader-dired-mode -1)
      (should-not (cl-some (lambda (ov) (overlay-get ov 'office-reader-dired))
                           (overlays-in (point-min) (point-max)))))))

(ert-deftest ordd-the-context-menu-lists-the-actions-for-a-document-only ()
  (orv-require 'pdf)
  (require 'office-reader-dired-menu)
  (let ((dir (ordd--folder 'pdf)))
    (ordd-with-dired dir
      (should (memq #'office-reader-dired-context-menu context-menu-functions))
      (cl-letf (((symbol-function 'mouse-set-point) #'ignore))
        (ordd--goto "multipage4.pdf")
        (let ((menu (office-reader-dired-context-menu (make-sparse-keymap) nil)))
          (should (lookup-key menu [office-reader-dired-convert]))
          (should (lookup-key menu [office-reader-dired-print])))
        (ordd--goto "notes.txt")
        (should-not (lookup-key (office-reader-dired-context-menu (make-sparse-keymap) nil)
                                [office-reader-dired-convert]))))))

(ert-deftest ordd-the-transient-menu-binds-every-prefix-command ()
  (require 'office-reader-dired-menu)
  (dolist (key '("v" "n" "p" "i" "c" "l" "s" "e" "P" "T" "/" "m" "x" "o" "t" "a" "O"))
    (should (transient-get-suffix 'office-reader-dired-menu key))
    (should (eq (ordd--suffix-command (transient-get-suffix 'office-reader-dired-menu key))
                (lookup-key office-reader-dired-command-map key)))))

(defun ordd--suffix-command (suffix)
  "The :command of the transient layout entry SUFFIX.
Transient 0.7 (Emacs 30) stores (LEVEL CLASS PLIST), later versions (CLASS
. PLIST): take the plist wherever it is."
  (let ((parts (append suffix nil)))
    (plist-get (or (cl-find-if (lambda (part) (and (consp part) (keywordp (car part)))) parts)
                   (cl-member-if #'keywordp parts))
               :command)))

(provide 'office-reader-dired-test)
;;; office-reader-dired-test.el ends here
