;;; office-reader-deck-test.el --- PPTX deck mode tests  -*- lexical-binding: t; -*-

;; Drives `office-reader-deck-mode' through `find-file' on
;; test/fixtures/deck: read-only on open, the slide image, slide
;; navigation, the deck layout (thumbnails, slide, notes), editing through
;; pointer gestures, typing and keys, notes, slide reordering, undo/redo,
;; the slide show and saving.  Module tests skip when `office-reader-deck-dyn'
;; is not built, unless OFFICE_READER_REQUIRE_MODULES lists "deck" (CI).
;; old-talk.pps comes from deckcraft's tests (MIT/Apache-2.0).

(require 'ert)
(require 'cl-lib)
(require 'office-reader-deck)

(defconst ordk-test--fixtures
  (expand-file-name "fixtures/deck/" (file-name-directory (or load-file-name buffer-file-name))))

(defun ordk-test--require-module ()
  "Load the deck module, or skip unless OFFICE_READER_REQUIRE_MODULES lists deck."
  (let ((ready (or (featurep 'office-reader-deck-dyn) (office-reader-module-path 'deck))))
    (if (member "deck" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                     "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-deck-dyn is not built")))
    (office-reader-require-module 'deck)))

(defun ordk-test--copy (name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "ordk-test" t)))
    (copy-file (expand-file-name name ordk-test--fixtures) (expand-file-name name dir))
    (expand-file-name name dir)))

(defmacro ordk-test--visiting (file &rest body)
  "Visit FILE in a single window, run BODY in its buffer, then kill it."
  (declare (indent 1))
  `(progn
     (delete-other-windows)
     (let* ((large-file-warning-threshold nil) ; never wait at the large-file prompt
            (buf (find-file ,file)))
       (unwind-protect
           (with-current-buffer buf ,@body)
         (when (buffer-live-p buf)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))
         (delete-other-windows)))))

(defun ordk-test--body-shape ()
  "Id of the body placeholder of the current slide."
  (let ((inspect (office-reader--parse-json
                  (office-reader-deck-dyn-execute office-reader--doc "slide.inspect" "{}"))))
    (plist-get (nth 1 (plist-get inspect :shapes)) :id)))

(defun ordk-test--rect (id)
  "Box (X Y W H) of shape ID in reference pixels."
  (office-reader-deck-dyn-shape-rect office-reader--doc id office-reader-deck--ref-width))

;;;; Without the module

