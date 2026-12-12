;;; office-reader-pdf-test.el --- PDF mode tests  -*- lexical-binding: t; -*-

;; Drives `office-reader-pdf-mode' through `find-file' with the module built
;; by `make module-pdf': read-only image view, text view, search highlights,
;; mouse text selection, annotations, existing-text edits, page operations,
;; form filling, undo/redo with the history list, the context menu, saving
;; and reopening.  Module-backed tests skip when the module is not built,
;; unless OFFICE_READER_REQUIRE_MODULES lists "pdf" (CI).

(require 'ert)
(require 'cl-lib)
(require 'office-reader-pdf)

(defvar image-types)

(defconst orp-test--fixtures
  (expand-file-name "fixtures/pdf/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orp-test--require-module ()
  "Load the PDF module, or skip unless OFFICE_READER_REQUIRE_MODULES lists pdf."
  (let ((ready (or (featurep 'office-reader-pdf-dyn) (office-reader-module-path 'pdf))))
    (if (member "pdf" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                    "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-pdf-dyn is not built")))
    (office-reader-require-module 'pdf)))

(defun orp-test--copy (name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "orp-test" t)))
    (copy-file (expand-file-name name orp-test--fixtures) (expand-file-name name dir))
    (expand-file-name name dir)))

(defmacro orp-test--visiting (file &rest body)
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

(defun orp-test--display ()
  "The image shown for the selected window's page."
  (overlay-get (window-parameter (selected-window) 'office-reader-overlay) 'display))

(defun orp-test--text ()
  "Plain text of the current buffer's document."
  (office-reader-backend-text 'pdf office-reader--doc))

(defun orp-test--posn (x y)
  "A mouse position on the page image at page point X Y."
  (let ((scale (office-reader-current-scale)))
    (list (selected-window) 1 (cons 0 0) 0 nil 1 (cons 0 0)
          (orp-test--display)
          (cons (round (* x scale)) (round (* y scale)))
          (cons 100 100))))

(defun orp-test--drag (from to)
  "Press the mouse at page point FROM, move to TO and release, as events."
  (let ((start (orp-test--posn (car from) (cdr from)))
        (end (orp-test--posn (car to) (cdr to))))
    (setq unread-command-events
          (list (list 'mouse-movement end) (list 'drag-mouse-1 start end)))
    (let ((last-input-event (list 'down-mouse-1 start)))
      (call-interactively (key-binding [down-mouse-1]) nil (vector last-input-event)))))

(defun orp-test--line-rect (needle)
  "Rectangle (X0 Y0 X1 Y1) of the first page-1 text line containing NEEDLE."
  (cl-loop for l in (plist-get (office-reader-pdf--call office-reader--doc "text_lines" '(:page 1))
                               :lines)
           when (string-search needle (plist-get l :text))
           return (plist-get l :rect)))

(ert-deftest orp-every-pdf-ui-id-resolves-to-a-defined-command ()
  (let* ((ids (cl-loop for row in (office-reader-command-map-rows 'pdf)
                       for id = (plist-get row :id)
                       when (and (string-prefix-p "ui." id) (not (plist-get row :hidden)))
                       collect id))
         (missing (cl-remove-if (lambda (id) (office-reader-commands-ui-command 'pdf id)) ids)))
    (should (> (length ids) 30))
    (should-not missing)))

(ert-deftest orp-pdf-files-open-in-the-pdf-mode ()
  (should (eq (cdr (assoc "\\.[pP][dD][fF]\\'" auto-mode-alist)) 'office-reader-pdf-mode))
  (should (eq (plist-get (alist-get 'pdf office-reader-formats) :mode) 'office-reader-pdf-mode)))

(ert-deftest orp-find-file-shows-the-page-image-read-only-and-toggles ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-chrome.pdf")
    (should (eq major-mode 'office-reader-pdf-mode))
    (should buffer-read-only)
    (should (eq office-reader--view-mode 'image))
    (let ((image (orp-test--display)))
      (should (eq (car image) 'image))
      (should (eq (plist-get (cdr image) :type) 'png))
      (should (string-prefix-p "\211PNG\r\n\032\n" (plist-get (cdr image) :data))))
    (should (eq (key-binding (kbd "C-x C-q")) #'office-reader-toggle-read-only))
    (execute-kbd-macro (kbd "t"))
    (should (eq office-reader--view-mode 'text))
    (should (string-match-p "안녕하세요" (buffer-string)))
    (execute-kbd-macro (kbd "t"))
    (should (eq office-reader--view-mode 'image))
    (execute-kbd-macro (kbd "C-x C-q"))
    (should-not buffer-read-only)
    (should (eq (current-local-map) office-reader--edit-map))
    (execute-kbd-macro (kbd "C-x C-q"))
    (should buffer-read-only)))

(ert-deftest orp-zoom-dark-pages-and-view-rotation-re-render ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-chrome.pdf")
    (office-reader-set-scale 1.0)
    (let ((width (car (office-reader--png-size (plist-get (cdr (orp-test--display)) :data)))))
      (execute-kbd-macro (kbd "+"))
      (should (> (car (office-reader--png-size (plist-get (cdr (orp-test--display)) :data))) width))
      (office-reader-set-scale 1.0)
      (execute-kbd-macro (kbd "r"))
      (should (= (office-reader-current-rotation) 90))
      (should (> (car (office-reader--png-size (plist-get (cdr (orp-test--display)) :data))) width)))
    (let ((plain (plist-get (cdr (orp-test--display)) :data)))
      (execute-kbd-macro (kbd "d"))
      (should office-reader-dark-mode)
      (should-not (equal plain (plist-get (cdr (orp-test--display)) :data))))))

(ert-deftest orp-search-highlights-the-engine-match-rectangles ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-chrome.pdf")
    (office-reader-pdf-isearch-forward "안녕하세요")
    (should office-reader--highlight-rects)
    (should (= 0 (plist-get (car office-reader--highlight-rects) :page)))
    (let ((image (orp-test--display)))
      (should (eq (plist-get (cdr image) :type) 'svg))
      (should (string-match-p "<g class=\"highlight\"><rect" (plist-get (cdr image) :data))))
    (should (= office-reader-search--index 0))
    (should-error (office-reader-pdf-isearch-forward "없는말없는말") :type 'user-error)))

(ert-deftest orp-outline-lists-bookmarks-or-says-there-are-none ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-chrome.pdf")
    (let ((buf (office-reader-outline)))
      (unwind-protect
          (should (string-match-p "No headings" (with-current-buffer buf (buffer-string))))
        (kill-buffer buf)))))

(ert-deftest orp-drag-selects-text-and-highlight-annotates-it-with-undo-redo ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-cupsfilter.pdf")
    (let* ((rect (orp-test--line-rect "안녕하세요"))
           (y (/ (+ (nth 1 rect) (nth 3 rect)) 2.0)))
      ;; Selecting works in view mode too; copy puts the text on the kill ring.
      (orp-test--drag (cons (+ (nth 0 rect) 1) y) (cons (+ (nth 0 rect) 40) y))
      (should office-reader--selection-rects)
      (execute-kbd-macro (kbd "M-w"))
      (should (string-prefix-p "안녕" (current-kill 0)))
      (should (string-match-p "class=\"selection\"><rect" (plist-get (cdr (orp-test--display)) :data)))
      (execute-kbd-macro (kbd "C-x C-q"))
      (orp-test--drag (cons (+ (nth 0 rect) 1) y) (cons (+ (nth 0 rect) 40) y))
      (execute-kbd-macro (kbd "C-c C-t m"))
      (should (buffer-modified-p))
      (should (equal (office-reader-backend-undo-history 'pdf office-reader--doc) '("Add highlight")))
      (let ((comments (plist-get (office-reader-pdf--call office-reader--doc "comment_list" nil)
                                 :comments)))
        (should (equal (plist-get (car comments) :type) "Highlight")))
      (execute-kbd-macro (kbd "C-/"))
      (should-not (buffer-modified-p))
      (should-not (plist-get (office-reader-pdf--call office-reader--doc "comment_list" nil) :comments))
      (execute-kbd-macro (kbd "C-?"))
      (should (buffer-modified-p))
      (should (= 1 (length (plist-get (office-reader-pdf--call office-reader--doc "comment_list" nil)
                                      :comments)))))))

(ert-deftest orp-context-menu-offers-the-commands-of-the-object-under-the-mouse ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-cupsfilter.pdf")
    (office-reader-toggle-read-only)
    (office-reader-execute "comment_add" '(:page 1 :type "note" :at [300 300]))
    (let ((ids (mapcar (lambda (e) (plist-get e :id))
                       (office-reader-pdf-context-entries
                        (office-reader-pdf-context-targets 0 305.0 305.0)))))
      (should (member "comment.list" ids))
      (should (member "comment.copy" ids))
      (should (member "page.rotate" ids)))
    (let ((ids (mapcar (lambda (e) (plist-get e :id))
                       (office-reader-pdf-context-entries
                        (office-reader-pdf-context-targets 0 590.0 800.0)))))
      (should (member "page.rotate" ids))
      (should-not (member "comment.copy" ids)))
    (let (shown)
      (cl-letf (((symbol-function 'popup-menu) (lambda (map &rest _) (setq shown map))))
        (office-reader-pdf-context-menu (list 'down-mouse-3 (orp-test--posn 305.0 305.0))))
      (should (keymapp shown))
      (should (string-match-p "주석 목록" (format "%S" shown))))))

(ert-deftest orp-edit-existing-korean-line-at-click-save-and-reopen ()
  (orp-test--require-module)
  (let* ((file (orp-test--copy "korean-cupsfilter.pdf"))
         (saved (expand-file-name "edited.pdf" (file-name-directory file)))
         (make-backup-files nil))
    (orp-test--visiting file
      (execute-kbd-macro (kbd "C-x C-q"))
      (let ((rect (orp-test--line-rect "서울특별시")))
        (orp-test--drag (cons (+ (nth 0 rect) 2) (+ (nth 1 rect) 6))
                        (cons (+ (nth 0 rect) 2) (+ (nth 1 rect) 6))))
      (cl-letf (((symbol-function 'read-string)
                 (lambda (_prompt initial &rest _)
                   (string-replace "서울특별시" "부산광역시" initial))))
        (execute-kbd-macro (kbd "C-c C-t e")))
      (should (string-match-p "부산광역시" (orp-test--text)))
      (office-reader-undo)
      (should (string-match-p "서울특별시" (orp-test--text)))
      (office-reader-redo)
      (should (string-match-p "부산광역시" (orp-test--text)))
      (office-reader-write-file saved)
      (should-not (buffer-modified-p))
      (should (equal buffer-file-name saved)))
    ;; Only the glyphs the page shows are embedded, not the whole installed Korean font
    ;; (megabytes for a CJK face).
    (should (< (file-attribute-size (file-attributes saved)) 200000))
    (orp-test--visiting saved
      (should (eq major-mode 'office-reader-pdf-mode))
      (should (string-match-p "부산광역시" (orp-test--text))))))

(ert-deftest orp-page-insert-rotate-move-delete-through-commands ()
  (orp-test--require-module)
  (let ((file (orp-test--copy "korean-cupsfilter.pdf"))
        (make-backup-files nil))
    (orp-test--visiting file
      (office-reader-toggle-read-only)
      (let ((size (office-reader-backend-page-size 'pdf office-reader--doc 0)))
        (office-reader-run-command "page.insert_blank")
        (should (= (office-reader-page-count) 2))
        (office-reader-run-command "page.rotate")
        (should (equal (office-reader-backend-page-size 'pdf office-reader--doc 0)
                       (cons (cdr size) (car size))))
        (cl-letf (((symbol-function 'read-number) (lambda (&rest _) 3)))
          (office-reader-run-command "page.organize"))
        (should (string-match-p "서울특별시" (office-reader-pdf-dyn-text office-reader--doc 1)))
        (office-reader-goto-page 1)
        (office-reader-run-command "page.delete")
        (should (= (office-reader-page-count) 1))
        (should (string-match-p "서울특별시" (orp-test--text)))
        (should (equal (office-reader-backend-undo-history 'pdf office-reader--doc)
                       '("Delete page" "Move page" "Rotate page" "Insert blank page")))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt choices &rest _) (car (nth 1 choices)))))
          (office-reader-undo-history))
        (should (= (office-reader-page-count) 2))
        (should (equal (office-reader-backend-undo-history 'pdf office-reader--doc)
                       '("Rotate page" "Insert blank page")))
        (execute-kbd-macro (kbd "C-x C-s"))
        (should-not (buffer-modified-p))))
    (orp-test--visiting file
      (should (= (office-reader-page-count) 2)))))

(ert-deftest orp-click-on-a-form-field-fills-it ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-cupsfilter.pdf")
    (office-reader-toggle-read-only)
    (office-reader-execute "form_add_field"
                           '(:page 1 :type "text" :rect [300 600 450 630] :name "Name"))
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Hong")))
      (orp-test--drag '(320.0 . 615.0) '(320.0 . 615.0)))
    (should (equal (plist-get (car (plist-get (office-reader-pdf--call office-reader--doc
                                                                       "form_fields" nil)
                                              :fields))
                              :value)
                   "Hong"))
    (should (equal (car (office-reader-backend-undo-history 'pdf office-reader--doc))
                   "Fill in Name"))))

(ert-deftest orp-script-font-command-reports-bad-font-files ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-chrome.pdf")
    (office-reader-toggle-read-only)
    (should (eq (key-binding (kbd "C-c C-f")) #'office-reader-pdf-script-font))
    (should-error (office-reader-pdf-script-font "japanese"
                                                 (expand-file-name "korean-chrome.pdf"
                                                                   orp-test--fixtures)
                                                 "sans")
                  :type 'user-error)))

(defconst orp-test--script-edits
  '(("script-ja.pdf" "japanese" "東京都" "大阪府")
    ("script-ja-cups.pdf" "japanese" "東京都" "大阪府")
    ("script-zhs.pdf" "chinese-simplified" "北京市" "上海市")
    ("script-zht.pdf" "chinese-traditional" "臺北市" "高雄市")
    ("script-ar.pdf" "arabic" "القاهرة" "الرياض")
    ("script-he.pdf" "hebrew" "ירושלים" "חיפה")
    ("script-th.pdf" "thai" "กรุงเทพ" "เชียงใหม่")
    ("script-th-cups.pdf" "thai" "กรุงเทพ" "เชียงใหม่")
    ("script-hi.pdf" "devanagari" "दिल्ली" "मुंबई")
    ("script-ar-cups.pdf" "arabic" "عاصمة" "مدينة")
    ("script-el.pdf" nil "Αθήνα" "Πάτρα")
    ("script-vi.pdf" nil "Hà Nội" "Huế")
    ("script-ru.pdf" nil "Москва" "Казань")
    ("script-de.pdf" nil "Zürich" "Köln"))
  "Fixture, script whose installed font the edit needs (nil: none), old and new word.")

(ert-deftest orp-edit-existing-lines-in-every-script-save-and-reopen ()
  "Each script's line is edited at a click, undone and redone, saved and reopened.
A script with no installed font on this machine is reported, not failed."
  (orp-test--require-module)
  (let ((fonts (office-reader-pdf--json (office-reader-pdf-dyn-script-fonts)))
        (missing nil))
    (pcase-dolist (`(,fixture ,script ,old ,new) orp-test--script-edits)
      (if (and script
               (not (plist-get (plist-get fonts (intern (concat ":" script))) :sans)))
          (push script missing)
        (let ((file (orp-test--copy fixture))
              (large-file-warning-threshold nil))
          (orp-test--visiting file
            (office-reader-toggle-read-only)
            (let ((rect (orp-test--line-rect old)))
              (should rect)
              (orp-test--drag (cons (+ (nth 0 rect) 2) (+ (nth 1 rect) 4))
                              (cons (+ (nth 0 rect) 2) (+ (nth 1 rect) 4))))
            (cl-letf (((symbol-function 'read-string)
                       (lambda (_prompt initial &rest _) (string-replace old new initial))))
              (execute-kbd-macro (kbd "C-c C-t e")))
            (should (string-search new (orp-test--text)))
            (office-reader-undo)
            (should (string-search old (orp-test--text)))
            (office-reader-redo)
            (should (string-search new (orp-test--text)))
            (office-reader-write-file file)
            (should (< (file-attribute-size (file-attributes file)) 200000)))
          (orp-test--visiting file
            (should (string-search new (orp-test--text)))
            (should-not (string-search old (orp-test--text)))))))
    (when missing
      (message "orp: no installed font for %s; those edits were not run" missing))
    (when (getenv "OFFICE_READER_REQUIRE_SCRIPT_FONTS")
      (should-not missing))))

