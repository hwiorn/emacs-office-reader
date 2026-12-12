;;; office-reader-core-test.el --- Tests that need no dynamic module  -*- lexical-binding: t; -*-

;; Command resolution, keymaps, menus and drawing helpers of the HWP mode,
;; checked without loading `office-reader-hwp-dyn'.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-hwp)

(defun orc-test--hwp-ui-ids ()
  "Every non-hidden ui.* id of command-map/hwp.eld."
  (cl-loop for row in (office-reader-command-map-rows 'hwp)
           for id = (plist-get row :id)
           when (and (string-prefix-p "ui." id) (not (plist-get row :hidden)))
           collect id))

(ert-deftest orc-every-hwp-ui-id-resolves-to-a-defined-command ()
  (let ((missing (cl-remove-if (lambda (id) (office-reader-commands-ui-command 'hwp id))
                               (orc-test--hwp-ui-ids))))
    (should (> (length (orc-test--hwp-ui-ids)) 50))
    (should-not missing)))

(ert-deftest orc-unimplemented-ui-id-signals-user-error-naming-it ()
  (let ((command (office-reader-commands--define
                  'hwp '(:id "ui.no-such-thing" :ko "없음") nil)))
    (should (commandp command))
    (let ((err (should-error (funcall command) :type 'user-error)))
      (should (string-match-p "ui\\.no-such-thing" (cadr err))))))

(ert-deftest orc-view-and-edit-keymaps-come-from-the-command-map ()
  (let* ((table (office-reader-commands-table 'hwp))
         (view (plist-get table :view))
         (edit (plist-get table :edit)))
    (should (eq (keymap-lookup view "n") #'office-reader-page-next))
    (should (eq (keymap-lookup view "C-x C-q") #'office-reader-toggle-read-only))
    (should (eq (keymap-lookup edit "C-x C-q") #'office-reader-toggle-read-only))
    (should (eq (keymap-lookup edit "C-f") #'office-reader-caret-forward-char))
    (should (eq (keymap-lookup edit "C-/") 'office-reader-hwp/edit:undo))
    (should (eq (keymap-lookup edit "s-z") 'office-reader-hwp/edit:undo))
    (should (eq (keymap-lookup edit "RET") #'office-reader-newline))
    (should (eq (keymap-lookup edit "<remap> <self-insert-command>") #'office-reader-self-insert))
    (should (eq (keymap-lookup edit "<remap> <undo-redo>") #'office-reader-redo))))

;; CUA binds Office's C-x/C-c (cut/copy) the way `cua-mode' does: only
;; while there is a selection, so the C-x and C-c prefixes keep working.
(ert-deftest orc-cua-cut-copy-keep-the-c-x-and-c-c-prefixes ()
  (customize-set-variable 'office-reader-cua-keys t)
  (unwind-protect
      (let* ((table (office-reader-commands-table 'hwp))
             (edit (plist-get table :edit)))
        (with-temp-buffer
          (use-local-map edit)
          (setq-local office-reader--selection-rects nil)
          (should (eq (key-binding (kbd "C-x C-q")) #'office-reader-toggle-read-only))
          (should (eq (key-binding (kbd "C-x C-s")) 'office-reader-hwp/file:save))
          (setq-local office-reader--selection-rects '((0 0 0 10 10)))
          (should (eq (key-binding (kbd "C-x")) 'office-reader-hwp/edit:cut))
          (should (eq (key-binding (kbd "C-c")) 'office-reader-hwp/edit:copy))))
    (customize-set-variable 'office-reader-cua-keys nil)))

;; Changing the key-layer options rebuilds the tables for buffers opened later.
(ert-deftest orc-key-layer-options-apply-to-later-buffers ()
  (customize-set-variable 'office-reader-cua-keys nil)
  (unwind-protect
      (progn
        (should-not (keymap-lookup (plist-get (office-reader-commands-table 'hwp) :edit)
                                   "<f12>"))
        (customize-set-variable 'office-reader-cua-keys t)
        (should (keymap-lookup (plist-get (office-reader-commands-table 'hwp) :edit)
                               "<f12>")))
    (customize-set-variable 'office-reader-cua-keys nil)))

(ert-deftest orc-edit-keymap-does-not-inherit-the-view-keymap ()
  (let* ((table (office-reader-commands-table 'hwp))
         (view (plist-get table :view))
         (edit (plist-get table :edit)))
    (should (eq (keymap-lookup view "SPC") #'office-reader-page-next))
    (should-not (keymap-lookup edit "SPC"))
    (should-not (keymap-lookup edit "n"))
    (let ((map edit) parents)
      (while (setq map (keymap-parent map))
        (push map parents))
      (should-not (memq view parents))
      (should-not (memq special-mode-map parents)))))

(ert-deftest orc-engine-commands-are-generated-and-guarded-in-read-only ()
  (office-reader-commands-table 'hwp)
  (should (commandp 'office-reader-hwp/format:bold))
  (with-temp-buffer
    (setq office-reader-format 'hwp
          buffer-read-only t)
    (let ((err (should-error (office-reader-run-engine-command 'hwp "format:bold")
                             :type 'user-error)))
      (should (string-match-p "format:bold" (cadr err))))))

(ert-deftest orc-menu-bar-context-menu-and-tool-strip ()
  (let* ((table (office-reader-commands-table 'hwp))
         (view (plist-get table :view)))
    (let ((tabs (cl-loop for event in (cdr (keymap-lookup view "<menu-bar>"))
                         when (and (consp event) (string-prefix-p "office-reader-tab-"
                                                                  (symbol-name (car event))))
                         collect (cadr event))))
      (should (> (length tabs) 3))
      (should (equal tabs (delete-dups (copy-sequence tabs))))
      (should (equal (seq-take tabs 3) (quote ("File" "Edit" "Format")))))
    (with-temp-buffer
      (setq office-reader-format 'hwp)
      (setq buffer-read-only nil)
      (let ((ids (mapcar (lambda (e) (plist-get e :id))
                         (office-reader-commands-context-entries 'hwp 'table-cell))))
        (should (member "table:insert-row-below" ids))
        (should (member "edit:undo" ids)))
      (should (string-match-p "되돌리기" (office-reader-commands-tool-strip)))
      (setq buffer-read-only t)
      (should-not (string-match-p "되돌리기" (office-reader-commands-tool-strip)))
      (should (member "ui.page-next"
                      (mapcar (lambda (e) (plist-get e :id))
                              (office-reader-commands-context-entries 'hwp 'page)))))))

(ert-deftest orc-edit-svg-draws-caret-selection-and-preedit ()
  (let ((svg (office-reader-edit-svg '(png . "\211PNG") 200 100 2.0 0
                                     '(:page 0 :x 10.0 :y 20.0 :height 10.0)
                                     '((:page 0 :bounds (:x 1.0 :y 2.0 :width 3.0 :height 4.0))
                                       (:page 1 :bounds (:x 9.0 :y 9.0 :width 9.0 :height 9.0)))
                                     "한<")))
    (should (string-prefix-p "<svg" svg))
    (should (string-match-p "data:image/png;base64," svg))
    (should (string-match-p "class=\"caret\"" svg))
    (should (string-match-p "<rect x=\"2.0\" y=\"4.0\" width=\"6.0\" height=\"8.0\"" svg))
    (should-not (string-match-p "x=\"18.0\" y=\"18.0\"" svg))
    (should (string-match-p ">한&lt;</text>" svg))
    (should-not (string-match-p "class=\"caret\"" (office-reader-edit-svg '(png . "x") 10 10 1.0 3
                                                                           '(:page 0 :x 1 :y 1 :height 1)
                                                                           nil nil)))))

(ert-deftest orc-edit-svg-draws-preedit-with-the-engines-metrics ()
  (let* ((layout '(:page 0 :x 10.0 :baseline 28.0 :size 12.0 :family "Source Serif 4"
                   :weight 700.0 :italic t :advances [0.0 5.0 11.0 14.0]))
         (svg (office-reader-edit-svg '(png . "x") 200 100 2.0 0
                                      '(:page 0 :x 10.0 :y 20.0 :height 10.0) nil "abc"
                                      nil nil layout 1)))
    (should (string-match-p "font-family=\"Source Serif 4\"" svg))
    (should (string-match-p "font-size=\"24.0\"" svg))
    (should (string-match-p "font-weight=\"700\"" svg))
    (should (string-match-p "font-style=\"italic\"" svg))
    (should (string-match-p "x=\"20.0\" y=\"56.0\"" svg))
    (should (string-match-p "textLength=\"28.0\"" svg))
    ;; The caret stands where the input method's cursor is: after character 1.
    (should (string-match-p "class=\"caret\" x=\"30.0\"" svg))))

(ert-deftest orc-preedit-cursor-defaults-to-the-end ()
  (let ((svg (office-reader-edit-svg '(png . "x") 200 100 2.0 0
                                     '(:page 0 :x 10.0 :y 20.0 :height 10.0) nil "abc"
                                     nil nil
                                     '(:page 0 :x 10.0 :baseline 28.0 :size 12.0 :family "F"
                                       :weight 400.0 :italic nil :advances [0.0 5.0 11.0 14.0]))))
    (should (string-match-p "class=\"caret\" x=\"48.0\"" svg))
    (should-not (string-match-p "font-style" svg))))

(ert-deftest orc-edit-svg-draws-search-highlights-of-the-page ()
  (let ((svg (office-reader-edit-svg '(png . "x") 100 100 2.0 1 nil nil nil
                                     '((:page 1 :bounds (:x 5.0 :y 6.0 :width 7.0 :height 8.0))
                                       (:page 0 :bounds (:x 1.0 :y 1.0 :width 1.0 :height 1.0))))))
    (should (string-match-p "<g class=\"highlight\"><rect x=\"10.0\" y=\"12.0\" width=\"14.0\" height=\"16.0\""
                            svg))
    (should-not (string-match-p "x=\"2.0\" y=\"2.0\"" svg))
    (should-not (string-match-p "class=\"caret\"" svg))))

(cl-defmethod office-reader-backend-search ((_ (eql orc-fake)) _doc query _case _limit)
  (list (list 0 query "context" '((:page 0 :bounds (:x 1 :y 2 :width 3 :height 4))))
        (list 2 query "more" '((:page 2 :bounds (:x 5 :y 6 :width 7 :height 8))))))

(ert-deftest orc-occur-keeps-hit-rectangles-as-page-highlights ()
  (with-temp-buffer
    (setq office-reader-format 'orc-fake
          office-reader--doc 'doc
          office-reader--view-mode 'text)
    (kill-buffer (office-reader-occur "needle"))
    (should (equal (mapcar (lambda (r) (plist-get r :page)) office-reader--highlight-rects)
                   '(0 2)))
    (should (= (length office-reader-search--hits) 2))))

(ert-deftest orc-window-change-hook-accepts-the-window-of-a-buffer-local-hook ()
  (let ((buf (generate-new-buffer "orc-window-change"))
        (drawn nil))
    (unwind-protect
        (with-current-buffer buf
          (office-reader-mode)
          (setq office-reader--doc 'doc
                office-reader--view-mode 'image)
          (set-window-buffer (selected-window) buf)
          (cl-letf (((symbol-function 'office-reader--display-image)
                     (lambda (win) (push win drawn))))
            (office-reader--window-change (selected-window))
            (office-reader--window-change (selected-frame)))
          (should (equal drawn (list (selected-window) (selected-window)))))
      (kill-buffer buf))))

(ert-deftest orc-office-reader-mode-map-never-inherits-special-mode ()
  (with-temp-buffer
    (office-reader-mode)
    (should-not (keymap-parent office-reader-mode-map)))
  (with-temp-buffer
    (office-reader-mode)
    (should-not (keymap-parent office-reader-mode-map))))

(ert-deftest orc-render-cache-evicts-and-drops-pages ()
  (let ((cache (office-reader--cache-create 2)))
    (office-reader--cache-put cache '(0 1.0) 'a)
    (office-reader--cache-put cache '(1 1.0) 'b)
    (office-reader--cache-get cache '(0 1.0))
    (office-reader--cache-put cache '(2 1.0) 'c)
    (should (eq (office-reader--cache-get cache '(0 1.0)) 'a))
    (should-not (office-reader--cache-get cache '(1 1.0)))
    (office-reader--cache-drop-pages cache '(2))
    (should-not (office-reader--cache-get cache '(2 1.0)))
    (should (equal (office-reader--cache-order cache) '((0 1.0))))))

(ert-deftest orc-png-size-reads-the-header ()
  (let ((header (concat "\211PNG\r\n\032\n" "\0\0\0\rIHDR"
                        (unibyte-string 0 0 3 32 0 0 4 99))))
    (should (equal (office-reader--png-size header) '(800 . 1123)))))

(ert-deftest orc-format-registry-and-module-names ()
  (should (eq (cdr (assoc "\\.[hH][wW][pP][xX]?\\'" auto-mode-alist)) 'office-reader-hwp-mode))
  (should (eq (assoc-default "doc.HWPX" auto-mode-alist #'string-match) 'office-reader-hwp-mode))
  (let ((office-reader-formats nil)
        (auto-mode-alist auto-mode-alist))
    (office-reader-register-format 'zzz :regexp "\\.zzz\\'" :mode 'ignore)
    (should (eq (assoc-default "a.zzz" auto-mode-alist #'string-match) 'ignore))
    (should (alist-get 'zzz office-reader-formats)))
  (should (string-match-p "\\`office-reader-hwp-dyn-\\(macos\\|linux\\)-\\(aarch64\\|x86_64\\)\\.\\(dylib\\|so\\)\\'"
                          (office-reader-module-asset-name 'hwp)))
  (should (string-match-p "/releases/latest/download/office-reader-hwp-dyn-"
                          (office-reader-module-url 'hwp))))

(defun orc-test--release (files)
  "Stub `office-reader--fetch' to serve FILES, an alist of (ASSET . CONTENT).
Return the list of assets fetched, most recent first, in a cons cell's car."
  (let ((log (list nil)))
    (cons log
          (lambda (url)
            (let* ((asset (car (last (split-string url "/"))))
                   (content (or (cdr (assoc asset files))
                                (error "HTTP 404 for %s" url)))
                   (tmp (make-temp-file "orc-fetch")))
              (push asset (car log))
              (let ((coding-system-for-write 'binary))
                (with-temp-file tmp (set-buffer-multibyte nil) (insert content)))
              tmp)))))

(ert-deftest orc-download-checks-sha256sums-and-fetches-only-the-library ()
  (let* ((dir (make-temp-file "orc-modules" t))
         (office-reader-module-directory dir)
         (asset (office-reader-module-asset-name 'zzz))
         (good (make-string 5000 ?m))
         (sum (secure-hash 'sha256 good))
         (symbols (office-reader-module-symbols-asset-name 'zzz))
         (release (orc-test--release
                   `(("SHA256SUMS" . ,(format "%s  %s\n%s  %s\n" sum asset
                                              (make-string 64 ?0) symbols))
                     (,asset . ,good)))))
    (should (string-suffix-p "-symbols.tar.gz" symbols))
    (should-not (equal symbols asset))
    (cl-letf (((symbol-function 'office-reader--fetch) (cdr release))
              ((symbol-function 'module-load) #'ignore))
      (let ((dest (office-reader-download-module 'zzz)))
        (should (equal (with-temp-buffer (insert-file-contents-literally dest) (buffer-string))
                       good))
        (should (equal (sort (copy-sequence (car (car release))) #'string<)
                       (sort (list "SHA256SUMS" asset) #'string<)))))
    (delete-directory dir t)))

(ert-deftest orc-download-refuses-corrupt-or-unlisted-assets ()
  (let* ((dir (make-temp-file "orc-modules" t))
         (office-reader-module-directory dir)
         (asset (office-reader-module-asset-name 'zzz))
         (dest (expand-file-name (office-reader-module-file-name 'zzz) dir)))
    (cl-letf (((symbol-function 'module-load) #'ignore))
      (cl-letf (((symbol-function 'office-reader--fetch)
                 (cdr (orc-test--release `(("SHA256SUMS" . ,(format "%s  %s\n" (make-string 64 ?a) asset))
                                           (,asset . "tampered"))))))
        (should (string-match-p "corrupt" (cadr (should-error (office-reader-download-module 'zzz))))))
      (cl-letf (((symbol-function 'office-reader--fetch)
                 (cdr (orc-test--release '(("SHA256SUMS" . "")) ))))
        (should (string-match-p "lists no" (cadr (should-error (office-reader-download-module 'zzz)))))))
    (should-not (file-exists-p dest))
    (should-not (directory-files dir nil "office-reader-download"))
    (delete-directory dir t)))

(ert-deftest orc-download-symbols-unpacks-beside-the-modules ()
  (let* ((dir (make-temp-file "orc-modules" t))
         (office-reader-module-directory dir)
         (src (make-temp-file "orc-sym" t))
         (archive (expand-file-name "sym.tar.gz" src)))
    (with-temp-file (expand-file-name "office-reader-zzz-dyn.so.debug" src) (insert "dwarf"))
    (should (zerop (call-process "tar" nil nil nil "-czf" archive "-C" src
                                 "office-reader-zzz-dyn.so.debug")))
    (let* ((content (with-temp-buffer (set-buffer-multibyte nil)
                                      (insert-file-contents-literally archive) (buffer-string)))
           (asset (office-reader-module-symbols-asset-name 'zzz)))
      (cl-letf (((symbol-function 'office-reader--fetch)
                 (cdr (orc-test--release `(("SHA256SUMS" . ,(format "%s  %s\n" (secure-hash 'sha256 content) asset))
                                           (,asset . ,content))))))
        (let ((out (office-reader-download-symbols 'zzz)))
          (should (file-exists-p (expand-file-name "office-reader-zzz-dyn.so.debug" out)))
          (should-not (file-exists-p (expand-file-name asset out))))))
    (should-not (file-exists-p (expand-file-name (office-reader-module-file-name 'zzz) dir)))
    (delete-directory dir t)
    (delete-directory src t)))

(ert-deftest orc-missing-module-is-a-clear-error ()
  (let ((office-reader-module-directory (make-temp-file "orc-empty" t)))
    (cl-letf (((symbol-function 'office-reader--module-candidates)
               (lambda (_format) (list "/nonexistent/module.so"))))
      (let ((err (should-error (office-reader-require-module 'zzz) :type 'user-error)))
        (should (string-match-p "office-reader-download-module" (cadr err)))))))

(ert-deftest orc-obsolete-hwp-reader-names-remain ()
  (dolist (sym '(hwp-reader-mode hwp-reader-goto-page hwp-reader-occur hwp-reader-outline-show
                 hwp-reader-toggle-view-mode hwp-reader-saveplace-mode hwp-reader-bookmark-jump))
    (should (fboundp sym))
    (should (get sym 'byte-obsolete-info)))
  (should (eq (indirect-variable 'hwp-reader-enlarge-factor) 'office-reader-enlarge-factor)))


(ert-deftest orc-ribbon-transient-is-generated-per-tab ()
  (unless (require 'transient nil t)
    (ert-skip "transient is not installed"))
  (let ((prefix (office-reader-commands-transient 'hwp)))
    (should (eq prefix 'office-reader-hwp-ribbon))
    (should (commandp prefix))
    (should (commandp 'office-reader-hwp-ribbon/Table))
    (should (commandp 'office-reader-hwp-ribbon/Format))))

;;; office-reader-core-test.el ends here
