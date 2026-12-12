;;; office-reader-deck-dyn-test.el --- Tests for the deck dynamic module  -*- lexical-binding: t; -*-

;; Loads the module built by
;;   cargo build --release --manifest-path rust/deck-dyn/Cargo.toml
;; and drives open, render, pointer and text editing, notes, slide commands, undo/redo, save
;; and reopen on test/fixtures/deck/sample.pptx.

(require 'ert)
(require 'json)
(require 'cl-lib)

(defconst ordd-test--root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name)))))

(defconst ordd-test--module
  (expand-file-name
   (concat "rust/deck-dyn/target/release/liboffice_reader_deck_dyn"
           (if (eq system-type 'darwin) ".dylib" ".so"))
   ordd-test--root))

(defconst ordd-test--fixture
  (expand-file-name "test/fixtures/deck/sample.pptx" ordd-test--root))

(defconst ordd-test--width 1600)

(defun ordd-test--load ()
  "Load the deck module, or skip when it has not been built."
  (unless (featurep 'office-reader-deck-dyn)
    (unless (file-exists-p ordd-test--module)
      (ert-skip (format "module not built: %s" ordd-test--module)))
    (module-load ordd-test--module)))

(defun ordd-test--png-width (png)
  "Pixel width from the IHDR chunk of PNG."
  (cl-loop for i from 16 below 20
           for v = (aref png i) then (+ (* v 256) (aref png i))
           finally return v))

(defun ordd-test--rect-centre (rect)
  (list (+ (nth 0 rect) (/ (nth 2 rect) 2.0))
        (+ (nth 1 rect) (/ (nth 3 rect) 2.0))))

(defun ordd-test--body-shape (doc)
  "Id of the body placeholder of the current slide (slide 1: title + body)."
  (office-reader-deck-dyn-goto-slide doc 1)
  (let* ((inspect (json-parse-string
                   (office-reader-deck-dyn-execute doc "slide.inspect" "{\"index\": 1}")
                   :object-type 'plist)))
    (plist-get (aref (plist-get inspect :shapes) 1) :id)))

(ert-deftest ordd-open-render-and-structure ()
  (ordd-test--load)
  (let ((doc (office-reader-deck-dyn-open ordd-test--fixture)))
    (should (= 8 (office-reader-deck-dyn-slide-count doc)))
    (let ((size (office-reader-deck-dyn-slide-size doc)))
      (should (and (> (car size) 0) (> (cdr size) 0))))
    (should (equal '("Introduction" "Science" "In the Field")
                   (mapcar (lambda (s) (plist-get s :name))
                           (office-reader-deck-dyn-sections doc))))
    (let ((png (office-reader-deck-dyn-render-slide doc 0 ordd-test--width 0 nil)))
      (should-not (multibyte-string-p png))
      (should (string-prefix-p "\211PNG\r\n\032\n" png))
      (should (= ordd-test--width (ordd-test--png-width png))))
    (should (> (office-reader-deck-dyn-render-time doc) 0))
    (should (= 192 (ordd-test--png-width (office-reader-deck-dyn-thumbnail doc 3 192 0 nil))))
    (should (= 332 (length (json-parse-string (office-reader-deck-dyn-commands doc)))))
    (should-not (office-reader-deck-dyn-modified-p doc))
    (should-error (office-reader-deck-dyn-render-slide doc 99 100 0 nil) :type 'rust-error)
    (should-error (office-reader-deck-dyn-execute doc "no.such" "{}") :type 'rust-error)))

(ert-deftest ordd-pointer-drag-moves-shape-with-undo ()
  (ordd-test--load)
  (let* ((doc (office-reader-deck-dyn-open ordd-test--fixture))
         (id (ordd-test--body-shape doc))
         (before (office-reader-deck-dyn-shape-rect doc id ordd-test--width))
         (hit (apply #'office-reader-deck-dyn-hit-test
                     doc (append (ordd-test--rect-centre before) (list ordd-test--width)))))
    (should (equal "shape" (plist-get hit :kind)))
    (should (= id (plist-get hit :id)))
    ;; Press on the frame's left edge, drag 50 px right and 20 px down.
    (let ((x (+ (nth 0 before) 3)) (y (+ (nth 1 before) (/ (nth 3 before) 2.0))))
      (office-reader-deck-dyn-pointer doc 'down x y nil ordd-test--width)
      (office-reader-deck-dyn-pointer doc 'drag (+ x 50) (+ y 20) nil ordd-test--width)
      (office-reader-deck-dyn-pointer doc 'up (+ x 50) (+ y 20) nil ordd-test--width))
    (let ((after (office-reader-deck-dyn-shape-rect doc id ordd-test--width)))
      (should (< (abs (- (nth 0 after) (nth 0 before) 50)) 1.5))
      (should (< (abs (- (nth 1 after) (nth 1 before) 20)) 1.5)))
    (should (equal (vector id) (plist-get (office-reader-deck-dyn-selection doc) :shapes)))
    (let ((after (office-reader-deck-dyn-shape-rect doc id ordd-test--width)))
      (should (equal "resize"
                     (plist-get (office-reader-deck-dyn-hit-test
                                 doc (+ (nth 0 after) (nth 2 after))
                                 (+ (nth 1 after) (nth 3 after)) ordd-test--width)
                                :kind))))
    (should (office-reader-deck-dyn-modified-p doc))
    (should (office-reader-deck-dyn-undo doc))
    (should (equal before (office-reader-deck-dyn-shape-rect doc id ordd-test--width)))
    (should-not (office-reader-deck-dyn-modified-p doc))
    (should (office-reader-deck-dyn-redo doc))
    (should-not (office-reader-deck-dyn-redo doc))))

(ert-deftest ordd-edit-save-reopen ()
  (ordd-test--load)
  (let* ((doc (office-reader-deck-dyn-open ordd-test--fixture))
         (id (ordd-test--body-shape doc))
         (out (make-temp-file "ordd-" nil ".pptx")))
    (unwind-protect
        (progn
          ;; Click into the body text, type at the start of the line, leave editing.
          (let ((r (office-reader-deck-dyn-shape-rect doc id ordd-test--width)))
            (office-reader-deck-dyn-pointer doc 'down (+ (nth 0 r) 120) (+ (nth 1 r) 60) nil ordd-test--width)
            (office-reader-deck-dyn-pointer doc 'up (+ (nth 0 r) 120) (+ (nth 1 r) 60) nil ordd-test--width))
          (should (= id (plist-get (plist-get (office-reader-deck-dyn-selection doc) :text) :shape)))
          (should (= 4 (length (office-reader-deck-dyn-caret-rect doc ordd-test--width))))
          (office-reader-deck-dyn-key doc "Home" nil)
          (office-reader-deck-dyn-type-text doc "한글 ERT ")
          (office-reader-deck-dyn-key doc "Escape" nil)
          (should-not (office-reader-deck-dyn-caret-rect doc ordd-test--width))
          (should (string-match-p "한글 ERT " (office-reader-deck-dyn-slide-text doc 1)))
          (office-reader-deck-dyn-set-notes doc 2 "Notes from ERT")
          (office-reader-deck-dyn-execute doc "slide.new" "{\"layout\": \"titleOnly\", \"title\": \"ERT slide\", \"at\": 8}")
          (office-reader-deck-dyn-execute doc "slide.duplicate" "{\"index\": 0}")
          (office-reader-deck-dyn-execute doc "slide.delete" "{\"index\": 1}")
          (should (= 9 (office-reader-deck-dyn-slide-count doc)))
          (office-reader-deck-dyn-save doc out)
          (should-not (office-reader-deck-dyn-modified-p doc))
          (let ((again (office-reader-deck-dyn-open out)))
            (should (= 9 (office-reader-deck-dyn-slide-count again)))
            (should (equal "Notes from ERT" (office-reader-deck-dyn-notes again 2)))
            (should (string-match-p "한글 ERT " (office-reader-deck-dyn-slide-text again 1)))
            (should (string-match-p "ERT slide" (office-reader-deck-dyn-slide-text again 8)))))
      (delete-file out))))

(ert-deftest ordd-new-deck ()
  (ordd-test--load)
  (let ((doc (office-reader-deck-dyn-new)))
    (should (= 1 (office-reader-deck-dyn-slide-count doc)))
    (should-not (office-reader-deck-dyn-modified-p doc))
    (should-error (office-reader-deck-dyn-open "/nonexistent/deck.pptx") :type 'rust-error)))

(provide 'office-reader-deck-dyn-test)
;;; office-reader-deck-dyn-test.el ends here