(ert-deftest orp-engine-commands-without-a-tool-name-the-id ()
  (orp-test--require-module)
  (orp-test--visiting (orp-test--copy "korean-chrome.pdf")
    (office-reader-toggle-read-only)
    (let ((err (should-error (office-reader-run-command "view.layout.two_up") :type 'user-error)))
      (should (string-match-p "view.layout.two_up" (cadr err))))))

;; An annotation saved in place is an incremental update: the original bytes
;; stay as a prefix, so existing signatures remain valid.
(ert-deftest orp-save-in-place-is-incremental ()
  (orp-test--require-module)
  (let* ((file (orp-test--copy "korean-chrome.pdf"))
         (orig (with-temp-buffer (set-buffer-multibyte nil)
                                 (insert-file-contents-literally file) (buffer-string)))
         (make-backup-files nil))
    (orp-test--visiting file
      (execute-kbd-macro (kbd "C-x C-q"))
      (office-reader-execute "comment_add" (quote (:page 1 :type "note" :at [300 300])))
      (save-buffer))
    (let ((saved (with-temp-buffer (set-buffer-multibyte nil)
                                   (insert-file-contents-literally file) (buffer-string))))
      (should (> (length saved) (length orig)))
      (should (string-prefix-p orig saved)))))

;;; office-reader-pdf-test.el ends here
