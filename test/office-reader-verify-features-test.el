;;; office-reader-verify-features-test.el --- Per-feature checks through the user's entry points  -*- lexical-binding: t; -*-

;;; Commentary:

;; Each test drives a feature the way a user does: the key sequence comes from
;; the command map (the same source the keymaps are built from) and is run
;; with `execute-kbd-macro'.  Known defects are expected failures.

;;; Code:

(require 'office-reader-verify-util)
(require 'office-reader-command-map)

(defun orv-key-of (format id)
  "First plain Emacs key of command-map row ID of FORMAT."
  (let* ((row (cl-find id (office-reader-command-map-rows format)
                       :key (lambda (r) (plist-get r :id)) :test #'equal))
         (key (plist-get (plist-get row :keys) :emacs)))
    (unless row (error "No command-map row %s for %s" id format))
    (unless key (error "Row %s of %s has no :emacs key" id format))
    (if (listp key) (car key) key)))

(defun orv-press (format id)
  "Press the key of command-map row ID of FORMAT in the current buffer."
  (orv-keys (orv-key-of format id)))

(defun orv-text (format)
  "Plain text of the current document through the backend."
  (office-reader-backend-text format office-reader--doc))

;; `format-mode-line' yields "" in a batch frame, so evaluate the :eval form
;; the buffer installed in `mode-line-position' directly.
(defun orv-mode-line ()
  "Text of the buffer's mode-line position segment."
  (let ((spec (car mode-line-position)))
    (unless (eq (car-safe spec) :eval) (error "Unexpected mode-line-position %S" mode-line-position))
    (eval (cadr spec) t)))

(defun orv-nonblank-page-p ()
  "Non-nil when the displayed page image has ink on a light page."
  (let ((stats (orv-png-luminance-stats (or (orv-displayed-png) (error "No PNG shown")))))
    (and (< (plist-get stats :mean) 0.9995) (> (plist-get stats :mean) 0.5))))

;;;; Paged documents: HWP, DOCX, PDF

(defconst orv-paged '(hwp pdf word))

(defconst orv-ids
  '((hwp :next "ui.page-next" :prev "ui.page-previous" :first "ui.page-first" :last "ui.page-last"
         :zoom-in "ui.zoom-in-quick" :zoom-out "ui.zoom-out-quick"
         :text "ui.toggle-text-view" :search-next "ui.search-next" :search-prev "ui.search-previous"
         :history "ui.undo-history")
    (pdf :next "ui.next-page" :prev "ui.previous-page" :first "ui.first-page" :last "ui.last-page"
         :zoom-in "ui.zoom-in" :zoom-out "ui.zoom-out"
         :text "ui.toggle-text-view" :search-next "ui.search-next" :search-prev "ui.search-previous"
         :history "ui.undo-history")
    (word :next "ui.page-next" :prev "ui.page-prev" :first "ui.page-first" :last "ui.page-last"
          :zoom-in "ui.zoom-in" :zoom-out "ui.zoom-out"
          :text "ui.toggle-text-view" :history "ui.undo-history")
    (deck :next "ui.next-slide" :prev "ui.prev-slide" :first "ui.first-slide" :last "ui.last-slide"
          :zoom-in "ui.zoom-in" :zoom-out "ui.zoom-out"
          :history "ui.undo-history")
    (epub :next "ui.next-chapter" :prev "ui.previous-chapter"))
  "Command-map ids of the same feature in each format.")

(defun orv-press-as (format role)
  "Press FORMAT's key for ROLE (see `orv-ids')."
  (orv-press format (or (plist-get (alist-get format orv-ids) role)
                        (error "No %s id for %s" role format))))

(dolist (format orv-paged)
  (eval
   `(progn
      (ert-deftest ,(intern (format "orv-feature/%s/open/should-show-a-non-blank-read-only-page" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format)
          (should (eq major-mode ',(intern (format "office-reader-%s-mode" format))))
          (should buffer-read-only)
          (should (> office-reader--page-count 1))
          (should (= 0 (office-reader-current-page)))
          (should (orv-nonblank-page-p))))
      (ert-deftest ,(intern (format "orv-feature/%s/navigation/should-move-between-pages-with-the-page-keys" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format)
          (let ((last (1- office-reader--page-count)))
            (orv-press-as ',format :next)
            (should (= 1 (office-reader-current-page)))
            (orv-press-as ',format :prev)
            (should (= 0 (office-reader-current-page)))
            (orv-press-as ',format :last)
            (should (= last (office-reader-current-page)))
            (orv-press-as ',format :first)
            (should (= 0 (office-reader-current-page)))
            ;; keys past the ends clamp
            (orv-press-as ',format :prev)
            (should (= 0 (office-reader-current-page))))))
      (ert-deftest ,(intern (format "orv-feature/%s/zoom/should-zoom-in-out-and-reset-with-the-zoom-keys" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format)
          (office-reader-set-scale 1.0)
          (let ((base (office-reader-current-scale)))
            (orv-press-as ',format :zoom-in)
            (should (> (office-reader-current-scale) base))
            (orv-press-as ',format :zoom-out)
            (should (< (abs (- (office-reader-current-scale) base)) 0.01))
            (orv-press-as ',format :zoom-out)
            (should (< (office-reader-current-scale) base))
            (should (orv-nonblank-page-p)))))
      (ert-deftest ,(intern (format "orv-feature/%s/text-view/should-toggle-between-image-and-text-and-back" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format)
          (should (eq 'image office-reader--view-mode))
          (orv-press-as ',format :text)
          (should (eq 'text office-reader--view-mode))
          (should (> (buffer-size) 20))
          (orv-press-as ',format :text)
          (should (eq 'image office-reader--view-mode))
          (should (orv-nonblank-page-p))))
      (ert-deftest ,(intern (format "orv-feature/%s/read-only/should-toggle-edit-mode-with-c-x-c-q" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format)
          (orv-keys "C-x C-q")
          (should-not buffer-read-only)
          (should (string-match-p "EDIT" (orv-mode-line)))
          (orv-keys "C-x C-q")
          (should buffer-read-only)
          (should (string-match-p "RO" (orv-mode-line)))))
      (ert-deftest ,(intern (format "orv-feature/%s/search/should-list-matches-and-step-through-them" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format)
          (let* ((query (pcase ',format ('hwp "Line 1") ('word "the") (_ "서울")))
                 (hits (office-reader-backend-search ',format office-reader--doc query nil 50)))
            (skip-unless hits)
            (office-reader-occur query)
            (should (get-buffer (format "*Occur: %s*" (buffer-name))))
            (office-reader-search-next)
            (should (= (car (car hits)) (office-reader-current-page)))
            (when (and (cdr hits) (plist-get (alist-get ',format orv-ids) :search-next))
              (orv-press-as ',format :search-next)
              (should (= (car (cadr hits)) (office-reader-current-page)))
              (orv-press-as ',format :search-prev)
              (should (= (car (car hits)) (office-reader-current-page)))))))
      (ert-deftest ,(intern (format "orv-feature/%s/menus/should-offer-context-menu-tool-strip-and-ribbon" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format)
          (orv-keys "C-x C-q")
          (should (office-reader-commands-entries ',format))
          (should (stringp (office-reader-commands-tool-strip)))
          (should (> (length (office-reader-commands-tool-strip)) 5))
          (should (keymapp (key-binding [menu-bar office-reader])))
          (when (require 'transient nil t)
            (should (office-reader-commands-transient ',format)))
          (should (commandp (key-binding (kbd "C-c .")))))))
   t))
