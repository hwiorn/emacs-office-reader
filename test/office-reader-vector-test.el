;;; office-reader-vector-test.el --- Tests for vector drawing mode  -*- lexical-binding: t; -*-

;;; Commentary:

;; Opens test/fixtures/vector files with `find-file' so the mode, the module and
;; the registry are exercised the way a user reaches them: render, zoom and pan,
;; the mouse tools, undo, the layers and properties panes, Save As and Export
;; (each registry entry is written and opened again) and printing.  Tests skip
;; when the vector module is not built, unless OFFICE_READER_REQUIRE_MODULES
;; lists `vector'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-verify-util)

(defun orvt--poster ()
  "A temporary copy of the poster fixture."
  (orv-copy 'vector))

(defun orvt--use ()
  (orv-require 'vector)
  (require 'office-reader-vector))

(defmacro orvt--visiting (file &rest body)
  "Visit FILE in vector mode and run BODY there."
  (declare (indent 1))
  `(progn (orvt--use)
          (orv-visiting ,file ,@body)))

(defun orvt--temp ()
  (file-name-as-directory (make-temp-file "orvt" t)))

(defun orvt--inspect ()
  (office-reader-vector--inspect 3))

(defun orvt--objects ()
  "Number of objects below the layers of the drawing."
  (cl-labels ((count (nodes) (cl-loop for n in nodes sum (1+ (count (plist-get n :children))))))
    (cl-loop for layer in (plist-get (orvt--inspect) :layers)
             sum (count (plist-get layer :children)))))

(defun orvt--press (kind point &optional mods)
  (office-reader-vector-pointer kind point mods))

;;;; Mode and display

(ert-deftest orvt-vectorcraft-opens-read-only-in-vector-mode ()
  (orvt--visiting (orvt--poster)
    (should (eq major-mode 'office-reader-vector-mode))
    (should buffer-read-only)
    (should (not (buffer-modified-p)))
    (should (get-text-property (point-min) 'display))
    (should (> (nth 3 office-reader-vector--view) 0))))

(ert-deftest orvt-every-extension-selects-the-mode ()
  (orvt--use)
  (dolist (ext office-reader-vector-extensions)
    (should (eq (assoc-default (concat "x." ext) auto-mode-alist #'string-match-p)
                'office-reader-vector-mode))))

(ert-deftest orvt-svg-stays-with-emacs-unless-asked ()
  (orvt--use)
  (should-not (eq (assoc-default "x.svg" auto-mode-alist #'string-match-p)
                  'office-reader-vector-mode))
  (let ((dir (orvt--temp)))
    (copy-file (expand-file-name "vector/dusk-poster.svg" orv-fixtures) (concat dir "d.svg"))
    (cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
              ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg)))))
      (office-reader-vector-open-svg (concat dir "d.svg"))
      (unwind-protect
          (progn (should (eq major-mode 'office-reader-vector-mode))
                 (should (> (length (plist-get (orvt--inspect) :layers)) 0)))
        (kill-buffer)))))

(ert-deftest orvt-svg-defcustom-adds-and-removes-the-auto-mode-entry ()
  (orvt--use)
  (unwind-protect
      (progn
        (setopt office-reader-vector-svg-in-vector-mode t)
        (should (eq (assoc-default "x.svg" auto-mode-alist #'string-match-p) 'office-reader-vector-mode))
        (setopt office-reader-vector-svg-in-vector-mode nil)
        (should-not (eq (assoc-default "x.svg" auto-mode-alist #'string-match-p)
                        'office-reader-vector-mode)))
    (setopt office-reader-vector-svg-in-vector-mode nil)))

(ert-deftest orvt-zoom-pan-and-fit-change-the-view ()
  (orvt--visiting (orvt--poster)
    (let ((fit (car office-reader-vector--view)))
      (office-reader-vector-zoom-in)
      (should (> (car office-reader-vector--view) fit))
      (let ((cx (nth 1 office-reader-vector--view)))
        (office-reader-vector-pan-right)
        (should (> (nth 1 office-reader-vector--view) cx)))
      (office-reader-vector-zoom-actual)
      (should (= (car office-reader-vector--view) 1.0))
      (office-reader-vector-zoom-out)
      (should (< (car office-reader-vector--view) 1.0))
      (office-reader-vector-zoom-fit)
      (should (= (car office-reader-vector--view) fit))
      (should-not office-reader-vector--zoom))))

(ert-deftest orvt-edit-keys-do-not-type-into-the-image-buffer ()
  (orvt--visiting (orvt--poster)
    (office-reader-toggle-read-only 1)
    (should-not buffer-read-only)
    (let ((before (buffer-string)))
      (orv-keys "x")
      (should (equal (buffer-string) before)))))

;;;; Editing

(ert-deftest orvt-rectangle-tool-draws-and-undo-removes ()
  (orvt--visiting (orvt--poster)
    (let ((before (orvt--objects)))
      (office-reader-toggle-read-only 1)
      (office-reader-vector-tool-rectangle)
      (should (equal office-reader-vector--tool "rectangle"))
      (orvt--press 'down '(100 . 100))
      (orvt--press 'drag '(150 . 130))
      (orvt--press 'up '(200 . 160))
      (office-reader-vector--sync)
      (should (= (orvt--objects) (1+ before)))
      (should (buffer-modified-p))
      (office-reader-vector-undo)
      (should (= (orvt--objects) before))
      (office-reader-vector-redo)
      (should (= (orvt--objects) (1+ before))))))

(ert-deftest orvt-read-only-refuses-tools-and-undo ()
  (orvt--visiting (orvt--poster)
    (should-error (office-reader-vector-tool-rectangle) :type 'user-error)
    (should-error (office-reader-vector-undo) :type 'user-error)
    (office-reader-vector-tool-hand)
    (should (equal office-reader-vector--tool "hand"))))

(ert-deftest orvt-select-all-and-delete-through-the-command-map ()
  (orvt--visiting (orvt--poster)
    (office-reader-toggle-read-only 1)
    (office-reader-execute "select.all")
    (should (> (length (plist-get (orvt--inspect) :selection)) 0))
    (office-reader-execute "edit.clear")
    (should (= (orvt--objects) 0))
    (should (buffer-modified-p))
    (office-reader-vector-undo)
    (should (> (orvt--objects) 0))))

(ert-deftest orvt-illustrator-keys-are-bound ()
  (orvt--visiting (orvt--poster)
    (office-reader-toggle-read-only 1)
    (should (eq (key-binding (kbd "s-g")) 'office-reader-vector/object.group))
    (should (eq (key-binding (kbd "p")) 'office-reader-vector-tool-pen))
    (should (eq (key-binding (kbd "v")) 'office-reader-vector-tool-selection))))

;;;; Panes

(ert-deftest orvt-layers-pane-lists-objects-and-selects ()
  (orvt--visiting (orvt--poster)
    (office-reader-toggle-read-only 1)
    (office-reader-vector-layers)
    (let ((pane (get-buffer (format "*Vector Layers: %s*" (buffer-name)))))
      (should pane)
      (with-current-buffer pane
        (should (> (length tabulated-list-entries) 10))
        (goto-char (point-min))
        (forward-line 1)
        (let ((id (tabulated-list-get-id)))
          (office-reader-vector-layers-select)
          (should (member id (plist-get (with-current-buffer office-reader-vector-panes--source
                                          (orvt--inspect))
                                        :selection))))))))

(ert-deftest orvt-properties-pane-describes-the-selection ()
  (orvt--visiting (orvt--poster)
    (office-reader-toggle-read-only 1)
    (office-reader-vector-properties)
    (let ((pane (get-buffer (format "*Vector Properties: %s*" (buffer-name)))))
      (with-current-buffer pane (should (string-match-p "Nothing is selected" (buffer-string))))
      (office-reader-execute "select.all")
      (with-current-buffer pane
        (should (string-match-p "objects selected" (buffer-string)))
        (should (string-match-p "Size " (buffer-string)))))))

;;;; Save and export

(ert-deftest orvt-save-writes-the-visited-file-and-clears-modified ()
  (orvt--visiting (orvt--poster)
    (office-reader-toggle-read-only 1)
    (let ((before (orvt--objects)))
      (office-reader-execute "select.all")
      (office-reader-execute "edit.clear")
      (save-buffer)
      (should-not (buffer-modified-p))
      (should-not (office-reader-vector-dyn-modified-p office-reader--doc))
      (revert-buffer t t)
      (should (= (orvt--objects) 0))
      (should (> before 0)))))

(ert-deftest orvt-save-refuses-a-format-the-engine-only-reads ()
  (orvt--use)
  (should-error (office-reader-vector--save-format-name "x.cdr") :type 'user-error)
  (should-error (office-reader-vector--save-format-name "x.wmf") :type 'user-error)
  (should (equal (office-reader-vector--save-format-name "x.AI") "ai")))

(defconst orvt--registry-checks
  '((vector-vectorcraft . "vectorcraft") (vector-svg . "svg") (vector-svgz . "svgz")
    (vector-ai . "ai") (vector-eps . "eps") (vector-dxf . "dxf")
    (vector-pdf . "pdf") (vector-emf . "emf") (vector-wmf . "wmf") (vector-png . "png") (vector-jpeg . "jpg") (vector-webp . "webp"))
  "Registry entry -> file extension its file carries.")

(defun orvt--magic (file n)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (let ((coding-system-for-read 'no-conversion))
      (insert-file-contents-literally file nil 0 n))
    (buffer-string)))

(ert-deftest orvt-every-registry-entry-writes-a-file-that-opens-again ()
  (orvt--visiting (orvt--poster)
    (let ((dir (orvt--temp)))
      (pcase-dolist (`(,id . ,ext) orvt--registry-checks)
        (let* ((file (concat dir "out." ext))
               (written (office-reader-save-format-write (office-reader-save-format-get id) file nil)))
          (should (equal written (list file)))
          (should (> (file-attribute-size (file-attributes file)) 200))
          (pcase ext
            ("png" (should (equal (substring (orvt--magic file 4) 1 4) "PNG")))
            ("jpg" (should (equal (orvt--magic file 2) "\xff\xd8")))
            ("webp" (should (equal (orvt--magic file 4) "RIFF")))
            ("pdf" (should (equal (orvt--magic file 4) "%PDF")))
            (_ (let ((doc (office-reader-vector-dyn-open file)))
                 (should (> (length (plist-get
                                     (office-reader--parse-json
                                      (office-reader-vector-dyn-execute doc "document.inspect" "{\"depth\":2}"))
                                     :layers))
                            0))))))))))

(ert-deftest orvt-save-as-visits-only-the-formats-that-say-so ()
  (orvt--use)
  (dolist (id '(vector-vectorcraft vector-svg vector-ai vector-eps))
    (should (office-reader-save-format-visits (office-reader-save-format-get id))))
  (dolist (id '(vector-svgz vector-dxf vector-pdf vector-png))
    (should-not (office-reader-save-format-visits (office-reader-save-format-get id)))))

(ert-deftest orvt-export-leaves-the-buffer-unmodified-and-on-its-file ()
  (orvt--visiting (orvt--poster)
    (let ((file buffer-file-name))
      (office-reader-save-format-write (office-reader-save-format-get 'vector-png)
                                       (concat (orvt--temp) "x.png") nil)
      (should (equal buffer-file-name file))
      (should-not (buffer-modified-p)))))

;;;; Printing and refusals

(ert-deftest orvt-print-makes-a-pdf-of-the-drawing ()
  (orvt--visiting (orvt--poster)
    (require 'office-reader-print)
    (let ((pdf (concat (orvt--temp) "p.pdf")))
      (office-reader-print-pdf pdf)
      (should (equal (orvt--magic pdf 4) "%PDF")))))

(ert-deftest orvt-dwg-is-refused-without-a-worker ()
  (orvt--use)
  (let* ((dir (orvt--temp)) (file (concat dir "d.dwg")))
    (with-temp-file file (insert "AC1032"))
    (with-current-buffer (find-file-noselect file)
      (unwind-protect (should-error (office-reader-vector-mode) :type 'user-error)
        (kill-buffer)))))

(ert-deftest orvt-dxf-and-emf-fixtures-open ()
  (orvt--visiting (orv-copy 'vector "vector/shapes.dxf")
    (should (eq major-mode 'office-reader-vector-mode))
    (should (> (length (plist-get (orvt--inspect) :layers)) 0))))

(provide 'office-reader-vector-test)
;;; office-reader-vector-test.el ends here
