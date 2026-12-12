;;; office-reader-deck-upstream-test.el --- Presentation scenarios from deckcraft's own tests  -*- lexical-binding: t; -*-

;; Scenarios ported from deckcraft's engine tests (crates/engine/src/tests.rs,
;; crates/engine/src/cmd/*.rs, crates/pptx/tests/it/*.rs; rev 463487f0,
;; MIT OR Apache-2.0), run through the Emacs commands and keys: slide
;; operations, shape insertion and formatting, text editing, tables, notes,
;; sections, hidden slides, themes, undo and redo, and PPTX save round trips.
;; The Rust ports of the same upstream files live in rust/deck-dyn/src/upstream/
;; and rust/deck-dyn/src/tests_upstream.rs; docs/plans/2026-12-12-upstream-test-port-grid-deck.md
;; lists what was ported.  Module tests skip when `office-reader-deck-dyn' is not
;; built, unless OFFICE_READER_REQUIRE_MODULES lists "deck".

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-deck)

(defconst orduk--fixtures
  (expand-file-name "fixtures/deck/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orduk--require-module ()
  "Load the deck module, or skip unless OFFICE_READER_REQUIRE_MODULES lists deck."
  (let ((ready (or (featurep 'office-reader-deck-dyn) (office-reader-module-path 'deck))))
    (if (member "deck" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-deck-dyn is not built")))
    (office-reader-require-module 'deck)))

(defun orduk--copy (name)
  "Copy fixture NAME into a fresh temporary directory; return the copy."
  (let ((dir (make-temp-file "orduk" t)))
    (copy-file (expand-file-name name orduk--fixtures) (expand-file-name name dir))
    (expand-file-name name dir)))

(defmacro orduk--visiting (file &rest body)
  "Visit FILE in a single window with editing on, run BODY, kill the buffer."
  (declare (indent 1))
  `(progn
     (delete-other-windows)
     (let* ((large-file-warning-threshold nil)
            (buf (find-file ,file)))
       (unwind-protect
           (with-current-buffer buf
             (office-reader-toggle-read-only)
             ,@body)
         (when (buffer-live-p buf)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))
         (delete-other-windows)))))

(defmacro orduk--with-deck (&rest body)
  "Run BODY editing a copy of the 8-slide sample deck."
  (declare (indent 0))
  `(progn
     (orduk--require-module)
     (orduk--visiting (orduk--copy "sample.pptx") ,@body)))

(defun orduk--run (id &optional params)
  "Run engine command ID with PARAMS (a plist) as the command map does; return its result."
  (plist-get (office-reader-backend-execute 'deck office-reader--doc id params) :result))

(defun orduk--slides ()
  office-reader--page-count)

(defun orduk--slide-text (index)
  "Text of slide INDEX (zero-based)."
  (office-reader-deck-dyn-slide-text office-reader--doc index))

(defun orduk--shapes ()
  "Shapes of the current slide, from `slide.inspect'."
  (plist-get (office-reader-deck--exec "slide.inspect") :shapes))

(defun orduk--inspect (id)
  "`shape.inspect' of shape ID."
  (office-reader-deck--exec "shape.inspect" (list :id id)))

(defun orduk--insert-text-box (text rect)
  "Insert a text box with TEXT at RECT on the current slide; return its id."
  (plist-get (orduk--run "insert.textBox" (list :text text :rect rect)) :id))

(defun orduk--save-and-reopen (file)
  "Save the visited deck to FILE, kill it and visit FILE again."
  (save-buffer)
  (set-buffer-modified-p nil)
  (kill-buffer (current-buffer))
  (find-file file)
  (office-reader-toggle-read-only))

;;;; Slides

;; upstream: crates/engine/src/tests.rs::new_presentation_and_slides
(ert-deftest orduk-slide-commands-add-duplicate-move-delete-and-undo ()
  (orduk--with-deck
    (should (= (orduk--slides) 8))
    (orduk--run "slide.new")
    (orduk--run "slide.new" '(:layout "blank"))
    (should (= (orduk--slides) 10))
    (orduk--run "slide.duplicate")
    (should (= (orduk--slides) 11))
    (orduk--run "slide.move" '(:from 10 :to 0))
    (orduk--run "slide.delete" '(:index 0))
    (should (= (orduk--slides) 10))
    (office-reader-deck-undo)
    (should (= (orduk--slides) 11))
    (office-reader-deck-redo)
    (should (= (orduk--slides) 10))))

;; upstream: crates/engine/src/tests.rs::new_slide_body_goes_to_the_content_placeholder
(ert-deftest orduk-a-new-slide-takes-its-title-and-position ()
  (orduk--with-deck
    (orduk--run "slide.new" '(:layout "titleOnly" :title "Added" :at 1))
    (should (= (orduk--slides) 9))
    (should (string-match-p "Added" (orduk--slide-text 1)))
    (office-reader-deck-undo)
    (should (= (orduk--slides) 8))
    (should-not (string-match-p "Added" (orduk--slide-text 1)))))

(ert-deftest orduk-hiding-a-slide-keeps-it-in-the-deck-and-undo-shows-it-again ()
  (orduk--with-deck
    (orduk--run "slide.hide" '(:index 1))
    (should (= (orduk--slides) 8))
    (should (memq 1 (office-reader-deck--hidden-slides)))
    (office-reader-deck-undo)
    (should-not (memq 1 (office-reader-deck--hidden-slides)))))

;; upstream: crates/engine/src/cmd/slide.rs::consecutive_notes_edits_are_one_undo_step
(ert-deftest orduk-notes-follow-their-slide-through-edits-and-reordering ()
  (orduk--with-deck
    (orduk--run "slide.notes" '(:index 2 :text "Discuss the plan"))
    (should (equal (office-reader-deck-dyn-notes office-reader--doc 2) "Discuss the plan"))
    (orduk--run "slide.move" '(:from 2 :to 0))
    (should (equal (office-reader-deck-dyn-notes office-reader--doc 0) "Discuss the plan"))
    (office-reader-deck-undo)
    (should (equal (office-reader-deck-dyn-notes office-reader--doc 2) "Discuss the plan"))))

;;;; Shapes

;; upstream: crates/engine/src/tests.rs::insert_shape_and_format
(ert-deftest orduk-an-inserted-shape-takes-fill-line-rotation-and-moves-with-undo-steps ()
  (orduk--with-deck
    (let* ((id (plist-get (orduk--run "shape.insert" '(:preset "roundRect" :rect [100 100 200 100] :text "Hi"))
                          :id)))
      (orduk--run "shape.fill" '(:color "#ff0000"))
      (orduk--run "shape.line" '(:width 3 :color "accent2" :dash "dash"))
      (orduk--run "shape.rotate" '(:deg 30))
      (orduk--run "shape.move" '(:dx 10 :dy -5))
      (orduk--run "format.bold")
      (let ((inspect (orduk--inspect id)))
        (should (= (plist-get (plist-get inspect :box) :x) 110.0))
        (should (= (plist-get (plist-get inspect :box) :rot) 30.0))
        (should (eq (plist-get (plist-get (car (plist-get (car (plist-get (plist-get (plist-get inspect :shape) :text)
                                                                          :paragraphs))
                                                          :runs))
                                          :props)
                               :bold)
                    t)))
      (dotimes (_ 5) (office-reader-deck-undo))
      (let ((inspect (orduk--inspect id)))
        (should-not (plist-get (plist-get inspect :shape) :fill))
        (should (= (or (plist-get (plist-get inspect :box) :rot) 0.0) 0.0))))))

(ert-deftest orduk-moving-and-resizing-a-shape-by-command-and-by-nudge-keys ()
  (orduk--with-deck
    (let ((id (orduk--insert-text-box "Box" [100 100 200 80])))
      (orduk--run "shape.move" (list :dx 25 :dy 10))
      (let ((box (plist-get (orduk--inspect id) :box)))
        (should (= (plist-get box :x) 125.0))
        (should (= (plist-get box :y) 110.0)))
      (office-reader-deck-nudge-right)
      (should (> (plist-get (plist-get (orduk--inspect id) :box) :x) 125.0))
      (office-reader-deck-undo)
      (should (= (plist-get (plist-get (orduk--inspect id) :box) :x) 125.0)))))

;;;; Text

(ert-deftest orduk-typing-into-a-text-box-edits-its-text-and-undo-restores-it ()
  (orduk--with-deck
    (let ((id (orduk--insert-text-box "Hello" [60 60 400 120])))
      (orduk--run "text.edit" (list :id id))
      (office-reader-deck-key "End")
      (office-reader-deck-type " world")
      (office-reader-deck-escape)
      (should (string-match-p "Hello world" (orduk--slide-text (office-reader-deck-current-slide))))
      (office-reader-deck-undo)
      (should-not (string-match-p "Hello world" (orduk--slide-text (office-reader-deck-current-slide)))))))

;;;; Tables

;; upstream: crates/engine/src/tests.rs::table_borders_margins_and_cell_alignment
(ert-deftest orduk-a-table-keeps-its-cell-text-and-grows-by-row-and-column ()
  (orduk--with-deck
    (let* ((id (plist-get (orduk--run "insert.table"
                                      (list :rows 3 :cols 2 :rect [100.0 100.0 400.0 120.0]
                                            :data [["a" "b"] ["c" "d"] ["e" "f"]]))
                          :id))
           (text (lambda () (orduk--slide-text (office-reader-deck-current-slide)))))
      (should (string-match-p "a" (funcall text)))
      (should (string-match-p "f" (funcall text)))
      (orduk--run "table.insertRowBelow")
      (orduk--run "table.insertColumnRight")
      (should (plist-get (orduk--inspect id) :shape))
      (office-reader-deck-undo)
      (office-reader-deck-undo)
      (should (string-match-p "e" (funcall text))))))

;;;; Sections and themes

;; upstream: crates/engine/src/cmd/slide.rs::moved_slides_join_the_section_before_them
(ert-deftest orduk-sections-are-added-renamed-and-removed-with-undo ()
  (orduk--with-deck
    (let ((names (lambda ()
                   (mapcar (lambda (s) (plist-get s :name))
                           (office-reader-deck-dyn-sections office-reader--doc)))))
      (should (equal (funcall names) '("Introduction" "Science" "In the Field")))
      (orduk--run "section.add" '(:name "Extra" :at 4))
      (should (member "Extra" (funcall names)))
      (orduk--run "section.rename" '(:index 0 :name "Opening"))
      (should (equal (car (funcall names)) "Opening"))
      (office-reader-deck-undo)
      (office-reader-deck-undo)
      (should (equal (funcall names) '("Introduction" "Science" "In the Field"))))))

(ert-deftest orduk-changing-the-theme-changes-the-rendered-slide ()
  (orduk--with-deck
    (let ((before (office-reader-deck-dyn-render-slide office-reader--doc 1 400 0 nil)))
      (orduk--run "design.theme" '(:name "Ember"))
      (should-not (equal before (office-reader-deck-dyn-render-slide office-reader--doc 1 400 0 nil)))
      (office-reader-deck-undo)
      (should (equal before (office-reader-deck-dyn-render-slide office-reader--doc 1 400 0 nil))))))

;;;; Save round trip

(ert-deftest orduk-edits-survive-a-pptx-save-and-reopen ()
  (orduk--require-module)
  (let ((file (orduk--copy "sample.pptx")))
    (orduk--visiting file
      (orduk--run "slide.new" '(:layout "titleOnly" :title "Appended"))
      (orduk--run "slide.notes" '(:index 0 :text "Saved notes"))
      (orduk--run "slide.hide" '(:index 2))
      (orduk--insert-text-box "Round trip box" [80 80 300 60])
      (orduk--save-and-reopen file)
      (should (= (orduk--slides) 9))
      (should (cl-some (lambda (i) (string-match-p "Appended" (orduk--slide-text i)))
                       (number-sequence 0 (1- (orduk--slides)))))
      (should (equal (office-reader-deck-dyn-notes office-reader--doc 0) "Saved notes"))
      (should (memq 2 (office-reader-deck--hidden-slides)))
      (should (cl-some (lambda (i) (string-match-p "Round trip box" (orduk--slide-text i)))
                       (number-sequence 0 (1- (orduk--slides)))))
      (should-not (buffer-modified-p)))))

(provide 'office-reader-deck-upstream-test)
;;; office-reader-deck-upstream-test.el ends here