(defun ordk-test--ui-ids ()
  "Every non-hidden ui.* id of command-map/deck.eld."
  (cl-loop for row in (office-reader-command-map-rows 'deck)
           for id = (plist-get row :id)
           when (and (string-prefix-p "ui." id) (not (plist-get row :hidden)))
           collect id))

(ert-deftest ordk-every-ui-id-is-a-real-command ()
  (let ((ids (ordk-test--ui-ids)))
    (should (> (length ids) 35))
    (should-not (cl-remove-if (lambda (id) (office-reader-commands-ui-command 'deck id)) ids))
    (dolist (id ids)
      (should-not (string-match-p "/ui\\." (symbol-name
                                            (office-reader-commands-command-for 'deck id)))))))

(ert-deftest ordk-show-keymap-comes-from-the-show-layer ()
  (let ((map (office-reader-deck-show-keymap)))
    (should (eq (keymap-lookup map "SPC") #'office-reader-deck-show-next))
    (should (eq (keymap-lookup map "<left>") #'office-reader-deck-show-prev))
    (should (eq (keymap-lookup map "7") #'office-reader-deck-show-goto))
    (should (eq (keymap-lookup map "b") #'office-reader-deck-show-black))
    (should (eq (keymap-lookup map "W") #'office-reader-deck-show-white))
    (should (eq (keymap-lookup map "<escape>") #'office-reader-deck-show-end))))

(ert-deftest ordk-edit-keymap-types-text-and-sends-keys ()
  (let ((edit (cdr (office-reader-commands-setup-buffer 'deck))))
    (office-reader-deck--prepare-keymaps (car (office-reader-commands-setup-buffer 'deck)) edit)
    (should (eq (keymap-lookup edit "<remap> <self-insert-command>") #'office-reader-deck-self-insert))
    (should (eq (keymap-lookup edit "<down-mouse-1>") #'office-reader-deck-mouse-down))
    (should (eq (keymap-lookup edit "RET") #'office-reader-deck-newline))
    (should (eq (keymap-lookup edit "<tab>") #'office-reader-deck-select-next-shape))))

(ert-deftest ordk-overlay-svg-draws-selection-and-caret ()
  (let ((svg (office-reader-deck-overlay-svg "PNGDATA" 200 100 0.5
                                             '((10 20 100 40)) '(30 22 30 40))))
    (should (string-match-p "class=\"selection\"" svg))
    (should (string-match-p "x=\"5.0\" y=\"10.0\" width=\"50.0\" height=\"20.0\"" svg))
    (should (string-match-p "class=\"caret\" x1=\"15.0\" y1=\"11.0\" x2=\"15.0\" y2=\"20.0\"" svg))))

;;;; With the module

(ert-deftest ordk-opens-read-only-with-slide-image ()
  (ordk-test--require-module)
  (cl-letf (((symbol-function 'office-reader--can-display-images-p) #'always))
    (ordk-test--visiting (ordk-test--copy "sample.pptx")
      (should (eq major-mode 'office-reader-deck-mode))
      (should buffer-read-only)
      (should (= 8 office-reader--page-count))
      (let ((img (get-text-property (point-min) 'display)))
        (should (eq (car img) 'image))
        (should (eq (plist-get (cdr img) :type) 'png))
        (should (string-prefix-p "\211PNG" (plist-get (cdr img) :data))))
      (office-reader-deck-next-slide)
      (should (= 1 (office-reader-deck-current-slide)))
      (should (= 1 (office-reader-deck-dyn-current-slide office-reader--doc)))
      (office-reader-deck-last-slide)
      (should (= 7 (office-reader-deck-current-slide)))
      (office-reader-deck-goto-slide 3)
      (should (= 2 (office-reader-deck-current-slide)))
      (should-not (buffer-modified-p))
      (should-error (office-reader-deck-self-insert 1) :type 'user-error))))

(ert-deftest ordk-text-view-without-images ()
  (ordk-test--require-module)
  (ordk-test--visiting (ordk-test--copy "sample.pptx")
    (should (string-match-p "Northern Lights" (buffer-string)))
    (office-reader-deck-next-slide)
    (should (string-match-p "What we'll cover" (buffer-string)))))

(ert-deftest ordk-layout-toggle-shows-thumbnails-slide-and-notes ()
  (ordk-test--require-module)
  (ordk-test--visiting (ordk-test--copy "sample.pptx")
    (let ((deck (current-buffer)))
      (office-reader-deck-toggle-layout)
      (should (eq office-reader-deck--layout 'deck))
      (should (= 3 (length (window-list))))
      (let ((thumbs (window-buffer (get-buffer-window office-reader-deck--thumbnails-buffer)))
            (notes (get-buffer-window office-reader-deck--notes-buffer)))
        (should notes)
        (with-current-buffer thumbs
          (should (eq major-mode 'office-reader-deck-thumbnails-mode))
          (should (string-match-p "Introduction" (buffer-string)))
          (should (string-match-p "In the Field" (buffer-string)))
          (goto-char (point-min))
          (text-property-search-forward 'office-reader-deck-slide 4 #'eql)
          (backward-char)
          (office-reader-deck-thumbnails-visit))
        (should (= 4 (with-current-buffer deck (office-reader-deck-current-slide))))
        (with-current-buffer office-reader-deck--notes-buffer
          (should buffer-read-only)
          (should (equal (buffer-string)
                         (office-reader-deck-dyn-notes (buffer-local-value 'office-reader--doc deck) 4)))))
      (office-reader-deck-toggle-layout)
      (should (= 1 (length (window-list))))
      (should (eq (window-buffer) deck)))))

(ert-deftest ordk-initial-view-deck-applies-when-shown ()
  (ordk-test--require-module)
  (let ((office-reader-deck-initial-view 'deck))
    (ordk-test--visiting (ordk-test--copy "sample.pptx")
      (should (eq office-reader-deck--layout 'deck))
      (office-reader-deck--window-buffer-change (selected-window))
      (should (= 3 (length (window-list)))))))

(ert-deftest ordk-pointer-drag-moves-shape-and-typing-edits-text ()
  (ordk-test--require-module)
  (let ((file (ordk-test--copy "sample.pptx")))
    (ordk-test--visiting file
      (office-reader-deck-goto-slide 2)
      (office-reader-toggle-read-only)
      (should-not buffer-read-only)
      (let* ((id (ordk-test--body-shape))
             (before (ordk-test--rect id))
             (x (+ (nth 0 before) 3))
             (y (+ (nth 1 before) (/ (nth 3 before) 2.0))))
        (office-reader-deck-pointer 'down x y nil)
        (office-reader-deck-pointer 'drag (+ x 40) (+ y 16) nil)
        (office-reader-deck-pointer 'up (+ x 40) (+ y 16) nil)
        (let ((after (ordk-test--rect id)))
          (should (< (abs (- (nth 0 after) (nth 0 before) 40)) 1.5))
          (should (< (abs (- (nth 1 after) (nth 1 before) 16)) 1.5)))
        (should (buffer-modified-p))
        (should (eq 'placeholder (office-reader-deck-context-target-at nil)))
        (office-reader-deck-undo)
        (should (equal before (ordk-test--rect id)))
        (should-not (buffer-modified-p))
        (office-reader-deck-redo)
        (should-not (equal before (ordk-test--rect id)))
        (office-reader-deck-undo)
        ;; Click into the body text, type Korean at the line start, leave text editing.
        (let ((r (ordk-test--rect id)))
          (office-reader-deck-pointer 'down (+ (nth 0 r) 100) (+ (nth 1 r) 50) nil)
          (office-reader-deck-pointer 'up (+ (nth 0 r) 100) (+ (nth 1 r) 50) nil))
        (should (= 4 (length (office-reader-deck--caret-rect))))
        (should (eq 'text-in-shape (office-reader-deck-context-target-at nil)))
        (office-reader-deck-key "Home")
        (let ((last-command-event ?가))
          (office-reader-deck-self-insert 1))
        (office-reader-deck-type "나 ERT ")
        (office-reader-deck-escape)
        (should (string-match-p "가나 ERT " (office-reader-deck-dyn-slide-text office-reader--doc 1)))
        (should (string-match-p "class=\"caret\""
                                (progn (office-reader-deck-pointer 'down (+ (nth 0 before) 100)
                                                                   (+ (nth 1 before) 50) nil)
                                       (office-reader-deck-pointer 'up (+ (nth 0 before) 100)
                                                                   (+ (nth 1 before) 50) nil)
                                       (office-reader-deck-overlay-svg
                                        "X" 10 10 1.0 nil (office-reader-deck--caret-rect)))))
        (office-reader-deck-escape)
        (office-reader-deck-escape)
        (should (eq 'slide-canvas (office-reader-deck-context-target-at nil))))
      (save-buffer)
      (should-not (buffer-modified-p)))
    (ordk-test--visiting file
      (should (string-match-p "가나 ERT " (office-reader-deck-dyn-slide-text office-reader--doc 1))))))

(ert-deftest ordk-tab-selects-shapes-and-arrows-nudge ()
  (ordk-test--require-module)
  (ordk-test--visiting (ordk-test--copy "sample.pptx")
    (office-reader-deck-goto-slide 2)
    (office-reader-toggle-read-only)
    (office-reader-deck-select-next-shape)
    (let* ((id (aref (plist-get (office-reader-deck-dyn-selection office-reader--doc) :shapes) 0))
           (before (ordk-test--rect id)))
      (office-reader-deck-nudge-right)
      (office-reader-deck-nudge-fine-down)
      (let ((after (ordk-test--rect id)))
        (should (> (nth 0 after) (nth 0 before)))
        (should (> (nth 1 after) (nth 1 before)))
        (should (< (- (nth 1 after) (nth 1 before)) (- (nth 0 after) (nth 0 before))))))
    (office-reader-deck-select-next-shape)
    (should (= 1 (length (plist-get (office-reader-deck-dyn-selection office-reader--doc) :shapes))))
    (office-reader-deck-next-placeholder)
    (should (plist-get (office-reader-deck-dyn-selection office-reader--doc) :text))))

(ert-deftest ordk-notes-edit-and-thumbnail-reorder-save ()
  (ordk-test--require-module)
  (let ((file (ordk-test--copy "sample.pptx")))
    (ordk-test--visiting file
      (let ((deck (current-buffer))
            (title-3 (car (split-string (office-reader-deck-dyn-slide-text office-reader--doc 3) "\n"))))
        (office-reader-deck-toggle-layout)
        (office-reader-deck-goto-slide 3)
        (with-current-buffer office-reader-deck--notes-buffer
          (should-error (insert "x") :type 'buffer-read-only))
        (office-reader-toggle-read-only)
        (with-current-buffer office-reader-deck--notes-buffer
          (should-not buffer-read-only)
          (erase-buffer)
          (insert "발표자 메모 ERT"))
        (should (equal "발표자 메모 ERT" (office-reader-deck-dyn-notes office-reader--doc 2)))
        (should (buffer-modified-p))
        (with-current-buffer office-reader-deck--thumbnails-buffer
          (goto-char (point-min))
          (text-property-search-forward 'office-reader-deck-slide 3 #'eql)
          (backward-char)
          (office-reader-deck-thumbnails-move-up))
        (should (= 8 office-reader--page-count))
        (should (equal title-3 (car (split-string (office-reader-deck-dyn-slide-text office-reader--doc 2)
                                                  "\n"))))
        (with-current-buffer office-reader-deck--thumbnails-buffer
          (should (eql 2 (get-text-property (point) 'office-reader-deck-slide))))
        (should (eq deck (current-buffer)))
        (save-buffer)))
    (ordk-test--visiting file
      (should (equal "발표자 메모 ERT" (office-reader-deck-dyn-notes office-reader--doc 3))))))

(ert-deftest ordk-engine-commands-run-and-undo ()
  (ordk-test--require-module)
  (ordk-test--visiting (ordk-test--copy "sample.pptx")
    (let ((err (should-error (office-reader-run-command "slide.new") :type 'user-error)))
      (should (string-match-p "C-x C-q" (cadr err))))
    (office-reader-toggle-read-only)
    (office-reader-run-command "slide.new")
    (should (= 9 office-reader--page-count))
    (should (= 1 (office-reader-deck-current-slide)))
    (office-reader-run-command "edit.undo")
    (should (= 8 office-reader--page-count))
    (should-not (buffer-modified-p))
    (office-reader-run-command "slide.next")
    (should (= 1 (office-reader-deck-current-slide)))))

(ert-deftest ordk-slide-show-keys ()
  (ordk-test--require-module)
  (ordk-test--visiting (ordk-test--copy "sample.pptx")
    (let ((deck (current-buffer)))
      (office-reader-deck-show-from-start)
      (should (eq major-mode 'office-reader-deck-show-mode))
      (should (= 0 office-reader-deck--show-index))
      (office-reader-deck-show-next)
      (office-reader-deck-show-next)
      (should (= 2 office-reader-deck--show-index))
      (office-reader-deck-show-prev)
      (should (= 1 office-reader-deck--show-index))
      (office-reader-deck-show-goto ?6)
      (office-reader-deck-show-next)
      (should (= 5 office-reader-deck--show-index))
      (office-reader-deck-show-black)
      (should (eq office-reader-deck--show-screen 'black))
      (office-reader-deck-show-black)
      (should-not office-reader-deck--show-screen)
      (office-reader-deck-show-white)
      (should (eq office-reader-deck--show-screen 'white))
      (office-reader-deck-show-last)
      (should (= 7 office-reader-deck--show-index))
      (office-reader-deck-show-next)
      (should (eq office-reader-deck--show-screen 'end))
      (office-reader-deck-show-prev)
      (office-reader-deck-show-end)
      (should (eq (current-buffer) deck))
      (should (= 7 (office-reader-deck-current-slide)))
      (office-reader-deck-goto-slide 3)
      (office-reader-deck-show-from-current)
      (should (= 2 office-reader-deck--show-index))
      (office-reader-deck-show-end))))

(ert-deftest ordk-legacy-pps-opens-read-only ()
  (ordk-test--require-module)
  (ordk-test--visiting (ordk-test--copy "old-talk.pps")
    (should (eq major-mode 'office-reader-deck-mode))
    (should (= 1 office-reader--page-count))
    (office-reader-toggle-read-only)
    (should buffer-read-only)))

;;; office-reader-deck-test.el ends here
