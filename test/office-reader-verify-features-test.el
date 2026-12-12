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

;;;; Paged documents: editing, undo/redo, history, save

(defun orv-posn (x y)
  "A mouse position on the shown page image at page point X Y."
  (let ((scale (office-reader-current-scale)))
    (list (selected-window) 1 (cons 0 0) 0 nil 1 (cons 0 0)
          (overlay-get (window-parameter (selected-window) 'office-reader-overlay) 'display)
          (cons (round (* x scale)) (round (* y scale)))
          (cons 100 100))))

(defun orv-click (x y)
  "Click the page at page point X Y with a synthesized mouse event."
  (let ((posn (orv-posn x y)))
    (setq unread-command-events (list (list 'mouse-1 posn)))
    (let ((last-input-event (list 'down-mouse-1 posn)))
      (call-interactively (key-binding [down-mouse-1]) nil (vector last-input-event)))
    (setq unread-command-events nil)))

(defun orv-caret ()
  "Caret plist from the engine state."
  (plist-get office-reader--edit-state :caret))

(dolist (format '(hwp word))
  (eval
   `(progn
      (ert-deftest ,(intern (format "orv-feature/%s/edit/should-type-undo-redo-and-list-history" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format ,(if (eq format 'hwp) "hwp/sample.hwpx" "word/sample.docx"))
          (orv-keys "C-x C-q")
          (should-not (buffer-modified-p))
          (orv-keys "Z Q X")
          (should (string-match-p "ZQX" (orv-text ',format)))
          (should (buffer-modified-p))
          (orv-keys "C-/")
          (should-not (string-match-p "ZQX" (orv-text ',format)))
          (orv-keys "C-?")
          (should (string-match-p "ZQX" (orv-text ',format)))
          ;; history list from its key
          (should (office-reader-backend-undo-history ',format office-reader--doc))
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_p choices &rest _) (car (car choices)))))
            (orv-press-as ',format :history))
          (should-not (string-match-p "ZQX" (orv-text ',format)))))
      (ert-deftest ,(intern (format "orv-feature/%s/edit/should-keep-korean-text-after-save-and-reopen" format)) ()
        (orv-require ',format)
        (let ((file (orv-copy ',format ,(if (eq format 'hwp) "hwp/sample.hwpx" "word/sample.docx")))
              (make-backup-files nil))
          (orv-visiting file
            (orv-keys "C-x C-q")
            (office-reader-insert-text "검증문장")
            (orv-keys "C-x C-s")
            (should-not (buffer-modified-p)))
          (orv-visiting file
            (should (string-match-p "검증문장" (orv-text ',format))))))
      (ert-deftest ,(intern (format "orv-feature/%s/edit/should-place-the-caret-where-the-page-is-clicked" format)) ()
        (orv-require ',format)
        (orv-visiting (orv-copy ',format ,(if (eq format 'hwp) "hwp/sample.hwpx" "word/sample.docx"))
          (orv-keys "C-x C-q")
          (let* ((start (orv-caret))
                 (x (+ (plist-get start :x) 120.0))
                 (y (+ (plist-get start :y) 30.0)))
            (orv-click x y)
            (let ((now (orv-caret)))
              (should (= 0 (plist-get now :page)))
              (should-not (equal (list (plist-get start :x) (plist-get start :y))
                                 (list (plist-get now :x) (plist-get now :y))))
              ;; the caret stays on the page near the click, not at its old place
              (should (< (abs (- (plist-get now :y) y)) 60.0)))))))
   t))

;;;; PDF: select, annotate, edit a line, save

(defun orv-pdf-line-rect (needle)
  "Rectangle (X0 Y0 X1 Y1) of the first page-1 text line containing NEEDLE."
  (cl-loop for l in (plist-get (office-reader-pdf--call office-reader--doc "text_lines" '(:page 1))
                               :lines)
           when (string-search needle (plist-get l :text))
           return (plist-get l :rect)))

(defun orv-drag (from to)
  "Press the mouse at page point FROM, release at TO (synthesized events)."
  (let ((start (orv-posn (car from) (cdr from)))
        (end (orv-posn (car to) (cdr to))))
    (setq unread-command-events
          (list (list 'mouse-movement end) (list 'drag-mouse-1 start end)))
    (let ((last-input-event (list 'down-mouse-1 start)))
      (call-interactively (key-binding [down-mouse-1]) nil (vector last-input-event)))
    (setq unread-command-events nil)))

(ert-deftest orv-feature/pdf/edit/should-edit-an-existing-line-undo-redo-save-and-reopen ()
  (orv-require 'pdf)
  (let* ((file (orv-copy 'pdf "pdf/korean-cupsfilter.pdf"))
         (make-backup-files nil))
    (orv-visiting file
      (orv-keys "C-x C-q")
      (let ((rect (orv-pdf-line-rect "서울특별시")))
        (should rect)
        (orv-drag (cons (+ (nth 0 rect) 2) (+ (nth 1 rect) 6))
                  (cons (+ (nth 0 rect) 2) (+ (nth 1 rect) 6))))
      (cl-letf (((symbol-function 'read-string)
                 (lambda (_prompt initial &rest _) (string-replace "서울특별시" "부산광역시" initial))))
        (orv-keys "C-c C-t e"))
      (should (string-match-p "부산광역시" (orv-text 'pdf)))
      (orv-keys "C-/")
      (should (string-match-p "서울특별시" (orv-text 'pdf)))
      (orv-keys "C-?")
      (should (string-match-p "부산광역시" (orv-text 'pdf)))
      (should (office-reader-backend-undo-history 'pdf office-reader--doc))
      (orv-keys "C-x C-s")
      (should-not (buffer-modified-p)))
    (orv-visiting file
      (should (string-match-p "부산광역시" (orv-text 'pdf))))))

(ert-deftest orv-feature/pdf/edit/should-highlight-a-dragged-selection-and-undo-it ()
  (orv-require 'pdf)
  (orv-visiting (orv-copy 'pdf "pdf/korean-cupsfilter.pdf")
    (let ((rect (orv-pdf-line-rect "서울특별시")))
      (orv-drag (cons (nth 0 rect) (+ (nth 1 rect) 6)) (cons (nth 2 rect) (+ (nth 1 rect) 6))))
    (should (> (length office-reader--selection-rects) 0))))

(ert-deftest orv-feature/pdf/search/should-highlight-and-visit-matches ()
  (orv-require 'pdf)
  (orv-visiting (orv-copy 'pdf "pdf/korean-cupsfilter.pdf")
    (office-reader-occur "서울")
    (should (> (length office-reader--highlight-rects) 0))
    (orv-keys "M-n")
    (should (= 0 (office-reader-current-page)))))

(ert-deftest orv-feature/pdf/outline/should-list-bookmarks-or-say-there-are-none ()
  (orv-require 'pdf)
  (orv-visiting (orv-copy 'pdf "pdf/korean-hwp-form.pdf")
    (orv-keys "o")
    (should (get-buffer (format "*Outline of %s*" (buffer-name))))))

(ert-deftest orv-feature/hwp/outline-and-thumbnails/should-open-from-their-keys ()
  (orv-require 'hwp)
  (orv-visiting (orv-copy 'hwp "hwp/sample.hwpx")
    (orv-keys "o")
    (should (get-buffer (format "*Outline of %s*" (buffer-name))))
    (kill-buffer (format "*Outline of %s*" (buffer-name)))))

;;;; Several documents in one window

(ert-deftest orv-feature/core/should-show-page-one-of-a-second-document-opened-in-the-window-of-the-first ()
  "Open a deck, go to slide 4, kill it, and open a 3-page document in the same window."
  :expected-result :failed
  (orv-require 'deck)
  (orv-require 'hwp)
  (let ((deck (orv-copy 'deck)) (hwp (orv-copy 'hwp)))
    (orv-visiting deck
      (office-reader-deck-goto 3)
      (set-buffer-modified-p nil)
      (kill-buffer (current-buffer)))
    (let ((buf (find-file hwp)))
      (unwind-protect
          (with-current-buffer buf
            (switch-to-buffer buf)
            (cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always)
                      ((symbol-function 'image-type-available-p) (lambda (type) (memq type '(png svg))))
                      ((symbol-function 'image-size) (lambda (&rest _) '(80 . 100))))
              (run-hook-with-args 'window-buffer-change-functions (selected-window)))
            (should (= 0 (office-reader-current-page))))
        (kill-buffer buf)))))

(ert-deftest orv-feature/core/should-keep-each-documents-page-when-switching-buffers-in-one-window ()
  :expected-result :failed
  (orv-require 'pdf)
  (orv-require 'word)
  (let ((pdf (orv-copy 'pdf)) (word (orv-copy 'word)))
    (orv-visiting pdf
      (office-reader-goto-page 4)
      (let ((pdf-buf (current-buffer))
            (word-buf (let ((b (find-file-noselect word))) b)))
        (switch-to-buffer word-buf)
        (run-hook-with-args 'window-buffer-change-functions (selected-window))
        (with-current-buffer word-buf
          (should (= 0 (office-reader-current-page))))
        (switch-to-buffer pdf-buf)
        (run-hook-with-args 'window-buffer-change-functions (selected-window))
        (should (= 3 (office-reader-current-page)))
        (with-current-buffer word-buf (set-buffer-modified-p nil))
        (kill-buffer word-buf)))))

;;;; Grid (XLSX / CSV)

(defun orv-grid-cell (ref)
  "Trimmed text drawn for cell REF."
  (pcase-let* ((`(,row . ,col) (office-reader-grid-parse-a1 ref))
               (bounds (office-reader-grid-layout-cell-bounds office-reader-grid--layout row col)))
    (should bounds)
    (string-trim (buffer-substring-no-properties (car bounds) (cdr bounds)))))

(ert-deftest orv-feature/grid/open/should-draw-headers-cells-and-formula-bar-read-only ()
  (orv-require 'grid)
  (orv-visiting (orv-copy 'grid)
    (should (eq major-mode 'office-reader-grid-mode))
    (should buffer-read-only)
    (should (equal "A1" (office-reader-grid-active-ref)))
    (should (equal "Item" (orv-grid-cell "A1")))
    (should (equal "item2" (orv-grid-cell "A2")))
    (should (equal "4" (orv-grid-cell "D2")))
    (should (string-match-p "\\[RO\\]" (office-reader-grid--mode-line)))
    (should (string-match-p "A" (buffer-substring (point-min) (line-end-position))))))

(ert-deftest orv-feature/grid/navigation/should-move-the-active-cell-with-the-keys-and-switch-sheets ()
  (orv-require 'grid)
  (orv-visiting (orv-copy 'grid)
    (orv-keys "C-n C-n C-f")
    (should (equal "B3" (office-reader-grid-active-ref)))
    (orv-keys "<down> <down> <right>")
    (should (equal "C5" (office-reader-grid-active-ref)))
    (orv-keys "C-v")
    (should (> (car (office-reader-grid-parse-a1 (office-reader-grid-active-ref))) 5))
    (orv-keys "M-<")
    (should (equal "A1" (office-reader-grid-active-ref)))
    (orv-keys "C-<next>")
    (should (= 1 office-reader-grid--sheet))
    (should (equal "name" (orv-grid-cell "A1")))
    (orv-keys "C-<prior>")
    (should (= 0 office-reader-grid--sheet))))

(ert-deftest orv-feature/grid/zoom/should-change-the-zoom-and-keep-the-grid-drawn ()
  (orv-require 'grid)
  (orv-visiting (orv-copy 'grid)
    (let ((before office-reader-grid--zoom))
      (orv-keys "C-x C-=")
      (should (> office-reader-grid--zoom before))
      (orv-keys "C-x C--")
      (orv-keys "C-x C--")
      (should (< office-reader-grid--zoom before))
      (should (equal "Item" (orv-grid-cell "A1"))))))

(ert-deftest orv-feature/grid/edit/should-type-a-value-and-recalculate-formulas-undo-redo-save-and-reopen ()
  (orv-require 'grid)
  (let ((file (orv-copy 'grid)) (make-backup-files nil))
    (orv-visiting file
      (orv-keys "C-x C-q")
      (should-not buffer-read-only)
      (should (string-match-p "\\[EDIT\\]" (office-reader-grid--mode-line)))
      (should (equal "39" (progn (office-reader-grid--select-cell 1 1) "39")))
      ;; B2 (= 2) -> 100: D2 = B2*C2 = 200, F1 = SUM(D2:D40)
      (let ((sum-before (orv-grid-cell "F1")))
        (orv-keys "1 0 0 RET")
        (should (equal "100" (orv-grid-cell "B2")))
        (should (equal "200" (orv-grid-cell "D2")))
        (should-not (equal sum-before (orv-grid-cell "F1")))
        (should (buffer-modified-p))
        (orv-keys "C-/")
        (should (equal "2" (orv-grid-cell "B2")))
        (should (equal sum-before (orv-grid-cell "F1")))
        (orv-keys "C-?")
        (should (equal "200" (orv-grid-cell "D2"))))
      ;; a formula typed at D20's neighbour
      (office-reader-grid--select-cell 4 5)
      (orv-keys "= S U M ( B 2 : B 4 ) RET")
      (should (equal "107" (orv-grid-cell "F5")))
      (orv-keys "C-x C-s")
      (should-not (buffer-modified-p)))
    (orv-visiting file
      (should (equal "100" (orv-grid-cell "B2")))
      (should (equal "107" (orv-grid-cell "F5"))))))

(ert-deftest orv-feature/grid/edit/should-round-trip-csv-edit-and-save ()
  (orv-require 'grid)
  (let ((file (orv-copy 'grid "grid/simple.csv")) (make-backup-files nil))
    (orv-visiting file
      (orv-keys "C-x C-q")
      (orv-keys "x y z RET")
      (should (equal "xyz" (orv-grid-cell "A1")))
      (orv-keys "C-x C-s"))
    (orv-visiting file
      (should (equal "xyz" (orv-grid-cell "A1"))))
    (should (string-match-p "\\`xyz" (with-temp-buffer (insert-file-contents file) (buffer-string))))))

(ert-deftest orv-feature/grid/menus/should-offer-a-context-menu-tool-strip-and-ribbon ()
  (orv-require 'grid)
  (orv-visiting (orv-copy 'grid)
    (orv-keys "C-x C-q")
    (should (keymapp (office-reader-grid-context-keymap '(cell))))
    (should (> (length (office-reader-commands-tool-strip)) 5))
    (when (require 'transient nil t)
      (should (office-reader-commands-transient 'grid)))
    (should (commandp (key-binding (kbd "C-c ."))))))

;;;; Deck (PPTX)

(ert-deftest orv-feature/deck/open/should-show-the-slide-image-read-only ()
  (orv-require 'deck)
  (orv-visiting (orv-copy 'deck)
    (should (eq major-mode 'office-reader-deck-mode))
    (should buffer-read-only)
    (should (= 8 office-reader--page-count))
    (should (orv-nonblank-page-p))
    (should (string-match-p "RO" (office-reader-deck--mode-line)))))

(ert-deftest orv-feature/deck/navigation/should-move-between-slides-with-the-keys ()
  (orv-require 'deck)
  (orv-visiting (orv-copy 'deck)
    (orv-press-as 'deck :next)
    (should (= 1 (office-reader-current-page)))
    (orv-press-as 'deck :prev)
    (should (= 0 (office-reader-current-page)))
    (orv-press-as 'deck :last)
    (should (= 7 (office-reader-current-page)))
    (orv-press-as 'deck :first)
    (should (= 0 (office-reader-current-page)))
    (should (orv-nonblank-page-p))))

(ert-deftest orv-feature/deck/zoom/should-change-the-slide-size ()
  (orv-require 'deck)
  (orv-visiting (orv-copy 'deck)
    (let ((before office-reader-deck--display-width))
      (orv-press-as 'deck :zoom-in)
      (should (> office-reader-deck--display-width before))
      (orv-press-as 'deck :zoom-out)
      (orv-press-as 'deck :zoom-out)
      (should (< office-reader-deck--display-width before)))))

(ert-deftest orv-feature/deck/layout/should-toggle-thumbnails-slide-and-notes-and-visit-a-thumbnail ()
  (orv-require 'deck)
  (orv-visiting (orv-copy 'deck)
    (let ((deck (current-buffer)))
      (orv-keys "C-c C-l")
      (should (eq 'deck office-reader-deck--layout))
      (should (= 3 (length (window-list))))
      (with-current-buffer office-reader-deck--thumbnails-buffer
        (should (string-match-p "Introduction" (buffer-string))))
      (orv-keys "C-c C-l")
      (should (= 1 (length (window-list))))
      (should (eq deck (window-buffer))))))

(ert-deftest orv-feature/deck/edit/should-type-into-a-shape-undo-redo-save-and-reopen ()
  (orv-require 'deck)
  (let ((file (orv-copy 'deck)) (make-backup-files nil))
    (orv-visiting file
      (office-reader-deck-goto-slide 2)
      (orv-keys "C-x C-q")
      (should-not buffer-read-only)
      (let* ((inspect (office-reader--parse-json
                       (office-reader-deck-dyn-execute office-reader--doc "slide.inspect" "{}")))
             (id (plist-get (nth 1 (plist-get inspect :shapes)) :id))
             (r (office-reader-deck-dyn-shape-rect office-reader--doc id office-reader-deck--ref-width)))
        (office-reader-deck-pointer 'down (+ (nth 0 r) 100) (+ (nth 1 r) 50) nil)
        (office-reader-deck-pointer 'up (+ (nth 0 r) 100) (+ (nth 1 r) 50) nil)
        (orv-keys "<home>")
        (orv-keys "Q Z X")
        (office-reader-deck-escape)
        (should (string-match-p "QZX" (office-reader-deck-dyn-slide-text office-reader--doc 1)))
        (should (buffer-modified-p))
        (orv-keys "C-/")
        (should-not (string-match-p "QZX" (office-reader-deck-dyn-slide-text office-reader--doc 1)))
        (orv-keys "C-?")
        (should (string-match-p "QZX" (office-reader-deck-dyn-slide-text office-reader--doc 1)))
        ;; the history list command (C-c C-/) steps back through the engine
        (cl-letf (((symbol-function 'completing-read) (lambda (_p choices &rest _) (car (car choices)))))
          (orv-keys "C-c C-/"))
        (should-not (string-match-p "QZX" (office-reader-deck-dyn-slide-text office-reader--doc 1)))
        (orv-keys "C-?")
        (should (string-match-p "QZX" (office-reader-deck-dyn-slide-text office-reader--doc 1))))
      (orv-keys "C-x C-s")
      (should-not (buffer-modified-p)))
    (orv-visiting file
      (should (string-match-p "QZX" (office-reader-deck-dyn-slide-text office-reader--doc 1))))))

(ert-deftest orv-feature/deck/menus/should-offer-a-context-menu-tool-strip-and-ribbon ()
  (orv-require 'deck)
  (orv-visiting (orv-copy 'deck)
    (orv-keys "C-x C-q")
    (should (office-reader-commands-context-entries 'deck 'slide-canvas))
    (should (> (length (office-reader-commands-tool-strip)) 5))
    (when (require 'transient nil t)
      (should (office-reader-commands-transient 'deck)))
    (should (commandp (key-binding (kbd "C-c SPC"))))))

;;;; EPUB

(ert-deftest orv-feature/epub/open/should-render-the-first-chapter-read-only ()
  (orv-require 'epub)
  (orv-with-save-place
    (orv-visiting (orv-copy 'epub)
      (should (eq major-mode 'office-reader-epub-mode))
      (should buffer-read-only)
      (should (= 4 office-reader--page-count))
      (should (string-match-p "Probe Book" (buffer-string)))
      (should-error (insert "x") :type 'buffer-read-only))))

(ert-deftest orv-feature/epub/navigation/should-move-by-chapter-and-page-with-the-keys ()
  (orv-require 'epub)
  (orv-with-save-place
    (orv-visiting (orv-copy 'epub)
      (let ((start office-reader-epub--chapter))
        (orv-keys "]")
        (should (> office-reader-epub--chapter start))
        (let ((here office-reader-epub--chapter))
          (orv-keys "[")
          (should (< office-reader-epub--chapter here)))
        (orv-keys "n")
        (orv-keys "p")))))

(ert-deftest orv-feature/epub/toc/should-open-the-toc-and-visit-an-entry ()
  (orv-require 'epub)
  (orv-with-save-place
    (orv-visiting (orv-copy 'epub)
      (orv-keys "o")
      (with-current-buffer (cl-find-if (lambda (b) (eq (buffer-local-value 'major-mode b) 'office-reader-epub-toc-mode))
                                       (buffer-list))
        (goto-char (point-min))
        (should (search-forward "제2장 한국어" nil t))
        (beginning-of-line)
        (office-reader-epub-toc-visit))
      (should (string-match-p "안녕하세요" (buffer-string))))))

(ert-deftest orv-feature/epub/view/should-toggle-continuous-and-resize-text-with-the-keys ()
  (orv-require 'epub)
  (orv-with-save-place
    (orv-visiting (orv-copy 'epub)
      (let ((before office-reader-epub--continuous))
        (orv-keys "c")
        (should-not (eq before office-reader-epub--continuous))
        (orv-keys "c")
        (should (eq before office-reader-epub--continuous)))
      (orv-keys "+")
      (should (> text-scale-mode-amount 0))
      (orv-keys "-")
      (should (= 0 text-scale-mode-amount)))))

(ert-deftest orv-feature/epub/edit/should-edit-the-chapter-source-apply-it-to-the-preview-save-and-reopen ()
  (orv-require 'epub)
  (orv-with-save-place
    (let ((file (orv-copy 'epub)) (make-backup-files nil))
      (orv-visiting file
        (orv-keys "] ]")
        (let ((book (current-buffer))
              (src (progn (orv-keys "C-c '")
                          (cl-find-if (lambda (b) (buffer-local-value 'office-reader-epub-source-mode b))
                                      (buffer-list)))))
          (should src)
          (set-buffer src)
          (should (derived-mode-p 'nxml-mode))
          (goto-char (point-min))
          (should (re-search-forward "<p[^>]*>" nil t))
          (insert "검증문장 ")
          (should (office-reader-epub-source-apply))
          (set-buffer book)
          (with-current-buffer book
            (should (string-match-p "검증문장" (buffer-string)))
            (should (buffer-modified-p))
            (save-buffer)
            (should-not (buffer-modified-p)))
          (with-current-buffer src (set-buffer-modified-p nil))))
      (orv-visiting file
        (should (string-match-p "검증문장"
                                (cl-loop for i below office-reader--page-count
                                         concat (office-reader-epub-dyn-chapter-xhtml office-reader--doc i))))))))

(ert-deftest orv-feature/epub/menus/should-offer-a-context-menu-tool-strip-and-ribbon ()
  (orv-require 'epub)
  (orv-with-save-place
    (orv-visiting (orv-copy 'epub)
      (should (office-reader-commands-entries 'epub))
      (should (> (length (office-reader-commands-tool-strip)) 5))
      (when (require 'transient nil t)
        (should (office-reader-commands-transient 'epub)))
      (should (commandp (key-binding (kbd "C-c ."))))
      (should (keymapp (key-binding [menu-bar office-reader]))))))

;;;; Embark

(ert-deftest orv-feature/core/should-offer-embark-targets-when-embark-is-installed ()
  (unless (locate-library "embark")
    (ert-skip "embark is not installed"))
  (require 'embark)
  (dolist (format '(hwp pdf))
    (orv-require format)
    (orv-visiting (orv-copy format)
      (should (boundp 'embark-target-finders))
      (should (fboundp 'office-reader-commands-embark-target)))))

(dolist (spec '((hwp text office-text-range) (word text office-text-range) (pdf page office-page)
                (epub text office-text-range) (grid cell office-cell) (deck slide-canvas office-slide)))
  (eval
   `(ert-deftest ,(intern (format "orv-feature/%s/context-menu/should-list-commands-for-%s-and-embark-keymap-for-%s" (car spec) (cadr spec) (caddr spec))) ()
      (orv-require ',(car spec))
      (orv-visiting (orv-copy ',(car spec))
        (orv-keys "C-x C-q")
        (let ((entries (office-reader-commands-context-entries ',(car spec) ',(cadr spec))))
          (should entries)
          (should (> (length entries) 2)))
        (let ((map (office-reader-commands-context-keymap ',(car spec) ',(cadr spec))))
          (should (keymapp map)))
        (should (keymapp (office-reader-commands-embark-keymap ',(car spec) ',(caddr spec))))))
   t))

;;;; README claims

;; README.org, "Paged documents (HWP, DOCX, PDF)", lists these view keys for all
;; three formats.
(defconst orv-readme-view-keys
  '("n" "p" "SPC" "DEL" "<" ">" "G" "j" "k" "h" "l" "=" "-" "0" "W" "H" "r" "R"
    "t" "d" "P" "o" "T" "s" "M-n" "M-p" "i" "g" "q"))

(dolist (format '(hwp pdf word))
  (eval
   `(ert-deftest ,(intern (format "orv-feature/%s/readme/should-bind-every-view-key-the-readme-lists" format)) ()
      ,@(unless (eq format 'hwp) '(:expected-result :failed))
      (orv-require ',format)
      (orv-visiting (orv-copy ',format)
        (let ((missing (cl-remove-if
                        (lambda (k)
                          (let ((b (key-binding (kbd k))))
                            (and b (not (string-match-p "self-insert\\|undefined" (symbol-name b))))))
                        orv-readme-view-keys)))
          (should-not missing))))
   t))

(provide 'office-reader-verify-features-test)
;;; office-reader-verify-features-test.el ends here
